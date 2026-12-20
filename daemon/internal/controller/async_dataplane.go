package controller

import (
	"context"
	"sync"
)

// asyncDataPlane coordinates Stage-1 background initialization of heavy data-plane stores
// (logs.db, traffic.db, site icons, ai_usage.db) so Stage-0 control-plane gRPC can serve
// Hello/Watch/proxy commands immediately on daemon startup without losing capabilities or
// failing early data-plane RPCs.
type asyncDataPlane struct {
	logsReady    chan struct{}
	trafficReady chan struct{}
	iconsReady   chan struct{}
	aiUsageReady chan struct{}

	logsOnce    sync.Once
	trafficOnce sync.Once
	iconsOnce   sync.Once
	aiUsageOnce sync.Once

	announceLogs    bool
	announceTraffic bool
	announceIcons   bool
	announceAIUsage bool
}

// PrepareAsyncDataPlane announces the data-plane subsystems that main() will initialize
// concurrently after the gRPC listener begins serving. Must be called before server.Serve.
func (c *Controller) PrepareAsyncDataPlane(logs, traffic, icons, aiUsage bool) {
	p := &asyncDataPlane{
		logsReady:       make(chan struct{}),
		trafficReady:    make(chan struct{}),
		iconsReady:      make(chan struct{}),
		aiUsageReady:    make(chan struct{}),
		announceLogs:    logs,
		announceTraffic: traffic,
		announceIcons:   icons,
		announceAIUsage: aiUsage,
	}
	if !logs {
		p.logsOnce.Do(func() { close(p.logsReady) })
	}
	if !traffic {
		p.trafficOnce.Do(func() { close(p.trafficReady) })
	}
	if !icons {
		p.iconsOnce.Do(func() { close(p.iconsReady) })
	}
	if !aiUsage {
		p.aiUsageOnce.Do(func() { close(p.aiUsageReady) })
	}
	c.mu.Lock()
	c.asyncPlane = p
	c.mu.Unlock()
}

// CompleteAsyncLogs unblocks any RPC waiting for logs.db initialization.
func (c *Controller) CompleteAsyncLogs() {
	if p := c.asyncPlane; p != nil {
		p.logsOnce.Do(func() { close(p.logsReady) })
	}
}

// CompleteAsyncTraffic unblocks any RPC waiting for traffic.db initialization.
func (c *Controller) CompleteAsyncTraffic() {
	if p := c.asyncPlane; p != nil {
		p.trafficOnce.Do(func() { close(p.trafficReady) })
	}
}

// CompleteAsyncIcons unblocks any RPC waiting for siteicon store initialization.
func (c *Controller) CompleteAsyncIcons() {
	if p := c.asyncPlane; p != nil {
		p.iconsOnce.Do(func() { close(p.iconsReady) })
	}
}

// CompleteAsyncAIUsage unblocks any caller waiting for ai_usage.db initialization.
func (c *Controller) CompleteAsyncAIUsage() {
	if p := c.asyncPlane; p != nil {
		p.aiUsageOnce.Do(func() { close(p.aiUsageReady) })
	}
}

func waitReadyChan(ctx context.Context, ch <-chan struct{}) error {
	if ch == nil {
		return nil
	}
	select {
	case <-ch:
		return nil
	case <-ctx.Done():
		return ctx.Err()
	}
}

func (c *Controller) waitLogsReady(ctx context.Context) error {
	if p := c.asyncPlane; p != nil {
		return waitReadyChan(ctx, p.logsReady)
	}
	return nil
}

func (c *Controller) waitTrafficReady(ctx context.Context) error {
	if p := c.asyncPlane; p != nil {
		return waitReadyChan(ctx, p.trafficReady)
	}
	return nil
}

func (c *Controller) waitIconsReady(ctx context.Context) error {
	if p := c.asyncPlane; p != nil {
		return waitReadyChan(ctx, p.iconsReady)
	}
	return nil
}
