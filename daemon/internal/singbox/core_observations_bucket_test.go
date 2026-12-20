package singbox

import (
	"context"
	"github.com/sagernet/sing-box/experimental/paxobs"
	"pax-connect/daemon/internal/config"
	"testing"
	"time"
)

// Byte events inside one 5 s window merge into a single sample stamped at the window end (history-storage §4.3).
func TestByteSamplesMergeIntoFiveSecondBuckets(t *testing.T) {
	o := newCoreObservations()
	base := time.Date(2020, 1, 1, 0, 0, 0, 0, time.UTC)
	o.capture(paxobs.Event{ID: "f", Stage: "accepted", At: base, Inbound: "tun", Domain: "example.test", Port: 443, Network: "tcp"})
	for _, b := range []struct {
		at       time.Duration
		up, down int64
	}{{time.Second, 10, 100}, {3 * time.Second, 5, 50}, {4900 * time.Millisecond, 1, 1}, {5 * time.Second, 7, 70}, {7 * time.Second, 2, 20}} {
		o.capture(paxobs.Event{ID: "f", Stage: "bytes", At: base.Add(b.at), Upload: b.up, Download: b.down})
	}
	runtime := &CoreRuntime{observations: o}
	batch := runtime.ReadObservations(context.Background(), "", 0, 256)
	var samples []struct {
		at       time.Time
		up, down uint64
	}
	for _, r := range batch.Records {
		if r.Kind == "sample" {
			samples = append(samples, struct {
				at       time.Time
				up, down uint64
			}{r.At, r.Upload, r.Download})
		}
	}
	if len(samples) != 2 {
		t.Fatalf("expected two 5 s samples, got %+v", samples)
	}
	if want := base.Add(5 * time.Second); !samples[0].at.Equal(want) || samples[0].up != 16 || samples[0].down != 151 {
		t.Fatalf("first bucket must hold 0-5 s bytes at %v: %+v", want, samples[0])
	}
	if want := base.Add(10 * time.Second); !samples[1].at.Equal(want) || samples[1].up != 9 || samples[1].down != 90 {
		t.Fatalf("second bucket must hold 5-10 s bytes at %v: %+v", want, samples[1])
	}
}

func TestRoutingDecisionTimeIsTerminalAndSamplesKeepIt(t *testing.T) {
	o := newCoreObservations()
	at := time.Now().Add(-time.Minute)
	o.capture(paxobs.Event{ID: "route", Stage: "accepted", At: at, Inbound: "tun"})
	o.capture(paxobs.Event{ID: "route", Stage: "matched", At: at.Add(time.Second), Rule: `{"Package":"优先规则","Method":"domain","Target":"example.test"}`})
	o.capture(paxobs.Event{ID: "route", Stage: "routed", At: at.Add(2 * time.Second), Rule: `{"Package":"优先规则","Method":"domain","Target":"example.test"}`, Outbound: "direct"})
	o.capture(paxobs.Event{ID: "route", Stage: "bytes", At: at.Add(3 * time.Second), Upload: 10})
	o.capture(paxobs.Event{ID: "route", Stage: "closed", At: at.Add(4 * time.Second)})
	o.capture(paxobs.Event{ID: "blocked", Stage: "accepted", At: at, Inbound: "tun"})
	o.capture(paxobs.Event{ID: "blocked", Stage: "matched", At: at.Add(5 * time.Second), Rule: `{"Package":"Pax 内置规则","Method":"builtin","Target":"IPv6 流量"}`})
	o.capture(paxobs.Event{ID: "blocked", Stage: "rejected", At: at.Add(6 * time.Second)})
	runtime := &CoreRuntime{observations: o}
	batch := runtime.ReadObservations(context.Background(), "", 0, 256)
	var route, blocked bool
	for _, v := range batch.Records {
		if v.Flow == nil {
			continue
		}
		want := at.Add(time.Second)
		if v.Flow.Direction == "blocked" {
			blocked = true
			want = at.Add(5 * time.Second)
		} else {
			route = true
		}
		if !v.Flow.RoutingMatchedAt.Equal(want) {
			t.Fatalf("%s decision timestamp changed: %v", v.Kind, v.Flow.RoutingMatchedAt)
		}
	}
	if !route || !blocked {
		t.Fatal("missing terminal decision observations")
	}
	if up, down := runtime.LiveByteTotals(); up != 10 || down != 0 {
		t.Fatalf("LiveByteTotals mismatch after close: got (%d, %d), want (10, 0)", up, down)
	}
}

func TestLiveByteTotalsMonotonicAcrossFlushesAndCloses(t *testing.T) {
	o := newCoreObservations()
	base := time.Date(2026, 12, 17, 8, 0, 0, 0, time.UTC)
	o.capture(paxobs.Event{ID: "f1", Stage: "accepted", At: base, Inbound: "tun", Domain: "example.com", Port: 443, Network: "tcp"})
	o.capture(paxobs.Event{ID: "f1", Stage: "routed", At: base, Outbound: "pax-node-1"})
	o.capture(paxobs.Event{ID: "f1", Stage: "bytes", At: base.Add(time.Second), Upload: 1200, Download: 3400})
	runtime := &CoreRuntime{observations: o}
	if up, down := runtime.LiveByteTotals(); up != 1200 || down != 3400 {
		t.Fatalf("mid-bucket LiveByteTotals=(%d,%d), want (1200,3400)", up, down)
	}
	// Crossing 5s bucket flushes f.up/f.down out of shard into o.totals; LiveByteTotals stays monotonic.
	o.capture(paxobs.Event{ID: "f1", Stage: "bytes", At: base.Add(6 * time.Second), Upload: 500, Download: 600})
	if up, down := runtime.LiveByteTotals(); up != 1700 || down != 4000 {
		t.Fatalf("post-flush LiveByteTotals=(%d,%d), want (1700,4000)", up, down)
	}
	o.capture(paxobs.Event{ID: "f1", Stage: "closed", At: base.Add(7 * time.Second)})
	if up, down := runtime.LiveByteTotals(); up != 1700 || down != 4000 {
		t.Fatalf("post-close LiveByteTotals=(%d,%d), want (1700,4000)", up, down)
	}
}

func TestFlushExpiredSamplesEmitsWithoutReadObservations(t *testing.T) {
	o := newCoreObservations()
	var emitted []config.Observation
	o.SetRingSink(func(obs config.Observation) {
		if obs.Kind == "sample" {
			emitted = append(emitted, obs)
		}
	})
	base := time.Date(2026, 12, 17, 9, 0, 0, 0, time.UTC)
	o.capture(paxobs.Event{ID: "keepalive", Stage: "accepted", At: base, Inbound: "tun", Domain: "example.com", Port: 443, Network: "tcp"})
	o.capture(paxobs.Event{ID: "keepalive", Stage: "routed", At: base, Outbound: "pax-node-1"})
	o.capture(paxobs.Event{ID: "keepalive", Stage: "bytes", At: base.Add(time.Second), Upload: 4096, Download: 8192})

	runtime := &CoreRuntime{observations: o}
	// Before 5s bucket ends (at +3s), sample stays buffered.
	runtime.FlushExpiredSamples(base.Add(3 * time.Second))
	if len(emitted) != 0 {
		t.Fatalf("expected 0 samples before bucket close, got %d", len(emitted))
	}
	// Once 5s bucket elapses (at +5s), FlushExpiredSamples pushes to SHM ringSink without ReadObservations.
	runtime.FlushExpiredSamples(base.Add(5 * time.Second))
	if len(emitted) != 1 || emitted[0].Upload != 4096 || emitted[0].Download != 8192 {
		t.Fatalf("expected 1 flushed sample (4096, 8192), got %+v", emitted)
	}
	// Calling again is a zero-work no-op.
	runtime.FlushExpiredSamples(base.Add(6 * time.Second))
	if len(emitted) != 1 {
		t.Fatalf("expected no duplicate flush, got %d samples", len(emitted))
	}
}
