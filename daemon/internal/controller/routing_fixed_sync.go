package controller

import (
	"context"
	"errors"
	"strings"

	pb "pax-connect/daemon/gen/proto/paxv1"
	"pax-connect/daemon/internal/config"
	"pax-connect/daemon/internal/singbox"
	"pax-connect/daemon/internal/telemetry"
)

type routeAdmissionChecker interface {
	HasCatalogRoute(string) bool
	HasLoadedRoute(string) bool
}

type routingUpdater interface {
	UpdateRouting(context.Context, config.RoutingLibrary, []config.RoutingApplication, map[string]string) error
}

func (c *Controller) saveCatalog(ctx context.Context, next config.Catalog) error {
	for _, r := range c.routes.catalog.Routes {
		if _, exists := next.Find(r.Config.ID); !exists && c.routingReferences(r.Config.ID) {
			return errors.New("route_referenced")
		}
	}

	next.PruneGroupMembers()
	if c.routes.loadError != nil {
		return c.routes.loadError
	}
	if err := c.routes.store.Save(ctx, next); err != nil {
		return err
	}
	c.routes.catalog = next
	c.publishCatalog(ctx)
	c.syncActiveFixedRoutes(ctx)
	return nil
}

func (c *Controller) sessionIPv4Only() bool {
	if family, ok := c.coreSession.(interface{ MatchesAddressFamily(bool) bool }); ok {
		return family.MatchesAddressFamily(true)
	}
	return false
}

// precheckNewFixedRoutingDestinations validates newly assigned, changed, or
// newly enabled fixed routes before saving or reloading the core so invalid
// nodes fail without disrupting the active TUN.
func (c *Controller) precheckNewFixedRoutingDestinations(ctx context.Context, old, next config.RoutingLibrary, tags map[string]string, active bool) error {
	if !active {
		return nil
	}
	destinations := newEnabledFixedDestinations(old, next)
	if len(destinations) == 0 {
		return nil
	}
	checker, hasChecker := c.coreSession.(routeAdmissionChecker)
	ipv4Only := c.sessionIPv4Only()
	for _, dest := range destinations {
		tag := tags[dest]
		if tag == "" {
			return errors.New("routing_route_unavailable")
		}
		if hasChecker && checker.HasLoadedRoute(tag) {
			continue
		}
		if hasChecker && checker.HasCatalogRoute(tag) {
			return errors.New("routing_route_unavailable")
		}
		if c.routes == nil {
			continue
		}
		routeID := strings.TrimPrefix(dest, "route:")
		rec, ok := c.routes.catalog.Find(routeID)
		if !ok {
			continue
		}
		resolved, err := c.resolvedRecord(ctx, rec)
		if err != nil || resolved.Config.TLSResolved.NeedsConfirmation {
			return errors.New("routing_route_unavailable")
		}
		if singbox.ValidateCatalogRoute(ctx, resolved.Config, ipv4Only) != nil {
			return errors.New("routing_route_unavailable")
		}
	}
	return nil
}

// restoreRoutingRuntime restores the previous routing table. If an intervening
// applyCore removed a DNS server unique to old, fall back to a full reload of
// old so rollback does not strand the daemon in routing_recovery_required.
func (c *Controller) restoreRoutingRuntime(ctx context.Context, runtime routingUpdater, old config.RoutingLibrary, apps []config.RoutingApplication, tags map[string]string) error {
	old.RouteNames = c.routingRouteNames()
	err := runtime.UpdateRouting(ctx, old, apps, tags)
	if err != nil && err.Error() == "routing_refresh_required" && c.proxy != nil && c.proxy.running.valid() {
		runningProfile, resolveErr := c.resolveRunningProfileForReload(ctx)
		if resolveErr != nil {
			return resolveErr
		}
		if applyErr := c.applyCore(ctx, runningProfile); applyErr != nil {
			return applyErr
		}
		c.bindCurrentPath(runningProfile)
		return nil
	}
	return err
}

// syncActiveFixedRoutes reloads the core only when an enabled fixed routing
// rule references a route whose current buildable RuntimeTag is missing from
// the running core (e.g., edited node, subscription refresh, or TLS change).
func (c *Controller) syncActiveFixedRoutes(ctx context.Context) {
	if c.routing == nil || c.routes == nil || c.proxy == nil || !c.proxy.running.valid() {
		return
	}
	c.mu.Lock()
	active := c.current.Status != pb.ProtectionStatus_PROTECTION_STATUS_OFF
	c.mu.Unlock()
	if !active {
		return
	}
	checker, ok := c.coreSession.(routeAdmissionChecker)
	if !ok {
		return
	}
	fixedIDs := enabledFixedRouteIDs(c.routing.library)
	if len(fixedIDs) == 0 {
		return
	}
	ipv4Only := c.sessionIPv4Only()
	needsSync := false
	for id := range fixedIDs {
		rec, found := c.routes.catalog.Find(id)
		if !found || rec.Hidden {
			continue
		}
		resolved, err := c.resolvedRecord(ctx, rec)
		if err != nil || resolved.Config.TLSResolved.NeedsConfirmation {
			continue
		}
		tag := config.RuntimeTag(resolved.Config)
		if checker.HasLoadedRoute(tag) {
			continue
		}
		if singbox.ValidateCatalogRoute(ctx, resolved.Config, ipv4Only) != nil {
			continue
		}
		needsSync = true
		break
	}
	if !needsSync {
		return
	}
	runningProfile, err := c.resolveRunningProfileForReload(ctx)
	if err == nil {
		err = c.applyCore(ctx, runningProfile)
	}
	if err == nil {
		c.bindCurrentPath(runningProfile)
		c.cancelCurrentPath("routing_changed")
		c.proxy.runtimeEpoch++
		telemetry.RecordDiagnostic(telemetry.Diagnostic{Stage: "fixed_route_sync", Code: "ok", Success: true})
		return
	}
	telemetry.RecordDiagnostic(telemetry.Diagnostic{Stage: "fixed_route_sync", Code: catalogErrorCode(err), Success: false})
}

func enabledFixedRouteIDs(l config.RoutingLibrary) map[string]bool {
	out := map[string]bool{}
	for _, p := range l.Packages {
		if !p.Enabled {
			continue
		}
		if strings.HasPrefix(p.Destination, "route:") {
			out[strings.TrimPrefix(p.Destination, "route:")] = true
		}
		if p.Kind == "priority" {
			for _, r := range p.Rules {
				if r.Enabled && strings.HasPrefix(r.Destination, "route:") {
					out[strings.TrimPrefix(r.Destination, "route:")] = true
				}
			}
		}
	}
	return out
}
