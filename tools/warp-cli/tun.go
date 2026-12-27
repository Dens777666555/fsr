package main

import (
	"context"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"time"
)

type tunDevice struct {
	io.ReadWriteCloser
	index int
}

func validTunName(name string) bool {
	if len(name) < 1 || len(name) > 15 || name == "lo" || name == "." || name == ".." {
		return false
	}
	for _, c := range name {
		if !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '_' || c == '-' || c == '.') {
			return false
		}
	}
	return true
}

func (o options) event(ctx context.Context, args ...string) error {
	if o.hook == "" {
		return nil
	}
	ctx, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, o.hook, args...)
	cmd.Env = []string{"PATH=/opt/sbin:/opt/bin:/sbin:/usr/sbin:/bin:/usr/bin"}
	// The short-lived receipt only authorizes a synchronous startup callback
	// while the corresponding reservation still exists.
	if receipt := os.Getenv("FSR_LOCK_RECEIPT"); receipt != "" {
		cmd.Env = append(cmd.Env, "FSR_LOCK_RECEIPT="+receipt)
	}
	return cmd.Run()
}

func (o options) publish(index int, exit observation) (func(), error) {
	if o.status == "" {
		return func() {}, nil
	}
	f, err := os.CreateTemp(filepath.Dir(o.status), ".warp-loc-*")
	if err != nil {
		return nil, err
	}
	defer os.Remove(f.Name())
	_, err = fmt.Fprintf(f, "%d %s:%d %s %s %s\n", time.Now().Unix(), o.tun, index, exit.loc, exit.colo, exit.warp)
	info, statErr := f.Stat()
	closeErr := f.Close()
	if err != nil || statErr != nil || closeErr != nil || os.Rename(f.Name(), o.status) != nil {
		return nil, errTun
	}
	return func() {
		if current, err := os.Lstat(o.status); err == nil && os.SameFile(info, current) {
			os.Remove(o.status)
		}
	}, nil
}
