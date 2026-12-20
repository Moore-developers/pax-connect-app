package controller

import (
	"context"
	"os"
	"path/filepath"
	"testing"
	"time"

	"pax-connect/daemon/internal/historystore"
)

func TestSingleProcessMemoryJournalWritesSQLiteWithoutDiskWAL(t *testing.T) {
	t.Setenv("PAX_FAST_TEST_DB", "1")
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()

	dir, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	uid := uint32(os.Geteuid())

	c := New("3.0.0-stage1", "fp-stage1")
	mj := historystore.NewMemoryJournal(1024)
	defer mj.Shutdown()
	c.ConfigureMemoryJournal(mj)

	if err := c.ConfigureHistory(ctx, dir, uid); err != nil {
		t.Fatalf("ConfigureHistory: %v", err)
	}
	defer func() { _ = c.CloseHistory(context.Background()) }()

	if err := c.ConfigureHistoryConsumers(HistoryConsumerLogs, HistoryConsumerTraffic); err != nil {
		t.Fatalf("ConfigureHistoryConsumers: %v", err)
	}
	if err := c.ConfigureHistoryLogs(ctx, dir, uid); err != nil {
		t.Fatalf("ConfigureHistoryLogs: %v", err)
	}
	defer func() { _ = c.CloseHistoryLogs(context.Background()) }()

	if err := c.ConfigureHistoryTraffic(ctx, dir, uid); err != nil {
		t.Fatalf("ConfigureHistoryTraffic: %v", err)
	}
	defer func() { _ = c.CloseHistoryTraffic(context.Background()) }()

	now := time.Now().UTC()
	fakeCore := newFakeCore("sess-mem")
	fakeCore.add(now, "started", flow("a"), 1024, 4096)
	fakeCore.add(now.Add(10*time.Millisecond), "closed", flow("a"), 2048, 8192)
	c.ConfigureCoreSession(pagerSession{fakeCore})

	if err := c.ConfigureHistoryIngest(ctx, dir, uid); err != nil {
		t.Fatalf("ConfigureHistoryIngest: %v", err)
	}
	defer func() { _ = c.CloseHistoryIngest(context.Background()) }()

	// Wait for in-memory observation to land directly into logs.db via MemoryJournal.
	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		if m := c.logState.Load(); m != nil && m.LogsRevision > 0 {
			break
		}
		time.Sleep(25 * time.Millisecond)
	}
	if m := c.logState.Load(); m == nil || m.LogsRevision == 0 {
		t.Fatalf("expected logs.db revision > 0 via MemoryJournal, got %+v", m)
	}

	// Verify ZERO JSON .wal files were created under history/journal/.
	journalDir := filepath.Join(dir, "history", "journal")
	if entries, rerr := os.ReadDir(journalDir); rerr == nil && len(entries) > 0 {
		t.Fatalf("expected zero disk journal files in memory-journal mode, found %d", len(entries))
	}
}
