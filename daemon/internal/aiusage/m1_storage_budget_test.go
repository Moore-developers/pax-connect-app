package aiusage

import (
	"context"
	"os"
	"path/filepath"
	"testing"
)

func TestM1AIUsageStorageCacheCapAndShrinkMemory(t *testing.T) {
	ctx := context.Background()
	root, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatalf("EvalSymlinks: %v", err)
	}
	dir := filepath.Join(root, "aiusage")
	home := filepath.Join(root, "home")

	store, err := Open(ctx, Options{
		Directory: dir,
		Home:      home,
		Owner:     uint32(os.Getuid()),
	})
	if err != nil {
		t.Fatalf("Open: %v", err)
	}
	defer func() { _ = store.Close(ctx) }()

	var writerCache, readerCache int
	if err := store.w.QueryRowContext(ctx, "PRAGMA cache_size").Scan(&writerCache); err != nil {
		t.Fatalf("writer cache_size: %v", err)
	}
	if err := store.r.QueryRowContext(ctx, "PRAGMA cache_size").Scan(&readerCache); err != nil {
		t.Fatalf("reader cache_size: %v", err)
	}
	if writerCache != -2048 || readerCache != -2048 {
		t.Fatalf("expected aiusage cache_size -2048/-2048, got %d/%d", writerCache, readerCache)
	}

	store.CheckpointPassive(ctx)
	store.ShrinkMemory(ctx)
}
