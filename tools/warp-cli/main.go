// warp-cli opens a single WARP tunnel and measures its exit without changing host routes.
package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"io"
	"net/netip"
	"os"
	"os/signal"
	"strings"
	"time"
)

type options struct {
	config, transport, expect string
	donor                     netip.AddrPort
	timeout                   time.Duration
}

func parseFlags(args []string, stderr io.Writer) (options, error) {
	var o options
	fs := flag.NewFlagSet("warp-cli", flag.ContinueOnError)
	fs.SetOutput(stderr)
	fs.StringVar(&o.config, "config", "config.json", "existing usque profile")
	fs.StringVar(&o.transport, "transport", "auto", "auto (h3 then h2), h3 or h2")
	donor := fs.String("donor", "", "temporary SOCKS5 UDP relay (IPv4:port, no auth, h3 only)")
	fs.StringVar(&o.expect, "expect", "", "require this two-letter exit country")
	fs.DurationVar(&o.timeout, "timeout", 15*time.Second, "timeout per transport attempt, including trace")
	if err := fs.Parse(args); err != nil {
		return o, err
	}
	if fs.NArg() != 0 || o.timeout <= 0 || o.config == "" {
		return o, errors.New("expected flags only, a profile path and a positive timeout")
	}
	if o.transport != "auto" && o.transport != "h3" && o.transport != "h2" {
		return o, errors.New("transport must be auto, h3 or h2")
	}
	o.expect = strings.ToUpper(o.expect)
	if o.expect != "" && !validCode(o.expect, 2) {
		return o, errors.New("expected a two-letter country code")
	}
	var useDonor bool
	fs.Visit(func(f *flag.Flag) { useDonor = useDonor || f.Name == "donor" })
	if useDonor {
		if o.transport == "h2" {
			return o, errors.New("a donor requires QUIC")
		}
		addr, err := netip.ParseAddrPort(*donor)
		if err != nil || !addr.Addr().Is4() || addr.Port() == 0 || addr.Addr().IsUnspecified() || addr.Addr().IsMulticast() {
			return o, errors.New("donor must be IPv4:port without credentials")
		}
		o.transport, o.donor = "h3", addr
	}
	return o, nil
}

func run(ctx context.Context, p profile, o options, stdout, stderr io.Writer) error {
	modes := []string{o.transport}
	if o.transport == "auto" {
		modes = []string{"h3", "h2"}
	}
	for i, mode := range modes {
		attempt, cancel := context.WithTimeout(ctx, o.timeout)
		var exit observation
		var err error
		if mode == "h3" {
			exit, err = p.checkH3(attempt, o.donor)
		} else {
			exit, err = p.checkH2(attempt)
		}
		cancel()
		if err != nil {
			if i+1 == len(modes) || ctx.Err() != nil || errors.Is(err, errPeer) || errors.Is(err, errTrace) {
				return fmt.Errorf("%s: %w", mode, err)
			}
			fmt.Fprintf(stderr, "h3: %v. Retrying via h2\n", err)
			continue
		}
		fmt.Fprintf(stdout, "transport=%s migrated=%t loc=%s colo=%s warp=%s\n",
			mode, o.donor.IsValid(), exit.loc, exit.colo, exit.warp)
		if o.expect != "" && exit.loc != o.expect {
			return fmt.Errorf("expected loc=%s, got %s", o.expect, exit.loc)
		}
		return nil
	}
	return errors.New("no transport selected")
}

func main() {
	o, err := parseFlags(os.Args[1:], os.Stderr)
	if errors.Is(err, flag.ErrHelp) {
		return
	}
	if err == nil {
		var p profile
		p, err = loadProfile(o.config)
		if err == nil {
			ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt)
			err = run(ctx, p, o, os.Stdout, os.Stderr)
			stop()
		}
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, "warp-cli:", err)
		os.Exit(1)
	}
}
