package main

import (
	"bytes"
	"context"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"net"
	"net/netip"
	"sync"
	"sync/atomic"
)

// Limit the method set: exposing ReadMsgUDP would bypass SOCKS framing.
type relaySocket interface {
	net.Conn
	net.PacketConn
	SetReadBuffer(int) error
	SetWriteBuffer(int) error
}

// association exposes only the WARP peer to QUIC. The connected UDP socket
// filters traffic from other relays.
type association struct {
	relaySocket
	control   net.Conn
	target    *net.UDPAddr
	header    [10]byte
	retired   atomic.Bool
	done      chan struct{}
	closeOnce sync.Once
}

func associate(ctx context.Context, donor, target netip.AddrPort) (*association, error) {
	control, err := (&net.Dialer{}).DialContext(ctx, "tcp4", donor.String())
	if err != nil {
		return nil, fmt.Errorf("SOCKS5 control: %w", err)
	}
	stop := context.AfterFunc(ctx, func() { control.Close() })
	defer stop()
	relay, err := negotiate(control, donor.Addr())
	if err != nil {
		control.Close()
		return nil, fmt.Errorf("SOCKS5 UDP ASSOCIATE: %w", err)
	}
	udp, err := net.DialUDP("udp4", nil, net.UDPAddrFromAddrPort(relay))
	if err != nil {
		control.Close()
		return nil, err
	}
	a := &association{
		relaySocket: udp, control: control,
		target: net.UDPAddrFromAddrPort(target), done: make(chan struct{}),
	}
	a.header[3] = 1 // RSV=0, FRAG=0, ATYP=IPv4
	copy(a.header[4:8], target.Addr().AsSlice())
	binary.BigEndian.PutUint16(a.header[8:], target.Port())
	return a, nil
}

// RFC 1928, IPv4 with no authentication. An unknown client UDP address
// must be represented by zeros in the UDP ASSOCIATE request.
func negotiate(c net.Conn, peer netip.Addr) (netip.AddrPort, error) {
	if _, err := c.Write([]byte{5, 1, 0}); err != nil {
		return netip.AddrPort{}, err
	}
	var method [2]byte
	if _, err := io.ReadFull(c, method[:]); err != nil {
		return netip.AddrPort{}, err
	}
	if method != [2]byte{5, 0} {
		return netip.AddrPort{}, errors.New("no-auth method rejected")
	}
	if _, err := c.Write([]byte{5, 3, 0, 1, 0, 0, 0, 0, 0, 0}); err != nil {
		return netip.AddrPort{}, err
	}
	var reply [10]byte
	if _, err := io.ReadFull(c, reply[:4]); err != nil {
		return netip.AddrPort{}, err
	}
	if reply[0] != 5 || reply[1] != 0 || reply[2] != 0 || reply[3] != 1 {
		return netip.AddrPort{}, fmt.Errorf("expected IPv4 relay (reply %d, ATYP %d)", reply[1], reply[3])
	}
	if _, err := io.ReadFull(c, reply[4:]); err != nil {
		return netip.AddrPort{}, err
	}
	ip := netip.AddrFrom4([4]byte(reply[4:8]))
	port := binary.BigEndian.Uint16(reply[8:])
	if ip.IsUnspecified() {
		ip = peer
	}
	if port == 0 || ip != peer {
		return netip.AddrPort{}, errors.New("relay must be on the donor IPv4 address with a nonzero port")
	}
	return netip.AddrPortFrom(ip, port), nil
}

func (a *association) ReadFrom(p []byte) (int, net.Addr, error) {
	buf := make([]byte, len(a.header)+len(p)+1)
	for {
		n, err := a.Read(buf)
		if a.retired.Load() {
			// A read error on the original transport destroys *all* of its
			// connections. Park its reader until the migrated session ends.
			<-a.done
			return 0, nil, net.ErrClosed
		}
		if err != nil {
			return 0, nil, err
		}
		if n <= len(a.header) || n == len(buf) || !bytes.Equal(buf[:10], a.header[:]) {
			continue // wrong peer, fragmented, truncated or malformed packet
		}
		return copy(p, buf[10:n]), a.target, nil
	}
}

func (a *association) WriteTo(p []byte, addr net.Addr) (int, error) {
	dst, ok := addr.(*net.UDPAddr)
	if !ok || dst.AddrPort() != a.target.AddrPort() {
		return 0, errors.New("unexpected SOCKS5 destination")
	}
	if !a.retired.Load() {
		_, err := a.Write(append(a.header[:], p...))
		if err != nil && !a.retired.Load() {
			return 0, err
		}
	}
	// Discard any queued packets for the retired path, like UDP loss.
	return len(p), nil
}

func (a *association) retire() {
	if !a.retired.Swap(true) {
		a.control.Close()
		a.relaySocket.Close()
	}
}

func (a *association) Close() error {
	a.retire()
	a.closeOnce.Do(func() { close(a.done) })
	return nil
}
