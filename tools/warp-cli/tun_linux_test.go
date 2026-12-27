package main

import (
	"net"
	"net/netip"
	"os"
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
