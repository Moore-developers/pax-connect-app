//go:build darwin

package ipc

import (
	"net"
	"os"
	"path/filepath"
	"testing"
)

func TestResolveUserPathsAndListenEngine(t *testing.T) {
	uid := uint32(os.Geteuid())
	if uid == 0 {
		t.Skip("running as root")
	}

	home, dataDir, cacheDir, _, err := ResolveUserPaths(uid)
	if err != nil {
		t.Fatalf("ResolveUserPaths: %v", err)
	}
	if home == "" || home == "/var/root" {
		t.Fatalf("unexpected home: %q", home)
	}
	if !filepath.IsAbs(dataDir) || !filepath.IsAbs(cacheDir) {
		t.Fatalf("expected absolute paths: data=%q cache=%q", dataDir, cacheDir)
	}

	custom := t.TempDir()
	t.Setenv("PAX_DATA_DIR", custom)
	_, customDataDir, _, _, err := ResolveUserPaths(uid)
	if err != nil {
		t.Fatalf("ResolveUserPaths with PAX_DATA_DIR: %v", err)
	}
	if customDataDir != custom {
		t.Fatalf("expected PAX_DATA_DIR=%q, got %q", custom, customDataDir)
	}

	sockDir, err := os.MkdirTemp("/tmp", "paxeng-*")
	if err != nil {
		t.Fatalf("MkdirTemp: %v", err)
	}
	defer func() { _ = os.RemoveAll(sockDir) }()
	sock := filepath.Join(sockDir, "engine.sock")
	lis, err := ListenEngine(sock, uid)
	if err != nil {
		t.Fatalf("ListenEngine: %v", err)
	}
	defer func() { _ = lis.Close() }()

	done := make(chan error, 1)
	go func() {
		c, aerr := lis.Accept()
		if aerr == nil {
			_ = c.Close()
		}
		done <- aerr
	}()

	conn, err := net.Dial("unix", sock)
	if err != nil {
		t.Fatalf("dial engine.sock: %v", err)
	}
	_ = conn.Close()
	if err := <-done; err != nil {
		t.Fatalf("accept same-uid peer failed: %v", err)
	}

	if lis2, ok, err := ActivateLaunchdEngineSocket(LaunchdEngineSocketName, uid); err != nil || ok || lis2 != nil {
		t.Fatalf("expected non-launchd activation to return (nil, false, nil), got (%v, %v, %v)", lis2, ok, err)
	}

	// Verify configureEngineSocketPermissions tightens a pre-created 0660 socket down to 0600.
	if err := os.Chmod(sock, 0660); err != nil {
		t.Fatalf("Chmod 0660: %v", err)
	}
	if err := configureEngineSocketPermissions(sock, uid); err != nil {
		t.Fatalf("configureEngineSocketPermissions: %v", err)
	}
	info, err := os.Stat(sock)
	if err != nil {
		t.Fatalf("Stat engine.sock: %v", err)
	}
	if got := info.Mode().Perm(); got != 0600 {
		t.Fatalf("expected mode 0600 after configureEngineSocketPermissions, got %04o", got)
	}
}
