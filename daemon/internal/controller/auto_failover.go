package controller

import (
	"context"
	"sort"
	"strconv"
	"sync"
	"time"

	pb "pax-connect/daemon/gen/proto/paxv1"
	"pax-connect/daemon/internal/config"
)

const (
	autoFailoverThreshold   = 2
	autoFailoverCooldown    = 60 * time.Second
	autoFailoverMaxStreak   = 3
	autoFailoverBanWindow   = 5 * time.Minute
	autoFailoverWakeGrace   = 15 * time.Second
	autoFailoverOpPrefix    = "auto-failover-"
	autoFailoverExhaustedID = "auto-failover-exhausted"
)

type autoFailoverState struct {
	mu                  sync.Mutex
	routeID             string
	consecutiveFailures int
	lastSwitchAt        time.Time
	streak              int
	inFlight            bool
	failedRoutes        map[string]time.Time
	lastWakeAt          time.Time
	now                 func() time.Time
}

func (s *autoFailoverState) clock() time.Time {
	if s.now != nil {
		return s.now()
	}
	return time.Now()
}

func isFailoverIgnoredCause(cause string) bool {
	switch cause {
	case "tls_confirmation_required", "captive_portal", "physical_network_wait", "network_recovering", "sleeping":
		return true
	default:
		return false
	}
}

// autoFailoverPassed resets consecutive failure counts when the current route succeeds.
func (c *Controller) autoFailoverPassed(routeID string) {
	if routeID == "" {
		return
	}
	c.failover.mu.Lock()
	defer c.failover.mu.Unlock()
	if c.failover.routeID == routeID || c.failover.routeID == "" {
		c.failover.routeID = routeID
		c.failover.consecutiveFailures = 0
		c.failover.streak = 0
	}
	if c.failover.failedRoutes != nil {
		delete(c.failover.failedRoutes, routeID)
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

// autoFailoverUserSelected resets failover counters when the user manually picks a route.
func (c *Controller) autoFailoverUserSelected(routeID string) {
	c.failover.mu.Lock()
	defer c.failover.mu.Unlock()
	c.failover.routeID = routeID
	c.failover.consecutiveFailures = 0
	c.failover.streak = 0
	c.failover.lastSwitchAt = time.Time{}
	c.failover.failedRoutes = nil
}

// autoFailoverObserveFailure records a verified health failure on the active route and
// triggers a silent hot-switch to the best healthy physical candidate when guardrails pass.
func (c *Controller) autoFailoverObserveFailure(routeID, routeName, cause, source string) {
	if routeID == "" || isFailoverIgnoredCause(cause) {
		return
	}
	if c.proxy == nil || c.routes == nil || !c.proxy.desired.Load() || c.proxy.sleeping {
		return
	}
	now := c.failover.clock()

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
	if c.failover.consecutiveFailures < autoFailoverThreshold {
		c.failover.mu.Unlock()
		return
	}
	if !c.failover.lastSwitchAt.IsZero() && now.Sub(c.failover.lastSwitchAt) < autoFailoverCooldown {
		c.failover.mu.Unlock()
		return
	}
	if c.failover.streak >= autoFailoverMaxStreak {
		c.failover.mu.Unlock()
		return
	}
	c.failover.inFlight = true
	if c.failover.failedRoutes == nil {
		c.failover.failedRoutes = map[string]time.Time{}
	}
	c.failover.failedRoutes[routeID] = now
	c.failover.mu.Unlock()

	go c.executeAutoFailover(routeID, routeName, cause, source)
}

type failoverCandidate struct {
	record    config.RouteRecord
	latencyMS uint32
	hasProbe  bool
}

func (c *Controller) pickFailoverCandidateLocked(failedID string, now time.Time) (failoverCandidate, bool) {
	if c.routes == nil || c.routes.loadError != nil {
		return failoverCandidate{}, false
	}
	c.failover.mu.Lock()
	banned := make(map[string]time.Time, len(c.failover.failedRoutes))
	for k, v := range c.failover.failedRoutes {
		if now.Sub(v) < autoFailoverBanWindow {
			banned[k] = v
		}
	}
	c.failover.mu.Unlock()

	var list []failoverCandidate
	for _, r := range c.routes.catalog.Routes {
		if r.Hidden || r.SourceRemoved || r.Config.ID == failedID {
			continue
		}
		if _, isBanned := banned[r.Config.ID]; isBanned {
			continue
		}
		if r.Config.TLSResolved.NeedsConfirmation {
			continue
		}
		cand := failoverCandidate{record: r}
		if res, ok := c.routes.testResults[r.Config.ID]; ok && res.success {
			ms := uint32(res.duration / time.Millisecond)
			if res.measurement.Stable > 0 {
				ms = uint32(res.measurement.Stable / time.Millisecond)
			}
			if ms > 0 {
				cand.latencyMS = ms
				cand.hasProbe = true
			}
		}
		list = append(list, cand)
	}
	if len(list) == 0 {
		return failoverCandidate{}, false
	}
	sort.SliceStable(list, func(i, j int) bool {
		if list[i].hasProbe != list[j].hasProbe {
			return list[i].hasProbe
		}
		if list[i].hasProbe && list[i].latencyMS != list[j].latencyMS {
			return list[i].latencyMS < list[j].latencyMS
		}
		return list[i].record.Config.Name < list[j].record.Config.Name
	})
	return list[0], true
}

func (c *Controller) executeAutoFailover(failedID, failedName, cause, source string) {
	handedOff := false
	defer func() {
		if !handedOff {
			c.failover.mu.Lock()
			c.failover.inFlight = false
			c.failover.mu.Unlock()
		}
	}()

	if c.proxy == nil || c.proxy.lifetime.Err() != nil {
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

	var chosen failoverCandidate
	var found bool
	var stillActive bool
	now := c.failover.clock()
	_ = c.query(c.proxy.lifetime, func(ctx context.Context) {
		c.mu.Lock()
		running := c.current.Status != pb.ProtectionStatus_PROTECTION_STATUS_OFF
		curID := c.current.GetCurrentRoute().GetId()
		c.mu.Unlock()
		if !running || curID != failedID {
			return
		}
		stillActive = true
		chosen, found = c.pickFailoverCandidateLocked(failedID, now)
	})
	if !stillActive {
		return
	}
	if !found {
		c.failover.mu.Lock()
		exhausted := c.failover.streak > 0
		c.failover.mu.Unlock()
		if exhausted {
			exhaustedOpID := autoFailoverExhaustedID + "|" + failedID + "|" + cause
			c.completeOperationWithRoutes(
				exhaustedOpID, "故障自动切换", "all_routes_unreachable",
				failedName, "", failedID, "", cause, "0",
			)
		}
		return
	}

	msStr := strconv.FormatUint(uint64(chosen.latencyMS), 10)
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
			c.mu.Lock()
			running := c.current.Status != pb.ProtectionStatus_PROTECTION_STATUS_OFF
			curID := c.current.GetCurrentRoute().GetId()
			c.mu.Unlock()
			if !running || curID != failedID {
				return nil
			}
			err := c.selectCoreRouteWithID(ctx, opID, chosen.record)
			if err == nil || err.Error() == "route_connections_pending" {
				c.failover.mu.Lock()
				c.failover.routeID = chosen.record.Config.ID
				c.failover.consecutiveFailures = 0
				c.failover.lastSwitchAt = c.failover.clock()
				c.failover.streak++
				c.failover.mu.Unlock()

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
		return
	}
	handedOff = true
}
