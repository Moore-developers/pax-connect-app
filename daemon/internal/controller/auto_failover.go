package controller

import (
	"context"
	"strconv"
	"strings"
	"sync"
	"time"

	pb "pax-connect/daemon/gen/proto/paxv1"
	"pax-connect/daemon/internal/config"
	"pax-connect/daemon/internal/telemetry"
)

const (
	autoFailoverThreshold        = 2
	autoFailoverCooldown         = 60 * time.Second
	autoFailoverMaxStreak        = 3
	autoFailoverBanWindow        = 5 * time.Minute
	autoFailoverWakeGrace        = 15 * time.Second
	autoFailoverOpPrefix         = "auto-failover-"
	autoFailoverExhaustedID      = "auto-failover-exhausted"
	autoFailoverTokenWindow      = 60 * time.Second
	autoFailoverMaxTokens        = 4
	autoFailoverBlindCooldown    = 10 * time.Second
	passiveFailDomainWindow      = 5 * time.Second
	passiveVerifyCooldown        = 5 * time.Second
	autoFailoverSwitchConfirmGap = 250 * time.Millisecond
)

type autoFailoverState struct {
	mu                       sync.Mutex
	routeID                  string
	activeRouteTag           string
	consecutiveFailures      int
	lastSwitchAt             time.Time
	streak                   int
	inFlight                 bool
	failedRoutes             map[string]time.Time
	lastWakeAt               time.Time
	passiveFailureStreak     int
	lastPassiveWake          time.Time
	now                      func() time.Time
	selectionGen             uint64
	preferredRouteID         string
	preferredRouteVerified   bool
	onBackupSince            time.Time
	primaryProbeStep         int
	primaryNextProbeAt       time.Time
	primaryConsecutivePasses int
	lastProxyActivityAt      time.Time
	recentSwitchTimes        []time.Time
	health                   map[string]*routeHealthMetrics
	passiveFailDomains       map[string]time.Time
	lastPassiveVerify        time.Time
	l3Active                 bool
	l3Step                   int
	l3NextProbeAt            time.Time
	l3ExhaustedNotified      bool
	retryAfterBusy           bool
}

func (s *autoFailoverState) clock() time.Time {
	if s.now != nil {
		return s.now()
	}
	return time.Now()
}

func isFailoverIgnoredCause(cause string) bool {
	switch cause {
	case "tls_confirmation_required", "captive_portal", "physical_network_wait", "wifi_disconnected", "network_recovering", "sleeping", "device_sleeping":
		return true
	default:
		return false
	}
}

func isDeterministicNodeFailure(code string) bool {
	switch code {
	case "chain_front_unreachable", "mixed_listener_unreachable", "runtime_selection_mismatch",
		"proxy_blackhole", "proxy_handshake_failed", "proxy_auth_failed", "connection_refused",
		"dial_failed", "tls_handshake_failed":
		return true
	default:
		lower := strings.ToLower(code)
		return strings.Contains(lower, "handshake") || strings.Contains(lower, "refused") || strings.Contains(lower, "proxy_")
	}
}

func isUnreachableInconclusive(result config.CurrentPathResult) bool {
	if result.State != "inconclusive" {
		return false
	}
	switch result.Cause {
	case "check_timeout", "egress_unconfirmed", "target_unconfirmed":
		return true
	default:
		return false
	}
}

func (c *Controller) activeProxyTag() string {
	if c == nil {
		return ""
	}
	c.failover.mu.Lock()
	tag := c.failover.activeRouteTag
	c.failover.mu.Unlock()
	return tag
}

// observePassiveProxyBatch monitors real main-proxy flow outcomes regardless of
// window visibility. Uses cross-domain quorum (2 distinct hosts within 5s) or a
// deterministic node error to trigger an immediate in-kernel path verification,
// while ignoring fixed-route flows and recording active-traffic timestamps.
func (c *Controller) observePassiveProxyBatch(batch config.ObservationBatch) {
	if c == nil || len(batch.Records) == 0 {
		return
	}
	activeTag := c.activeProxyTag()
	now := c.failover.clock()
	shouldVerify := false
	shouldWakeLatency := false
	shouldWakePrimary := false

	c.failover.mu.Lock()
	for _, r := range batch.Records {
		f := r.Flow
		if f == nil || f.Direction != "proxy" || f.Purpose == "dns" {
			continue
		}
		// Strictly isolate fixed-route flows from main-proxy health tracking.
		if activeTag != "" && f.RouteID != "" && f.RouteID != activeTag && f.RouteID != "proxy" {
			continue
		}
		if f.Failure != "" {
			if c.failover.passiveFailDomains == nil {
				c.failover.passiveFailDomains = map[string]time.Time{}
			}
			cutoff := now.Add(-passiveFailDomainWindow)
			for host, at := range c.failover.passiveFailDomains {
				if at.Before(cutoff) {
					delete(c.failover.passiveFailDomains, host)
				}
			}
			targetKey := strings.ToLower(strings.TrimSpace(f.Domain))
			if targetKey == "" {
				targetKey = f.IP
			}
			if targetKey == "" {
				targetKey = "flow:" + f.Key
			}
			c.failover.passiveFailDomains[targetKey] = now
			c.failover.passiveFailureStreak++

			quorumReached := len(c.failover.passiveFailDomains) >= 2 || isDeterministicNodeFailure(f.Failure)
			if quorumReached {
				if c.failover.lastPassiveVerify.IsZero() || now.Sub(c.failover.lastPassiveVerify) >= passiveVerifyCooldown {
					c.failover.lastPassiveVerify = now
					c.failover.passiveFailDomains = nil
					c.failover.passiveFailureStreak = 0
					shouldVerify = true
				}
				if !c.hasVisibleWindow() &&
					(c.failover.lastPassiveWake.IsZero() || now.Sub(c.failover.lastPassiveWake) >= autoLatencyWakeCooldown) {
					c.failover.lastPassiveWake = now
					shouldWakeLatency = true
				}
			}
		} else if f.ResponseKnown || r.Download > 0 || r.Upload > 0 {
			wasIdle := c.failover.lastProxyActivityAt.IsZero() || now.Sub(c.failover.lastProxyActivityAt) > primaryReturnActiveTrafficWindow
			c.failover.lastProxyActivityAt = now
			if wasIdle && c.failover.preferredRouteVerified && !c.failover.onBackupSince.IsZero() && c.failover.primaryProbeStep < len(primaryReturnSchedule) {
				shouldWakePrimary = true
			}
			if f.ResponseKnown || r.Download > 0 {
				c.failover.passiveFailureStreak = 0
				if len(c.failover.passiveFailDomains) > 0 {
					c.failover.passiveFailDomains = nil
				}
			}
		}
	}
	c.failover.mu.Unlock()

	if shouldVerify {
		c.triggerPassivePathVerify("passive_quorum")
	}
	if shouldWakeLatency {
		c.triggerAutoLatencySample("passive_failure")
	}
	if shouldWakePrimary {
		c.signalFailoverRefresh()
	}
}

func (c *Controller) triggerPassivePathVerify(trigger string) {
	if c == nil || c.proxy == nil || !c.proxy.desired.Load() || c.proxy.sleeping || !c.isPhysicalNetworkOnline() {
		return
	}
	go func() {
		ctx, cancel := context.WithTimeout(c.proxy.lifetime, 500*time.Millisecond)
		defer cancel()
		_ = c.query(ctx, func(context.Context) {
			if !c.proxy.desired.Load() || c.proxy.sleeping || !c.proxy.running.valid() || c.proxy.pathCheck != nil || !c.isPhysicalNetworkOnline() {
				return
			}
			c.beginPathCheck("", trigger, false, time.Time{})
		})
	}()
}

// ObserveCoreBlackhole receives decoupled passive blackhole events from CoreRuntime.
// When direct traffic is healthy, this proves a proxy-node outage and escalates
// directly into L2 failover without resetting healthy direct/fixed connections.
func (c *Controller) ObserveCoreBlackhole(routeTag string, directHealthy bool) {
	if c == nil || c.proxy == nil || !c.proxy.desired.Load() || c.proxy.sleeping || !c.isPhysicalNetworkOnline() {
		return
	}
	c.mu.Lock()
	running := c.current.Status != pb.ProtectionStatus_PROTECTION_STATUS_OFF
	cur := c.current.GetCurrentRoute()
	c.mu.Unlock()
	if !running || cur == nil || cur.GetId() == "" {
		return
	}
	if activeTag := c.activeProxyTag(); routeTag != "" && activeTag != "" && routeTag != activeTag {
		return
	}
	if directHealthy {
		// Guard against false node-blame during Wi-Fi reconnect warmup when physical
		// Internet forwarding itself is not ready yet.
		if !c.isPhysicalInternetReady() {
			c.triggerPassivePathVerify("blackhole_verify")
			return
		}
		c.autoFailoverObserveFailure(cur.GetId(), cur.GetName(), "proxy_blackhole", "blackhole_direct_ok")
		return
	}
	c.triggerPassivePathVerify("blackhole_verify")
}

// autoFailoverPassed resets consecutive failure counts when the current route succeeds.
func (c *Controller) autoFailoverPassed(routeID string) {
	c.autoFailoverPassedWithLatency(routeID, 0)
}

func (c *Controller) autoFailoverPassedWithLatency(routeID string, latency time.Duration) {
	if routeID == "" {
		return
	}
	now := c.failover.clock()
	c.failover.mu.Lock()
	defer c.failover.mu.Unlock()
	if c.failover.routeID == routeID || c.failover.routeID == "" {
		c.failover.routeID = routeID
		c.failover.consecutiveFailures = 0
		c.failover.streak = 0
	}
	c.failover.recordRouteSuccessLocked(routeID, latency, now)
	c.failover.l3Active = false
	c.failover.l3Step = 0
	c.failover.l3NextProbeAt = time.Time{}
	c.failover.l3ExhaustedNotified = false
	c.failover.passiveFailDomains = nil
	if c.failover.preferredRouteID == "" {
		c.failover.preferredRouteID = routeID
	}
	if c.failover.preferredRouteID == routeID {
		c.failover.preferredRouteVerified = true
		c.failover.onBackupSince = time.Time{}
		c.failover.primaryProbeStep = 0
		c.failover.primaryNextProbeAt = time.Time{}
		c.failover.primaryConsecutivePasses = 0
	}
}

// autoFailoverMarkWake arms the post-wake grace window so failover never races path_reconciler.
func (c *Controller) autoFailoverMarkWake(at time.Time) {
	if at.IsZero() {
		at = c.failover.clock()
	}
	c.failover.mu.Lock()
	c.failover.lastWakeAt = at
	c.failover.consecutiveFailures = 0
	c.failover.mu.Unlock()
}

// autoFailoverReleaseWakeGrace ends wake grace early once pathReconciler has
// already exhausted its bounded recovery retries on the current route.
func (c *Controller) autoFailoverReleaseWakeGrace() {
	c.failover.mu.Lock()
	c.failover.lastWakeAt = time.Time{}
	c.failover.mu.Unlock()
}

// autoFailoverUserSelected resets failover counters when the user manually picks a route.
func (c *Controller) autoFailoverUserSelected(routeID string) {
	c.failover.mu.Lock()
	defer c.failover.mu.Unlock()
	c.failover.selectionGen++
	c.failover.routeID = routeID
	c.failover.preferredRouteID = routeID
	c.failover.preferredRouteVerified = false
	c.failover.onBackupSince = time.Time{}
	c.failover.primaryProbeStep = 0
	c.failover.primaryNextProbeAt = time.Time{}
	c.failover.primaryConsecutivePasses = 0
	c.failover.consecutiveFailures = 0
	c.failover.streak = 0
	c.failover.lastSwitchAt = time.Time{}
	c.failover.failedRoutes = nil
	c.failover.recentSwitchTimes = nil
	c.failover.passiveFailDomains = nil
	c.failover.l3Active = false
	c.failover.l3Step = 0
	c.failover.l3NextProbeAt = time.Time{}
	c.failover.l3ExhaustedNotified = false
	c.failover.retryAfterBusy = false
	if routeID != "" && c.failover.health != nil {
		if m := c.failover.health[routeID]; m != nil {
			m.penaltyLevel = 0
			m.bannedUntil = time.Time{}
		}
	}
}

func (c *Controller) autoFailoverStarted(routeID string) {
	c.failover.mu.Lock()
	defer c.failover.mu.Unlock()
	c.failover.selectionGen++
	c.failover.routeID = routeID
	if routeID != "" {
		c.failover.preferredRouteID = routeID
		c.failover.preferredRouteVerified = false
	}
	c.failover.onBackupSince = time.Time{}
	c.failover.consecutiveFailures = 0
	c.failover.streak = 0
	c.failover.l3Active = false
	c.failover.l3Step = 0
	c.failover.l3NextProbeAt = time.Time{}
	c.failover.l3ExhaustedNotified = false
	c.failover.passiveFailDomains = nil
	c.failover.retryAfterBusy = false
}

func (c *Controller) autoFailoverStopped() {
	c.failover.mu.Lock()
	defer c.failover.mu.Unlock()
	c.failover.selectionGen++
	c.failover.activeRouteTag = ""
	c.failover.consecutiveFailures = 0
	c.failover.streak = 0
	c.failover.onBackupSince = time.Time{}
	c.failover.l3Active = false
	c.failover.l3Step = 0
	c.failover.l3NextProbeAt = time.Time{}
	c.failover.l3ExhaustedNotified = false
	c.failover.passiveFailDomains = nil
	c.failover.retryAfterBusy = false
}

func (s *autoFailoverState) allowSwitchLocked(now time.Time, hasRacer bool) bool {
	cutoff := now.Add(-autoFailoverTokenWindow)
	kept := s.recentSwitchTimes[:0]
	for _, t := range s.recentSwitchTimes {
		if t.After(cutoff) {
			kept = append(kept, t)
		}
	}
	s.recentSwitchTimes = kept
	if hasRacer {
		// Pre-flight verified switches use a sliding token bucket (max 4 per 60s)
		// instead of a 60s single-switch deadlock.
		return len(s.recentSwitchTimes) < autoFailoverMaxTokens
	}
	// Legacy unverified fallback keeps streak + bounded guard.
	if !s.lastSwitchAt.IsZero() && now.Sub(s.lastSwitchAt) < autoFailoverBlindCooldown {
		return false
	}
	return s.streak < autoFailoverMaxStreak
}

func (s *autoFailoverState) recordSwitchLocked(toRouteID string, now time.Time) {
	s.routeID = toRouteID
	s.consecutiveFailures = 0
	s.lastSwitchAt = now
	s.streak++
	s.recentSwitchTimes = append(s.recentSwitchTimes, now)
	s.l3Active = false
	s.l3Step = 0
	s.l3NextProbeAt = time.Time{}
	s.l3ExhaustedNotified = false
	s.passiveFailDomains = nil
	if s.preferredRouteID != "" && s.preferredRouteID != toRouteID && s.onBackupSince.IsZero() {
		s.onBackupSince = now
		s.primaryProbeStep = 0
		s.primaryConsecutivePasses = 0
		s.primaryNextProbeAt = now.Add(primaryReturnMinStay)
	}
}

func failoverRequiredThreshold(source, cause string) int {
	switch source {
	case "switch_confirm", "reconcile_exhausted", "blackhole_direct_ok":
		return 1
	case "switch_check":
		if isDeterministicNodeFailure(cause) {
			return 1
		}
		return autoFailoverThreshold
	default:
		return autoFailoverThreshold
	}
}

// autoFailoverObserveFailure records a verified health failure on the active route and
// triggers a Make-Before-Break hot-switch to the best live physical candidate.
func (c *Controller) autoFailoverObserveFailure(routeID, routeName, cause, source string) {
	if routeID == "" || isFailoverIgnoredCause(cause) {
		return
	}
	if c.proxy == nil || c.routes == nil || !c.proxy.desired.Load() || c.proxy.sleeping {
		return
	}
	now := c.failover.clock()
	hasRacer := c.activeCandidateRacer() != nil

	c.failover.mu.Lock()
	if c.failover.inFlight {
		c.failover.mu.Unlock()
		return
	}
	if !c.failover.lastWakeAt.IsZero() && now.Sub(c.failover.lastWakeAt) < autoFailoverWakeGrace {
		c.failover.mu.Unlock()
		return
	}
	if c.failover.routeID != routeID {
		c.failover.routeID = routeID
		c.failover.consecutiveFailures = 0
	}
	c.failover.consecutiveFailures++
	threshold := failoverRequiredThreshold(source, cause)
	if c.failover.consecutiveFailures < threshold {
		c.failover.mu.Unlock()
		return
	}
	if !c.failover.allowSwitchLocked(now, hasRacer) {
		c.failover.mu.Unlock()
		return
	}
	c.failover.inFlight = true
	gen := c.failover.selectionGen
	c.failover.mu.Unlock()

	go c.executeAutoFailover(routeID, routeName, cause, source, gen)
}

func (c *Controller) executeAutoFailover(failedID, failedName, cause, source string, gen uint64) {
	started := time.Now()
	handedOff := false
	defer func() {
		if !handedOff {
			c.failover.mu.Lock()
			c.failover.inFlight = false
			c.failover.mu.Unlock()
		}
	}()

	if c.proxy == nil || c.proxy.lifetime.Err() != nil || !c.proxy.desired.Load() || c.proxy.sleeping {
		return
	}
	if c.hasExternalTUN() {
		return
	}
	// Verify physical network is up before attempting failover.
	if c.physical != nil {
		ctx, cancel := context.WithTimeout(c.proxy.lifetime, 2*time.Second)
		phys, err := c.physical.sample(ctx)
		cancel()
		if err != nil || phys.Name == "" {
			return
		}
	}

	c.failover.mu.Lock()
	if c.failover.selectionGen != gen {
		c.failover.mu.Unlock()
		return
	}
	c.failover.mu.Unlock()

	var stillActive bool
	_ = c.query(c.proxy.lifetime, func(ctx context.Context) {
		c.mu.Lock()
		running := c.current.Status != pb.ProtectionStatus_PROTECTION_STATUS_OFF
		curID := c.current.GetCurrentRoute().GetId()
		c.mu.Unlock()
		if running && curID == failedID {
			stillActive = true
		}
	})
	if !stillActive {
		return
	}

	// Mark the failed route penalized only after confirming it is still active on the same generation.
	nowFail := c.failover.clock()
	c.failover.mu.Lock()
	if c.failover.selectionGen != gen {
		c.failover.mu.Unlock()
		return
	}
	c.failover.recordRouteFailureLocked(failedID, nowFail)
	c.failover.mu.Unlock()

	raceStart := time.Now()
	racer := c.activeCandidateRacer()
	chosen, raceLatency, probed, found := c.raceFailoverCandidates(c.proxy.lifetime, failedID, racer, "")
	raceMS := time.Since(raceStart).Milliseconds()

	c.failover.mu.Lock()
	genValid := c.failover.selectionGen == gen
	c.failover.mu.Unlock()
	if !genValid {
		return
	}

	if !found {
		telemetry.RecordDiagnostic(telemetry.Diagnostic{
			Stage: "auto_failover", Phase: "L2_exhausted", Code: cause,
			Route: telemetry.RouteToken(failedID), Success: false,
			DurationMS: time.Since(started).Milliseconds(),
		})
		notifyExhausted := false
		c.failover.mu.Lock()
		armedL3 := false
		if c.failover.selectionGen == gen {
			c.failover.armL3RecoveryLocked(c.failover.clock())
			armedL3 = true
			if !c.failover.l3ExhaustedNotified && (c.failover.streak > 0 || probed > 0) {
				c.failover.l3ExhaustedNotified = true
				notifyExhausted = true
			}
		}
		c.failover.mu.Unlock()
		if armedL3 {
			c.signalFailoverRefresh()
		}
		if notifyExhausted {
			exhaustedOpID := autoFailoverExhaustedID + "|" + failedID + "|" + cause
			c.completeOperationWithRoutes(
				exhaustedOpID, "故障自动切换", "all_routes_unreachable",
				failedName, "", failedID, "", cause, "0",
			)
		}
		return
	}

	msVal := uint64(chosen.latencyMS)
	if raceLatency > 0 {
		msVal = uint64(max(int64(1), raceLatency.Milliseconds()))
	}
	msStr := strconv.FormatUint(msVal, 10)
	opID := "auto-failover|" + failedID + "|" + chosen.record.Config.ID + "|" + cause + "|" + msStr
	op := &routeOperation{
		label:           "故障自动切换",
		switchesRuntime: true,
		targetRouteID:   chosen.record.Config.ID,
		apply: func(ctx context.Context) error {
			defer func() {
				c.failover.mu.Lock()
				c.failover.inFlight = false
				c.failover.mu.Unlock()
			}()
			c.failover.mu.Lock()
			sameGen := c.failover.selectionGen == gen
			c.failover.mu.Unlock()
			if !sameGen {
				return nil
			}
			c.mu.Lock()
			running := c.current.Status != pb.ProtectionStatus_PROTECTION_STATUS_OFF
			curID := c.current.GetCurrentRoute().GetId()
			c.mu.Unlock()
			if !running || curID != failedID {
				return nil
			}
			switchStart := time.Now()
			err := c.selectCoreRouteWithID(ctx, opID, chosen.record)
			switchMS := time.Since(switchStart).Milliseconds()
			if err == nil || err.Error() == "route_connections_pending" {
				c.failover.mu.Lock()
				c.failover.recordSwitchLocked(chosen.record.Config.ID, c.failover.clock())
				c.failover.mu.Unlock()

				telemetry.RecordDiagnostic(telemetry.Diagnostic{
					OperationID: opID, Stage: "auto_failover", Phase: "L2_switched",
					Code:       source + ":" + cause + ":race_ms=" + strconv.FormatInt(raceMS, 10) + ":switch_ms=" + strconv.FormatInt(switchMS, 10) + ":probed=" + strconv.Itoa(probed),
					Route:      telemetry.RouteToken(chosen.record.Config.ID),
					Success:    true,
					DurationMS: time.Since(started).Milliseconds(),
				})
				c.completeOperationWithRoutes(
					opID, "故障自动切换", "",
					failedName, chosen.record.Config.Name,
					failedID, chosen.record.Config.ID, cause, msStr,
				)
			}
			return err
		},
	}
	if _, err := c.admitRouteOperation(c.proxy.lifetime, op); err != nil {
		// Another non-switch operation held the queue; defer one re-check rather than dropping silently.
		c.failover.mu.Lock()
		armed := false
		if c.failover.selectionGen == gen {
			c.failover.retryAfterBusy = true
			armed = true
		}
		c.failover.mu.Unlock()
		if armed {
			c.signalFailoverRefresh()
		}
		return
	}
	handedOff = true
}
