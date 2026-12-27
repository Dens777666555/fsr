package main

import (
	"bytes"
	"context"
	"io"
	"net"
	"net/netip"
	"os"
	"os/exec"
	"strings"
	"testing"
	"time"
)

// Exercise the SoftEther OpenVPN implementation itself, including its
// certificate-only login, DHCP-derived PUSH_REPLY and legacy data channel.
// The only route out of the virtual hub is to a local fake WARP peer on TAP.
// No external connection, real profile or router configuration is used.
func TestLinuxSoftEther(t *testing.T) {
	server := os.Getenv("FSR_SOFTETHER_LAB")
	if server == "" {
		t.Skip("requires the isolated SoftEther lab")
	}
	k := newCredentials(t) // refuses network namespaces with non-loopback devices
	if os.Geteuid() != 0 || os.Getenv("FSR_TUN_LAB") != "1" {
		t.Fatal("requires disposable privileged namespace")
	}
	cmd := func(bin string, args ...string) error {
		ctx, cancel := context.WithTimeout(t.Context(), 8*time.Second)
		defer cancel()
		return exec.CommandContext(ctx, bin, args...).Run()
	}
	if err := cmd(server, "start"); err != nil {
		t.Fatalf("SoftEther did not start (%v)", err)
	}
	t.Cleanup(func() {
		ctx, cancel := context.WithTimeout(context.Background(), 6*time.Second)
		defer cancel()
		exec.CommandContext(ctx, server, "stop").Run()
	})
	const control = "127.0.0.1:5555"
	for limit := time.Now().Add(10 * time.Second); cmd("vpncmd", control, "/SERVER", "/CMD", "ServerInfoGet") != nil; {
		if time.Now().After(limit) {
			t.Fatal("SoftEther administration socket not ready")
		}
		time.Sleep(150 * time.Millisecond)
	}
	configure := func(hub bool, command string, params ...string) {
		t.Helper()
		args := []string{control, "/SERVER"}
		if hub {
			args = append(args, "/HUB:DEFAULT")
		}
		args = append(args, "/CMD", command)
		if err := cmd("vpncmd", append(args, params...)...); err != nil {
			t.Fatalf("SoftEther configuration failed at %s (%v)", command, err)
		}
	}
	configure(false, "ServerCertSet", "/LOADCERT:"+k.save("server.crt", k.cert), "/LOADKEY:"+k.save("server.key", k.key))
	configure(false, "OpenVpnEnable", "yes", "/PORTS:1194")
	configure(true, "UserCreate", "fsrlab", "/GROUP:none", "/REALNAME:none", "/NOTE:none")
	configure(true, "UserCertSet", "fsrlab", "/LOADCERT:"+k.save("client.crt", k.client))
	configure(true, "SecureNatEnable")
	configure(true, "NatDisable") // keep the virtual DHCP server, no outbound NAT
	configure(false, "BridgeCreate", "DEFAULT", "/DEVICE:fsrlab", "/TAP:yes")
	const tap = "tap_fsrlab"
	for limit := time.Now().Add(5 * time.Second); ; {
		if _, err := net.InterfaceByName(tap); err == nil {
			break
		}
		if time.Now().After(limit) {
			t.Fatal("SoftEther TAP not ready")
		}
		time.Sleep(100 * time.Millisecond)
	}
	if cmd("ip", "address", "add", "192.168.30.254/24", "dev", tap) != nil || cmd("ip", "link", "set", tap, "up") != nil {
		t.Fatal("isolated hub address")
	}

	// A disposable VPN Gate-style public login, confined to this namespace.
	configure(true, "UserCreate", "vpn", "/GROUP:none", "/REALNAME:none", "/NOTE:none")
	configure(true, "UserPasswordSet", "vpn", "/PASSWORD:vpn")
	public := k.gateClient(t)
	for _, tc := range []struct {
		name, route, auth string
		profile           labCredentials
		retry, denied     bool
	}{
		{"direct", "direct", "auto", k, false, false},
		{"warp", "warp", "auto", k, false, false},
		{"cert-only-rejected", "direct", "cert", public, false, true},
		{"public-only", "direct", "vpn", public, false, false},
		{"public-retry", "direct", "auto", public, true, false},
		{"public-retry-warp", "warp", "auto", public, true, false},
		{"public-retry-auto", "auto", "auto", public, true, false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			l := newLabAt(t, true, net.IPv4(192, 168, 30, 254))
			port, wantH3 := 443, int32(1)
			var gates []*labGate
			path := "direct"
			if tc.route != "direct" {
				// Only the private relay can reach this synthetic port.
				port, path = 2443, "warp"
				gates = append(gates, softEtherRelay(t.Context()))
				l.bootstrap.Store(gates[0])
				if tc.retry {
					gates = append(gates, softEtherRelay(t.Context()))
					l.retryBootstrap.Store(gates[1])
				}
				wantH3 += int32(len(gates))
			}
			o, err := parseFlags([]string{"-v", "-ovpn", tc.profile.profile(tc.name, port), "-ovpn-route", tc.route, "-ovpn-auth", tc.auth, "-expect", "NL", "-timeout", "20s"}, io.Discard)
			if err != nil {
				t.Fatal(err)
			}
			var out, log bytes.Buffer
			err = run(t.Context(), l.p, o, &out, &log)
			events := log.String()
			checkEvents(t, events)
			t.Logf("SoftEther %s\n%s", tc.name, events)
			if tc.denied {
				checkEvents(t, events, "ovpn_push type=cert_auth", "ovpn_push type=key_exchange_ok", "ovpn_push type=auth_failed_no_reason")
				if reason(err) != "donor_failed" || out.Len() != 0 || strings.Contains(events, "public") || l.h3.Load() != 0 || l.traces.Load() != 0 {
					t.Fatal("unexpected retry or traffic")
				}
				return
			}
			if err != nil {
				t.Fatal(reason(err))
			}
			if tc.retry {
				checkEvents(t, events, "ovpn_dial type="+path+"_connected", "ovpn_push type=cert_auth", "ovpn_push type=key_exchange_ok", "ovpn_push type=auth_failed_no_reason", "ovpn_push type=retry_public", "ovpn_dial type="+path+"_connected", "ovpn_push type=public_auth")
				if strings.Count(events, "type=retry_public") != 1 || strings.Count(events, "type=reset_ok") != 2 || strings.Contains(events, "attempt=2") {
					t.Fatal("retry escaped the original attempt")
				}
			} else if strings.Contains(events, "retry_public") || strings.Contains(events, "type=public_auth") != (tc.auth == "vpn") {
				t.Fatal("wrong login method")
			}
			checkEvents(t, events, "ovpn_dial type="+path+"_connected", "ovpn_dial type=reset_ok", "ovpn_tls", "ovpn_push type=key_exchange_ok", "ovpn_push type=reply_received", "ovpn_flow type=ok", "quic_dial type=ok", "quic_migrate type=switched_local", "quic_migrate type=ok", "trace type=ok")
			first, _ := l.initial.Load().(string)
			if !strings.HasPrefix(first, "192.168.30.") || strings.HasPrefix(first, "192.168.30.254:") ||
				!l.directSeen.Load() || l.earlyData.Load() || l.traces.Load() != 1 || l.h3.Load() != wantH3 ||
				out.String() != "transport=h3 migrated=true loc=NL colo=AMS warp=on\n" {
				t.Fatal("expected DHCP source, one migration and one direct trace")
			}
			for _, g := range gates {
				select {
				case <-g.closed:
				case <-time.After(2 * time.Second):
					t.Fatal("private relay still running")
				}
			}
		})
	}
}

func softEtherRelay(ctx context.Context) *labGate {
	gate := &labGate{addr: netip.MustParseAddrPort("1.0.0.1:2443"), closed: make(chan struct{})}
	gate.accept = func(c net.Conn) {
		upstream, err := (&net.Dialer{}).DialContext(ctx, "tcp4", "1.0.0.1:443")
		if err != nil {
			return
		}
		defer upstream.Close()
		go func() { io.Copy(upstream, c); upstream.Close() }()
		io.Copy(c, upstream)
	}
	return gate
}
