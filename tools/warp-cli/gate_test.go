package main

import (
	"bufio"
	"context"
	"crypto/tls"
	"errors"
	"io"
	"net"
	"net/netip"
	"testing"
	"time"
)

func TestGateTCP(t *testing.T) {
	for _, action := range []string{"switch", "cancel"} {
		t.Run(action, func(t *testing.T) {
			l := newLab(t, true)
			g := &labGate{
				addr:   netip.MustParseAddrPort("1.0.0.1:2443"),
				closed: make(chan struct{}),
				accept: func(c net.Conn) { io.Copy(c, c) },
			}
			l.bootstrap.Store(g)
			ctx, cancel := context.WithTimeout(t.Context(), 4*time.Second)
			defer cancel()
			c, err := l.p.dialGate(ctx, "tcp", g.addr.String(), "warp")
			if err != nil {
				t.Fatal(err)
			}
			defer c.Close()
			c.SetDeadline(time.Now().Add(3 * time.Second))
			if _, err := io.WriteString(c, "handshake\n"); err != nil {
				t.Fatal(err)
			}
			if line, err := bufio.NewReader(c).ReadString('\n'); err != nil || line != "handshake\n" {
				t.Fatal("private TCP relay did not return the payload")
			}
			if action == "cancel" {
				cancel()
			} else {
				c.Close()
			}
			select {
			case <-g.closed:
			case <-time.After(2 * time.Second):
				t.Fatal("temporary WARP is still connected")
			}
			if l.traces.Load() != 0 || l.h3.Load() != 1 || l.initial.Load() != nil {
				t.Fatal("the bootstrap opened a second path or ran trace")
			}
		})
	}
}

func TestGateRefusedTCP(t *testing.T) {
	l := newLab(t, true)
	g := &labGate{
		addr:   netip.MustParseAddrPort("1.0.0.1:2443"),
		closed: make(chan struct{}),
		accept: func(c net.Conn) { c.Close() },
	}
	l.bootstrap.Store(g)
	ctx, cancel := context.WithTimeout(t.Context(), 2*time.Second)
	defer cancel()
	// Port 1194 is closed in this private network. A forced WARP path
	// must fail promptly and release the MASQUE connection.
	c, err := l.p.dialGate(ctx, "tcp4", "1.0.0.1:1194", "warp")
	if err == nil || c != nil || ctx.Err() != nil {
		t.Fatal("expected a TCP refusal")
	}
	select {
	case <-g.closed:
	case <-ctx.Done():
		t.Fatal("failed TCP connection left a temporary WARP alive")
	}
}

func TestGatePolicy(t *testing.T) {
	for _, route := range []string{"direct", "warp", "auto"} {
		o, err := parseFlags([]string{"-ovpn", "one", "-ovpn-route", route}, io.Discard)
		if err != nil || o.ovpnRoute != route || o.transport != "h3" {
			t.Fatalf("bad route selection: %s", route)
		}
	}
	o, err := parseFlags([]string{"-ovpn", "one"}, io.Discard)
	if err != nil || o.ovpnRoute != "direct" {
		t.Fatal("changed standalone -ovpn default")
	}
	l := newLab(t, true)
	ctx, cancel := context.WithTimeout(t.Context(), 3*time.Second)
	defer cancel()
	for _, tc := range []struct{ network, addr string }{
		{"udp", "1.0.0.1:2443"}, {"tcp", "1.0.0.1:0"}, {"tcp", "127.0.0.1:2443"}, {"tcp", "host.test:2443"},
	} {
		if _, err := l.p.dialGate(ctx, tc.network, tc.addr, "warp"); !errors.Is(err, errDonor) {
			t.Fatal("unsafe target or silent downgrade")
		}
	}
	l.p.tls.VerifyConnection = func(tls.ConnectionState) error { return errPeer }
	if _, err := l.p.dialGate(ctx, "tcp4", "1.0.0.1:2443", "auto"); !errors.Is(err, errPeer) {
		t.Fatal("bootstrap pin mismatch did not stop automatic selection")
	}
	if l.h3.Load() != 0 || l.h2.Load() != 0 {
		t.Fatal("untrusted peer reached CONNECT-IP")
	}
}
