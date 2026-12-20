package cadence

import "time"

// The table of business intervals. Callers adopt these names instead of local literals.
const (
	HistoryIngest         = 5 * time.Second        // observation journal poll
	HistoryIngestVisible  = 1 * time.Second        // faster observation poll while dashboard/traffic is visible
	HistoryLogsFallback   = 60 * time.Second       // log maintenance safety net; ingest wakes it on new rows
	HistoryTraffic        = 60 * time.Second       // traffic aggregation while hidden
	HistoryTrafficVisible  = 1 * time.Second        // minimum gap between foreground incremental traffic commits
	HistoryPublish         = 150 * time.Millisecond // coalesced history change publish spacing
	HistoryPublishFallback = 60 * time.Second       // idle fallback for calendar day rollover & storage sample
	TrafficAlerts        = 30 * time.Second // independent of App page visibility
	RouteAutoLatency        = 30 * time.Second // automatic latency probe round
	RouteAutoLatencyVisible = 10 * time.Second // faster RTT probe while dashboard is visible
	RouteAutoLatencyWarmup  = 1500 * time.Millisecond // rapid 2-point burst on newly switched route
	RoutingAutomatic     = 1 * time.Minute  // automatic routing re-evaluation
	PhysicalEgress       = 60 * time.Second // physical egress fallback re-check
	AIUsageVisible = 3 * time.Second  // AI usage refresh while the window is visible
	AIUsageHidden  = 2 * time.Minute  // AI usage refresh while hidden
	AIUsagePublish       = 1 * time.Second  // coalesced AI usage state push
	ProxyRefresh         = 1 * time.Second  // proxy status refresh, only while a test/download/egress check is in flight
)

// RouteAutoLatencyFor returns the automatic RTT probe interval for dashboard visibility.
func RouteAutoLatencyFor(visible bool) time.Duration {
	if visible {
		return RouteAutoLatencyVisible
	}
	return RouteAutoLatency
}

// AIUsage returns the AI usage refresh interval for the current window visibility.
func AIUsage(visible bool) time.Duration {
	if visible {
		return AIUsageVisible
	}
	return AIUsageHidden
}
