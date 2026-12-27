package main

import (
	"bytes"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/pem"
	"fmt"
	"io"
	"math/big"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// All addresses, certificates and servers live only inside the disposable
// network namespace in warp-cli.yml. No credentials or public VPNs required.
func TestLinuxOpenVPN(t *testing.T) {
	if os.Getenv("FSR_TUN_LAB") != "1" {
		t.Skip("requires the isolated OpenVPN lab")
	}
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
	var signer *ecdsa.PrivateKey
	issue := func(name string, usage x509.ExtKeyUsage) ([]byte, []byte) {
		t.Helper()
		k, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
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
		}
		der, err := x509.CreateCertificate(rand.Reader, c, ca, &k.PublicKey, signer)
		cert := pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: must(t, der, err)})
		b, err := x509.MarshalPKCS8PrivateKey(k)
		return cert, pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: must(t, b, err)})
	}
	authority, _ := issue("lab", x509.ExtKeyUsageAny)
	cert, key := issue("server", x509.ExtKeyUsageServerAuth)
	client, clientKey := issue("client", x509.ExtKeyUsageClientAuth)
	log := filepath.Join(dir, "openvpn.log")
	// The public-looking address is assigned to lo by the test runner. Private
	// addresses are correctly refused by the production catalogue validator.
	srv := exec.CommandContext(t.Context(), "openvpn", "--dev", "tun", "--topology", "subnet", "--disable-dco",
		"--local", "1.0.0.1", "--port", "1194", "--proto", "tcp-server", "--server", "10.29.41.0", "255.255.255.0",
		"--dh", "none", "--ca", save("ca.crt", authority), "--cert", save("server.crt", cert), "--key", save("server.key", key),
		"--verb", "3", "--log", log)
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
	// Exercise the unmodified catalogue file reader, OpenVPN client, user-space
	// UDP, QUIC migration and HTTPS trace. Only candidate four is usable.
	profile := fmt.Sprintf("# FSR-VPNGate 1.0.0.1\nclient\ndev tun\nproto tcp\nremote 1.0.0.1 1194\nnobind\nremote-cert-tls server\n<ca>\n%s</ca>\n<cert>\n%s</cert>\n<key>\n%s</key>\n", authority, client, clientKey)
	l := newLabAt(t, true, net.IPv4(10, 29, 41, 1))
	bad := save("bad.ovpn", []byte("invalid"))
	o, err := parseFlags([]string{"-ovpn", bad, "-ovpn", bad, "-ovpn", bad, "-ovpn", save("last.ovpn", []byte(profile)), "-expect", "NL", "-timeout", "7s"}, io.Discard)
	if err != nil {
		t.Fatal(err)
	}
	var out bytes.Buffer
	if err = run(t.Context(), l.p, o, &out, io.Discard); err != nil {
		t.Fatal(reason(err))
	}
	initial, _ := l.initial.Load().(string)
	if !strings.HasPrefix(initial, "10.29.41.") || strings.HasPrefix(initial, "10.29.41.1:") || !l.directSeen.Load() || l.earlyData.Load() ||
		l.traces.Load() != 1 || l.h3.Load() != 1 || out.String() != "transport=h3 migrated=true loc=NL colo=AMS warp=on\n" {
		t.Fatal("trace did not traverse the same migrated connection")
	}
}
