//go:build darwin

package core

import (
	"errors"
	"net"
	"os"
	"path/filepath"
	"sync"
	"time"

	"pax-connect/daemon/internal/config"
	"pax-connect/daemon/internal/shmring"
)

type observationRingRuntime interface {
	SetObservationRingSink(func(config.Observation))
}

type ringServer struct {
	runtime    observationRingRuntime
	sessionFn  func() string
	ring       *shmring.Ring
	lis        net.Listener
	socketPath string
	notify     chan struct{}
	done       chan struct{}

	mu         sync.Mutex
	activeConn *net.UnixConn
	closed     bool
}

func startRingServer(o Options, r Runtime, extraSink func(config.Observation)) (*ringServer, error) {
	rr, ok := r.(observationRingRuntime)
	if !ok || o.Socket == "" {
		return nil, nil
	}
	ring, err := shmring.Create(o.State, shmring.DefaultCapacity)
	if err != nil {
		return nil, err
	}
	ringOpts := o
	ringOpts.Socket = o.Socket + ".ring"
	lis, err := listenSocket(ringOpts)
	if err != nil {
		_ = ring.Close()
		return nil, err
	}
	rs := &ringServer{
		runtime:    rr,
		ring:       ring,
		lis:        lis,
		socketPath: ringOpts.Socket,
		notify:     make(chan struct{}, 1),
		done:       make(chan struct{}),
	}
	if id, ok := r.(interface{ CurrentPathIdentity() (string, uint64) }); ok {
		rs.sessionFn = func() string { s, _ := id.CurrentPathIdentity(); return s }
	}
	rr.SetObservationRingSink(func(obs config.Observation) {
		ring.SetCollecting(true)
		ring.WriteObservation(&obs)
		if extraSink != nil {
			extraSink(obs)
		}
		select {
		case rs.notify <- struct{}{}:
		default:
		}
	})
	go rs.acceptLoop()
	go rs.wakeLoop()
	return rs, nil
}

func (rs *ringServer) acceptLoop() {
	for {
		conn, err := rs.lis.Accept()
		if err != nil {
			return
		}
		uc, ok := conn.(*net.UnixConn)
		if !ok {
			_ = conn.Close()
			continue
		}
		var meta []byte
		if rs.sessionFn != nil {
			meta = []byte(rs.sessionFn())
		}
		if err := shmring.SendFD(uc, rs.ring.FD(), meta); err != nil {
			_ = uc.Close()
			continue
		}
		rs.mu.Lock()
		if rs.closed {
			rs.mu.Unlock()
			_ = uc.Close()
			return
		}
		prev := rs.activeConn
		rs.activeConn = uc
		rs.mu.Unlock()
		if prev != nil {
			_ = prev.Close()
		}
	}
}

func (rs *ringServer) wakeLoop() {
	ping := []byte{1}
	for {
		select {
		case <-rs.done:
			return
		case <-rs.notify:
			rs.mu.Lock()
			conn := rs.activeConn
			rs.mu.Unlock()
			if conn == nil {
				continue
			}
			_ = conn.SetWriteDeadline(time.Now().Add(50 * time.Millisecond))
			if _, err := conn.Write(ping); err != nil {
				rs.mu.Lock()
				if rs.activeConn == conn {
					rs.activeConn = nil
				}
				rs.mu.Unlock()
				_ = conn.Close()
			}
		}
	}
}

func (rs *ringServer) Close() {
	if rs == nil {
		return
	}
	rs.runtime.SetObservationRingSink(nil)
	rs.mu.Lock()
	if rs.closed {
		rs.mu.Unlock()
		return
	}
	rs.closed = true
	conn := rs.activeConn
	rs.activeConn = nil
	rs.mu.Unlock()

	close(rs.done)
	if conn != nil {
		_ = conn.Close()
	}
	_ = rs.lis.Close()
	_ = rs.ring.Close()
	if rs.socketPath != "" && filepath.IsAbs(rs.socketPath) {
		if err := os.Remove(rs.socketPath); err != nil && !errors.Is(err, os.ErrNotExist) {
			_ = err
		}
	}
}
