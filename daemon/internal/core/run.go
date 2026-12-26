package core

import (
	"context"
	"errors"
	"fmt"
	"log/slog"
	"net"
	"os"
	"path/filepath"
	"time"

	"google.golang.org/grpc"
	pb "pax-connect/daemon/gen/proto/corev1"
	"pax-connect/daemon/internal/config"
	"pax-connect/daemon/internal/network"
	"pax-connect/daemon/internal/processidentity"
)

type host struct {
	conflict   func(context.Context, string) network.ConflictResult
	lease      func(context.Context, Options, processidentity.Identity) (func(), error)
	euid       func() int
	prepare    func(Options) error
	copyRules   func(Options) error
	listen      func(Options) (net.Listener, error)
	listenFrame func(Options) (net.Listener, error)
	cleanup     func(context.Context, int) error
	release    func(context.Context, int) error
	readOwner  func(int) (processidentity.Identity, error)
	alive      func(processidentity.Identity) bool
	ticks      <-chan time.Time
	powerWatch func(context.Context) (<-chan bool, func())
	netWatch   func(context.Context) (<-chan struct{}, func())
	physical   func(context.Context) (network.Physical, error)
	dnsTakeover dnsTakeover
	pfGuard     func(stateDir string) pfGuard
}

func nativeHost() host {
	return host{
		conflict:   network.AssessOwnedConflict,
		lease:      coreLease,
		euid:       os.Geteuid,
		prepare:    preparePaths,
		copyRules:   copyRuleSets,
		listen:      listenSocket,
		listenFrame: listenSocket,
		cleanup:     cleanupProxyNative,
		release:    releaseProxyNative,
		readOwner:  processidentity.Read,
		alive:      processidentity.Alive,
		powerWatch: startNativePowerWatch,
		netWatch:   startNativeNetWatch,
		physical:   network.PhysicalNetwork,
		dnsTakeover: newNativeDNSTakeover(),
		pfGuard:     newNativePFGuard,
	}
}

// Run serves until the owner exits, a signal cancels ctx, or Shutdown succeeds.
// It never installs a service. Tests replace privileged OS seams in run.
func Run(ctx context.Context, o Options, r Runtime, parse ProfileValidator) error {
	return run(ctx, o, r, parse, nativeHost())
}
func run(ctx context.Context, o Options, r Runtime, parse ProfileValidator, h host) error {
	defer r.Close()
	if h.euid() != 0 {
		return errors.New("core_root_required")
	}
	if o.OwnerPID <= 1 || o.OwnerUID <= 0 || o.MixedPort <= 0 || o.MixedPort > 65535 || !filepath.IsAbs(o.Socket) || !filepath.IsAbs(o.Resources) || !filepath.IsAbs(o.State) || filepath.Clean(o.State) == "/" || filepath.Dir(filepath.Clean(o.Socket)) == "/" || filepath.Clean(o.State) == filepath.Dir(filepath.Clean(o.Socket)) {
		return errors.New("core_flags_invalid")
	}
	owner, err := h.readOwner(o.OwnerPID)
	if err != nil || int(owner.UID) != o.OwnerUID {
		return errors.New("core_owner_invalid")
	}
	if err = h.prepare(o); err != nil {
		return err
	}
	if h.lease != nil {
		release, err := h.lease(ctx, o, owner)
		if err != nil {
			return err
		}
		defer release()
	}
	s, err := newServer(o, r, parse)
	if err != nil {
		return err
	}
	s.conflict = h.conflict
	s.physical = h.physical
	s.dnsTakeover = h.dnsTakeover
	if h.dnsTakeover != nil {
		defer func() { _ = h.dnsTakeover.Close() }()
	}
	if h.pfGuard != nil {
		pfg := h.pfGuard(o.State)
		s.pfGuard = pfg
		if pfg != nil {
			defer func() { _ = pfg.Close() }()
		}
	}
	if h.release != nil {
		s.releaseProxy = func(ctx context.Context) error { return h.release(ctx, o.MixedPort) }
	}
	// Bind first to reject an already-running core before any cleanup mutation.
	listener, err := h.listen(o)
	if err != nil {
		return err
	}
	defer func() { _ = listener.Close() }()
	historyDir := o.HistoryDir
	if historyDir == "" {
		historyDir = os.Getenv("PAX_CORE_HISTORY_DIR")
	}
	var historySink func(config.Observation)
	if historyWriter, hwErr := startDirectHistoryWriter(ctx, historyDir, uint32(o.OwnerUID)); hwErr == nil && historyWriter != nil {
		defer historyWriter.Close()
		historySink = historyWriter.Enqueue
	} else if hwErr != nil {
		slog.Warn("core_direct_history_unavailable", "operation_id", "startup", "error", hwErr.Error())
	}
	if ringSrv, ringErr := startRingServer(o, r, historySink); ringErr == nil && ringSrv != nil {
		defer ringSrv.Close()
	} else if historySink != nil {
		if rr, ok := r.(observationRingRuntime); ok {
			rr.SetObservationRingSink(historySink)
		}
	}
	if err = h.copyRules(o); err != nil {
		return err
	}
	if err = h.cleanup(ctx, o.MixedPort); err != nil {
		return err
	}
	if s.pfGuard != nil {
		_ = s.pfGuard.CleanupStale()
	}
	g := grpc.NewServer(grpc.MaxRecvMsgSize(maxProfileBytes+(1<<20)+1024), grpc.UnaryInterceptor(unaryAllow), grpc.StreamInterceptor(streamAllow))
	pb.RegisterPaxCoreServer(g, s)
	r.Register(g)
	frameCtx, cancelFrame := context.WithCancel(ctx)
	defer cancelFrame()
	frameHub := NewFrameHub()
	frameEnabled := false
	if h.listenFrame != nil {
		frameOpts := o
		frameOpts.Socket = FrameSocketPath(o.Socket)
		if frameListener, frameErr := h.listenFrame(frameOpts); frameErr == nil {
			frameEnabled = true
			defer func() { _ = frameListener.Close() }()
			go func() { _ = ServeFrameListenerWithHub(frameCtx, frameListener, s, frameHub) }()
			frameHub.StartLivePump(frameCtx, s)
		} else {
			slog.Warn("core_frame_listen_failed", "operation_id", "startup", "error", frameErr.Error())
		}
	}
	slog.Info("core_ready", "operation_id", "startup", "snapshot_version", 0, "core_version", o.Version, "protocol_version", 1, "owner_pid", o.OwnerPID, "socket_mode", "0600", "frame_socket", frameEnabled)
	served := make(chan error, 1)
	go func() { served <- g.Serve(listener) }()
	ticks := h.ticks
	var ownerExited <-chan struct{}
	watchByKqueue := false
	if ticks == nil {
		if exited, ok := processidentity.WatchExit(ctx, owner); ok {
			ownerExited = exited
			watchByKqueue = true
		}
		// Maintain only checks retired-instance cleanup and interface changes;
		// owner exit is handled immediately via kqueue EVFILT_PROC with 0 polling.
		ticker := time.NewTicker(time.Second)
		defer ticker.Stop()
		ticks = ticker.C
	}
	var powerEvents <-chan bool
	var netEvents <-chan struct{}
	watchCtx, cancelWatches := context.WithCancel(ctx)
	defer cancelWatches()
	if h.powerWatch != nil {
		var stopPower func()
		powerEvents, stopPower = h.powerWatch(watchCtx)
		defer stopPower()
	}
	if h.netWatch != nil {
		var stopNet func()
		netEvents, stopNet = h.netWatch(watchCtx)
		defer stopNet()
	}
	err = waitOwnerWithEvents(ctx, s.done, ownerExited, ticks, powerEvents, netEvents, func() bool {
		s.mu.Lock()
		if runtime, ok := r.(interface{ Maintain(context.Context) }); ok {
			runtime.Maintain(ctx)
		}
		s.mu.Unlock()
		if watchByKqueue {
			return true
		}
		return h.alive(owner)
	}, func(sleeping bool) {
		s.mu.Lock()
		defer s.mu.Unlock()
		if s.stopping {
			return
		}
		if rt, ok := r.(interface{ SetPaused(bool) error }); ok {
			_ = rt.SetPaused(sleeping)
		}
	}, func() {
		s.handleNetworkChange(ctx)
		if hello, err := s.Hello(ctx, nil); err == nil {
			frameHub.BroadcastStatus(hello)
		}
	}, served)
	clearErr := s.stop()
	// Drain the Shutdown response, but do not let open subscriptions hold exit.
	drained := make(chan struct{})
	go func() { g.GracefulStop(); close(drained) }()
	select {
	case <-drained:
	case <-time.After(time.Second):
		g.Stop()
		<-drained
	}
	// Closing the Unix listener removes only the socket inode it created.
	if err != nil && !errors.Is(err, grpc.ErrServerStopped) {
		return err
	}
	if clearErr != nil {
		slog.Error("core_clear_failed", "operation_id", "shutdown", "snapshot_version", 0, "reason", "clear_failed_after_retry")
		return errors.New("core_clear_failed")
	}
	return nil
}
func waitOwner(ctx context.Context, shutdown <-chan struct{}, ticks <-chan time.Time, alive func() bool, served <-chan error) error {
	return waitOwnerWithExit(ctx, shutdown, nil, ticks, alive, served)
}

func waitOwnerWithExit(ctx context.Context, shutdown <-chan struct{}, ownerExited <-chan struct{}, ticks <-chan time.Time, alive func() bool, served <-chan error) error {
	return waitOwnerWithEvents(ctx, shutdown, ownerExited, ticks, nil, nil, alive, nil, nil, served)
}

func waitOwnerWithEvents(ctx context.Context, shutdown <-chan struct{}, ownerExited <-chan struct{}, ticks <-chan time.Time, powerEvents <-chan bool, netEvents <-chan struct{}, alive func() bool, onPower func(bool), onNet func(), served <-chan error) error {
	for {
		select {
		case <-ctx.Done():
			return nil
		case <-shutdown:
			return nil
		case <-ownerExited:
			return nil
		case err := <-served:
			return err
		case sleeping := <-powerEvents:
			if onPower != nil {
				onPower(sleeping)
			}
		case <-netEvents:
			if onNet != nil {
				onNet()
			}
		case <-ticks:
			if !alive() {
				return nil
			}
		}
	}
}
func preparePaths(o Options) error {
	if err := protectedDirectory(filepath.Dir(o.Socket), 0755); err != nil {
		return err
	}
	if err := protectedDirectory(o.State, 0700); err != nil {
		return fmt.Errorf("core state: %w", err)
	}
	// Refuse pre-existing cache links/non-files before bbolt can follow them.
	if info, err := os.Lstat(filepath.Join(o.State, "cache.db")); err == nil {
		if !info.Mode().IsRegular() || !rootOwned(info) {
			return errors.New("core_cache_unsafe")
		}
	} else if !errors.Is(err, os.ErrNotExist) {
		return err
	}
	return nil
}
