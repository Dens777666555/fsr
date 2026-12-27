package main

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime/debug"
	"strings"
	"testing"
)

// quic-go v0.67.0 has no server config switch for disable_active_migration.
// Compile a loopback-only peer with that one server parameter set in a
// disposable module copy. The client, module cache and release stay untouched.
func runDisabledPeer(t *testing.T) {
	t.Helper()
	const module = "github.com/quic-go/quic-go"
	dir, err := exec.CommandContext(t.Context(), "go", "list", "-mod=readonly", "-m", "-f", "{{.Dir}}", module).Output()
	if err != nil {
		t.Fatal(err)
	}
	tmp := t.TempDir()
	peer := filepath.Join(tmp, "peer")
	if err := os.CopyFS(peer, os.DirFS(strings.TrimSpace(string(dir)))); err != nil {
		t.Fatal(err)
	}
	source := filepath.Join(peer, "connection.go")
	b, err := os.ReadFile(source)
	if err != nil {
		t.Fatal(err)
	}
	const anchor = "OriginalDestinationConnectionID: origDestConnID,"
	if strings.Count(string(b), anchor) != 1 {
		t.Fatal("review the test server transport parameters for this quic-go version")
	}
	server := strings.Replace(string(b), anchor, anchor+" DisableActiveMigration: true,", 1)
	if err := os.WriteFile(source, []byte(server), 0600); err != nil {
		t.Fatal(err)
	}
	for _, file := range []string{"go.mod", "go.sum"} {
		data, err := os.ReadFile(file)
		if err != nil {
			t.Fatal(err)
		}
		if file == "go.mod" {
			data = fmt.Appendf(data, "\nreplace %s => %q\n", module, filepath.ToSlash(peer))
		}
		if err := os.WriteFile(filepath.Join(tmp, file), data, 0600); err != nil {
			t.Fatal(err)
		}
	}
	args := []string{"test", "-mod=readonly", "-modfile=" + filepath.Join(tmp, "go.mod"), "-run", "^TestDisabledActiveMigration$", "-count=1", "-timeout=20s"}
	if info, ok := debug.ReadBuildInfo(); ok {
		for _, s := range info.Settings {
			if s.Key == "-race" && s.Value == "true" {
				args = append(args, "-race")
			}
		}
	}
	cmd := exec.CommandContext(t.Context(), "go", append(args, ".")...)
	cmd.Env = append(os.Environ(), "FSR_QUIC_DISABLED_PEER=1", "GOPROXY=off", "GOWORK=off")
	if output, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("disabled peer: %v\n%s", err, output)
	}
}
