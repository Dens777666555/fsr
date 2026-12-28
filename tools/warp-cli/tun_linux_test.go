package main

import (
	"context"
	"crypto/tls"
	"net"
	"net/http"
	"net/netip"
	"os"
	"os/exec"
	"path/filepath"
	"testing"
	"time"
)

func TestLinuxTun(t *testing.T) {
	if os.Getenv("FSR_TUN_LAB") != "1" {
		t.Skip("requires an isolated Linux network namespace with CAP_NET_ADMIN")
	}
	addr := netip.MustParseAddr("172.16.0.2")
	dev, err := openTun("fsrlab0", addr)
	if err != nil {
		t.Fatal(err)
	}
	defer dev.Close()
	iface, err := net.InterfaceByIndex(dev.index)
	if err != nil || iface.Name != "fsrlab0" || iface.MTU != 1280 || iface.Flags&net.FlagUp == 0 {
		t.Fatalf("unexpected TUN: %v %v", iface, err)
	}
	ips, err := iface.Addrs()
	found := false
	for _, ip := range ips {
		if ip.String() == addr.String()+"/32" {
			found = true
		}
	}
	if err != nil || !found {
		t.Fatal("missing /32")
	}
	if other, err := openTun(iface.Name, addr); err == nil {
		other.Close()
		t.Fatal("attached to existing interface")
	}
	// Exercise a read already waiting on the kernel fd. An unattached
	// /dev/net/tun can signal POLLERR if added to epoll before TUNSETIFF.
	if err := exec.Command("ip", "route", "add", "192.0.2.9/32", "dev", iface.Name).Run(); err != nil {
		t.Fatal(err)
	}
	udp, err := net.DialUDP("udp4", nil, &net.UDPAddr{IP: net.IPv4(192, 0, 2, 9), Port: 8111})
	if err != nil {
		t.Fatal(err)
	}
	defer udp.Close()
	const probe = "readable"
	read := make(chan error, 1)
	go func() {
		b := make([]byte, mtu)
		for {
			n, err := dev.Read(b)
			if err != nil {
				read <- err
				return
			}
			if n >= 28+len(probe) && b[0]>>4 == 4 && b[9] == 17 && string(b[n-len(probe):n]) == probe {
				read <- nil
				return
			}
		}
	}()
	select {
	case err := <-read:
		t.Fatalf("TUN read completed before write: %v", err)
	case <-time.After(40 * time.Millisecond):
	}
	if _, err = udp.Write([]byte(probe)); err != nil {
		t.Fatal(err)
	}
	select {
	case err := <-read:
		if err != nil {
			t.Fatal(err)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("TUN read was not woken by a UDP packet")
	}
	done := make(chan struct{})
	go func() {
		defer close(done)
		b := make([]byte, mtu)
		for {
			if _, err := dev.Read(b); err != nil {
				return
			}
		}
	}()
	dev.Close()
	select {
	case <-done:
	case <-time.After(time.Second):
		t.Fatal("blocked TUN read")
	}
	if _, err := net.InterfaceByName(iface.Name); err == nil {
		t.Fatal("leaked interface")
	}
}

// Exercise the actual kernel TUN in the isolated CI namespace. The remote
// WireGuard peer and the certificate for the trace service are test-only.
func TestLinuxAWG(t *testing.T) {
	if os.Getenv("FSR_TUN_LAB") != "1" {
		t.Skip("requires an isolated Linux network namespace with CAP_NET_ADMIN")
	}
	session, trace, count := awgLab(t)
	o := options{tun: "usque0", status: filepath.Join(t.TempDir(), "usque-loc")}
	stop := runAWGLab(t, o, session, trace.local)
	if err := exec.Command("ip", "route", "add", "1.1.1.1/32", "dev", o.tun).Run(); err != nil {
		t.Fatal(err)
	}
	tr := &http.Transport{
		DisableKeepAlives: true,
		TLSClientConfig:   &tls.Config{RootCAs: trace.traceRoots, MinVersion: tls.VersionTLS12},
		DialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
			return (&net.Dialer{}).DialContext(ctx, "tcp4", "1.1.1.1:443")
		},
	}
	client := &http.Client{Transport: tr, Timeout: 3 * time.Second, CheckRedirect: noRedirect}
	resp, err := client.Get("https://one.one.one.one/cdn-cgi/trace")
	if err != nil {
		t.Fatal(err)
	}
	exit, err := parseTrace(resp.Body)
	resp.Body.Close()
	if err != nil || exit.loc != "NL" || count.Load() != 2 {
		t.Fatal("missing traffic through Linux TUN")
	}
	stop()
	if _, err := net.InterfaceByName(o.tun); err == nil {
		t.Fatal("AWG leaked the router interface")
	}
}
