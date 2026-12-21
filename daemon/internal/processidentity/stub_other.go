//go:build !darwin

package processidentity

import (
	"context"
	"errors"
)

// Identity is a process identity resistant to PID reuse.
type Identity struct {
	PID     int
	UID     uint32
	Seconds int64
	Micros  int32
}

func Read(int) (Identity, error) { return Identity{}, errors.New("owner_unavailable") }

func Alive(Identity) bool { return false }

func Executable(int) (string, error) { return "", errors.New("owner_unavailable") }

func WatchExit(context.Context, Identity) (<-chan struct{}, bool) { return nil, false }
