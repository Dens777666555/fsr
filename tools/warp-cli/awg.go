package main

import (
	"context"
	"crypto/rand"
	"encoding/binary"
	"fmt"
	"io"
	randv2 "math/rand/v2"
	"net/netip"
	"os"
	"runtime"
	"sync"
	"sync/atomic"
	"time"

	"github.com/metacubex/mipstack"
	"golang.zx2c4.com/wireguard/device"
	"golang.zx2c4.com/wireguard/tun"
)

// Cloudflare speaks ordinary WireGuard. Use only the AmneziaWG junk
// preamble (Jc=4, Jmin=40, Jmax=70). S1=S2=0 and H1..H4=1..4.
// Never change, pad or re-encode a WireGuard datagram.
func awgPreamble(w io.Writer, packet []byte) error {
	if len(packet) != device.MessageInitiationSize || binary.LittleEndian.Uint32(packet) != device.MessageInitiationType {
		return nil
	}
	var junk [70]byte
	for range 4 {
		b := junk[:40+randv2.IntN(31)]
		rand.Read(b)
		// Never impersonate a WireGuard message.
		b[0] |= 0x80
		if n, err := w.Write(b); err != nil {
			return err
		} else if n != len(b) {
			return io.ErrShortWrite
		}
	}
	return nil
}

func awgEndpoints() []netip.AddrPort {
	peers := make([]netip.AddrPort, 0, 20)
	for _, ip := range []string{"162.159.192.1", "162.159.192.2", "162.159.193.1", "188.114.96.1", "188.114.97.1"} {
		for _, port := range []uint16{2408, 500, 1701, 4500} {
			peers = append(peers, netip.AddrPortFrom(netip.MustParseAddr(ip), port))
		}
	}
	return peers
}

// WireGuard sees a single tun.Device. Until an authenticated HTTPS trace
// succeeds it can reach only the in-process TCP stack. Then the same peer,
// socket and keys serve the exclusive router TUN, without a second tunnel.
type awgTun struct {
	stack  *mipstack.Stack
	active atomic.Pointer[tunDevice]
	events chan tun.Event
	mu     sync.Mutex
	closed bool
}

func (*awgTun) File() *os.File             { return nil }
func (*awgTun) MTU() (int, error)          { return mtu, nil }
func (*awgTun) BatchSize() int             { return 1 }
func (*awgTun) Name() (string, error)      { return "warp", nil }
func (t *awgTun) Events() <-chan tun.Event { return t.events }

func (t *awgTun) Read(bufs [][]byte, sizes []int, offset int) (int, error) {
	if t.active.Load() == nil {
		n, err := t.stack.Read(bufs, sizes, offset)
		if err == nil || t.active.Load() == nil {
			return n, err
		}
	}
	n, err := t.active.Load().Read(bufs[0][offset : offset+mtu])
	if err != nil {
		return 0, err
	}
	sizes[0] = n
	return 1, nil
}

func (t *awgTun) Write(bufs [][]byte, offset int) (int, error) {
	active := t.active.Load()
	if active == nil {
		return t.stack.Write(bufs, offset)
	}
	for i, b := range bufs {
		if _, err := active.Write(b[offset:]); err != nil {
			return i, err
		}
	}
	return len(bufs), nil
}

func (t *awgTun) attach(next *tunDevice) error {
	t.mu.Lock()
	defer t.mu.Unlock()
	if t.closed || t.active.Load() != nil {
		next.Close()
		return errTun
	}
	t.active.Store(next)
	t.stack.Close() // wake the pending read so it switches to the real interface
	return nil
}

func (t *awgTun) Close() error {
	t.mu.Lock()
	defer t.mu.Unlock()
	if !t.closed {
		t.closed = true
		close(t.events)
		if active := t.active.Load(); active != nil {
			return active.Close()
		}
		return t.stack.Close()
	}
	return nil
}

type awgSession struct {
	dev     *device.Device
	adapter *awgTun
	exit    observation
}

func tryAWG(ctx context.Context, keys wgProfile, peer netip.AddrPort, trace profile) (*awgSession, error) {
	stack, err := mipstack.New(mipstack.Config{LocalAddresses: []netip.Prefix{netip.PrefixFrom(keys.local, 32)}, MTU: mtu})
	if err != nil {
		return nil, errTun
	}
	if err = stack.Start(); err != nil {
		stack.Close()
		return nil, errTun
	}
	adapter := &awgTun{stack: stack, events: make(chan tun.Event)}
	dev := device.NewDevice(adapter, &peerBind{peer: peer, awg: true}, device.NewLogger(device.LogLevelSilent, ""))
	// AllowedIPs is local to this device. Only FSR's existing route hook
	// decides which groups, if any, should use the interface.
	cfg := fmt.Sprintf("private_key=%s\npublic_key=%s\nendpoint=%s\nallowed_ip=0.0.0.0/0\npersistent_keepalive_interval=25\n", keys.private, keys.public, peer)
	if dev.IpcSet(cfg) != nil || dev.Up() != nil {
		dev.Close()
		return nil, errLoss
	}
	exit, err := trace.observe(ctx, stack)
	if err != nil || ctx.Err() != nil {
		dev.Close()
		return nil, errTrace
	}
	return &awgSession{dev: dev, adapter: adapter, exit: exit}, nil
}

func selectAWG(ctx context.Context, peers []netip.AddrPort, attempt func(context.Context, netip.AddrPort) (*awgSession, error)) (*awgSession, error) {
	for _, peer := range peers {
		if err := ctx.Err(); err != nil {
			return nil, err
		}
		probe, cancel := context.WithTimeout(ctx, 1750*time.Millisecond)
		session, err := attempt(probe, peer)
		cancel()
		if err == nil || err == errTun {
			return session, err
		}
	}
	return nil, errTrace
}

func (o options) serveAWG(ctx context.Context, s *awgSession, local netip.Addr) error {
	defer s.dev.Close()
	open := o.openTun
	if open == nil {
		open = openTun
	}
	tun, err := open(o.tun, local)
	if err != nil || s.adapter.attach(tun) != nil {
		return errTun
	}
	if o.event(ctx, "connected") != nil {
		return errTun
	}
	cleanup, err := o.publish(tun.index, s.exit)
	if err != nil {
		return errTun
	}
	defer cleanup()
	select {
	case <-ctx.Done():
		return ctx.Err()
	case <-s.dev.Wait():
		return errLoss
	}
}

func (o options) runAWG(ctx context.Context, stderr io.Writer) error {
	if runtime.GOOS != "linux" {
		return errTun
	}
	startup, cancel := context.WithTimeout(ctx, o.timeout)
	defer cancel()
	keys, err := awgProfile(startup, o.config, registrationClient())
	if err != nil {
		return err
	}
	d := &diagnostics{out: stderr, start: time.Now()}
	s, err := selectAWG(startup, awgEndpoints(), func(probe context.Context, peer netip.AddrPort) (*awgSession, error) {
		d.attempt++
		session, err := tryAWG(probe, keys, peer, profile{})
		if o.verbose {
			if err == nil {
				d.event("awg", "ok")
			} else {
				d.event("awg", "unconfirmed")
			}
		}
		return session, err
	})
	if err != nil {
		return err
	}
	cancel()
	return o.serveAWG(ctx, s, keys.local)
}
