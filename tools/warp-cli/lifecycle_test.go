package main

import (
	"context"
	"errors"
	"io"
	"net/netip"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"

	"github.com/metacubex/mipstack"
)

type testTun struct{ *mipstack.Stack }

func (tun testTun) Read(p []byte) (int, error) {
	var sizes [1]int
	_, err := tun.Stack.Read([][]byte{p}, sizes[:], 0)
	return sizes[0], err
}
func (tun testTun) Write(p []byte) (int, error) {
	_, err := tun.Stack.Write([][]byte{p}, 0)
	return len(p), err
}

func TestPersistentMigration(t *testing.T) {
	for _, termination := range []string{"signal", "peer"} {
		t.Run(termination, func(t *testing.T) {
			l := newLab(t, true)
			addr, _, closed := serveDonor(t, l.p.h3)
			status := filepath.Join(t.TempDir(), "usque-loc")
			o, err := parseFlags([]string{"-donor", addr.String(), "-timeout", "2s", "-expect", "NL", "-tun", "usque0", "-status-file", status}, io.Discard)
			if err != nil {
				t.Fatal(err)
			}
			stack, err := mipstack.New(mipstack.Config{LocalAddresses: []netip.Prefix{netip.PrefixFrom(l.p.local, 32)}, MTU: mtu})
			if err != nil {
				t.Fatal(err)
			}
			defer stack.Close()
			if err = stack.Start(); err != nil {
				t.Fatal(err)
			}
			o.openTun = func(name string, local netip.Addr) (*tunDevice, error) {
				if name != "usque0" || local != l.p.local || l.traces.Load() != 1 {
					return nil, errTun
				}
				return &tunDevice{testTun{stack}, 77}, nil
			}
			ctx, cancel := context.WithCancel(t.Context())
			defer cancel()
			done := make(chan error, 1)
			go func() { done <- run(ctx, l.p, o, io.Discard, io.Discard) }()
			deadline := time.After(4 * time.Second)
			for {
				if data, err := os.ReadFile(status); err == nil {
					if !strings.HasSuffix(string(data), " usque0:77 NL AMS on\n") {
						t.Fatal("wrong status")
					}
					if fi, err := os.Stat(status); err != nil || runtime.GOOS != "windows" && fi.Mode().Perm() != 0600 {
						t.Fatal("unsafe status permissions")
					}
					break
				}
				select {
				case err := <-done:
					t.Fatalf("premature termination %v", err)
				case <-deadline:
					t.Fatal("no trace cache")
				case <-time.After(10 * time.Millisecond):
				}
			}
			select {
			case <-closed:
			case <-time.After(time.Second):
				t.Fatal("relay still open")
			}
			// Exceed the startup deadline, then use a second TCP/TLS session
			// via the host-facing packet device in the same CONNECT-IP link.
			if termination == "signal" {
				time.Sleep(o.timeout)
			}
			probe, stop := context.WithTimeout(ctx, 2*time.Second)
			defer stop()
			exit, err := l.p.observe(probe, stack)
			if err != nil || exit.loc != "NL" || l.traces.Load() != 2 || l.h3.Load() != 1 {
				t.Fatalf("TUN traffic failed: %v", err)
			}
			want := errLoss
			if termination == "signal" {
				cancel()
				want = context.Canceled
			} else {
				l.live.Load().CloseWithError(0, "finished")
			}
			select {
			case err := <-done:
				if !errors.Is(err, want) {
					t.Fatalf("shutdown: %v, want %v", err, want)
				}
			case <-time.After(3 * time.Second):
				t.Fatal("stuck on termination")
			}
			if _, err := os.Stat(status); !os.IsNotExist(err) {
				t.Fatal("stale status")
			}
		})
	}
}

func TestWrongCountryNeverOpensTun(t *testing.T) {
	l := newLab(t, true)
	o := options{transport: "h3", timeout: 2 * time.Second, tun: "usque0", expect: "JP", openTun: func(string, netip.Addr) (*tunDevice, error) { t.Fatal("opened TUN early"); return nil, errTun }}
	if err := run(t.Context(), l.p, o, io.Discard, io.Discard); !errors.Is(err, errMismatch) {
		t.Fatal(err)
	}
}

func TestPublishDoesNotClearNewerStatus(t *testing.T) {
	o := options{tun: "usque0", status: filepath.Join(t.TempDir(), "trace")}
	cleanup, err := o.publish(2, observation{"NL", "AMS", "on"})
	if err != nil {
		t.Fatal(err)
	}
	next, err := o.publish(3, observation{"FI", "HEL", "plus"})
	if err != nil {
		t.Fatal(err)
	}
	defer next()
	cleanup()
	if data, err := os.ReadFile(o.status); err != nil || !strings.HasSuffix(string(data), "usque0:3 FI HEL plus\n") {
		t.Fatal("cleared new interface's trace")
	}
}
