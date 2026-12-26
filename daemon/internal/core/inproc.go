package core

import (
	"context"
	"errors"
	"log/slog"
	"net"
	"os"
	"sync"
	"sync/atomic"
	"time"

	pb "pax-connect/daemon/gen/proto/corev1"
	"pax-connect/daemon/internal/config"
)

// InProcess hosts the embedded sing-box core server directly inside pax-engine
// without booting a separate gRPC server, JSON .wal history writer, or loopback
// core.sock relay (Stage 1 single-process convergence).
type InProcess struct {
	server        *server
	runtime       Runtime
	hub           *FrameHub
	frameLis      net.Listener
	cancel        context.CancelFunc
	loopDone      chan struct{}
	closeOnce     sync.Once
	closeError    error
	onTrafficWake atomic.Pointer[func()]
}

// SetLiveTrafficWakeHook registers a callback invoked when live.shm wakes from an
// idle-parked 0 B/s period upon first new byte, letting controller emit a 0-byte edge wake.
func (ip *InProcess) SetLiveTrafficWakeHook(fn func()) {
	if ip == nil {
		return
	}
	if fn == nil {
		ip.onTrafficWake.Store(nil)
		return
	}
	ip.onTrafficWake.Store(&fn)
}

// StartInProcess initializes an in-process PaxCore server.
// When privileged is true (production root pax-engine), it prepares root state,
// copies rulesets, cleans up stale Pax system proxy endpoints, and starts native
// Darwin sleep/wake and network-change watchers.
// When privileged is false (unprivileged --dev-ephemeral or tests), privileged OS
// setup is skipped while preserving the full in-process PaxCoreServer contract.
func StartInProcess(
	parentCtx context.Context,
	o Options,
	r Runtime,
	parse ProfileValidator,
	privileged bool,
) (*InProcess, error) {
	return startInProcess(parentCtx, o, r, parse, privileged, nativeHost())
}

func startInProcess(
	parentCtx context.Context,
	o Options,
	r Runtime,
	parse ProfileValidator,
	privileged bool,
	h host,
) (*InProcess, error) {
	if r == nil {
		return nil, errors.New("core_runtime_required")
	}
	if privileged {
		if h.euid() != 0 {
			return nil, errors.New("core_root_required")
		}
		if o.MixedPort <= 0 || o.MixedPort > 65535 || o.Resources == "" || o.State == "" {
			return nil, errors.New("core_flags_invalid")
		}
		if err := h.prepare(o); err != nil {
			return nil, err
		}
	}
	s, err := newServer(o, r, parse)
	if err != nil {
		return nil, err
	}
	s.conflict = h.conflict
	s.physical = h.physical
	if privileged {
		s.dnsTakeover = h.dnsTakeover
		if h.pfGuard != nil {
			s.pfGuard = h.pfGuard(o.State)
		}
		if h.release != nil {
			s.releaseProxy = func(ctx context.Context) error { return h.release(ctx, o.MixedPort) }
		}
		if err = h.copyRules(o); err != nil {
			return nil, err
		}
		if err = h.cleanup(parentCtx, o.MixedPort); err != nil {
			return nil, err
		}
		if s.pfGuard != nil {
			_ = s.pfGuard.CleanupStale()
		}
	}

	ctx, cancel := context.WithCancel(parentCtx)
	hub := NewFrameHub()
	var frameLis net.Listener
	if o.Socket != "" && h.listenFrame != nil {
		frameOpts := o
		frameOpts.Socket = FrameSocketPath(o.Socket)
		if lis, ferr := h.listenFrame(frameOpts); ferr == nil {
			frameLis = lis
			go func() { _ = ServeFrameListenerWithHub(ctx, lis, s, hub) }()
			hub.StartLivePump(ctx, s)
		} else {
			slog.Warn("engine_core_frame_listen_failed", "error", ferr.Error())
		}
	}

	var powerEvents <-chan bool
	var netEvents <-chan struct{}
	var stopPower, stopNet func()
	if privileged && h.powerWatch != nil {
		powerEvents, stopPower = h.powerWatch(ctx)
	}
	if privileged && h.netWatch != nil {
		netEvents, stopNet = h.netWatch(ctx)
	}

	ip := &InProcess{
		server:   s,
		runtime:  r,
		hub:      hub,
		frameLis: frameLis,
		cancel:   cancel,
		loopDone: make(chan struct{}),
	}

	go func() {
		defer close(ip.loopDone)
		if stopPower != nil {
			defer stopPower()
		}
		if stopNet != nil {
			defer stopNet()
		}
		var maintainWake <-chan struct{}
		if mw, ok := r.(interface{ MaintainWake() <-chan struct{} }); ok {
			maintainWake = mw.MaintainWake()
		}
		nextDelayFn, hasNextDelay := r.(interface{ NextMaintainDelay() time.Duration })
		var timer *time.Timer
		var tickC <-chan time.Time
		stopTimer := func() {
			if timer != nil {
				timer.Stop()
				timer = nil
				tickC = nil
			}
		}
		defer stopTimer()
		runMaintain := func() {
			s.mu.Lock()
			if !s.stopping {
				if rt, ok := r.(interface{ Maintain(context.Context) }); ok {
					rt.Maintain(ctx)
				}
			}
			s.mu.Unlock()
		}
		for {
			stateCh := s.stateChanged()
			stopTimer()
			if s.isActive() {
				var delay time.Duration
				if hasNextDelay {
					s.mu.Lock()
					if !s.stopping {
						delay = nextDelayFn.NextMaintainDelay()
					}
					s.mu.Unlock()
				} else {
					delay = time.Second
				}
				if delay > 0 {
					timer = time.NewTimer(delay)
					tickC = timer.C
				}
			}
			select {
			case <-ctx.Done():
				return
			case <-s.done:
				return
			case <-stateCh:
				if s.isActive() {
					runMaintain()
				}
			case <-maintainWake:
				if s.isActive() {
					runMaintain()
				}
			case sleeping := <-powerEvents:
				s.mu.Lock()
				if !s.stopping {
					if rt, ok := r.(interface{ SetPaused(bool) error }); ok {
						_ = rt.SetPaused(sleeping)
					}
				}
				s.mu.Unlock()
			case <-netEvents:
				s.handleNetworkChange(ctx)
				if s.isActive() {
					runMaintain()
				}
				if hello, herr := s.Hello(ctx, nil); herr == nil {
					hub.BroadcastStatus(hello)
				}
				s.notifyStateChanged(s.isActive())
			case <-tickC:
				runMaintain()
			}
		}
	}()

	return ip, nil
}

// Server returns the direct in-process pb.PaxCoreServer for controller binding.
func (ip *InProcess) Server() pb.PaxCoreServer {
	if ip == nil {
		return nil
	}
	return ip.server
}

// Fingerprint returns the SHA-256 digest of the running executable computed by core.
func (ip *InProcess) Fingerprint() string {
	if ip == nil || ip.server == nil {
		return ""
	}
	return ip.server.fingerprint
}

// Hub returns the raw-frame live broadcast hub for core-frame.sock subscribers.
func (ip *InProcess) Hub() *FrameHub {
	if ip == nil {
		return nil
	}
	return ip.hub
}

// Done is closed when Shutdown is requested via the PaxCoreServer interface.
func (ip *InProcess) Done() <-chan struct{} {
	if ip == nil || ip.server == nil {
		return nil
	}
	return ip.server.done
}

// RaceCandidates proxies Make-Before-Break concurrent candidate probing directly
// to the in-process sing-box CoreRuntime without crossing any gRPC boundary.
func (ip *InProcess) RaceCandidates(ctx context.Context, tags []string) (config.CandidateRaceResult, error) {
	if ip == nil || ip.runtime == nil {
		return config.CandidateRaceResult{}, errors.New("core_not_started")
	}
	racer, ok := ip.runtime.(interface {
		RaceCandidates(context.Context, []string) (config.CandidateRaceResult, error)
	})
	if !ok {
		return config.CandidateRaceResult{}, errors.New("candidate_race_unavailable")
	}
	return racer.RaceCandidates(ctx, tags)
}

// SetBlackholeHandler wires passive blackhole signals from CoreRuntime directly
// into the controller's tiered L0-L3 failover and self-healing engine.
func (ip *InProcess) SetBlackholeHandler(fn func(routeTag string, directHealthy bool)) {
	if ip == nil || ip.runtime == nil {
		return
	}
	if target, ok := ip.runtime.(interface {
		SetBlackholeHandler(func(routeTag string, directHealthy bool))
	}); ok {
		target.SetBlackholeHandler(fn)
	}
}

// ResetNetwork triggers a serialized Level-0 data-plane reset inside the
// running sing-box instance (refreshing default interface bindings, closing
// stale sockets, and clearing offline DoH cooldowns on Wi-Fi reconnect).
func (ip *InProcess) ResetNetwork(ctx context.Context, reason string, force bool) error {
	if ip == nil || ip.server == nil || ip.runtime == nil {
		return nil
	}
	ip.server.mu.Lock()
	defer ip.server.mu.Unlock()
	if ip.server.stopping || ip.runtime.Status() != "STARTED" {
		return nil
	}
	if rt, ok := ip.runtime.(interface {
		ResetNetworkState(context.Context, string, bool) error
	}); ok {
		return rt.ResetNetworkState(ctx, reason, force)
	}
	return nil
}

// HasDefaultInterface reports whether the in-process sing-box runtime's
// DefaultInterfaceMonitor currently has a resolved physical default interface.
func (ip *InProcess) HasDefaultInterface() bool {
	if ip == nil || ip.runtime == nil {
		return true
	}
	if checker, ok := ip.runtime.(interface{ HasDefaultInterface() bool }); ok {
		return checker.HasDefaultInterface()
	}
	return true
}

// Close stops watchers, clears runtime & system proxy settings, and releases the socket.
func (ip *InProcess) Close() error {
	if ip == nil {
		return nil
	}
	ip.closeOnce.Do(func() {
		ip.cancel()
		if ip.frameLis != nil {
			_ = ip.frameLis.Close()
		}
		<-ip.loopDone
		clearErr := ip.server.stop()
		if ip.server != nil && ip.server.pfGuard != nil {
			_ = ip.server.pfGuard.Close()
		}
		if ip.server != nil && ip.server.dnsTakeover != nil {
			_ = ip.server.dnsTakeover.Close()
		}
		ip.runtime.Close()
		if clearErr != nil && !errors.Is(clearErr, os.ErrClosed) {
			ip.closeError = clearErr
		}
	})
	return ip.closeError
}
