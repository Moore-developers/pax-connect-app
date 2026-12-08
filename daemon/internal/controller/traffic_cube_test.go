package controller

import (
	"context"
	"testing"
	"time"

	"google.golang.org/protobuf/types/known/timestamppb"

	pb "pax-connect/daemon/gen/proto/paxv1"
	"pax-connect/daemon/internal/config"
	"pax-connect/daemon/internal/historystore"
)

func TestSameTrafficCountersIgnoresAsOf(t *testing.T) {
	t.Parallel()
	a := &pb.TrafficSnapshot{
		AsOf:                   timestamppb.New(time.Unix(1000, 0)),
		UploadBytes:            100,
		DownloadBytes:          200,
		DirectBytes:            50,
		ProxiedBytes:           250,
		ActiveConnections:      3,
		ActiveConnectionsKnown: true,
		CollectionState:        "collecting",
	}
	b := &pb.TrafficSnapshot{
		AsOf:                   timestamppb.New(time.Unix(2000, 0)),
		UploadBytes:            100,
		DownloadBytes:          200,
		DirectBytes:            50,
		ProxiedBytes:           250,
		ActiveConnections:      3,
		ActiveConnectionsKnown: true,
		CollectionState:        "collecting",
	}
	if !sameTrafficCounters(a, b) {
		t.Fatal("expected sameTrafficCounters to ignore AsOf timestamp")
	}
	b.DownloadBytes = 201
	if sameTrafficCounters(a, b) {
		t.Fatal("expected sameTrafficCounters to detect byte delta")
	}
}

func TestTrafficCubeWindowHitAndInvalidation(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	c, _ := newTrafficRPCFixture(t)
	now := SetHistoryFixtureClock(c)

	fact := &config.FlowFact{
		Key:           "cube-flow-1",
		StartedAt:     now.Add(-2 * time.Minute),
		Domain:        "api.example.com",
		IP:            "198.51.100.1",
		Port:          443,
		Transport:     "tcp",
		ApplicationID: "bundle:com.test.cube",
		Application:   "CubeApp",
		Process:       "CubeApp",
		RouteID:       "route-1",
		RouteName:     "HK-01",
		Direction:     "proxy",
		Rule:          "DOMAIN-SUFFIX,example.com",
		RuleSource:    "user",
		ResponseKnown: true,
		ResponseMS:    42,
		Evidence:      "tcp",
	}
	if err := FeedHistoryFixture(t, c, ctx, config.ObservationBatch{
		Session:    "cube-s1",
		Collecting: true,
		Records: []config.Observation{{
			Session:  "cube-s1",
			Sequence: 1,
			At:       now.Add(-2 * time.Minute),
			Kind:     "flow_open",
			Flow:     fact,
			Upload:   1000,
			Download: 5000,
		}},
	}); err != nil {
		t.Fatal(err)
	}

	q := &pb.TrafficQuery{Dimension: "application", Window: "today", GroupApplications: true, Limit: 10}
	p1, err := c.QueryTraffic(ctx, q)
	if err != nil {
		t.Fatal(err)
	}
	if len(p1.Items) != 1 || p1.Items[0].Download != 5000 {
		t.Fatalf("unexpected first page: %+v", p1.Items)
	}

	// Second identical query must hit TrafficCube RCU snapshot.
	p2, hit, err := c.queryTrafficFromCube(ctx, q)
	if err != nil || !hit {
		t.Fatalf("expected TrafficCube hit, got hit=%v err=%v", hit, err)
	}
	if len(p2.Items) != 1 || p2.Items[0].Download != 5000 {
		t.Fatalf("unexpected cached page: %+v", p2.Items)
	}

	// Lazy QueryTrafficDetail using the cube-served ReadToken must work seamlessly.
	detail, err := c.QueryTrafficDetail(ctx, &pb.TrafficDetailRequest{
		ReadToken:        p2.ReadToken,
		RowId:            p2.Items[0].Id,
		GroupConnections: true,
		Limit:            20,
	})
	if err != nil {
		t.Fatalf("QueryTrafficDetail from cube token failed: %v", err)
	}
	if detail.Summary == nil || detail.Summary.Download != 5000 {
		t.Fatalf("unexpected detail summary: %+v", detail.Summary)
	}

	// Feeding new traffic bumps revision and invalidates the old cube entry.
	fact2 := *fact
	fact2.Key = "cube-flow-2"
	fact2.StartedAt = now.Add(-1 * time.Minute)
	if err := FeedHistoryFixture(t, c, ctx, config.ObservationBatch{
		Session:    "cube-s1",
		Collecting: true,
		Records: []config.Observation{{
			Session:  "cube-s1",
			Sequence: 2,
			At:       now.Add(-1 * time.Minute),
			Kind:     "flow_open",
			Flow:     &fact2,
			Upload:   200,
			Download: 3000,
		}},
	}); err != nil {
		t.Fatal(err)
	}
	p3, err := c.QueryTraffic(ctx, q)
	if err != nil {
		t.Fatal(err)
	}
	if len(p3.Items) != 1 || p3.Items[0].Download != 8000 {
		t.Fatalf("expected updated download=8000 after new traffic, got %+v", p3.Items)
	}

	// Today summary cache returns exact updated bytes.
	today, err := c.trafficToday(ctx)
	if err != nil {
		t.Fatal(err)
	}
	if today.DownloadBytes != 8000 || today.UploadBytes != 1200 {
		t.Fatalf("unexpected trafficToday: up=%d down=%d", today.UploadBytes, today.DownloadBytes)
	}
}

func TestTrafficCubeRecentRingFilterAndInvalidation(t *testing.T) {
	t.Parallel()
	tc := newTrafficCube()
	now := time.Now().UTC()
	f := historystore.ColumnTrafficFilter{
		From:      now.Add(-time.Hour),
		Until:     now,
		Dimension: "application",
		Object:    "bundle:com.test.ring",
		AnyExit:   true,
	}
	pts := []*pb.TrafficResponsePoint{
		{ConnectionKey: "k1", StartedAt: timestamppb.New(now.Add(-10 * time.Minute)), Milliseconds: 30},
		{ConnectionKey: "k2", StartedAt: timestamppb.New(now.Add(-5 * time.Minute)), Milliseconds: 45},
	}
	tc.seedRecent(f, pts, 1, 1)

	got, ok := tc.recentForFilter(f, 1, 1)
	if !ok || len(got) != 2 || got[1].Milliseconds != 45 {
		t.Fatalf("expected 2 cached recent points, got ok=%v len=%d", ok, len(got))
	}
	// Generation mismatch invalidates the ring lookup.
	if _, ok := tc.recentForFilter(f, 2, 1); ok {
		t.Fatal("expected miss on logDeletionGen mismatch")
	}
}
