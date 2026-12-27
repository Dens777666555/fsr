package main

import (
	"errors"
	"net"
	"os"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

type waitingReader struct {
	net.Conn
	started chan struct{}
}

func (c *waitingReader) Read(p []byte) (int, error) {
	close(c.started)
	return c.Conn.Read(p)
}

func loopbackUDP(t *testing.T) *net.UDPConn {
	t.Helper()
	c, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1)})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { c.Close() })
	return c
}

func TestSwitchDuringRead(t *testing.T) {
	peer, local, other := loopbackUDP(t), loopbackUDP(t), loopbackUDP(t)
	a, b := net.Pipe()
	defer b.Close()
	reader := &waitingReader{Conn: a, started: make(chan struct{})}
	var retired atomic.Int32
	relay := newAssociation(reader, closeFunc(func() { retired.Add(1) }), peer.LocalAddr().(*net.UDPAddr).AddrPort())
	sw := newSwitchablePacketConn(relay, local)
	defer sw.Close()
	if err := sw.SetDeadline(time.Now().Add(3 * time.Second)); err != nil {
		t.Fatal(err)
	}
	received := make(chan error, 1)
	go func() {
		var buf [16]byte
		n, src, err := sw.ReadFrom(buf[:])
		if err == nil && (src.String() != peer.LocalAddr().String() || string(buf[:n]) != "direct") {
			err = errors.New("stale or foreign packet")
		}
		received <- err
	}()
	select {
	case <-reader.started:
	case <-time.After(time.Second):
		t.Fatal("relay was not used")
	}
	before := sw.LocalAddr()
	if sw.switchToLocal(other) == nil || retired.Load() != 0 {
		t.Fatal("an unbound replacement displaced the relay")
	}
	if err := sw.switchToLocal(local); err != nil {
		t.Fatal(err)
	}
	if sw.LocalAddr() != before || relay.active.Load() != nil || retired.Load() != 1 {
		t.Fatal("relay survived the switch or local endpoint changed")
	}
	if sw.switchToLocal(other) == nil {
		t.Fatal("second handoff accepted")
	}
	if _, err := sw.WriteTo([]byte("wrong"), other.LocalAddr()); err == nil {
		t.Fatal("foreign destination")
	}
	if _, err := other.WriteTo([]byte("foreign"), local.LocalAddr()); err != nil {
		t.Fatal(err)
	}
	if _, err := peer.WriteTo([]byte("direct"), local.LocalAddr()); err != nil {
		t.Fatal(err)
	}
	select {
	case err := <-received:
		if err != nil {
			t.Fatal(err)
		}
	case <-time.After(time.Second):
		t.Fatal("relay read remained blocked")
	}
	if _, err := sw.WriteTo([]byte("reply"), peer.LocalAddr()); err != nil {
		t.Fatal(err)
	}
	if err := peer.SetReadDeadline(time.Now().Add(time.Second)); err != nil {
		t.Fatal(err)
	}
	var buf [16]byte
	n, src, err := peer.ReadFrom(buf[:])
	if err != nil || src.String() != local.LocalAddr().String() || string(buf[:n]) != "reply" {
		t.Fatal("direct write failed")
	}
	if err := sw.Close(); err != nil || retired.Load() != 1 {
		t.Fatal("double retirement")
	}
	if _, _, err := sw.ReadFrom(buf[:]); !errors.Is(err, net.ErrClosed) {
		t.Fatal("read after close")
	}
	if _, err := sw.WriteTo(buf[:], peer.LocalAddr()); !errors.Is(err, net.ErrClosed) {
		t.Fatal("write after close")
	}
}

func TestSwitchDeadlines(t *testing.T) {
	local, peer := loopbackUDP(t), loopbackUDP(t)
	a, b := net.Pipe()
	defer b.Close()
	r := newAssociation(a, closeFunc(func() {}), peer.LocalAddr().(*net.UDPAddr).AddrPort())
	sw := newSwitchablePacketConn(r, local)
	defer sw.Close()
	expired := time.Now().Add(-time.Second)
	if sw.SetDeadline(time.Now().Add(2*time.Second)) != nil || sw.SetReadDeadline(expired) != nil || sw.SetWriteDeadline(expired) != nil {
		t.Fatal("relay deadlines")
	}
	if err := sw.switchToLocal(local); err != nil {
		t.Fatal(err)
	}
	var buf [8]byte
	if _, err := sw.WriteTo(buf[:], peer.LocalAddr()); !errors.Is(err, os.ErrDeadlineExceeded) {
		t.Fatalf("lost write deadline: %v", err)
	}
	if _, _, err := sw.ReadFrom(buf[:]); !errors.Is(err, os.ErrDeadlineExceeded) {
		t.Fatalf("lost read deadline: %v", err)
	}
	if err := sw.SetDeadline(time.Time{}); err != nil {
		t.Fatal(err)
	}
	if _, err := sw.WriteTo(buf[:], peer.LocalAddr()); err != nil {
		t.Fatal(err)
	}
}

func TestSwitchCloseRace(t *testing.T) {
	for range 12 {
		local := loopbackUDP(t)
		a, b := net.Pipe()
		var retired atomic.Int32
		relay := newAssociation(a, closeFunc(func() { retired.Add(1) }), local.LocalAddr().(*net.UDPAddr).AddrPort())
		sw := newSwitchablePacketConn(relay, local)
		ready := make(chan struct{})
		var group sync.WaitGroup
		group.Go(func() { <-ready; sw.Close() })
		group.Go(func() {
			<-ready
			sw.SetReadDeadline(time.Now().Add(time.Second))
			sw.SetWriteDeadline(time.Now().Add(time.Second))
		})
		group.Go(func() {
			<-ready
			if sw.switchToLocal(local) != nil {
				local.Close()
			}
		})
		group.Go(func() { <-ready; sw.ReadFrom(make([]byte, 64)) })
		group.Go(func() { <-ready; sw.WriteTo([]byte("pending"), local.LocalAddr()) })
		close(ready)
		group.Wait()
		b.Close()
		if retired.Load() != 1 || relay.active.Load() != nil || sw.current() != nil {
			t.Fatal("lost ownership during close")
		}
		if sw.SetDeadline(time.Time{}) == nil {
			t.Fatal("closed connection accepted deadline")
		}
	}
}
