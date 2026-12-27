package main

import (
	"bytes"
	"crypto/rand"
	"crypto/rsa"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/pem"
	"fmt"
	"io"
	"math/big"
	"net"
	"net/netip"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// All addresses, certificates and servers live only inside the disposable
// network namespace in warp-cli.yml. No credentials or public VPNs required.
type labCredentials struct {
	dir                                     string
	save                                    func(string, []byte) string
	authority, cert, key, client, clientKey []byte
}

func newCredentials(t *testing.T) labCredentials {
	t.Helper()
	ifaces, err := net.Interfaces()
	if err != nil || len(ifaces) != 1 || ifaces[0].Name != "lo" {
		t.Fatal("expected an isolated loopback device")
	}
	dir := t.TempDir()
	save := func(name string, b []byte) string {
		t.Helper()
		path := filepath.Join(dir, name)
		if err := os.WriteFile(path, b, 0600); err != nil {
			t.Fatal(err)
		}
		return path
	}
	var ca *x509.Certificate
	var signer *rsa.PrivateKey
	issue := func(name string, usage x509.ExtKeyUsage) ([]byte, []byte) {
		t.Helper()
		k, err := rsa.GenerateKey(rand.Reader, 2048)
		if err != nil {
			t.Fatal(err)
		}
		c := &x509.Certificate{SerialNumber: big.NewInt(int64(usage) + 1), Subject: pkix.Name{CommonName: name},
			NotBefore: time.Now().Add(-time.Hour), NotAfter: time.Now().Add(time.Hour),
			BasicConstraintsValid: true, KeyUsage: x509.KeyUsageDigitalSignature}
		if ca == nil {
			c.IsCA = true
			c.KeyUsage |= x509.KeyUsageCertSign
			ca, signer = c, k
		} else {
			c.ExtKeyUsage = []x509.ExtKeyUsage{usage}
			c.KeyUsage |= x509.KeyUsageKeyEncipherment
		}
		der, err := x509.CreateCertificate(rand.Reader, c, ca, &k.PublicKey, signer)
		cert := pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: must(t, der, err)})
		return cert, pem.EncodeToMemory(&pem.Block{Type: "RSA PRIVATE KEY", Bytes: x509.MarshalPKCS1PrivateKey(k)})
	}
	authority, _ := issue("lab", x509.ExtKeyUsageAny)
	cert, key := issue("server", x509.ExtKeyUsageServerAuth)
	client, clientKey := issue("fsrlab", x509.ExtKeyUsageClientAuth)
	return labCredentials{dir, save, authority, cert, key, client, clientKey}
}

// Synthesize the public profile shape without using any real VPN Gate key.
// The hub will have only a password account for this client, not a matching
// certificate user. Certificate-only login must reach AUTH_FAILED first.
func (k labCredentials) gateClient(t *testing.T) labCredentials {
	t.Helper()
	key, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		t.Fatal(err)
	}
	leaf := &x509.Certificate{
		SerialNumber: big.NewInt(99), Subject: pkix.Name{CommonName: "VPNGateClientCert"},
		NotBefore: time.Now().Add(-time.Hour), NotAfter: time.Now().Add(time.Hour),
		KeyUsage: x509.KeyUsageDigitalSignature, ExtKeyUsage: []x509.ExtKeyUsage{x509.ExtKeyUsageClientAuth},
	}
	der, err := x509.CreateCertificate(rand.Reader, leaf, leaf, &key.PublicKey, key)
	k.client = pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: must(t, der, err)})
	k.clientKey = pem.EncodeToMemory(&pem.Block{Type: "RSA PRIVATE KEY", Bytes: x509.MarshalPKCS1PrivateKey(key)})
	return k
}

func (k labCredentials) profile(name string, port int) string {
	profile := fmt.Sprintf("# FSR-VPNGate 1.0.0.1\nclient\ndev tun\nproto tcp\nremote 1.0.0.1 %d\nresolv-retry infinite\nnobind\npersist-key\npersist-tun\ncipher AES-128-CBC\ndata-ciphers AES-128-CBC\nauth SHA1\nverb 3\nremote-cert-tls server\n<ca>\n%s</ca>\n<cert>\n%s</cert>\n<key>\n%s</key>\n", port, k.authority, k.client, k.clientKey)
	return k.save(name+".ovpn", []byte(strings.ReplaceAll(profile, "\n", "\r\n")))
}

func (k labCredentials) startOpenVPN(t *testing.T, suite string) {
	t.Helper()
	log := filepath.Join(k.dir, "openvpn.log")
	// The public-looking address is assigned to lo by the test runner. Private
	// addresses are correctly refused by the production catalogue validator.
	args := []string{"--dev", "tun", "--topology", "subnet", "--disable-dco",
		"--local", "1.0.0.1", "--port", "1194", "--proto", "tcp-server", "--server", "10.29.41.0", "255.255.255.0",
		"--dh", "none", "--ca", k.save("ca.crt", k.authority), "--cert", k.save("server.crt", k.cert), "--key", k.save("server.key", k.key),
		"--data-ciphers", "AES-128-CBC", "--data-ciphers-fallback", "AES-128-CBC", "--auth", "SHA1",
		"--duplicate-cn", "--verb", "3", "--log", log}
	if suite != "" {
		args = append(args, "--tls-version-min", "1.2", "--tls-version-max", "1.2", "--tls-cipher", suite)
	}
	srv := exec.CommandContext(t.Context(), "openvpn", args...)
	if err := srv.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { srv.Process.Kill(); srv.Wait() })
	for end := time.Now().Add(6 * time.Second); ; {
		b, _ := os.ReadFile(log)
		if bytes.Contains(b, []byte("Initialization Sequence Completed")) {
			break
		}
		if time.Now().After(end) {
			t.Fatal("isolated OpenVPN server did not become ready")
		}
		time.Sleep(50 * time.Millisecond)
	}
}

func TestLinuxOpenVPN(t *testing.T) {
	if os.Getenv("FSR_TUN_LAB") != "1" {
		t.Skip("requires the isolated OpenVPN lab")
	}
	k := newCredentials(t)
	k.startOpenVPN(t, "")
	bad := k.save("bad.ovpn", []byte("invalid"))
	for _, scenario := range []string{"direct", "auto", "warp", "auto-fallback"} {
		t.Run(scenario, func(t *testing.T) {
			route := scenario
			l := newLabAt(t, true, net.IPv4(10, 29, 41, 1))
			port, wantH3 := 1194, int32(1)
			var gate *labGate
			if route != "direct" {
				// No kernel listener exists at port 2443. Only the first private
				// CONNECT-IP stack can reach this simulated remote.
				port, wantH3 = 2443, 2
				gate = &labGate{addr: netip.MustParseAddrPort("1.0.0.1:2443"), closed: make(chan struct{})}
				ctx := t.Context()
				gate.accept = func(c net.Conn) {
					if route == "auto" {
						// Reproduce a slow overseas TLS setup beyond BOTH old cutoffs.
						select {
						case <-time.After(8 * time.Second):
						case <-ctx.Done():
							return
						}
					}
					upstream, err := (&net.Dialer{}).DialContext(ctx, "tcp4", "1.0.0.1:1194")
					if err != nil {
						return
					}
					defer upstream.Close()
					go func() { io.Copy(upstream, c); upstream.Close() }()
					io.Copy(c, upstream)
				}
				if scenario == "auto-fallback" {
					// Nothing listens on 1194 inside the private stack. The
					// kernel listener is reachable only by a fresh direct dial.
					port, route = 1194, "auto"
				}
				l.bootstrap.Store(gate)
			}
			// Exercise the real inline profile reader, CBC/SHA1 OpenVPN server,
			// PUSH_REPLY, userspace UDP, QUIC migration and direct HTTPS trace.
			path := k.profile(scenario, port)
			args := []string{"-v", "-ovpn-route", route, "-expect", "NL", "-timeout", "20s"}
			for range 5 {
				args = append(args, "-ovpn", bad)
			}
			o, err := parseFlags(append(args, "-ovpn", path), io.Discard)
			if err != nil {
				t.Fatal(err)
			}
			var out, log bytes.Buffer
			if err = run(t.Context(), l.p, o, &out, &log); err != nil {
				t.Fatal(reason(err))
			}
			checkEvents(t, log.String(), "quic_dial type=ok attempt=6", "quic_migrate type=switched_local attempt=6",
				"quic_migrate type=ok attempt=6", "trace type=ok attempt=6")
			initial, _ := l.initial.Load().(string)
			if !strings.HasPrefix(initial, "10.29.41.") || strings.HasPrefix(initial, "10.29.41.1:") || !l.directSeen.Load() || l.earlyData.Load() ||
				l.traces.Load() != 1 || l.h3.Load() != wantH3 || out.String() != "transport=h3 migrated=true loc=NL colo=AMS warp=on\n" {
				t.Fatal("trace did not traverse the same migrated connection")
			}
			if gate != nil {
				select {
				case <-gate.closed:
				case <-time.After(2 * time.Second):
					t.Fatal("temporary WARP still active after migration")
				}
			}
		})
	}
}

// Exercise the three exact TLS 1.2 suites through ovpn.Dial, not just a
// tls.Config inspection. A real PUSH_REPLY and a UDP exchange must follow.
func TestLinuxOpenVPNRSA(t *testing.T) {
	if os.Getenv("FSR_TUN_LAB") != "1" {
		t.Skip("requires the isolated OpenVPN lab")
	}
	for _, suite := range []string{"AES128-GCM-SHA256", "AES128-SHA", "AES256-SHA"} {
		t.Run(suite, func(t *testing.T) {
			k := newCredentials(t)
			k.startOpenVPN(t, suite)
			path := k.profile("legacy", 1194)
			l := newLabAt(t, true, net.IPv4(10, 29, 41, 1))
			args := []string{"-ovpn", path, "-v", "-expect", "NL", "-timeout", "6s"}
			o, err := parseFlags(args, io.Discard)
			if err != nil {
				t.Fatal(err)
			}
			var out, log bytes.Buffer
			if err = run(t.Context(), l.p, o, &out, &log); err == nil || out.Len() != 0 || l.h3.Load() != 0 {
				t.Fatal("default unexpectedly allowed static RSA")
			}
			checkEvents(t, log.String(), "ovpn_dial type=reset_ok", "ovpn_tls")
			if strings.Contains(log.String(), "ovpn_push") {
				t.Fatal("unexpected handshake success")
			}
			log.Reset()
			o, err = parseFlags(append(args, "-ovpn-tls12-rsa"), io.Discard)
			if err != nil {
				t.Fatal(err)
			}
			// A compatibility offer never changes who is trusted. Deliberately
			// put an unrelated leaf in the root pool of this copy.
			untrusted := k
			untrusted.authority = k.client
			rejected := o
			rejected.ovpn = []string{untrusted.profile("wrong-root", 1194)}
			if err = run(t.Context(), l.p, rejected, &out, &log); err == nil || out.Len() != 0 || l.h3.Load() != 0 {
				t.Fatal("accepted untrusted server in compatibility mode")
			}
			checkEvents(t, log.String(), "ovpn_tls type=unknown_ca")
			log.Reset()
			err = run(t.Context(), l.p, o, &out, &log)
			checkEvents(t, log.String())
			if err != nil || !l.directSeen.Load() || l.earlyData.Load() || l.traces.Load() != 1 {
				t.Fatalf("RSA opt-in: %s\n%s", reason(err), log.String())
			}
			checkEvents(t, log.String(), "ovpn_tls type=tls12_rsa_ok", "ovpn_push type=reply_received", "ovpn_flow type=ok", "quic_migrate type=switched_local", "quic_migrate type=ok", "trace type=ok")
		})
	}
}
