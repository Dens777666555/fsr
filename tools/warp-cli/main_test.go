package main

import (
	"bytes"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"encoding/base64"
	"encoding/json"
	"encoding/pem"
	"errors"
	"io"
	"math/big"
	"net/netip"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestFlags(t *testing.T) {
	for _, args := range [][]string{
		{"-transport", "h1"}, {"-timeout", "0"}, {"-expect", "USA"},
		{"-donor", "127.0.0.1:1", "-transport", "h2"},
		{"-donor", ""}, {"-donor", "user:secret@127.0.0.1:1080"}, {"-donor", "127.0.0.1:0"},
	} {
		if _, err := parseFlags(args, io.Discard); err == nil || strings.Contains(err.Error(), "secret") {
			t.Errorf("unexpected validation result: %v", err)
		}
	}
	o, err := parseFlags([]string{"-donor", "127.0.0.1:1080", "-expect", "nl"}, io.Discard)
	if err != nil || o.transport != "h3" || o.expect != "NL" {
		t.Fatalf("donor must lock h3: %v", err)
	}
}

func TestTrace(t *testing.T) {
	for _, status := range []string{"on", "plus"} {
		got, err := parseTrace(strings.NewReader("ip=192.0.2.1\r\ncolo=AMS\r\nwarp=" + status + "\r\nloc=NL"))
		if err != nil || got != (observation{"NL", "AMS", status}) {
			t.Errorf("unexpected trace %+v: %v", got, err)
		}
	}
	for _, raw := range []string{
		"loc=NL\ncolo=AMS\nwarp=off", "loc=NL\ncolo=AMS", "warp=on\ncolo=AMS",
		"loc=NL\nwarp=on", "loc=NL\nloc=US\ncolo=AMS\nwarp=on",
		"loc=US\ncolo=123\nwarp=on", "loc=ZZZZ\ncolo=ABC\nwarp=on",
		"loc=NL\ncolo=AMS\nwarp=on\n" + strings.Repeat("a", 8192),
	} {
		if _, err := parseTrace(strings.NewReader(raw)); !errors.Is(err, errTrace) {
			t.Errorf("bad trace accepted or wrong error: %v", err)
		}
	}
}

func must[T any](t *testing.T, v T, err error) T {
	t.Helper()
	if err != nil {
		t.Fatal(err)
	}
	return v
}

// Generate all credentials for the loopback lab at runtime.
func testProfile(t *testing.T) (profile, tls.Certificate) {
	t.Helper()
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	client, err := x509.MarshalECPrivateKey(must(t, key, err))
	cfg := map[string]string{
		"private_key": base64.StdEncoding.EncodeToString(must(t, client, err)),
		"ipv4":        "172.16.0.2", "endpoint_v4": "192.0.2.1",
	}
	server, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	pub, err := x509.MarshalPKIXPublicKey(&must(t, server, err).PublicKey)
	cfg["endpoint_pub_key"] = string(pem.EncodeToMemory(&pem.Block{Type: "PUBLIC KEY", Bytes: must(t, pub, err)}))
	raw, err := json.Marshal(cfg)
	path := filepath.Join(t.TempDir(), "config.json")
	if err := os.WriteFile(path, must(t, raw, err), 0600); err != nil {
		t.Fatal(err)
	}
	p, err := loadProfile(path)
	if err != nil {
		t.Fatal(err)
	}
	if p.h2 != netip.MustParseAddrPort("162.159.198.2:443") || p.h3 != netip.MustParseAddrPort("192.0.2.1:443") {
		t.Fatal("unexpected WARP endpoints")
	}
	cert := &x509.Certificate{
		SerialNumber: big.NewInt(2), DNSNames: []string{"one.one.one.one"},
		NotBefore: time.Now().Add(-time.Hour), NotAfter: time.Now().Add(time.Hour),
	}
	der, err := x509.CreateCertificate(rand.Reader, cert, cert, &server.PublicKey, server)
	leaf, err := x509.ParseCertificate(must(t, der, err))
	p.traceRoots = x509.NewCertPool()
	p.traceRoots.AddCert(must(t, leaf, err))
	return p, tls.Certificate{Certificate: [][]byte{der}, PrivateKey: server, Leaf: leaf}
}

func TestProfile(t *testing.T) {
	p, server := testProfile(t)
	_, other := testProfile(t)
	if err := p.tls.VerifyConnection(tls.ConnectionState{PeerCertificates: []*x509.Certificate{server.Leaf}}); err != nil {
		t.Fatal(err)
	}
	for _, chain := range [][]*x509.Certificate{nil, {other.Leaf, server.Leaf}} {
		if err := p.tls.VerifyConnection(tls.ConnectionState{PeerCertificates: chain}); !errors.Is(err, errPeer) {
			t.Error("did not check the leaf key")
		}
	}
	path := filepath.Join(t.TempDir(), "bad.json")
	data := []byte(`{"ipv4":"172.16.0.2","endpoint_v4":"192.0.2.1","private_key":"testsecret!"}`)
	if err := os.WriteFile(path, data, 0600); err != nil {
		t.Fatal(err)
	}
	if _, err := loadProfile(path); err == nil || strings.Contains(err.Error(), "testsecret") {
		t.Fatal("invalid key accepted or disclosed")
	}
	after, err := os.ReadFile(path)
	if !bytes.Equal(data, must(t, after, err)) {
		t.Fatal("profile changed")
	}
}
