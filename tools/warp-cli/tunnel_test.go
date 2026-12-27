package main

import (
	"bytes"
	"context"
	"crypto/tls"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"os"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/metacubex/mipstack"
	"github.com/quic-go/quic-go"
	"github.com/quic-go/quic-go/http3"
)

// A local MASQUE endpoint and a second userspace TCP/IP stack. The HTTPS
// responder exists only inside that stack, never on the host's network.
type lab struct {
	p                         profile
	cert                      tls.Certificate
	h3, h2, traces            atomic.Int32
	initial, final            atomic.Value
	directSeen, earlyData     atomic.Bool
	allowOnly                 atomic.Value
	blocked, inactiveTrace    atomic.Bool
	donorClosed               atomic.Value // <-chan struct{} when the trace must wait for donor shutdown
	live                      atomic.Pointer[quic.Conn]
	bootstrap, retryBootstrap atomic.Pointer[labGate]
}

// Only designated CONNECT-IP sessions can reach the VPN Gate TCP listener.
// Track its UDP address separately, so bootstrap traffic cannot count as direct traffic.
type labGate struct {
	addr   netip.AddrPort
	accept func(net.Conn)
	peer   atomic.Value
	closed chan struct{}
}

func newLab(t *testing.T, serveQUIC bool) *lab {
	return newLabAt(t, serveQUIC, net.IPv4(127, 0, 0, 1))
}

func newLabAt(t *testing.T, serveQUIC bool, ip net.IP) *lab {
	t.Helper()
	l := new(lab)
	l.p, l.cert = testProfile(t)
	cfg := &tls.Config{Certificates: []tls.Certificate{l.cert}, ClientAuth: tls.RequireAnyClientCert}
	h2 := httptest.NewUnstartedServer(l)
	h2.TLS = cfg.Clone()
	h2.EnableHTTP2 = true
	h2.StartTLS()
	t.Cleanup(h2.Close)
	l.p.h2 = h2.Listener.Addr().(*net.TCPAddr).AddrPort()

	udp, err := net.ListenUDP("udp4", &net.UDPAddr{IP: ip})
	l.p.h3 = must(t, udp, err).LocalAddr().(*net.UDPAddr).AddrPort()
	t.Cleanup(func() { udp.Close() })
	if serveQUIC {
		h3 := &http3.Server{
			TLSConfig: cfg, EnableDatagrams: true, Handler: l,
			QUICConfig: &quic.Config{InitialPacketSize: 1350},
			ConnContext: func(ctx context.Context, c *quic.Conn) context.Context {
				return context.WithValue(ctx, connKey{}, c)
			},
		}
		go h3.Serve(&labSocket{relaySocket: udp, lab: l})
		t.Cleanup(func() { h3.Close() })
	}
	return l
}

// Hide the UDP fast path so the test can intentionally drop direct UDP packets.
type relaySocket interface {
	net.Conn
	net.PacketConn
	SetReadBuffer(int) error
	SetWriteBuffer(int) error
}

type labSocket struct {
	relaySocket
	lab *lab
}

func (s *labSocket) ReadFrom(p []byte) (int, net.Addr, error) {
	for {
		n, src, err := s.relaySocket.ReadFrom(p)
		only, _ := s.lab.allowOnly.Load().(string)
		if err != nil {
			return n, src, err
		}
		if only != "" && src.String() != only {
			s.lab.blocked.Store(true)
			continue
		}
		// quic-go can deliver a datagram before it updates RemoteAddr.
		// Observe the socket instead, and cut off the first path as soon
		// as a packet arrives from the second peer.
		for _, g := range []*labGate{s.lab.bootstrap.Load(), s.lab.retryBootstrap.Load()} {
			if g != nil && g.peer.Load() == src.String() {
				return n, src, nil
			}
		}
		if first := s.lab.initial.Load(); first != nil {
			if src.String() != first {
				s.lab.directSeen.Store(true)
			} else if s.lab.directSeen.Load() {
				continue
			}
		}
		return n, src, nil
	}
}

type connKey struct{}

func (l *lab) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	if r.Method != "CONNECT" || r.TLS.ServerName != "consumer-masque.cloudflareclient.com" ||
		len(r.TLS.PeerCertificates) != 1 || !bytes.Equal(r.TLS.PeerCertificates[0].Raw, l.p.tls.Certificates[0].Certificate[0]) {
		http.Error(w, "invalid WARP handshake", 403)
		return
	}
	var read func() ([]byte, error)
	var write func([]byte) error
	var gate *labGate
	dst := netip.MustParseAddrPort("1.1.1.1:443")
	if r.ProtoMajor == 3 && r.Proto == "cf-connect-ip" {
		switch l.h3.Add(1) {
		case 1:
			gate = l.bootstrap.Load()
		case 2:
			gate = l.retryBootstrap.Load()
		}
		conn := r.Context().Value(connKey{}).(*quic.Conn)
		if gate != nil {
			dst = gate.addr
			gate.peer.Store(conn.RemoteAddr().String())
			defer close(gate.closed)
		} else {
			l.live.Store(conn)
			l.initial.Store(conn.RemoteAddr().String())
		}
		w.WriteHeader(200)
		w.(http.Flusher).Flush()
		s := w.(http3.HTTPStreamer).HTTPStream()
		defer s.Close()
		read = func() ([]byte, error) {
			b, err := s.ReceiveDatagram(r.Context())
			if err != nil || len(b) < 2 || b[0] != 0 {
				return nil, io.EOF
			}
			if gate == nil {
				if !l.directSeen.Load() {
					l.earlyData.Store(true)
				}
				l.final.Store(conn.RemoteAddr().String())
			}
			return b[1:], nil
		}
		write = func(b []byte) error { return s.SendDatagram(append([]byte{0}, b...)) }
	} else if r.ProtoMajor == 2 && r.Header.Get("Cf-Connect-Proto") == "cf-connect-ip" && r.Header.Get("Pq-Enabled") == "false" {
		l.h2.Add(1)
		w.WriteHeader(200)
		w.(http.Flusher).Flush()
		parser := http3.NewCapsuleParser(r.Body)
		read = func() ([]byte, error) {
			kind, body, err := parser.Next()
			if err != nil || kind != 0 {
				return nil, io.EOF
			}
			return io.ReadAll(body)
		}
		write = func(b []byte) error {
			var frame bytes.Buffer
			if err := http3.WriteCapsule(&frame, 0, b); err != nil {
				return err
			}
			_, err := w.Write(frame.Bytes())
			w.(http.Flusher).Flush()
			return err
		}
	} else {
		http.Error(w, "expected CONNECT-IP", 400)
		return
	}
	stack, err := mipstack.New(mipstack.Config{LocalAddresses: []netip.Prefix{netip.PrefixFrom(dst.Addr(), 32)}, MTU: mtu})
	if err != nil {
		return
	}
	defer stack.Close()
	if stack.Start() != nil {
		return
	}
	ln, err := stack.ListenTCP(r.Context(), "tcp4", dst)
	if err != nil {
		return
	}
	defer ln.Close()
	if gate != nil {
		go func() {
			if c, err := ln.Accept(); err == nil {
				defer c.Close()
				gate.accept(c)
			}
		}()
	} else {
		trace := http.Server{Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if r.Method != "GET" || r.Host != "one.one.one.one" || r.URL.Path != "/cdn-cgi/trace" {
				http.NotFound(w, r)
				return
			}
			l.traces.Add(1)
			if closed, ok := l.donorClosed.Load().(<-chan struct{}); ok {
				select {
				case <-closed:
				case <-time.After(time.Second):
					http.Error(w, "donor still in use", http.StatusBadGateway)
					return
				}
			}
			if l.inactiveTrace.Load() {
				fmt.Fprint(w, "loc=NL\ncolo=AMS\nwarp=off\n")
				return
			}
			fmt.Fprint(w, "loc=NL\ncolo=AMS\nwarp=on\n")
		})}
		defer trace.Close()
		go trace.Serve(tls.NewListener(ln, &tls.Config{Certificates: []tls.Certificate{l.cert}}))
	}
	go func() {
		defer stack.Close()
		for {
			b, err := read()
			if err != nil {
				return
			}
			if _, err = stack.Write([][]byte{b}, 0); err != nil {
				return
			}
		}
	}()
	buf, sizes := make([]byte, mtu), make([]int, 1)
	for {
		if _, err := stack.Read([][]byte{buf}, sizes, 0); err != nil {
			return
		}
		if err := write(buf[:sizes[0]]); err != nil {
			return
		}
	}
}

// Validate the server flag separately so a drift in the peer fixture cannot
// turn this into a second ordinary migration test.
func TestDisabledActiveMigration(t *testing.T) {
	if os.Getenv("FSR_QUIC_DISABLED_PEER") != "1" {
		runDisabledPeer(t)
		return
	}
	control := newLab(t, true)
	ctx, cancel := context.WithTimeout(t.Context(), 3*time.Second)
	defer cancel()
	s, err := control.p.openH3(ctx, nil)
	if err != nil {
		t.Fatal(err)
	}
	u, err := directSocket()
	if err != nil {
		s.close()
		t.Fatal(err)
	}
	tr := &quic.Transport{Conn: u, ConnectionIDLength: 20}
	_, err = s.conn.AddPath(tr)
	s.close()
	u.Close()
	tr.Close()
	if err == nil || err.Error() != "server disabled connection migration" {
		t.Fatal("test peer did not disable active migration")
	}
	l := newLab(t, true)
	addr, source, closed := serveDonor(t, l.p.h3)
	l.donorClosed.Store(closed)
	var out, log bytes.Buffer
	o := options{transport: "h3", donor: addr, timeout: 3 * time.Second, verbose: true, expect: "NL"}
	if err := run(t.Context(), l.p, o, &out, &log); err != nil {
		t.Fatal(reason(err))
	}
	checkEvents(t, log.String(), "quic_dial type=ok", "quic_migrate type=switched_local", "quic_migrate type=ok", "trace type=ok")
	if out.String() != "transport=h3 migrated=true loc=NL colo=AMS warp=on\n" || l.initial.Load() != source || !l.directSeen.Load() ||
		l.earlyData.Load() || l.h3.Load() != 1 || l.h2.Load() != 0 || l.traces.Load() != 1 {
		t.Fatal("expected one trace over the same direct session")
	}
	select {
	case <-closed:
	case <-time.After(time.Second):
		t.Fatal("donor still active")
	}
}

func TestBlockedLocalUDP(t *testing.T) {
	l := newLab(t, true)
	addr, source, closed := serveDonor(t, l.p.h3)
	l.allowOnly.Store(source)
	var out, log bytes.Buffer
	o := options{transport: "h3", donor: addr, timeout: time.Second, verbose: true, tun: "usque0",
		openTun: func(string, netip.Addr) (*tunDevice, error) { t.Fatal("unverified TUN"); return nil, errTun }}
	err := run(t.Context(), l.p, o, &out, &log)
	if err != errMigration || reason(err) != "migration_failed" || !l.blocked.Load() || out.Len() != 0 || l.h3.Load() != 1 || l.h2.Load() != 0 || l.traces.Load() != 0 || l.final.Load() != nil {
		t.Fatal("unverified direct path accepted, retried or misreported")
	}
	checkEvents(t, log.String(), "quic_migrate type=switched_local", "trace type=timeout", "quic_migrate type=direct_timeout")
	if strings.Contains(log.String(), "stage=quic_migrate type=ok") {
		t.Fatal("premature migration success")
	}
	select {
	case <-closed:
	case <-time.After(time.Second):
		t.Fatal("blocked UDP kept donor alive")
	}
}

func TestLocalUDPRequiresActiveTrace(t *testing.T) {
	l := newLab(t, true)
	l.inactiveTrace.Store(true)
	addr, _, closed := serveDonor(t, l.p.h3)
	l.donorClosed.Store(closed)
	o := options{transport: "h3", donor: addr, timeout: 4 * time.Second, verbose: true, tun: "usque0",
		openTun: func(string, netip.Addr) (*tunDevice, error) {
			t.Fatal("inactive WARP opened a TUN")
			return nil, errTun
		}}
	var out, log bytes.Buffer
	err := run(t.Context(), l.p, o, &out, &log)
	if !errors.Is(err, errTrace) || reason(err) != "trace_failed" || out.Len() != 0 || l.traces.Load() != 1 || !l.directSeen.Load() || strings.Contains(log.String(), "stage=quic_migrate type=ok") {
		t.Fatal("inactive trace confirmed the new path")
	}
	checkEvents(t, log.String(), "quic_migrate type=switched_local", "trace type=trace_failed")
}

func TestTransports(t *testing.T) {
	for _, tc := range []struct {
		mode   string
		h3, h2 int32
		expect string
	}{
		{"auto", 1, 0, "NL"},
		{"auto", 0, 1, "NL"},
		{"h2", 0, 1, "NL"},
		{"h3", 1, 0, "DE"},
	} {
		t.Run(fmt.Sprintf("%s-h3=%d", tc.mode, tc.h3), func(t *testing.T) {
			l := newLab(t, tc.h3 > 0)
			var out, log bytes.Buffer
			o := options{transport: tc.mode, timeout: 2 * time.Second, expect: tc.expect}
			err := run(t.Context(), l.p, o, &out, &log)
			if (err != nil) != (tc.expect != "NL") || l.h3.Load() != tc.h3 || l.h2.Load() != tc.h2 || l.traces.Load() != 1 {
				t.Fatalf("h3=%d h2=%d trace=%d out=%q log=%q err=%v", l.h3.Load(), l.h2.Load(), l.traces.Load(), out.String(), log.String(), err)
			}
			mode := "h3"
			if tc.h2 == 1 {
				mode = "h2"
			}
			if out.String() != "transport="+mode+" migrated=false loc=NL colo=AMS warp=on\n" {
				t.Fatal(out.String())
			}
			if (tc.mode == "auto" && tc.h2 == 1) != strings.Contains(log.String(), "Retrying") {
				t.Fatal(log.String())
			}
		})
	}
}

func TestFailClosed(t *testing.T) {
	l := newLab(t, true)
	l.p.tls.VerifyConnection = func(tls.ConnectionState) error { return errPeer }
	var out, log bytes.Buffer
	err := run(t.Context(), l.p, options{transport: "auto", timeout: 2 * time.Second}, &out, &log)
	if !errors.Is(err, errPeer) || out.Len() != 0 || log.Len() != 0 || l.h2.Load() != 0 {
		t.Fatalf("unexpected pin failure: %v", err)
	}
}
