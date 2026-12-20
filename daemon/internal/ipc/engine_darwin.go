//go:build darwin

package ipc

import (
	"errors"
	"fmt"
	"net"
	"os"
	"os/user"
	"path/filepath"
	"strconv"
	"syscall"
)

const DefaultEngineSocket = "/private/var/run/pax-engine.sock"

// ResolveConsoleAdminUID identifies the active macOS console user UID via /dev/console
// and verifies membership in the admin group (for root LaunchDaemon pax-engine startup).
func ResolveConsoleAdminUID() (uint32, error) {
	info, err := os.Stat("/dev/console")
	if err != nil {
		return 0, fmt.Errorf("ipc: console stat: %w", err)
	}
	st, ok := info.Sys().(*syscall.Stat_t)
	if !ok || st.Uid == 0 {
		return 0, errors.New("ipc: no interactive console user")
	}
	if !isAdmin(int(st.Uid)) {
		return 0, fmt.Errorf("ipc: console uid %d is not admin", st.Uid)
	}
	return st.Uid, nil
}

// ResolveUserPaths resolves the real macOS desktop user's Home, Application Support,
// and Caches directories plus primary GID by UID, preventing root pax-engine from ever
// touching /var/root.
func ResolveUserPaths(uid uint32) (home, dataDir, cacheDir string, gid uint32, err error) {
	acct, err := user.LookupId(strconv.FormatUint(uint64(uid), 10))
	if err != nil {
		return "", "", "", 0, fmt.Errorf("ipc: lookup uid %d: %w", uid, err)
	}
	if acct.HomeDir == "" || acct.HomeDir == "/var/root" || acct.HomeDir == "/" {
		return "", "", "", 0, fmt.Errorf("ipc: unsafe home directory %q for uid %d", acct.HomeDir, uid)
	}
	parsedGid, err := strconv.ParseUint(acct.Gid, 10, 32)
	if err != nil {
		return "", "", "", 0, fmt.Errorf("ipc: invalid gid %q: %w", acct.Gid, err)
	}
	home = acct.HomeDir
	cacheDir = filepath.Join(home, "Library", "Caches")
	if custom := os.Getenv("PAX_DATA_DIR"); custom != "" {
		abs, aerr := filepath.Abs(custom)
		if aerr != nil {
			return "", "", "", 0, aerr
		}
		return home, abs, cacheDir, uint32(parsedGid), nil
	}
	return home, filepath.Join(home, "Library", "Application Support", "Pax Connect"), cacheDir, uint32(parsedGid), nil
}

// ResolveUserDataDirectory resolves the real macOS desktop user's Application Support
// directory and primary GID by UID, preventing root pax-engine from ever writing to /var/root.
func ResolveUserDataDirectory(uid uint32) (dir string, gid uint32, err error) {
	_, dir, _, gid, err = ResolveUserPaths(uid)
	return dir, gid, err
}

// ListenEngine binds the single pax-engine Unix Domain Socket with LOCAL_PEERCRED
// peer UID enforcement. When running as root (euid == 0), the socket is mode 0660
// owned by root:admin (or chowned to ownerUID) so the desktop user's PaxMenu and
// Pax Connect UI can connect directly without sudo.
func ListenEngine(socketPath string, ownerUID uint32) (net.Listener, error) {
	if !filepath.IsAbs(socketPath) || len(socketPath) >= 104 {
		return nil, fmt.Errorf("ipc: invalid engine socket path %q", socketPath)
	}
	if err := os.MkdirAll(filepath.Dir(socketPath), 0755); err != nil {
		return nil, err
	}
	if info, err := os.Lstat(socketPath); err == nil {
		if info.Mode()&os.ModeSocket == 0 {
			return nil, fmt.Errorf("ipc: refusing non-socket at %s", socketPath)
		}
		_ = os.Remove(socketPath)
	}
	lis, err := net.Listen("unix", socketPath)
	if err != nil {
		return nil, err
	}
	if err := configureEngineSocketPermissions(socketPath, ownerUID); err != nil {
		_ = lis.Close()
		return nil, err
	}
	policy := &admission{
		uid:        int(ownerUID),
		production: false,
	}
	return &peerListener{Listener: lis, policy: policy}, nil
}

// configureEngineSocketPermissions enforces ownership and permissions on the pax-engine
// Unix socket so the desktop user (and only the authorized owner/admin) can connect.
func configureEngineSocketPermissions(socketPath string, ownerUID uint32) error {
	if os.Geteuid() == 0 {
		if ownerUID != 0 {
			if err := os.Chown(socketPath, int(ownerUID), -1); err != nil {
				return fmt.Errorf("ipc: chown engine socket %q: %w", socketPath, err)
			}
			if err := os.Chmod(socketPath, 0600); err != nil {
				return err
			}
			return nil
		}
		if gid, gerr := adminGID(); gerr == nil {
			if err := os.Chown(socketPath, 0, gid); err != nil {
				return fmt.Errorf("ipc: chown engine socket group %q: %w", socketPath, err)
			}
		}
		return os.Chmod(socketPath, 0660)
	}
	return os.Chmod(socketPath, 0600)
}
