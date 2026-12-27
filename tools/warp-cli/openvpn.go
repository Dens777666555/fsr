package main

import (
	"context"
	"crypto/tls"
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
	if first, _, _ := strings.Cut(string(data), "\n"); strings.HasPrefix(first, "# FSR-VPNGate ") && first != "# FSR-VPNGate "+addr.Addr().String() {
		return nil, errDonor
	}
	return p, nil
}

type closeFunc func()

func (fn closeFunc) Close() error { fn(); return nil }

func openVPN(ctx context.Context, path string, target netip.AddrPort) (*association, error) {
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
	p.Dial = func(ctx context.Context, network, addr string) (net.Conn, error) {
		c, err := (&net.Dialer{}).DialContext(ctx, network, addr)
		transport = c
		return c, err
	}
	remote := p.Remotes[0]
	c, err := ovpn.Dial(ctx, remote.Network, remote.Address, &p.Config)
	if err != nil {
		if transport != nil {
			transport.Close()
		}
		return nil, errDonor
	}
	// Close the actual socket first. A graceful OpenVPN UDP exit notification
	// would otherwise keep the relay alive after QUIC path.Switch.
	stop := func() { transport.Close(); <-c.Done(); c.Close() }
	opts := c.Options()
	return vpnFlow(ctx, c, stop, opts.Addr.Addr(), opts.MTU, target)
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
