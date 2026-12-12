package controller

import (
	"context"
	"testing"

	pb "pax-connect/daemon/gen/proto/paxv1"
)

func TestDeleteRoutesAtomicBatchAndActiveProtection(t *testing.T) {
	t.Parallel()
	c, _ := newSubscriptionController(t, &fakeFetcher{})
	ctx := context.Background()
	results, stop := operationSink(c)
	defer stop()

	source := "trojan://pw1@a.example.test:443#NodeA\n" +
		"trojan://pw2@b.example.test:443#NodeB\n" +
		"trojan://pw3@c.example.test:443#NodeC\n"
	preview, err := c.PreviewRoutes(ctx, &pb.PreviewRoutesRequest{Source: source})
	if err != nil {
		t.Fatalf("PreviewRoutes: %v", err)
	}
	var itemIDs []string
	for _, it := range preview.Items {
		itemIDs = append(itemIDs, it.ItemId)
	}
	ack, err := c.ConfirmImportRoutes(ctx, &pb.ConfirmImportRoutesRequest{
		Token:                   preview.Token,
		ExpectedCatalogRevision: preview.CatalogRevision,
		ItemIds:                 itemIDs,
	})
	if err != nil {
		t.Fatalf("ConfirmImportRoutes: %v", err)
	}
	if res := awaitResult(t, results, ack.OperationId); !res.Ok {
		t.Fatalf("confirm failed: %v", res)
	}
	snap := waitComplete(t, c)
	if len(snap.Routes) != 3 {
		t.Fatalf("expected 3 routes, got %d", len(snap.Routes))
	}
	// Mark first route as currently active on the running proxy.
	c.mu.Lock()
	c.current.CurrentRoute = snap.Routes[0]
	c.mu.Unlock()

	allIDs := []string{snap.Routes[0].Id, snap.Routes[1].Id, snap.Routes[2].Id}
	delAck, err := c.DeleteRoutes(ctx, &pb.DeleteRoutesRequest{
		RouteIds:                allIDs,
		ExpectedCatalogRevision: snap.CatalogRevision,
		ClientId:                "batch-test",
		RequestId:               "del-1",
	})
	if err != nil {
		t.Fatalf("DeleteRoutes: %v", err)
	}
	if res := awaitResult(t, results, delAck.OperationId); !res.Ok {
		t.Fatalf("DeleteRoutes op failed: %v", res)
	}
	after := waitComplete(t, c)
	if len(after.Routes) != 1 || after.Routes[0].Id != snap.Routes[0].Id {
		t.Fatalf("expected only active route %s to remain, got %+v", snap.Routes[0].Id, after.Routes)
	}

	// Deleting only the active route must fail with route_in_use.
	delActiveAck, err := c.DeleteRoutes(ctx, &pb.DeleteRoutesRequest{
		RouteIds:                []string{snap.Routes[0].Id},
		ExpectedCatalogRevision: after.CatalogRevision,
		ClientId:                "batch-test",
		RequestId:               "del-2",
	})
	if err != nil {
		t.Fatalf("DeleteRoutes(active): %v", err)
	}
	if res := awaitResult(t, results, delActiveAck.OperationId); res.Ok || res.Error.GetCode() != "route_in_use" {
		t.Fatalf("expected route_in_use, got %+v", res)
	}
}
