package controller

import (
	"context"
	"slices"
	"testing"
	"time"

	pb "pax-connect/daemon/gen/proto/paxv1"
)

func TestAsyncDataPlaneCapabilitiesAndWaiters(t *testing.T) {
	t.Parallel()
	c := New("test", "fp")
	c.ConfigureUserMode(func() {}, 42)
	c.PrepareAsyncDataPlane(true, true, true, true)

	hello, err := c.Hello(context.Background(), &pb.HelloRequest{ProtocolVersion: ProtocolVersion})
	if err != nil {
		t.Fatalf("Hello failed: %v", err)
	}
	for _, capName := range []string{"objects.icons.v1", "routes.usage.overview.v1", "ai.usage.v1"} {
		if !slices.Contains(hello.Capabilities, capName) {
			t.Fatalf("missing async capability %q in %v", capName, hello.Capabilities)
		}
	}

	// Early wait blocks until completion and then cleanly degrades when store is nil.
	done := make(chan error, 1)
	go func() {
		_, err := c.logStore(context.Background())
		done <- err
	}()
	select {
	case err := <-done:
		t.Fatalf("logStore returned before CompleteAsyncLogs: %v", err)
	case <-time.After(30 * time.Millisecond):
	}
	c.CompleteAsyncLogs()
	select {
	case err := <-done:
		if err == nil {
			t.Fatal("expected history_unavailable when logs failed to open")
		}
	case <-time.After(time.Second):
		t.Fatal("logStore did not unblock after CompleteAsyncLogs")
	}

	// Context cancellation unblocks waiting caller immediately.
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	if err := c.waitTrafficReady(ctx); err == nil {
		t.Fatal("expected context error for cancelled traffic wait")
	}
	c.CompleteAsyncTraffic()
	c.CompleteAsyncIcons()
	c.CompleteAsyncAIUsage()
	if err := c.waitTrafficReady(context.Background()); err != nil {
		t.Fatalf("waitTrafficReady failed after completion: %v", err)
	}
}
