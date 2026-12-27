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

	for _, route := range []string{"direct", "warp"} {
		t.Run(route, func(t *testing.T) {
			l := newLabAt(t, true, net.IPv4(192, 168, 30, 254))
			port, wantH3 := 443, int32(1)
			if route == "warp" {
				// The synthetic endpoint only exists on the bootstrap WARP.
				port, wantH3 = 2443, 2
				ctx := t.Context()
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
				l.bootstrap.Store(gate)
			}
			o, err := parseFlags([]string{"-v", "-ovpn", k.profile(route, port), "-ovpn-route", route, "-expect", "NL", "-timeout", "20s"}, io.Discard)
			if err != nil {
				t.Fatal(err)
			}
			var out, log bytes.Buffer
			err = run(t.Context(), l.p, o, &out, &log)
			checkEvents(t, log.String())
			t.Logf("SoftEther %s\n%s", route, log.String())
			if err != nil {
				t.Fatal(reason(err))
			}
			checkEvents(t, log.String(), "ovpn_dial type="+route+"_connected", "ovpn_dial type=reset_ok", "ovpn_tls", "ovpn_push type=key_exchange_ok", "ovpn_push type=reply_received", "ovpn_flow type=ok", "quic_dial type=ok", "quic_migrate type=ok", "trace type=ok")
			first, _ := l.initial.Load().(string)
			if !strings.HasPrefix(first, "192.168.30.") || strings.HasPrefix(first, "192.168.30.254:") ||
				!l.directSeen.Load() || l.earlyData.Load() || l.traces.Load() != 1 || l.h3.Load() != wantH3 ||
				out.String() != "transport=h3 migrated=true loc=NL colo=AMS warp=on\n" {
				t.Fatal("expected DHCP source, one migration and one direct trace")
			}
		})
	}
}
