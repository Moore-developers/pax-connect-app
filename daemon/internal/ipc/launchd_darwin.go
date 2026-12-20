//go:build darwin

package ipc

/*
#include <stdlib.h>
#include <launch.h>
*/
import "C"

import (
	"errors"
	"fmt"
	"net"
	"os"
	"syscall"
	"unsafe"
)

const LaunchdEngineSocketName = "EngineSocket"

// ActivateLaunchdEngineSocket adopts a pre-bound Unix domain socket file descriptor
// handed off by macOS launchd Socket Activation (configured in /Library/LaunchDaemons).
// Returns (nil, false, nil) when pax-engine was not started by launchd socket activation
// (e.g. manual execution or --dev-ephemeral isolated demo mode).
func ActivateLaunchdEngineSocket(name string, ownerUID uint32) (net.Listener, bool, error) {
	if name == "" {
		name = LaunchdEngineSocketName
	}
	cname := C.CString(name)
	defer C.free(unsafe.Pointer(cname))

	var fds *C.int
	var cnt C.size_t
	rc := C.launch_activate_socket(cname, &fds, &cnt)
	if rc != 0 {
		errno := syscall.Errno(rc)
		if errors.Is(errno, syscall.ENOENT) || errors.Is(errno, syscall.ESRCH) {
			return nil, false, nil
		}
		return nil, false, fmt.Errorf("ipc: launch_activate_socket(%q): %w", name, errno)
	}
	if fds != nil {
		defer C.free(unsafe.Pointer(fds))
	}
	if cnt == 0 || fds == nil {
		return nil, false, nil
	}

	slice := unsafe.Slice(fds, int(cnt))
	fd := int(slice[0])
	// Close any unexpected extra descriptors beyond the first.
	for i := 1; i < len(slice); i++ {
		_ = syscall.Close(int(slice[i]))
	}

	file := os.NewFile(uintptr(fd), "launchd-"+name)
	if file == nil {
		_ = syscall.Close(fd)
		return nil, false, errors.New("ipc: invalid launchd socket fd")
	}
	lis, err := net.FileListener(file)
	_ = file.Close()
	if err != nil {
		return nil, false, fmt.Errorf("ipc: FileListener(launchd): %w", err)
	}
	// macOS launchd creates the socket at its own temporary path (/var/run/com.apple.launchd.*/EngineSocket)
	// and renames it to SockPathName (/private/var/run/pax-engine.sock) with SockPathGroup=admin and
	// SockPathMode=0660. Because rename() does not update getsockname(), lis.Addr() returns the deleted
	// temp path — never chown/chmod it here. Per-connection desktop user authorization is enforced by
	// peerListener via LOCAL_PEERCRED.
	policy := &admission{
		uid:        int(ownerUID),
		production: ownerUID == 0,
	}
	return &peerListener{Listener: lis, policy: policy}, true, nil
}
