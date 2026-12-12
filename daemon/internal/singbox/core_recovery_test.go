//go:build integration && with_clash_api

package singbox

import (
	"context"
	"fmt"
	"path/filepath"
	"testing"
	"time"
)

func TestCoreRecoveryLevel0FlapDampeningAndRoutingPreserved(t *testing.T) {
	node := selectorNode(t, "PROXY-A")
	port := freeLoopbackPort(t)
	profile := fmt.Sprintf(`{"experimental":{"clash_api":{},"cache_file":{"path":%q}},"inbounds":[{"type":"mixed","listen":"127.0.0.1","listen_port":%d}],"outbounds":[{"type":"selector","tag":"proxy","outbounds":["A"],"default":"A"},{"type":"socks","tag":"A","server":"127.0.0.1","server_port":%s},{"type":"direct","tag":"direct"}],"route":{"final":"proxy","rules":[{"ip_cidr":["127.0.0.0/8"],"outbound":"direct"}]}}`, filepath.Join(t.TempDir(), "cache.db"), port, mustNodePort(t, node))

	r := NewCoreRuntime(context.Background())
	defer r.Close()
	if err := r.Apply(profile); err != nil {
		t.Fatal(err)
	}
	defer func() { _ = r.Clear() }()

	// 1) Pre-sleep flow works through proxy.
	flow1 := socksFlow(t, port, "192.0.2.10:80")
	flowReply(t, flow1, "PROXY-A")

	// 2) Sleep proactively closes connections; wake runs full Level-0 ResetNetworkState.
	epochBefore := r.RecoveryEpoch()
	if err := r.SetPaused(true); err != nil {
		t.Fatal(err)
	}
	_ = flow1.SetReadDeadline(time.Now().Add(500 * time.Millisecond))
	var b [1]byte
	if _, err := flow1.Read(b[:]); err == nil {
		t.Fatal("pre-sleep flow survived sleep pause")
	}

	wakeStart := time.Now()
	if err := r.SetPaused(false); err != nil {
		t.Fatal(err)
	}
	if time.Since(wakeStart) >= time.Second {
		t.Fatalf("Level-0 wake reset took %v, want < 1s", time.Since(wakeStart))
	}
	if r.RecoveryEpoch() <= epochBefore {
		t.Fatal("wake reset did not advance recoveryEpoch")
	}

	// 3) Post-wake proxy flow works immediately without instance rebuild.
	flow2 := socksFlow(t, port, "192.0.2.11:80")
	flowReply(t, flow2, "PROXY-A")

	// 4) Kernel network change resets stale connections and new flow succeeds immediately.
	r.HandleKernelNetworkChange(context.Background())
	_ = flow2.SetReadDeadline(time.Now().Add(500 * time.Millisecond))
	if _, err := flow2.Read(b[:]); err == nil {
		t.Fatal("old flow survived kernel network change")
	}
	flow3 := socksFlow(t, port, "192.0.2.12:80")
	flowReply(t, flow3, "PROXY-A")

	// 5) Flap dampening: rapid burst of 8 non-forced resets within <1s caps actual resets.
	resetsBefore := r.RecoveryResetCount()
	for i := 0; i < 8; i++ {
		_ = r.ResetNetworkState(context.Background(), "flap", false)
	}
	if delta := r.RecoveryResetCount() - resetsBefore; delta > recoveryFlapLimit {
		t.Fatalf("flap dampening failed: executed %d resets in burst (limit %d)", delta, recoveryFlapLimit)
	}
}

func TestCorePassiveBlackholeGuardTriggersAndResetsOnSuccess(t *testing.T) {
	g := &passiveBlackholeGuard{}
	now := time.Now()

	// 2 failures followed by 1 success must NOT trigger reset.
	if g.recordFailure(now) {
		t.Fatal("triggered on 1st failure")
	}
	if g.recordFailure(now.Add(100 * time.Millisecond)) {
		t.Fatal("triggered on 2nd failure")
	}
	g.recordSuccess()
	if g.recordFailure(now.Add(200 * time.Millisecond)) {
		t.Fatal("success did not clear failure window")
	}

	// 3 consecutive failures within 2s MUST trigger reset.
	if g.recordFailure(now.Add(300 * time.Millisecond)) {
		t.Fatal("triggered early on 2nd consecutive failure")
	}
	if !g.recordFailure(now.Add(400 * time.Millisecond)) {
		t.Fatal("did not trigger on 3rd consecutive failure within window")
	}
	if !g.consumeReset() {
		t.Fatal("pendingReset not set")
	}
	if g.consumeReset() {
		t.Fatal("pendingReset not cleared after consume")
	}

	// Cooldown prevents re-triggering within 5s.
	for i := 0; i < 5; i++ {
		if g.recordFailure(now.Add(time.Duration(500+i*50) * time.Millisecond)) {
			t.Fatal("triggered inside blackhole cooldown")
		}
	}
}
