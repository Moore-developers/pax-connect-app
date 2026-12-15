package controller

import (
	"context"
	"time"

	paxv1 "pax-connect/daemon/gen/proto/paxv1"
	"pax-connect/daemon/internal/config"
)

const (
	subAutoRefreshPoll          = 15 * time.Minute
	subAutoRefreshBootDelay     = 4 * time.Second
	subAutoRefreshDefaultPeriod = 24 * time.Hour
	subAutoRefreshRetryCooldown = 1 * time.Hour
)

func applySubscriptionQuota(cat *config.Catalog, id string, quota *config.SubscriptionQuota, intervalHours uint32) {
	if cat == nil || (quota == nil && intervalHours == 0) {
		return
	}
	for i := range cat.Subscriptions {
		if cat.Subscriptions[i].ID == id {
			if quota != nil {
				copied := *quota
				cat.Subscriptions[i].Quota = &copied
			}
			if intervalHours > 0 {
				cat.Subscriptions[i].UpdateIntervalHours = intervalHours
			}
			return
		}
	}
}

func subscriptionNeedsAutoRefresh(sub config.SubscriptionRecord, now time.Time) bool {
	if sub.URL == "" {
		return false
	}
	period := subAutoRefreshDefaultPeriod
	if sub.UpdateIntervalHours > 0 {
		period = time.Duration(sub.UpdateIntervalHours) * time.Hour
	}
	if sub.LastAttempt == nil || sub.LastAttempt.At.IsZero() {
		return true
	}
	age := now.Sub(sub.LastAttempt.At)
	if sub.LastAttempt.Error != "" {
		return age >= subAutoRefreshRetryCooldown
	}
	if (sub.Quota == nil || !sub.Quota.Known) && age >= subAutoRefreshRetryCooldown {
		return true
	}
	return age >= period
}

// StartSubscriptionAutoRefresh silently refreshes stale subscriptions in the background using each
// subscription's profile-update-interval (or 24h default) and preserves existing routes on failure.
func (c *Controller) StartSubscriptionAutoRefresh(ctx context.Context) {
	timer := time.NewTimer(subAutoRefreshBootDelay)
	defer timer.Stop()
	select {
	case <-ctx.Done():
		return
	case <-timer.C:
	}

	c.runDueSubscriptionRefreshes(ctx)
	ticker := time.NewTicker(subAutoRefreshPoll)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			c.runDueSubscriptionRefreshes(ctx)
		}
	}
}

func (c *Controller) runDueSubscriptionRefreshes(ctx context.Context) {
	if c.subs == nil {
		return
	}
	now := c.now()
	var due []config.SubscriptionRecord
	if err := c.query(ctx, func(context.Context) {
		if c.routes == nil {
			return
		}
		for _, sub := range c.routes.catalog.Subscriptions {
			if subscriptionNeedsAutoRefresh(sub, now) {
				due = append(due, sub)
			}
		}
	}); err != nil {
		return
	}
	for _, sub := range due {
		if ctx.Err() != nil {
			return
		}
		c.subs.mu.Lock()
		busy := c.subs.active[sub.ID] != ""
		c.subs.mu.Unlock()
		if busy {
			continue
		}
		_, _ = c.RefreshSubscription(ctx, &paxv1.RefreshSubscriptionRequest{
			SubscriptionId: sub.ID,
			RouteId:        sub.LastRouteID,
		})
	}
}
