package controller

import (
	"context"
	"testing"

	pb "pax-connect/daemon/gen/proto/paxv1"
	"pax-connect/daemon/internal/config"
)

func TestQueryTrafficDetailStatelessFallbackQuery(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	d := newRoutingMatchUIData(t, ctx, t.TempDir())
	d.feed(t, ctx, []config.FlowFact{d.rejection(3, false)}, true)

	q := &pb.TrafficQuery{Window: "today", Dimension: "domain", Direction: "all", Limit: 20}
	page, err := d.c.QueryTraffic(ctx, q)
	if err != nil || len(page.Items) == 0 {
		t.Fatalf("QueryTraffic failed: %v, items=%d", err, len(page.Items))
	}
	rowID := page.Items[0].Id

	// Empty read_token + fallback_query must succeed in a single stateless RPC.
	emptyDetail, err := d.c.QueryTrafficDetail(ctx, &pb.TrafficDetailRequest{
		RowId:         rowID,
		ReadToken:     "",
		FallbackQuery: q,
		Limit:         20,
	})
	if err != nil || emptyDetail.GetSummary().GetId() != rowID || emptyDetail.GetReadToken() == "" {
		t.Fatalf("empty token fallback failed: err=%v, id=%q, token=%q", err, emptyDetail.GetSummary().GetId(), emptyDetail.GetReadToken())
	}

	// Expired/unknown read_token + fallback_query must rebuild and return a fresh detail token.
	expiredDetail, err := d.c.QueryTrafficDetail(ctx, &pb.TrafficDetailRequest{
		RowId:         rowID,
		ReadToken:     "expired-stale-token",
		FallbackQuery: q,
		Limit:         20,
	})
	if err != nil || expiredDetail.GetSummary().GetId() != rowID || expiredDetail.GetReadToken() == "" {
		t.Fatalf("expired token fallback failed: err=%v, id=%q, token=%q", err, expiredDetail.GetSummary().GetId(), expiredDetail.GetReadToken())
	}
}
