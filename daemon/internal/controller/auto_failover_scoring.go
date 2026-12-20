package controller

import (
	"context"
	"net/netip"
	"sort"
	"strings"
	"time"
	"unicode"

	"pax-connect/daemon/internal/config"
)

const (
	failoverRaceBatchSize = 3
	failoverRaceMaxWaves  = 2
	failoverRaceTimeout   = 2600 * time.Millisecond
	failoverEWMAAlpha     = 0.35
)

var failoverPenaltySchedule = []time.Duration{
	30 * time.Second,
	2 * time.Minute,
	5 * time.Minute,
	15 * time.Minute,
}

// CandidateRacer executes bounded in-kernel concurrent pre-flight probes across
// candidate outbound tags before committing a route switch (Make-Before-Break).
type CandidateRacer interface {
	RaceCandidates(ctx context.Context, tags []string) (config.CandidateRaceResult, error)
}

// ConfigureCandidateRacer wires the in-process core candidate racer into the controller.
func (c *Controller) ConfigureCandidateRacer(r CandidateRacer) {
	c.mu.Lock()
	c.candidateRacer = r
	c.mu.Unlock()
}

func (c *Controller) activeCandidateRacer() CandidateRacer {
	c.mu.Lock()
	r := c.candidateRacer
	core := c.coreSession
	c.mu.Unlock()
	if r != nil {
		return r
	}
	if cr, ok := core.(CandidateRacer); ok {
		return cr
	}
	return nil
}

type routeHealthMetrics struct {
	ewmaLatencyMS float64
	successCount  int
	failureCount  int
	penaltyLevel  int
	bannedUntil   time.Time
	lastSuccessAt time.Time
	lastFailureAt time.Time
}

func (s *autoFailoverState) ensureHealthLocked(routeID string) *routeHealthMetrics {
	if s.health == nil {
		s.health = map[string]*routeHealthMetrics{}
	}
	m := s.health[routeID]
	if m == nil {
		m = &routeHealthMetrics{}
		s.health[routeID] = m
	}
	return m
}

func (s *autoFailoverState) recordRouteSuccessLocked(routeID string, latency time.Duration, now time.Time) {
	if routeID == "" {
		return
	}
	m := s.ensureHealthLocked(routeID)
	m.successCount++
	m.penaltyLevel = 0
	m.bannedUntil = time.Time{}
	m.lastSuccessAt = now
	if latency > 0 {
		ms := float64(latency) / float64(time.Millisecond)
		if ms < 1 {
			ms = 1
		}
		if m.ewmaLatencyMS <= 0 {
			m.ewmaLatencyMS = ms
		} else {
			m.ewmaLatencyMS = failoverEWMAAlpha*ms + (1-failoverEWMAAlpha)*m.ewmaLatencyMS
		}
	}
	if s.failedRoutes != nil {
		delete(s.failedRoutes, routeID)
	}
}

func (s *autoFailoverState) recordRouteFailureLocked(routeID string, now time.Time) {
	if routeID == "" {
		return
	}
	m := s.ensureHealthLocked(routeID)
	m.failureCount++
	m.lastFailureAt = now
	idx := min(m.penaltyLevel, len(failoverPenaltySchedule)-1)
	m.bannedUntil = now.Add(failoverPenaltySchedule[idx])
	if m.penaltyLevel < len(failoverPenaltySchedule)-1 {
		m.penaltyLevel++
	}
	if s.failedRoutes == nil {
		s.failedRoutes = map[string]time.Time{}
	}
	s.failedRoutes[routeID] = now
}

func (s *autoFailoverState) isRouteBannedLocked(routeID string, now time.Time) bool {
	if m := s.health[routeID]; m != nil && now.Before(m.bannedUntil) {
		return true
	}
	if s.failedRoutes != nil {
		if at, ok := s.failedRoutes[routeID]; ok && now.Sub(at) < autoFailoverBanWindow {
			if m := s.health[routeID]; m == nil || m.bannedUntil.IsZero() {
				return true
			}
		}
	}
	return false
}

// routeFailureDomain clusters co-located nodes (same IPv4 /24, IPv6 /48, or
// sibling host prefix like hk-01.example.com / hk-02.example.com) so failover
// waves sample diverse datacenters/clusters before retrying the same cluster.
func routeFailureDomain(r config.RouteRecord) string {
	host := strings.ToLower(strings.TrimSpace(r.Config.Server))
	if host == "" {
		return "id:" + r.Config.ID
	}
	if addr, err := netip.ParseAddr(host); err == nil {
		if addr.Is4() {
			if p, err := addr.Prefix(24); err == nil {
				return "v4:" + p.Masked().String()
			}
		}
		if addr.Is6() {
			if p, err := addr.Prefix(48); err == nil {
				return "v6:" + p.Masked().String()
			}
		}
		return "ip:" + addr.String()
	}
	parts := strings.Split(host, ".")
	if len(parts) < 2 {
		return "host:" + host
	}
	cluster := strings.TrimRightFunc(parts[0], func(r rune) bool {
		return unicode.IsDigit(r) || r == '-' || r == '_'
	})
	if cluster == "" {
		cluster = parts[0]
	}
	return "host:" + cluster + "." + strings.Join(parts[1:], ".")
}

type failoverCandidate struct {
	record        config.RouteRecord
	runtimeTag    string
	latencyMS     uint32
	hasProbe      bool
	score         float64
	failureDomain string
}

func (c *Controller) pickFailoverCandidateLocked(failedID string, now time.Time) (failoverCandidate, bool) {
	list := c.pickFailoverCandidatesLocked(failedID, now, 1, nil)
	if len(list) == 0 {
		return failoverCandidate{}, false
	}
	return list[0], true
}

// pickFailoverCandidatesLocked ranks all eligible routes by composite EWMA/probe
// health score and selects up to maxCount candidates prioritizing distinct
// failure domains (and deprioritizing the failed route's own failure domain).
func (c *Controller) pickFailoverCandidatesLocked(failedID string, now time.Time, maxCount int, exclude map[string]bool) []failoverCandidate {
	if c.routes == nil || c.routes.loadError != nil || maxCount <= 0 {
		return nil
	}
	failedDomain := ""
	if failedID != "" {
		if rec, ok := c.routes.catalog.Find(failedID); ok {
			failedDomain = routeFailureDomain(rec)
		}
	}

	c.failover.mu.Lock()
	healthCopy := make(map[string]routeHealthMetrics, len(c.failover.health))
	for k, v := range c.failover.health {
		if v != nil {
			healthCopy[k] = *v
		}
	}
	banned := make(map[string]bool, len(c.failover.health)+len(c.failover.failedRoutes))
	for _, r := range c.routes.catalog.Routes {
		if c.failover.isRouteBannedLocked(r.Config.ID, now) {
			banned[r.Config.ID] = true
		}
	}
	c.failover.mu.Unlock()

	var pool []failoverCandidate
	for _, r := range c.routes.catalog.Routes {
		id := r.Config.ID
		if r.Hidden || r.SourceRemoved || id == failedID || exclude[id] || banned[id] {
			continue
		}
		if r.Config.TLSResolved.NeedsConfirmation {
			continue
		}
		cand := failoverCandidate{
			record:        r,
			failureDomain: routeFailureDomain(r),
		}
		if m, ok := healthCopy[id]; ok && m.ewmaLatencyMS > 0 {
			cand.latencyMS = uint32(m.ewmaLatencyMS + 0.5)
			cand.hasProbe = true
		} else if res, ok := c.routes.testResults[id]; ok && res.success {
			ms := uint32(res.duration / time.Millisecond)
			if res.measurement.Stable > 0 {
				ms = uint32(res.measurement.Stable / time.Millisecond)
			}
			if ms > 0 {
				cand.latencyMS = ms
				cand.hasProbe = true
			}
		}
		score := 2500.0
		if cand.hasProbe {
			score = float64(cand.latencyMS)
		}
		if m, ok := healthCopy[id]; ok {
			total := m.successCount + m.failureCount
			if total > 0 {
				failRate := float64(m.failureCount) / float64(total)
				score += failRate * 1000.0
			}
			if m.penaltyLevel > 0 {
				score += float64(m.penaltyLevel) * 500.0
			}
		}
		cand.score = score
		pool = append(pool, cand)
	}
	if len(pool) == 0 {
		return nil
	}

	sort.SliceStable(pool, func(i, j int) bool {
		if pool[i].hasProbe != pool[j].hasProbe {
			return pool[i].hasProbe
		}
		if pool[i].score != pool[j].score {
			return pool[i].score < pool[j].score
		}
		return pool[i].record.Config.Name < pool[j].record.Config.Name
	})

	if maxCount == 1 {
		// Preserve deterministic best-score candidate when caller only asks for 1.
		return pool[:1]
	}

	selected := make([]failoverCandidate, 0, min(maxCount, len(pool)))
	usedIdx := make([]bool, len(pool))
	usedDomain := make(map[string]bool, maxCount)

	// Pass 1: pick top candidate from each distinct failure domain outside failedDomain.
	for i, cand := range pool {
		if len(selected) >= maxCount {
			break
		}
		if failedDomain != "" && cand.failureDomain == failedDomain {
			continue
		}
		if usedDomain[cand.failureDomain] {
			continue
		}
		usedDomain[cand.failureDomain] = true
		usedIdx[i] = true
		selected = append(selected, cand)
	}
	// Pass 2: fill remaining slots with best remaining candidates (distinct domains first, then any).
	for i, cand := range pool {
		if len(selected) >= maxCount {
			break
		}
		if usedIdx[i] || usedDomain[cand.failureDomain] {
			continue
		}
		usedDomain[cand.failureDomain] = true
		usedIdx[i] = true
		selected = append(selected, cand)
	}
	for i, cand := range pool {
		if len(selected) >= maxCount {
			break
		}
		if usedIdx[i] {
			continue
		}
		usedIdx[i] = true
		selected = append(selected, cand)
	}
	return selected
}

// raceFailoverCandidates runs up to failoverRaceMaxWaves Make-Before-Break
// concurrent pre-flight races across failure-domain-diverse candidates.
// Returns the first live candidate with measured latency and total probed count.
func (c *Controller) raceFailoverCandidates(
	ctx context.Context,
	failedID string,
	racer CandidateRacer,
	includePreferredID string,
) (failoverCandidate, time.Duration, int, bool) {
	tried := map[string]bool{}
	totalProbed := 0
	for wave := 0; wave < failoverRaceMaxWaves; wave++ {
		if ctx.Err() != nil {
			return failoverCandidate{}, 0, totalProbed, false
		}
		var batch []failoverCandidate
		now := c.failover.clock()
		_ = c.query(ctx, func(qctx context.Context) {
			batch = c.pickFailoverCandidatesLocked(failedID, now, failoverRaceBatchSize, tried)
			if wave == 0 && includePreferredID != "" && includePreferredID != failedID && !tried[includePreferredID] {
				if rec, ok := c.routes.catalog.Find(includePreferredID); ok && !rec.Hidden && !rec.SourceRemoved && !rec.Config.TLSResolved.NeedsConfirmation {
					already := false
					for _, b := range batch {
						if b.record.Config.ID == includePreferredID {
							already = true
							break
						}
					}
					if !already {
						pref := failoverCandidate{record: rec, failureDomain: routeFailureDomain(rec)}
						if len(batch) >= failoverRaceBatchSize {
							batch = append([]failoverCandidate{pref}, batch[:failoverRaceBatchSize-1]...)
						} else {
							batch = append([]failoverCandidate{pref}, batch...)
						}
					}
				}
			}
			for i := range batch {
				if resolved, err := c.resolvedRecord(qctx, batch[i].record); err == nil && !resolved.Config.TLSResolved.NeedsConfirmation {
					batch[i].runtimeTag = config.RuntimeTag(resolved.Config)
				} else {
					batch[i].runtimeTag = config.RuntimeTag(batch[i].record.Config)
				}
			}
		})
		if len(batch) == 0 {
			return failoverCandidate{}, 0, totalProbed, false
		}
		for _, cand := range batch {
			tried[cand.record.Config.ID] = true
		}
		if racer == nil {
			cand := batch[0]
			return cand, time.Duration(cand.latencyMS) * time.Millisecond, 0, true
		}

		tags := make([]string, 0, len(batch))
		byTag := make(map[string]failoverCandidate, len(batch))
		for _, cand := range batch {
			tag := cand.runtimeTag
			if tag == "" {
				tag = config.RuntimeTag(cand.record.Config)
			}
			tags = append(tags, tag)
			byTag[tag] = cand
		}
		if len(tags) == 0 {
			continue
		}

		raceCtx, cancel := context.WithTimeout(ctx, failoverRaceTimeout)
		res, _ := racer.RaceCandidates(raceCtx, tags)
		cancel()
		totalProbed += res.Probed

		nowAfter := c.failover.clock()
		c.failover.mu.Lock()
		for _, ftag := range res.FailedTags {
			if fc, ok := byTag[ftag]; ok {
				c.failover.recordRouteFailureLocked(fc.record.Config.ID, nowAfter)
			}
		}
		if res.WinningTag != "" {
			if win, ok := byTag[res.WinningTag]; ok {
				c.failover.recordRouteSuccessLocked(win.record.Config.ID, res.Latency, nowAfter)
				c.failover.mu.Unlock()
				if res.Latency > 0 {
					win.latencyMS = uint32(max(int64(1), res.Latency.Milliseconds()))
					win.hasProbe = true
				}
				return win, res.Latency, totalProbed, true
			}
		}
		c.failover.mu.Unlock()
	}
	return failoverCandidate{}, 0, totalProbed, false
}
