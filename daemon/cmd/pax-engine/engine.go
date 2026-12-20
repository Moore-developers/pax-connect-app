package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"log/slog"
	"net"
	"net/netip"
	"os"
	"os/signal"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"time"

	"golang.org/x/sys/unix"
	"pax-connect/daemon/internal/cfoptimizer"
	"pax-connect/daemon/internal/config"
	"pax-connect/daemon/internal/controller"
	"pax-connect/daemon/internal/core"
	"pax-connect/daemon/internal/coreclient"
	"pax-connect/daemon/internal/historystore"
	"pax-connect/daemon/internal/ipc"
	"pax-connect/daemon/internal/measurement"
	"pax-connect/daemon/internal/network"
	"pax-connect/daemon/internal/singbox"
	"pax-connect/daemon/internal/siteicon"
	"pax-connect/daemon/internal/storage"
	"pax-connect/daemon/internal/subfetch"
	"pax-connect/daemon/internal/telemetry"
)

// runEngineCommand runs pax-engine:
//   - Production / Isolated root (default, euid == 0): hosts embedded sing-box core +
//     controller + direct MemoryJournal -> SQLite WAL single-writer + 4 KiB live.shm
//     in ONE Go runtime.
//   - Pre-auth cold start (--unprivileged, non-root): serves catalog, measurements,
//     subscriptions, and read-only views with ZERO password prompt; leaves coreSession
//     unbound so toggling proxy ON returns `core_required`, letting the App atomically
//     replace this process with the sole root pax-engine (never running two Go engines).
func runEngineCommand(args []string) {
	fs := flag.NewFlagSet("pax-engine", flag.ExitOnError)
	_ = fs.Bool("engine", true, "run unified single-process pax-engine")
	unprivileged := fs.Bool("unprivileged", false, "run pre-auth unprivileged engine (no TUN/live.shm; proxy ON returns core_required)")
	ownerUIDFlag := fs.Uint("owner-uid", 0, "target desktop user UID (auto-resolved from /dev/console when omitted)")
	ownerPIDFlag := fs.Int("owner-pid", 0, "optional owner UI process PID (unprivileged mode exits when owner exits)")
	dataDirFlag := fs.String("data-dir", "", "optional isolated user data directory (overrides ~/Library/Application Support/Pax Connect)")
	socketPath := fs.String("socket", "", "engine control Unix socket path")
	coreSocketPath := fs.String("core-socket", "", "optional sibling core-frame.sock base path")
	stateDir := fs.String("state", "/private/var/run/pax-engine/state", "engine private state directory")
	resourcesDir := fs.String("resources", "", "bundle ruleset directory")
	mixed := fs.String("mixed-address", singbox.DefaultMixedAddress, "Pax loopback HTTP/SOCKS endpoint")
	mixedPort := fs.Int("mixed-port", 17890, "Pax loopback mixed port")
	level := fs.String("log-level", "info", "debug|info|warn|error")
	readyStdout := fs.Bool("ready-stdout", false, "write READY line to stdout when engine socket starts")
	_ = fs.Parse(args)

	logger, closeLog := operationalLogger(*level)
	defer closeLog()
	slog.SetDefault(logger)

	privileged := !*unprivileged
	if privileged && os.Geteuid() != 0 {
		logger.Error("pax-engine requires root privileges (install LaunchDaemon or run via sudo)")
		fmt.Fprintln(os.Stderr, "engine_root_required")
		os.Exit(1)
	}

	var ownerUID uint32
	if *ownerUIDFlag > 0 {
		ownerUID = uint32(*ownerUIDFlag)
	} else if privileged {
		resolved, err := ipc.ResolveConsoleAdminUID()
		if err != nil {
			logger.Error("engine failed to resolve console admin user", "error", err.Error())
			os.Exit(1)
		}
		ownerUID = resolved
	} else {
		ownerUID = uint32(os.Geteuid())
	}

	homeDir, directory, cacheDir, _, err := ipc.ResolveUserPaths(ownerUID)
	if err != nil {
		logger.Error("engine failed to resolve user data directory", "uid", ownerUID, "error", err.Error())
		os.Exit(1)
	}
	if customDir := strings.TrimSpace(*dataDirFlag); customDir != "" {
		absDir, aerr := filepath.Abs(customDir)
		if aerr != nil {
			logger.Error("engine invalid --data-dir", "dir", customDir, "error", aerr.Error())
			os.Exit(1)
		}
		directory = absDir
	}

	resolvedSocket := *socketPath
	if resolvedSocket == "" {
		if !privileged || strings.TrimSpace(*dataDirFlag) != "" {
			resolvedSocket = filepath.Join(directory, "run", "engine.sock")
		} else {
			resolvedSocket = ipc.DefaultEngineSocket
		}
	}
	resolvedCoreSock := *coreSocketPath
	if resolvedCoreSock == "" {
		if !privileged {
			resolvedCoreSock = ""
		} else if strings.TrimSpace(*dataDirFlag) != "" {
			resolvedCoreSock = "/private/var/run/pax-engine-isolated/core.sock"
		} else {
			resolvedCoreSock = coreclient.Socket
		}
	}
	resolvedResources := *resourcesDir
	if resolvedResources == "" {
		if exe, e := os.Executable(); e == nil {
			resolvedResources = filepath.Join(filepath.Dir(filepath.Dir(exe)), "Resources", "rulesets")
		}
	}
	resolvedState := *stateDir
	if !privileged {
		resolvedState = filepath.Join(directory, "run", "core-state")
	} else if strings.TrimSpace(*dataDirFlag) != "" && resolvedState == "/private/var/run/pax-engine/state" {
		resolvedState = "/private/var/run/pax-engine-isolated/state"
	}

	if err := runEngine(engineOptions{
		privileged:   privileged,
		ownerUID:     ownerUID,
		ownerPID:     *ownerPIDFlag,
		homeDir:      homeDir,
		dataDir:      directory,
		cacheDir:     cacheDir,
		socketPath:   resolvedSocket,
		coreSocket:   resolvedCoreSock,
		stateDir:     resolvedState,
		resourcesDir: resolvedResources,
		mixed:        *mixed,
		mixedPort:    *mixedPort,
		readyStdout:  *readyStdout,
	}, logger); err != nil {
		logger.Error("pax-engine stopped with error", "error", err.Error())
		os.Exit(1)
	}
}

type unprivilegedCoreSession struct{}

func (unprivilegedCoreSession) Apply(context.Context, config.RouteConfig) error {
	return coreclient.ErrRequired
}
func (unprivilegedCoreSession) Clear(context.Context) error    { return nil }
func (unprivilegedCoreSession) Shutdown(context.Context) error { return nil }

type engineOptions struct {
	privileged      bool
	inprocTestCore  bool
	ownerUID        uint32
	ownerPID        int
	homeDir         string
	dataDir         string
	cacheDir        string
	socketPath      string
	coreSocket      string
	stateDir        string
	resourcesDir    string
	mixed           string
	mixedPort       int
	readyStdout     bool
}

func runEngine(opts engineOptions, logger *slog.Logger) (result error) {
	return runEngineContext(context.Background(), opts, logger)
}

func runEngineContext(parentCtx context.Context, opts engineOptions, logger *slog.Logger) (result error) {
	startupBegin := time.Now()
	lifetime, finish := context.WithCancel(parentCtx)
	defer finish()

	startDebugPprof(lifetime, logger)
	memBudget := NewEngineMemoryBudget()

	if err := storage.PreparePrivateDirectory(opts.dataDir, opts.ownerUID); err != nil {
		return fmt.Errorf("engine data directory: %w", err)
	}
	telemetry.ConfigureDiagnostics(filepath.Join(opts.dataDir, "diagnostics.jsonl"))

	ctx, stop := signal.NotifyContext(lifetime, syscall.SIGINT, syscall.SIGTERM, syscall.SIGHUP)
	defer stop()

	// 1. Start embedded sing-box core IN-PROCESS (zero gRPC server, zero JSON .wal, zero loopback core.sock).
	coreRuntime := singbox.NewCoreRuntime(context.Background())
	inproc, err := core.StartInProcess(ctx, core.Options{
		OwnerPID:  os.Getpid(),
		OwnerUID:  int(opts.ownerUID),
		Socket:    opts.coreSocket,
		Resources: opts.resourcesDir,
		State:     opts.stateDir,
		Version:   version,
		MixedPort: opts.mixedPort,
	}, coreRuntime, singbox.ValidateCoreOptions, opts.privileged)
	if err != nil {
		return fmt.Errorf("in-process core start: %w", err)
	}
	defer func() {
		if cerr := inproc.Close(); cerr != nil && result == nil {
			result = cerr
		}
	}()

	// 1b. Publish 4 KiB Seqlock live.shm scalar page ONLY when this process hosts the active
	// in-process core (privileged root engine or inproc test). In --unprivileged pre-auth mode,
	// leave live.shm absent so no always-OFF dummy page exists.
	liveShmPath := filepath.Join(opts.dataDir, "run", "live.shm")
	if opts.privileged || opts.inprocTestCore {
		if liveShm, serr := inproc.StartLiveShmPump(ctx, liveShmPath, opts.ownerUID); serr == nil {
			defer func() { _ = liveShm.Close() }()
		} else {
			logger.Warn("engine live.shm unavailable", "error", serr.Error())
		}
	} else {
		_ = os.Remove(liveShmPath)
	}

	// 2. Wire single-process controller directly to in-process core + zero-disk MemoryJournal.
	rules := singbox.Rules{
		Directory:   opts.resourcesDir,
		GoogleHash:  "992d7ba91ce9c6e1c248d9ef0d58b2a17281415526b6a560dce6368e4f72e1f2",
		GeositeHash: "2f4af0be08f2ff494a8fcdef992dc92a2267600ce26c9bba17421d1ce9a6715c",
		GeoIPHash:   "ebee603fdf402314b44b9f653cdcf6d9cc9c41e84e2b3515e3123c5c920a93bc",
	}
	serviceFP := inproc.Fingerprint()
	if !opts.privileged {
		if id, ierr := computeBinaryIdentity(); ierr == nil && id.fingerprint != "" {
			serviceFP = id.fingerprint
		}
	}
	state := controller.New(version, serviceFP)
	inproc.SetLiveTrafficWakeHook(state.BroadcastLiveTrafficWake)
	if initialInstall, ierr := initialInstallation(opts.dataDir); ierr == nil {
		state.ConfigureInitialInstall(initialInstall)
	}
	state.ConfigureUserMode(func() { finish(); stop() }, uint32(os.Getpid()))
	state.ConfigureCatalog(config.NewCatalogStore(filepath.Join(opts.dataDir, "routes.json"), opts.ownerUID))
	state.ConfigureRoutingLibrary(config.NewRoutingLibraryStore(filepath.Join(opts.dataDir, "routing-library.json"), opts.ownerUID), singbox.DecodeRoutingSource)
	state.ConfigureMeasurements(config.NewMeasurementStore(filepath.Join(opts.dataDir, "route-measurements.json"), opts.ownerUID))
	state.ConfigureTLS(config.NewTLSPolicyStore(filepath.Join(opts.dataDir, "tls-policies.json"), opts.ownerUID))
	state.ConfigureNetworkPrivacy(config.NewNetworkPrivacyStore(filepath.Join(opts.dataDir, "network-privacy.json"), opts.ownerUID))
	state.ConfigureRouteData(opts.dataDir, opts.ownerUID)

	memJournal := historystore.NewMemoryJournal(historystore.DefaultMemoryJournalCapacity)
	defer memJournal.Shutdown()
	state.ConfigureMemoryJournal(memJournal)

	if err := state.ConfigureHistory(context.WithoutCancel(ctx), opts.dataDir, opts.ownerUID); err != nil {
		logger.Warn("engine history unavailable", "error", err.Error())
	}
	defer func() {
		closeCtx, done := context.WithTimeout(context.Background(), 3*time.Second)
		defer done()
		if err := state.CloseHistory(closeCtx); result == nil {
			result = err
		}
	}()
	if err := state.ConfigureHistoryConsumers(controller.HistoryConsumerLogs, controller.HistoryConsumerTraffic); err != nil {
		return err
	}
	defer func() {
		closeCtx, done := context.WithTimeout(context.Background(), 3*time.Second)
		defer done()
		if err := state.CloseHistoryLogs(closeCtx); result == nil {
			result = err
		}
	}()
	defer func() {
		closeCtx, done := context.WithTimeout(context.Background(), 3*time.Second)
		defer done()
		if err := state.CloseHistoryTraffic(closeCtx); result == nil {
			result = err
		}
	}()
	defer func() {
		closeCtx, done := context.WithTimeout(context.Background(), 3*time.Second)
		defer done()
		if err := state.CloseHistoryIngest(closeCtx); result == nil {
			result = err
		}
	}()

	state.ConfigureOperations(ctx, func() (config.DebugProfile, error) { return config.DebugProfile{}, config.ErrProfileUnavailable })
	state.ConfigureTrafficAlerts(ctx, opts.dataDir, opts.ownerUID)
	defer func() {
		closeCtx, done := context.WithTimeout(context.Background(), 3*time.Second)
		defer done()
		if err := state.CloseTrafficAlerts(closeCtx); result == nil {
			result = err
		}
	}()
	state.ConfigureNetworkEpoch(network.Epoch)
	state.ConfigurePathDiagnostics(network.NewPathInspector().Inspect)

	exits := measurement.NewExitLookup()
	kernel := singbox.NewMeasurements(exits)
	state.ConfigureExitLookup(exits)
	defer func() {
		closeCtx, done := context.WithTimeout(context.Background(), 3*time.Second)
		defer done()
		if err := kernel.Close(closeCtx); result == nil {
			result = err
		}
	}()

	memory, _ := unix.SysctlUint64("hw.memsize")
	capacity := measurement.Recommended(runtime.NumCPU(), memory)
	state.ConfigureRouteTester(kernel, capacity.Ceiling)
	state.ConfigureMeasurementPreferences(config.NewMeasurementPreferenceStore(filepath.Join(opts.dataDir, "measurement-preferences.json"), opts.ownerUID), capacity.Ceiling)
	state.ConfigurePhysicalEgressCache(config.NewPhysicalEgressCacheStore(filepath.Join(opts.dataDir, "physical-egress-cache.json"), opts.ownerUID))
	state.ConfigurePhysicalEgress(network.PhysicalNetwork, controller.NewPhysicalEgressProbe(exits), controller.WithRouteWatch(network.StartRouteWatch), controller.WithExternalTUN(network.AssessOwnedConflict))
	state.ConfigureCFCandidates()
	state.ConfigureCFWorkspace(storage.NewPrivateFile(filepath.Join(opts.dataDir, "cf-evidence.json"), opts.ownerUID, 4*1024*1024), func(p network.Physical) cfoptimizer.Probe { return cfPhysicalProbe(p, exits) })

	state.ConfigureSubscriptions(subfetch.NewWithOptions(subfetch.Options{SystemProxy: thirdPartySystemProxy}))
	state.ConfigureSubscriptionRequestFetch(func(ctx context.Context, p config.RouteConfig, url, agent string) ([]byte, subfetch.Report, error) {
		var body []byte
		var report subfetch.Report
		err := kernel.WithRouteNetwork(ctx, p, func(dial func(context.Context, string, string) (net.Conn, error), lookup func(context.Context, string) ([]netip.Addr, error)) error {
			var err error
			body, report, err = subfetch.NewWithOptions(subfetch.Options{DialContext: dial, Lookup: lookup}).FetchSubscriptionRequest(ctx, url, agent)
			return err
		})
		return body, report, err
	})

	// Privileged root pax-engine binds direct in-process core session (zero second Go process).
	// Unprivileged pre-auth mode binds a lightweight stub that advertises `proxy.core` in Hello
	// and returns `coreclient.ErrRequired` on Apply — triggering the native password sheet to
	// atomically replace this process with the sole root pax-engine.
	if opts.privileged || opts.inprocTestCore {
		inprocSession := coreclient.NewInProcess(inproc.Fingerprint(), os.Getpid(), inproc.Server(), func(ctx context.Context, p config.RouteConfig) (string, error) {
			return singbox.CoreProfile(ctx, p, rules, opts.mixed)
		})
		inprocSession.ConfigureCatalogBuilder(func(ctx context.Context, profiles []config.RouteConfig, selected config.RouteConfig) (string, error) {
			return singbox.CoreCatalogProfile(ctx, profiles, selected, rules, opts.mixed)
		})
		state.ConfigureCoreSession(inprocSession)
		state.ConfigureCandidateRacer(inproc)
		state.ConfigureCoreNetworkReset(inproc.ResetNetwork)
		state.ConfigureCoreInterfaceReady(inproc.HasDefaultInterface)
		state.ConfigurePhysicalInternetCheck(controller.ProbePhysicalInternet)
		inproc.SetBlackholeHandler(state.ObserveCoreBlackhole)
	} else {
		state.ConfigureCoreSession(unprivilegedCoreSession{})
	}

	cacheRoot := opts.cacheDir
	var cacheErr error
	if cacheRoot == "" {
		cacheRoot, cacheErr = os.UserCacheDir()
	}
	var iconStorePtr atomic.Pointer[siteicon.Store]
	defer func() {
		if s := iconStorePtr.Swap(nil); s != nil {
			s.Close()
		}
	}()

	var stage1WG sync.WaitGroup
	coreReady := make(chan struct{})
	close(coreReady)
	logsDone := make(chan struct{})
	trafficDone := make(chan struct{})
	defer func() {
		done := make(chan struct{})
		go func() {
			stage1WG.Wait()
			close(done)
		}()
		select {
		case <-done:
		case <-time.After(3 * time.Second):
		}
	}()

	// AI usage ingestion and AI profiles are owned by short-lived user-mode pax-ai-helper
	// (0 resident memory, euid == owner), keeping root pax-engine purely network-focused.
	state.PrepareAsyncDataPlane(true, true, cacheErr == nil, false)
	state.CompleteAsyncIcons()
	state.CompleteAsyncAIUsage()
	lazyHooks := makeEphemeralLazyHooks(
		ctx, state, logger, opts.dataDir, opts.resourcesDir, cacheRoot, cacheErr,
		opts.ownerUID, &iconStorePtr,
	)
	lazyHooks.OnBurstStart = memBudget.EnterBurst
	lazyHooks.OnBurstEnd = memBudget.LeaveBurst
	startEphemeralDataPlane(ctx, state, logger, opts.dataDir, opts.ownerUID, lazyHooks, &stage1WG, coreReady, logsDone, trafficDone)
	memBudget.StartScavenger(ctx, logger, nil)

	// 3. Serve single 12B Raw UDS Frame control plane (zero gRPC server).
	// Prefer macOS launchd Socket Activation when running under /Library/LaunchDaemons;
	// otherwise bind engine.sock directly (manual or --dev-ephemeral mode).
	var listener net.Listener
	if opts.privileged {
		if activated, ok, lerr := ipc.ActivateLaunchdEngineSocket(ipc.LaunchdEngineSocketName, opts.ownerUID); lerr != nil {
			return fmt.Errorf("launchd socket activation: %w", lerr)
		} else if ok {
			listener = activated
		}
	}
	if listener == nil {
		var lerr error
		listener, lerr = ipc.ListenEngine(opts.socketPath, opts.ownerUID)
		if lerr != nil {
			return fmt.Errorf("engine socket listen: %w", lerr)
		}
	}
	defer func() { _ = listener.Close() }()

	served := make(chan error, 1)
	go func() {
		served <- controller.ServeDaemonFrameWithHooks(ctx, listener, state, lazyHooks)
	}()

	logger.Info("pax-engine ready",
		"version", version,
		"privileged", opts.privileged,
		"owner_uid", opts.ownerUID,
		"socket", opts.socketPath,
		"startup_ms", time.Since(startupBegin).Milliseconds(),
	)
	if opts.readyStdout {
		_, _ = fmt.Fprintln(os.Stdout, "READY")
		_ = os.Stdout.Close()
	}

	if !opts.privileged && opts.ownerPID > 1 {
		if stopWatch, oerr := watchUserOwner(ctx, func() { finish(); stop() }, opts.ownerPID); oerr == nil {
			defer stopWatch()
		}
	}

	select {
	case err := <-served:
		if err != nil && !errors.Is(err, net.ErrClosed) {
			return err
		}
	case <-inproc.Done():
	case <-ctx.Done():
	}

	drain, cancelDrain := context.WithTimeout(context.Background(), 4*time.Second)
	defer cancelDrain()
	if err := state.CloseProxy(drain); err != nil && result == nil {
		if opts.privileged || (!errors.Is(err, coreclient.ErrRequired) && !errors.Is(err, coreclient.ErrIdentity)) {
			result = err
		}
	}
	return result
}
