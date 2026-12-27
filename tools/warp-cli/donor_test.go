package main

import (
	"bytes"
	"context"
	"errors"
	"io"
	"net"
	"net/netip"
	"strings"
	"testing"
	"time"
)

// A loopback-only SOCKS5 server that can forward to exactly one test peer.
// Closing the TCP association physically removes the UDP relay.
func serveDonor(t *testing.T, target netip.AddrPort) (netip.AddrPort, string, <-chan struct{}) {
	t.Helper()
	tcp, err := net.ListenTCP("tcp4", &net.TCPAddr{IP: net.IPv4(127, 0, 0, 1)})
	addr := must(t, tcp, err).Addr().(*net.TCPAddr).AddrPort()
	t.Cleanup(func() { tcp.Close() })
	udp, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1)})
	relay := must(t, udp, err).LocalAddr().(*net.UDPAddr).AddrPort()
	t.Cleanup(func() { udp.Close() })
	closed := make(chan struct{})
	go func() {
		defer close(closed)
		defer udp.Close()
		conn, err := tcp.AcceptTCP()
		if err != nil {
			return
		}
		defer conn.Close()
		conn.SetDeadline(time.Now().Add(10 * time.Second))
		var req [10]byte
		if _, err := io.ReadFull(conn, req[:3]); err != nil || !bytes.Equal(req[:3], []byte{5, 1, 0}) {
			return
		}
		conn.Write([]byte{5, 0})
		if _, err := io.ReadFull(conn, req[:]); err != nil || req != [10]byte{5, 3, 0, 1} {
			return
		}
		conn.Write([]byte{5, 0, 0, 1, 0, 0, 0, 0, byte(relay.Port() >> 8), byte(relay.Port())})
		io.Copy(io.Discard, conn)
	}()
	go func() {
		header := append([]byte{0, 0, 0, 1}, target.Addr().AsSlice()...)
		header = append(header, byte(target.Port()>>8), byte(target.Port()))
		buf := make([]byte, 2048)
		var client netip.AddrPort
		for {
			n, src, err := udp.ReadFromUDPAddrPort(buf)
			if err != nil {
				return
			}
			if src == target && client.IsValid() {
				udp.WriteToUDPAddrPort(append(header, buf[:n]...), client)
			} else if bytes.HasPrefix(buf[:n], header) {
				client = src
				udp.WriteToUDPAddrPort(buf[10:n], target)
			}
		}
	}()
	return addr, relay.String(), closed
}

func TestStalledDonorHasIndependentLimit(t *testing.T) {
	for _, tc := range []struct{ timeout, limit time.Duration }{
		{350 * time.Millisecond, 350 * time.Millisecond},
		{20 * time.Second, 15 * time.Second},
	} {
		t.Run(tc.timeout.String(), func(t *testing.T) {
			tcp, err := net.ListenTCP("tcp4", &net.TCPAddr{IP: net.IPv4(127, 0, 0, 1)})
			if err != nil {
				t.Fatal(err)
			}
			defer tcp.Close()
			o := options{transport: "h3", donor: tcp.Addr().(*net.TCPAddr).AddrPort(), timeout: tc.timeout}
			ctx, cancel := context.WithTimeout(t.Context(), tc.limit+3*time.Second)
			defer cancel()
			done := make(chan error, 1)
			start := time.Now()
			go func() { done <- run(ctx, profile{}, o, io.Discard, io.Discard) }()
			tcp.SetDeadline(start.Add(2 * time.Second))
			c, err := tcp.AcceptTCP()
			if err != nil {
				t.Fatal(err)
			}
			defer c.Close()
			c.SetReadDeadline(start.Add(tc.limit + 2*time.Second))
			// Consume the greeting without returning a selected method.
			n, err := io.Copy(io.Discard, c)
			elapsed := time.Since(start)
			if err != nil || n != 3 || elapsed < tc.limit-30*time.Millisecond || !errors.Is(<-done, context.DeadlineExceeded) || ctx.Err() != nil {
				t.Fatalf("socket lifetime %v, expected %v", elapsed, tc.limit)
			}
		})
	}
}

func TestMigration(t *testing.T) {
	l := newLab(t, true)
	addr, relay, closed := serveDonor(t, l.p.h3)
	o, err := parseFlags([]string{"-donor", addr.String(), "-timeout", "3s"}, io.Discard)
	if err != nil {
		t.Fatal(err)
	}
	var out, log bytes.Buffer
	err = run(t.Context(), l.p, o, &out, &log)
	if err != nil || out.String() != "transport=h3 migrated=true loc=NL colo=AMS warp=on\n" {
		t.Fatalf("migration out=%q log=%q err=%v", out.String(), log.String(), err)
	}
	if l.initial.Load() != relay || l.earlyData.Load() || l.final.Load() == relay || l.final.Load() == nil || l.h3.Load() != 1 || l.h2.Load() != 0 || l.traces.Load() != 1 {
		t.Fatalf("unexpected path: initial=%v final=%v relay=%s", l.initial.Load(), l.final.Load(), relay)
	}
	select {
	case <-closed:
	case <-time.After(time.Second):
		t.Fatal("donor still connected")
	}
}

func TestBlockedDirectPath(t *testing.T) {
	l := newLab(t, true)
	addr, relay, closed := serveDonor(t, l.p.h3)
	l.allowOnly.Store(relay)
	o, err := parseFlags([]string{"-donor", addr.String(), "-timeout", "750ms"}, io.Discard)
	if err != nil {
		t.Fatal(err)
	}
	var out, log bytes.Buffer
	err = run(t.Context(), l.p, o, &out, &log)
	if err == nil || !strings.Contains(err.Error(), "migration") || out.Len() != 0 || log.Len() != 0 ||
		l.h3.Load() != 1 || l.h2.Load() != 0 || l.traces.Load() != 0 || l.final.Load() != nil {
		t.Fatalf("expected failed migration without traffic or fallback: out=%q log=%q err=%v", out.String(), log.String(), err)
	}
	select {
	case <-closed:
	case <-time.After(time.Second):
		t.Fatal("association leaked after failed migration")
	}
}

func TestDonorCancellation(t *testing.T) {
	ln, err := net.ListenTCP("tcp4", &net.TCPAddr{IP: net.IPv4(127, 0, 0, 1)})
	addr := must(t, ln, err).Addr().(*net.TCPAddr).AddrPort()
	defer ln.Close()
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	done := make(chan error, 1)
	go func() {
		_, err := (credentials{}).associate(ctx, addr, netip.MustParseAddrPort("192.0.2.1:443"))
		done <- err
	}()
	ln.SetDeadline(time.Now().Add(2 * time.Second))
	c, err := ln.Accept()
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	cancel()
	select {
	case err := <-done:
		if err == nil {
			t.Fatal("cancelled negotiation succeeded")
		}
	case <-time.After(time.Second):
		t.Fatal("cancelled negotiation stuck")
	}
}

func TestDonorRejection(t *testing.T) {
	for _, reply := range [][]byte{
		{5, 255},
		{5, 0, 5, 7, 0, 1},
		{5, 0, 5, 0, 0, 1, 0, 0, 0, 0, 0, 0},
		{5, 0, 5, 0, 0, 1, 192, 0, 2, 1, 0, 123},
	} {
		c, s := net.Pipe()
		go func() {
			defer s.Close()
			io.CopyN(io.Discard, s, 3)
			s.Write(reply[:2])
			if len(reply) > 2 {
				io.CopyN(io.Discard, s, 10)
				s.Write(reply[2:])
			}
		}()
		c.SetDeadline(time.Now().Add(time.Second))
		_, err := (credentials{}).negotiate(c, netip.MustParseAddr("127.0.0.1"))
		c.Close()
		if err == nil || errors.Is(err, io.EOF) || strings.Contains(err.Error(), "timeout") {
			t.Fatalf("invalid reply %v: %v", reply, err)
		}
	}
}
