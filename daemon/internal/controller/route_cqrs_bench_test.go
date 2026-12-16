package controller

import (
	"context"
	"fmt"
	"os"
	"testing"
	"time"

	pb "pax-connect/daemon/gen/proto/paxv1"
	"pax-connect/daemon/internal/config"
)

func BenchmarkQueryRouteHistoryCQRS(b *testing.B) {
	dir := b.TempDir()
	c := New("bench", "")
	c.ConfigureRouteData(dir, uint32(os.Getuid()))
	now := time.Now()
	for i := 0; i < 2000; i++ {
		c.data.history.Items = append(c.data.history.Items, config.HistorySample{
			RouteID:        fmt.Sprintf("route-%d", i%50),
			Metric:         "latency",
			At:             now.Add(-time.Duration(i) * time.Minute),
			ConfigRevision: 1,
			Value:          42.5,
			Success:        true,
		})
	}
	c.data.readView.Store(buildRouteHistoryReadView(c.data.history, ""))
	req := &pb.RouteHistoryRequest{RouteId: "route-7", Metric: "latency", Limit: 50}
	ctx := context.Background()
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		resp, err := c.QueryRouteHistory(ctx, req)
		if err != nil || len(resp.Items) == 0 {
			b.Fatalf("unexpected result: %v, len=%d", err, len(resp.Items))
		}
	}
}

func BenchmarkRouteUsageL0CacheHit(b *testing.B) {
	var cache routeUsageCache
	now := time.Now()
	key := routeUsageCacheKey{routeID: "route-1", window: "today", dayKey: "2026-12-16", trafficRevision: 42}
	resp := &pb.RouteUsageResponse{
		Upload: 12_345_678, Download: 98_765_432, TodayUpload: 12_345_678, TodayDownload: 98_765_432,
		Routes: []*pb.RouteUsageSummary{{RouteId: "route-1", TodayUpload: 12_345_678, TodayDownload: 98_765_432}},
	}
	cache.put(key, resp, now)
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		got := cache.get(key, now)
		if got == nil || got.Download != 98_765_432 {
			b.Fatal("cache miss")
		}
	}
}
