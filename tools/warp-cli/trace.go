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

// trace owns the CONNECT-IP link. Only the in-process stack has a route to
// the probe. There is no kernel TUN, DNS lookup, host proxy or direct retry.
func (p profile) trace(ctx context.Context, link *connectip.Conn) (observation, error) {
	var wg sync.WaitGroup
	defer wg.Wait()
	defer link.Close()
	link.SetAllowAnyRoute(true) // WARP does not advertise CONNECT-IP routes
	stack, err := mipstack.New(mipstack.Config{LocalAddresses: []netip.Prefix{netip.PrefixFrom(p.local, 32)}, MTU: mtu})
	if err != nil {
		return observation{}, err
	}
	defer stack.Close()
	if err := stack.Start(); err != nil {
		return observation{}, err
	}
	ctx, cancel := context.WithCancelCause(ctx)
	defer cancel(nil)
	wg.Go(func() {
		for {
			packet, err := link.ReadPacketZeroCopy()
			if err == nil {
				_, err = stack.Write([][]byte{packet}, 0)
			}
			if err != nil {
				cancel(fmt.Errorf("receive packet: %w", err))
				return
			}
		}
	})
	wg.Go(func() {
		buf, sizes := make([]byte, mtu), make([]int, 1)
		for {
			if _, err := stack.Read([][]byte{buf}, sizes, 0); err != nil {
				cancel(err)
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
