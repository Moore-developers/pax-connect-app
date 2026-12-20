package controller

import (
	"context"
	"fmt"
	"time"

	"pax-connect/daemon/internal/cadence"
	"pax-connect/daemon/internal/config"
	"pax-connect/daemon/internal/network"
	"pax-connect/daemon/internal/telemetry"
)

const (
	hotRebuildTimeout        = 5 * time.Second
	slaacRebuildGrace        = 2500 * time.Millisecond
	physicalWarmupMaxRetries = 8
	physicalProbeTimeout     = 600 * time.Millisecond
)

var reconcileBackoffSchedule = []time.Duration{
	350 * time.Millisecond,
	700 * time.Millisecond,
	1500 * time.Millisecond,
}

var physicalWarmupSchedule = []time.Duration{
	500 * time.Millisecond,
	1 * time.Second,
	1500 * time.Millisecond,
	2 * time.Second,
}

// ConfigureCoreNetworkReset wires the in-process core Level-0 network reset
// hook so offline->online Wi-Fi return immediately flushes stale sockets and
// clears offline-induced 30s DoH cooldowns even when rejoining the same SSID/IP.
func (c *Controller) ConfigureCoreNetworkReset(fn func(context.Context, string, bool) error) {
	c.mu.Lock()
	c.coreNetworkReset = fn
	c.mu.Unlock()
}

// ConfigurePhysicalInternetCheck wires a fast direct-physical reachability
// probe used during Wi-Fi reconnect to distinguish router DHCP/ARP warmup
// (no physical forwarding yet) from genuine proxy-node failure.
func (c *Controller) ConfigurePhysicalInternetCheck(fn func(context.Context, network.Physical) bool) {
	c.mu.Lock()
	c.physicalInternetCheck = fn
	c.mu.Unlock()
}

// ConfigureCoreInterfaceReady wires a zero-alloc check against sing-box's
// internal DefaultInterfaceMonitor so Wi-Fi reconnect stays in warmup while
// sing-tun's 1s route debounce still reports a nil default interface.
func (c *Controller) ConfigureCoreInterfaceReady(fn func() bool) {
	c.mu.Lock()
	c.coreInterfaceReady = fn
	c.mu.Unlock()
}

func (c *Controller) resetCoreNetwork(reason string, force bool) {
	if c == nil || c.proxy == nil {
		return
	}
	c.mu.Lock()
	fn := c.coreNetworkReset
	c.mu.Unlock()
	if fn == nil {
		return
	}
	ctx, cancel := context.WithTimeout(c.proxy.lifetime, 2*time.Second)
	defer cancel()
	_ = fn(ctx, reason, force)
}

// ProbePhysicalInternet races two fast TCP SYN/ACK dials directly over the
// physical interface (zero DNS lookup) to verify whether the Wi-Fi router is
// actively forwarding Internet packets yet.
func ProbePhysicalInternet(ctx context.Context, physical network.Physical) bool {
	if physical.Name == "" || physical.Index <= 0 {
		return false
	}
	probeCtx, cancel := context.WithTimeout(ctx, physicalProbeTimeout)
	defer cancel()
	targets := []string{"223.5.5.5:443", "1.1.1.1:443"}
	results := make(chan bool, len(targets))
	for _, addr := range targets {
		go func(target string) {
			conn, err := network.DialPhysical(probeCtx, physical, "tcp4", target)
			if err == nil && conn != nil {
				_ = conn.Close()
				results <- true
				return
			}
			results <- false
		}(addr)
	}
	for range targets {
		if <-results {
			cancel()
			return true
		}
	}
	return false
}

func (c *Controller) isPhysicalNetworkOnline() bool {
	if c == nil || c.physical == nil {
		return true
	}
	sample, _ := c.physical.localSnapshot()
	return sample.valid
}

func (c *Controller) isPhysicalInternetReady() bool {
	if c == nil || c.physical == nil {
		return true
	}
	sample, _ := c.physical.localSnapshot()
	if !sample.valid {
		return false
	}
	c.mu.Lock()
	coreReady := c.coreInterfaceReady
	fn := c.physicalInternetCheck
	c.mu.Unlock()
	if coreReady != nil && !coreReady() {
		return false
	}
	if fn == nil {
		return true
	}
	return fn(c.proxy.lifetime, sample.physical)
}

func isRecoveryTrigger(trigger string) bool {
	switch trigger {
	case "network_changed", "network_return", "wake", "hot_rebuild", "external_tun_cleared", "binding_revival", "reconcile_retry", "captive_cleared":
		return true
	default:
		return false
	}
}

type pathReconciler struct {
	consecutiveFailures   int
	hotRebuildGen         uint64
	retryAt               time.Time
	backoffStep           int
	switchConfirmPending  bool
	networkReturnedAt     time.Time
	physicalWarmupRetries int
	waitingPhysicalWarmup bool
	captiveBypass         bool
	captiveCheckedGen     uint64
	captiveCheck          func(context.Context, network.Physical) bool
}

func (c *Controller) ensureReconciler() *pathReconciler {
	if c.proxy.reconcile == nil {
		c.proxy.reconcile = &pathReconciler{
			captiveCheck: detectCaptivePortal,
		}
	}
	return c.proxy.reconcile
}

func (c *Controller) resetReconcileBackoff() {
	r := c.ensureReconciler()
	r.consecutiveFailures = 0
	r.backoffStep = 0
	r.retryAt = time.Time{}
	r.switchConfirmPending = false
	r.physicalWarmupRetries = 0
	r.waitingPhysicalWarmup = false
}

func (c *Controller) reconcilePassed() {
	r := c.ensureReconciler()
	r.consecutiveFailures = 0
	r.backoffStep = 0
	r.retryAt = time.Time{}
	r.switchConfirmPending = false
	r.physicalWarmupRetries = 0
	r.waitingPhysicalWarmup = false
	r.captiveBypass = false
}

func (c *Controller) hasExternalTUN() bool {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.current.ExternalTun != nil
}

func (c *Controller) reconcileHasWork() bool {
	if c.proxy == nil || c.proxy.reconcile == nil {
		return false
	}
	r := c.proxy.reconcile
	return !r.retryAt.IsZero() || r.captiveBypass || (c.proxy.desired.Load() && !c.proxy.sleeping && !c.proxy.running.valid() && c.coreSession != nil && !c.hasExternalTUN())
}

// nextProxyRefreshDelay computes the tightest required delay for active work so
// fast recovery retries fire in ~250ms while L3/primary-return backoff sleeps
// cleanly without unnecessary 1 Hz wakeups. Owner goroutine only.
func (c *Controller) nextProxyRefreshDelay() time.Duration {
	const minDelay = 50 * time.Millisecond
	hasOneSecWork := c.proxy.wakeFollowup != nil ||
		(c.routes != nil && (len(c.routes.testing) > 0 || len(c.routes.downloading) > 0 || len(c.routes.exiting) > 0))
	var best time.Duration
	pick := func(d time.Duration) {
		if d < minDelay {
			d = minDelay
		}
		if best == 0 || d < best {
			best = d
		}
	}
	if hasOneSecWork {
		pick(cadence.ProxyRefresh)
	}
	if r := c.proxy.reconcile; r != nil {
		if r.captiveBypass || (c.proxy.desired.Load() && !c.proxy.sleeping && !c.proxy.running.valid() && c.coreSession != nil && !c.hasExternalTUN()) {
			pick(cadence.ProxyRefresh)
		}
		if !r.retryAt.IsZero() {
			pick(time.Until(r.retryAt))
		}
	}
	if d := c.nextAutoFailoverDelay(); d > 0 {
		pick(d)
	}
	if best == 0 {
		return cadence.ProxyRefresh
	}
	return best
}

func (c *Controller) tickReconciler() {
	p := c.proxy
	if p == nil || p.reconcile == nil {
		return
	}
	r := p.reconcile
	if p.sleeping || !p.desired.Load() {
		r.retryAt = time.Time{}
		r.captiveBypass = false
		return
	}
	if c.hasExternalTUN() {
		// Another VPN/TUN holds macOS default routes; pause active rebuilds to avoid thrashing.
		return
	}
	if r.captiveBypass {
		c.tickCaptivePortalRecovery()
		return
	}
	if c.physical != nil {
		if sample, _ := c.physical.localSnapshot(); !sample.valid {
			// While physical network is disconnected, freeze retry backoff so recovery
			// triggers at T=0ms as soon as Wi-Fi / Ethernet comes back.
			r.retryAt = time.Time{}
			return
		}
	}
	if !p.running.valid() {
		// Core binding was lost (e.g. crash/restart or selection_unknown) while proxy is desired:
		// proactively rebuild and re-bind the selected route instead of leaving traffic blackholed.
		if !r.retryAt.IsZero() && time.Now().Before(r.retryAt) {
			return
		}
		r.retryAt = time.Time{}
		if c.hotRebuildCurrentRoute() {
			c.beginPathCheck("", "binding_revival", false, time.Now())
		} else {
			c.scheduleReconcileBackoff(r)
		}
		return
	}
	if r.retryAt.IsZero() || time.Now().Before(r.retryAt) || p.pathCheck != nil {
		return
	}
	r.retryAt = time.Time{}
	trigger := "reconcile_retry"
	if r.switchConfirmPending {
		r.switchConfirmPending = false
		trigger = "switch_confirm"
	} else if r.waitingPhysicalWarmup {
		if c.isPhysicalInternetReady() {
			r.waitingPhysicalWarmup = false
			r.physicalWarmupRetries = 0
			c.resetCoreNetwork("physical_ready", true)
		}
	}
	c.beginPathCheck("", trigger, false, time.Now())
}

func (c *Controller) scheduleReconcileBackoff(r *pathReconciler) {
	delay := reconcileBackoffSchedule[min(r.backoffStep, len(reconcileBackoffSchedule)-1)]
	if r.backoffStep < len(reconcileBackoffSchedule) {
		r.backoffStep++
	}
	r.retryAt = time.Now().Add(delay)
}

// reconcileAddressFamilyOnNetworkChange proactively rebuilds TUN/DNS at T=0ms
// when physical IPv6 availability flips (e.g. dual-stack -> IPv4-only mid-session),
// preventing silent IPv6 blackholes even when IPv4 204 probes would still pass.
func (c *Controller) reconcileAddressFamilyOnNetworkChange() bool {
	p := c.proxy
	if p == nil || p.sleeping || !p.desired.Load() || !p.running.valid() || c.hasExternalTUN() {
		return false
	}
	r := c.ensureReconciler()
	if r.hotRebuildGen == p.networkGeneration || !c.needsAddressFamilyRebuild() {
		return false
	}
	r.hotRebuildGen = p.networkGeneration
	return c.hotRebuildCurrentRoute()
}

// reconcileFailure implements strict fail-closed recovery on the user's selected route:
//   - On environmental recovery triggers (Wi-Fi reconnect, wake, interface change), runs a
//     bounded fast recovery ladder (400ms -> 1s + hot_rebuild -> 2s, max 3 retries) so
//     router ARP/DHCP/DNS warmup never strands the user in a false failure.
//   - On explicit route selection / manual check of a dead route, performs 0 background
//     retries and lets the user manually click Retry or switch routes.
//
// Returns true if an automatic recovery retry or hot-rebuild is actively scheduled.
func (c *Controller) reconcileFailure(result config.CurrentPathResult, trigger string) bool {
	p := c.proxy
	if p == nil || p.sleeping || !p.desired.Load() {
		return false
	}
	r := c.ensureReconciler()

	if c.hasExternalTUN() {
		return false
	}

	// If physical network is not yet ready, arm continuous wake/network return watcher.
	if (result.Cause == "physical_network_wait" || result.Cause == "wifi_disconnected") && p.running.valid() {
		p.wakeFollowup = &wakeFollowup{binding: p.running, sequence: p.powerSequence, at: time.Now()}
		return false
	}

	// Check Captive Portal once per physical network generation before escalating.
	if c.checkCaptivePortalOnFailure() {
		return false
	}

	// During Wi-Fi reconnect / wake recovery, verify whether the physical router
	// is actually forwarding Internet packets before blaming the proxy route or
	// tearing down TUN for a hot rebuild.
	if isRecoveryTrigger(trigger) && !c.isPhysicalInternetReady() {
		if r.physicalWarmupRetries < physicalWarmupMaxRetries {
			delay := physicalWarmupSchedule[min(r.physicalWarmupRetries, len(physicalWarmupSchedule)-1)]
			r.physicalWarmupRetries++
			r.waitingPhysicalWarmup = true
			r.retryAt = time.Now().Add(delay)
			return true
		}
		r.waitingPhysicalWarmup = false
	} else if r.waitingPhysicalWarmup {
		r.waitingPhysicalWarmup = false
		r.physicalWarmupRetries = 0
		c.resetCoreNetwork("physical_ready", true)
	}

	r.consecutiveFailures++
	currentGen := p.networkGeneration

	// Always rebuild immediately on lost core binding; for IPv6 address-family
	// drift, honor slaacRebuildGrace right after offline->online Wi-Fi return so
	// IPv4 arriving 0.5-1.5s before IPv6 SLAAC never causes a bogus T=5ms TUN teardown.
	inSLAACGrace := !r.networkReturnedAt.IsZero() && time.Since(r.networkReturnedAt) < slaacRebuildGrace
	if !p.running.valid() || (!inSLAACGrace && r.hotRebuildGen != currentGen && c.needsAddressFamilyRebuild()) {
		r.hotRebuildGen = currentGen
		if c.hotRebuildCurrentRoute() {
			c.beginPathCheck("", "hot_rebuild", false, time.Now())
			return true
		}
		if r.backoffStep < len(reconcileBackoffSchedule) {
			c.scheduleReconcileBackoff(r)
			return true
		}
		return false
	}

	// On initial route switch / proxy ON failure onto a dead route, schedule 1 fast
	// confirmation check (~250ms) unless the failure is already deterministic, so
	// switching onto a dead node auto-fails over cleanly within ~1.5s without
	// false-triggering on transient 1-packet handshake jitter.
	if (trigger == "switch" || trigger == "on") && (result.State == "failed" || isUnreachableInconclusive(result)) {
		if isDeterministicNodeFailure(result.Cause) {
			return false
		}
		if !r.switchConfirmPending && c.hasAlternativeFailoverCandidateLocked(p.running.route) {
			r.switchConfirmPending = true
			r.retryAt = time.Now().Add(autoFailoverSwitchConfirmGap)
			return true
		}
		return false
	}

	// Only auto-retry during genuine network/wake recovery (not on manual diagnostic checks).
	if !isRecoveryTrigger(trigger) {
		return false
	}

	// On >=2nd failure during network recovery after SLAAC grace, do one same-route
	// hot rebuild to clear any stale TUN/socket state left by Wi-Fi reconnect.
	if !inSLAACGrace && r.consecutiveFailures >= 2 && r.hotRebuildGen != currentGen {
		r.hotRebuildGen = currentGen
		if c.hotRebuildCurrentRoute() {
			c.beginPathCheck("", "hot_rebuild", false, time.Now())
			return true
		}
	}

	if r.backoffStep < len(reconcileBackoffSchedule) {
		c.scheduleReconcileBackoff(r)
		return true
	}
	return false
}

func (c *Controller) hasAlternativeFailoverCandidateLocked(excludeID string) bool {
	if c.routes == nil || c.routes.loadError != nil {
		return false
	}
	for _, rec := range c.routes.catalog.Routes {
		if !rec.Hidden && !rec.SourceRemoved && rec.Config.ID != excludeID && !rec.Config.TLSResolved.NeedsConfirmation {
			return true
		}
	}
	return false
}

func (c *Controller) needsAddressFamilyRebuild() bool {
	if c.physical == nil {
		return false
	}
	familyMatcher, ok := c.coreSession.(interface{ MatchesAddressFamily(bool) bool })
	if !ok {
		return false
	}
	sample, _ := c.physical.localSnapshot()
	if !sample.valid {
		return false
	}
	// If physical sample knows IPv4Only status, verify running core matches it.
	return !familyMatcher.MatchesAddressFamily(sample.ipv4Only)
}

func (c *Controller) hotRebuildCurrentRoute() bool {
	if c.coreSession == nil {
		return false
	}
	ctx, cancel := context.WithTimeout(c.proxy.lifetime, hotRebuildTimeout)
	defer cancel()
	profile, err := c.resolveProfile(ctx)
	if err != nil || profile.TLSResolved.NeedsConfirmation {
		return false
	}
	started := time.Now()
	if err := c.applyCore(ctx, profile); err != nil {
		telemetry.RecordDiagnostic(telemetry.Diagnostic{Stage: "path_reconcile", Phase: "hot_rebuild", Code: "rebuild_failed", Success: false, DurationMS: time.Since(started).Milliseconds()})
		return false
	}
	c.bindCurrentPath(profile)
	telemetry.RecordDiagnostic(telemetry.Diagnostic{Stage: "path_reconcile", Phase: "hot_rebuild", Code: "ok", Success: true, DurationMS: time.Since(started).Milliseconds()})
	c.enqueueHistoryEvent(config.HistoryEvent{
		ID: fmt.Sprintf("reconcile:rebuild:%d", time.Now().UnixNano()), At: time.Now(),
		Kind: "network_recovered", Title: "已自动重建代理内核", Source: "Pax", Level: "info",
		System: &config.SystemEvent{
			Type: "runtime.hot_rebuild", Name: "自动重建代理内核",
			Category: config.EventCategory{Key: "runtime", Name: "网络与后台", Symbol: "network"},
			Result:   "completed",
		},
	})
	return true
}
