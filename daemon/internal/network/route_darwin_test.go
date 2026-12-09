//go:build darwin && cgo

package network

import (
	"context"
	"os/exec"
	"testing"
)

func TestLookupRouteNativeMatchesRouteCommand(t *testing.T) {
	ctx := context.Background()
	for _, target := range []string{"default", "1.1.1.1", "8.8.8.8"} {
		out, err := exec.CommandContext(ctx, "/sbin/route", "-n", "get", target).Output()
		if err != nil {
			t.Skipf("host has no route for %s: %v", target, err)
		}
		wantIf := ParseRouteInterface(string(out))
		got, err := lookupRouteNative(ctx, target, "")
		if err != nil {
			t.Fatalf("lookupRouteNative(%s): %v", target, err)
		}
		if got.Interface != wantIf {
			t.Fatalf("lookupRouteNative(%s) interface=%q, want %q", target, got.Interface, wantIf)
		}
	}
}

func BenchmarkLookupRouteNative(b *testing.B) {
	ctx := context.Background()
	for i := 0; i < b.N; i++ {
		if _, err := lookupRouteNative(ctx, "1.1.1.1", ""); err != nil {
			b.Fatal(err)
		}
	}
}

func BenchmarkLookupRouteSubprocess(b *testing.B) {
	ctx := context.Background()
	for i := 0; i < b.N; i++ {
		if _, err := readRouteCommand(ctx, "-n", "get", "1.1.1.1"); err != nil {
			b.Fatal(err)
		}
	}
}
