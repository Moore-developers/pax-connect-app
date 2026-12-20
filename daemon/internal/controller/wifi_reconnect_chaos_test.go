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

func TestChaosWiFiSameSSIDWarmupSelfHealsWithoutWrongfulFailoverOrHotRebuild(t *testing.T) {
	t.Parallel()
	synctest.Test(t, func(t *testing.T) {
		c := newTestController(t, &fakeTester{})
		results, stop := operationSink(c)
		defer stop()

		primary := addRoute(t, c, results, "LA-CF", "trojan", "198.51.100.1", 443)
		backup := addRoute(t, c, results, "LA-Backup", "trojan", "203.0.113.2", 443)
		primaryTag := resolvedRuntimeTag(t, c, primary.Id)
		backupTag := resolvedRuntimeTag(t, c, backup.Id)

		sel, err := c.SelectRoute(context.Background(), &pb.SelectRouteRequest{RouteId: primary.Id, ExpectedRouteRevision: primary.Revision})
		if err != nil {
			t.Fatal(err)
		}
		awaitResult(t, results, sel.OperationId)

		var online atomic.Bool
		online.Store(true)
		var physIPv6 atomic.Bool
		physIPv6.Store(true)
		var physicalInternetReady atomic.Bool
		physicalInternetReady.Store(true)
		var resetCalls atomic.Int32

		c.ConfigurePhysicalEgress(func(context.Context) (network.Physical, error) {
			if !online.Load() {
				return network.Physical{}, context.DeadlineExceeded
			}
			ipv6 := physIPv6.Load()
			state := "unavailable"
			if ipv6 {
				state = "available"
			}
			return network.Physical{Name: "en0", Index: 1, Epoch: "same-wifi-epoch", IPv6: ipv6, IPv6State: state}, nil
		}, func(context.Context, network.Physical) (string, string, string) {
			return "203.0.113.1", "2001:db8::1", ""
		})
		time.Sleep(300 * time.Millisecond)

		core := newProgrammableChaosCore()
		c.ConfigureUserMode(func() {}, 0)
		c.ConfigureCoreSession(core)
		c.ConfigureCoreNetworkReset(func(context.Context, string, bool) error {
			resetCalls.Add(1)
			return nil
		})
		c.ConfigurePhysicalInternetCheck(func(context.Context, network.Physical) bool {
			return physicalInternetReady.Load()
		})
		disableCaptiveProbe(t, c)
		on, err := c.SetProxyEnabled(context.Background(), &pb.SetProxyEnabledRequest{Enabled: true})
		if err != nil {
			t.Fatal(err)
		}
		awaitResult(t, results, on.OperationId)
		waitPathState(t, c, "passed")
		defer func() { _ = c.CloseProxy(context.Background()) }()

		core.mu.Lock()
		applyBefore := core.applyCount
		core.mu.Unlock()

		// 1) Wi-Fi disconnects completely.
		online.Store(false)
		physicalInternetReady.Store(false)
		c.physical.publishLocalSample(network.Physical{}, context.DeadlineExceeded)
		select {
		case c.proxy.networkSignal <- struct{}{}:
		default:
		}
		time.Sleep(200 * time.Millisecond)
		synctest.Wait()

		// 2) Wi-Fi reconnects to the SAME SSID/IP: IPv4 arrives first (IPv6 SLAAC not yet ready),
		// and router takes 4.5s before forwarding external packets (proxy probe fails during warmup).
		online.Store(true)
		physIPv6.Store(false)
		core.mu.Lock()
		core.failTags[primaryTag] = true
		core.mu.Unlock()
		core.raceMu.Lock()
		core.raceLiveTags[backupTag] = 40 * time.Millisecond
		core.raceMu.Unlock()

		c.physical.publishLocalSample(network.Physical{Name: "en0", Index: 1, Epoch: "same-wifi-epoch", IPv6: false, IPv6State: "unavailable"}, nil)
		select {
		case c.proxy.networkSignal <- struct{}{}:
		default:
		}

		// Simulate 4.5s of Wi-Fi router warmup + passive blackhole burst while physical Internet is not ready.
		time.Sleep(2 * time.Second)
		c.ObserveCoreBlackhole(primaryTag, true)
		time.Sleep(2500 * time.Millisecond)
		synctest.Wait()

		// Must stay smoothly in checking/network_recovering on Primary (0 hot rebuilds, 0 wrongful failover!).
		snapMid, _ := c.GetSnapshot(context.Background(), &pb.GetSnapshotRequest{})
		if snapMid.GetCurrentRoute().GetId() != primary.Id {
			t.Fatalf("wrongfully switched away from primary during Wi-Fi warmup: got %q", snapMid.GetCurrentRoute().GetName())
		}
		if snapMid.GetCurrentPathCheck().GetState() != "checking" {
			t.Fatalf("expected smooth checking state during Wi-Fi warmup, got state=%q cause=%q",
				snapMid.GetCurrentPathCheck().GetState(), snapMid.GetCurrentPathCheck().GetCause())
		}
		core.mu.Lock()
		applyMid, switchMid := core.applyCount, core.switchCount
		core.mu.Unlock()
		if applyMid != applyBefore {
			t.Fatalf("SLAAC/warmup triggered premature hot_rebuild: apply=%d->%d", applyBefore, applyMid)
		}
		if switchMid != 0 {
			t.Fatalf("wrongful failover during Wi-Fi warmup: switchCount=%d", switchMid)
		}
		if resetCalls.Load() < 1 {
			t.Fatalf("expected forced ResetNetwork on offline->online network_return, got %d resets", resetCalls.Load())
		}

		// 3) At T=4.5s router forwarding + IPv6 SLAAC come online -> self-heals on Primary immediately!
		physIPv6.Store(true)
		physicalInternetReady.Store(true)
		core.mu.Lock()
		delete(core.failTags, primaryTag)
		core.mu.Unlock()

		time.Sleep(2500 * time.Millisecond)
		synctest.Wait()
		waitPathState(t, c, "passed")
		snapFinal, _ := c.GetSnapshot(context.Background(), &pb.GetSnapshotRequest{})
		if snapFinal.GetCurrentRoute().GetId() != primary.Id {
			t.Fatalf("final route drifted from primary: got %q", snapFinal.GetCurrentRoute().GetName())
		}
		if resetCalls.Load() < 2 {
			t.Fatalf("expected second ResetNetwork when physical Internet became ready, got %d resets", resetCalls.Load())
		}
	})
}

func TestChaosOfflineBlackholeDoesNotOverwriteWifiDisconnected(t *testing.T) {
	t.Parallel()
	synctest.Test(t, func(t *testing.T) {
		c := newTestController(t, &fakeTester{})
		results, stop := operationSink(c)
		defer stop()

		primary := addRoute(t, c, results, "LA-CF", "trojan", "198.51.100.1", 443)
		primaryTag := resolvedRuntimeTag(t, c, primary.Id)
		sel, err := c.SelectRoute(context.Background(), &pb.SelectRouteRequest{RouteId: primary.Id, ExpectedRouteRevision: primary.Revision})
		if err != nil {
			t.Fatal(err)
		}
		awaitResult(t, results, sel.OperationId)

		var online atomic.Bool
		online.Store(true)
		c.ConfigurePhysicalEgress(func(context.Context) (network.Physical, error) {
			if !online.Load() {
				return network.Physical{}, context.DeadlineExceeded
			}
			return network.Physical{Name: "en0", Index: 1, Epoch: "wifi-1", IPv6: true, IPv6State: "available"}, nil
		}, func(context.Context, network.Physical) (string, string, string) {
			return "203.0.113.1", "2001:db8::1", ""
		})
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

		// Disconnect Wi-Fi -> state must enter waiting_network / wifi_disconnected.
		online.Store(false)
		c.physical.publishLocalSample(network.Physical{}, context.DeadlineExceeded)
		select {
		case c.proxy.networkSignal <- struct{}{}:
		default:
		}
		time.Sleep(200 * time.Millisecond)
		synctest.Wait()

		snapOffline, _ := c.GetSnapshot(context.Background(), &pb.GetSnapshotRequest{})
		if snapOffline.GetCurrentPathCheck().GetState() != "waiting_network" || snapOffline.GetCurrentPathCheck().GetCause() != "wifi_disconnected" {
			t.Fatalf("expected waiting_network/wifi_disconnected, got state=%q cause=%q",
				snapOffline.GetCurrentPathCheck().GetState(), snapOffline.GetCurrentPathCheck().GetCause())
		}

		// Background app connection failures fire blackhole signals while still offline.
		// Neither directHealthy=false nor directHealthy=true may overwrite waiting_network with stale/checking.
		c.ObserveCoreBlackhole(primaryTag, false)
		c.ObserveCoreBlackhole(primaryTag, true)
		c.triggerPassivePathVerify("blackhole_verify")
		time.Sleep(500 * time.Millisecond)
		synctest.Wait()

		snapAfter, _ := c.GetSnapshot(context.Background(), &pb.GetSnapshotRequest{})
		if snapAfter.GetCurrentPathCheck().GetState() != "waiting_network" || snapAfter.GetCurrentPathCheck().GetCause() != "wifi_disconnected" {
			t.Fatalf("offline blackhole overwrote wifi_disconnected: got state=%q cause=%q",
				snapAfter.GetCurrentPathCheck().GetState(), snapAfter.GetCurrentPathCheck().GetCause())
		}
	})
}

func TestChaosWiFiReconnectWaitsForCoreDefaultInterfaceBeforeEscalating(t *testing.T) {
	t.Parallel()
	synctest.Test(t, func(t *testing.T) {
		c := newTestController(t, &fakeTester{})
		results, stop := operationSink(c)
		defer stop()

		primary := addRoute(t, c, results, "LA-CF", "trojan", "198.51.100.1", 443)
		backup := addRoute(t, c, results, "LA-Backup", "trojan", "203.0.113.2", 443)
		primaryTag := resolvedRuntimeTag(t, c, primary.Id)

		sel, err := c.SelectRoute(context.Background(), &pb.SelectRouteRequest{RouteId: primary.Id, ExpectedRouteRevision: primary.Revision})
		if err != nil {
			t.Fatal(err)
		}
		awaitResult(t, results, sel.OperationId)

		var online atomic.Bool
		online.Store(true)
		var coreIfaceReady atomic.Bool
		coreIfaceReady.Store(true)
		var resetCalls atomic.Int32

		c.ConfigurePhysicalEgress(func(context.Context) (network.Physical, error) {
			if !online.Load() {
				return network.Physical{}, context.DeadlineExceeded
			}
			return network.Physical{Name: "en0", Index: 1, Epoch: "wifi-core-lag", IPv6: true, IPv6State: "available"}, nil
		}, func(context.Context, network.Physical) (string, string, string) {
			return "203.0.113.1", "2001:db8::1", ""
		})
		time.Sleep(300 * time.Millisecond)

		core := newProgrammableChaosCore()
		c.ConfigureUserMode(func() {}, 0)
		c.ConfigureCoreSession(core)
		c.ConfigureCandidateRacer(core)
		c.ConfigureCoreNetworkReset(func(context.Context, string, bool) error {
			resetCalls.Add(1)
			return nil
		})
		// Direct IP_BOUND_IF physical probe returns true immediately, while sing-tun's
		// DefaultInterfaceMonitor is still nil for 2.5s due to macOS route churn.
		c.ConfigurePhysicalInternetCheck(func(context.Context, network.Physical) bool {
			return true
		})
		c.ConfigureCoreInterfaceReady(func() bool {
			return coreIfaceReady.Load()
		})
		disableCaptiveProbe(t, c)
		on, err := c.SetProxyEnabled(context.Background(), &pb.SetProxyEnabledRequest{Enabled: true})
		if err != nil {
			t.Fatal(err)
		}
		awaitResult(t, results, on.OperationId)
		waitPathState(t, c, "passed")
		defer func() { _ = c.CloseProxy(context.Background()) }()

		core.mu.Lock()
		applyBefore := core.applyCount
		core.mu.Unlock()

		// 1) Wi-Fi drops and sing-tun clears DefaultInterface to nil.
		online.Store(false)
		coreIfaceReady.Store(false)
		c.physical.publishLocalSample(network.Physical{}, context.DeadlineExceeded)
		select {
		case c.proxy.networkSignal <- struct{}{}:
		default:
		}
		time.Sleep(200 * time.Millisecond)
		synctest.Wait()

		// 2) Wi-Fi returns, IP_BOUND_IF succeeds, but sing-box DefaultInterfaceMonitor is still nil
		// so all sing-box dials (primary and backup) fail instantly in 1-4ms.
		online.Store(true)
		core.mu.Lock()
		core.failTags[primaryTag] = true
		core.mu.Unlock()
		_ = backup
		c.physical.publishLocalSample(network.Physical{Name: "en0", Index: 1, Epoch: "wifi-core-lag", IPv6: true, IPv6State: "available"}, nil)
		select {
		case c.proxy.networkSignal <- struct{}{}:
		default:
		}

		time.Sleep(2500 * time.Millisecond)
		synctest.Wait()

		// Must stay in warmup (no premature hot_rebuild, no false L2_exhausted/all_routes_unreachable).
		snapMid, _ := c.GetSnapshot(context.Background(), &pb.GetSnapshotRequest{})
		if snapMid.GetCurrentPathCheck().GetState() == "failed" {
			t.Fatalf("falsely failed while sing-box DefaultInterface was nil: cause=%q", snapMid.GetCurrentPathCheck().GetCause())
		}
		core.mu.Lock()
		applyMid, switchMid := core.applyCount, core.switchCount
		core.mu.Unlock()
		if applyMid != applyBefore {
			t.Fatalf("premature hot_rebuild while DefaultInterface was nil: apply=%d->%d", applyBefore, applyMid)
		}
		if switchMid != 0 {
			t.Fatalf("wrongful failover while DefaultInterface was nil: switchCount=%d", switchMid)
		}

		// 3) sing-tun finishes its 1s debounce and populates DefaultInterface -> self-heals on Primary!
		coreIfaceReady.Store(true)
		core.mu.Lock()
		delete(core.failTags, primaryTag)
		core.mu.Unlock()

		time.Sleep(2500 * time.Millisecond)
		synctest.Wait()
		waitPathState(t, c, "passed")
		if resetCalls.Load() < 2 {
			t.Fatalf("expected physical_ready ResetNetwork once DefaultInterface returned, got %d", resetCalls.Load())
		}
	})
}

func TestChaosSLAACGraceBlocksPrematureHotRebuildOnSecondFailure(t *testing.T) {
	t.Parallel()
	synctest.Test(t, func(t *testing.T) {
		c := newTestController(t, &fakeTester{})
		results, stop := operationSink(c)
		defer stop()

		primary := addRoute(t, c, results, "LA-CF", "trojan", "198.51.100.1", 443)
		primaryTag := resolvedRuntimeTag(t, c, primary.Id)
		sel, err := c.SelectRoute(context.Background(), &pb.SelectRouteRequest{RouteId: primary.Id, ExpectedRouteRevision: primary.Revision})
		if err != nil {
			t.Fatal(err)
		}
		awaitResult(t, results, sel.OperationId)

		var online atomic.Bool
		online.Store(true)
		c.ConfigurePhysicalEgress(func(context.Context) (network.Physical, error) {
			if !online.Load() {
				return network.Physical{}, context.DeadlineExceeded
			}
			return network.Physical{Name: "en0", Index: 1, Epoch: "wifi-slaac-2", IPv6: true, IPv6State: "available"}, nil
		}, func(context.Context, network.Physical) (string, string, string) {
			return "203.0.113.1", "2001:db8::1", ""
		})
		time.Sleep(300 * time.Millisecond)

		core := newProgrammableChaosCore()
		c.ConfigureUserMode(func() {}, 0)
		c.ConfigureCoreSession(core)
		c.ConfigurePhysicalInternetCheck(func(context.Context, network.Physical) bool { return true })
		c.ConfigureCoreInterfaceReady(func() bool { return true })
		disableCaptiveProbe(t, c)
		on, err := c.SetProxyEnabled(context.Background(), &pb.SetProxyEnabledRequest{Enabled: true})
		if err != nil {
			t.Fatal(err)
		}
		awaitResult(t, results, on.OperationId)
		waitPathState(t, c, "passed")
		defer func() { _ = c.CloseProxy(context.Background()) }()

		core.mu.Lock()
		applyBefore := core.applyCount
		core.mu.Unlock()

		// Disconnect and reconnect Wi-Fi, with transient failure during the first 1.5s (< slaacRebuildGrace).
		online.Store(false)
		c.physical.publishLocalSample(network.Physical{}, context.DeadlineExceeded)
		select {
		case c.proxy.networkSignal <- struct{}{}:
		default:
		}
		time.Sleep(200 * time.Millisecond)
		synctest.Wait()

		online.Store(true)
		core.mu.Lock()
		core.failTags[primaryTag] = true
		core.mu.Unlock()
		c.physical.publishLocalSample(network.Physical{Name: "en0", Index: 1, Epoch: "wifi-slaac-2", IPv6: true, IPv6State: "available"}, nil)
		select {
		case c.proxy.networkSignal <- struct{}{}:
		default:
		}

		// After 1.2s (inside 2.5s slaacRebuildGrace), 2 failures have occurred (T=0 and T=400ms),
		// yet hot_rebuild MUST still be suppressed.
		time.Sleep(1200 * time.Millisecond)
		synctest.Wait()
		core.mu.Lock()
		applyInsideGrace := core.applyCount
		delete(core.failTags, primaryTag)
		core.mu.Unlock()
		if applyInsideGrace != applyBefore {
			t.Fatalf("hot_rebuild fired inside 2.5s slaacRebuildGrace: apply=%d->%d", applyBefore, applyInsideGrace)
		}

		// Route recovers smoothly without any TUN teardown.
		time.Sleep(2 * time.Second)
		synctest.Wait()
		waitPathState(t, c, "passed")
	})
}
