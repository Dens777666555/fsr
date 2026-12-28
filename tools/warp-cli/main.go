// warp-cli measures a WARP exit or serves an explicitly requested Linux TUN.
package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"io"
	"log"
	"net/netip"
	"os"
	"os/signal"
	"path/filepath"
	"strings"
	"syscall"
	"time"
)

type options struct {
	config, transport, expect string
	sni                       string
	endpoint                  netip.Addr
	port                      int
	donor                     netip.AddrPort
	auth                      credentials
	wg                        string
	ovpn                      []string
	ovpnRoute, ovpnAuth       string
	ovpnRSA, verbose          bool
	tun, status, hook         string
	timeout                   time.Duration
	checkDonor, awg           bool
	openTun                   func(string, netip.Addr) (*tunDevice, error)
}

func (o options) migrated() bool {
	return o.donor.IsValid() || o.wg != "" || len(o.ovpn) > 0
}

var (
	errDonor     = errors.New("donor unavailable")
	errMigration = errors.New("QUIC migration failed")
	errMismatch  = errors.New("unexpected exit country")
	errTun       = errors.New("TUN setup failed")
	errLoss      = errors.New("tunnel disconnected")
)

func parseFlags(args []string, stderr io.Writer) (options, error) {
	var o options
	fs := flag.NewFlagSet("warp-cli", flag.ContinueOnError)
	fs.SetOutput(io.Discard) // flag errors can echo input
	fs.BoolVar(&o.awg, "awg", false, "serve WARP over WireGuard with an AWG preamble (register on first use, accepting Cloudflare terms)")
	fs.StringVar(&o.config, "config", "config.json", "usque profile (with -awg: separate private awg.json)")
	fs.StringVar(&o.transport, "transport", "auto", "auto (h3 then h2), h3 or h2")
	fs.StringVar(&o.sni, "sni", defaultSNI, "WARP TLS server name")
	endpoint := fs.String("endpoint", "", "override the profile's public IPv4 endpoint")
	fs.IntVar(&o.port, "port", defaultPort, "WARP endpoint port")
	donor := fs.String("donor", "", "SOCKS5 UDP relay (IPv4:port or env for WARP_DONOR_ADDR)")
	fs.BoolVar(&o.checkDonor, "check-donor", false, "validate SOCKS5 or WireGuard settings offline")
	fs.StringVar(&o.wg, "wg", "", "single-peer WireGuard profile")
	fs.BoolVar(&o.verbose, "v", false, "report safe startup stages and elapsed milliseconds on stderr")
	fs.BoolVar(&o.ovpnRSA, "ovpn-tls12-rsa", false, "also offer legacy RSA/AES suites for OpenVPN TLS 1.2 only")
	fs.StringVar(&o.ovpnAuth, "ovpn-auth", "auto", "VPN Gate authentication: auto, cert only or vpn (public VPN Gate login)")
	fs.StringVar(&o.ovpnRoute, "ovpn-route", "direct", "VPN Gate TCP path: direct, warp (required) or auto (prefer WARP)")
	fs.Func("ovpn", "VPN Gate inline OpenVPN profile (up to six in order)", func(s string) error {
		if s == "" || len(o.ovpn) >= 6 {
			return errDonor
		}
		o.ovpn = append(o.ovpn, s)
		return nil
	})
	fs.StringVar(&o.tun, "tun", "", "serve this new Linux TUN after trace verification")
	fs.StringVar(&o.status, "status-file", "", "atomic, private trace cache for -tun")
	fs.StringVar(&o.hook, "route-hook", "", "absolute path to the managed service event handler")
	fs.StringVar(&o.expect, "expect", "", "require this two-letter exit country")
	fs.DurationVar(&o.timeout, "timeout", 15*time.Second, "startup timeout per attempt, including trace")
	if err := fs.Parse(args); err != nil {
		if errors.Is(err, flag.ErrHelp) {
			fs.SetOutput(stderr)
			fs.PrintDefaults()
			return o, err
		}
		return o, errors.New("invalid option")
	}
	if fs.NArg() != 0 || o.timeout <= 0 || o.config == "" || o.port < 1 || o.port > 65535 || !validDomain(o.sni) {
		return o, errors.New("invalid WARP settings")
	}
	present := map[string]bool{}
	fs.Visit(func(f *flag.Flag) { present[f.Name] = true })
	// Preserve the profile and injected transport addresses unless overridden.
	if !present["port"] {
		o.port = 0
	}
	if !present["sni"] {
		o.sni = ""
	}
	if present["endpoint"] {
		ip, err := netip.ParseAddr(*endpoint)
		if err != nil || !publicIPv4(ip) {
			return o, errors.New("expected public IPv4 endpoint")
		}
		o.endpoint = ip
	}
	if o.transport != "auto" && o.transport != "h3" && o.transport != "h2" {
		return o, errors.New("invalid transport")
	}
	o.expect = strings.ToUpper(o.expect)
	if o.expect != "" && !validCode(o.expect, 2) {
		return o, errors.New("expected a two-letter country code")
	}
	if o.awg && !present["tun"] {
		o.tun = "usque0"
	}
	if present["tun"] && !validTunName(o.tun) || present["status-file"] && (o.status == "" || o.tun == "") ||
		present["route-hook"] && (!filepath.IsAbs(o.hook) || o.status == "") {
		return o, errTun
	}
	if o.awg {
		for name := range present {
			switch name {
			case "awg", "config", "tun", "status-file", "route-hook", "timeout", "v":
			default:
				return o, errAWGProfile
			}
		}
		if !present["config"] {
			o.config = "awg.json"
		}
		if !present["timeout"] {
			o.timeout = 45 * time.Second
		}
		if filepath.Base(o.config) == "config.json" {
			return o, errAWGProfile
		}
		if o.status != "" {
			// Publishing the trace must never replace either transport's profile.
			config, err1 := filepath.Abs(o.config)
			status, err2 := filepath.Abs(o.status)
			if err1 != nil || err2 != nil || status == config ||
				filepath.Base(status) == "config.json" || filepath.Base(status) == "awg.json" {
				return o, errAWGProfile
			}
		}
		return o, nil
	}
	kinds := 0
	for _, name := range []string{"donor", "wg", "ovpn"} {
		if present[name] {
			kinds++
		}
	}
	if kinds > 1 || kinds == 1 && o.transport == "h2" || present["wg"] && o.wg == "" {
		return o, errDonor
	}
	if present["ovpn-auth"] && (!present["ovpn"] || o.ovpnAuth != "auto" && o.ovpnAuth != "cert" && o.ovpnAuth != "vpn") {
		return o, errDonor
	}
	if present["ovpn-tls12-rsa"] && !present["ovpn"] {
		return o, errDonor
	}
	if present["ovpn-route"] && (!present["ovpn"] || o.ovpnRoute != "auto" && o.ovpnRoute != "warp" && o.ovpnRoute != "direct") {
		return o, errDonor
	}
	if o.checkDonor && (o.tun != "" || !present["wg"] && !present["donor"]) {
		return o, errDonor
	}
	if kinds == 1 {
		o.transport = "h3"
	}
	if present["donor"] {
		if *donor == "env" {
			if f := os.Getenv("WARP_DONOR_ENV_FILE"); f != "" && importDonorEnv(f) != nil {
				return o, errDonor
			}
			*donor = os.Getenv("WARP_DONOR_ADDR")
		}
		addr, err := netip.ParseAddrPort(*donor)
		if err != nil || !addr.Addr().Is4() || addr.Port() == 0 || addr.Addr().IsUnspecified() || addr.Addr().IsMulticast() || addr.Addr().As4()[0] >= 240 {
			return o, errDonor
		}
		o.donor = addr
		o.auth = credentials{os.Getenv("WARP_DONOR_USER"), os.Getenv("WARP_DONOR_PASS")}
		if !o.auth.valid() {
			return o, errDonor
		}
	}
	return o, nil
}

// Public errors are a closed vocabulary. Never print network/library errors,
// request bodies, paths, raw flags, configuration or inherited credentials.
func reason(err error) string {
	switch {
	case errors.Is(err, errRegistration):
		return "awg_registration_failed"
	case errors.Is(err, errAWGProfile):
		return "awg_profile_failed"
	case errors.Is(err, errPeer):
		return "peer_mismatch"
	case errors.Is(err, errMismatch):
		return "country_mismatch"
	case errors.Is(err, errMigration):
		return "migration_failed"
	case errors.Is(err, errDonor):
		return "donor_failed"
	case errors.Is(err, errTrace):
		return "trace_failed"
	case errors.Is(err, errTun):
		return "tun_failed"
	case errors.Is(err, errLoss):
		return "disconnected"
	case errors.Is(err, context.DeadlineExceeded):
		return "timeout"
	default:
		return "connection_failed"
	}
}

type attempt struct {
	options
	diag       *diagnostics
	timer      *time.Timer
	donorTimer *time.Timer
	started    bool
}

func run(ctx context.Context, p profile, o options, stdout, stderr io.Writer) error {
	p = p.withOptions(o)
	if o.checkDonor {
		if o.wg != "" {
			_, err := readWG(o.wg, p.h3.Addr())
			return err
		}
		return nil // SOCKS settings were validated before removing the environment.
	}
	modes := []string{o.transport}
	if o.transport == "auto" {
		modes = []string{"h3", "h2"}
	}
	if len(o.ovpn) > 1 {
		modes = make([]string, len(o.ovpn))
		for i := range modes {
			modes[i] = "h3"
		}
	}
	for i, mode := range modes {
		try, cancel := context.WithCancelCause(ctx)
		a := attempt{options: o}
		if o.verbose {
			a.diag = &diagnostics{out: stderr, attempt: i + 1, start: time.Now()}
		}
		if len(o.ovpn) > 0 {
			a.ovpn = o.ovpn[i : i+1]
		}
		expire := func() { cancel(context.DeadlineExceeded) }
		a.timer = time.AfterFunc(o.timeout, expire)
		// Bound each temporary path independently of the later trace.
		if a.migrated() {
			a.donorTimer = time.AfterFunc(min(o.timeout, 15*time.Second), expire)
		}
		var exit observation
		var err error
		if mode == "h3" {
			exit, err = p.checkH3(try, &a)
		} else {
			exit, err = p.checkH2(try, &a)
		}
		a.timer.Stop()
		if a.donorTimer != nil {
			a.donorTimer.Stop()
		}
		if errors.Is(context.Cause(try), context.DeadlineExceeded) && !errors.Is(err, errMigration) {
			err = context.DeadlineExceeded
		}
		cancel(nil)
		if ctx.Err() != nil {
			return ctx.Err()
		}
		if err == nil || errors.Is(err, errMismatch) && i+1 == len(modes) {
			fmt.Fprintf(stdout, "transport=%s migrated=%t loc=%s colo=%s warp=%s\n", mode, o.migrated(), exit.loc, exit.colo, exit.warp)
		}
		if err == nil || a.started || i+1 == len(modes) || errors.Is(err, errPeer) || errors.Is(err, errTun) ||
			o.transport == "auto" && (errors.Is(err, errTrace) || errors.Is(err, errMismatch)) {
			return err
		}
		if o.transport == "auto" && !o.verbose {
			fmt.Fprintln(stderr, "h3 unavailable. Retrying via h2")
		}
	}
	return errDonor
}

func main() {
	log.SetOutput(io.Discard)
	o, err := parseFlags(os.Args[1:], os.Stderr)
	for _, name := range []string{"WARP_DONOR_ADDR", "WARP_DONOR_USER", "WARP_DONOR_PASS", "WARP_DONOR_ENV_FILE"} {
		os.Unsetenv(name)
	}
	if errors.Is(err, flag.ErrHelp) {
		return
	}
	if err == nil {
		ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
		if o.awg {
			err = o.runAWG(ctx, os.Stderr)
		} else {
			var p profile
			p, err = loadProfile(o.config)
			if err == nil {
				err = run(ctx, p, o, os.Stdout, os.Stderr)
			}
		}
		stopped := ctx.Err() != nil
		stop()
		if stopped {
			o.event(context.Background(), "disconnected")
			return
		}
		if err != nil {
			o.event(context.Background(), "failed", reason(err))
		}
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, "warp-cli:", reason(err))
		os.Exit(1)
	}
}
