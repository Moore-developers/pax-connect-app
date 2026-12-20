package controller

import (
	"context"
	"testing"

	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"

	paxv1 "pax-connect/daemon/gen/proto/paxv1"
)

func TestSetViewVisibilityRequiresWatchSubscriber(t *testing.T) {
	t.Parallel()
	c := New("test", "fp")
	if _, err := c.SetViewVisibility(context.Background(), &paxv1.ViewVisibility{Views: []string{"traffic", "routes", "ai_logs"}}); err != nil {
		t.Fatal(err)
	}
	if c.ViewVisible("traffic") || c.ViewVisible("routes") {
		t.Fatal("no Watch subscriber must mean nothing is visible")
	}
	c.subscribers[make(chan *paxv1.WatchEvent)] = make(chan struct{})
	if !c.ViewVisible("traffic") || !c.ViewVisible("routes") || !c.ViewVisible("ai_logs") || c.ViewVisible("logs") {
		t.Fatal("reported set must be visible with a subscriber")
	}
	if _, err := c.SetViewVisibility(context.Background(), &paxv1.ViewVisibility{}); err != nil || c.ViewVisible("traffic") || c.ViewVisible("routes") {
		t.Fatalf("empty set replaces the previous one: %v", err)
	}
}

func TestSetViewVisibilityRejectsUnknownView(t *testing.T) {
	t.Parallel()
	c := New("test", "fp")
	_, err := c.SetViewVisibility(context.Background(), &paxv1.ViewVisibility{Views: []string{"nope"}})
	if status.Code(err) != codes.InvalidArgument {
		t.Fatalf("got %v", err)
	}
}

func TestHistoryPublishZeroVisibleViewsDoesNotCreateWatchSeqGap(t *testing.T) {
	t.Parallel()
	c := New("test", "fp")
	c.history = &historyOwner{}
	c.proxy = &proxyOwner{}

	queue := make(chan *paxv1.WatchEvent, 16)
	c.mu.Lock()
	c.current.CurrentPathCheck = &paxv1.CurrentPathCheck{State: "passed", Cause: "ok"}
	c.subscribers[queue] = make(chan struct{})
	baseSeq := c.snapshotSeq
	c.mu.Unlock()

	// Entering Routing/Settings page or closing main window reports zero tracked views.
	if _, err := c.SetViewVisibility(context.Background(), &paxv1.ViewVisibility{}); err != nil {
		t.Fatal(err)
	}

	// Background history publish suppresses HistoryDelta fanout when zero views are visible.
	// It MUST NOT advance snapshotSeq without sending, or the next incremental WatchEvent
	// (such as cancelCurrentPath("routing_changed")) triggers ClientError.eventGap.
	c.publishHistory(context.Background())

	select {
	case ev := <-queue:
		t.Fatalf("expected zero HistoryDelta events while views are empty, got seq=%d", ev.GetSeq())
	default:
	}

	c.cancelCurrentPath("routing_changed")

	select {
	case ev := <-queue:
		if ev.GetSeq() != baseSeq+1 {
			t.Fatalf("Watch seq gap after zero-view publishHistory: want seq=%d, got seq=%d", baseSeq+1, ev.GetSeq())
		}
		if ev.GetCurrentPathCheck().GetState() != "stale" || ev.GetCurrentPathCheck().GetCause() != "routing_changed" {
			t.Fatalf("unexpected current_path payload: %+v", ev.GetCurrentPathCheck())
		}
	default:
		t.Fatal("expected CurrentPathCheck WatchEvent after cancelCurrentPath")
	}
}
