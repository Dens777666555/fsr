package main

import (
	"context"
	"crypto/tls"
	"errors"
	"io"
	"net"
	"net/netip"
	"os"
	"strings"
	"sync"

	"github.com/gen2brain/ovpn"
	"github.com/metacubex/mipstack"
)

func readDonor(path string) ([]byte, error) {
	const limit = 64 << 10
	info, err := os.Lstat(path)
	if err != nil || !info.Mode().IsRegular() || info.Size() < 1 || info.Size() > limit {
		return nil, errDonor
	}
	f, err := os.Open(path)
	if err != nil {
		return nil, errDonor
	}
	defer f.Close()
	current, err := f.Stat()
	if err != nil || !os.SameFile(info, current) {
		return nil, errDonor
	}
	b, err := io.ReadAll(io.LimitReader(f, limit+1))
	if err != nil || len(b) > limit {
		return nil, errDonor
	}
	return b, nil
}

// VPN Gate supplies inline profiles. No file loader, external programs,
// OS device, proxy, pushed routes or resolver settings are used.
func parseOVPN(data []byte) (*ovpn.Profile, error) {
	p, err := ovpn.ParseProfile(data, nil)
	if err != nil || len(p.Remotes) != 1 || len(p.CA) == 0 || len(p.Cert) == 0 || len(p.Key) == 0 ||
		p.UserPass || p.Username != "" || p.Password != "" || p.KeyPassword != "" || len(p.Fingerprints) != 0 ||
		p.MinTLS != 0 && p.MinTLS < tls.VersionTLS12 {
		return nil, errDonor
	}
	for _, name := range p.Ignored {
		switch name {
		case "client", "tls-client", "resolv-retry", "nobind", "persist-key", "persist-tun", "verb", "mute", "mute-replay-warnings", "pull", "explicit-exit-notify", "block-outside-dns", "disable-dco", "auth-nocache", "route-delay", "register-dns", "windows-driver", "connect-retry", "connect-retry-max", "fast-io", "float", "remote-random", "auth-retry", "sndbuf", "rcvbuf", "mssfix":
		default:
			return nil, errDonor
		}
	}
	r := p.Remotes[0]
	switch r.Network {
	case "tcp", "tcp4", "udp", "udp4":
	default:
		return nil, errDonor
	}
	addr, err := netip.ParseAddrPort(r.Address)
	if err != nil || !publicIPv4(addr.Addr()) || addr.Port() == 0 {
		return nil, errDonor
	}
	// The catalogue helper binds the decoded profile to the advertised IP.
	first, _, _ := strings.Cut(string(data), "\n")
	if ip, ok := strings.CutPrefix(first, "# FSR-VPNGate "); ok && strings.TrimSuffix(ip, "\r") != addr.Addr().String() {
		return nil, errDonor
	}
	return p, nil
}

type closeFunc func()

func (fn closeFunc) Close() error { fn(); return nil }

// Closing the OpenVPN transport also tears down its private WARP, including
// a blocked TCP reader. No listener, host route or resolver is installed.
type gateConn struct {
	net.Conn
	stop func()
}

func (c *gateConn) Close() error { c.stop(); return nil }

func (p profile) gateTCP(ctx context.Context, remote netip.AddrPort) (net.Conn, error) {
	s, err := p.openH3(ctx, nil)
	if err != nil {
		return nil, err
	}
	b, err := p.startStack(ctx, s.takeLink())
	if err != nil {
		s.close()
		return nil, err
	}
	c, err := b.stack.DialTCP(b.ctx, "tcp4", netip.AddrPort{}, remote)
	if err != nil {
		b.close()
		s.close()
		return nil, err
	}
	stop := sync.OnceFunc(func() {
		c.Close()
		b.close()
		s.close()
	})
	context.AfterFunc(b.ctx, stop)
	return &gateConn{Conn: c, stop: stop}, nil
}

func (p profile) dialGate(ctx context.Context, network, addr, route string) (net.Conn, error) {
	remote, err := netip.ParseAddrPort(addr)
	if err != nil || !publicIPv4(remote.Addr()) || remote.Port() == 0 {
		return nil, errDonor
	}
	if route == "warp" || route == "auto" {
		if network == "tcp" || network == "tcp4" {
			c, err := p.gateTCP(ctx, remote)
			// Only auto may use a direct socket if the private path cannot
			// be opened. Never bypass the WARP pin or retry a failed TLS login.
			if err == nil || route == "warp" || ctx.Err() != nil || errors.Is(err, errPeer) {
				return c, err
			}
		} else if route == "warp" {
			return nil, errDonor
		}
	}
	return (&net.Dialer{}).DialContext(ctx, network, remote.String())
}

func (warp profile) openVPN(ctx context.Context, path, route string) (*association, error) {
	data, err := readDonor(path)
	if err != nil {
		return nil, errDonor
	}
	p, err := parseOVPN(data)
	clear(data)
	if err != nil {
		return nil, errDonor
	}
	var transport net.Conn
	// ovpn cancels the short-lived Dial callback context immediately after
	// connect. The outer attempt stays live through TLS, PUSH_REPLY and Switch.
	p.Dial = func(_ context.Context, network, addr string) (net.Conn, error) {
		c, err := warp.dialGate(ctx, network, addr, route)
		transport = c
		return c, err
	}
	remote := p.Remotes[0]
	c, err := ovpn.Dial(ctx, remote.Network, remote.Address, &p.Config)
	if err != nil {
		if transport != nil {
			transport.Close()
		}
		if errors.Is(err, errPeer) {
			return nil, errPeer
		}
		return nil, errDonor
	}
	// Close the actual socket first. A graceful OpenVPN UDP exit notification
	// would otherwise keep the relay alive after QUIC path.Switch.
	stop := func() { transport.Close(); <-c.Done(); c.Close() }
	opts := c.Options()
	return vpnFlow(ctx, c, stop, opts.Addr.Addr(), opts.MTU, warp.h3)
}

func vpnFlow(ctx context.Context, c io.ReadWriter, stop func(), local netip.Addr, size int, target netip.AddrPort) (*association, error) {
	if size == 0 {
		size = 1500
	}
	if !local.Is4() || !local.IsGlobalUnicast() || local == target.Addr() || size < 1280 || size > 9000 {
		stop()
		return nil, errDonor
	}
	stack, err := mipstack.New(mipstack.Config{LocalAddresses: []netip.Prefix{netip.PrefixFrom(local, 32)}, MTU: uint32(size)})
	if err != nil {
		stop()
		return nil, errDonor
	}
	if err := stack.Start(); err != nil {
		stack.Close()
		stop()
		return nil, errDonor
	}
	udp, err := stack.DialUDP(ctx, "udp4", netip.AddrPort{}, target)
	if err != nil {
		stack.Close()
		stop()
		return nil, errDonor
	}
	shutdown := sync.OnceFunc(func() { stack.Close(); stop() })
	var wg sync.WaitGroup
	wg.Go(func() {
		defer shutdown()
		buf := make([]byte, size)
		for {
			n, err := c.Read(buf)
			if err != nil {
				return
			}
			if _, err = stack.Write([][]byte{buf[:n]}, 0); err != nil {
				return
			}
		}
	})
	wg.Go(func() {
		defer shutdown()
		buf, lens := make([]byte, size), make([]int, 1)
		for {
			if _, err := stack.Read([][]byte{buf}, lens, 0); err != nil {
				return
			}
			if _, err := c.Write(buf[:lens[0]]); err != nil {
				return
			}
		}
	})
	a := newAssociation(udp, closeFunc(func() { shutdown(); wg.Wait() }), target)
	a.maxPacket = size - 28
	return a, nil
}
