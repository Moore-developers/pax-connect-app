package main

import (
	"context"
	"testing"
	"time"

	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"

	pb "pax-connect/daemon/gen/proto/paxv1"
)

type stubAIUsageServer struct {
	pb.UnimplementedAIUsageServiceServer
	called bool
}

func (s *stubAIUsageServer) SummarizeAIUsage(context.Context, *pb.AIUsageSummaryQuery) (*pb.AIUsageBuckets, error) {
	s.called = true
	return &pb.AIUsageBuckets{}, nil
}

func TestDeferredAIUsageServerWaitsAndDelegates(t *testing.T) {
	t.Parallel()
	d := newDeferredAIUsageServer()
	stub := &stubAIUsageServer{}
	done := make(chan error, 1)
	go func() {
		_, err := d.SummarizeAIUsage(context.Background(), &pb.AIUsageSummaryQuery{})
		done <- err
	}()
	select {
	case err := <-done:
		t.Fatalf("RPC returned before resolve: %v", err)
	case <-time.After(25 * time.Millisecond):
	}
	d.resolve(stub)
	select {
	case err := <-done:
		if err != nil {
			t.Fatalf("RPC failed after resolve: %v", err)
		}
	case <-time.After(time.Second):
		t.Fatal("RPC timed out after resolve")
	}
	if !stub.called {
		t.Fatal("expected stub to be invoked")
	}

	unavailable := newDeferredAIUsageServer()
	unavailable.resolve(nil)
	_, err := unavailable.SummarizeAIUsage(context.Background(), &pb.AIUsageSummaryQuery{})
	if status.Code(err) != codes.Unavailable {
		t.Fatalf("expected Unavailable on nil resolve, got %v", err)
	}
}
