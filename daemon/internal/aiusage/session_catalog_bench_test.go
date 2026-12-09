package aiusage

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func BenchmarkScanCatalogNoop(b *testing.B) {
	home, err := filepath.EvalSymlinks(b.TempDir())
	if err != nil {
		b.Fatal(err)
	}
	dir := filepath.Join(home, "state")
	claudeRoot := filepath.Join(home, ".claude", "projects", "demo")
	if err := os.MkdirAll(claudeRoot, 0o700); err != nil {
		b.Fatal(err)
	}
	for i := 0; i < 200; i++ {
		p := filepath.Join(claudeRoot, fmt.Sprintf("session-%03d.jsonl", i))
		line := fmt.Sprintf(`{"type":"user","sessionId":"sess-%03d","timestamp":"2026-12-09T03:00:00Z","message":{"role":"user","content":"Benchmark session %d"}}`+"\n", i, i)
		if err := os.WriteFile(p, []byte(line), 0o600); err != nil {
			b.Fatal(err)
		}
	}
	store, err := Open(context.Background(), Options{
		Directory: dir,
		Home:      home,
		Owner:     uint32(os.Geteuid()),
		Now:       func() time.Time { return time.Date(2026, 12, 9, 4, 0, 0, 0, time.UTC) },
	})
	if err != nil {
		b.Fatal(err)
	}
	defer func() { _ = store.Close(context.Background()) }()

	files, srcErrs := store.sources()
	// Warm up initial catalog scan.
	if err := store.scanCatalog(context.Background(), files, srcErrs); err != nil {
		b.Fatal(err)
	}

	b.Run("WithStampShortCircuit", func(b *testing.B) {
		for i := 0; i < b.N; i++ {
			if err := store.scanCatalog(context.Background(), files, srcErrs); err != nil {
				b.Fatal(err)
			}
		}
	})
	b.Run("ColdFullScan", func(b *testing.B) {
		for i := 0; i < b.N; i++ {
			store.catalogStampValid = false
			if err := store.scanCatalog(context.Background(), files, srcErrs); err != nil {
				b.Fatal(err)
			}
		}
	})
}

func TestCatalogStampInvalidatesOnFileAndExternalChanges(t *testing.T) {
	home, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	dir := filepath.Join(home, "state")
	claudeRoot := filepath.Join(home, ".claude", "projects", "demo")
	codexRoot := filepath.Join(home, ".codex")
	if err := os.MkdirAll(claudeRoot, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(codexRoot, 0o700); err != nil {
		t.Fatal(err)
	}
	sessionPath := filepath.Join(claudeRoot, "sess-1.jsonl")
	if err := os.WriteFile(sessionPath, []byte(`{"type":"user","sessionId":"sess-1","timestamp":"2026-12-09T03:00:00Z","message":{"role":"user","content":"First"}}`+"\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	now := time.Date(2026, 12, 9, 4, 0, 0, 0, time.UTC)
	store, err := Open(context.Background(), Options{
		Directory: dir,
		Home:      home,
		Owner:     uint32(os.Geteuid()),
		Now:       func() time.Time { return now },
	})
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = store.Close(context.Background()) }()

	files, srcErrs := store.sources()
	if err := store.scanCatalog(context.Background(), files, srcErrs); err != nil {
		t.Fatal(err)
	}
	if !store.catalogStampValid {
		t.Fatalf("expected catalogStampValid=true after ready scan")
	}
	stamp1 := store.catalogStamp

	// Writing an external codex session_index.jsonl must change the stamp.
	idxPath := filepath.Join(codexRoot, "session_index.jsonl")
	if err := os.WriteFile(idxPath, []byte(`{"id":"c1","thread_name":"Codex Thread","updated_at":"2026-12-09T03:30:00Z"}`+"\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	stamp2 := store.computeCatalogStamp(files, srcErrs)
	if stamp2 == stamp1 {
		t.Fatalf("expected stamp to change after external session_index.jsonl write")
	}
	if err := store.scanCatalog(context.Background(), files, srcErrs); err != nil {
		t.Fatal(err)
	}
	page, err := store.ListSessions(context.Background(), SessionCatalogQuery{PageSize: 10})
	if err != nil {
		t.Fatal(err)
	}
	if page.Counts["codex"] != 1 || page.Counts["claude"] != 1 {
		t.Fatalf("expected both claude and codex sessions after external update, got %+v", page.Counts)
	}
}
