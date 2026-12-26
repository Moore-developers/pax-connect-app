package controller

import (
	"context"
	"errors"
	"time"

	"google.golang.org/protobuf/proto"
	pb "pax-connect/daemon/gen/proto/paxv1"
	"pax-connect/daemon/internal/config"
	"pax-connect/daemon/internal/telemetry"
)

type catalogCore interface {
	ApplyCatalog(context.Context, []config.RouteConfig, config.RouteConfig) error
	SwitchRoute(context.Context, config.RouteConfig) (bool, error)
}

func (c *Controller) coreProfiles(ctx context.Context) []config.RouteConfig {
	profiles := []config.RouteConfig{}
	if c.routes == nil {
		return profiles
	}
	policyFn, err := c.catalogTLSPolicyResolver(ctx)
	if err != nil {
		return profiles
	}
	for _, record := range c.routes.catalog.Routes {
		if record.Hidden {
			continue
		}
		resolved, err := c.resolveRecordPolicy(ctx, record, policyFn)
		if err != nil || resolved.Config.TLSResolved.NeedsConfirmation {
			continue
		}
		p := resolved.Config
		c.rememberHistoryRoute(p)
		profiles = append(profiles, p)
	}
	return profiles
}
func (c *Controller) applyCore(ctx context.Context, p config.RouteConfig) error {
	var familyErr error
	p, familyErr = c.freezeRouteFamily(ctx, p)
	if familyErr != nil {
		return familyErr
	}
	if c.privacy != nil {
		if c.privacy.failure != nil {
			return errors.New("network_privacy_unavailable")
		}
		p.NetworkPrivacy = c.privacy.value
	}
	if c.routing != nil {
		if c.routing.loadError != nil {
			return c.routing.loadError
		}
		l := c.routing.library.Clone()
		l.WebRTC = p.NetworkPrivacy.WebRTC
		l.DNSMode = p.NetworkPrivacy.DNSMode
		l.RouteNames = c.routingRouteNames()
		l.IPv4OnlyRoutes = c.ipv4OnlyRouteDestinations(ctx)
		l.ProxyIPv4Only = c.isRouteIPv4Only(ctx, p.ID)
		p.Routing = &l
		p.RoutingApplications = c.routing.apps
		if len(p.RoutingApplications) == 0 && libraryHasEnabledApplicationRule(l) {
			p.RoutingApplications = c.resolveRoutingAppsForCore(ctx)
			c.routing.apps = p.RoutingApplications
		}
	}
	var applyErr error
	if core, ok := c.coreSession.(catalogCore); ok {
		profiles := c.coreProfiles(ctx)
		c.rememberHistoryRoute(p)
		applyErr = core.ApplyCatalog(ctx, profiles, p)
	} else {
		c.rememberHistoryRoute(p)
		applyErr = c.coreSession.Apply(ctx, p)
	}
	if applyErr == nil && c.privacy != nil && c.privacy.failure == nil {
		c.mu.Lock()
		c.current.ActivePrivacy = privacyProto(p.NetworkPrivacy)
		c.mu.Unlock()
	}
	return applyErr
}

func hasPublishedRouteLocked(routes []*pb.NodeProfile, id string) bool {
	for _, r := range routes {
		if r.GetId() == id {
			return true
		}
	}
	return false
}

func (c *Controller) selectCoreRouteWithID(ctx context.Context, operation string, record config.RouteRecord) (failure error) {
	started := time.Now()
	c.beginConnectionAttempt(operation, record.Config)
	coreAttempted := false
	defer func() {
		code, params := catalogFailure(failure)
		if coreAttempted {
			c.connectionStep("core", started, diagnosticCause(code, params))
		}
		code, _ = catalogFailure(failure)
		if code == "" {
			code = "ok"
		}
		telemetry.RecordDiagnostic(telemetry.Diagnostic{OperationID: operation, Stage: "route_select", Code: code, Route: telemetry.RouteToken(record.Config.ID), Success: failure == nil, DurationMS: time.Since(started).Milliseconds()})
	}()
	core, ok := c.coreSession.(catalogCore)
	if !ok {
		c.connectionStep("core", started, "runtime_switch_unavailable")
		return errors.New("runtime_switch_unavailable")
	}
	resolved, err := c.resolvedRecord(ctx, record)
	if err != nil {
		code, params := catalogFailure(err)
		c.connectionStep("configuration", started, diagnosticCause(code, params))
		return err
	}
	p, err := c.freezeRouteFamily(ctx, resolved.Config)
	if err != nil {
		return err
	}
	c.lastConnectionAttempt.TargetRevision = p.ResolvedConfigRevision
	c.connectionStep("configuration", started, "")
	if p.TLSResolved.NeedsConfirmation {
		c.connectionStep("configuration", started, "tls_confirmation_required")
		return config.ErrTLSConfirmation
	}
	if err := ctx.Err(); err != nil {
		return err
	}
	sameFamily := true
	if family, ok := c.coreSession.(interface{ MatchesAddressFamily(bool) bool }); ok {
		sameFamily = family.MatchesAddressFamily(p.IPv4Only)
	}
	if sameFamily && c.proxy.running.valid() && c.proxy.running.tag == config.RuntimeTag(p) && c.proxy.running.revision == p.ResolvedConfigRevision {
		if observer, ok := c.coreSession.(coreObserver); ok {
			observe, cancel := context.WithTimeout(ctx, time.Second)
			actual, observeErr := observer.ObserveCore(observe)
			cancel()
			if observeErr != nil || actual.Status != "STARTED" || actual.SelectedTag != c.proxy.running.tag || c.proxy.running.session != "" && actual.RuntimeSession != c.proxy.running.session {
				return errors.New("runtime_binding_unconfirmed")
			}
			return nil
		}
	}
	c.cancelCurrentPath("new_operation")
	c.proxy.runtimeEpoch++
	c.mu.Lock()
	if (c.selectPending == "" || c.selectPending == operation) && c.current.PendingTargetRouteId != p.ID {
		c.current.PendingTargetRouteId = p.ID
		c.commitLocked()
	}
	c.mu.Unlock()
	defer func() {
		c.mu.Lock()
		if c.selectPending == "" && c.current.PendingTargetRouteId == p.ID {
			c.current.PendingTargetRouteId = ""
			c.commitLocked()
		}
		c.mu.Unlock()
	}()
	next := c.routes.catalog.Clone()
	if err := next.Select(p.ID); err != nil {
		return err
	}
	old := c.routes.catalog.Clone()
	// Save with the serial owner before sending the runtime mutation. Any failure
	// is rolled back with a fresh context; Stop remains able to cancel the RPC.
	if err := c.routes.store.Save(ctx, next); err != nil {
		return err
	}
	coreAttempted = true
	c.rememberHistoryRoute(p)
	reloaded := false
	committed, err := core.SwitchRoute(ctx, p)
	if err != nil && err.Error() == "runtime_refresh_required" {
		// Newly imported or edited nodes change the outbound structure; reload once.
		reloaded = true
		err = c.applyCore(ctx, p)
		committed = err == nil
	}
	if !committed && err != nil && err.Error() == "core_selection_unknown" {
		c.proxy.running = runningBinding{}
		c.routes.catalog = next
		c.publishCatalog(ctx)
		c.proxyState(pb.ProtectionStatus_PROTECTION_STATUS_DEGRADED, "runtime_observation_unavailable", nil)
		c.mu.Lock()
		c.current.CurrentRoute = nil
		if c.selectPending == "" || c.selectPending == operation {
			c.current.PendingTargetRouteId = ""
		}
		c.commitLocked()
		c.mu.Unlock()
		return err
	}
	if !committed {
		if err == nil {
			err = errors.New("route_selection_failed")
		}
		recovery, done := context.WithTimeout(context.WithoutCancel(ctx), 3*time.Second)
		defer done()
		if restoreErr := c.routes.store.Save(recovery, old); restoreErr != nil {
			return errors.New("catalog_recovery_required")
		}
		return err
	}
	c.markOperationCommitted(operation)
	c.routes.catalog = next
	c.bindCurrentPath(p)
	if !reloaded && c.isRouteIPv4Only(ctx, old.SelectedID) != c.isRouteIPv4Only(ctx, p.ID) {
		c.refreshActiveFixedRouteDNS(ctx)
	}
	reason := "protection_unverified"
	if err != nil {
		reason = "route_connections_pending"
	}
	c.mu.Lock()
	fastCatalog := !reloaded && len(c.current.Routes) == len(next.Routes) && hasPublishedRouteLocked(c.current.Routes, p.ID)
	c.mu.Unlock()
	if !fastCatalog {
		c.publishCatalog(ctx)
	}
	telemetry.RecordDiagnostic(telemetry.Diagnostic{Stage: "proxy_state", Code: pb.ProtectionStatus_PROTECTION_STATUS_DEGRADED.String() + ":" + reason})
	c.mu.Lock()
	c.current.SelectedRouteId = next.SelectedID
	c.current.CatalogRevision = next.Revision
	c.current.ActiveTls = activeTLSProto(p)
	c.current.ConnectionSession = "core-session"
	c.current.ConnectionGeneration = c.proxy.runtimeEpoch
	c.current.Status = pb.ProtectionStatus_PROTECTION_STATUS_DEGRADED
	c.current.DegradedReason = &pb.ProductError{Code: reason}
	c.current.DegradedReasons = []*pb.ProductError{c.current.DegradedReason}
	for _, route := range c.current.Routes {
		if route.Id == p.ID {
			c.current.CurrentRoute = proto.Clone(route).(*pb.NodeProfile)
			break
		}
	}
	if c.selectPending == "" || c.selectPending == operation {
		c.current.PendingTargetRouteId = ""
	}
	c.commitLocked()
	c.mu.Unlock()
	if err == nil || err.Error() == "route_connections_pending" {
		if c.ViewVisible("dashboard") {
			c.triggerAutoLatencySample("switch")
		}
		c.beginPathCheck(operation, "switch", false, time.Time{})
	}
	return err
}
