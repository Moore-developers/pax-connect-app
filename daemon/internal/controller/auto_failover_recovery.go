package controller

import (
	"context"
	"fmt"
	"strconv"
	"time"

	pb "pax-connect/daemon/gen/proto/paxv1"
	"pax-connect/daemon/internal/config"
	"pax-connect/daemon/internal/telemetry"
)

const (
	primaryReturnMinStay             = 2 * time.Minute
	primaryReturnConfirmGap          = 15 * time.Second
	primaryReturnActiveTrafficWindow = 60 * time.Second
	primaryReturnLatencyRatio        = 1.5
	primaryReturnLatencySlackMS      = 100.0
)

var l3BackoffSchedule = []time.Duration{
	15 * time.Second,
	30 * time.Second,
	60 * time.Second,
	120 * time.Second,
}

var primaryReturnSchedule = []time.Duration{
	2 * time.Minute,
	5 * time.Minute,
	10 * time.Minute,
}

func (s *autoFailoverState) armL3RecoveryLocked(now time.Time) {
	s.l3Active = true
	delay := l3BackoffSchedule[min(s.l3Step, len(l3BackoffSchedule)-1)]
	s.l3NextProbeAt = now.Add(delay)
}

func (s *autoFailoverState) advanceL3BackoffLocked(now time.Time) {
	if s.l3Step < len(l3BackoffSchedule)-1 {
		s.l3Step++
	}
	delay := l3BackoffSchedule[min(s.l3Step, len(l3BackoffSchedule)-1)]
	s.l3NextProbeAt = now.Add(delay)
}

// autoFailoverHasBackgroundWork reports whether the proxyLoop refresh timer
// needs to stay armed for failover work. In steady-state healthy operation on
// the primary route this returns false so pax-engine stays at 0 timers / <=0.1% CPU.
func (c *Controller) autoFailoverHasBackgroundWork() bool {
	return c.nextAutoFailoverDelay() > 0
}

func (c *Controller) nextAutoFailoverDelay() time.Duration {
	if c == nil || c.proxy == nil || !c.proxy.desired.Load() || c.proxy.sleeping {
		return 0
	}
	now := c.failover.clock()
	windowVisible := c.hasVisibleWindow()
	c.failover.mu.Lock()
	defer c.failover.mu.Unlock()
	if c.failover.retryAfterBusy {
		return 200 * time.Millisecond
	}
	if c.failover.l3Active {
		if c.failover.l3NextProbeAt.IsZero() || !now.Before(c.failover.l3NextProbeAt) {
			return 50 * time.Millisecond
		}
		return c.failover.l3NextProbeAt.Sub(now)
	}
	if c.failover.preferredRouteVerified &&
		c.failover.preferredRouteID != "" &&
		c.failover.routeID != c.failover.preferredRouteID &&
		!c.failover.onBackupSince.IsZero() &&
		c.failover.primaryProbeStep < len(primaryReturnSchedule) {
		activeTraffic := windowVisible || (!c.failover.lastProxyActivityAt.IsZero() && now.Sub(c.failover.lastProxyActivityAt) <= primaryReturnActiveTrafficWindow)
		if !activeTraffic {
			return 0
		}
		target := c.failover.primaryNextProbeAt
		minStayAt := c.failover.onBackupSince.Add(primaryReturnMinStay)
		if target.Before(minStayAt) {
			target = minStayAt
		}
		if !now.Before(target) {
			return 50 * time.Millisecond
		}
		return target.Sub(now)
	}
	return 0
}

// autoFailoverOnNetworkReturn clears previous-network route bans and immediately
// triggers T=0ms L3 revival when the physical network comes back or changes.
func (c *Controller) signalFailoverRefresh() {
	if c == nil || c.proxy == nil || c.proxy.failoverSignal == nil {
		return
	}
	select {
	case c.proxy.failoverSignal <- struct{}{}:
	default:
	}
}

func (c *Controller) autoFailoverOnNetworkReturn() {
	if c == nil {
		return
	}
	now := c.failover.clock()
	wakeL3 := false
	c.failover.mu.Lock()
	c.failover.failedRoutes = nil
	for _, m := range c.failover.health {
		if m != nil {
			m.penaltyLevel = 0
			m.bannedUntil = time.Time{}
		}
	}
	if c.failover.l3Active {
		c.failover.l3Step = 0
		c.failover.l3NextProbeAt = now
		wakeL3 = true
	}
	c.failover.mu.Unlock()
	if wakeL3 {
		c.signalFailoverRefresh()
	}
}

// tickAutoFailover runs on the single proxyLoop owner goroutine only when
// autoFailoverHasBackgroundWork() is true. Handles busy-deferred retries, L3
// exponential backoff revival, and conservative active-traffic sticky primary return.
func (c *Controller) tickAutoFailover() {
	p := c.proxy
	if p == nil || !p.desired.Load() || p.sleeping || !p.running.valid() {
		return
	}
	if c.hasExternalTUN() {
		return
	}
	if p.reconcile != nil && p.reconcile.captiveBypass {
		return
	}
	if c.physical != nil {
		if sample, _ := c.physical.localSnapshot(); !sample.valid {
			return
		}
	}

	now := c.failover.clock()
	windowVisible := c.hasVisibleWindow()

	var runBusyRetry bool
	var runL3 bool
	var runPrimary bool
	var preferredID string
	var gen uint64

	c.mu.Lock()
	pendingOp := c.current.PendingOperationId
	curRouteID := c.current.GetCurrentRoute().GetId()
	c.mu.Unlock()

	c.failover.mu.Lock()
	if c.failover.retryAfterBusy && pendingOp == "" && !c.failover.inFlight {
		c.failover.retryAfterBusy = false
		runBusyRetry = true
	} else if c.failover.l3Active && !c.failover.inFlight && !now.Before(c.failover.l3NextProbeAt) {
		c.failover.inFlight = true
		gen = c.failover.selectionGen
		preferredID = c.failover.preferredRouteID
		runL3 = true
	} else if !c.failover.l3Active &&
		!c.failover.inFlight &&
		c.failover.preferredRouteVerified &&
		c.failover.preferredRouteID != "" &&
		curRouteID != "" &&
		curRouteID != c.failover.preferredRouteID &&
		!c.failover.onBackupSince.IsZero() &&
		now.Sub(c.failover.onBackupSince) >= primaryReturnMinStay &&
		c.failover.primaryProbeStep < len(primaryReturnSchedule) &&
		!now.Before(c.failover.primaryNextProbeAt) {
		activeTraffic := windowVisible || (!c.failover.lastProxyActivityAt.IsZero() && now.Sub(c.failover.lastProxyActivityAt) <= primaryReturnActiveTrafficWindow)
		if activeTraffic {
			c.failover.inFlight = true
			gen = c.failover.selectionGen
			preferredID = c.failover.preferredRouteID
			runPrimary = true
		}
	}
	c.failover.mu.Unlock()

	switch {
	case runBusyRetry:
		if p.pathCheck == nil {
			c.beginPathCheck("", "passive_quorum", false, time.Time{})
		}
	case runL3:
		go c.executeL3Revival(gen, preferredID)
	case runPrimary:
		go c.executePrimaryReturnProbe(gen, preferredID, curRouteID)
	}
}

func (c *Controller) executeL3Revival(gen uint64, preferredID string) {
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
	racer := c.activeCandidateRacer()
	if racer == nil {
		c.failover.mu.Lock()
		if c.failover.selectionGen == gen && c.failover.l3Active {
			c.failover.advanceL3BackoffLocked(c.failover.clock())
		}
		c.failover.mu.Unlock()
		return
	}

	// Temporarily lift expired/previous bans so previously dead routes can revive during L3 probing.
	c.failover.mu.Lock()
	if c.failover.selectionGen != gen || !c.failover.l3Active {
		c.failover.mu.Unlock()
		return
	}
	c.failover.failedRoutes = nil
	for _, m := range c.failover.health {
		if m != nil {
			m.bannedUntil = time.Time{}
		}
	}
	c.failover.mu.Unlock()

	chosen, raceLatency, probed, found := c.raceFailoverCandidates(c.proxy.lifetime, "", racer, preferredID)
	now := c.failover.clock()

	c.failover.mu.Lock()
	stillValid := c.failover.selectionGen == gen && c.failover.l3Active
	if !found {
		if stillValid {
			c.failover.advanceL3BackoffLocked(now)
		}
		c.failover.mu.Unlock()
		telemetry.RecordDiagnostic(telemetry.Diagnostic{
			Stage: "auto_failover", Phase: "L3_probe_failed",
			Code:       "probed=" + strconv.Itoa(probed),
			Success:    false,
			DurationMS: time.Since(started).Milliseconds(),
		})
		return
	}
	c.failover.mu.Unlock()
	if !stillValid {
		return
	}

	var curID, curName string
	_ = c.query(c.proxy.lifetime, func(context.Context) {
		c.mu.Lock()
		curID = c.current.GetCurrentRoute().GetId()
		curName = c.current.GetCurrentRoute().GetName()
		c.mu.Unlock()
	})

	// If the currently selected route itself revived, simply trigger path verification to clear L3!
	if curID == chosen.record.Config.ID {
		c.autoFailoverPassedWithLatency(curID, raceLatency)
		c.triggerPassivePathVerify("l3_revived")
		telemetry.RecordDiagnostic(telemetry.Diagnostic{
			Stage: "auto_failover", Phase: "L3_same_route_revived",
			Route:      telemetry.RouteToken(curID),
			Success:    true,
			DurationMS: time.Since(started).Milliseconds(),
		})
		return
	}

	msStr := strconv.FormatInt(max(int64(1), raceLatency.Milliseconds()), 10)
	opID := "auto-failover|" + curID + "|" + chosen.record.Config.ID + "|l3_revival|" + msStr
	op := &routeOperation{
		label:           "故障自动恢复",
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
			if !sameGen || !c.proxy.desired.Load() {
				return nil
			}
			err := c.selectCoreRouteWithID(ctx, opID, chosen.record)
			if err == nil || err.Error() == "route_connections_pending" {
				c.failover.mu.Lock()
				c.failover.recordSwitchLocked(chosen.record.Config.ID, c.failover.clock())
				c.failover.mu.Unlock()
				telemetry.RecordDiagnostic(telemetry.Diagnostic{
					OperationID: opID, Stage: "auto_failover", Phase: "L3_revived",
					Route:      telemetry.RouteToken(chosen.record.Config.ID),
					Success:    true,
					DurationMS: time.Since(started).Milliseconds(),
				})
				c.completeOperationWithRoutes(
					opID, "故障自动恢复", "",
					curName, chosen.record.Config.Name,
					curID, chosen.record.Config.ID, "l3_revival", msStr,
				)
			}
			return err
		},
	}
	if _, err := c.admitRouteOperation(c.proxy.lifetime, op); err != nil {
		return
	}
	handedOff = true
}

func (c *Controller) executePrimaryReturnProbe(gen uint64, preferredID, backupID string) {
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
	racer := c.activeCandidateRacer()
	if racer == nil {
		return
	}

	var prefRec config.RouteRecord
	var prefTag string
	var backupName string
	var okPref bool
	_ = c.query(c.proxy.lifetime, func(qctx context.Context) {
		if c.routes != nil && c.routes.loadError == nil {
			rec, ok := c.routes.catalog.Find(preferredID)
			if ok && !rec.Hidden && !rec.SourceRemoved {
				if resolved, err := c.resolvedRecord(qctx, rec); err == nil && !resolved.Config.TLSResolved.NeedsConfirmation {
					prefRec = rec
					prefTag = config.RuntimeTag(resolved.Config)
					okPref = true
				}
			}
		}
		c.mu.Lock()
		backupName = c.current.GetCurrentRoute().GetName()
		c.mu.Unlock()
	})
	if !okPref || prefTag == "" {
		c.failover.mu.Lock()
		if c.failover.selectionGen == gen {
			c.failover.preferredRouteVerified = false
			c.failover.onBackupSince = time.Time{}
		}
		c.failover.mu.Unlock()
		return
	}

	tag := prefTag
	probeCtx, cancel := context.WithTimeout(c.proxy.lifetime, failoverRaceTimeout)
	res, err := racer.RaceCandidates(probeCtx, []string{tag})
	cancel()

	now := c.failover.clock()
	c.failover.mu.Lock()
	if c.failover.selectionGen != gen || c.failover.preferredRouteID != preferredID {
		c.failover.mu.Unlock()
		return
	}
	if err != nil || res.WinningTag != tag {
		c.failover.primaryConsecutivePasses = 0
		c.failover.primaryProbeStep++
		if c.failover.primaryProbeStep < len(primaryReturnSchedule) {
			c.failover.primaryNextProbeAt = now.Add(primaryReturnSchedule[c.failover.primaryProbeStep])
		}
		c.failover.mu.Unlock()
		return
	}

	c.failover.recordRouteSuccessLocked(preferredID, res.Latency, now)
	c.failover.primaryConsecutivePasses++
	if c.failover.primaryConsecutivePasses < 2 {
		// Require 2 consecutive healthy passes spaced 15s apart to prevent ping-pong.
		c.failover.primaryNextProbeAt = now.Add(primaryReturnConfirmGap)
		c.failover.mu.Unlock()
		return
	}

	// Latency guard: only switch back if primary latency is competitive with current backup.
	primaryMS := float64(max(int64(1), res.Latency.Milliseconds()))
	if bm := c.failover.health[backupID]; bm != nil && bm.ewmaLatencyMS > 0 {
		limit := max(bm.ewmaLatencyMS*primaryReturnLatencyRatio, bm.ewmaLatencyMS+primaryReturnLatencySlackMS)
		if primaryMS > limit {
			c.failover.primaryConsecutivePasses = 0
			c.failover.primaryProbeStep++
			if c.failover.primaryProbeStep < len(primaryReturnSchedule) {
				c.failover.primaryNextProbeAt = now.Add(primaryReturnSchedule[c.failover.primaryProbeStep])
			}
			c.failover.mu.Unlock()
			return
		}
	}
	c.failover.mu.Unlock()

	msStr := strconv.FormatInt(max(int64(1), res.Latency.Milliseconds()), 10)
	opID := "auto-failover|" + backupID + "|" + preferredID + "|primary_recovered|" + msStr
	op := &routeOperation{
		label:           "主线路自动回切",
		switchesRuntime: true,
		targetRouteID:   preferredID,
		apply: func(ctx context.Context) error {
			defer func() {
				c.failover.mu.Lock()
				c.failover.inFlight = false
				c.failover.mu.Unlock()
			}()
			c.failover.mu.Lock()
			sameGen := c.failover.selectionGen == gen
			c.failover.mu.Unlock()
			if !sameGen || !c.proxy.desired.Load() {
				return nil
			}
			c.mu.Lock()
			running := c.current.Status != pb.ProtectionStatus_PROTECTION_STATUS_OFF
			curID := c.current.GetCurrentRoute().GetId()
			c.mu.Unlock()
			if !running || curID != backupID {
				return nil
			}
			err := c.selectCoreRouteWithID(ctx, opID, prefRec)
			if err == nil || err.Error() == "route_connections_pending" {
				c.failover.mu.Lock()
				c.failover.routeID = preferredID
				c.failover.consecutiveFailures = 0
				c.failover.streak = 0
				c.failover.onBackupSince = time.Time{}
				c.failover.primaryProbeStep = 0
				c.failover.primaryConsecutivePasses = 0
				c.failover.primaryNextProbeAt = time.Time{}
				c.failover.mu.Unlock()
				telemetry.RecordDiagnostic(telemetry.Diagnostic{
					OperationID: opID, Stage: "auto_failover", Phase: "primary_return",
					Route:   telemetry.RouteToken(preferredID),
					Success: true,
				})
				c.completeOperationWithRoutes(
					opID, "主线路自动回切", "",
					backupName, prefRec.Config.Name,
					backupID, preferredID, "primary_recovered", msStr,
				)
				c.enqueueHistoryEvent(config.HistoryEvent{
					ID: fmt.Sprintf("failover:primary-return:%d", time.Now().UnixNano()), At: time.Now(),
					Kind: "route_recovered", Title: "主线路已恢复，已自动切回 " + prefRec.Config.Name, Source: "Pax", Level: "info",
					System: &config.SystemEvent{
						Type: "runtime.primary_return", Name: "主线路自动回切",
						Category: config.EventCategory{Key: "runtime", Name: "网络与后台", Symbol: "arrow.triangle.2.circlepath"},
						Result:   "completed",
					},
				})
			}
			return err
		},
	}
	if _, err := c.admitRouteOperation(c.proxy.lifetime, op); err != nil {
		return
	}
	handedOff = true
}
