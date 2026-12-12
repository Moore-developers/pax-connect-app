package controller

import (
	"context"
	"fmt"
	"time"

	"pax-connect/daemon/internal/config"
	"pax-connect/daemon/internal/network"
	"pax-connect/daemon/internal/telemetry"
)

const hotRebuildTimeout = 5 * time.Second

var reconcileBackoffSchedule = []time.Duration{
	400 * time.Millisecond,
	1 * time.Second,
	2 * time.Second,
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
	consecutiveFailures int
	hotRebuildGen       uint64
	retryAt             time.Time
	backoffStep         int
	captiveBypass       bool
	captiveCheckedGen   uint64
	captiveCheck        func(context.Context, network.Physical) bool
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
}

func (c *Controller) reconcilePassed() {
	r := c.ensureReconciler()
	r.consecutiveFailures = 0
	r.backoffStep = 0
	r.retryAt = time.Time{}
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
	c.beginPathCheck("", "reconcile_retry", false, time.Now())
}

func (c *Controller) scheduleReconcileBackoff(r *pathReconciler) {
	delay := reconcileBackoffSchedule[min(r.backoffStep, len(reconcileBackoffSchedule)-1)]
	if r.backoffStep < len(reconcileBackoffSchedule)-1 {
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

	r.consecutiveFailures++
	currentGen := p.networkGeneration

	// Always rebuild immediately on lost core binding or physical IPv6 address-family drift.
	if !p.running.valid() || (r.hotRebuildGen != currentGen && c.needsAddressFamilyRebuild()) {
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

	// Only auto-retry during genuine network/wake recovery (not when user selected a dead route).
	if !isRecoveryTrigger(trigger) {
		return false
	}

	// On 2nd failure during network recovery, do one same-route hot rebuild to clear any stale
	// TUN/socket state left by Wi-Fi reconnect before the next probe.
	if r.consecutiveFailures == 2 && r.hotRebuildGen != currentGen {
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
