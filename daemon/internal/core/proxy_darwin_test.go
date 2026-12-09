//go:build darwin && cgo

package core

import (
	"context"
	"testing"
)

func TestCleanupProxyNativeNoop(t *testing.T) {
	// Port 17899 is not configured as a system proxy; verifies read-only fast path.
	if err := cleanupProxyNative(context.Background(), 17899); err != nil {
		t.Fatalf("cleanupProxyNative: %v", err)
	}
	if err := releaseProxyNative(context.Background(), 17899); err != nil {
		t.Fatalf("releaseProxyNative: %v", err)
	}
}

func BenchmarkCleanupProxyNative(b *testing.B) {
	ctx := context.Background()
	for i := 0; i < b.N; i++ {
		if err := cleanupProxyNative(ctx, 17899); err != nil {
			b.Fatal(err)
		}
	}
}

func BenchmarkReleaseProxyNative(b *testing.B) {
	ctx := context.Background()
	for i := 0; i < b.N; i++ {
		if err := releaseProxyNative(ctx, 17899); err != nil {
			b.Fatal(err)
		}
	}
}

func BenchmarkCleanupProxySubprocess(b *testing.B) {
	ctx := context.Background()
	for i := 0; i < b.N; i++ {
		if err := cleanupProxy(ctx, 17899, runCommand); err != nil {
			b.Fatal(err)
		}
	}
}
