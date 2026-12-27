package main

import (
	"bytes"
	"context"
	"crypto/ecdh"
	"crypto/rand"
	"encoding/base64"
	"encoding/hex"
	"fmt"
	"io"
	"net"
	"net/netip"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"golang.zx2c4.com/wireguard/conn"
	"golang.zx2c4.com/wireguard/device"
	"golang.zx2c4.com/wireguard/tun/netstack"
)

func TestExitFlags(t *testing.T) {
	for _, args := range [][]string{
		{"-sni", ""}, {"-sni", "a..test"}, {"-sni", "host"}, {"-sni", "-bad.test"}, {"-sni", "bad.test-"}, {"-sni", "1.1.1.1"}, {"-sni", "test.123"}, {"-sni", "1.2.3.999"}, {"-sni", strings.Repeat("a", 64) + ".test"},
		{"-port", "0"}, {"-port", "65536"}, {"-port", "user-secret"}, {"-tun", "lo"}, {"-tun", "tun%d"}, {"-tun", "../../bad"}, {"-tun", strings.Repeat("x", 16)}, {"-status-file", "trace"},
		{"-check-donor"}, {"-check-donor", "-tun", "usque0", "-wg", "file"}, {"-check-donor", "-ovpn", "file"},
		{"-ovpn-route", "warp"}, {"-wg", "file", "-ovpn-route", "auto"}, {"-ovpn", "a", "-ovpn-route", "user-secret"},
		{"-wg", "a", "-ovpn", "b"}, {"-donor", "1.1.1.1:2", "-wg", "other"}, {"-ovpn", "a", "-transport", "h2"}, {"-wg", ""},
		{"-ovpn", "a", "-ovpn", "b", "-ovpn", "c", "-ovpn", "d", "-ovpn", "e", "-ovpn", "f", "-ovpn", "g"}, {"-donor", "user-secret:password@proxy"},
	} {
		var log bytes.Buffer
		if _, err := parseFlags(args, &log); err == nil || strings.Contains(log.String()+err.Error(), "user-secret") {
			t.Fatal("accepted invalid input or exposed a value")
		}
	}
	for _, ip := range []string{"", "0.1.1.1", "127.0.0.1", "192.168.1.1", "100.64.0.1", "::1", "169.254.1.1", "192.0.2.7", "198.18.3.1", "203.0.113.2", "224.0.0.1", "240.0.0.1", "1.2.3.4:500"} {
		if _, err := parseFlags([]string{"-endpoint", ip}, io.Discard); err == nil {
			t.Errorf("accepted %q", ip)
		}
	}
	p, _ := testProfile(t)
	o, err := parseFlags([]string{"-endpoint", "162.159.199.2", "-port", "8443", "-sni", "www.example.org", "-ovpn", "1", "-ovpn", "2", "-ovpn", "3", "-ovpn", "4", "-ovpn", "5", "-ovpn", "6"}, io.Discard)
	q := p.withOptions(o)
	if err != nil || q.h3.String() != "162.159.199.2:8443" || q.h2 != q.h3 || q.tls.ServerName != "www.example.org" || p.tls.ServerName != defaultSNI || q.tls.VerifyConnection == nil || len(o.ovpn) != 6 || o.ovpn[5] != "6" || o.transport != "h3" {
		t.Fatal("profile override or pin lost")
	}
}

func TestRFC1929(t *testing.T) {
	t.Setenv("WARP_DONOR_ADDR", "127.0.0.1:1080")
	t.Setenv("WARP_DONOR_USER", "u")
	t.Setenv("WARP_DONOR_PASS", "p=")
	o, err := parseFlags([]string{"-donor", "env"}, io.Discard)
	if err != nil || o.donor.Port() != 1080 {
		t.Fatal("environment")
	}
	for _, test := range []struct {
		method, status byte
		ok             bool
	}{{2, 0, true}, {0, 0, false}, {2, 1, false}} {
		c, s := net.Pipe()
		c.SetDeadline(time.Now().Add(time.Second))
		done := make(chan bool, 1)
		go func() {
			defer s.Close()
			check := func(expected []byte) bool {
				b := make([]byte, len(expected))
				_, err := io.ReadFull(s, b)
				return err == nil && bytes.Equal(b, expected)
			}
			if !check([]byte{5, 1, 2}) {
				done <- false
				return
			}
			s.Write([]byte{5, test.method})
			if test.method == 2 {
				if !check([]byte{1, 1, 'u', 2, 'p', '='}) {
					done <- false
					return
				}
				s.Write([]byte{1, test.status})
			}
			if test.ok {
				if !check([]byte{5, 3, 0, 1, 0, 0, 0, 0, 0, 0}) {
					done <- false
					return
				}
				s.Write([]byte{5, 0, 0, 1, 0, 0, 0, 0, 1, 2})
			}
			done <- true
		}()
		dst, err := o.auth.negotiate(c, o.donor.Addr())
		c.Close()
		if !<-done || (err == nil) != test.ok || test.ok && dst.String() != "127.0.0.1:258" {
			t.Fatal("invalid method, result or UDP relay")
		}
	}
	for _, v := range []string{"", strings.Repeat("x", 256)} {
		t.Setenv("WARP_DONOR_USER", v)
		if _, err := parseFlags([]string{"-donor", "env"}, io.Discard); err == nil {
			t.Fatal("partial or overlong authentication")
		}
	}
}

func TestManagedEnv(t *testing.T) {
	f := filepath.Join(t.TempDir(), "warp-donor.env")
	t.Setenv("WARP_DONOR_ENV_FILE", f)
	for _, k := range []string{"WARP_DONOR_ADDR", "WARP_DONOR_USER", "WARP_DONOR_PASS"} {
		t.Setenv(k, "")
	}
	data := "WARP_DONOR_ADDR=127.0.0.1:1080\nWARP_DONOR_USER=u\nWARP_DONOR_PASS=$x ; =\n"
	if err := os.WriteFile(f, []byte(data), 0600); err != nil {
		t.Fatal(err)
	}
	o, err := parseFlags([]string{"-donor", "env"}, io.Discard)
	if err != nil || o.auth.user != "u" || o.auth.pass != "$x ; =" {
		t.Fatal("environment file was not parsed literally")
	}
	if err := os.WriteFile(f, []byte(data+"PATH=/tmp\n"), 0600); err != nil {
		t.Fatal(err)
	}
	if _, err := parseFlags([]string{"-donor", "env"}, io.Discard); err == nil {
		t.Fatal("accepted extra environment variables")
	}
}

// Two real wireguard-go peers over loopback, with generated throwaway keys.
func TestWireGuardRelay(t *testing.T) {
	client, err := ecdh.X25519().GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	peer, err := ecdh.X25519().GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	target := netip.MustParseAddrPort("10.7.0.2:443")
	tun, stack, err := netstack.CreateNetTUN([]netip.Addr{target.Addr()}, nil, 1420)
	if err != nil {
		t.Fatal(err)
	}
	server := device.NewDevice(tun, conn.NewDefaultBind(), device.NewLogger(device.LogLevelSilent, ""))
	defer server.Close()
	if server.IpcSet(fmt.Sprintf("private_key=%s\npublic_key=%s\nallowed_ip=10.7.0.1/32\n", hex.EncodeToString(peer.Bytes()), hex.EncodeToString(client.PublicKey().Bytes()))) != nil || server.Up() != nil {
		t.Fatal("peer startup")
	}
	state, err := server.IpcGet()
	if err != nil {
		t.Fatal("peer status")
	}
	_, after, _ := strings.Cut(state, "listen_port=")
	port, _, _ := strings.Cut(after, "\n")
	udp, err := stack.ListenUDPAddrPort(target)
	if err != nil {
		t.Fatal(err)
	}
	defer udp.Close()
	cfg := fmt.Sprintf("[Interface]\nPrivateKey = %s\nAddress = 10.7.0.1/32, fd00:7::1/128\nDNS = 10.7.0.2\n[Peer]\nPublicKey = %s\nEndpoint = 127.0.0.1:%s\nAllowedIPs = 0.0.0.0/0, ::/0\n", base64.StdEncoding.EncodeToString(client.Bytes()), base64.StdEncoding.EncodeToString(peer.PublicKey().Bytes()), port)
	for _, bad := range []string{cfg + "PostUp = echo\n", cfg + "[Peer]\n", cfg + "Endpoint = x:1\n", strings.Replace(cfg, "0.0.0.0/0", "10.8.0.0/16", 1), strings.Replace(cfg, "PrivateKey = ", "PrivateKey = not-a-key", 1)} {
		if _, err := parseWG([]byte(bad), target.Addr()); err == nil {
			t.Fatal("accepted unsupported profile")
		}
	}
	f := filepath.Join(t.TempDir(), "sample.conf")
	opts, err := parseFlags([]string{"-wg", f, "-check-donor"}, io.Discard)
	if err != nil {
		t.Fatal(err)
	}
	offline := strings.Replace(cfg, "127.0.0.1", "example.invalid", 1)
	for _, tc := range []struct {
		input string
		valid bool
	}{
		{offline, true},
		{strings.Replace(offline, "example.invalid", "bad host", 1), false},
		{strings.Replace(offline, ":"+port, ":65536", 1), false},
		{offline + "PreUp = unsupported\n", false},
		{strings.Replace(offline, "0.0.0.0/0", "10.8.0.0/16", 1), false},
	} {
		if err := os.WriteFile(f, []byte(tc.input), 0600); err != nil {
			t.Fatal(err)
		}
		var log bytes.Buffer
		err := run(t.Context(), profile{h3: target}, opts, &log, &log)
		if (err == nil) != tc.valid || log.Len() != 0 {
			t.Fatal("offline profile check made a request, accepted an invalid profile or wrote data")
		}
	}
	p, err := parseWG([]byte(cfg), target.Addr())
	if err != nil {
		t.Fatal(err)
	}
	endpoint := netip.MustParseAddrPort("127.0.0.1:" + port)
	a, err := p.connect(endpoint, target)
	if err != nil {
		t.Fatal(err)
	}
	defer a.Close()
	udp.SetDeadline(time.Now().Add(4 * time.Second))
	a.SetDeadline(time.Now().Add(4 * time.Second))
	if _, err := a.WriteTo([]byte("out"), a.target); err != nil {
		t.Fatal(err)
	}
	b := make([]byte, 64)
	n, src, err := udp.ReadFrom(b)
	if err != nil || string(b[:n]) != "out" {
		t.Fatalf("wireguard outbound: %v", err)
	}
	if _, err := udp.WriteTo([]byte("in"), src); err != nil {
		t.Fatal(err)
	}
	n, _, err = a.ReadFrom(b)
	if err != nil || string(b[:n]) != "in" {
		t.Fatalf("wireguard inbound: %v", err)
	}
	a.retire()
	if a.active.Load() != nil {
		t.Fatal("retired WireGuard stack still referenced")
	}
	if _, err := p.resolve(t.Context()); err == nil {
		t.Fatal("production parser accepted loopback")
	}
}

const gateProfile = "# FSR-VPNGate 8.8.8.8\nclient\ndev tun\nproto tcp\nremote 8.8.8.8 443\ncipher AES-128-CBC\ndata-ciphers AES-128-CBC\nauth SHA1\nresolv-retry infinite\nnobind\npersist-key\npersist-tun\nverb 3\n<ca>\nfixture\n</ca>\n<cert>\ncert\n</cert>\n<key>\nfixture-key\n</key>\n"

func TestOVPNProfile(t *testing.T) {
	profile := gateProfile
	for _, proto := range []string{"tcp", "udp"} {
		input := strings.Replace(profile, "proto tcp", "proto "+proto, 1)
		if proto == "tcp" {
			input = strings.ReplaceAll(input, "\n", "\r\n")
		}
		parsed, err := parseOVPN([]byte(input))
		if err != nil || parsed.Remotes[0].Network != proto || parsed.Cipher != "AES-128-CBC" ||
			len(parsed.Ciphers) != 1 || parsed.Ciphers[0] != parsed.Cipher || parsed.Auth != "SHA1" {
			t.Fatalf("catalogue %s: %v", proto, err)
		}
	}
	for _, bad := range []string{profile + "up /bin/sh\n", profile + "key /tmp/file\n", profile + "remote 9.9.9.9 80\n", strings.ReplaceAll(profile, "8.8.8.8", "192.168.0.1"), strings.Replace(profile, "8.8.8.8", "1.1.1.1", 1), "remote 8.8.8.8 443\n"} {
		if _, err := parseOVPN([]byte(bad)); err == nil || strings.Contains(err.Error(), "fixture-key") {
			t.Fatal("unsafe OpenVPN input or error")
		}
	}
	path := filepath.Join(t.TempDir(), "bad.ovpn")
	if err := os.WriteFile(path, []byte(profile), 0600); err != nil {
		t.Fatal(err)
	}
	warp, _ := testProfile(t)
	if _, err := warp.openVPN(t.Context(), &attempt{options: options{ovpn: []string{path}, ovpnRoute: "direct"}}); err == nil {
		t.Fatal("accepted invalid certificates")
	}
}

func TestVPNPacketBridge(t *testing.T) {
	ctx, cancel := context.WithTimeout(t.Context(), 3*time.Second)
	defer cancel()
	x, y := net.Pipe()
	defer x.Close()
	defer y.Close()
	target := netip.MustParseAddrPort("10.9.0.2:443")
	local := netip.MustParseAddr("10.9.0.1")
	a, err := vpnFlow(ctx, x, func() { x.Close() }, local, 1500, target)
	if err != nil {
		t.Fatal(err)
	}
	defer a.Close()
	a.SetDeadline(time.Now().Add(time.Second))
	y.SetDeadline(time.Now().Add(time.Second))
	if _, err := a.WriteTo([]byte("hello"), a.target); err != nil {
		t.Fatal(err)
	}
	buf := make([]byte, 1500)
	n, err := y.Read(buf)
	if err != nil || n != 33 || string(buf[28:n]) != "hello" {
		t.Fatalf("bad outbound IP packet: %v", err)
	}
	// Reflect a UDP/IPv4 packet, preserving the IP and UDP checksums.
	for i := 0; i < 4; i++ {
		buf[12+i], buf[16+i] = buf[16+i], buf[12+i]
	}
	for i := 0; i < 2; i++ {
		buf[20+i], buf[22+i] = buf[22+i], buf[20+i]
	}
	if _, err := y.Write(buf[:n]); err != nil {
		t.Fatal(err)
	}
	n, _, err = a.ReadFrom(buf)
	if err != nil || string(buf[:n]) != "hello" {
		t.Fatalf("bad inbound packet: %v", err)
	}
	a.retire()
	if _, err := y.Read(buf); err == nil {
		t.Fatal("OpenVPN flow still active")
	}
}
