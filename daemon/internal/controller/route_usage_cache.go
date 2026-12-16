package controller

import (
	"sync"
	"time"

	"google.golang.org/protobuf/proto"
	"google.golang.org/protobuf/types/known/timestamppb"
	pb "pax-connect/daemon/gen/proto/paxv1"
	"pax-connect/daemon/internal/historystore"
)

const routeUsageCacheMaxEntries = 16

type routeUsageCacheKey struct {
	routeID            string
	window             string
	dayKey             string
	hourBucket5m       int64
	trafficRevision    uint64
	trafficDeletionGen uint64
	clearGen           uint64
	liveMark           historystore.Cursor
	liveKnown          bool
	alertRevision      uint64
	proofPtr           *coverageSpan
}

type routeUsageCacheEntry struct {
	key  routeUsageCacheKey
	resp *pb.RouteUsageResponse
	at   time.Time
}

// routeUsageCache is a bounded L0 CQRS cache for QueryRouteUsage (overview + recently inspected routes).
// Every input revision (traffic, deletion, clear, live tail, alert settings, coverage proof) is part of the key.
type routeUsageCache struct {
	mu      sync.Mutex
	entries []routeUsageCacheEntry
}

func (c *Controller) routeUsageKey(q *pb.RouteHistoryRequest, at time.Time, proof *coverageSpan) (routeUsageCacheKey, bool) {
	if q == nil || q.From != nil || q.Until != nil || q.Cursor != "" {
		return routeUsageCacheKey{}, false
	}
	switch q.Window {
	case "today", "week", "month", "hour":
	default:
		return routeUsageCacheKey{}, false
	}
	meta := c.publishedTrafficMeta()
	liveMark, liveKnown := c.currentLiveStamp()
	var alertRev uint64
	if c.trafficAlerts != nil {
		c.trafficAlerts.mu.Lock()
		alertRev = c.trafficAlerts.settings.Revision
		c.trafficAlerts.mu.Unlock()
	}
	return routeUsageCacheKey{
		routeID:            q.RouteId,
		window:             q.Window,
		dayKey:             cubeDayKey(at),
		hourBucket5m:       at.Truncate(trafficBucket5m).Unix(),
		trafficRevision:    meta.TrafficRevision,
		trafficDeletionGen: meta.TrafficDeletionGeneration,
		clearGen:           meta.ClearGeneration,
		liveMark:           liveMark,
		liveKnown:          liveKnown,
		alertRevision:      alertRev,
		proofPtr:           proof,
	}, true
}

func (rc *routeUsageCache) get(key routeUsageCacheKey, now time.Time) *pb.RouteUsageResponse {
	rc.mu.Lock()
	defer rc.mu.Unlock()
	for i := range rc.entries {
		if rc.entries[i].key == key {
			// Cap live-window cache reuse at 3s so live sampled_at / active flows stay fresh.
			if key.liveKnown && now.Sub(rc.entries[i].at) > 3*time.Second {
				return nil
			}
			entry := rc.entries[i]
			if i > 0 {
				copy(rc.entries[1:i+1], rc.entries[0:i])
				rc.entries[0] = entry
			}
			cloned := proto.Clone(entry.resp).(*pb.RouteUsageResponse)
			cloned.SampledAt = timestamppb.New(now)
			return cloned
		}
	}
	return nil
}

func (rc *routeUsageCache) put(key routeUsageCacheKey, resp *pb.RouteUsageResponse, now time.Time) {
	cloned := proto.Clone(resp).(*pb.RouteUsageResponse)
	rc.mu.Lock()
	defer rc.mu.Unlock()
	for i := range rc.entries {
		if rc.entries[i].key.routeID == key.routeID && rc.entries[i].key.window == key.window {
			rc.entries[i] = routeUsageCacheEntry{key: key, resp: cloned, at: now}
			if i > 0 {
				entry := rc.entries[i]
				copy(rc.entries[1:i+1], rc.entries[0:i])
				rc.entries[0] = entry
			}
			return
		}
	}
	if len(rc.entries) >= routeUsageCacheMaxEntries {
		rc.entries = rc.entries[:routeUsageCacheMaxEntries-1]
	}
	rc.entries = append([]routeUsageCacheEntry{{key: key, resp: cloned, at: now}}, rc.entries...)
}
