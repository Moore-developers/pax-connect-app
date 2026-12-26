package controller

import (
	"context"
	"testing"

	paxv1 "pax-connect/daemon/gen/proto/paxv1"
)

func TestRenameSubscription(t *testing.T) {
	t.Parallel()
	const urlA = "https://sub-a.example/list"
	const urlB = "https://sub-b.example/list"
	c, _ := newSubscriptionController(t, &fakeFetcher{body: []byte("trojan://fixture@a.example:443#A\n")})
	ctx := context.Background()
	results, stop := operationSink(c)
	defer stop()

	importSub := func(url, name string) {
		t.Helper()
		preview, err := c.PreviewRoutes(ctx, &paxv1.PreviewRoutesRequest{Source: url, IsSubscription: true, SourceName: name})
		if err != nil {
			t.Fatal(err)
		}
		ack, err := c.ConfirmImportRoutes(ctx, &paxv1.ConfirmImportRoutesRequest{Token: preview.Token, ExpectedCatalogRevision: preview.CatalogRevision, Automatic: true})
		if err != nil {
			t.Fatal(err)
		}
		awaitResult(t, results, ack.OperationId)
	}
	importSub(urlA, "Alpha")
	importSub(urlB, "Beta")

	before := waitComplete(t, c)
	if len(before.Subscriptions) != 2 {
		t.Fatalf("expected 2 subscriptions, got %d", len(before.Subscriptions))
	}
	subA := before.Subscriptions[0]
	if subA.Name != "Alpha" {
		subA = before.Subscriptions[1]
	}

	req := &paxv1.RenameSubscriptionRequest{
		SubscriptionId:          subA.Id,
		Name:                    "  美国住宅  ",
		ExpectedSourceRevision:  subA.Revision,
		ExpectedCatalogRevision: before.CatalogRevision,
		ClientId:                "test",
		RequestId:               "rename-1",
	}
	ack, err := c.RenameSubscription(ctx, req)
	if err != nil {
		t.Fatal(err)
	}
	res := awaitResult(t, results, ack.OperationId)
	if !res.Ok {
		t.Fatalf("rename failed: %v", res.Error)
	}
	after := waitComplete(t, c)
	var renamed *paxv1.SubscriptionSummary
	for _, s := range after.Subscriptions {
		if s.Id == subA.Id {
			renamed = s
		}
	}
	if renamed == nil || renamed.Name != "美国住宅" {
		t.Fatalf("expected renamed subscription 美国住宅, got %+v", renamed)
	}
	if renamed.Revision != subA.Revision+1 || after.CatalogRevision != before.CatalogRevision+1 {
		t.Fatalf("revisions did not increment once: src %d->%d cat %d->%d", subA.Revision, renamed.Revision, before.CatalogRevision, after.CatalogRevision)
	}

	replay, err := c.RenameSubscription(ctx, req)
	if err != nil {
		t.Fatal(err)
	}
	if replay.OperationId != ack.OperationId {
		t.Fatalf("expected idempotent op %s, got %s", ack.OperationId, replay.OperationId)
	}
	replayed := waitComplete(t, c)
	if replayed.CatalogRevision != after.CatalogRevision {
		t.Fatalf("replay bumped catalog revision: %d -> %d", after.CatalogRevision, replayed.CatalogRevision)
	}

	for _, bad := range []string{"", "   ", "bad\nname", "全部", string(make([]rune, 65))} {
		ack, err = c.RenameSubscription(ctx, &paxv1.RenameSubscriptionRequest{
			SubscriptionId: subA.Id, Name: bad,
			ExpectedSourceRevision: renamed.Revision, ExpectedCatalogRevision: after.CatalogRevision,
		})
		if err != nil {
			t.Fatal(err)
		}
		if r := awaitResult(t, results, ack.OperationId); r.Ok || r.Error.GetCode() != "subscription_invalid" {
			t.Fatalf("expected subscription_invalid for %q, got %+v", bad, r)
		}
	}

	ack, err = c.RenameSubscription(ctx, &paxv1.RenameSubscriptionRequest{
		SubscriptionId: subA.Id, Name: "Beta",
		ExpectedSourceRevision: renamed.Revision, ExpectedCatalogRevision: after.CatalogRevision,
	})
	if err != nil {
		t.Fatal(err)
	}
	if r := awaitResult(t, results, ack.OperationId); r.Ok || r.Error.GetCode() != "subscription_duplicate" {
		t.Fatalf("expected subscription_duplicate, got %+v", r)
	}

	ack, err = c.RenameSubscription(ctx, &paxv1.RenameSubscriptionRequest{
		SubscriptionId: subA.Id, Name: "Gamma",
		ExpectedSourceRevision: subA.Revision, ExpectedCatalogRevision: after.CatalogRevision,
	})
	if err != nil {
		t.Fatal(err)
	}
	if r := awaitResult(t, results, ack.OperationId); r.Ok || r.Error.GetCode() != "subscription_stale" {
		t.Fatalf("expected subscription_stale (source), got %+v", r)
	}
	ack, err = c.RenameSubscription(ctx, &paxv1.RenameSubscriptionRequest{
		SubscriptionId: subA.Id, Name: "Gamma",
		ExpectedSourceRevision: renamed.Revision, ExpectedCatalogRevision: before.CatalogRevision,
	})
	if err != nil {
		t.Fatal(err)
	}
	if r := awaitResult(t, results, ack.OperationId); r.Ok || r.Error.GetCode() != "subscription_stale" {
		t.Fatalf("expected subscription_stale (catalog), got %+v", r)
	}

	ack, err = c.RenameSubscription(ctx, &paxv1.RenameSubscriptionRequest{
		SubscriptionId: "missing-sub", Name: "Gamma",
	})
	if err != nil {
		t.Fatal(err)
	}
	if r := awaitResult(t, results, ack.OperationId); r.Ok || r.Error.GetCode() != "subscription_not_found" {
		t.Fatalf("expected subscription_not_found, got %+v", r)
	}
}
