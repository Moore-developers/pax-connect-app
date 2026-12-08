package controller

import (
	"context"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"sort"
	"sync/atomic"
	"testing"
	"time"

	"google.golang.org/grpc"
	"google.golang.org/grpc/credentials/insecure"
	pb "pax-connect/daemon/gen/proto/paxv1"
	"pax-connect/daemon/internal/config"
	"pax-connect/daemon/internal/ipc"
)

type countingLogsStore struct {
	logsStore
	recentReads atomic.Int64
}

func (s *countingLogsStore) RecentEvents(ctx context.Context, limit int) ([]config.HistoryEvent, error) {
	s.recentReads.Add(1)
	return s.logsStore.RecentEvents(ctx, limit)
}

func TestLogHotRingZeroSQLiteRecentReadsAndReset(t *testing.T) {
	t.Parallel()
	dir := newLogsTestDir(t)
	c, _ := newLogsTestController(t, dir)
	ctx := context.Background()

	job, err := c.logJob()
	if err != nil {
		t.Fatal(err)
	}
	counter := &countingLogsStore{logsStore: job.logs}
	job.logs = counter
	c.logRing = newLogHotRing()

	meta, ok := c.logStateSnapshot()
	if !ok {
		t.Fatal("missing initial log state")
	}

	// Cold start: first recentLogs reads SQLite once and seeds the hot ring.
	_ = c.recentLogs(ctx)
	if got := counter.recentReads.Load(); got != 1 {
		t.Fatalf("expected 1 cold SQLite read, got %d", got)
	}

	// Feed 25 live observations into the hot ring and call recentLogs repeatedly: 0 SQLite reads.
	now := time.Now()
	for i := 0; i < 25; i++ {
		at := now.Add(time.Duration(i) * time.Millisecond)
		obs := config.Observation{
			Session:  "sess-hot",
			Sequence: uint64(i + 1),
			At:       at,
			Kind:     "ready",
			Flow: &config.FlowFact{
				Key:         fmt.Sprintf("sess-hot:%d", i+1),
				Domain:      fmt.Sprintf("live-%d.example.com", i),
				IP:          "93.184.216.34",
				Port:        443,
				Transport:   "tcp",
				Direction:   "proxy",
				RouteID:     "route-1",
				RouteName:   "Tokyo",
				StartedAt:   at,
				Application: "Safari",
			},
			Download: 4096,
		}
		c.observeLiveBatch(config.ObservationBatch{
			Session:    "sess-hot",
			Collecting: true,
			Records:    []config.Observation{obs},
		}, at)

		rows := c.recentLogs(ctx)
		if len(rows) == 0 {
			t.Fatalf("expected non-empty recentLogs from hot ring at iter %d", i)
		}
	}
	if got := counter.recentReads.Load(); got != 1 {
		t.Fatalf("expected 0 additional SQLite reads during live stream, total got %d", got)
	}
	if rows := c.recentLogs(ctx); len(rows) != 20 {
		t.Fatalf("expected bounded 20 recent logs, got %d", len(rows))
	}

	// Hard invalidation (ClearGeneration bump) must wipe the ring cleanly.
	meta.ClearGeneration++
	meta.SummaryGeneration = "cleared-summary"
	c.acceptLogMeta(meta)
	if _, hit := c.logRing.recentProductLogs(20, meta); hit {
		t.Fatal("expected hot ring cache miss after hard invalidation")
	}
}

func TestLogHotRingWatchLivePushLatencyAndVisibility(t *testing.T) {
	t.Parallel()
	dir := newLogsTestDir(t)
	c, _ := newLogsTestController(t, dir)
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()

	sockDir, err := os.MkdirTemp("", "pax-hot-")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.RemoveAll(sockDir) })
	sockDir, err = filepath.EvalSymlinks(sockDir)
	if err != nil {
		t.Fatal(err)
	}
	socket := filepath.Join(sockDir, "p.sock")
	listener, err := ipc.ListenUser(socket)
	if err != nil {
		t.Fatal(err)
	}
	server := grpc.NewServer()
	pb.RegisterPaxServiceServer(server, c)
	done := make(chan struct{})
	go func() {
		defer close(done)
		_ = server.Serve(listener)
	}()
	t.Cleanup(func() {
		server.Stop()
		_ = listener.Close()
		<-done
	})

	conn, err := grpc.NewClient("passthrough:///hot-ring-test",
		grpc.WithTransportCredentials(insecure.NewCredentials()),
		grpc.WithContextDialer(func(ctx context.Context, _ string) (net.Conn, error) {
			return (&net.Dialer{}).DialContext(ctx, "unix", socket)
		}))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = conn.Close() })
	client := pb.NewPaxServiceClient(conn)

	// Verify Hello advertises the live push capability.
	hello, err := client.Hello(ctx, &pb.HelloRequest{ClientVersion: "test", ProtocolVersion: ipc.ProtocolVersion})
	if err != nil {
		t.Fatal(err)
	}
	foundCap := false
	for _, capName := range hello.Capabilities {
		if capName == "history.logs.live_push.v1" {
			foundCap = true
			break
		}
	}
	if !foundCap {
		t.Fatalf("Hello capabilities missing history.logs.live_push.v1: %v", hello.Capabilities)
	}

	stream, err := client.Watch(ctx, &pb.WatchRequest{FromSeq: 0})
	if err != nil {
		t.Fatal(err)
	}
	first, err := stream.Recv()
	if err != nil {
		t.Fatal(err)
	}
	if first.GetSnapshot() == nil {
		t.Fatalf("expected initial snapshot frame, got %T", first.Payload)
	}

	// While logs page is NOT visible, observeLiveBatch must NOT emit WatchEvent_LogLiveDelta.
	now := time.Now()
	c.observeLiveBatch(config.ObservationBatch{
		Session:    "sess-hidden",
		Collecting: true,
		Records: []config.Observation{{
			Session:  "sess-hidden",
			Sequence: 1,
			At:       now,
			Kind:     "ready",
			Flow: &config.FlowFact{
				Key:       "sess-hidden:1",
				Domain:    "hidden.example.com",
				StartedAt: now,
			},
		}},
	}, now)

	// Declare logs page visible.
	if _, err := client.SetViewVisibility(ctx, &pb.ViewVisibility{Views: []string{"logs"}}); err != nil {
		t.Fatal(err)
	}

	// Measure end-to-end daemon hot-ring -> Unix Socket WatchEvent_LogLiveDelta latency.
	const samples = 20
	latencies := make([]time.Duration, 0, samples)
	for i := 0; i < samples; i++ {
		at := time.Now()
		wantDomain := fmt.Sprintf("push-%d.example.com", i)
		start := time.Now()
		c.observeLiveBatch(config.ObservationBatch{
			Session:    "sess-live",
			Collecting: true,
			Records: []config.Observation{{
				Session:  "sess-live",
				Sequence: uint64(i + 1),
				At:       at,
				Kind:     "ready",
				Flow: &config.FlowFact{
					Key:         fmt.Sprintf("sess-live:%d", i+1),
					Domain:      wantDomain,
					IP:          "1.1.1.1",
					Port:        443,
					Transport:   "tcp",
					Direction:   "proxy",
					RouteID:     "route-1",
					RouteName:   "Tokyo",
					StartedAt:   at,
					Application: "Chrome",
				},
				Download: 2048,
			}},
		}, at)

		for {
			ev, err := stream.Recv()
			if err != nil {
				t.Fatalf("Watch.Recv failed on iter %d: %v", i, err)
			}
			delta := ev.GetLogLiveDelta()
			if delta == nil {
				continue // skip unrelated HistoryDelta if any
			}
			elapsed := time.Since(start)
			latencies = append(latencies, elapsed)
			if len(delta.Records) != 1 || delta.Records[0].GetFlow().GetDomain() != wantDomain {
				t.Fatalf("unexpected delta records: %+v", delta.Records)
			}
			break
		}
	}

	sort.Slice(latencies, func(i, j int) bool { return latencies[i] < latencies[j] })
	p50 := latencies[len(latencies)/2]
	p95 := latencies[(len(latencies)*95)/100]
	maxLat := latencies[len(latencies)-1]
	t.Logf("HotRing->UnixSocket Watch LogLiveDelta latency (%d samples): p50=%v p95=%v max=%v", samples, p50, p95, maxLat)
	if p95 > 5*time.Millisecond {
		t.Fatalf("p95 latency %v exceeds 5ms budget", p95)
	}
}
