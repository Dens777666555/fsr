package main

import (
	"bytes"
	"context"
	"crypto/ecdh"
	"crypto/rand"
	"crypto/tls"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/netip"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/metacubex/mipstack"
	"golang.zx2c4.com/wireguard/conn"
	"golang.zx2c4.com/wireguard/device"
	"golang.zx2c4.com/wireguard/tun/netstack"
)

func TestAWGFlags(t *testing.T) {
	o, err := parseFlags([]string{"-awg"}, io.Discard)
	if err != nil || !o.awg || o.tun != "usque0" || o.config != "awg.json" || o.migrated() || o.timeout != 45*time.Second {
		t.Fatal("bad AWG defaults")
	}
	o, err = parseFlags([]string{"-awg", "-status-file", "trace.cache"}, io.Discard)
	if err != nil || o.tun != "usque0" || o.status != "trace.cache" {
		t.Fatal("default AWG TUN with trace cache")
	}
	profile, err := filepath.Abs("custom.json")
	if err != nil {
		t.Fatal(err)
	}
	for _, extra := range [][]string{
		{"-status-file", "config.json"}, {"-config", "custom.json", "-status-file", profile},
		{"-config", "custom.json", "-status-file", "awg.json"}, {"-tun", ""},
		{"-donor", "127.0.0.1:1"}, {"-wg", "x"}, {"-ovpn", "x"}, {"-sni", "example.com"}, {"-port", "500"}, {"-endpoint", "1.1.1.1"}, {"-config", "/opt/etc/usque/config.json"}, {"-status-file", "awg.json", "-tun", "usque0"}, {"-transport", "h3"}, {"-check-donor"}, {"-expect", "NL"},
	} {
		if _, err := parseFlags(append([]string{"-awg"}, extra...), io.Discard); err == nil {
			t.Fatalf("accepted %s", extra[0])
		}
	}
}

type awgRoundTrip func(*http.Request) (*http.Response, error)

func (f awgRoundTrip) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }

func TestAWGRegistration(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "awg.json")
	secret := "private-response-must-not-be-saved"
	calls := 0
	client := registrationClient()
	peer, err := ecdh.X25519().GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	pub := base64.StdEncoding.EncodeToString(peer.PublicKey().Bytes())
	var sent string
	client.Transport = awgRoundTrip(func(r *http.Request) (*http.Response, error) {
		calls++
		if r.Method != "POST" || r.URL.String() != registerURL || r.Header.Get("CF-Client-Version") == "" {
			t.Fatal("unsafe target")
		}
		var data map[string]string
		if json.NewDecoder(r.Body).Decode(&data) != nil || data["tunnel_type"] != "wireguard" || data["key_type"] != "curve25519" || data["tos"] == "" || data["private_key"] != "" || len(data) != 10 {
			t.Fatal("unexpected registration")
		}
		sent = data["key"]
		body := fmt.Sprintf(`{"config":{"interface":{"addresses":{"v4":"172.16.0.2"}},"peers":[{"public_key":%q}]},"tunnel_type":"wireguard","key":%q,"token":%q}`, pub, sent, secret)
		return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(body))}, nil
	})
	keys, err := awgProfile(t.Context(), path, client)
	if err != nil || keys.local.String() != "172.16.0.2" || keys.public != hex.EncodeToString(peer.PublicKey().Bytes()) {
		t.Fatal("profile registration failed", err)
	}
	raw, err := hex.DecodeString(keys.private)
	k, err := ecdh.X25519().NewPrivateKey(must(t, raw, err))
	if base64.StdEncoding.EncodeToString(must(t, k, err).PublicKey().Bytes()) != sent {
		t.Fatal("sent the wrong key")
	}
	b, err := os.ReadFile(path)
	if err != nil || bytes.Contains(b, []byte(secret)) {
		t.Fatal("leaked API response")
	}
	st, err := os.Stat(path)
	if err != nil || runtime.GOOS != "windows" && st.Mode().Perm() != 0600 {
		t.Fatal("unsafe mode")
	}
	loaded, err := awgProfile(t.Context(), path, client)
	if err != nil || loaded != keys || calls != 1 {
		t.Fatal("registered more than once")
	}
	if runtime.GOOS != "windows" {
		link := filepath.Join(dir, "link")
		if os.Symlink(path, link) != nil {
			t.Fatal("link")
		}
		if _, err = awgProfile(t.Context(), link, client); err == nil {
			t.Fatal("trusted a symlink")
		}
		if os.Chmod(path, 0644) != nil {
			t.Fatal("chmod")
		}
		if _, err = awgProfile(t.Context(), path, client); err == nil {
			t.Fatal("accepted public file")
		}
		if os.Chmod(path, 0600) != nil {
			t.Fatal("chmod")
		}
	}
	if os.WriteFile(path, []byte("bad"), 0600) != nil {
		t.Fatal("fixture")
	}
	if _, err = awgProfile(t.Context(), path, client); err == nil || calls != 1 {
		t.Fatal("replaced malformed configuration")
	}
}

func TestAWGRegistrationFailures(t *testing.T) {
	for _, code := range []int{200, 302, 429} {
		dir := t.TempDir()
		calls := 0
		c := registrationClient()
		c.Transport = awgRoundTrip(func(r *http.Request) (*http.Response, error) {
			calls++
			return &http.Response{Header: http.Header{"Location": {"https://example.invalid/"}}, StatusCode: code, Body: io.NopCloser(strings.NewReader("secret"))}, nil
		})
		_, err := awgProfile(t.Context(), filepath.Join(dir, "awg.json"), c)
		entries, readErr := os.ReadDir(dir)
		if !errors.Is(err, errRegistration) || calls != 1 || readErr != nil || len(entries) != 0 || reason(err) != "awg_registration_failed" {
			t.Fatal("unsafe failure", code)
		}
	}
}

func TestAWGDatagrams(t *testing.T) {
	sink, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1)})
	if err != nil {
		t.Fatal(err)
	}
	defer sink.Close()
	for _, enabled := range []bool{true, false} {
		bind := &peerBind{peer: sink.LocalAddr().(*net.UDPAddr).AddrPort(), awg: enabled}
		if _, _, err = bind.Open(0); err != nil {
			t.Fatal(err)
		}
		defer bind.Close()
		ep, err := bind.ParseEndpoint(bind.peer.String())
		if err != nil {
			t.Fatal(err)
		}
		for _, kind := range []byte{1, 2, 3, 4, 1} {
			pkt := make([]byte, device.MessageInitiationSize)
			pkt[0] = kind
			if err := bind.Send([][]byte{pkt}, ep); err != nil {
				t.Fatal(err)
			}
			count := 0
			if enabled && kind == 1 {
				count = 4
			}
			buf := make([]byte, 256)
			sink.SetReadDeadline(time.Now().Add(time.Second))
			for i := 0; i <= count; i++ {
				n, _, err := sink.ReadFromUDP(buf)
				if err != nil {
					t.Fatal("missing packet", i)
				}
				if i < count {
					if n < 40 || n > 70 || buf[0] < 128 {
						t.Fatal("bad junk packet", n)
					}
				} else if !bytes.Equal(buf[:n], pkt) {
					t.Fatal("modified WireGuard message")
				}
			}
		}
	}
}

func TestAWGEndpointSelection(t *testing.T) {
	pool := awgEndpoints()
	seen := map[netip.AddrPort]bool{}
	_, err := selectAWG(t.Context(), pool, func(ctx context.Context, addr netip.AddrPort) (*awgSession, error) {
		if _, ok := ctx.Deadline(); !ok || seen[addr] {
			t.Fatal("unbounded or duplicate attempt")
		}
		seen[addr] = true
		if len(seen) == 19 {
			return &awgSession{}, nil
		}
		return nil, errTrace
	})
	if err != nil || len(pool) != 20 || len(seen) != 19 {
		t.Fatal("did not stop at first success")
	}
	seen[pool[19]] = true
	for _, ip := range []string{"162.159.192.1", "162.159.192.2", "162.159.193.1", "188.114.96.1", "188.114.97.1"} {
		for _, port := range []uint16{2408, 500, 1701, 4500} {
			if !seen[netip.AddrPortFrom(netip.MustParseAddr(ip), port)] {
				t.Fatal("missing pair")
			}
		}
	}
	ctx, cancel := context.WithCancel(t.Context())
	calls := 0
	_, err = selectAWG(ctx, pool, func(context.Context, netip.AddrPort) (*awgSession, error) { calls++; cancel(); return nil, errTrace })
	if !errors.Is(err, context.Canceled) || calls != 1 {
		t.Fatal("ignored cancel")
	}
}

// Two real WireGuard peers and an HTTPS trace endpoint, all on loopback.
func awgLab(t *testing.T) (*awgSession, profile, *atomic.Int32) {
	t.Helper()
	trace, cert := testProfile(t)
	client, err := ecdh.X25519().GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	peer, err := ecdh.X25519().GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	keys := wgProfile{local: trace.local, private: hex.EncodeToString(client.Bytes()), public: hex.EncodeToString(peer.PublicKey().Bytes())}
	target := netip.MustParseAddrPort("1.1.1.1:443")
	tun, stack, err := netstack.CreateNetTUN([]netip.Addr{target.Addr()}, nil, mtu)
	if err != nil {
		t.Fatal(err)
	}
	server := device.NewDevice(tun, conn.NewDefaultBind(), device.NewLogger(device.LogLevelSilent, ""))
	t.Cleanup(server.Close)
	if server.IpcSet(fmt.Sprintf("private_key=%s\npublic_key=%s\nallowed_ip=%s/32\n", hex.EncodeToString(peer.Bytes()), hex.EncodeToString(client.PublicKey().Bytes()), keys.local)) != nil || server.Up() != nil {
		t.Fatal("server startup")
	}
	state, err := server.IpcGet()
	if err != nil {
		t.Fatal("server status")
	}
	_, after, _ := strings.Cut(state, "listen_port=")
	port, _, _ := strings.Cut(after, "\n")
	listener, err := stack.ListenTCPAddrPort(target)
	if err != nil {
		t.Fatal(err)
	}
	count := new(atomic.Int32)
	api := &http.Server{Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		count.Add(1)
		if r.URL.Path != "/cdn-cgi/trace" {
			w.WriteHeader(404)
			return
		}
		io.WriteString(w, "loc=NL\ncolo=AMS\nwarp=on\n")
	}), ReadHeaderTimeout: time.Second}
	tlsListener := tls.NewListener(listener, &tls.Config{Certificates: []tls.Certificate{cert}, MinVersion: tls.VersionTLS12})
	go api.Serve(tlsListener)
	t.Cleanup(func() { api.Close(); listener.Close() })
	ctx, cancel := context.WithTimeout(t.Context(), 4*time.Second)
	defer cancel()
	s, err := tryAWG(ctx, keys, netip.MustParseAddrPort("127.0.0.1:"+port), trace)
	if err != nil || s.exit.loc != "NL" || count.Load() != 1 {
		t.Fatal("AWG handshake/trace failed", err)
	}
	t.Cleanup(s.dev.Close)
	return s, trace, count
}

func TestAWGHandoff(t *testing.T) {
	session, trace, count := awgLab(t)
	stack, err := mipstack.New(mipstack.Config{LocalAddresses: []netip.Prefix{netip.PrefixFrom(trace.local, 32)}, MTU: mtu})
	if err != nil || stack.Start() != nil {
		t.Fatal("stack")
	}
	defer stack.Close()
	o := options{tun: "usque0", status: filepath.Join(t.TempDir(), "usque-loc")}
	o.openTun = func(name string, local netip.Addr) (*tunDevice, error) {
		if name != "usque0" || local != trace.local {
			return nil, errTun
		}
		return &tunDevice{testTun{stack}, 77}, nil
	}
	stop := runAWGLab(t, o, session, trace.local)
	ctx, cancel := context.WithTimeout(t.Context(), 3*time.Second)
	defer cancel()
	exit, err := trace.observe(ctx, stack)
	if err != nil || exit.loc != "NL" || count.Load() != 2 {
		t.Fatal("traffic failed after handoff", err)
	}
	stop()
}

func runAWGLab(t *testing.T, o options, s *awgSession, local netip.Addr) func() {
	t.Helper()
	ctx, cancel := context.WithCancel(t.Context())
	t.Cleanup(cancel)
	done := make(chan error, 1)
	go func() { done <- o.serveAWG(ctx, s, local) }()
	deadline := time.After(3 * time.Second)
	for {
		if data, err := os.ReadFile(o.status); err == nil && strings.Contains(string(data), " usque0:") && strings.HasSuffix(string(data), " NL AMS on\n") {
			break
		}
		select {
		case <-deadline:
			t.Fatal("timed out waiting for status")
		case err := <-done:
			t.Fatal("startup failed", err)
		case <-time.After(10 * time.Millisecond):
		}
	}
	return func() {
		cancel()
		select {
		case <-time.After(2 * time.Second):
			t.Fatal("leaked device")
		case err := <-done:
			if !errors.Is(err, context.Canceled) {
				t.Fatal(err)
			}
		}
		if _, err := os.Stat(o.status); !errors.Is(err, os.ErrNotExist) {
			t.Fatal("stale status")
		}
	}
}
