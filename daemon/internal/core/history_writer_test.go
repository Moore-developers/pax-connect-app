package core

import (
	"context"
	"os"
	"path/filepath"
	"testing"
	"time"

	"pax-connect/daemon/internal/config"
	"pax-connect/daemon/internal/historystore"
)

func TestDirectHistoryWriterPersistsObservationsToJournal(t *testing.T) {
	rawParent := t.TempDir()
	parent, err := filepath.EvalSymlinks(rawParent)
	if err != nil {
		t.Fatal(err)
	}
	dir := filepath.Join(parent, "history")
	if err := os.MkdirAll(dir, 0700); err != nil {
		t.Fatal(err)
	}
	uid := uint32(os.Geteuid())
	ctx := context.Background()

	w, err := startDirectHistoryWriter(ctx, dir, uid)
	if err != nil {
		t.Fatalf("startDirectHistoryWriter: %v", err)
	}
	now := time.Now().UTC()
	w.Enqueue(config.Observation{
		Session:  "sess-core-m4",
		Sequence: 1,
		At:       now,
		Kind:     "flow",
		Flow:     &config.FlowFact{Key: "flow-1", Domain: "example.com"},
	})
	w.Enqueue(config.Observation{
		Session:  "sess-core-m4",
		Sequence: 2,
		At:       now.Add(10 * time.Millisecond),
		Kind:     "flow",
		Flow:     &config.FlowFact{Key: "flow-2", Domain: "openai.com"},
	})
	// Closing flushes buffered rows immediately without waiting for the 1.5s coalescing timer.
	w.Close()

	j, err := historystore.OpenJournal(dir, uid)
	if err != nil {
		t.Fatalf("OpenJournal: %v", err)
	}
	defer func() { _ = j.Close() }()

	cur, ok, err := j.Cursor(ctx)
	if err != nil || !ok {
		t.Fatalf("Cursor ok=%v err=%v", ok, err)
	}
	if cur.Session != "sess-core-m4" || cur.Seq != 2 {
		t.Fatalf("unexpected cursor: %+v", cur)
	}
	files, err := j.Files()
	if err != nil || len(files) == 0 {
		t.Fatalf("expected hourly wal journal file, got files=%+v err=%v", files, err)
	}
}
