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
