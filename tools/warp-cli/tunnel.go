package main

import (
	"context"
	"errors"
	"fmt"
	"net"
	"net/http"
	"time"

	connectip "github.com/Diniboy1123/connect-ip-go"
	"github.com/quic-go/quic-go"
	"github.com/quic-go/quic-go/http3"
	"github.com/yosida95/uritemplate/v3"
)

var warpURI = uritemplate.MustNew("https://cloudflareaccess.com")

func (p profile) checkH2(ctx context.Context, a *attempt) (observation, error) {
	protocols := new(http.Protocols)
	protocols.SetHTTP2(true)
	tr := &http.Transport{
		Protocols:          protocols,
		TLSClientConfig:    p.tls.Clone(),
		DisableCompression: true,
		DialContext: func(_ context.Context, _, _ string) (net.Conn, error) {
			return (&net.Dialer{}).DialContext(ctx, "tcp4", p.h2.String())
		},
	}
	defer tr.CloseIdleConnections()
	client := &http.Client{Transport: tr, CheckRedirect: noRedirect}
	headers := http.Header{"User-Agent": {""}, "Cf-Connect-Proto": {"cf-connect-ip"}, "Pq-Enabled": {"false"}}
	link, _, err := connectip.DialH2(ctx, client, warpURI, headers)
	if err != nil {
		return observation{}, fmt.Errorf("CONNECT-IP: %w", err)
	}
	return p.serve(ctx, link, a)
}

func noRedirect(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }

func directSocket() (*net.UDPConn, error) {
	return net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4zero})
}

func (p profile) checkH3(ctx context.Context, a *attempt) (observation, error) {
	var relay *association
	var err error
	switch {
	case a.donor.IsValid():
		relay, err = a.auth.associate(ctx, a.donor, p.h3)
	case a.wg != "":
		relay, err = wireGuard(ctx, a.wg, p.h3)
	case len(a.ovpn) > 0:
		relay, err = p.openVPN(ctx, a)
	}
	if err != nil {
		if errors.Is(err, errPeer) {
			return observation{}, errPeer
		}
		return observation{}, errDonor
	}
	s, err := p.openH3(ctx, relay)
	if err != nil {
		a.diag.failed(ctx, quicDial, err, "connect_failed")
		return observation{}, err
	}
	defer s.close()
	a.diag.event(quicDial, "ok")
	if relay != nil {
		direct, err := directSocket()
		if err != nil {
			a.diag.failed(ctx, quicMigrate, err, "socket_failed")
			return observation{}, err
		}
		s.next = &quic.Transport{Conn: direct, ConnectionIDLength: 20}
		if err := migrate(ctx, s.conn, s.next, a.diag); err != nil {
			return observation{}, err
		}
		inTime := a.donorTimer.Stop()
		relay.retire()
		if !inTime {
			a.diag.event(quicMigrate, "timeout")
			return observation{}, context.DeadlineExceeded
		}
		a.diag.event(quicMigrate, "ok")
	}
	return p.serve(ctx, s.takeLink(), a)
}

// Both the final tunnel and the private TCP bootstrap use the same pinned
// MASQUE handshake. A bootstrap has no relay, migration, host TUN or hooks.
type h3Session struct {
	first, next *quic.Transport
	conn        *quic.Conn
	http        *http3.Transport
	link        *connectip.Conn
	stop        func() bool
}

// Once handed off, the private stack owns and closes the CONNECT-IP stream.
func (s *h3Session) takeLink() *connectip.Conn {
	link := s.link
	s.link = nil
	return link
}

func (s *h3Session) close() {
	if s.link != nil {
		s.link.Close()
	}
	if s.http != nil {
		s.http.Close()
	}
	if s.conn != nil {
		s.stop()
		s.conn.CloseWithError(0, "done")
	}
	if s.next != nil {
		s.next.Close()
		s.next.Conn.Close()
	}
	s.first.Conn.Close() // release a retired relay's parked reader first
	s.first.Close()
}

func (p profile) openH3(ctx context.Context, relay *association) (*h3Session, error) {
	var pc net.PacketConn
	if relay != nil {
		pc = relay
	} else {
		direct, err := directSocket()
		if err != nil {
			return nil, err
		}
		pc = direct
	}
	s := &h3Session{first: &quic.Transport{Conn: pc, ConnectionIDLength: 20}}
	defer func() {
		if s.link == nil {
			s.close()
		}
	}()

	cfg := p.tls.Clone()
	cfg.NextProtos = []string{http3.NextProtoH3}
	initial := 1350
	if relay != nil && relay.maxPacket > 0 {
		initial = min(initial, relay.maxPacket)
	}
	conn, err := s.first.Dial(ctx, net.UDPAddrFromAddrPort(p.h3), cfg, &quic.Config{
		EnableDatagrams: true, InitialPacketSize: uint16(initial), KeepAlivePeriod: 15 * time.Second,
	})
	if err != nil {
		return nil, fmt.Errorf("QUIC handshake: %w", err)
	}
	s.conn = conn
	// Reading the CONNECT response can otherwise outlive the request context.
	s.stop = context.AfterFunc(ctx, func() { conn.CloseWithError(0, "cancelled") })
	s.http = &http3.Transport{
		EnableDatagrams:    true,
		DisableCompression: true,
		AdditionalSettings: map[uint64]uint64{0x276: 1}, // WARP also advertises draft H3_DATAGRAM
	}
	req, err := connectip.NewRequest(ctx, warpURI)
	if err != nil {
		return nil, err
	}
	req.SetProtocol("cf-connect-ip")
	req.SetIgnoreExtendedConnect(true)
	req.Header().Set("User-Agent", "")
	link, _, err := connectip.NewClientConn(s.http.NewClientConn(conn)).Dial(req)
	if err != nil {
		return nil, fmt.Errorf("CONNECT-IP: %w", err)
	}
	s.link = link
	return s, nil
}

type migrationPath interface {
	Probe(context.Context) error
	Switch() error
}

func migrate(ctx context.Context, conn *quic.Conn, next *quic.Transport, diag *diagnostics) error {
	ctx, cancel := context.WithCancelCause(ctx)
	defer cancel(nil)
	stop := context.AfterFunc(conn.Context(), func() { cancel(context.Cause(conn.Context())) })
	defer stop()
	return migratePath(ctx, diag, func() (migrationPath, error) { return conn.AddPath(next) })
}

// AddPath has no exported sentinel for a peer's disable_active_migration.
// Match only explicit local errors. In quic-go v0.67.0 a late CID normally
// leaves the probe queued, so silence or a probe timeout is NOT a CID error.
func addPathFailure(err error) resultCode {
	switch err.Error() {
	case "server disabled connection migration":
		return "add_path_disabled"
	case "no connection ID available", "no spare connection ID available":
		return "add_path_no_cid"
	default:
		return "add_path_failed"
	}
}

func migratePath(ctx context.Context, diag *diagnostics, add func() (migrationPath, error)) error {
	const retries = 5
	var path migrationPath
	for n := 0; ; n++ {
		if ctx.Err() != nil {
			diag.failed(ctx, quicMigrate, context.Cause(ctx), "add_path_failed")
			return errMigration
		}
		var err error
		path, err = add()
		if err == nil {
			break
		}
		code := addPathFailure(err)
		diag.event(quicMigrate, code)
		if code != "add_path_no_cid" || n >= retries {
			return errMigration
		}
		select {
		case <-ctx.Done():
			return errMigration
		case <-time.After(175 * time.Millisecond):
		}
	}

	diag.event(quicMigrate, "add_path_ok")
	if err := path.Probe(ctx); err != nil || ctx.Err() != nil {
		if failureCode(ctx, err, "") == "timeout" {
			diag.event(quicMigrate, "probe_timeout")
		} else {
			diag.event(quicMigrate, "probe_failed")
		}
		return errMigration
	}
	diag.event(quicMigrate, "probe_ok")
	if err := path.Switch(); err != nil {
		diag.event(quicMigrate, "switch_failed")
		return errMigration
	}
	return nil
}
