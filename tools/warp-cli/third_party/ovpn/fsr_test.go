package ovpn

import (
	"bufio"
	"encoding/binary"
	"errors"
	"io"
	"slices"
	"strings"
	"testing"
	"testing/iotest"
)

// Inspect the real key_method_2 payload before TLS, using synthetic inputs.
// Never log the key source, credentials, or server-controlled messages.
func TestFSRKeyMethod2(t *testing.T) {
	for _, tc := range []struct {
		stream, login bool
		proto, mtu    string
	}{
		{true, false, "TCPv4_CLIENT", "1559"},
		{true, true, "TCPv4_CLIENT", "1559"},
		{false, false, "UDPv4", "1557"},
	} {
		cfg := &Config{Cipher: "AES-128-CBC", Ciphers: []string{"AES-128-CBC"}, Auth: "SHA1"}
		if tc.login {
			cfg.Username, cfg.Password = "vpn", "vpn"
		}
		c := &Conn{cfg: cfg, tr: &transport{stream: tc.stream}}
		b, err := c.keyExchange(&keySource{}, cfg.Username, cfg.Password)
		const header = 5 + 48 + 32 + 32
		if err != nil || len(b) < header || binary.BigEndian.Uint32(b) != 0 || b[4] != 2 {
			t.Fatal("invalid method 2 header")
		}
		b = b[header:]
		field := func() string {
			t.Helper()
			if len(b) < 2 {
				t.Fatal("missing auth field")
			}
			n := int(binary.BigEndian.Uint16(b))
			b = b[2:]
			if n == 0 {
				return ""
			}
			if n < 2 || n > len(b) || b[n-1] != 0 {
				t.Fatal("bad auth field length")
			}
			s := string(b[:n-1])
			b = b[n:]
			return s
		}
		options, user, pass, info := field(), field(), field(), field()
		if len(b) != 0 || user != cfg.Username || pass != cfg.Password {
			t.Fatal("unexpected credential encoding")
		}
		if !strings.Contains(options, ",auth SHA1,keysize 128,key-method 2,tls-client") {
			t.Error("missing AES-128 key size")
		}
		if options != "V4,dev-type tun,link-mtu "+tc.mtu+",tun-mtu 1500,proto "+tc.proto+",cipher AES-128-CBC,auth SHA1,keysize 128,key-method 2,tls-client" {
			t.Error("unexpected VPN Gate options")
		}
		lines := strings.Split(info, "\n")
		for _, expected := range []string{"IV_VER=" + Version, "IV_NCP=2", "IV_TCPNL=1", "IV_CIPHERS=AES-128-CBC"} {
			if !slices.Contains(lines, expected) {
				t.Fatal("missing peer info field")
			}
		}
		if strings.Count(info, "IV_CIPHERS=") != 1 || strings.Contains(info, "IV_SSO=") {
			t.Fatal("misleading peer capabilities")
		}
	}
}

func TestFSRLegacyCipherAdvertisement(t *testing.T) {
	// An older export can omit data-ciphers while still specifying cipher.
	c := &Conn{cfg: &Config{Cipher: "AES-128-CBC"}, tr: &transport{}}
	line, _, _ := strings.Cut(strings.SplitN(c.peerInfo(), "IV_CIPHERS=", 2)[1], "\n")
	if !slices.Contains(strings.Split(line, ":"), c.cfg.Cipher) {
		t.Error("legacy cipher missing from peer info")
	}
	c.cfg.Cipher = "AES-256-GCM"
	if !strings.Contains(c.optionsString(), ",keysize 256,") {
		t.Error("key size must follow cipher")
	}
}

func TestFSRAuthResponses(t *testing.T) {
	for _, tc := range []struct {
		msg, reason string
		temp        bool
	}{
		{"AUTH_FAILED", "", false},
		{"AUTH_FAILED,CRV1:R:state:dXNlcg==:text", "CRV1:R:state:dXNlcg==:text", false},
		{"AUTH_FAILED,TEMP[backoff 60]:later", "later", true},
		{"AUTH_FAILED,arbitrary message", "arbitrary message", false},
	} {
		e, ok := errors.AsType[*AuthError](messageError(tc.msg))
		if !ok || e.Temporary != tc.temp || e.Reason != tc.reason {
			t.Fatal("lost typed authentication error")
		}
	}
}

// Control records are NUL-delimited inside TLS. A separately delivered
// suffix must never be interpreted as a bare refusal eligible for a retry.
func TestFSRControlStream(t *testing.T) {
	const records = "INFO_PRE,CR_TEXT:R:prompt\x00AUTH_FAILED,CRV1:R:state:dXNlcg==:text\x00"
	for _, r := range []io.Reader{
		strings.NewReader(records), iotest.OneByteReader(strings.NewReader(records)),
		io.MultiReader(strings.NewReader("INFO_PRE,CR_TEXT:R:prompt\x00AUTH_FAILED"), strings.NewReader(",CRV1:R:state:dXNlcg==:text\x00")),
	} {
		n := negotiation{control: bufio.NewReaderSize(r, maxMessage)}
		first, err := n.readMessage()
		if err != nil || !strings.HasPrefix(first, "INFO_PRE,CR_TEXT:") {
			t.Fatal("lost control notice")
		}
		second, err := n.readMessage()
		e, ok := errors.AsType[*AuthError](messageError(second))
		if err != nil || !ok || !strings.HasPrefix(e.Reason, "CRV1:") {
			t.Fatal("lost challenge suffix")
		}
	}
	for _, input := range []string{"AUTH_FAILED", strings.Repeat("x", maxMessage) + "\x00"} {
		n := negotiation{control: bufio.NewReaderSize(strings.NewReader(input), maxMessage)}
		if _, err := n.readMessage(); err == nil {
			t.Fatal("accepted incomplete or oversized control record")
		}
	}
}
