//go:build darwin

package processidentity

import (
	"context"
	"errors"
	"golang.org/x/sys/unix"
	"syscall"
)

const kqueueCancelIdent = 1

// WatchExit monitors target using macOS kqueue EVFILT_PROC (NOTE_EXIT) with
// zero periodic polling. The returned channel closes when target exits (or has
// already exited / been replaced by a different start time). When ctx is
// cancelled first, the watcher stops cleanly without closing the channel.
// Returns (nil, false) only if kqueue cannot be initialized for target.
func WatchExit(ctx context.Context, target Identity) (<-chan struct{}, bool) {
	if target.PID <= 0 {
		ch := make(chan struct{})
		close(ch)
		return ch, true
	}
	kq, err := unix.Kqueue()
	if err != nil {
		return nil, false
	}
	changes := []unix.Kevent_t{
		{
			Ident:  uint64(target.PID),
			Filter: unix.EVFILT_PROC,
			Flags:  unix.EV_ADD | unix.EV_ENABLE | unix.EV_ONESHOT,
			Fflags: unix.NOTE_EXIT,
		},
		{
			Ident:  kqueueCancelIdent,
			Filter: unix.EVFILT_USER,
			Flags:  unix.EV_ADD | unix.EV_ENABLE | unix.EV_ONESHOT,
		},
	}
	if _, err := unix.Kevent(kq, changes, nil, nil); err != nil {
		_ = unix.Close(kq)
		if errors.Is(err, syscall.ESRCH) {
			ch := make(chan struct{})
			close(ch)
			return ch, true
		}
		return nil, false
	}
	// Close the registration race window: confirm the PID still belongs to target.
	if !Alive(target) {
		_ = unix.Close(kq)
		ch := make(chan struct{})
		close(ch)
		return ch, true
	}

	exited := make(chan struct{})
	stopCancel := context.AfterFunc(ctx, func() {
		wake := []unix.Kevent_t{{
			Ident:  kqueueCancelIdent,
			Filter: unix.EVFILT_USER,
			Fflags: unix.NOTE_TRIGGER,
		}}
		_, _ = unix.Kevent(kq, wake, nil, nil)
	})
	go func() {
		defer func() {
			stopCancel()
			_ = unix.Close(kq)
		}()
		var events [2]unix.Kevent_t
		for {
			n, err := unix.Kevent(kq, nil, events[:], nil)
			if err != nil {
				if errors.Is(err, syscall.EINTR) {
					continue
				}
				if ctx.Err() == nil && !Alive(target) {
					close(exited)
				}
				return
			}
			for i := 0; i < n; i++ {
				if events[i].Filter == unix.EVFILT_PROC {
					close(exited)
					return
				}
				if events[i].Filter == unix.EVFILT_USER {
					return
				}
			}
		}
	}()
	return exited, true
}
