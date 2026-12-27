package main

import (
	"context"
	"crypto/tls"
	"crypto/x509"
	"encoding/pem"
	"errors"
	"io"
	"net"
	"net/netip"
	"os"
	"slices"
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

// Add only the requested AES suites to this OpenVPN session. Leave default
// TLS selection, verification and all other connections alone unless opted in.
func configureOpenVPN(p *ovpn.Profile, rsa bool) {
	p.MinTLS = max(p.MinTLS, tls.VersionTLS12)
	if !rsa {
		return
	}
	for _, suite := range tls.CipherSuites() {
		if slices.Contains(suite.SupportedVersions, uint16(tls.VersionTLS12)) {
			p.CipherSuites = append(p.CipherSuites, suite.ID)
		}
	}
	p.CipherSuites = append(p.CipherSuites, tls.TLS_RSA_WITH_AES_128_GCM_SHA256,
		tls.TLS_RSA_WITH_AES_128_CBC_SHA, tls.TLS_RSA_WITH_AES_256_CBC_SHA)
}

// This names a profile format, not a trust anchor. The same client leaf
// is distributed in public VPN Gate exports, including those without FSR's
// catalogue comment. ovpn still verifies the key pair and server chain.
func vpnGateClient(cert []byte) bool {
	block, _ := pem.Decode(cert)
	if block == nil || block.Type != "CERTIFICATE" {
		return false
	}
	leaf, err := x509.ParseCertificate(block.Bytes)
	return err == nil && leaf.Subject.CommonName == "VPNGateClientCert"
}

// Permit a single documented public login only after a certificate-only
// attempt got a bare AUTH_FAILED immediately following key exchange.
func (p *ovpnProgress) canTryPublic(ctx context.Context, err error) bool {
	auth, ok := errors.AsType[*ovpn.AuthError](err)
	return !p.publicLogin && p.awaitingReply && ctx.Err() == nil && ok && !auth.Temporary && auth.Reason == ""
}

func (warp profile) dialOpenVPN(ctx context.Context, a *attempt, p *ovpn.Profile) (*ovpn.Conn, net.Conn, error) {
	gate := vpnGateClient(p.Cert)
	if a.ovpnAuth == "vpn" && !gate {
		a.diag.event(ovpnParse, "not_vpngate")
		return nil, nil, errDonor
	}
	remote := p.Remotes[0]
	route := a.ovpnRoute
	public := a.ovpnAuth == "vpn"
	parsed := false
	for {
		// The previous connection can still be unwinding. Never mutate
		// a Config retained by ovpn, or extend the original donor timer.
		cfg := p.Config
		if public {
			cfg.Username, cfg.Password = "vpn", "vpn"
		}
		status := ovpnProgress{diag: a.diag, waiting: ovpnParse, fallback: "invalid_config", publicLogin: public}
		cfg.Progress = status.advance
		var transport net.Conn
		cfg.Dial = func(_ context.Context, network, addr string) (net.Conn, error) {
			if !parsed {
				status.diag.event(ovpnParse, "ok")
				parsed = true
			}
			status.waiting, status.fallback = ovpnDial, "connect_failed"
			// ovpn cancels its Dial callback context as soon as connect
			// returns. The outer context stays live through the local UDP handoff.
			c, err := warp.dialGate(ctx, network, addr, route)
			if err != nil {
				return nil, err
			}
			transport = c
			// Pin auto to the path that actually connected. Never fall back
			// from a working WARP connection to direct TCP on a login retry.
			if _, ok := c.(*gateConn); ok {
				route = "warp"
				status.diag.event(ovpnDial, "warp_connected")
			} else {
				route = "direct"
				status.diag.event(ovpnDial, "direct_connected")
			}
			status.fallback = "reset_failed"
			return c, nil
		}
		c, err := ovpn.Dial(ctx, remote.Network, remote.Address, &cfg)
		if err == nil {
			return c, transport, nil
		}
		status.diag.failed(ctx, status.waiting, err, status.fallback)
		if transport != nil {
			transport.Close()
		}
		if errors.Is(err, errPeer) {
			return nil, nil, errPeer
		}
		if !gate || a.ovpnAuth != "auto" || !status.canTryPublic(ctx, err) {
			return nil, nil, errDonor
		}
		a.diag.event(ovpnPush, "retry_public")
		public = true
	}
}

func (warp profile) openVPN(ctx context.Context, a *attempt) (*association, error) {
	data, err := readDonor(a.ovpn[0])
	if err != nil {
		a.diag.event(ovpnParse, "profile_read")
		return nil, errDonor
	}
	p, err := parseOVPN(data)
	clear(data)
	if err != nil {
		a.diag.event(ovpnParse, "invalid_profile")
		return nil, errDonor
	}
	configureOpenVPN(p, a.ovpnRSA)
	c, transport, err := warp.dialOpenVPN(ctx, a, p)
	if err != nil {
		return nil, err
	}
	// Close the actual socket first. A graceful OpenVPN UDP exit notification
	// would otherwise keep the relay alive after the local UDP handoff.
	stop := func() { transport.Close(); <-c.Done(); c.Close() }
	a.diag.event(ovpnPush, "ok")
	opts := c.Options()
	flow, err := vpnFlow(ctx, c, stop, opts.Addr.Addr(), opts.MTU, warp.h3)
	if err != nil {
		a.diag.failed(ctx, ovpnFlow, err, "stack_failed")
		return nil, errDonor
	}
	a.diag.event(ovpnFlow, "ok")
	return flow, nil
}

var (
	errFlowIP  = errors.New("invalid tunnel IPv4")
	errFlowMTU = errors.New("invalid tunnel MTU")
)

func vpnFlow(ctx context.Context, c io.ReadWriter, stop func(), local netip.Addr, size int, target netip.AddrPort) (*association, error) {
	if size == 0 {
		size = 1500
	}
	// SoftEther assigns a private IPv4 via DHCP. Do not apply the public
	// server address filter here or use the pushed routes and DNS on the host.
	if !local.Is4() || !local.IsGlobalUnicast() || local == target.Addr() || local.As4()[0] == 0 || local.As4()[0] >= 240 {
		stop()
		return nil, errFlowIP
	}
	if size < 1280 || size > 9000 {
		stop()
		return nil, errFlowMTU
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
