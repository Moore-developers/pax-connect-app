package controller

import (
	"testing"
	"time"

	"pax-connect/daemon/internal/config"
)

func TestSubscriptionNeedsAutoRefresh(t *testing.T) {
	t.Parallel()
	now := time.Date(2026, 12, 15, 12, 0, 0, 0, time.UTC)

	// Fresh subscription never attempted -> due.
	if !subscriptionNeedsAutoRefresh(config.SubscriptionRecord{ID: "s1", URL: "https://example.test/sub"}, now) {
		t.Fatal("expected never-attempted subscription to be due")
	}

	// Succeeded 2h ago with 12h interval and known quota -> not due.
	sub := config.SubscriptionRecord{
		ID:                  "s1",
		URL:                 "https://example.test/sub",
		UpdateIntervalHours: 12,
		Quota:               &config.SubscriptionQuota{Known: true, TotalBytes: 100},
		LastAttempt:         &config.SubscriptionAttempt{At: now.Add(-2 * time.Hour)},
	}
	if subscriptionNeedsAutoRefresh(sub, now) {
		t.Fatal("expected recently refreshed subscription not to be due")
	}

	// Missing quota (e.g. upgraded from older version) and last refresh >= 1h ago -> due for backfill.
	legacy := sub
	legacy.Quota = nil
	if !subscriptionNeedsAutoRefresh(legacy, now) {
		t.Fatal("expected legacy subscription missing quota to backfill automatically")
	}

	// Succeeded 13h ago with 12h interval -> due.
	sub.LastAttempt.At = now.Add(-13 * time.Hour)
	if !subscriptionNeedsAutoRefresh(sub, now) {
		t.Fatal("expected subscription past profile-update-interval to be due")
	}

	// Failed 20m ago -> respect 1h cooldown (not due).
	sub.LastAttempt = &config.SubscriptionAttempt{At: now.Add(-20 * time.Minute), Error: "fetch_timeout"}
	if subscriptionNeedsAutoRefresh(sub, now) {
		t.Fatal("expected failed subscription within 1h cooldown not to be due")
	}

	// Failed 70m ago -> cooldown expired (due).
	sub.LastAttempt.At = now.Add(-70 * time.Minute)
	if !subscriptionNeedsAutoRefresh(sub, now) {
		t.Fatal("expected failed subscription after 1h cooldown to be due")
	}
}
