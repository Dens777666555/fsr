//go:build !linux

package main

import "net/netip"

func openTun(string, netip.Addr) (*tunDevice, error) { return nil, errTun }
