package main

import (
	"bytes"
	"context"
	"errors"
	"strings"
	"testing"
	"testing/synctest"
	"time"
)

type testPath struct {
	probeErr, switchErr error
	probes, switches    int
}

func (p *testPath) Probe(context.Context) error { p.probes++; return p.probeErr }
func (p *testPath) Switch() error               { p.switches++; return p.switchErr }

func TestMigrationFailures(t *testing.T) {
	private := errors.New("no connection ID available: 192.0.2.1 secret")
	for _, tc := range []struct {
		want                  string
		add, probe, switchErr error
		probes, switches      int
	}{
		{"add_path_disabled", errors.New("server disabled connection migration"), nil, nil, 0, 0},
		{"add_path_failed", private, nil, nil, 0, 0},
		{"add_path_failed", errors.New("cannot add path before handshake completion"), nil, nil, 0, 0},
		{"probe_timeout", nil, context.DeadlineExceeded, nil, 1, 0},
		{"probe_failed", nil, private, nil, 1, 0},
		{"switch_failed", nil, nil, private, 1, 1},
	} {
		t.Run(tc.want, func(t *testing.T) {
			var log bytes.Buffer
			diag := &diagnostics{out: &log, start: time.Now(), attempt: 1}
			p := &testPath{probeErr: tc.probe, switchErr: tc.switchErr}
			adds := 0
			err := migratePath(t.Context(), diag, func() (migrationPath, error) {
				adds++
				return p, tc.add
			})
			if err != errMigration || adds != 1 || p.probes != tc.probes || p.switches != tc.switches {
				t.Fatalf("unexpected calls: add=%d probe=%d switch=%d", adds, p.probes, p.switches)
			}
			checkEvents(t, log.String(), "quic_migrate type="+tc.want)
			if strings.Count(log.String(), "\n") != 1+tc.probes+tc.switches {
				t.Fatal("ambiguous failure stage")
			}
		})
	}
}

// The pinned quic-go queues probes for late IDs. Exercise the conditional
// retry with an explicit AddPath rejection, without a network or real sleeps.
func TestMigrationCIDRetry(t *testing.T) {
	for _, tc := range []struct {
		name                 string
		rejections, calls    int
		cancelAfter, elapsed time.Duration
	}{
		{"immediate", 0, 1, 0, 0},
		{"last-retry", 5, 6, 0, 875 * time.Millisecond},
		{"exhausted", 6, 6, 0, 875 * time.Millisecond},
		{"cancel-during-wait", 6, 2, 210 * time.Millisecond, 210 * time.Millisecond},
	} {
		t.Run(tc.name, func(t *testing.T) {
			synctest.Test(t, func(t *testing.T) {
				ctx, cancel := context.WithCancel(t.Context())
				defer cancel()
				if tc.cancelAfter > 0 {
					time.AfterFunc(tc.cancelAfter, cancel)
				}
				var log bytes.Buffer
				diag := &diagnostics{out: &log, start: time.Now(), attempt: 6}
				p := &testPath{}
				calls := 0
				err := migratePath(ctx, diag, func() (migrationPath, error) {
					calls++
					if calls <= tc.rejections {
						return nil, errors.New("no connection ID available")
					}
					return p, nil
				})
				if calls != tc.calls || time.Since(diag.start) != tc.elapsed {
					t.Fatalf("calls=%d elapsed=%v", calls, time.Since(diag.start))
				}
				if strings.Count(log.String(), "type=add_path_no_cid attempt=6 ") != min(tc.calls, tc.rejections) {
					t.Fatal("incorrect retry diagnostics")
				}
				if tc.rejections < tc.calls {
					if err != nil || p.probes != 1 || p.switches != 1 {
						t.Fatal("path not validated exactly once")
					}
					checkEvents(t, log.String(), "quic_migrate type=add_path_ok", "quic_migrate type=probe_ok")
				} else if err != errMigration || p.probes != 0 || p.switches != 0 {
					t.Fatal("continued after rejected path")
				}
			})
		})
	}
}

func TestVerboseProbeTimeout(t *testing.T) {
	l := newLab(t, true)
	addr, relay, _ := serveDonor(t, l.p.h3)
	l.allowOnly.Store(relay)
	o := options{transport: "h3", donor: addr, timeout: time.Second, verbose: true}
	var out, log bytes.Buffer
	err := run(t.Context(), l.p, o, &out, &log)
	if err != errMigration || out.Len() != 0 || l.traces.Load() != 0 || l.h2.Load() != 0 {
		t.Fatal("probe timeout changed public result or allowed traffic")
	}
	checkEvents(t, log.String(), "quic_dial type=ok", "quic_migrate type=add_path_ok", "quic_migrate type=probe_timeout")
	if strings.Contains(log.String(), "switch_failed") || strings.Contains(log.String(), "add_path_no_cid") {
		t.Fatal("attributed packet loss to the wrong stage")
	}
}
