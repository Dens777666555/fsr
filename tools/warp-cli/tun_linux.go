package main

import (
	"net/netip"
	"os"

	"golang.org/x/sys/unix"
)

// The descriptor owns a new nonpersistent interface. Never attach to another
// service's TUN. The FSR route hook owns all policy routes and firewall state.
func openTun(name string, local netip.Addr) (*tunDevice, error) {
	if !validTunName(name) || !local.Is4() {
		return nil, errTun
	}
	fd, err := unix.Open("/dev/net/tun", unix.O_RDWR|unix.O_CLOEXEC|unix.O_NONBLOCK, 0)
	if err != nil {
		return nil, err
	}
	ready := false
	defer func() {
		if !ready {
			unix.Close(fd)
		}
	}()
	req, err := unix.NewIfreq(name)
	if err != nil {
		return nil, err
	}
	req.SetUint16(unix.IFF_TUN | unix.IFF_NO_PI | unix.IFF_TUN_EXCL)
	if err = unix.IoctlIfreq(fd, unix.TUNSETIFF, req); err != nil {
		return nil, err
	}
	sock, err := unix.Socket(unix.AF_INET, unix.SOCK_DGRAM|unix.SOCK_CLOEXEC, 0)
	if err != nil {
		return nil, err
	}
	defer unix.Close(sock)
	req.SetUint32(mtu)
	if err = unix.IoctlIfreq(sock, unix.SIOCSIFMTU, req); err != nil {
		return nil, err
	}
	if err = req.SetInet4Addr(local.AsSlice()); err != nil {
		return nil, err
	}
	if err = unix.IoctlIfreq(sock, unix.SIOCSIFADDR, req); err != nil {
		return nil, err
	}
	if err = req.SetInet4Addr([]byte{255, 255, 255, 255}); err != nil {
		return nil, err
	}
	if err = unix.IoctlIfreq(sock, unix.SIOCSIFNETMASK, req); err != nil {
		return nil, err
	}
	if err = unix.IoctlIfreq(sock, unix.SIOCGIFFLAGS, req); err != nil {
		return nil, err
	}
	req.SetUint16(req.Uint16() | unix.IFF_UP)
	if err = unix.IoctlIfreq(sock, unix.SIOCSIFFLAGS, req); err != nil {
		return nil, err
	}
	if err = unix.IoctlIfreq(sock, unix.SIOCGIFINDEX, req); err != nil {
		return nil, err
	}
	// Polling the clone descriptor before TUNSETIFF can queue POLLERR
	// without registering the interface's read wait queue. Hand ownership
	// to the Go poller only after the interface is fully configured.
	file := os.NewFile(uintptr(fd), name)
	ready = true
	return &tunDevice{file, int(req.Uint32())}, nil
}
