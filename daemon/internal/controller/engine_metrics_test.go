package controller

import (
	"context"
	"os"
	"testing"

	"google.golang.org/protobuf/types/known/emptypb"
)

func TestQueryEngineMetricsReturnsValidSelfRusage(t *testing.T) {
	t.Parallel()
	c := New("test", "fp")
	m, err := c.QueryEngineMetrics(context.Background(), &emptypb.Empty{})
	if err != nil {
		t.Fatalf("QueryEngineMetrics failed: %v", err)
	}
	if int(m.GetPid()) != os.Getpid() {
		t.Fatalf("pid mismatch: want %d got %d", os.Getpid(), m.GetPid())
	}
	if m.GetPhysFootprintBytes() == 0 {
		t.Fatal("expected non-zero phys_footprint_bytes")
	}
	if m.GetGoHeapInuseBytes() == 0 {
		t.Fatal("expected non-zero go_heap_inuse_bytes")
	}
	if m.GetGoroutines() == 0 {
		t.Fatal("expected non-zero goroutines")
	}
}
