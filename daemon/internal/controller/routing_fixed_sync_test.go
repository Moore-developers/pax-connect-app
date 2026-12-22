package controller

import (
	"context"
	"errors"
	"testing"

	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
	pb "pax-connect/daemon/gen/proto/paxv1"
	"pax-connect/daemon/internal/config"
)

type reloadableRoutingCore struct {
	fakeCoreSession
	updates      int
	refreshOnce  bool
	updateFn     func(config.RoutingLibrary) error
	ipv4Only     bool
	catalog      map[string]bool
	loaded       map[string]bool
	loadedOnNext bool
}

func (f *reloadableRoutingCore) MatchesAddressFamily(v bool) bool { return f.ipv4Only == v }

func (f *reloadableRoutingCore) UpdateRouting(_ context.Context, l config.RoutingLibrary, _ []config.RoutingApplication, _ map[string]string) error {
	f.updates++
	if f.updateFn != nil {
		return f.updateFn(l)
	}
	if f.refreshOnce {
		f.refreshOnce = false
		return errors.New("routing_refresh_required")
	}
	return nil
}

func (f *reloadableRoutingCore) ApplyCatalog(_ context.Context, profiles []config.RouteConfig, _ config.RouteConfig) error {
	if len(profiles) > 0 {
		f.profiles = append(f.profiles, profiles[0])
	}
	if f.catalog == nil {
		f.catalog = map[string]bool{}
	}
	if f.loaded == nil {
		f.loaded = map[string]bool{}
	}
	for _, p := range profiles {
		tag := config.RuntimeTag(p)
		f.catalog[tag] = true
		if f.loadedOnNext {
			f.loaded[tag] = true
		}
	}
	return nil
}

func (f *reloadableRoutingCore) SwitchRoute(context.Context, config.RouteConfig) (bool, error) {
	return true, nil
}
func (f *reloadableRoutingCore) HasCatalogRoute(tag string) bool { return f.catalog[tag] }
func (f *reloadableRoutingCore) HasLoadedRoute(tag string) bool  { return f.loaded[tag] }

func TestRoutingCommitReloadsAndRejectsStillUnloadedNewRoute(t *testing.T) {
	t.Parallel()
	newRoute := config.RouteConfig{
		NodeProfile: config.NodeProfile{ID: "new-route", Name: "New Route", ProtocolName: "socks", Server: "198.51.100.1", Port: 1080},
	}
	mainRoute := config.RouteConfig{
		NodeProfile: config.NodeProfile{ID: "main-route", Name: "Main Route", ProtocolName: "socks", Server: "198.51.100.2", Port: 1080},
	}
	setup := func(t *testing.T, core *reloadableRoutingCore) (*Controller, *memoryRouting) {
		t.Helper()
		c, repo := routingController(t)
		cat := config.NewCatalog()
		cat.Routes = []config.RouteRecord{{Config: mainRoute}, {Config: newRoute}}
		c.routes.catalog = cat
		c.ConfigureCoreSession(core)
		c.proxyState(pb.ProtectionStatus_PROTECTION_STATUS_PROTECTED, "", nil)
		c.proxy.running = runningBinding{route: mainRoute.ID, tag: config.RuntimeTag(mainRoute), revision: 1}
		return c, repo
	}

	t.Run("reload loads new route and succeeds", func(t *testing.T) {
		core := &reloadableRoutingCore{
			refreshOnce:  true,
			catalog:      map[string]bool{config.RuntimeTag(mainRoute): true},
			loaded:       map[string]bool{config.RuntimeTag(mainRoute): true},
			loadedOnNext: true,
		}
		c, _ := setup(t, core)
		v, err := c.MutateRoutingLibrary(context.Background(), &pb.RoutingMutationRequest{
			ExpectedRevision: 1, Action: "save_rule", PackageId: "priority",
			Rule: &pb.RoutingEntry{Id: "r1", Method: "domain", Target: "example.com", Destination: "route:" + newRoute.ID, Enabled: true},
		})
		if err != nil || len(core.profiles) != 1 || v.Packages[0].Rules[0].Destination != "route:"+newRoute.ID {
			t.Fatalf("expected reload success, v=%v err=%v profiles=%d", v, err, len(core.profiles))
		}
	})

	t.Run("reload still omits new route and rolls back", func(t *testing.T) {
		core := &reloadableRoutingCore{
			refreshOnce:  true,
			catalog:      map[string]bool{config.RuntimeTag(mainRoute): true},
			loaded:       map[string]bool{config.RuntimeTag(mainRoute): true},
			loadedOnNext: false,
		}
		c, repo := setup(t, core)
		_, err := c.MutateRoutingLibrary(context.Background(), &pb.RoutingMutationRequest{
			ExpectedRevision: 1, Action: "save_rule", PackageId: "priority",
			Rule: &pb.RoutingEntry{Id: "r1", Method: "domain", Target: "example.com", Destination: "route:" + newRoute.ID, Enabled: true},
		})
		if status.Code(err) != codes.FailedPrecondition || status.Convert(err).Message() != "routing_route_unavailable" {
			t.Fatalf("err=%v, want routing_route_unavailable", err)
		}
		if len(repo.value.Packages[0].Rules) != 0 || len(core.profiles) != 1 {
			t.Fatalf("expected rollback without keeping rejected rule, rules=%v profiles=%d", repo.value.Packages[0].Rules, len(core.profiles))
		}
	})

	t.Run("already attempted but unloaded route rejected before save", func(t *testing.T) {
		core := &reloadableRoutingCore{}
		c, repo := setup(t, core)
		tags := c.routingRouteTags(context.Background())
		core.catalog = map[string]bool{tags["route:"+mainRoute.ID]: true, tags["route:"+newRoute.ID]: true}
		core.loaded = map[string]bool{tags["route:"+mainRoute.ID]: true}
		_, err := c.MutateRoutingLibrary(context.Background(), &pb.RoutingMutationRequest{
			ExpectedRevision: 1, Action: "save_rule", PackageId: "priority",
			Rule: &pb.RoutingEntry{Id: "r1", Method: "domain", Target: "example.com", Destination: "route:" + newRoute.ID, Enabled: true},
		})
		if status.Code(err) != codes.FailedPrecondition || status.Convert(err).Message() != "routing_route_unavailable" {
			t.Fatalf("err=%v, want routing_route_unavailable", err)
		}
		if core.updates != 0 || len(repo.value.Packages[0].Rules) != 0 {
			t.Fatalf("expected pre-save rejection, updates=%d rules=%v", core.updates, repo.value.Packages[0].Rules)
		}
	})

	t.Run("precheck rejects ipv6 literal on ipv4Only before save or reload", func(t *testing.T) {
		v6 := config.RouteConfig{
			NodeProfile: config.NodeProfile{ID: "v6-route", Name: "V6", ProtocolName: "socks", Server: "2001:db8::1", Port: 1080},
		}
		core := &reloadableRoutingCore{ipv4Only: true}
		c, repo := setup(t, core)
		c.routes.catalog.Routes = append(c.routes.catalog.Routes, config.RouteRecord{Config: v6})
		_, err := c.MutateRoutingLibrary(context.Background(), &pb.RoutingMutationRequest{
			ExpectedRevision: 1, Action: "save_rule", PackageId: "priority",
			Rule: &pb.RoutingEntry{Id: "r1", Method: "domain", Target: "example.com", Destination: "route:" + v6.ID, Enabled: true},
		})
		if status.Code(err) != codes.FailedPrecondition || status.Convert(err).Message() != "routing_route_unavailable" {
			t.Fatalf("err=%v, want routing_route_unavailable", err)
		}
		if core.updates != 0 || len(core.profiles) != 0 || len(repo.value.Packages[0].Rules) != 0 {
			t.Fatalf("expected precheck rejection without reload, updates=%d profiles=%d rules=%v", core.updates, len(core.profiles), repo.value.Packages[0].Rules)
		}
	})

	t.Run("rollback falls back to applyCore when old DNS server was removed", func(t *testing.T) {
		core := &reloadableRoutingCore{loadedOnNext: false}
		c, repo := setup(t, core)
		oldRule := config.RoutingEntry{ID: "r1", Method: "domain", Target: "example.com", Destination: "route:" + mainRoute.ID, Enabled: true}
		lib := c.routing.library.Clone()
		lib.Packages[0].Rules = []config.RoutingEntry{oldRule}
		c.routing.library, repo.value = lib, lib.Clone()
		tags := c.routingRouteTags(context.Background())
		core.catalog = map[string]bool{tags["route:"+mainRoute.ID]: true}
		core.loaded = map[string]bool{tags["route:"+mainRoute.ID]: true}
		core.updateFn = func(config.RoutingLibrary) error {
			return errors.New("routing_refresh_required")
		}
		_, err := c.MutateRoutingLibrary(context.Background(), &pb.RoutingMutationRequest{
			ExpectedRevision: lib.Revision, Action: "save_rule", PackageId: "priority",
			Rule: &pb.RoutingEntry{Id: "r1", Method: "domain", Target: "example.com", Destination: "route:" + newRoute.ID, Enabled: true},
		})
		if status.Code(err) != codes.FailedPrecondition || status.Convert(err).Message() != "routing_route_unavailable" {
			t.Fatalf("err=%v, want routing_route_unavailable", err)
		}
		if len(core.profiles) != 2 || c.routing.loadError != nil {
			t.Fatalf("expected rollback via applyCore without recovery lock, profiles=%d loadError=%v", len(core.profiles), c.routing.loadError)
		}
		if got := repo.value.Packages[0].Rules; len(got) != 1 || got[0].Destination != "route:"+mainRoute.ID {
			t.Fatalf("expected old rule preserved, got %v", got)
		}
		if c.current.Status == pb.ProtectionStatus_PROTECTION_STATUS_DEGRADED {
			t.Fatalf("expected no recovery degradation after fallback applyCore, reason=%v", c.current.DegradedReason)
		}
	})
}

type fakeSyncTLS struct{ modes map[string]config.TLSMode }

func (f *fakeSyncTLS) Resolve(_ context.Context, p config.DebugProfile) (config.TLSPolicyView, error) {
	v := config.SourceTLSPolicy(p)
	if mode := f.modes[p.ID]; mode != "" {
		v.Mode, v.UserOverride, v.Revision = mode, true, 2
	}
	return v, nil
}
func (f *fakeSyncTLS) Update(_ context.Context, p config.DebugProfile, _ string, _ uint64, mode config.TLSMode, _ bool) error {
	if f.modes == nil {
		f.modes = map[string]config.TLSMode{}
	}
	f.modes[p.ID] = mode
	return nil
}

func TestSyncActiveFixedRoutes(t *testing.T) {
	t.Parallel()
	newFixture := func(t *testing.T, enabledRule, active bool) (*Controller, *reloadableRoutingCore, config.RouteConfig, config.RouteConfig) {
		t.Helper()
		mainRoute := config.RouteConfig{NodeProfile: config.NodeProfile{ID: "main", Name: "Main", ProtocolName: "trojan", Server: "198.51.100.2", Port: 443}, Password: "pw", Security: "tls", Transport: "tcp", ServerName: "example.test"}
		fixedRoute := config.RouteConfig{NodeProfile: config.NodeProfile{ID: "fixed", Name: "Fixed", ProtocolName: "trojan", Server: "198.51.100.3", Port: 443}, Password: "pw", Security: "tls", Transport: "tcp", ServerName: "fixed.test"}
		c, repo := routingController(t)
		cat := config.NewCatalog()
		cat.Routes = []config.RouteRecord{{Config: mainRoute, Revision: 1}, {Config: fixedRoute, Revision: 1}}
		c.routes.catalog = cat
		c.ConfigureTLS(&fakeSyncTLS{})
		lib := c.routing.library.Clone()
		lib.Packages[0].Rules = []config.RoutingEntry{{ID: "r1", Method: "domain", Target: "example.com", Destination: "route:" + fixedRoute.ID, Enabled: enabledRule}}
		c.routing.library, repo.value = lib, lib.Clone()
		tags := c.routingRouteTags(context.Background())
		core := &reloadableRoutingCore{catalog: map[string]bool{tags["route:main"]: true, tags["route:fixed"]: true}, loaded: map[string]bool{tags["route:main"]: true, tags["route:fixed"]: true}}
		c.ConfigureCoreSession(core)
		if active {
			c.proxyState(pb.ProtectionStatus_PROTECTION_STATUS_PROTECTED, "", nil)
			c.proxy.running = runningBinding{route: mainRoute.ID, tag: tags["route:main"], revision: 1}
		}
		return c, core, mainRoute, fixedRoute
	}
	editPort := func(t *testing.T, c *Controller, id string, port uint32) {
		t.Helper()
		results, stop := operationSink(c)
		defer stop()
		ack, err := c.UpdateRoute(context.Background(), &pb.RouteEditRequest{RouteId: id, ExpectedRevision: 1, Name: id, Protocol: "trojan", Server: "198.51.100.3", Port: port, Transport: "tcp", Security: "tls", ServerName: "fixed.test"})
		if err != nil {
			t.Fatal(err)
		}
		for res := range results {
			if res.GetOperationId() == ack.GetOperationId() {
				if res.GetError() != nil {
					t.Fatalf("UpdateRoute failed: %v", res.GetError())
				}
				return
			}
		}
		t.Fatal("operation sink closed before UpdateRoute completed")
	}

	t.Run("edit enabled fixed route reloads once", func(t *testing.T) {
		c, core, _, fixed := newFixture(t, true, true)
		editPort(t, c, fixed.ID, 8443)
		if len(core.profiles) != 1 {
			t.Fatalf("profiles=%d, want 1", len(core.profiles))
		}
	})
	t.Run("edit unreferenced route triggers zero reloads", func(t *testing.T) {
		c, core, mainRoute, _ := newFixture(t, true, true)
		editPort(t, c, mainRoute.ID, 8443)
		if len(core.profiles) != 0 {
			t.Fatalf("profiles=%d, want 0", len(core.profiles))
		}
	})
	t.Run("edit disabled fixed route triggers zero reloads", func(t *testing.T) {
		c, core, _, fixed := newFixture(t, false, true)
		editPort(t, c, fixed.ID, 8443)
		if len(core.profiles) != 0 {
			t.Fatalf("profiles=%d, want 0", len(core.profiles))
		}
	})
	t.Run("edit enabled fixed route while OFF triggers zero reloads", func(t *testing.T) {
		c, core, _, fixed := newFixture(t, true, false)
		editPort(t, c, fixed.ID, 8443)
		if len(core.profiles) != 0 {
			t.Fatalf("profiles=%d, want 0", len(core.profiles))
		}
	})
	t.Run("saveTLS reloads only for enabled fixed route", func(t *testing.T) {
		c, core, mainRoute, fixed := newFixture(t, true, true)
		if err := c.query(context.Background(), func(ctx context.Context) {
			if code := c.saveTLS(ctx, &tlsIntent{routeID: mainRoute.ID, token: config.TLSIdentity(mainRoute), revision: 1, mode: config.TLSSkip, confirm: true}); code != "" {
				t.Errorf("saveTLS main code=%q", code)
			}
			if len(core.profiles) != 0 {
				t.Errorf("unreferenced TLS change reloaded %d times", len(core.profiles))
			}
			if code := c.saveTLS(ctx, &tlsIntent{routeID: fixed.ID, token: config.TLSIdentity(fixed), revision: 1, mode: config.TLSSkip, confirm: true}); code != "" {
				t.Errorf("saveTLS fixed code=%q", code)
			}
		}); err != nil {
			t.Fatal(err)
		}
		if len(core.profiles) != 1 {
			t.Fatalf("fixed TLS change profiles=%d, want 1", len(core.profiles))
		}
	})
}
