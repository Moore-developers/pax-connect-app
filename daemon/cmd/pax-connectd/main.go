// Command pax-connectd assembles the user-owned product daemon. Only pax-core
// owns privileged networking; legacy root/session launch modes are removed.
package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"golang.org/x/sys/unix"
	"google.golang.org/grpc"
	"log/slog"
	"net"
	"net/netip"
	"os"
	"os/signal"
	"path/filepath"
	paxv1 "pax-connect/daemon/gen/proto/paxv1"
	"pax-connect/daemon/internal/aiprofile"
	"pax-connect/daemon/internal/aiusage"
	"pax-connect/daemon/internal/cfoptimizer"
	"pax-connect/daemon/internal/config"
	"pax-connect/daemon/internal/controller"
	"pax-connect/daemon/internal/entrypoints"
	"pax-connect/daemon/internal/ipc"
	"pax-connect/daemon/internal/measurement"
	"pax-connect/daemon/internal/network"
	"pax-connect/daemon/internal/singbox"
	"pax-connect/daemon/internal/siteicon"
	"pax-connect/daemon/internal/storage"
	"pax-connect/daemon/internal/subfetch"
	"pax-connect/daemon/internal/telemetry"
	"runtime"
	"sync"
	"sync/atomic"
	"syscall"
	"time"
)

var version = "0.1.0-dev"

func main() {
	if entrypoints.DispatchByArgv0(os.Args, version) {
		return
	}
	userMode := flag.Bool("user", false, "run unprivileged with private user stores")
	ownerPID := flag.Int("owner-pid", 0, "App process identity to watch")
	printSocket := flag.Bool("print-user-socket", false, "print canonical user socket")
	checkCore := flag.Bool("check-core", false, "check bundled core identity")
	shutdownCore := flag.Bool("shutdown-core", false, "drain this App's core")
	mixed := flag.String("mixed-address", singbox.DefaultMixedAddress, "Pax loopback HTTP/SOCKS endpoint")
	showVersion := flag.Bool("version", false, "print build version")
	showKernel := flag.Bool("kernel-version", false, "print embedded sing-box version")
	socket := flag.String("socket", "", "private user Unix socket")
	level := flag.String("log-level", "info", "debug|info|warn|error")
	readyStdout := flag.Bool("ready-stdout", false, "write READY line to stdout when gRPC server starts")
	flag.Parse()
	if *showKernel {
		fmt.Println(singbox.PinnedModuleVersion)
		return
	}
	if *showVersion {
		fmt.Println(version)
		return
	}
	if *printSocket {
		path, err := userSocketPath()
		if err != nil {
			fmt.Fprintln(os.Stderr, "user_socket_unavailable")
			os.Exit(1)
		}
		fmt.Println(path)
		return
	}
	if os.Geteuid() == 0 {
		fmt.Fprintln(os.Stderr, "user_daemon_root_forbidden")
		os.Exit(1)
	}
	if *checkCore || *shutdownCore {
		ctx, done := context.WithTimeout(context.Background(), 2*time.Second)
		defer done()
		core, err := coreSession(*ownerPID, singbox.Rules{}, *mixed)
		if err == nil {
			if *shutdownCore {
				err = core.Shutdown(ctx)
			} else {
				err = core.Ready(ctx)
			}
		}
		if err != nil {
			fmt.Fprintln(os.Stderr, "core_not_ready")
			os.Exit(1)
		}
		return
	}
	if !*userMode {
		fmt.Fprintln(os.Stderr, "user_mode_required")
		os.Exit(1)
	}
	if *socket == "" {
		var err error
		*socket, err = userSocketPath()
		if err != nil {
			fmt.Fprintln(os.Stderr, "user_socket_unavailable")
			os.Exit(1)
		}
	}
	logger, closeLog := operationalLogger(*level)
	defer closeLog()
	slog.SetDefault(logger)
	if err := run(*socket, logger, *mixed, *ownerPID, *readyStdout); err != nil {
		logger.Error("daemon stopped", "reason", "user_daemon_failed")
		os.Exit(1)
	}
}

func run(socketPath string, logger *slog.Logger, mixed string, ownerPID int, readyStdout bool) (result error) {
	startupBegin := time.Now()
	lifetime, finish := context.WithCancel(context.Background())
	defer finish()
	startDebugPprof(lifetime, logger)
	configureDaemonMemory(lifetime, logger)
	executable, err := os.Executable()
	if err != nil {
		return err
	}
	resources := filepath.Join(filepath.Dir(filepath.Dir(executable)), "Resources", "rulesets")
	rules := singbox.Rules{Directory: resources, GoogleHash: "992d7ba91ce9c6e1c248d9ef0d58b2a17281415526b6a560dce6368e4f72e1f2", GeositeHash: "2f4af0be08f2ff494a8fcdef992dc92a2267600ce26c9bba17421d1ce9a6715c", GeoIPHash: "ebee603fdf402314b44b9f653cdcf6d9cc9c41e84e2b3515e3123c5c920a93bc"}
	// Compute both coreHash and serviceFingerprint in one streaming SHA-256 pass concurrently
	// with Stage-0 control-plane setup and Stage-1 data-plane startup.
	type idRes struct {
		val binaryIdentity
		err error
	}
	idCh := make(chan idRes, 1)
	go func() {
		v, e := computeBinaryIdentity()
		idCh <- idRes{v, e}
	}()
	directory, err := userDataDirectory()
	if err != nil {
		return err
	}
	initialInstall, err := initialInstallation(directory)
	if err != nil {
		return err
	}
	if err = storage.PreparePrivateDirectory(directory, uint32(os.Geteuid())); err != nil {
		return err
	}
	telemetry.ConfigureDiagnostics(filepath.Join(directory, "diagnostics.jsonl"))
	if ownerPID != 0 {
		join, err := watchUserOwner(lifetime, finish, ownerPID)
		if err != nil {
			return err
		}
		defer join()
	}
	listener, err := ipc.ListenUser(socketPath)
	if err != nil {
		return err
	}
	defer func() { _ = listener.Close() }()
	ctx, stop := signal.NotifyContext(lifetime, syscall.SIGINT, syscall.SIGTERM, syscall.SIGHUP)
	defer stop()

	// Stage 0: fast control-plane assembly (KB-scale configs, rulesets, proxy & routing control).
	state := controller.New(version, "")
	state.ConfigureInitialInstall(initialInstall)
	state.ConfigureUserMode(func() { finish(); stop() }, uint32(ownerPID))
	owner := uint32(os.Geteuid())
	state.ConfigureCatalog(config.NewCatalogStore(filepath.Join(directory, "routes.json"), owner))
	state.ConfigureRoutingLibrary(config.NewRoutingLibraryStore(filepath.Join(directory, "routing-library.json"), owner), singbox.DecodeRoutingSource)
	state.ConfigureMeasurements(config.NewMeasurementStore(filepath.Join(directory, "route-measurements.json"), owner))
	state.ConfigureTLS(config.NewTLSPolicyStore(filepath.Join(directory, "tls-policies.json"), owner))
	state.ConfigureNetworkPrivacy(config.NewNetworkPrivacyStore(filepath.Join(directory, "network-privacy.json"), owner))
	if err := state.ConfigureGeoRules(resources); err != nil {
		return errors.New("geo_baseline_invalid")
	}
	if err := state.ConfigureAdblockRules(ctx, resources); err != nil {
		return fmt.Errorf("adblock_baseline_invalid: %w", err)
	}
	if err := state.ConfigureClaudeRules(ctx); err != nil {
		return fmt.Errorf("claude_baseline_invalid: %w", err)
	}
	state.ConfigureRouteData(directory, owner)
	storageStarted := time.Now()
	if err := state.ConfigureHistory(context.WithoutCancel(ctx), directory, owner); err != nil {
		logger.Warn("history unavailable", "operation_id", "startup", "snapshot_version", 0, "reason", "history_store_failed", "library", "history", "elapsed_ms", time.Since(storageStarted).Milliseconds())
	} else {
		state.LoadDashboardSnap()
		state.LoadLogsSnap()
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
	state.ConfigureTrafficAlerts(ctx, directory, owner)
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
	memory, capacityErr := unix.SysctlUint64("hw.memsize")
	capacity := measurement.Recommended(runtime.NumCPU(), memory)
	state.ConfigureRouteTester(kernel, capacity.Ceiling)
	state.ConfigureMeasurementPreferences(config.NewMeasurementPreferenceStore(filepath.Join(directory, "measurement-preferences.json"), owner), capacity.Ceiling)
	state.ConfigurePhysicalEgressCache(config.NewPhysicalEgressCacheStore(filepath.Join(directory, "physical-egress-cache.json"), owner))
	state.ConfigurePhysicalEgress(network.PhysicalNetwork, controller.NewPhysicalEgressProbe(exits), controller.WithRouteWatch(network.StartRouteWatch), controller.WithExternalTUN(network.AssessOwnedConflict))
	state.ConfigureCFCandidates()
	state.ConfigureCFWorkspace(storage.NewPrivateFile(filepath.Join(directory, "cf-evidence.json"), owner, 4*1024*1024), func(p network.Physical) cfoptimizer.Probe { return cfPhysicalProbe(p, exits) })
	logger.Info("measurement admission budget", "operation_id", "startup", "snapshot_version", 0, "initial", capacity.Initial, "recommended_ceiling", capacity.Ceiling, "memory_known", capacityErr == nil)
	defer func() {
		shutdown, cancel := context.WithTimeout(context.Background(), 4*time.Second)
		defer cancel()
		if err := state.CloseProxy(shutdown); result == nil {
			result = err
		}
	}()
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

	cacheRoot, cacheErr := os.UserCacheDir()
	var (
		profiles      *aiprofile.Manager
		profileServer *controller.AIProfilesServer
		deferredUsage *deferredAIUsageServer
		iconStorePtr  atomic.Pointer[siteicon.Store]
		usageStorePtr atomic.Pointer[aiusage.Store]
	)
	if p, err := userAIProfiles(directory); err == nil {
		profiles = p
		defer func() { _ = profiles.Close() }()
		state.ConfigureAIProfiles()
		profileServer = controller.NewAIProfilesServer(profiles, state)
		defer profileServer.Close()
		deferredUsage = newDeferredAIUsageServer()
	} else {
		logger.Warn("AI Profile storage unavailable", "operation_id", "ai-profiles-startup", "snapshot_version", 0, "reason", "ai_store_invalid")
	}
	defer func() {
		if s := iconStorePtr.Swap(nil); s != nil {
			s.Close()
		}
	}()
	defer func() {
		if u := usageStorePtr.Swap(nil); u != nil {
			drain, cancel := context.WithTimeout(context.Background(), 4*time.Second)
			defer cancel()
			_ = u.Close(drain)
		}
	}()

	state.PrepareAsyncDataPlane(true, true, cacheErr == nil, profiles != nil)

	// Stage 1: launch all heavy data-plane DBs concurrently without blocking READY / gRPC Serve.
	var stage1WG sync.WaitGroup
	coreReady := make(chan struct{})
	logsDone := make(chan struct{})
	trafficDone := make(chan struct{})

	// Registered AFTER Close* defers so LIFO ensures Stage-1 goroutines join before any DB closes.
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

	stage1WG.Add(1)
	go func() {
		defer stage1WG.Done()
		defer close(logsDone)
		defer state.CompleteAsyncLogs()
		started := time.Now()
		if err := state.ConfigureHistoryLogs(context.WithoutCancel(ctx), directory, owner); err != nil {
			logger.Warn("history logs unavailable", "operation_id", "startup", "snapshot_version", 0, "reason", "history_logs_unavailable", "library", "logs", "elapsed_ms", time.Since(started).Milliseconds())
		}
	}()

	stage1WG.Add(1)
	go func() {
		defer stage1WG.Done()
		defer close(trafficDone)
		defer state.CompleteAsyncTraffic()
		started := time.Now()
		if err := state.ConfigureHistoryTraffic(context.WithoutCancel(ctx), directory, owner); err != nil {
			logger.Warn("history traffic unavailable", "operation_id", "startup", "snapshot_version", 0, "reason", "history_traffic_unavailable", "library", "traffic", "elapsed_ms", time.Since(started).Milliseconds())
		}
	}()

	stage1WG.Add(1)
	go func() {
		defer stage1WG.Done()
		defer state.CompleteAsyncIcons()
		if cacheErr != nil {
			return
		}
		proxyIconFetcher := subfetch.NewWithOptions(subfetch.Options{LoopbackProxy: "http://127.0.0.1:17890"})
		iconStore, iconErr := siteicon.NewWithMaxConcurrent(filepath.Join(cacheRoot, "Pax Connect", "ObjectIcons", "v1"), owner, 12, func(iconCtx context.Context, host string) ([]byte, error) {
			if state.IconProxyAddress() != "" {
				return proxyIconFetcher.FetchIcon(iconCtx, host)
			}
			return subfetch.New().FetchIcon(iconCtx, host)
		})
		if iconErr == nil {
			iconStorePtr.Store(iconStore)
			state.ConfigureObjectIcons(iconStore)
		}
	}()

	if profiles != nil && deferredUsage != nil {
		stage1WG.Add(1)
		go func() {
			defer stage1WG.Done()
			defer state.CompleteAsyncAIUsage()
			usage, e := openUserAIUsage(ctx, directory, profiles)
			if e != nil {
				deferredUsage.resolve(nil)
				logger.Warn("AI usage unavailable", "library", "ai_usage", "code", "ai_usage_unavailable")
				return
			}
			usageStorePtr.Store(usage)
			state.ConfigureAIUsage(ctx, usage)
			usageServer := controller.NewAIUsageServer(usage, profiles)
			usageServer.StartPrewarm(ctx)
			deferredUsage.resolve(usageServer)
		}()
	}

	stage1WG.Add(1)
	go func() {
		defer stage1WG.Done()
		select {
		case <-coreReady:
		case <-ctx.Done():
			return
		}
		<-logsDone
		<-trafficDone
		if ctx.Err() != nil {
			return
		}
		started := time.Now()
		if err := state.ConfigureHistoryIngest(context.WithoutCancel(ctx), directory, owner); err != nil {
			logger.Warn("history ingest unavailable", "operation_id", "startup", "snapshot_version", 0, "reason", "history_journal_unavailable", "library", "journal", "elapsed_ms", time.Since(started).Milliseconds())
		}
		go state.StartDashboardReadModel(ctx)
		go state.StartLogsReadModel(ctx)
		go state.StartTrafficWarmWriter(ctx)
		go state.StartSubscriptionAutoRefresh(ctx)
	}()

	id := <-idCh
	if id.err != nil {
		stop()
		return errors.New("core_bundle_invalid")
	}
	state.ConfigureFingerprint(id.val.fingerprint)
	core := coreSessionWithHash(id.val.coreHash, ownerPID, rules, mixed)
	state.ConfigureCoreSession(core)
	close(coreReady)
	logger.Info("pax-connectd starting", "operation_id", "startup", "snapshot_version", 0, "version", version, "sing_box_version", singbox.PinnedModuleVersion, "protocol_version", controller.ProtocolVersion, "socket_owner", socketOwner(listener), "euid", os.Geteuid())

	server := grpc.NewServer()
	paxv1.RegisterPaxServiceServer(server, state)
	if profileServer != nil {
		paxv1.RegisterAIProfilesServiceServer(server, profileServer)
	}
	if deferredUsage != nil {
		paxv1.RegisterAIUsageServiceServer(server, deferredUsage)
	}
	served := make(chan error, 1)
	go func() { served <- server.Serve(listener) }()
	logger.Info("pax-connectd ready", "operation_id", "startup", "startup_ms", time.Since(startupBegin).Milliseconds())
	if readyStdout {
		_, _ = fmt.Fprintln(os.Stdout, "READY")
		_ = os.Stdout.Close()
	}
	select {
	case err := <-served:
		if err != nil && !errors.Is(err, net.ErrClosed) {
			return err
		}
	case <-ctx.Done():
		drain, done := context.WithTimeout(context.Background(), 4*time.Second)
		err := state.CloseProxy(drain)
		done()
		if err != nil {
			server.Stop()
			return err
		}
		stopServer(server, time.Second)
	}
	return nil
}
func newLogger(level string) *slog.Logger {
	var parsed slog.Level
	switch level {
	case "debug":
		parsed = slog.LevelDebug
	case "warn":
		parsed = slog.LevelWarn
	case "error":
		parsed = slog.LevelError
	default:
		parsed = slog.LevelInfo
	}
	return slog.New(slog.NewTextHandler(os.Stderr, &slog.HandlerOptions{Level: parsed}))
}

// socketOwner 返回 socket 文件的实际属主/权限描述，用于确认 root:admin 0660 是否生效。
func socketOwner(listener net.Listener) string {
	address, ok := listener.Addr().(*net.UnixAddr)
	if !ok {
		return "unknown"
	}
	info, err := os.Stat(address.Name)
	if err != nil {
		return "stat failed"
	}
	stat := info.Sys().(*syscall.Stat_t)
	return fmt.Sprintf("uid=%d gid=%d mode=%04o", stat.Uid, stat.Gid, info.Mode().Perm())
}

// stopServer bounds draining so a long-lived Watch cannot block daemon shutdown.
func stopServer(server *grpc.Server, timeout time.Duration) {
	done := make(chan struct{})
	go func() {
		server.GracefulStop()
		close(done)
	}()
	timer := time.NewTimer(timeout)
	defer timer.Stop()
	select {
	case <-done:
	case <-timer.C:
		server.Stop()
		<-done
	}
}

// serviceFingerprint proves the actually running executable, not its marketing version.
func serviceFingerprint() (string, error) {
	id, err := computeBinaryIdentity()
	if err != nil {
		return "", err
	}
	return id.fingerprint, nil
}
