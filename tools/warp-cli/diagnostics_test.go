package main

import (
	"bytes"
	"context"
	"crypto/tls"
	"crypto/x509"
	"errors"
	"fmt"
	"io"
	"net"
	"net/netip"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"syscall"
	"testing"
	"time"

	"github.com/gen2brain/ovpn"
)

// Tests report only the index of an unexpected line, never its contents.
func checkEvents(t *testing.T, log string, want ...string) {
	t.Helper()
	pattern := regexp.MustCompile(`^stage=(ovpn_parse|ovpn_dial|ovpn_tls|ovpn_push|ovpn_flow|quic_dial|quic_migrate|trace) type=[a-z][a-z0-9_]* attempt=[1-4] elapsed_ms=[0-9]+\n$`)
	var i int
	for line := range strings.Lines(log) {
		i++
		if !pattern.MatchString(line) {
			t.Fatalf("unsafe diagnostic at line %d", i)
		}
	}
	if i == 0 {
		t.Fatal("missing verbose diagnostics")
	}
	for _, event := range want {
		_, tail, ok := strings.Cut(log, "stage="+event+" ")
		if !ok {
			t.Fatalf("missing or out of order: %s", event)
		}
		log = tail
	}
}

func TestVerboseClosedVocabulary(t *testing.T) {
	const private = "client-secret /home/hidden/ovpn 192.0.2.123\nstage=trace type=ok"
	var b bytes.Buffer
	d := &diagnostics{out: &b, start: time.Now(), attempt: 2}
	for _, tc := range []struct {
		err  error
		want resultCode
	}{
		{errors.New(private), "tls_failed"},
		{&ovpn.AuthError{Reason: private}, "auth_failed"},
		{x509.UnknownAuthorityError{}, "unknown_ca"},
		{x509.CertificateInvalidError{Reason: x509.Expired, Detail: private}, "certificate_time"},
		{x509.InsecureAlgorithmError(x509.SHA1WithRSA), "certificate_algorithm"},
		{&net.OpError{Op: "remote error", Err: tls.AlertError(40)}, "handshake_failure"},
		{&net.OpError{Op: "remote error", Err: tls.AlertError(70)}, "protocol_version"},
		{&net.OpError{Op: "remote error", Err: tls.AlertError(42)}, "client_certificate"},
		{&net.OpError{Op: "remote error", Err: errors.New(private)}, "tls_alert"},
		{syscall.ECONNREFUSED, "refused"}, {syscall.ECONNRESET, "reset"},
		{io.ErrUnexpectedEOF, "closed"}, {ovpn.ErrTimeout, "timeout"},
		{context.DeadlineExceeded, "timeout"}, {context.Canceled, "cancelled"},
	} {
		b.Reset()
		// Even a nested failure can include arbitrary server-supplied text.
		d.failed(t.Context(), ovpnTLS, fmt.Errorf("%s: %w", private, tc.err), "tls_failed")
		checkEvents(t, b.String(), "ovpn_tls type="+string(tc.want)+" attempt=2")
	}
	ctx, cancel := context.WithCancelCause(t.Context())
	cancel(context.DeadlineExceeded)
	if failureCode(ctx, net.ErrClosed, "reset_failed") != "timeout" {
		t.Fatal("timer lost")
	}
	b.Reset()
	p := ovpnProgress{diag: d}
	p.advance(ovpn.ResetReceived)
	if p.waiting != ovpnTLS {
		t.Fatal("missing reset")
	}
	p.advance(ovpn.TLS12RSAConnected)
	if p.waiting != ovpnPush || p.fallback != "key_exchange_failed" {
		t.Fatal("missing TLS event")
	}
	p.advance(ovpn.KeyExchangeComplete)
	d.failed(t.Context(), p.waiting, &ovpn.AuthError{Reason: private}, p.fallback)
	checkEvents(t, b.String(), "ovpn_dial type=reset_ok", "ovpn_tls type=tls12_rsa_ok", "ovpn_push type=key_exchange_ok", "ovpn_push type=auth_failed")
}

func TestOpenVPNDiagnostics(t *testing.T) {
	file := filepath.Join(t.TempDir(), "secret-192.0.2.123.ovpn")
	if err := os.WriteFile(file, []byte("auth-user-pass secret\n"), 0600); err != nil {
		t.Fatal(err)
	}
	p, _ := testProfile(t)
	for _, verbose := range []bool{false, true} {
		args := []string{"-ovpn", file + ".missing", "-ovpn", file, "-ovpn-route", "warp"}
		if verbose {
			args = append(args, "-v", "-ovpn-tls12-rsa")
		}
		var out, log bytes.Buffer
		o, err := parseFlags(args, &log)
		if err != nil || o.verbose != verbose || o.ovpnRSA != verbose {
			t.Fatal("flags")
		}
		err = run(t.Context(), p, o, &out, &log)
		if reason(err) != "donor_failed" || out.Len() != 0 {
			t.Fatal("changed public result")
		}
		if verbose {
			checkEvents(t, log.String(), "ovpn_parse type=profile_read attempt=1", "ovpn_parse type=invalid_profile attempt=2")
		} else if log.Len() != 0 {
			t.Fatal("unexpected logging")
		}
	}
	if _, err := parseFlags([]string{"-ovpn-tls12-rsa"}, io.Discard); err == nil {
		t.Fatal("legacy option without OpenVPN")
	}
}

func TestOpenVPNTLSPolicy(t *testing.T) {
	var p ovpn.Profile
	configureOpenVPN(&p, false)
	if p.MinTLS != tls.VersionTLS12 || p.CipherSuites != nil {
		t.Fatal("changed compatible defaults")
	}
	p.MinTLS = tls.VersionTLS13
	configureOpenVPN(&p, true)
	if p.MinTLS != tls.VersionTLS13 {
		t.Fatal("lowered profile TLS minimum")
	}
	rsa := []uint16{tls.TLS_RSA_WITH_AES_128_GCM_SHA256, tls.TLS_RSA_WITH_AES_128_CBC_SHA, tls.TLS_RSA_WITH_AES_256_CBC_SHA}
	for _, cs := range tls.CipherSuites() {
		if slices.Contains(cs.SupportedVersions, uint16(tls.VersionTLS12)) && !slices.Contains(p.CipherSuites, cs.ID) {
			t.Fatal("dropped default suite")
		}
	}
	for _, cs := range tls.InsecureCipherSuites() {
		if slices.Contains(rsa, cs.ID) != slices.Contains(p.CipherSuites, cs.ID) {
			t.Fatal("unexpected legacy suite policy")
		}
	}
	for _, id := range rsa {
		if !slices.Contains(p.CipherSuites, id) {
			t.Fatal("missing RSA suite")
		}
	}
	if _, err := parseOVPN([]byte(gateProfile + "tls-version-min 1.0\n")); err == nil {
		t.Fatal("accepted TLS below 1.2")
	}
}

func TestVPNFlowRejectsInvalidPush(t *testing.T) {
	target := netip.MustParseAddrPort("1.1.1.1:443")
	for _, tc := range []struct {
		ip   string
		mtu  int
		want resultCode
	}{
		{"", 1500, "invalid_ip"}, {"::1", 1500, "invalid_ip"}, {"0.0.0.0", 1500, "invalid_ip"},
		{"127.0.0.1", 1500, "invalid_ip"}, {"1.1.1.1", 1500, "invalid_ip"},
		{"224.0.0.1", 1500, "invalid_ip"}, {"255.255.255.255", 1500, "invalid_ip"},
		{"192.168.30.10", 1279, "invalid_mtu"}, {"192.168.30.10", 9001, "invalid_mtu"},
	} {
		local, _ := netip.ParseAddr(tc.ip)
		stops := 0
		a, err := vpnFlow(t.Context(), nil, func() { stops++ }, local, tc.mtu, target)
		if a != nil || err == nil || stops != 1 || failureCode(t.Context(), err, "") != tc.want {
			t.Fatal("unsafe PUSH_REPLY accepted or not cleaned up")
		}
	}
}

func TestVerboseTrace(t *testing.T) {
	l := newLab(t, true)
	addr, _, _ := serveDonor(t, l.p.h3)
	var out, log bytes.Buffer
	o := options{transport: "h3", expect: "JP", donor: addr, timeout: 3 * time.Second, verbose: true}
	err := run(t.Context(), l.p, o, &out, &log)
	if !errors.Is(err, errMismatch) || out.String() != "transport=h3 migrated=true loc=NL colo=AMS warp=on\n" {
		t.Fatal("verbose changed trace result")
	}
	checkEvents(t, log.String(), "quic_dial type=ok", "quic_migrate type=ok", "trace type=country_mismatch")
	l.p.tls.VerifyConnection = func(tls.ConnectionState) error { return errPeer }
	o.donor = netip.AddrPort{}
	out.Reset()
	log.Reset()
	if err = run(t.Context(), l.p, o, &out, &log); !errors.Is(err, errPeer) || out.Len() != 0 {
		t.Fatal("pin failure")
	}
	checkEvents(t, log.String(), "quic_dial type=peer_mismatch")
}
