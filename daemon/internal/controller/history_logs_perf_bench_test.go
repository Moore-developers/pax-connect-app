package controller

import (
	"context"
	"fmt"
	"testing"
	"time"

	pb "pax-connect/daemon/gen/proto/paxv1"
	"pax-connect/daemon/internal/config"
)

func buildMediumLogFixture(b testing.TB, connections int) *Controller {
	b.Helper()
	c, p := newLogsTestController(b, newLogsTestDir(b))
	base := time.Now().Add(-time.Minute)
	seq := uint64(0)
	const chunk = 500
	for start := 0; start < connections; start += chunk {
		end := min(connections, start+chunk)
		batch := config.ObservationBatch{Session: "bench", Collecting: true}
		for i := start; i < end; i++ {
			started := base.Add(-time.Duration(i%30) * time.Second)
			closed := started.Add(time.Second)
			flow := config.FlowFact{
				Key:                fmt.Sprintf("bench/1/%d", i),
				Domain:             fmt.Sprintf("target-%d.example.test", i%200),
				ApplicationID:      "bench.app",
				Application:        "BenchApp",
				IP:                 fmt.Sprintf("192.0.2.%d", i%250+1),
				Port:               443,
				Transport:          "tcp",
				RouteID:            "direct",
				RouteName:          "直连",
				Direction:          "direct",
				StartedAt:          started,
				ClosedAt:           &closed,
				EstablishmentState: "ready",
				EstablishmentMS:    12,
			}
			for _, kind := range []string{"started", "ready", "closed"} {
				seq++
				obs := config.Observation{Session: batch.Session, Sequence: seq, At: started, Kind: kind, Flow: &flow}
				if kind == "closed" {
					obs.Upload, obs.Download = 12000, 240000
				}
				batch.Records = append(batch.Records, obs)
			}
		}
		batch.HighWater = seq
		p.feed(batch)
	}
	return c
}

func BenchmarkQueryLogsMediumFirstPage(b *testing.B) {
	c := buildMediumLogFixture(b, 2000)
	ctx := context.Background()
	q := &pb.LogQuery{View: "activity", Limit: 100}
	b.ReportAllocs()
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		page, err := c.QueryLogs(ctx, q)
		if err != nil || len(page.Records) != 100 {
			b.Fatalf("records=%d err=%v", len(page.GetRecords()), err)
		}
	}
}
