package controller

import (
	"context"
	"fmt"
	"testing"
	"time"

	pb "pax-connect/daemon/gen/proto/paxv1"
	"pax-connect/daemon/internal/config"
)

func seedTrafficBenchFixture(b *testing.B, days, apps, domainsPerApp int) (*Controller, string, string) {
	b.Helper()
	ctx := context.Background()
	c, _ := newTrafficRPCFixture(b)
	now := SetHistoryFixtureClock(c)

	var records []config.Observation
	seq := uint64(0)
	for d := 0; d < days; d++ {
		dayBase := now.Add(-time.Duration(d) * 24 * time.Hour)
		if d == 0 {
			dayBase = now.Add(-2 * time.Hour)
		}
		for a := 0; a < apps; a++ {
			appID := fmt.Sprintf("bundle:com.bench.app%02d", a)
			appName := fmt.Sprintf("BenchApp%02d", a)
			for dom := 0; dom < domainsPerApp; dom++ {
				seq++
				at := dayBase.Add(time.Duration((a*domainsPerApp+dom)*7) * time.Second)
				if at.After(now.Add(-time.Second)) {
					at = now.Add(-time.Duration(dom+1) * time.Second)
				}
				key := fmt.Sprintf("bench-%d-%d-%d", d, a, dom)
				routeID := "route-hk"
				routeName := "HK-01"
				dir := "proxy"
				if (a+dom)%3 == 0 {
					routeID = "direct"
					routeName = "直连"
					dir = "direct"
				}
				fact := &config.FlowFact{
					Key:           key,
					StartedAt:     at,
					Domain:        fmt.Sprintf("api%d.service%02d.example.com", dom, a),
					IP:            fmt.Sprintf("198.51.100.%d", (a*domainsPerApp+dom)%250+1),
					Port:          443,
					Transport:     "tcp",
					ApplicationID: appID,
					Application:   appName,
					Process:       appName,
					RouteID:       routeID,
					RouteName:     routeName,
					Direction:     dir,
					Rule:          "DOMAIN-SUFFIX,example.com",
					RuleSource:    "user",
					ResponseKnown: true,
					ResponseMS:    uint64(15 + (a*13+dom*7)%180),
					Evidence:      "tcp",
				}
				records = append(records, config.Observation{
					Session:  "bench-s1",
					Sequence: seq,
					At:       at,
					Kind:     "flow_open",
					Flow:     fact,
					Upload:   uint64(1024 * (dom + 1)),
					Download: uint64(8192 * (a + 1)),
				})
			}
		}
	}
	if err := FeedHistoryFixture(b, c, ctx, config.ObservationBatch{
		Session:    "bench-s1",
		Collecting: true,
		Records:    records,
	}); err != nil {
		b.Fatal(err)
	}

	page, err := c.QueryTraffic(ctx, &pb.TrafficQuery{
		Dimension:         "application",
		Window:            "today",
		GroupApplications: true,
		Limit:             50,
	})
	if err != nil {
		b.Fatal(err)
	}
	if len(page.Items) == 0 {
		b.Fatal("expected non-empty traffic items in benchmark fixture")
	}
	return c, page.ReadToken, page.Items[0].Id
}

func BenchmarkTrafficToday(b *testing.B) {
	c, _, _ := seedTrafficBenchFixture(b, 1, 24, 6)
	ctx := context.Background()
	b.ResetTimer()
	for b.Loop() {
		if _, err := c.trafficToday(ctx); err != nil {
			b.Fatal(err)
		}
	}
}

func BenchmarkQueryTraffic_Today(b *testing.B) {
	c, _, _ := seedTrafficBenchFixture(b, 1, 24, 6)
	ctx := context.Background()
	q := &pb.TrafficQuery{
		Dimension:         "application",
		Window:            "today",
		GroupApplications: true,
		Limit:             50,
	}
	b.ResetTimer()
	for b.Loop() {
		if _, err := c.QueryTraffic(ctx, q); err != nil {
			b.Fatal(err)
		}
	}
}

func BenchmarkQueryTraffic_Week(b *testing.B) {
	c, _, _ := seedTrafficBenchFixture(b, 7, 20, 4)
	ctx := context.Background()
	q := &pb.TrafficQuery{
		Dimension:         "application",
		Window:            "week",
		GroupApplications: true,
		Limit:             50,
	}
	b.ResetTimer()
	for b.Loop() {
		if _, err := c.QueryTraffic(ctx, q); err != nil {
			b.Fatal(err)
		}
	}
}

func BenchmarkQueryTraffic_Month(b *testing.B) {
	c, _, _ := seedTrafficBenchFixture(b, 30, 16, 3)
	ctx := context.Background()
	q := &pb.TrafficQuery{
		Dimension:         "application",
		Window:            "month",
		GroupApplications: true,
		Limit:             50,
	}
	b.ResetTimer()
	for b.Loop() {
		if _, err := c.QueryTraffic(ctx, q); err != nil {
			b.Fatal(err)
		}
	}
}

func BenchmarkQueryTrafficDetail_Grouped(b *testing.B) {
	c, token, rowID := seedTrafficBenchFixture(b, 1, 12, 16)
	ctx := context.Background()
	q := &pb.TrafficDetailRequest{
		ReadToken:        token,
		RowId:            rowID,
		GroupConnections: true,
		Limit:            50,
	}
	b.ResetTimer()
	for b.Loop() {
		if _, err := c.QueryTrafficDetail(ctx, q); err != nil {
			b.Fatal(err)
		}
	}
}
