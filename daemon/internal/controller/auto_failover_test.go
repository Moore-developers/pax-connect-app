package controller

import (
	"strings"
	"testing"
	"time"

	pb "pax-connect/daemon/gen/proto/paxv1"
	"pax-connect/daemon/internal/config"
)

func TestAutoFailoverPickCandidateAndGuardrails(t *testing.T) {
	now := time.Unix(1_800_000_000, 0)
	c := New("0.1.0-test", "test-fp")
	c.failover.now = func() time.Time { return now }

	cat := config.NewCatalog()
	r1 := config.RouteConfig{NodeProfile: config.NodeProfile{Name: "Slow", ProtocolName: "hysteria2", Server: "s1.example.com", Port: 443}, SchemaVersion: 1, Password: "p", ServerName: "s1.example.com", Transport: "quic", Security: "tls"}
	r2 := r1
	r2.Name, r2.Server, r2.ServerName = "Fast", "s2.example.com", "s2.example.com"
	r3 := r1
	r3.Name, r3.Server, r3.ServerName = "Broken", "s3.example.com", "s3.example.com"

	id1, _, _ := cat.Add(r1)
	id2, _, _ := cat.Add(r2)
	id3, _, _ := cat.Add(r3)

	c.routes = &routesOwner{
		catalog: cat,
		testResults: map[string]routeTestResult{
			id1: {success: true, duration: 280 * time.Millisecond},
			id2: {success: true, duration: 120 * time.Millisecond},
			id3: {success: false},
		},
	}

	// Pick fastest healthy candidate excluding failed id3.
	cand, ok := c.pickFailoverCandidateLocked(id3, now)
	if !ok || cand.record.Config.ID != id2 || cand.latencyMS != 120 {
		t.Fatalf("picked (%v, ok=%v), want Fast (%s, 120ms)", cand.record.Config.Name, ok, id2)
	}

	// Ignored causes must never trigger failover.
	for _, cause := range []string{"tls_confirmation_required", "captive_portal", "physical_network_wait", "network_recovering"} {
		if !isFailoverIgnoredCause(cause) {
			t.Fatalf("cause %q should be ignored by auto-failover", cause)
		}
	}

	// Passing resets consecutive failures; manual select clears cooldown & ban list.
	c.failover.routeID = id2
	c.failover.consecutiveFailures = 1
	c.failover.streak = 2
	c.autoFailoverPassed(id2)
	if c.failover.consecutiveFailures != 0 || c.failover.streak != 0 {
		t.Fatalf("autoFailoverPassed did not reset state: failures=%d streak=%d", c.failover.consecutiveFailures, c.failover.streak)
	}

	c.failover.lastSwitchAt = now
	c.failover.failedRoutes = map[string]time.Time{id3: now}
	c.autoFailoverUserSelected(id1)
	if c.failover.routeID != id1 || !c.failover.lastSwitchAt.IsZero() || len(c.failover.failedRoutes) != 0 {
		t.Fatalf("autoFailoverUserSelected did not clear failover state")
	}

	// Wake grace window suppresses failover within 15s of wake.
	c.autoFailoverMarkWake(now)
	if c.failover.lastWakeAt != now || c.failover.consecutiveFailures != 0 {
		t.Fatalf("autoFailoverMarkWake did not record wake time")
	}
}

func TestAutoFailoverEndToEndTriggersHotSwitchAndEmitsNotice(t *testing.T) {
	core := &switchingCore{}
	c, a, b := switchFixture(t, core)

	// Subscribe to Watch operation stream to verify the exact Menu Bar failover event.
	events := make(chan *pb.OperationResult, 16)
	ch := make(chan *pb.WatchEvent, 32)
	done := make(chan struct{})
	c.mu.Lock()
	c.subscribers[ch] = done
	c.mu.Unlock()
	defer func() {
		c.mu.Lock()
		delete(c.subscribers, ch)
		c.mu.Unlock()
		close(done)
	}()
	go func() {
		for {
			select {
			case ev := <-ch:
				if op := ev.GetOperation(); op != nil {
					select {
					case events <- op:
					default:
					}
				}
			case <-done:
				return
			}
		}
	}()

	// 1st failure must NOT trigger failover yet.
	c.autoFailoverObserveFailure(a.Id, a.Name, "timeout", "path_check")
	time.Sleep(50 * time.Millisecond)
	core.switchMu.Lock()
	afterFirst := core.selected
	core.switchMu.Unlock()
	if afterFirst != a.Id {
		t.Fatalf("switched after single failure: selected=%q, want %q", afterFirst, a.Id)
	}

	// 2nd consecutive failure triggers silent hot-switch to B and emits failover operation event.
	c.autoFailoverObserveFailure(a.Id, a.Name, "timeout", "path_check")

	wantPrefix := "auto-failover|" + a.Id + "|" + b.Id + "|timeout|"
	deadline := time.After(5 * time.Second)
	for {
		select {
		case op := <-events:
			if strings.HasPrefix(op.GetOperationId(), wantPrefix) {
				if !op.GetOk() {
					t.Fatalf("failover operation not ok: %+v", op)
				}
				snap := waitComplete(t, c)
				if snap.GetCurrentRoute().GetId() != b.Id || snap.GetSelectedRouteId() != b.Id {
					t.Fatalf("snapshot did not switch to B: current=%q selected=%q", snap.GetCurrentRoute().GetId(), snap.GetSelectedRouteId())
				}
				core.switchMu.Lock()
				finalCore := core.selected
				core.switchMu.Unlock()
				if finalCore != b.Id {
					t.Fatalf("core runtime did not switch to B: got %q", finalCore)
				}
				return
			}
		case <-deadline:
			t.Fatalf("timed out waiting for auto-failover WatchEvent with prefix %q", wantPrefix)
		}
	}
}
