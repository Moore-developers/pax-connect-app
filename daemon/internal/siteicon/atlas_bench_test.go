package siteicon_test

import (
	"bytes"
	"context"
	"image"
	"image/color"
	"image/png"
	"os"
	"path/filepath"
	"pax-connect/daemon/internal/siteicon"
	"sync/atomic"
	"testing"
	"time"
)

func makeTestPNG(c color.RGBA) []byte {
	img := image.NewNRGBA(image.Rect(0, 0, 16, 16))
	for y := 0; y < 16; y++ {
		for x := 0; x < 16; x++ {
			img.SetNRGBA(x, y, color.NRGBA{R: c.R, G: c.G, B: c.B, A: c.A})
		}
	}
	var buf bytes.Buffer
	_ = png.Encode(&buf, img)
	return buf.Bytes()
}

func TestBatchGetAndPrefetch(t *testing.T) {
	dir, _ := filepath.EvalSymlinks(t.TempDir())
	_ = os.Chmod(dir, 0700)
	var calls atomic.Int32
	raw := makeTestPNG(color.RGBA{R: 20, G: 120, B: 240, A: 255})
	store, err := siteicon.NewWithMaxConcurrent(dir, uint32(os.Geteuid()), 8, func(context.Context, string) ([]byte, error) {
		calls.Add(1)
		return raw, nil
	})
	if err != nil {
		t.Fatal(err)
	}
	defer store.Close()

	hosts := []string{"a.example.com", "b.example.com", "c.example.com", "a.example.com"}
	items, err := store.GetBatch(context.Background(), hosts, true, 1)
	if err != nil {
		t.Fatal(err)
	}
	if len(items) != 3 {
		t.Fatalf("expected 3 deduplicated items, got %d", len(items))
	}
	for _, it := range items {
		if it.Result.State != "ready" || len(it.Result.PNG) == 0 {
			t.Fatalf("unexpected batch item: %+v", it)
		}
	}
	if calls.Load() != 3 {
		t.Fatalf("expected 3 fetches, got %d", calls.Load())
	}

	// Second batch should hit L1 cache with zero additional fetches.
	items2, err := store.GetBatch(context.Background(), hosts, false, 1)
	if err != nil || len(items2) != 3 || calls.Load() != 3 {
		t.Fatalf("expected cached batch hit: err=%v len=%d calls=%d", err, len(items2), calls.Load())
	}

	// Prefetch warms a new host asynchronously without blocking.
	store.Prefetch([]string{"prefetched.example.com"}, 1)
	deadline := time.Now().Add(2 * time.Second)
	for time.Now().Before(deadline) {
		res, err := store.Get(context.Background(), "prefetched.example.com", false, 1)
		if err == nil && res.State == "ready" {
			return
		}
		time.Sleep(10 * time.Millisecond)
	}
	t.Fatal("prefetched host did not become ready in time")
}

func BenchmarkStoreGetHotHit(b *testing.B) {
	dir, _ := filepath.EvalSymlinks(b.TempDir())
	_ = os.Chmod(dir, 0700)
	raw := makeTestPNG(color.RGBA{R: 10, G: 200, B: 80, A: 255})
	store, err := siteicon.NewWithMaxConcurrent(dir, uint32(os.Geteuid()), 8, func(context.Context, string) ([]byte, error) {
		return raw, nil
	})
	if err != nil {
		b.Fatal(err)
	}
	defer store.Close()
	if _, err := store.Get(context.Background(), "bench.example.com", true, 1); err != nil {
		b.Fatal(err)
	}
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		res, err := store.Get(context.Background(), "bench.example.com", false, 1)
		if err != nil || res.State != "ready" {
			b.Fatal(res, err)
		}
	}
}
