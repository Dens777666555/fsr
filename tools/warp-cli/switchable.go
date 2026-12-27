package main

import (
	"errors"
	"net"
	"net/netip"
	"sync"
	"time"
)

// Let quic-go size the prebound socket's buffers without exposing raw
// socket operations that would bypass the relay during the handshake.
type localUDPInfo interface {
	LocalAddr() net.Addr
	SetReadBuffer(int) error
	SetWriteBuffer(int) error
}

// One QUIC transport, one local endpoint, one WARP peer. Only the UDP
// underlay changes. Never hold mu across a blocking read, write or close.
type switchablePacketConn struct {
	localUDPInfo
	peer netip.AddrPort

	mu                          sync.Mutex
	conn                        net.PacketConn // *association -> *net.UDPConn -> nil
	readDeadline, writeDeadline time.Time
}

var _ net.PacketConn = (*switchablePacketConn)(nil)

func newSwitchablePacketConn(relay *association, local *net.UDPConn) *switchablePacketConn {
	return &switchablePacketConn{localUDPInfo: local, peer: relay.target.AddrPort(), conn: relay}
}

func (s *switchablePacketConn) current() net.PacketConn {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.conn
}

func (s *switchablePacketConn) isPeer(addr net.Addr) bool {
	udp, ok := addr.(*net.UDPAddr)
	if !ok || udp == nil {
		return false
	}
	ap := udp.AddrPort()
	return ap.Port() == s.peer.Port() && ap.Addr().Unmap() == s.peer.Addr()
}

func (s *switchablePacketConn) ReadFrom(p []byte) (int, net.Addr, error) {
	for {
		c := s.current()
		if c == nil {
			return 0, nil, net.ErrClosed
		}
		n, addr, err := c.ReadFrom(p)
		// A late datagram or the close error from the old relay must
		// never reach quic-go, where a read error ends the session.
		if c != s.current() {
			continue
		}
		if err != nil {
			return 0, nil, err
		}
		if s.isPeer(addr) {
			return n, addr, nil
		}
	}
}

func (s *switchablePacketConn) WriteTo(p []byte, addr net.Addr) (int, error) {
	if !s.isPeer(addr) {
		return 0, errors.New("unexpected WARP destination")
	}
	c := s.current()
	if c == nil {
		return 0, net.ErrClosed
	}
	// An in-flight relay write can be lost on retirement. QUIC handles
	// such loss; never replay a packet on both paths.
	return c.WriteTo(p, addr)
}

// The caller retains ownership of local on failure. On success the relay is
// completely retired before the caller can start a trace or open a TUN.
func (s *switchablePacketConn) switchToLocal(local *net.UDPConn) error {
	s.mu.Lock()
	old, ok := s.conn.(*association)
	if !ok || local == nil || s.localUDPInfo != local {
		s.mu.Unlock()
		return net.ErrClosed
	}
	if err := local.SetReadDeadline(s.readDeadline); err != nil {
		s.mu.Unlock()
		return err
	}
	if err := local.SetWriteDeadline(s.writeDeadline); err != nil {
		s.mu.Unlock()
		return err
	}
	s.conn = local
	s.mu.Unlock()

	// Publish first: closing the relay interrupts a pending ReadFrom.
	old.retire()
	return nil
}

func (s *switchablePacketConn) Close() error {
	s.mu.Lock()
	c := s.conn
	s.conn = nil
	s.mu.Unlock()
	if c == nil {
		return nil
	}
	return c.Close()
}

func (s *switchablePacketConn) SetDeadline(t time.Time) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.conn == nil {
		return net.ErrClosed
	}
	if err := s.conn.SetDeadline(t); err != nil {
		return err
	}
	s.readDeadline, s.writeDeadline = t, t
	return nil
}

func (s *switchablePacketConn) SetReadDeadline(t time.Time) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.conn == nil {
		return net.ErrClosed
	}
	if err := s.conn.SetReadDeadline(t); err != nil {
		return err
	}
	s.readDeadline = t
	return nil
}

func (s *switchablePacketConn) SetWriteDeadline(t time.Time) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.conn == nil {
		return net.ErrClosed
	}
	if err := s.conn.SetWriteDeadline(t); err != nil {
		return err
	}
	s.writeDeadline = t
	return nil
}
