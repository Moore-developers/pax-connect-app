package controller

import (
	"context"
	"errors"
	"sync"
	"sync/atomic"
	"testing"
	"testing/synctest"
	"time"

	pb "pax-connect/daemon/gen/proto/paxv1"
	"pax-connect/daemon/internal/config"
	"pax-connect/daemon/internal/network"
)

// chaosCore simulates a full catalog + power + address-family + current-path core
// with programmable failure modes for end-to-end self-healing verification.
type chaosCore struct {
	mu               sync.Mutex
	status           string
	session          string
	version          uint64
	selectedTag      string
	selectedRouteID  string
	ipv4Only         bool
	applyCount       int
	switchCount      int
	clearCount       int
	verifyCount      int
	failTags         map[string]bool
	failRouteIDs     map[string]bool
	failAllRemaining int
}

func newChaosCore() *chaosCore {
	return &chaosCore{status: "IDLE", session: "chaos-sess", version: 1, failTags: map[string]bool{}, failRouteIDs: map[string]bool{}}
}

func (f *chaosCore) Apply(_ context.Context, p config.RouteConfig) error {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.status = "STARTED"
	f.selectedTag = config.RuntimeTag(p)
	f.selectedRouteID = p.ID
	f.ipv4Only = p.IPv4Only
	f.version++
	f.applyCount++
	return nil
}

func (f *chaosCore) ApplyCatalog(_ context.Context, _ []config.RouteConfig, active config.RouteConfig) error {
	return f.Apply(context.Background(), active)
}

func (f *chaosCore) SwitchRoute(_ context.Context, p config.RouteConfig) (bool, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.selectedTag = config.RuntimeTag(p)
	f.selectedRouteID = p.ID
	f.version++
	f.switchCount++
	return true, nil
}

func (f *chaosCore) Clear(context.Context) error {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.status = "IDLE"
	f.clearCount++
	return nil
}

func (f *chaosCore) Shutdown(context.Context) error { return f.Clear(context.Background()) }

func (f *chaosCore) Power(_ context.Context, _ bool, _ uint64) error { return nil }

func (f *chaosCore) MatchesAddressFamily(ipv4Only bool) bool {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.ipv4Only == ipv4Only
}

func (f *chaosCore) ObserveCore(context.Context) (config.CoreObservation, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	return config.CoreObservation{
		Status:         f.status,
		SelectedTag:    f.selectedTag,
		RuntimeSession: f.session,
		RuntimeVersion: f.version,
	}, nil
}

func (f *chaosCore) VerifyCurrentPath(_ context.Context, q config.CurrentPathRequest) (config.CurrentPathResult, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.verifyCount++
	if f.status != "STARTED" {
		return config.CurrentPathResult{CheckID: q.CheckID, State: "failed", Cause: "core_not_started", CoreSession: f.session, RuntimeVersion: f.version, CompletedAt: time.Now()}, nil
	}
	if f.failAllRemaining > 0 {
		f.failAllRemaining--
		return config.CurrentPathResult{CheckID: q.CheckID, State: "failed", Cause: "check_timeout", CoreSession: f.session, RuntimeVersion: f.version, CompletedAt: time.Now()}, nil
	}
	if f.failTags[f.selectedTag] || f.failRouteIDs[f.selectedRouteID] {
		return config.CurrentPathResult{CheckID: q.CheckID, State: "failed", Cause: "target_unconfirmed", CoreSession: f.session, RuntimeVersion: f.version, CompletedAt: time.Now()}, nil
	}
	return config.CurrentPathResult{CheckID: q.CheckID, State: "passed", CoreSession: f.session, RuntimeVersion: f.version, CompletedAt: time.Now()}, nil
}

func addRoute(t *testing.T, c *Controller, results <-chan *pb.OperationResult, name, proto, server string, port uint32) *pb.NodeProfile {
	t.Helper()
	transport := "tcp"
	if proto == "hysteria2" {
		transport = "quic"
	}
	ack, err := c.AddRoute(context.Background(), &pb.RouteEditRequest{
		Name:       name,
		Protocol:   proto,
		Server:     server,
		Port:       port,
		Password:   "secret",
		Uuid:       "11111111-1111-1111-1111-111111111111",
		Transport:  transport,
		Security:   "tls",
		ServerName: server,
	})
	if err != nil {
		t.Fatalf("save route %s: %v", name, err)
	}
	res := awaitResult(t, results, ack.OperationId)
	if !res.Ok {
		t.Fatalf("save route %s failed: %+v", name, res.Error)
	}
	snap, _ := c.GetSnapshot(context.Background(), &pb.GetSnapshotRequest{})
	for _, r := range snap.Routes {
		if r.Name == name {
			return r
		}
	}
	t.Fatalf("route %s missing from snapshot", name)
	return nil
}

func TestChaosSubSecondWakeAndSameNICSwitchNeverStrandsStale(t *testing.T) {
	t.Parallel()
	synctest.Test(t, func(t *testing.T) {
		c := newTestController(t, &fakeTester{})
		results, stop := operationSink(c)
		defer stop()
		r1 := addRoute(t, c, results, "HK-Trojan", "trojan", "198.51.100.1", 443)
		sel, err := c.SelectRoute(context.Background(), &pb.SelectRouteRequest{RouteId: r1.Id, ExpectedRouteRevision: r1.Revision})
		if err != nil {
			t.Fatal(err)
		}
		awaitResult(t, results, sel.OperationId)

		var epoch atomic.Value
		epoch.Store("wifi-office")
		c.ConfigurePhysicalEgress(func(context.Context) (network.Physical, error) {
			return network.Physical{Name: "en0", Index: 1, Epoch: epoch.Load().(string), IPv6: false, IPv6State: "unavailable"}, nil
		}, func(context.Context, network.Physical) (string, string, string) { return "203.0.113.1", "", "" })
		time.Sleep(300 * time.Millisecond)

		core := newChaosCore()
		c.ConfigureUserMode(func() {}, 0)
		c.ConfigureCoreSession(core)
		on, err := c.SetProxyEnabled(context.Background(), &pb.SetProxyEnabledRequest{Enabled: true})
		if err != nil {
			t.Fatal(err)
		}
		awaitResult(t, results, on.OperationId)
		waitPathState(t, c, "passed")
		defer func() { _ = c.CloseProxy(context.Background()) }()

		// 1) Sleep -> Wake with network ready: must recover in < 1s.
		_, _ = c.NotifyPowerEvent(context.Background(), &pb.PowerEventRequest{Sleeping: true, Sequence: 1})
		wakeStart := time.Now()
		_, _ = c.NotifyPowerEvent(context.Background(), &pb.PowerEventRequest{Sleeping: false, Sequence: 2})
		time.Sleep(50 * time.Millisecond)
		c.physical.publishLocalSample(network.Physical{Name: "en0", Index: 1, Epoch: "wifi-office"}, nil)
		time.Sleep(200 * time.Millisecond)
		c.physical.publishLocalSample(network.Physical{Name: "en0", Index: 1, Epoch: "wifi-office"}, nil)
		synctest.Wait()
		waitPathState(t, c, "passed")
		if elapsed := time.Since(wakeStart); elapsed >= time.Second {
			t.Fatalf("wake recovery took %v, want < 1s", elapsed)
		}

		// 2) Same-NIC Wi-Fi switch (en0 -> en0, new gateway/epoch): must auto-recover, never stay stale.
		for _, next := range []string{"wifi-home", "iphone-hotspot", "cafe-wifi"} {
			epoch.Store(next)
			c.physical.publishLocalSample(network.Physical{Name: "en0", Index: 1, Epoch: next}, nil)
			select {
			case c.proxy.networkSignal <- struct{}{}:
			default:
			}
			time.Sleep(250 * time.Millisecond)
			synctest.Wait()
			waitPathState(t, c, "passed")
		}
	})
}

func TestChaosFailClosedKeepsSelectedRouteAndHotRebuilds(t *testing.T) {
	t.Parallel()
	synctest.Test(t, func(t *testing.T) {
		c := newTestController(t, &fakeTester{})
		results, stop := operationSink(c)
		defer stop()
		udpPrimary := addRoute(t, c, results, "UDP-Primary", "hysteria2", "198.51.100.10", 8443)
		_ = addRoute(t, c, results, "TCP-Backup", "trojan", "198.51.100.12", 443)

		sel, err := c.SelectRoute(context.Background(), &pb.SelectRouteRequest{RouteId: udpPrimary.Id, ExpectedRouteRevision: udpPrimary.Revision})
		if err != nil {
			t.Fatal(err)
		}
		awaitResult(t, results, sel.OperationId)

		var epoch atomic.Value
		epoch.Store("corp-wifi")
		c.ConfigurePhysicalEgress(func(context.Context) (network.Physical, error) {
			return network.Physical{Name: "en0", Index: 1, Epoch: epoch.Load().(string), IPv6: false, IPv6State: "unavailable"}, nil
		}, func(context.Context, network.Physical) (string, string, string) { return "203.0.113.2", "", "" })
		time.Sleep(300 * time.Millisecond)

		core := newChaosCore()
		c.ConfigureUserMode(func() {}, 0)
		c.ConfigureCoreSession(core)
		on, err := c.SetProxyEnabled(context.Background(), &pb.SetProxyEnabledRequest{Enabled: true})
		if err != nil {
			t.Fatal(err)
		}
		awaitResult(t, results, on.OperationId)
		waitPathState(t, c, "passed")
		defer func() { _ = c.CloseProxy(context.Background()) }()

		// Disable captive portal probe in offline unit test.
		_ = c.query(context.Background(), func(context.Context) {
			c.ensureReconciler().captiveCheck = func(context.Context, network.Physical) bool { return false }
		})

		// Simulate selecting a dead route directly (manual/route_select trigger):
		// must fail immediately with 0 background retries and 0 auto-failover.
		core.mu.Lock()
		core.failTags[core.selectedTag] = true
		beforeApply := core.applyCount
		core.mu.Unlock()

		recheck, err := c.RecheckCurrentPath(context.Background(), &pb.CurrentPathRecheckRequest{RequestId: "dead-route-check"})
		if err != nil {
			t.Fatal(err)
		}
		awaitResult(t, results, recheck.OperationId)
		waitPathState(t, c, "failed")
		snap, _ := c.GetSnapshot(context.Background(), &pb.GetSnapshotRequest{})
		if snap.GetCurrentRoute().GetId() != udpPrimary.Id {
			t.Fatalf("fail-closed violated: route changed to %q, want pinned %q", snap.GetCurrentRoute().GetName(), udpPrimary.Name)
		}
		core.mu.Lock()
		gotApply, gotSwitch, verifyAfterFail := core.applyCount, core.switchCount, core.verifyCount
		core.mu.Unlock()
		if gotApply != beforeApply {
			t.Fatalf("dead route should not thrash hot rebuild: apply=%d->%d", beforeApply, gotApply)
		}
		if gotSwitch != 0 {
			t.Fatalf("expected 0 SwitchRoute auto-failovers under fail-closed policy, got %d", gotSwitch)
		}
		// Wait 5s: dead route must NOT keep auto-retrying in the background.
		time.Sleep(5 * time.Second)
		synctest.Wait()
		core.mu.Lock()
		verifyLater := core.verifyCount
		core.mu.Unlock()
		if verifyLater != verifyAfterFail {
			t.Fatalf("dead route kept auto-retrying: verify=%d->%d", verifyAfterFail, verifyLater)
		}
	})
}

func TestChaosCaptivePortalBypassAndAutoRestore(t *testing.T) {
	t.Parallel()
	synctest.Test(t, func(t *testing.T) {
		c := newTestController(t, &fakeTester{})
		results, stop := operationSink(c)
		defer stop()
		r1 := addRoute(t, c, results, "JP-Trojan", "trojan", "198.51.100.20", 443)
		sel, err := c.SelectRoute(context.Background(), &pb.SelectRouteRequest{RouteId: r1.Id, ExpectedRouteRevision: r1.Revision})
		if err != nil {
			t.Fatal(err)
		}
		awaitResult(t, results, sel.OperationId)

		c.ConfigurePhysicalEgress(func(context.Context) (network.Physical, error) {
			return network.Physical{Name: "en0", Index: 1, Epoch: "hotel-wifi"}, nil
		}, func(context.Context, network.Physical) (string, string, string) { return "203.0.113.3", "", "" })
		time.Sleep(300 * time.Millisecond)

		core := newChaosCore()
		c.ConfigureUserMode(func() {}, 0)
		c.ConfigureCoreSession(core)
		on, err := c.SetProxyEnabled(context.Background(), &pb.SetProxyEnabledRequest{Enabled: true})
		if err != nil {
			t.Fatal(err)
		}
		awaitResult(t, results, on.OperationId)
		waitPathState(t, c, "passed")
		defer func() { _ = c.CloseProxy(context.Background()) }()

		var portalActive atomic.Bool
		portalActive.Store(true)
		_ = c.query(context.Background(), func(context.Context) {
			c.ensureReconciler().captiveCheck = func(context.Context, network.Physical) bool {
				return portalActive.Load()
			}
		})

		// Simulate joining hotel Wi-Fi: proxy check fails while captive portal is active.
		core.mu.Lock()
		core.failAllRemaining = 1
		core.mu.Unlock()
		c.physical.publishLocalSample(network.Physical{Name: "en0", Index: 1, Epoch: "hotel-wifi-portal"}, nil)
		select {
		case c.proxy.networkSignal <- struct{}{}:
		default:
		}
		time.Sleep(500 * time.Millisecond)
		synctest.Wait()

		snap, _ := c.GetSnapshot(context.Background(), &pb.GetSnapshotRequest{})
		if snap.GetCurrentPathCheck().GetCause() != "captive_portal" {
			t.Fatalf("expected captive_portal bypass state, got state=%s cause=%s", snap.GetCurrentPathCheck().GetState(), snap.GetCurrentPathCheck().GetCause())
		}
		core.mu.Lock()
		cleared := core.clearCount
		core.mu.Unlock()
		if cleared == 0 {
			t.Fatal("expected TUN/core to be temporarily released during captive portal auth")
		}

		// User completes Wi-Fi login -> portal clears -> proxy must auto-restore!
		portalActive.Store(false)
		time.Sleep(2500 * time.Millisecond)
		synctest.Wait()
		waitPathState(t, c, "passed")
	})
}

func TestChaosExponentialBackoffRecoversAndDirectModeStopsIt(t *testing.T) {
	t.Parallel()
	synctest.Test(t, func(t *testing.T) {
		c := newTestController(t, &fakeTester{})
		results, stop := operationSink(c)
		defer stop()
		r1 := addRoute(t, c, results, "SG-Only", "trojan", "198.51.100.30", 443)
		sel, err := c.SelectRoute(context.Background(), &pb.SelectRouteRequest{RouteId: r1.Id, ExpectedRouteRevision: r1.Revision})
		if err != nil {
			t.Fatal(err)
		}
		awaitResult(t, results, sel.OperationId)

		var epoch atomic.Value
		epoch.Store("home-net")
		c.ConfigurePhysicalEgress(func(context.Context) (network.Physical, error) {
			return network.Physical{Name: "en0", Index: 1, Epoch: epoch.Load().(string)}, nil
		}, func(context.Context, network.Physical) (string, string, string) { return "203.0.113.4", "", "" })
		time.Sleep(300 * time.Millisecond)

		core := newChaosCore()
		c.ConfigureUserMode(func() {}, 0)
		c.ConfigureCoreSession(core)
		on, err := c.SetProxyEnabled(context.Background(), &pb.SetProxyEnabledRequest{Enabled: true})
		if err != nil {
			t.Fatal(err)
		}
		awaitResult(t, results, on.OperationId)
		waitPathState(t, c, "passed")
		defer func() { _ = c.CloseProxy(context.Background()) }()
		_ = c.query(context.Background(), func(context.Context) {
			c.ensureReconciler().captiveCheck = func(context.Context, network.Physical) bool { return false }
		})

		// Wi-Fi reconnect warmup: first 2 probes fail while router ARP/DNS settles,
		// bounded fast recovery ladder must 100% self-heal automatically!
		core.mu.Lock()
		core.failAllRemaining = 2
		core.mu.Unlock()
		epoch.Store("home-net-2")
		c.physical.publishLocalSample(network.Physical{Name: "en0", Index: 1, Epoch: "home-net-2"}, nil)
		select {
		case c.proxy.networkSignal <- struct{}{}:
		default:
		}
		time.Sleep(3 * time.Second)
		synctest.Wait()
		waitPathState(t, c, "passed")

		// Now switch to Direct (OFF) while failing: must NEVER revive!
		core.mu.Lock()
		core.failAllRemaining = 5
		core.mu.Unlock()
		off, err := c.SetProxyEnabled(context.Background(), &pb.SetProxyEnabledRequest{Enabled: false})
		if err != nil {
			t.Fatal(err)
		}
		awaitResult(t, results, off.OperationId)
		core.mu.Lock()
		beforeVerify := core.verifyCount
		core.mu.Unlock()
		c.physical.publishLocalSample(network.Physical{Name: "en0", Index: 1, Epoch: "home-net-3"}, nil)
		select {
		case c.proxy.networkSignal <- struct{}{}:
		default:
		}
		time.Sleep(5 * time.Second)
		synctest.Wait()
		core.mu.Lock()
		afterVerify := core.verifyCount
		core.mu.Unlock()
		if afterVerify != beforeVerify {
			t.Fatalf("direct mode revived checks: before=%d after=%d", beforeVerify, afterVerify)
		}
		_ = errors.New("")
	})
}
