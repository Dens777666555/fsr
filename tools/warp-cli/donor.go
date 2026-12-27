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
	"os"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

// For the managed service populate the environment *after* exec. On Linux
// even an unset inherited password can remain in /proc/PID/environ (ps e).
// This is a literal three-line file, never a shell script.
func importDonorEnv(path string) error {
	data, err := readDonor(path)
	if err != nil {
		return errDonor
	}
	defer clear(data)
	lines := strings.Split(strings.TrimSuffix(string(data), "\n"), "\n")
	if len(lines) != 3 {
		return errDonor
	}
	for i, key := range []string{"WARP_DONOR_ADDR", "WARP_DONOR_USER", "WARP_DONOR_PASS"} {
		name, value, ok := strings.Cut(lines[i], "=")
		if !ok || name != key || strings.ContainsAny(value, "\r\x00") || os.Setenv(key, value) != nil {
			return errDonor
		}
	}
	return nil
}

type credentials struct{ user, pass string }

func (v credentials) valid() bool {
	return (v.user == "") == (v.pass == "") && len(v.user) <= 255 && len(v.pass) <= 255
}

// Offer a single method. A SOCKS proxy cannot downgrade authenticated access.
func (v credentials) authenticate(c net.Conn) error {
	if !v.valid() {
		return errDonor
	}
	method := byte(0)
	if v.user != "" {
		method = 2
	}
	if _, err := c.Write([]byte{5, 1, method}); err != nil {
		return err
	}
	var reply [2]byte
	if _, err := io.ReadFull(c, reply[:]); err != nil {
		return err
	}
	if reply != [2]byte{5, method} {
		return errDonor
	}
	if method == 0 {
		return nil
	}
	msg := append([]byte{1, byte(len(v.user))}, v.user...)
	msg = append(msg, byte(len(v.pass)))
	msg = append(msg, v.pass...)
	defer clear(msg)
	if _, err := c.Write(msg); err != nil {
		return err
	}
	if _, err := io.ReadFull(c, reply[:]); err != nil {
		return err
	}
	if reply != [2]byte{1, 0} {
		return errDonor
	}
	return nil
}

type relaySession struct {
	net.Conn
	control io.Closer
}

// Only the WARP peer is exposed to QUIC. Drop both the transport and all
// references to its VPN stack on migration, even if QUIC keeps this object
// for the entire lifetime of the new path.
type association struct {
	active    atomic.Pointer[relaySession]
	local     net.Addr
	target    *net.UDPAddr
	header    []byte
	maxPacket int

	done      chan struct{}
	closeOnce sync.Once
}

func newAssociation(c net.Conn, control io.Closer, target netip.AddrPort) *association {
	a := &association{local: c.LocalAddr(), target: net.UDPAddrFromAddrPort(target), done: make(chan struct{})}
	a.active.Store(&relaySession{c, control})
	return a
}

func (a *association) LocalAddr() net.Addr { return a.local }
func (a *association) SetDeadline(t time.Time) error {
	if s := a.active.Load(); s != nil {
		return s.SetDeadline(t)
	}
	return nil
}
func (a *association) SetReadDeadline(t time.Time) error {
	if s := a.active.Load(); s != nil {
		return s.SetReadDeadline(t)
	}
	return nil
}
func (a *association) SetWriteDeadline(t time.Time) error {
	if s := a.active.Load(); s != nil {
		return s.SetWriteDeadline(t)
	}
	return nil
}

func (a *association) read(p []byte) (int, error) {
	if s := a.active.Load(); s != nil {
		return s.Read(p)
	}
	return 0, net.ErrClosed
}

func (v credentials) associate(ctx context.Context, donor, target netip.AddrPort) (*association, error) {
	control, err := (&net.Dialer{}).DialContext(ctx, "tcp4", donor.String())
	if err != nil {
		return nil, fmt.Errorf("SOCKS5 control: %w", err)
	}
	stop := context.AfterFunc(ctx, func() { control.Close() })
	defer stop()
	relay, err := v.negotiate(control, donor.Addr())
	if err != nil {
		control.Close()
		return nil, fmt.Errorf("SOCKS5 UDP ASSOCIATE: %w", err)
	}
	udp, err := net.DialUDP("udp4", nil, net.UDPAddrFromAddrPort(relay))
	if err != nil {
		control.Close()
		return nil, err
	}
	a := newAssociation(udp, control, target)
	a.header = make([]byte, 10)
	a.header[3] = 1 // RSV=0, FRAG=0, ATYP=IPv4
	copy(a.header[4:8], target.Addr().AsSlice())
	binary.BigEndian.PutUint16(a.header[8:], target.Port())
	return a, nil
}

// RFC 1928 requires zeros for an unknown client UDP address.
func (v credentials) negotiate(c net.Conn, peer netip.Addr) (netip.AddrPort, error) {
	if err := v.authenticate(c); err != nil {
		return netip.AddrPort{}, err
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
		n, err := a.read(buf)
		if a.active.Load() == nil {
			// A read error on the original transport destroys *all* of its
			// connections. Park its reader until the migrated session ends.
			<-a.done
			return 0, nil, net.ErrClosed
		}
		if err != nil {
			return 0, nil, err
		}
		if n <= len(a.header) || n == len(buf) || !bytes.Equal(buf[:len(a.header)], a.header) {
			continue // wrong peer, fragmented, truncated or malformed packet
		}
		return copy(p, buf[len(a.header):n]), a.target, nil
	}
}

func (a *association) WriteTo(p []byte, addr net.Addr) (int, error) {
	dst, ok := addr.(*net.UDPAddr)
	if !ok || dst.AddrPort() != a.target.AddrPort() {
		return 0, errors.New("unexpected donor destination")
	}
	if s := a.active.Load(); s != nil {
		_, err := s.Write(append(a.header[:], p...))
		if err != nil && a.active.Load() != nil {
			return 0, err
		}
	}
	// Discard any queued packets for the retired path, like UDP loss.
	return len(p), nil
}

func (a *association) retire() {
	if s := a.active.Swap(nil); s != nil {
		s.Conn.Close()
		s.control.Close()
	}
}

func (a *association) Close() error {
	a.retire()
	a.closeOnce.Do(func() { close(a.done) })
	return nil
}
