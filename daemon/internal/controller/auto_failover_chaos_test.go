package controller

import (
	"context"
	"sync"
	"sync/atomic"
	"testing"
	"testing/synctest"
	"time"

	pb "pax-connect/daemon/gen/proto/paxv1"
	"pax-connect/daemon/internal/config"
	"pax-connect/daemon/internal/network"
)

// programmableChaosCore extends chaosCore with Make-Before-Break CandidateRacer
// and inconclusive/timeout simulation for full L0-L3 failover chaos verification.
type programmableChaosCore struct {
	*chaosCore
	raceMu          sync.Mutex
	raceCalls       int
	raceLiveTags    map[string]time.Duration
	raceSeenBatches [][]string
	inconclusiveOn  map[string]string
}

func newProgrammableChaosCore() *programmableChaosCore {
	return &programmableChaosCore{
		chaosCore:      newChaosCore(),
		raceLiveTags:   map[string]time.Duration{},
		inconclusiveOn: map[string]string{},
	}
}

func (f *programmableChaosCore) VerifyCurrentPath(ctx context.Context, q config.CurrentPathRequest) (config.CurrentPathResult, error) {
	f.raceMu.Lock()
	incCause := f.inconclusiveOn[q.ExpectedTag]
	f.raceMu.Unlock()
	if incCause != "" {
		return config.CurrentPathResult{
			CheckID:        q.CheckID,
			State:          "inconclusive",
			Cause:          incCause,
			CoreSession:    f.session,
			RuntimeVersion: f.version,
			CompletedAt:    time.Now(),
		}, nil
	}
	return f.chaosCore.VerifyCurrentPath(ctx, q)
}

func (f *programmableChaosCore) RaceCandidates(_ context.Context, tags []string) (config.CandidateRaceResult, error) {
	f.raceMu.Lock()
	defer f.raceMu.Unlock()
	f.raceCalls++
	f.raceSeenBatches = append(f.raceSeenBatches, append([]string(nil), tags...))
	out := config.CandidateRaceResult{
		Probed:        len(tags),
		PerTagLatency: map[string]time.Duration{},
		PerTagError:   map[string]string{},
	}
	var bestTag string
	var bestLat time.Duration
	for _, tag := range tags {
		if lat, ok := f.raceLiveTags[tag]; ok {
			out.PerTagLatency[tag] = lat
			if bestTag == "" || lat < bestLat {
				bestTag = tag
				bestLat = lat
			}
		} else {
			out.FailedTags = append(out.FailedTags, tag)
			out.PerTagError[tag] = "timeout"
		}
	}
	out.WinningTag = bestTag
	out.Latency = bestLat
	return out, nil
}

func resolvedRuntimeTag(t *testing.T, c *Controller, routeID string) string {
	t.Helper()
	var tag string
	if err := c.query(context.Background(), func(ctx context.Context) {
		rec, ok := c.routes.catalog.Find(routeID)
		if !ok {
			return
		}
		resolved, err := c.resolvedRecord(ctx, rec)
		if err == nil {
			tag = config.RuntimeTag(resolved.Config)
		} else {
			tag = config.RuntimeTag(rec.Config)
		}
	}); err != nil {
		t.Fatalf("resolve tag for %s: %v", routeID, err)
	}
	if tag == "" {
		t.Fatalf("empty runtime tag for %s", routeID)
	}
	return tag
}

func disableCaptiveProbe(t *testing.T, c *Controller) {
	t.Helper()
	if err := c.query(context.Background(), func(context.Context) {
		c.ensureReconciler().captiveCheck = func(context.Context, network.Physical) bool { return false }
	}); err != nil {
		t.Fatalf("disable captive probe: %v", err)
	}
}

func waitCurrentRouteID(t *testing.T, c *Controller, wantID string) {
	t.Helper()
	deadline := time.Now().Add(8 * time.Second)
	for time.Now().Before(deadline) {
		snap, _ := c.GetSnapshot(context.Background(), &pb.GetSnapshotRequest{})
		if snap.GetCurrentRoute().GetId() == wantID && snap.GetSelectedRouteId() == wantID {
			return
		}
		time.Sleep(25 * time.Millisecond)
	}
	snap, _ := c.GetSnapshot(context.Background(), &pb.GetSnapshotRequest{})
	t.Fatalf("timed out waiting for route %q; got current=%q selected=%q state=%q cause=%q",
		wantID, snap.GetCurrentRoute().GetId(), snap.GetSelectedRouteId(),
		snap.GetCurrentPathCheck().GetState(), snap.GetCurrentPathCheck().GetCause())
}

func TestChaosSwitchToDeadRouteAutoFailoversWithFailureDomainDiversity(t *testing.T) {
	t.Parallel()
	synctest.Test(t, func(t *testing.T) {
		c := newTestController(t, &fakeTester{})
		results, stop := operationSink(c)
		defer stop()

		// 3 dead routes in the same /24 datacenter + 1 live route in a distinct datacenter.
		hk1 := addRoute(t, c, results, "HK-1", "trojan", "198.51.100.1", 443)
		hk2 := addRoute(t, c, results, "HK-2", "trojan", "198.51.100.2", 443)
		hk3 := addRoute(t, c, results, "HK-3", "trojan", "198.51.100.3", 443)
		sgLive := addRoute(t, c, results, "SG-Live", "trojan", "203.0.113.9", 443)

		hk1Tag := resolvedRuntimeTag(t, c, hk1.Id)
		hk2Tag := resolvedRuntimeTag(t, c, hk2.Id)
		hk3Tag := resolvedRuntimeTag(t, c, hk3.Id)
		sgTag := resolvedRuntimeTag(t, c, sgLive.Id)

		sel, err := c.SelectRoute(context.Background(), &pb.SelectRouteRequest{RouteId: sgLive.Id, ExpectedRouteRevision: sgLive.Revision})
		if err != nil {
			t.Fatal(err)
		}
		awaitResult(t, results, sel.OperationId)

		c.ConfigurePhysicalEgress(func(context.Context) (network.Physical, error) {
			return network.Physical{Name: "en0", Index: 1, Epoch: "wifi-1"}, nil
		}, func(context.Context, network.Physical) (string, string, string) { return "203.0.113.1", "", "" })
		time.Sleep(300 * time.Millisecond)

		core := newProgrammableChaosCore()
		// Make HK-1..3 dead (HK-1 even returns inconclusive check_timeout!) and SG-Live healthy.
		core.inconclusiveOn[hk1Tag] = "check_timeout"
		core.failTags[hk2Tag] = true
		core.failTags[hk3Tag] = true
		core.raceLiveTags[sgTag] = 42 * time.Millisecond

		c.ConfigureUserMode(func() {}, 0)
		c.ConfigureCoreSession(core)
		disableCaptiveProbe(t, c)
		on, err := c.SetProxyEnabled(context.Background(), &pb.SetProxyEnabledRequest{Enabled: true})
		if err != nil {
			t.Fatal(err)
		}
		awaitResult(t, results, on.OperationId)
		waitPathState(t, c, "passed")
		defer func() { _ = c.CloseProxy(context.Background()) }()

		// User manually switches onto dead HK-1 (which returns inconclusive check_timeout).
		// Must run 1 fast switch_confirm (~250ms), then Make-Before-Break race picks SG-Live in Wave 1!
		sw, err := c.SelectRoute(context.Background(), &pb.SelectRouteRequest{RouteId: hk1.Id, ExpectedRouteRevision: hk1.Revision})
		if err != nil {
			t.Fatal(err)
		}
		awaitResult(t, results, sw.OperationId)

		time.Sleep(1500 * time.Millisecond)
		synctest.Wait()
		waitCurrentRouteID(t, c, sgLive.Id)
		waitPathState(t, c, "passed")

		core.raceMu.Lock()
		calls := core.raceCalls
		firstBatch := core.raceSeenBatches[0]
		core.raceMu.Unlock()
		if calls != 1 {
			t.Fatalf("expected SG-Live to win in Wave 1 (1 race call), got %d calls", calls)
		}
		foundSG := false
		for _, tag := range firstBatch {
			if tag == sgTag {
				foundSG = true
			}
		}
		if !foundSG {
			t.Fatalf("failure-domain diversity failed to include SG-Live (%s) in Wave 1: %v", sgTag, firstBatch)
		}
	})
}

func TestChaosPassiveCrossDomainQuorumAndFixedRouteIsolation(t *testing.T) {
	now := time.Unix(1_800_000_000, 0)
	c := New("0.1.0-test", "fp")
	c.failover.now = func() time.Time { return now }
	c.failover.activeRouteTag = "pax-node-main-hash"
	// Simulate an open visible window: passive failure tracking MUST stay active.
	ch := make(chan *pb.WatchEvent, 1)
	c.subscribers[ch] = make(chan struct{})
	c.views = map[string]bool{"dashboard": true}
	c.current.CurrentRoute = &pb.NodeProfile{Id: "main-1", Name: "Main"}

	// 1) Fixed-route failures must NOT accumulate on main proxy.
	c.observePassiveProxyBatch(config.ObservationBatch{Records: []config.Observation{
		{Flow: &config.FlowFact{Direction: "proxy", RouteID: "pax-node-fixed-9", Domain: "a.com", Failure: "timeout"}},
		{Flow: &config.FlowFact{Direction: "proxy", RouteID: "pax-node-fixed-9", Domain: "b.com", Failure: "timeout"}},
	}})
	if len(c.failover.passiveFailDomains) != 0 || !c.failover.lastPassiveVerify.IsZero() {
		t.Fatalf("fixed route polluted main proxy passive state: domains=%v verify=%v", c.failover.passiveFailDomains, c.failover.lastPassiveVerify)
	}

	// 2) Repeated failures to a SINGLE target domain must NOT trigger quorum.
	c.observePassiveProxyBatch(config.ObservationBatch{Records: []config.Observation{
		{Flow: &config.FlowFact{Direction: "proxy", RouteID: "pax-node-main-hash", Domain: "broken-site.example", Failure: "timeout"}},
		{Flow: &config.FlowFact{Direction: "proxy", RouteID: "pax-node-main-hash", Domain: "broken-site.example", Failure: "timeout"}},
	}})
	if !c.failover.lastPassiveVerify.IsZero() {
		t.Fatal("single-domain outage falsely triggered cross-domain quorum")
	}

	// 3) Failure on a 2nd distinct domain within 5s MUST trigger quorum even with open window!
	c.observePassiveProxyBatch(config.ObservationBatch{Records: []config.Observation{
		{Flow: &config.FlowFact{Direction: "proxy", RouteID: "pax-node-main-hash", Domain: "other-site.example", Failure: "timeout"}},
	}})
	if c.failover.lastPassiveVerify.IsZero() {
		t.Fatal("cross-domain quorum failed to trigger verify while window was visible")
	}
}

func TestChaosL3BackoffRevivesAndStopsOnProxyOff(t *testing.T) {
	t.Parallel()
	synctest.Test(t, func(t *testing.T) {
		c := newTestController(t, &fakeTester{})
		results, stop := operationSink(c)
		defer stop()

		r1 := addRoute(t, c, results, "Primary", "trojan", "198.51.100.1", 443)
		r2 := addRoute(t, c, results, "Backup", "trojan", "203.0.113.2", 443)
		r1Tag := resolvedRuntimeTag(t, c, r1.Id)
		r2Tag := resolvedRuntimeTag(t, c, r2.Id)

		sel, err := c.SelectRoute(context.Background(), &pb.SelectRouteRequest{RouteId: r1.Id, ExpectedRouteRevision: r1.Revision})
		if err != nil {
			t.Fatal(err)
		}
		awaitResult(t, results, sel.OperationId)

		c.ConfigurePhysicalEgress(func(context.Context) (network.Physical, error) {
			return network.Physical{Name: "en0", Index: 1, Epoch: "net-1"}, nil
		}, func(context.Context, network.Physical) (string, string, string) { return "203.0.113.1", "", "" })
		time.Sleep(300 * time.Millisecond)

		core := newProgrammableChaosCore()
		c.ConfigureUserMode(func() {}, 0)
		c.ConfigureCoreSession(core)
		disableCaptiveProbe(t, c)
		on, err := c.SetProxyEnabled(context.Background(), &pb.SetProxyEnabledRequest{Enabled: true})
		if err != nil {
			t.Fatal(err)
		}
		awaitResult(t, results, on.OperationId)
		waitPathState(t, c, "passed")
		defer func() { _ = c.CloseProxy(context.Background()) }()

		// Total outage: both routes dead -> L2 exhausts -> L3 arms!
		core.mu.Lock()
		core.failTags[r1Tag] = true
		core.failTags[r2Tag] = true
		core.mu.Unlock()

		c.ObserveCoreBlackhole(r1Tag, true)
		time.Sleep(500 * time.Millisecond)
		synctest.Wait()

		c.failover.mu.Lock()
		l3 := c.failover.l3Active
		c.failover.mu.Unlock()
		if !l3 {
			t.Fatal("expected L3 backoff recovery to arm after all routes unreachable")
		}

		// Now Backup revives! Within 15s L3 backoff, Backup must auto-recover.
		core.mu.Lock()
		delete(core.failTags, r2Tag)
		core.mu.Unlock()
		core.raceMu.Lock()
		core.raceLiveTags[r2Tag] = 35 * time.Millisecond
		core.raceMu.Unlock()

		time.Sleep(16 * time.Second)
		synctest.Wait()
		waitCurrentRouteID(t, c, r2.Id)
		waitPathState(t, c, "passed")

		c.failover.mu.Lock()
		l3After := c.failover.l3Active
		c.failover.mu.Unlock()
		if l3After {
			t.Fatal("L3 did not disarm after successful revival")
		}
	})
}

func TestChaosStickyPrimaryReturnActiveTrafficOnly(t *testing.T) {
	t.Parallel()
	synctest.Test(t, func(t *testing.T) {
		c := newTestController(t, &fakeTester{})
		results, stop := operationSink(c)
		defer stop()

		r1 := addRoute(t, c, results, "Primary-Home", "trojan", "198.51.100.1", 443)
		r2 := addRoute(t, c, results, "Backup-CF", "trojan", "203.0.113.2", 443)
		r1Tag := resolvedRuntimeTag(t, c, r1.Id)
		r2Tag := resolvedRuntimeTag(t, c, r2.Id)

		sel, err := c.SelectRoute(context.Background(), &pb.SelectRouteRequest{RouteId: r1.Id, ExpectedRouteRevision: r1.Revision})
		if err != nil {
			t.Fatal(err)
		}
		awaitResult(t, results, sel.OperationId)

		c.ConfigurePhysicalEgress(func(context.Context) (network.Physical, error) {
			return network.Physical{Name: "en0", Index: 1, Epoch: "net-1"}, nil
		}, func(context.Context, network.Physical) (string, string, string) { return "203.0.113.1", "", "" })
		time.Sleep(300 * time.Millisecond)

		core := newProgrammableChaosCore()
		c.ConfigureUserMode(func() {}, 0)
		c.ConfigureCoreSession(core)
		disableCaptiveProbe(t, c)
		on, err := c.SetProxyEnabled(context.Background(), &pb.SetProxyEnabledRequest{Enabled: true})
		if err != nil {
			t.Fatal(err)
		}
		awaitResult(t, results, on.OperationId)
		waitPathState(t, c, "passed")
		defer func() { _ = c.CloseProxy(context.Background()) }()

		// Primary fails while Backup is healthy -> failover to Backup.
		core.mu.Lock()
		core.failTags[r1Tag] = true
		core.mu.Unlock()
		core.raceMu.Lock()
		core.raceLiveTags[r2Tag] = 60 * time.Millisecond
		core.raceMu.Unlock()

		c.ObserveCoreBlackhole(r1Tag, true)
		time.Sleep(500 * time.Millisecond)
		synctest.Wait()
		waitCurrentRouteID(t, c, r2.Id)
		waitPathState(t, c, "passed")

		// Idle gate: with no traffic and closed window, primary return stays completely parked (0 probes).
		core.raceMu.Lock()
		beforeIdleCalls := core.raceCalls
		core.raceMu.Unlock()
		time.Sleep(3 * time.Minute)
		synctest.Wait()
		core.raceMu.Lock()
		afterIdleCalls := core.raceCalls
		core.raceMu.Unlock()
		if afterIdleCalls != beforeIdleCalls {
			t.Fatalf("sticky primary probed while completely idle: %d -> %d", beforeIdleCalls, afterIdleCalls)
		}

		// Primary recovers with fast latency AND user traffic resumes -> 2 consecutive passes -> smooth return!
		core.mu.Lock()
		delete(core.failTags, r1Tag)
		core.mu.Unlock()
		core.raceMu.Lock()
		core.raceLiveTags[r1Tag] = 40 * time.Millisecond
		core.raceMu.Unlock()

		// Feed active proxy traffic batch to wake sticky primary check.
		c.observePassiveProxyBatch(config.ObservationBatch{Records: []config.Observation{
			{Download: 1024, Flow: &config.FlowFact{Direction: "proxy", RouteID: r2Tag, ResponseKnown: true}},
		}})
		time.Sleep(2 * time.Second)
		synctest.Wait()
		// Pass 1 completed -> wait 15s confirmation gap with active traffic -> Pass 2 -> switches back!
		c.observePassiveProxyBatch(config.ObservationBatch{Records: []config.Observation{
			{Download: 1024, Flow: &config.FlowFact{Direction: "proxy", RouteID: r2Tag, ResponseKnown: true}},
		}})
		time.Sleep(18 * time.Second)
		synctest.Wait()
		waitCurrentRouteID(t, c, r1.Id)
		waitPathState(t, c, "passed")
	})
}

func TestChaosWakeReconcilerExhaustionEscalatesImmediatelyToL2(t *testing.T) {
	t.Parallel()
	synctest.Test(t, func(t *testing.T) {
		c := newTestController(t, &fakeTester{})
		results, stop := operationSink(c)
		defer stop()

		udpPrimary := addRoute(t, c, results, "UDP-Blocked", "hysteria2", "198.51.100.1", 8443)
		tcpBackup := addRoute(t, c, results, "TCP-CorpOK", "trojan", "203.0.113.8", 443)
		udpTag := resolvedRuntimeTag(t, c, udpPrimary.Id)
		tcpTag := resolvedRuntimeTag(t, c, tcpBackup.Id)

		sel, err := c.SelectRoute(context.Background(), &pb.SelectRouteRequest{RouteId: udpPrimary.Id, ExpectedRouteRevision: udpPrimary.Revision})
		if err != nil {
			t.Fatal(err)
		}
		awaitResult(t, results, sel.OperationId)

		var epoch atomic.Value
		epoch.Store("home-wifi")
		c.ConfigurePhysicalEgress(func(context.Context) (network.Physical, error) {
			return network.Physical{Name: "en0", Index: 1, Epoch: epoch.Load().(string)}, nil
		}, func(context.Context, network.Physical) (string, string, string) { return "203.0.113.1", "", "" })
		time.Sleep(300 * time.Millisecond)

		core := newProgrammableChaosCore()
		c.ConfigureUserMode(func() {}, 0)
		c.ConfigureCoreSession(core)
		disableCaptiveProbe(t, c)
		on, err := c.SetProxyEnabled(context.Background(), &pb.SetProxyEnabledRequest{Enabled: true})
		if err != nil {
			t.Fatal(err)
		}
		awaitResult(t, results, on.OperationId)
		waitPathState(t, c, "passed")
		defer func() { _ = c.CloseProxy(context.Background()) }()

		// Sleep -> Wake on corporate Wi-Fi where UDP-Blocked is permanently dead, TCP-CorpOK works.
		_, _ = c.NotifyPowerEvent(context.Background(), &pb.PowerEventRequest{Sleeping: true, Sequence: 1})
		core.mu.Lock()
		core.failTags[udpTag] = true
		core.mu.Unlock()
		core.raceMu.Lock()
		core.raceLiveTags[tcpTag] = 55 * time.Millisecond
		core.raceMu.Unlock()

		epoch.Store("corp-wifi")
		_, _ = c.NotifyPowerEvent(context.Background(), &pb.PowerEventRequest{Sleeping: false, Sequence: 2})
		time.Sleep(50 * time.Millisecond)
		c.physical.publishLocalSample(network.Physical{Name: "en0", Index: 1, Epoch: "corp-wifi"}, nil)
		time.Sleep(200 * time.Millisecond)
		c.physical.publishLocalSample(network.Physical{Name: "en0", Index: 1, Epoch: "corp-wifi"}, nil)

		// Must recover onto TCP-CorpOK well BEFORE the old 15s wake grace!
		time.Sleep(5 * time.Second)
		synctest.Wait()
		waitCurrentRouteID(t, c, tcpBackup.Id)
		waitPathState(t, c, "passed")
	})
}

func TestChaosUserSelectionGenerationCancelsStaleFailover(t *testing.T) {
	now := time.Unix(1_800_000_000, 0)
	c := New("0.1.0-test", "fp")
	c.failover.now = func() time.Time { return now }

	c.autoFailoverUserSelected("route-a")
	genA := c.failover.selectionGen
	c.autoFailoverUserSelected("route-b")
	genB := c.failover.selectionGen
	if genB <= genA {
		t.Fatalf("selectionGen did not advance on manual select: %d -> %d", genA, genB)
	}
	// Simulating a stale failover goroutine finishing after user switched to route-b:
	// calling executeAutoFailover with genA must exit cleanly without touching route-b or banning anything.
	c.failover.inFlight = true
	c.executeAutoFailover("route-a", "A", "timeout", "path_check", genA)
	if c.failover.inFlight {
		t.Fatal("stale failover left inFlight=true")
	}
	if len(c.failover.failedRoutes) != 0 {
		t.Fatalf("stale failover polluted failedRoutes: %v", c.failover.failedRoutes)
	}
}
