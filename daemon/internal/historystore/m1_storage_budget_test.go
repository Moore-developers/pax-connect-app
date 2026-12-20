package historystore

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"testing"
	"time"

	"pax-connect/daemon/internal/config"
)

func TestM1StorageCacheCapAndShrinkMemory(t *testing.T) {
	ctx := context.Background()
	dir := historyDir(t)
	uid := uid()

	logs, _, err := OpenLogs(ctx, dir, uid)
	if err != nil {
		t.Fatalf("OpenLogs: %v", err)
	}
	defer func() { _ = logs.Close() }()

	var writerCache, readerCache int
	if err := logs.w.QueryRowContext(ctx, "PRAGMA cache_size").Scan(&writerCache); err != nil {
		t.Fatalf("logs writer cache_size: %v", err)
	}
	if err := logs.r.QueryRowContext(ctx, "PRAGMA cache_size").Scan(&readerCache); err != nil {
		t.Fatalf("logs reader cache_size: %v", err)
	}
	if writerCache != -2048 || readerCache != -2048 {
		t.Fatalf("expected logs cache_size -2048/-2048, got %d/%d", writerCache, readerCache)
	}
	logs.ShrinkMemory(ctx)

	traffic, _, err := OpenTraffic(ctx, dir, uid)
	if err != nil {
		t.Fatalf("OpenTraffic: %v", err)
	}
	defer func() { _ = traffic.Close() }()

	if err := traffic.w.QueryRowContext(ctx, "PRAGMA cache_size").Scan(&writerCache); err != nil {
		t.Fatalf("traffic writer cache_size: %v", err)
	}
	if writerCache != -2048 {
		t.Fatalf("expected traffic writer cache_size -2048, got %d", writerCache)
	}
	traffic.ShrinkMemory(ctx)

	snap, err := logs.Columns().Snapshot(ctx)
	if err != nil {
		t.Fatalf("Columns().Snapshot: %v", err)
	}
	defer snap.Close()

	var snapCache int
	if err := snap.WithRead(ctx, func(q ColumnQuery) error {
		return q.QueryRowContext(ctx, "PRAGMA cache_size").Scan(&snapCache)
	}); err != nil {
		t.Fatalf("snapshot cache_size: %v", err)
	}
	if snapCache != -2048 {
		t.Fatalf("expected snapshot reader cache_size -2048, got %d", snapCache)
	}
}

func TestM1PruneAllExpiredFastPath(t *testing.T) {
	ctx := context.Background()
	dir := historyDir(t)
	logs, _, err := OpenLogs(ctx, dir, uid())
	if err != nil {
		t.Fatalf("OpenLogs: %v", err)
	}
	defer func() { _ = logs.Close() }()

	base := time.Date(2026, 12, 16, 10, 0, 0, 0, time.UTC)
	if err := logs.Update(ctx, func(tx *LogsTx) error {
		for i := 0; i < 100; i++ {
			at := base.Add(time.Duration(i) * time.Second)
			fk := fmt.Sprintf("flow/%d", i)
			f := config.FlowFact{
				Key:         fk,
				StartedAt:   at,
				Application: "Safari",
				Domain:      "example.com",
				Direction:   "proxy",
			}
			if _, err := tx.columns.PutEvent(ctx, config.HistoryEvent{
				Sequence: uint64(i + 1),
				ID:       fmt.Sprintf("ev/%d", i),
				At:       at,
				Kind:     "connection",
				Title:    "connected",
				Level:    "info",
				Source:   "core",
				Result:   "ok",
				Flow:     &f,
			}); err != nil {
				return err
			}
			if err := tx.columns.PutConnection(ctx, config.LogConnectionSummary{
				Fact:         f,
				LastEventID:  fmt.Sprintf("ev/%d", i),
				LastLogAt:    at,
				LastSequence: uint64(i + 1),
			}); err != nil {
				return err
			}
		}
		return nil
	}); err != nil {
		t.Fatalf("seed: %v", err)
	}

	// All 100 events + 100 connections are before base+4h -> fast-truncate path.
	pruned, err := logs.Prune(ctx, base.Add(4*time.Hour), Limits{Rows: 8000, Duration: 2 * time.Second})
	if err != nil {
		t.Fatalf("Prune: %v", err)
	}
	if pruned.Deleted != 200 || pruned.More {
		t.Fatalf("expected Deleted=200 More=false, got %+v", pruned)
	}
	var remaining int
	if err := logs.r.QueryRowContext(ctx, "SELECT (SELECT count(*) FROM col_events)+(SELECT count(*) FROM col_connections)").Scan(&remaining); err != nil {
		t.Fatalf("count remaining: %v", err)
	}
	if remaining != 0 {
		t.Fatalf("expected 0 remaining rows, got %d", remaining)
	}
}

func BenchmarkM1PruneAllExpired5000(b *testing.B) {
	ctx := context.Background()
	base := time.Date(2026, 12, 16, 10, 0, 0, 0, time.UTC)
	for i := 0; i < b.N; i++ {
		b.StopTimer()
		dir := b.TempDir()
		// Evaluate symlinks for PreparePrivateDirectory on macOS.
		logs, _, err := OpenLogs(ctx, historyDirBench(b, dir), uid())
		if err != nil {
			b.Fatal(err)
		}
		if err := logs.Update(ctx, func(tx *LogsTx) error {
			for j := 0; j < 5000; j++ {
				at := base.Add(time.Duration(j) * time.Millisecond)
				f := config.FlowFact{
					Key:         fmt.Sprintf("flow/%d", j%1000),
					StartedAt:   at,
					Application: "Safari",
					Domain:      "example.com",
					Direction:   "proxy",
				}
				if _, err := tx.columns.PutEvent(ctx, config.HistoryEvent{
					Sequence: uint64(j + 1),
					ID:       fmt.Sprintf("ev/%d", j),
					At:       at,
					Kind:     "connection",
					Title:    "connected",
					Level:    "info",
					Source:   "core",
					Result:   "ok",
					Flow:     &f,
				}); err != nil {
					return err
				}
			}
			return nil
		}); err != nil {
			b.Fatal(err)
		}
		b.StartTimer()
		pruned, err := logs.Prune(ctx, base.Add(4*time.Hour), Limits{Rows: 8000, Duration: 5 * time.Second})
		b.StopTimer()
		_ = logs.Close()
		if err != nil || pruned.Deleted != 5000 || pruned.More {
			b.Fatalf("unexpected prune result: %+v err=%v", pruned, err)
		}
	}
}

func BenchmarkM1PruneChunked5000(b *testing.B) {
	ctx := context.Background()
	base := time.Date(2026, 12, 16, 10, 0, 0, 0, time.UTC)
	for i := 0; i < b.N; i++ {
		b.StopTimer()
		logs, _, err := OpenLogs(ctx, historyDirBench(b, b.TempDir()), uid())
		if err != nil {
			b.Fatal(err)
		}
		if err := logs.Update(ctx, func(tx *LogsTx) error {
			for j := 0; j < 5000; j++ {
				at := base.Add(time.Duration(j) * time.Millisecond)
				f := config.FlowFact{
					Key:         fmt.Sprintf("flow/%d", j%1000),
					StartedAt:   at,
					Application: "Safari",
					Domain:      "example.com",
					Direction:   "proxy",
				}
				if _, err := tx.columns.PutEvent(ctx, config.HistoryEvent{
					Sequence: uint64(j + 1),
					ID:       fmt.Sprintf("ev/%d", j),
					At:       at,
					Kind:     "connection",
					Title:    "connected",
					Level:    "info",
					Source:   "core",
					Result:   "ok",
					Flow:     &f,
				}); err != nil {
					return err
				}
			}
			return nil
		}); err != nil {
			b.Fatal(err)
		}
		b.StartTimer()
		total := 0
		for {
			// Rows=4000 stays below pruneBulkChunk(4096) to measure the legacy chunked path.
			pruned, err := logs.Prune(ctx, base.Add(4*time.Hour), Limits{Rows: 4000, Duration: 5 * time.Second})
			if err != nil {
				b.StopTimer()
				_ = logs.Close()
				b.Fatal(err)
			}
			total += pruned.Deleted
			if !pruned.More {
				break
			}
		}
		b.StopTimer()
		_ = logs.Close()
		if total != 5000 {
			b.Fatalf("expected 5000 deleted, got %d", total)
		}
	}
}

func BenchmarkM1PutEventBatch200(b *testing.B) {
	ctx := context.Background()
	dir := historyDirBench(b, b.TempDir())
	logs, _, err := OpenLogs(ctx, dir, uid())
	if err != nil {
		b.Fatal(err)
	}
	defer func() { _ = logs.Close() }()
	base := time.Date(2026, 12, 16, 10, 0, 0, 0, time.UTC)
	seq := uint64(0)
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		if err := logs.Update(ctx, func(tx *LogsTx) error {
			for j := 0; j < 200; j++ {
				seq++
				at := base.Add(time.Duration(seq) * time.Millisecond)
				f := config.FlowFact{
					Key:         fmt.Sprintf("flow/%d", seq%64),
					StartedAt:   at,
					Application: "Safari",
					Domain:      "example.com",
					Direction:   "proxy",
				}
				if _, err := tx.columns.PutEvent(ctx, config.HistoryEvent{
					Sequence: seq,
					ID:       fmt.Sprintf("ev/%d", seq),
					At:       at,
					Kind:     "connection",
					Title:    "connected",
					Level:    "info",
					Source:   "core",
					Result:   "ok",
					Flow:     &f,
				}); err != nil {
					return err
				}
			}
			return nil
		}); err != nil {
			b.Fatal(err)
		}
	}
}

func historyDirBench(b *testing.B, tmp string) string {
	b.Helper()
	parent, err := filepath.EvalSymlinks(tmp)
	if err != nil {
		b.Fatal(err)
	}
	base := filepath.Join(parent, "history")
	if err := os.Mkdir(base, 0700); err != nil {
		b.Fatal(err)
	}
	return filepath.Join(base, "data")
}
