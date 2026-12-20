package controller

import (
	"context"
	"sync/atomic"
	"testing"
	"testing/synctest"
	"time"

	pb "pax-connect/daemon/gen/proto/paxv1"
	"pax-connect/daemon/internal/network"
)

func TestRedTeamIPv6MidSessionDropProactivelyRebuildsEvenWhenIPv4Passes(t *testing.T) {
	t.Parallel()
	synctest.Test(t, func(t *testing.T) {
		c := newTestController(t, &fakeTester{})
		results, stop := operationSink(c)
		defer stop()
		r1 := addRoute(t, c, results, "DualStack-Trojan", "trojan", "198.51.100.40", 443)
		sel, err := c.SelectRoute(context.Background(), &pb.SelectRouteRequest{RouteId: r1.Id, ExpectedRouteRevision: r1.Revision})
		if err != nil {
			t.Fatal(err)
		}
		awaitResult(t, results, sel.OperationId)

		var phys atomic.Value
		phys.Store(network.Physical{Name: "en0", Index: 1, Epoch: "dual-stack", IPv6: true, IPv6State: "available"})
		c.ConfigurePhysicalEgress(func(context.Context) (network.Physical, error) {
			return phys.Load().(network.Physical), nil
		}, func(context.Context, network.Physical) (string, string, string) {
			return "203.0.113.10", "2001:db8::1", ""
		})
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

		core.mu.Lock()
		if core.ipv4Only {
			core.mu.Unlock()
			t.Fatal("expected initial dual-stack core (ipv4Only=false)")
		}
		beforeApply := core.applyCount
		core.mu.Unlock()

		// IPv6 drops mid-session while IPv4 204 probes STILL PASS!
		nextPhys := network.Physical{Name: "en0", Index: 1, Epoch: "ipv4-only-now", IPv6: false, IPv6State: "unavailable"}
		phys.Store(nextPhys)
		c.physical.publishLocalSample(nextPhys, nil)
		select {
		case c.proxy.networkSignal <- struct{}{}:
		default:
		}
		time.Sleep(300 * time.Millisecond)
		synctest.Wait()
		waitPathState(t, c, "passed")

		core.mu.Lock()
		gotApply, gotIPv4Only := core.applyCount, core.ipv4Only
		core.mu.Unlock()
		if gotApply <= beforeApply || !gotIPv4Only {
			t.Fatalf("IPv6 drop did not proactively hot-rebuild TUN: apply=%d->%d ipv4Only=%v", beforeApply, gotApply, gotIPv4Only)
		}
	})
}

func TestRedTeamWiFiDisconnectEmitsWiFiCauseAndJitterFreeRecovery(t *testing.T) {
	t.Parallel()
	synctest.Test(t, func(t *testing.T) {
		c := newTestController(t, &fakeTester{})
		results, stop := operationSink(c)
		defer stop()
		rA := addRoute(t, c, results, "Primary-Route", "trojan", "198.51.100.51", 443)

		sel, err := c.SelectRoute(context.Background(), &pb.SelectRouteRequest{RouteId: rA.Id, ExpectedRouteRevision: rA.Revision})
		if err != nil {
			t.Fatal(err)
		}
		awaitResult(t, results, sel.OperationId)

		var online atomic.Bool
		online.Store(true)
		var epoch atomic.Value
		epoch.Store("wifi-1")
		c.ConfigurePhysicalEgress(func(context.Context) (network.Physical, error) {
			if !online.Load() {
				return network.Physical{}, context.DeadlineExceeded
			}
			return network.Physical{Name: "en0", Index: 1, Epoch: epoch.Load().(string)}, nil
		}, func(context.Context, network.Physical) (string, string, string) { return "203.0.113.11", "", "" })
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

		// Disconnect Wi-Fi (en0): must immediately report waiting_network + wifi_disconnected.
		online.Store(false)
		c.physical.publishLocalSample(network.Physical{}, context.DeadlineExceeded)
		select {
		case c.proxy.networkSignal <- struct{}{}:
		default:
		}
		time.Sleep(100 * time.Millisecond)
		synctest.Wait()

		snap, _ := c.GetSnapshot(context.Background(), &pb.GetSnapshotRequest{})
		if snap.GetCurrentPathCheck().GetState() != "waiting_network" || snap.GetCurrentPathCheck().GetCause() != "wifi_disconnected" {
			t.Fatalf("expected waiting_network/wifi_disconnected, got %s/%s",
				snap.GetCurrentPathCheck().GetState(), snap.GetCurrentPathCheck().GetCause())
		}

		// Reconnect Wi-Fi and inject immediate secondary IPv6/DNS micro-jitter on en0:
		// recovery must complete in sub-second time without being cancelled into stale.
		online.Store(true)
		epoch.Store("wifi-2-v4")
		c.physical.publishLocalSample(network.Physical{Name: "en0", Index: 1, Epoch: "wifi-2-v4"}, nil)
		select {
		case c.proxy.networkSignal <- struct{}{}:
		default:
		}
		time.Sleep(20 * time.Millisecond)
		epoch.Store("wifi-2-v4-dns-jitter")
		c.physical.publishLocalSample(network.Physical{Name: "en0", Index: 1, Epoch: "wifi-2-v4-dns-jitter"}, nil)
		select {
		case c.proxy.networkSignal <- struct{}{}:
		default:
		}
		time.Sleep(300 * time.Millisecond)
		synctest.Wait()
		waitPathState(t, c, "passed")
	})
}

func TestRedTeamExternalTUNPausesAndAutoReclaimsOnClear(t *testing.T) {
	t.Parallel()
	synctest.Test(t, func(t *testing.T) {
		c := newTestController(t, &fakeTester{})
		results, stop := operationSink(c)
		defer stop()
		r1 := addRoute(t, c, results, "HK-Main", "trojan", "198.51.100.70", 443)
		sel, err := c.SelectRoute(context.Background(), &pb.SelectRouteRequest{RouteId: r1.Id, ExpectedRouteRevision: r1.Revision})
		if err != nil {
			t.Fatal(err)
		}
		awaitResult(t, results, sel.OperationId)

		var epoch atomic.Value
		epoch.Store("net-ext-1")
		c.ConfigurePhysicalEgress(func(context.Context) (network.Physical, error) {
			return network.Physical{Name: "en0", Index: 1, Epoch: epoch.Load().(string)}, nil
		}, func(context.Context, network.Physical) (string, string, string) { return "203.0.113.12", "", "" })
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

		// External VPN (utun8) takes over default route while probes fail.
		c.setExternalTUN(&pb.ExternalTUN{Interface: "utun8", Target: "default"})
		core.mu.Lock()
		core.failAllRemaining = 1
		beforeApply := core.applyCount
		core.mu.Unlock()

		epoch.Store("net-ext-2")
		c.physical.publishLocalSample(network.Physical{Name: "en0", Index: 1, Epoch: "net-ext-2"}, nil)
		select {
		case c.proxy.networkSignal <- struct{}{}:
		default:
		}
		time.Sleep(2 * time.Second)
		synctest.Wait()

		core.mu.Lock()
		duringApply := core.applyCount
		core.mu.Unlock()
		if duringApply != beforeApply {
			t.Fatalf("reconciler thrashed applyCore (%d -> %d) while external TUN held routes", beforeApply, duringApply)
		}

		// External VPN disconnects -> Pax must immediately reclaim and recover to passed!
		c.setExternalTUN(nil)
		time.Sleep(1500 * time.Millisecond)
		synctest.Wait()
		waitPathState(t, c, "passed")
	})
}

func TestRedTeamLostCoreBindingRevivesWhileDesired(t *testing.T) {
	t.Parallel()
	synctest.Test(t, func(t *testing.T) {
		c := newTestController(t, &fakeTester{})
		results, stop := operationSink(c)
		defer stop()
		r1 := addRoute(t, c, results, "JP-Revive", "trojan", "198.51.100.80", 443)
		sel, err := c.SelectRoute(context.Background(), &pb.SelectRouteRequest{RouteId: r1.Id, ExpectedRouteRevision: r1.Revision})
		if err != nil {
			t.Fatal(err)
		}
		awaitResult(t, results, sel.OperationId)

		c.ConfigurePhysicalEgress(func(context.Context) (network.Physical, error) {
			return network.Physical{Name: "en0", Index: 1, Epoch: "net-revive"}, nil
		}, func(context.Context, network.Physical) (string, string, string) { return "203.0.113.13", "", "" })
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

		// Simulate core crash/restart into IDLE + lost running binding while desired == true.
		_ = c.query(context.Background(), func(context.Context) {
			c.proxy.running = runningBinding{}
			core.mu.Lock()
			core.status = "IDLE"
			core.mu.Unlock()
			c.ensureReconciler().retryAt = time.Time{}
		})

		time.Sleep(2 * time.Second)
		synctest.Wait()
		waitPathState(t, c, "passed")

		core.mu.Lock()
		status := core.status
		core.mu.Unlock()
		if status != "STARTED" {
			t.Fatalf("lost core binding was not revived: status=%s", status)
		}
	})
}
