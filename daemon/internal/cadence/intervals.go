package cadence

import "time"

// The table of business intervals. Callers adopt these names instead of local literals.
const (
	HistoryIngest        = 5 * time.Second  // observation journal poll
	HistoryLogsFallback  = 60 * time.Second // log maintenance safety net; ingest wakes it on new rows
	HistoryTraffic       = 60 * time.Second // traffic aggregation
	HistoryPublish       = 150 * time.Millisecond // coalesced history change publish
	TrafficAlerts        = 30 * time.Second // independent of App page visibility
	RouteAutoLatency     = 30 * time.Second // automatic latency probe round
	RoutingAutomatic     = 1 * time.Minute  // automatic routing re-evaluation
	PhysicalEgress       = 60 * time.Second // physical egress fallback re-check
	AIUsageVisible       = 3 * time.Second  // AI usage refresh while the window is visible
	AIUsageMonitorActive = 5 * time.Second  // AI usage refresh while background monitor sees recent activity
	AIUsageMonitorWarm   = 20 * time.Second // AI usage refresh while background monitor is briefly idle
	AIUsageHidden        = 2 * time.Minute  // AI usage refresh while hidden
	AIUsagePublish       = 1 * time.Second  // coalesced AI usage state push
	ProxyRefresh         = 1 * time.Second  // proxy status refresh, only while a test/download/egress check is in flight
)

// AIUsage returns the AI usage refresh interval for the current window visibility.
func AIUsage(visible bool) time.Duration {
	if visible {
		return AIUsageVisible
	}
	return AIUsageHidden
}

// AIUsageWithActivity returns the adaptive refresh interval for foreground pages and
// background session context monitoring.
func AIUsageWithActivity(foreground, monitoring bool, sinceLastActivity time.Duration) time.Duration {
	if foreground {
		return AIUsageVisible
	}
	if !monitoring {
		return AIUsageHidden
	}
	if sinceLastActivity >= 0 && sinceLastActivity <= 5*time.Minute {
		return AIUsageMonitorActive
	}
	if sinceLastActivity > 5*time.Minute && sinceLastActivity <= 15*time.Minute {
		return AIUsageMonitorWarm
	}
	return AIUsageHidden
}
