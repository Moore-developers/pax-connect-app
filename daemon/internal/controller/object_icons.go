package controller

import (
	"context"
	"errors"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
	"google.golang.org/protobuf/types/known/timestamppb"
	pb "pax-connect/daemon/gen/proto/paxv1"
	"pax-connect/daemon/internal/config"
	"pax-connect/daemon/internal/historystore"
	"pax-connect/daemon/internal/siteicon"
	"time"
)

// ConfigureObjectIcons wires the private cache and route-aware anonymous fetch boundary.
func (c *Controller) ConfigureObjectIcons(store *siteicon.Store) { c.icons = store }

// StartHistoryIconWarmer proactively warms Top 500 historical domains into site_icons.atlas
// so opening any history/traffic/logs view renders icons in sub-millisecond time via mmap.
func (c *Controller) StartHistoryIconWarmer(ctx context.Context) {
	if c.icons == nil {
		return
	}
	select {
	case <-ctx.Done():
		return
	case <-time.After(800 * time.Millisecond):
	}
	c.warmHistoryIconsPass(ctx)

	ticker := time.NewTicker(2 * time.Minute)
	defer ticker.Stop()
	lastRun := time.Now()
	for {
		select {
		case <-ctx.Done():
			return
		case <-c.logsChanged:
			// Event-driven: newly accessed domains trigger low-priority warming (5s debounce).
			if time.Since(lastRun) < 5*time.Second {
				continue
			}
			lastRun = time.Now()
			c.warmHistoryIconsPass(ctx)
		case <-ticker.C:
			lastRun = time.Now()
			c.warmHistoryIconsPass(ctx)
		}
	}
}

func (c *Controller) warmHistoryIconsPass(ctx context.Context) {
	if c.icons == nil || c.logs == nil || c.logs.logs == nil {
		return
	}
	logsDB, ok := c.logs.logs.(*historystore.Logs)
	if !ok || logsDB == nil {
		return
	}
	c.mu.Lock()
	gen := c.current.GetHistory().GetLogDeletionGeneration()
	c.mu.Unlock()

	queryCtx, cancel := context.WithTimeout(ctx, 2*time.Second)
	rows, err := logsDB.Reader().QueryContext(queryCtx, `
		SELECT o.name
		FROM col_objects o
		LEFT JOIN col_members m ON m.object_id = o.id
		WHERE o.dimension = 'domain' AND o.name != ''
		GROUP BY o.id
		ORDER BY COUNT(m.flow_key) DESC
		LIMIT 500
	`)
	if err != nil {
		cancel()
		return
	}
	seen := make(map[string]struct{}, 128)
	var uncached []string
	for rows.Next() {
		var domain string
		if rows.Scan(&domain) != nil || domain == "" {
			continue
		}
		canonical, err := siteicon.CanonicalHost(domain)
		if err != nil {
			continue
		}
		if _, dup := seen[canonical]; dup {
			continue
		}
		seen[canonical] = struct{}{}
		if !c.icons.IsCached(canonical, gen) {
			uncached = append(uncached, canonical)
		}
	}
	_ = rows.Close()
	cancel()

	// Warm in bounded waves of 6 so interactive UI requests always have plenty of slots.
	const waveSize = 6
	for i := 0; i < len(uncached); i += waveSize {
		if ctx.Err() != nil {
			return
		}
		c.mu.Lock()
		currentGen := c.current.GetHistory().GetLogDeletionGeneration()
		c.mu.Unlock()
		if currentGen != gen {
			return
		}
		end := min(i+waveSize, len(uncached))
		waveCtx, waveCancel := context.WithTimeout(ctx, 6*time.Second)
		_, _ = c.icons.GetBatch(waveCtx, uncached[i:end], true, gen)
		waveCancel()
	}
}

// QueryObjectIcon checks the cache; only an explicit fetch intent performs network work.
func (c *Controller) QueryObjectIcon(ctx context.Context, q *pb.ObjectIconRequest) (*pb.ObjectIconResult, error) {
	if c.icons == nil || c.history == nil {
		return nil, status.Error(codes.Unimplemented, "icon_unavailable")
	}
	c.mu.Lock()
	generation := c.current.GetHistory().GetLogDeletionGeneration()
	c.mu.Unlock()
	if generation != q.LogDeletionGeneration {
		return nil, status.Error(codes.FailedPrecondition, "icon_generation_expired")
	}
	host, err := siteicon.CanonicalHost(q.Host)
	if err != nil {
		return nil, status.Error(codes.InvalidArgument, "icon_target_disallowed")
	}
	value, err := c.icons.Get(ctx, host, q.Fetch, generation)
	if err != nil {
		if errors.Is(err, context.Canceled) {
			return nil, status.Error(codes.Canceled, "icon_cancelled")
		}
		if errors.Is(err, siteicon.ErrBusy) {
			return nil, status.Error(codes.ResourceExhausted, "icon_busy")
		}
		return nil, status.Error(codes.Unavailable, "icon_unavailable")
	}
	c.mu.Lock()
	current := c.current.GetHistory().GetLogDeletionGeneration()
	c.mu.Unlock()
	if generation != current {
		return nil, status.Error(codes.FailedPrecondition, "icon_generation_expired")
	}
	out := &pb.ObjectIconResult{Host: host, Png: value.PNG, State: value.State, Reason: value.Reason, LogDeletionGeneration: generation}
	if !value.Expires.IsZero() {
		out.ExpiresAt = timestamppb.New(value.Expires)
	}
	return out, nil
}

// BatchQueryObjectIcons resolves up to 64 hosts in one RPC pass; cached hits return immediately
// without waiting on origin network slots, and misses with fetch=true run concurrently.
func (c *Controller) BatchQueryObjectIcons(ctx context.Context, q *pb.BatchObjectIconRequest) (*pb.BatchObjectIconResult, error) {
	if c.icons == nil || c.history == nil {
		return nil, status.Error(codes.Unimplemented, "icon_unavailable")
	}
	c.mu.Lock()
	generation := c.current.GetHistory().GetLogDeletionGeneration()
	c.mu.Unlock()
	if generation != q.LogDeletionGeneration {
		return nil, status.Error(codes.FailedPrecondition, "icon_generation_expired")
	}
	canonicalHosts := make([]string, 0, len(q.Hosts))
	for _, raw := range q.Hosts {
		if ch, err := siteicon.CanonicalHost(raw); err == nil {
			canonicalHosts = append(canonicalHosts, ch)
		}
	}
	items, err := c.icons.GetBatch(ctx, canonicalHosts, q.Fetch, generation)
	if err != nil {
		if errors.Is(err, context.Canceled) {
			return nil, status.Error(codes.Canceled, "icon_cancelled")
		}
		if errors.Is(err, siteicon.ErrExpired) {
			return nil, status.Error(codes.FailedPrecondition, "icon_generation_expired")
		}
		return nil, status.Error(codes.Unavailable, "icon_unavailable")
	}
	c.mu.Lock()
	current := c.current.GetHistory().GetLogDeletionGeneration()
	c.mu.Unlock()
	if generation != current {
		return nil, status.Error(codes.FailedPrecondition, "icon_generation_expired")
	}
	out := make([]*pb.ObjectIconResult, 0, len(items))
	for _, it := range items {
		row := &pb.ObjectIconResult{
			Host:                  it.Host,
			Png:                   it.Result.PNG,
			State:                 it.Result.State,
			Reason:                it.Result.Reason,
			LogDeletionGeneration: generation,
		}
		if !it.Result.Expires.IsZero() {
			row.ExpiresAt = timestamppb.New(it.Result.Expires)
		}
		out = append(out, row)
	}
	return &pb.BatchObjectIconResult{Items: out}, nil
}

// IconProxyAddress returns the running pax-core loopback mixed-port proxy URL when protection
// is active so icon fetches reuse the live route + split rules without spawning temporary kernels.
// Returns "" in direct/OFF mode.
func (c *Controller) IconProxyAddress() string {
	c.mu.Lock()
	state := c.current.GetStatus()
	c.mu.Unlock()
	if state == pb.ProtectionStatus_PROTECTION_STATUS_PROTECTED || state == pb.ProtectionStatus_PROTECTION_STATUS_DEGRADED {
		return "http://127.0.0.1:17890"
	}
	return ""
}

// IconRoute freezes the active outbound config. Direct mode uses the standard physical path;
// transitional state is refused rather than silently falling back to a different route.
func (c *Controller) IconRoute(ctx context.Context) (*config.RouteConfig, error) {
	if c.proxy == nil {
		return nil, nil
	}
	var route *config.RouteConfig
	var failure error
	err := c.query(ctx, func(context.Context) {
		c.mu.Lock()
		state := c.current.GetStatus()
		current := c.current.GetCurrentRoute()
		c.mu.Unlock()
		if state == pb.ProtectionStatus_PROTECTION_STATUS_OFF {
			return
		}
		if state != pb.ProtectionStatus_PROTECTION_STATUS_PROTECTED && state != pb.ProtectionStatus_PROTECTION_STATUS_DEGRADED {
			failure = errors.New("icon_route_unavailable")
			return
		}
		if current == nil || c.routes == nil {
			failure = errors.New("icon_route_unavailable")
			return
		}
		record, ok := c.routes.catalog.Find(current.Id)
		if !ok {
			failure = errors.New("icon_route_unavailable")
			return
		}
		resolved, e := c.resolvedRecord(ctx, record)
		if e != nil {
			failure = e
			return
		}
		p := resolved.Config
		if p.Security == "tls" && c.tls != nil {
			view, e := c.tls.Resolve(ctx, p)
			if e != nil || view.NeedsConfirmation || view.UserOverride || view.Mode == config.TLSSkip {
				failure = errors.New("icon_tls_unavailable")
				return
			}
			p.TLSResolved = view
		}
		route = &p
	})
	if err != nil {
		return nil, err
	}
	return route, failure
}
