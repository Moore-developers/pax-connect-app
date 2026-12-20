package singbox

import (
	"context"
	"fmt"
	"sync/atomic"
	"testing"
	"time"

	"github.com/sagernet/sing-box/experimental/paxobs"
	"pax-connect/daemon/internal/config"
)

func BenchmarkCoreObservationsCapture(b *testing.B) {
	obs := newCoreObservations()
	base := time.Now()
	b.ReportAllocs()
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		id := fmt.Sprintf("conn-%d", i)
		obs.capture(paxobs.Event{ID: id, Stage: "accepted", Inbound: "tun", Domain: "api.example.com", IP: "93.184.216.34", Port: 443, Network: "tcp", Process: "/Applications/Safari.app/Contents/MacOS/Safari", ProcessStatus: "identified", At: base})
		obs.capture(paxobs.Event{ID: id, Stage: "routed", Domain: "api.example.com", IP: "93.184.216.34", Port: 443, Network: "tcp", Outbound: "pax-node-1", Process: "/Applications/Safari.app/Contents/MacOS/Safari", At: base})
		obs.capture(paxobs.Event{ID: id, Stage: "ready", Duration: 15 * time.Millisecond, At: base})
		obs.capture(paxobs.Event{ID: id, Stage: "closed", At: base})
	}
}

func BenchmarkCoreObservationsReadNearTail(b *testing.B) {
	obs := newCoreObservations()
	base := time.Now().Add(-time.Minute)
	// Fill ring to 32,768 records and 5,000 active flows to model busy runtime.
	for i := 0; i < 5000; i++ {
		id := fmt.Sprintf("active-%d", i)
		obs.capture(paxobs.Event{ID: id, Stage: "accepted", Inbound: "tun", Domain: "live.example.com", IP: "192.0.2.1", Port: 443, Network: "tcp", At: base})
		obs.capture(paxobs.Event{ID: id, Stage: "routed", Domain: "live.example.com", IP: "192.0.2.1", Port: 443, Network: "tcp", Outbound: "direct", At: base})
	}
	for i := 0; i < 32768; i++ {
		obs.append(config.Observation{
			At:   base,
			Kind: "started",
			Flow: &config.FlowFact{Key: fmt.Sprintf("k/%d", i), Domain: "example.com", RouteID: "direct", Direction: "direct", StartedAt: base},
		})
	}
	rt := &CoreRuntime{observations: obs}
	after := obs.sequence - 256
	ctx := context.Background()
	b.ReportAllocs()
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		batch := rt.ReadObservations(ctx, obs.session, after, 256)
		if len(batch.Records) != 256 {
			b.Fatalf("got %d records, want 256", len(batch.Records))
		}
	}
}

func BenchmarkCoreObservationsCaptureBytesParallel(b *testing.B) {
	obs := newCoreObservations()
	base := time.Now()
	const nFlows = 1024
	ids := make([]string, nFlows)
	for i := range ids {
		ids[i] = fmt.Sprintf("flow-%d", i)
		obs.capture(paxobs.Event{ID: ids[i], Stage: "accepted", Inbound: "tun", Domain: "api.example.com", IP: "93.184.216.34", Port: 443, Network: "tcp", At: base})
		obs.capture(paxobs.Event{ID: ids[i], Stage: "routed", Domain: "api.example.com", IP: "93.184.216.34", Port: 443, Network: "tcp", Outbound: "pax-node-1", At: base})
	}
	var counter atomic.Uint64
	b.ReportAllocs()
	b.ResetTimer()
	b.RunParallel(func(pb *testing.PB) {
		for pb.Next() {
			id := ids[counter.Add(1)%nFlows]
			obs.capture(paxobs.Event{ID: id, Stage: "bytes", Upload: 512, Download: 2048, At: base})
		}
	})
}

func BenchmarkCoreObservationsFastBytesParallel(b *testing.B) {
	obs := newCoreObservations()
	base := time.Now()
	const nFlows = 1024
	updaters := make([]func(upload, download int64), nFlows)
	for i := range updaters {
		id := fmt.Sprintf("flow-%d", i)
		obs.capture(paxobs.Event{ID: id, Stage: "accepted", Inbound: "tun", Domain: "api.example.com", IP: "93.184.216.34", Port: 443, Network: "tcp", At: base})
		obs.capture(paxobs.Event{ID: id, Stage: "routed", Domain: "api.example.com", IP: "93.184.216.34", Port: 443, Network: "tcp", Outbound: "pax-node-1", At: base})
		updaters[i] = obs.bindFlowBytes(id)
	}
	var counter atomic.Uint64
	b.ReportAllocs()
	b.ResetTimer()
	b.RunParallel(func(pb *testing.PB) {
		for pb.Next() {
			updaters[counter.Add(1)%nFlows](512, 2048)
		}
	})
}

func TestFastBytesAccountingAndFlush(t *testing.T) {
	obs := newCoreObservations()
	base := time.Now()
	id := "0123456789abcdef0123456789abcdef"
	obs.capture(paxobs.Event{ID: id, Stage: "accepted", Inbound: "tun", Domain: "api.example.com", Port: 443, Network: "tcp", At: base})
	obs.capture(paxobs.Event{ID: id, Stage: "routed", Domain: "api.example.com", Port: 443, Network: "tcp", Outbound: "pax-node-1", At: base})
	update := obs.bindFlowBytes(id)
	if update == nil {
		t.Fatal("expected non-nil fast byte updater")
	}
	update(100, 0)
	update(0, 250)
	update(50, 750)
	if gotUp, gotDown := obs.liveTotals(); gotUp != 150 || gotDown != 1000 {
		t.Fatalf("live totals = (%d, %d), want (150, 1000)", gotUp, gotDown)
	}
	obs.flushDueSamples(time.Now().Add(10 * time.Second))
	var sampleUp, sampleDown uint64
	for _, rec := range obs.snapshotRecords() {
		if rec.Kind == "sample" {
			sampleUp += rec.Upload
			sampleDown += rec.Download
		}
	}
	if sampleUp != 150 || sampleDown != 1000 {
		t.Fatalf("flushed sample totals = (%d, %d), want (150, 1000)", sampleUp, sampleDown)
	}
	// Additional bytes after flush must re-mark dirty and flush cleanly on close.
	update(25, 40)
	obs.capture(paxobs.Event{ID: id, Stage: "closed", At: time.Now()})
	sampleUp, sampleDown = 0, 0
	for _, rec := range obs.snapshotRecords() {
		if rec.Kind == "sample" {
			sampleUp += rec.Upload
			sampleDown += rec.Download
		}
	}
	if sampleUp != 175 || sampleDown != 1040 {
		t.Fatalf("post-close sample totals = (%d, %d), want (175, 1040)", sampleUp, sampleDown)
	}
}

func BenchmarkCoreObservationsCaptureParallel(b *testing.B) {
	obs := newCoreObservations()
	base := time.Now()
	var counter atomic.Uint64
	b.ReportAllocs()
	b.ResetTimer()
	b.RunParallel(func(pb *testing.PB) {
		for pb.Next() {
			n := counter.Add(1)
			id := fmt.Sprintf("c-%d", n)
			obs.capture(paxobs.Event{ID: id, Stage: "accepted", Inbound: "tun", Domain: "api.example.com", IP: "93.184.216.34", Port: 443, Network: "tcp", Process: "/Applications/Safari.app/Contents/MacOS/Safari", ProcessStatus: "identified", At: base})
			obs.capture(paxobs.Event{ID: id, Stage: "bytes", Upload: 1024, Download: 4096, At: base})
			obs.capture(paxobs.Event{ID: id, Stage: "routed", Domain: "api.example.com", IP: "93.184.216.34", Port: 443, Network: "tcp", Outbound: "pax-node-1", Process: "/Applications/Safari.app/Contents/MacOS/Safari", At: base})
			obs.capture(paxobs.Event{ID: id, Stage: "closed", At: base})
		}
	})
}
