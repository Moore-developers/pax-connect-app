package controller

import (
	"context"
	"time"

	"google.golang.org/protobuf/types/known/timestamppb"
	pb "pax-connect/daemon/gen/proto/paxv1"
	"pax-connect/daemon/internal/config"
	"pax-connect/daemon/internal/measurement"
)

const (
	maxGeoEnrichWorkers = 8
	geoAttemptCooldown  = 5 * time.Minute
)

// RouteChecker runs Stage 1 latency and optional Stage 2 dual-stack trace probing on one outbound.
type RouteChecker interface {
	CheckRoute(ctx context.Context, p config.RouteConfig, runExitTrace bool, report func(config.RouteMeasurement)) (config.RouteMeasurement, error)
}

// RouteGeoEnricher resolves full geo metadata for a known exit IP in Stage 3.
type RouteGeoEnricher interface {
	EnrichExitIP(ctx context.Context, p config.RouteConfig, ip string) (*config.ExitLocation, error)
}

type stage2ExitResult struct {
	ip          string
	ipv4Support string
	ipv6Support string
	location    *config.ExitLocation
	profile     config.RouteConfig
}

type geoWaiter struct {
	routeID        string
	configRevision uint64
	opID           string
}

type geoEnrichJob struct {
	ip      string
	profile config.RouteConfig
	network string
	waiters []geoWaiter
	cancel  context.CancelFunc
}

func (o *testOwner) cancelGeoWaitersLocked(opID string) {
	if len(o.pendingGeo) == 0 {
		return
	}
	for ip, job := range o.pendingGeo {
		kept := job.waiters[:0]
		for _, w := range job.waiters {
			if w.opID == opID || o.parents[w.opID] == opID {
				continue
			}
			kept = append(kept, w)
		}
		if len(kept) == 0 {
			if job.cancel != nil {
				job.cancel()
			}
			delete(o.pendingGeo, ip)
		} else {
			job.waiters = kept
		}
	}
}

func (c *Controller) hasFreshDualStack(routeID string, configRevision uint64) bool {
	if c.routes == nil || configRevision == 0 {
		return false
	}
	res := c.routes.exitResults[routeID]
	return res != nil && res.Success && res.TestedConfigRevision == configRevision &&
		res.Ip != "" && res.Ipv4Support != "" && res.Ipv6Support != ""
}

func isCompleteExitGeo(loc *config.ExitLocation) bool {
	return loc != nil && (loc.Country != "" || loc.CountryCode != "") && loc.Region != "" && loc.City != ""
}

func mergeExitGeoFields(dst *config.ExitLocation, src *config.ExitLocation) {
	if dst == nil || src == nil {
		return
	}
	if src.Country != "" {
		dst.Country = src.Country
	}
	if src.CountryCode != "" {
		dst.CountryCode = src.CountryCode
	}
	if src.Region != "" {
		dst.Region = src.Region
	}
	if src.City != "" {
		dst.City = src.City
	}
	if src.ISP != "" {
		dst.ISP = src.ISP
	}
	if src.ASN != "" {
		dst.ASN = src.ASN
	}
	if src.GeoSource != "" {
		dst.GeoSource = src.GeoSource
	}
	if !src.GeoAt.IsZero() {
		dst.GeoAt = src.GeoAt
	}
}

func (c *Controller) commitStage2Exit(ctx context.Context, owner *testOwner, opID, routeID string, result routeTestResult, forceRefresh bool) {
	s2 := result.stage2
	if !result.success || s2 == nil || (s2.ip == "" && s2.ipv4Support == "" && s2.ipv6Support == "") {
		return
	}
	previous := c.routes.exitResults[routeID]
	prevV6 := ""
	if previous != nil && previous.Success && (previous.TestedConfigRevision == 0 || previous.TestedConfigRevision == result.configRevision) {
		prevV6 = previous.Ipv6Support
	}
	exitAt := result.exitAt
	if exitAt.IsZero() {
		exitAt = time.Now()
	}
	var loc *config.ExitLocation
	if s2.location != nil {
		copied := *s2.location
		loc = &copied
	} else if s2.ip != "" {
		loc = &config.ExitLocation{IP: s2.ip, Source: "cloudflare", At: exitAt}
	}
	if loc != nil {
		if loc.IP == "" {
			loc.IP = s2.ip
		}
		if loc.At.IsZero() {
			loc.At = exitAt
		}
		loc.ConfigRevision = result.configRevision
		loc.Network = result.network
		if !forceRefresh && !isCompleteExitGeo(loc) && previous != nil && previous.Success && previous.Ip == s2.ip && previous.Location != nil {
			if prevLoc := exitLocationValue(previous.Location); isCompleteExitGeo(prevLoc) {
				mergeExitGeoFields(loc, prevLoc)
			}
		}
		if !isCompleteExitGeo(loc) && c.exits != nil && s2.ip != "" {
			if cached, ok := c.exits.CachedGeo(s2.ip); ok {
				mergeExitGeoFields(loc, &config.ExitLocation{
					Country: cached.Country, CountryCode: cached.CountryCode,
					Region: cached.Region, City: cached.City,
					ISP: cached.ISP, ASN: cached.ASN,
					GeoSource: cached.GeoSource, GeoAt: cached.GeoAt,
				})
			}
		}
	}
	summary := &pb.RouteExitSummary{
		At:                   timestamppb.New(exitAt),
		Success:              true,
		TestedConfigRevision: result.configRevision,
		Ip:                   s2.ip,
		Ipv4Support:          s2.ipv4Support,
		Ipv6Support:          s2.ipv6Support,
		Location:             exitLocationProto(loc),
	}
	c.routes.exitResults[routeID] = summary
	c.appendHistory(ctx, config.HistorySample{
		RouteID: routeID, Metric: "exit", Network: result.network,
		At: exitAt, ConfigRevision: result.configRevision,
		Success: true, ExitIP: s2.ip, ExitLocation: loc,
	})
	if prevV6 != summary.Ipv6Support && c.routing != nil && enabledFixedRouteIDs(c.routing.library)[routeID] {
		c.refreshActiveFixedRouteDNS(ctx)
	}
	if s2.ip != "" && !isCompleteExitGeo(loc) && owner != nil {
		c.enqueueGeoEnrich(owner, opID, routeID, result.configRevision, s2.ip, s2.profile, result.network, forceRefresh)
	}
}

func (c *Controller) enqueueGeoEnrich(owner *testOwner, opID, routeID string, configRevision uint64, ip string, profile config.RouteConfig, network string, forceRefresh bool) {
	if owner == nil || owner.geoQueue == nil || ip == "" {
		return
	}
	owner.mu.Lock()
	defer owner.mu.Unlock()
	if owner.closed {
		return
	}
	if existing := owner.pendingGeo[ip]; existing != nil {
		for _, w := range existing.waiters {
			if w.routeID == routeID {
				return
			}
		}
		existing.waiters = append(existing.waiters, geoWaiter{routeID: routeID, configRevision: configRevision, opID: opID})
		return
	}
	if !forceRefresh && owner.recentGeo != nil {
		if until, ok := owner.recentGeo[ip]; ok && time.Now().Before(until) {
			return
		}
	}
	if owner.recentGeo == nil {
		owner.recentGeo = map[string]time.Time{}
	}
	if len(owner.recentGeo) >= 512 {
		now := time.Now()
		for k, until := range owner.recentGeo {
			if !now.Before(until) {
				delete(owner.recentGeo, k)
			}
		}
	}
	owner.recentGeo[ip] = time.Now().Add(geoAttemptCooldown)
	job := &geoEnrichJob{
		ip:      ip,
		profile: profile,
		network: network,
		waiters: []geoWaiter{{routeID: routeID, configRevision: configRevision, opID: opID}},
	}
	owner.pendingGeo[ip] = job
	select {
	case owner.geoQueue <- ip:
	default:
		delete(owner.pendingGeo, ip)
	}
}

func (c *Controller) geoEnrichWorker(owner *testOwner, enricher RouteGeoEnricher) {
	defer owner.workers.Done()
	for {
		select {
		case <-owner.lifetime.Done():
			return
		case ip := <-owner.geoQueue:
			owner.mu.Lock()
			job := owner.pendingGeo[ip]
			if job == nil || owner.closed {
				delete(owner.pendingGeo, ip)
				owner.mu.Unlock()
				continue
			}
			jobCtx, cancel := context.WithTimeout(owner.lifetime, measurement.ExitTimeout)
			job.cancel = cancel
			profile := job.profile
			network := job.network
			owner.mu.Unlock()

			loc, err := enricher.EnrichExitIP(jobCtx, profile, ip)
			cancel()

			owner.mu.Lock()
			finished := owner.pendingGeo[ip]
			var waiters []geoWaiter
			if finished == job {
				waiters = append([]geoWaiter(nil), job.waiters...)
				delete(owner.pendingGeo, ip)
			}
			owner.mu.Unlock()

			if err != nil || loc == nil || len(waiters) == 0 ||
				(loc.Region == "" && loc.City == "" && loc.ISP == "" && loc.ASN == "" && loc.Country == "") {
				continue
			}
			_ = c.query(owner.lifetime, func(ctx context.Context) {
				updated := false
				for _, w := range waiters {
					record, ok := c.routes.catalog.Find(w.routeID)
					if !ok || record.Hidden {
						continue
					}
					resolved, rErr := c.resolvedRecord(ctx, record)
					if rErr != nil || connectionVersion(resolved, resolved.Config.TLSResolved) != w.configRevision {
						continue
					}
					existing := c.routes.exitResults[w.routeID]
					if existing == nil || !existing.Success || existing.TestedConfigRevision != w.configRevision || existing.Ip != ip {
						continue
					}
					merged := exitLocationValue(existing.Location)
					if merged == nil {
						merged = &config.ExitLocation{IP: ip, Source: "cloudflare", At: existing.At.AsTime(), ConfigRevision: w.configRevision, Network: network}
					}
					mergeExitGeoFields(merged, loc)
					existing.Location = exitLocationProto(merged)
					updated = true
				}
				if updated {
					c.persistMeasurements(ctx)
					c.publishCatalog(ctx)
				}
			})
		}
	}
}
