package main

import (
	"context"
	"fmt"
	"net"
	"net/http"
	"net/netip"

	connectip "github.com/Diniboy1123/connect-ip-go"
	"github.com/quic-go/quic-go"
	"github.com/quic-go/quic-go/http3"
	"github.com/yosida95/uritemplate/v3"
)

var warpURI = uritemplate.MustNew("https://cloudflareaccess.com")

func (p profile) checkH2(ctx context.Context) (observation, error) {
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
	return p.trace(ctx, link)
}

func noRedirect(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }

func directSocket() (*net.UDPConn, error) {
	return net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4zero})
}

func (p profile) checkH3(ctx context.Context, donor netip.AddrPort) (observation, error) {
	var pc net.PacketConn
	var relay *association
	var err error
	if donor.IsValid() {
		relay, err = associate(ctx, donor, p.h3)
		pc = relay
	} else {
		pc, err = directSocket()
	}
	if err != nil {
		return observation{}, err
	}
	first := &quic.Transport{Conn: pc, ConnectionIDLength: 20}
	defer first.Close()
	defer pc.Close() // release a retired association's parked reader before first.Close
	var next *quic.Transport
	defer func() {
		if next != nil {
			next.Close()
			next.Conn.Close()
		}
	}()

	cfg := p.tls.Clone()
	cfg.NextProtos = []string{http3.NextProtoH3}
	conn, err := first.Dial(ctx, net.UDPAddrFromAddrPort(p.h3), cfg, &quic.Config{
		EnableDatagrams: true, InitialPacketSize: 1350,
	})
	if err != nil {
		return observation{}, fmt.Errorf("QUIC handshake: %w", err)
	}
	defer conn.CloseWithError(0, "done")
	// Reading the CONNECT response can otherwise outlive the request context.
	stop := context.AfterFunc(ctx, func() { conn.CloseWithError(0, "cancelled") })
	defer stop()

	h3 := &http3.Transport{
		EnableDatagrams:    true,
		DisableCompression: true,
		AdditionalSettings: map[uint64]uint64{0x276: 1}, // WARP also advertises draft H3_DATAGRAM
	}
	defer h3.Close()
	req, err := connectip.NewRequest(ctx, warpURI)
	if err != nil {
		return observation{}, err
	}
	req.SetProtocol("cf-connect-ip")
	req.SetIgnoreExtendedConnect(true)
	req.Header().Set("User-Agent", "")
	link, _, err := connectip.NewClientConn(h3.NewClientConn(conn)).Dial(req)
	if err != nil {
		return observation{}, fmt.Errorf("CONNECT-IP: %w", err)
	}
	if relay != nil {
		direct, err := directSocket()
		if err != nil {
			link.Close()
			return observation{}, err
		}
		next = &quic.Transport{Conn: direct, ConnectionIDLength: 20}
		if err := migrate(ctx, conn, next); err != nil {
			link.Close()
			return observation{}, fmt.Errorf("QUIC migration: %w", err)
		}
		relay.retire()
	}
	return p.trace(ctx, link)
}

func migrate(ctx context.Context, conn *quic.Conn, next *quic.Transport) error {
	path, err := conn.AddPath(next)
	if err != nil {
		return err
	}
	probe, cancel := context.WithCancelCause(ctx)
	defer cancel(nil)
	stop := context.AfterFunc(conn.Context(), func() { cancel(context.Cause(conn.Context())) })
	defer stop()
	if err := path.Probe(probe); err != nil {
		return err
	}
	return path.Switch()
}
