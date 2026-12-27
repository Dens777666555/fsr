package main

import (
	"context"
	"crypto/tls"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/netip"
	"strings"
	"sync"
	"sync/atomic"

	connectip "github.com/Diniboy1123/connect-ip-go"
	"github.com/metacubex/mipstack"
)

const mtu = 1280

var errTrace = errors.New("unconfirmed WARP trace")

type observation struct {
	loc, colo, warp string
}

func validCode(s string, length int) bool {
	if len(s) != length {
		return false
	}
	for _, c := range s {
		if c < 'A' || c > 'Z' {
			return false
		}
	}
	return true
}

func parseTrace(r io.Reader) (observation, error) {
	const maxBytes = 8192
	data, err := io.ReadAll(io.LimitReader(r, maxBytes+1))
	if err != nil {
		return observation{}, err
	}
	if len(data) > maxBytes {
		return observation{}, fmt.Errorf("%w: response too large", errTrace)
	}
	var exit observation
	fields := map[string]*string{"loc": &exit.loc, "colo": &exit.colo, "warp": &exit.warp}
	for line := range strings.Lines(string(data)) {
		key, value, ok := strings.Cut(strings.TrimRight(line, "\r\n"), "=")
		field := fields[key]
		if !ok || field == nil {
			continue
		}
		if *field != "" || value == "" {
			return observation{}, fmt.Errorf("%w: empty or duplicate %s", errTrace, key)
		}
		*field = value
	}
	if !validCode(exit.loc, 2) || !validCode(exit.colo, 3) || (exit.warp != "on" && exit.warp != "plus") {
		return observation{}, fmt.Errorf("%w: expected loc, colo and active warp", errTrace)
	}
	return exit, nil
}

// The bootstrap TCP socket and the final HTTPS trace both use a private
// single-address stack. Only the verified final connection can take a host TUN.
type warpStack struct {
	ctx        context.Context
	cancel     context.CancelCauseFunc
	stack      *mipstack.Stack
	link       *connectip.Conn
	active     atomic.Pointer[tunDevice]
	wg         sync.WaitGroup
	senderDone chan struct{}
}

func (b *warpStack) close() {
	b.cancel(nil)
	b.stack.Close()
	b.link.Close()
	b.wg.Wait()
}

func (p profile) startStack(ctx context.Context, link *connectip.Conn) (*warpStack, error) {
	link.SetAllowAnyRoute(true) // WARP does not advertise CONNECT-IP routes
	stack, err := mipstack.New(mipstack.Config{LocalAddresses: []netip.Prefix{netip.PrefixFrom(p.local, 32)}, MTU: mtu})
	if err != nil {
		link.Close()
		return nil, err
	}
	if err := stack.Start(); err != nil {
		stack.Close()
		link.Close()
		return nil, err
	}
	ctx, cancel := context.WithCancelCause(ctx)
	b := &warpStack{ctx: ctx, cancel: cancel, stack: stack, link: link, senderDone: make(chan struct{})}
	b.wg.Go(func() {
		for {
			packet, err := link.ReadPacketZeroCopy()
			if err == nil {
				if tun := b.active.Load(); tun != nil {
					_, err = tun.Write(packet)
				} else {
					_, err = stack.Write([][]byte{packet}, 0)
					if err != nil && b.active.Load() != nil {
						continue
					}
				}
			}
			if err != nil {
				cancel(errLoss)
				return
			}
		}
	})
	b.wg.Go(func() {
		defer close(b.senderDone)
		buf, sizes := make([]byte, mtu), make([]int, 1)
		for {
			if _, err := stack.Read([][]byte{buf}, sizes, 0); err != nil {
				if b.active.Load() == nil {
					cancel(err)
				}
				return
			}
			icmp, err := link.WritePacket(buf[:sizes[0]])
			if err == nil && len(icmp) != 0 {
				_, err = stack.Write([][]byte{icmp}, 0)
			}
			if err != nil {
				cancel(fmt.Errorf("send packet: %w", err))
				return
			}
		}
	})
	return b, nil
}

// Keep one CONNECT-IP reader across the trace → TUN handoff.
func (p profile) serve(ctx context.Context, link *connectip.Conn, a *attempt) (observation, error) {
	b, err := p.startStack(ctx, link)
	if err != nil {
		a.diag.failed(ctx, traceExit, err, "stack_failed")
		return observation{}, err
	}
	defer b.close()
	ctx = b.ctx
	exit, err := p.observe(ctx, b.stack)
	if err != nil {
		code := failureCode(ctx, err, "trace_failed")
		a.diag.event(traceExit, code)
		if a.migrated() && (code == "timeout" || errors.Is(context.Cause(ctx), errLoss)) {
			if code == "timeout" {
				a.diag.event(quicMigrate, "direct_timeout")
			} else {
				a.diag.event(quicMigrate, "direct_failed")
			}
			return observation{}, errMigration
		}
		return exit, fmt.Errorf("%w: %w", errTrace, err)
	}
	if a.migrated() {
		// The first valid trace proves return traffic after donor shutdown.
		a.diag.event(quicMigrate, "ok")
	}
	if a.expect != "" && exit.loc != a.expect {
		a.diag.event(traceExit, "country_mismatch")
		return exit, errMismatch
	}
	a.diag.event(traceExit, "ok")
	if a.tun == "" {
		return exit, nil
	}
	if !a.timer.Stop() || ctx.Err() != nil {
		return exit, context.DeadlineExceeded
	}
	a.started = true
	open := a.openTun
	if open == nil {
		open = openTun
	}
	tun, err := open(a.tun, p.local)
	if err != nil {
		return exit, errTun
	}
	defer tun.Close()
	b.active.Store(tun)
	b.stack.Close()
	<-b.senderDone
	b.wg.Go(func() {
		buf := make([]byte, mtu)
		for {
			n, err := tun.Read(buf)
			if err != nil || n == 0 {
				b.cancel(errLoss)
				return
			}
			icmp, err := link.WritePacket(buf[:n])
			if err == nil && len(icmp) > 0 {
				_, err = tun.Write(icmp)
			}
			if err != nil {
				b.cancel(errLoss)
				return
			}
		}
	})
	if a.event(ctx, "connected") != nil {
		return exit, errTun
	}
	cleanup, err := a.publish(tun.index, exit)
	if err != nil {
		return exit, errTun
	}
	defer cleanup()
	<-ctx.Done()
	return exit, context.Cause(ctx)
}

func (p profile) observe(ctx context.Context, stack *mipstack.Stack) (observation, error) {
	tr := &http.Transport{
		DisableKeepAlives:  true,
		DisableCompression: true,
		TLSClientConfig:    &tls.Config{RootCAs: p.traceRoots, MinVersion: tls.VersionTLS12},
		DialContext: func(_ context.Context, _, _ string) (net.Conn, error) {
			return stack.DialTCP(ctx, "tcp4", netip.AddrPort{}, netip.MustParseAddrPort("1.1.1.1:443"))
		},
	}
	defer tr.CloseIdleConnections()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, "https://one.one.one.one/cdn-cgi/trace", nil)
	if err != nil {
		return observation{}, err
	}
	resp, err := tr.RoundTrip(req)
	if err != nil {
		return observation{}, fmt.Errorf("trace: %w", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return observation{}, fmt.Errorf("%w: HTTP %d", errTrace, resp.StatusCode)
	}
	return parseTrace(resp.Body)
}
