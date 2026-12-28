package main

import (
	"context"
	"encoding/base64"
	"encoding/hex"
	"fmt"
	"net"
	"net/netip"
	"strconv"
	"strings"
	"sync"

	"golang.zx2c4.com/wireguard/conn"
	"golang.zx2c4.com/wireguard/device"
	"golang.zx2c4.com/wireguard/tun/netstack"
)

type wgProfile struct {
	local                netip.Addr
	host                 string
	port                 uint16
	mtu                  int
	private, public, psk string
}

func keyHex(s string) (string, error) {
	b, err := base64.StdEncoding.Strict().DecodeString(s)
	if err != nil || len(b) != 32 || [32]byte(b) == [32]byte{} {
		return "", errDonor
	}
	return hex.EncodeToString(b), nil
}

// Translate the data subset of a single-peer wg-quick profile. No shell,
// host DNS changes, listeners from the profile, hooks or host routes.
func parseWG(data []byte, target netip.Addr) (wgProfile, error) {
	p := wgProfile{mtu: 1420}
	section := ""
	allowed := false
	seen := map[string]bool{}
	for raw := range strings.Lines(string(data)) {
		line, _, _ := strings.Cut(raw, "#")
		line = strings.TrimSpace(line)
		if line == "" {
			continue
		}
		if line == "[Interface]" && section == "" || line == "[Peer]" && section == "[Interface]" {
			section = line
			continue
		}
		key, value, ok := strings.Cut(line, "=")
		key, value = strings.TrimSpace(key), strings.TrimSpace(value)
		if !ok || value == "" || seen[key] && key != "Address" && key != "AllowedIPs" && key != "DNS" {
			return wgProfile{}, errDonor
		}
		seen[key] = true
		var err error
		switch section + key {
		case "[Interface]PrivateKey":
			p.private, err = keyHex(value)
		case "[Interface]Address":
			for _, addr := range strings.Split(value, ",") {
				addr = strings.TrimSpace(addr)
				a, e := netip.ParseAddr(addr)
				if e != nil {
					prefix, e := netip.ParsePrefix(addr)
					if e != nil {
						return wgProfile{}, errDonor
					}
					a = prefix.Addr()
				}
				if !a.IsGlobalUnicast() {
					return wgProfile{}, errDonor
				}
				if a.Is4() && !p.local.IsValid() {
					p.local = a
				}
			}
		case "[Interface]MTU":
			p.mtu, err = strconv.Atoi(value)
			if p.mtu < 1280 || p.mtu > 9000 {
				return wgProfile{}, errDonor
			}
		case "[Interface]DNS", "[Interface]ListenPort", "[Interface]Table", "[Interface]SaveConfig", "[Peer]PersistentKeepalive":
			// These do not apply to an ephemeral, outgoing, single-flow device.
		case "[Peer]PublicKey":
			p.public, err = keyHex(value)
		case "[Peer]PresharedKey":
			p.psk, err = keyHex(value)
		case "[Peer]Endpoint":
			host, port, e := net.SplitHostPort(value)
			if e != nil {
				return wgProfile{}, errDonor
			}
			p.host = strings.ToLower(host)
			ip, e := netip.ParseAddr(p.host)
			if e == nil && !ip.Is4() || e != nil && !validDomain(p.host) {
				return wgProfile{}, errDonor
			}
			n, e := strconv.ParseUint(port, 10, 16)
			if e != nil || n == 0 {
				return wgProfile{}, errDonor
			}
			p.port = uint16(n)
		case "[Peer]AllowedIPs":
			for _, cidr := range strings.Split(value, ",") {
				prefix, e := netip.ParsePrefix(strings.TrimSpace(cidr))
				if e != nil {
					return wgProfile{}, errDonor
				}
				allowed = allowed || prefix.Contains(target)
			}
		default:
			return wgProfile{}, errDonor
		}
		if err != nil {
			return wgProfile{}, errDonor
		}
	}
	if !allowed || p.local == target || !p.local.IsValid() || p.private == "" || p.public == "" || p.host == "" {
		return wgProfile{}, errDonor
	}
	return p, nil
}

func (p wgProfile) resolve(ctx context.Context) (netip.AddrPort, error) {
	ips, err := net.DefaultResolver.LookupNetIP(ctx, "ip4", p.host)
	if err != nil {
		return netip.AddrPort{}, errDonor
	}
	for _, ip := range ips {
		ip = ip.Unmap()
		if ip.Is4() && ip.IsGlobalUnicast() && ip.As4()[0] > 0 && ip.As4()[0] < 240 {
			return netip.AddrPortFrom(ip, p.port), nil
		}
	}
	return netip.AddrPort{}, errDonor
}

func readWG(path string, target netip.Addr) (wgProfile, error) {
	data, err := readDonor(path)
	if err != nil {
		return wgProfile{}, errDonor
	}
	defer clear(data)
	return parseWG(data, target)
}

func wireGuard(ctx context.Context, path string, target netip.AddrPort) (*association, error) {
	p, err := readWG(path, target.Addr())
	if err != nil {
		return nil, errDonor
	}
	peer, err := p.resolve(ctx)
	if err != nil {
		return nil, errDonor
	}
	return p.connect(peer, target)
}

func (p wgProfile) connect(peer, target netip.AddrPort) (*association, error) {
	tun, stack, err := netstack.CreateNetTUN([]netip.Addr{p.local}, nil, p.mtu)
	if err != nil {
		return nil, errDonor
	}
	dev := device.NewDevice(tun, &peerBind{peer: peer}, device.NewLogger(device.LogLevelSilent, ""))
	// Only validated scalar values reach the in-memory UAPI. Even 0/0 in
	// AllowedIPs authorizes exactly the selected WARP destination here.
	cfg := fmt.Sprintf("private_key=%s\npublic_key=%s\nendpoint=%s\nallowed_ip=%s/32\n", p.private, p.public, peer, target.Addr())
	if p.psk != "" {
		cfg += "preshared_key=" + p.psk + "\n"
	}
	if dev.IpcSet(cfg) != nil || dev.Up() != nil {
		dev.Close()
		return nil, errDonor
	}
	udp, err := stack.DialUDPAddrPort(netip.AddrPort{}, target)
	if err != nil {
		dev.Close()
		return nil, errDonor
	}
	a := newAssociation(udp, closeFunc(dev.Close), target)
	a.maxPacket = p.mtu - 28
	return a, nil
}

// A connected UDP socket limits input to the chosen peer and avoids a
// multi-megabyte Linux batch buffer pool for this one short-lived exchange.
type peerBind struct {
	awg    bool
	sendMu sync.Mutex
	mu     sync.Mutex
	peer   netip.AddrPort
	udp    *net.UDPConn
}

func (*peerBind) BatchSize() int       { return 1 }
func (*peerBind) SetMark(uint32) error { return nil }
func (b *peerBind) ParseEndpoint(s string) (conn.Endpoint, error) {
	if s != b.peer.String() {
		return nil, errDonor
	}
	return &conn.StdNetEndpoint{AddrPort: b.peer}, nil
}
func (b *peerBind) Open(port uint16) ([]conn.ReceiveFunc, uint16, error) {
	b.mu.Lock()
	defer b.mu.Unlock()
	if b.udp != nil {
		return nil, 0, conn.ErrBindAlreadyOpen
	}
	c, err := net.DialUDP("udp4", &net.UDPAddr{Port: int(port)}, net.UDPAddrFromAddrPort(b.peer))
	if err != nil {
		return nil, 0, err
	}
	b.udp = c
	read := func(packets [][]byte, sizes []int, eps []conn.Endpoint) (int, error) {
		n, err := c.Read(packets[0])
		if err != nil {
			return 0, err
		}
		sizes[0] = n
		eps[0] = &conn.StdNetEndpoint{AddrPort: b.peer}
		return 1, nil
	}
	return []conn.ReceiveFunc{read}, c.LocalAddr().(*net.UDPAddr).AddrPort().Port(), nil
}
func (b *peerBind) Send(bufs [][]byte, ep conn.Endpoint) error {
	b.mu.Lock()
	c := b.udp
	b.mu.Unlock()
	if c == nil {
		return net.ErrClosed
	}
	if ep.DstToString() != b.peer.String() {
		return errDonor
	}
	if b.awg {
		b.sendMu.Lock()
		defer b.sendMu.Unlock()
	}
	for _, buf := range bufs {
		if b.awg {
			if err := awgPreamble(c, buf); err != nil {
				return err
			}
		}
		if _, err := c.Write(buf); err != nil {
			return err
		}
	}
	return nil
}
func (b *peerBind) Close() error {
	b.mu.Lock()
	defer b.mu.Unlock()
	if b.udp == nil {
		return nil
	}
	err := b.udp.Close()
	b.udp = nil
	return err
}
