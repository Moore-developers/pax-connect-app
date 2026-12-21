//go:build !darwin

package ipc

import (
	"errors"
	"net"
)

const DefaultEngineSocket = "/private/var/run/pax-engine.sock"

var errUnsupportedPlatform = errors.New("unsupported_platform")

type admission struct {
	uid        int
	production bool
	path       string
}

func (a *admission) load() error { return errUnsupportedPlatform }

type peerListener struct {
	net.Listener
	policy *admission
}

func prepareRootState() error { return errUnsupportedPlatform }

func peerUID(net.Conn) (int, error) { return -1, errUnsupportedPlatform }
