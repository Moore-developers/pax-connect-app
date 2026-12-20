package historystore

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"pax-connect/daemon/internal/config"
)

func TestColumnsIdentityCacheRollbackAndPutEventIdempotency(t *testing.T) {
	dir := historyDir(t)
	ctx := context.Background()
	cols, err := OpenColumns(ctx, dir, uint32(os.Geteuid()))
	if err != nil {
		t.Fatalf("OpenColumns: %v", err)
	}
	defer func() { _ = cols.Close() }()

	now := time.Now().UTC().Truncate(time.Millisecond)
	flow := config.FlowFact{
		Key:         "flow-1",
		Application: "Safari",
		Domain:      "example.com",
		Direction:   "proxy",
		StartedAt:   now,
	}
	ev1 := config.HistoryEvent{
		ID:       "ev-1",
		Sequence: 1,
		At:       now,
		Kind:     "connection",
		Title:    "建立连接",
		Level:    "info",
		Flow:     &flow,
	}

	// 1. Rolled-back transaction must NOT leak phantom identity IDs into cross-tx cache.
	rollbackErr := errors.New("intentional rollback")
	err = cols.Update(ctx, func(tx *ColumnsTx) error {
		if inserted, e := tx.PutEvent(ctx, ev1); e != nil || !inserted {
			t.Fatalf("expected insert before rollback, got (%v, %v)", inserted, e)
		}
		return rollbackErr
	})
	if !errors.Is(err, rollbackErr) {
		t.Fatalf("expected rollback error, got %v", err)
	}
	if _, ok := cols.lookupIdentityCache(identityKey(flow)); ok {
		t.Fatalf("rolled-back identity leaked into cross-tx cache")
	}

	// 2. Committed insert populates cross-tx cache and subsequent replay is idempotent.
	if err := cols.Update(ctx, func(tx *ColumnsTx) error {
		inserted, e := tx.PutEvent(ctx, ev1)
		if e != nil || !inserted {
			return fmt.Errorf("first commit put: (%v, %v)", inserted, e)
		}
		return nil
	}); err != nil {
		t.Fatal(err)
	}
	if _, ok := cols.lookupIdentityCache(identityKey(flow)); !ok {
		t.Fatalf("expected committed identity in cross-tx cache")
	}
	if err := cols.Update(ctx, func(tx *ColumnsTx) error {
		inserted, e := tx.PutEvent(ctx, ev1)
		if e != nil || inserted {
			return fmt.Errorf("duplicate replay must be ignored: (%v, %v)", inserted, e)
		}
		return nil
	}); err != nil {
		t.Fatal(err)
	}
}

func TestSearchEvidenceWithoutRowIDAndLegacyCompaction(t *testing.T) {
	dir := historyDir(t)
	ctx := context.Background()
	tr, _, err := OpenTraffic(ctx, dir, uint32(os.Geteuid()))
	if err != nil {
		t.Fatalf("OpenTraffic: %v", err)
	}
	defer func() { _ = tr.Close() }()

	// Fresh DB must create search_evidence WITHOUT ROWID and no redundant search_evidence_time index.
	var ddl string
	if err := tr.w.QueryRowContext(ctx, "SELECT sql FROM sqlite_master WHERE type='table' AND name='search_evidence'").Scan(&ddl); err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(strings.ToUpper(ddl), "WITHOUT ROWID") {
		t.Fatalf("expected fresh search_evidence WITHOUT ROWID, got: %s", ddl)
	}

	// Simulate legacy ROWID table + redundant index, populate rows, then run CompactSearchEvidence.
	if _, err := tr.w.ExecContext(ctx, `DROP TABLE search_evidence;
CREATE TABLE search_evidence(
 resolution INTEGER NOT NULL,bucket_ms INTEGER NOT NULL,dimension TEXT NOT NULL,object TEXT NOT NULL,
 route TEXT NOT NULL,direction TEXT NOT NULL,evidence TEXT NOT NULL,
 PRIMARY KEY(resolution,bucket_ms,dimension,object,route,direction,evidence));
CREATE INDEX search_evidence_time ON search_evidence(bucket_ms);`); err != nil {
		t.Fatal(err)
	}
	tr.searchEvidenceCompacted.Store(false)

	base := time.Date(2026, 12, 1, 0, 0, 0, 0, time.UTC)
	if err := tr.Update(ctx, func(tx *TrafficTx) error {
		for i := 0; i < 600; i++ {
			k := TrafficKey{
				BucketMs:  base.Add(time.Duration(i%20) * 5 * time.Minute).UnixMilli(),
				Dimension: "application",
				Object:    fmt.Sprintf("com.example.app%d", i%15),
				Route:     "route-a",
				Direction: "proxy",
			}
			ev := fmt.Sprintf("host-%d.example.com 198.51.100.%d /Applications/ExampleApp%d.app/Contents/MacOS/ExampleApp", i, i%250, i%15)
			if e := tx.PutSearchEvidence(ctx, 0, k, ev); e != nil {
				return e
			}
		}
		return nil
	}); err != nil {
		t.Fatal(err)
	}

	beforeBytes, err := tr.LiveBytes(ctx)
	if err != nil {
		t.Fatal(err)
	}
	compacted, err := tr.CompactSearchEvidence(ctx)
	if err != nil || !compacted {
		t.Fatalf("expected compaction true/nil, got (%v, %v)", compacted, err)
	}
	afterBytes, err := tr.LiveBytes(ctx)
	if err != nil {
		t.Fatal(err)
	}
	if afterBytes >= beforeBytes {
		t.Fatalf("expected LiveBytes drop after WITHOUT ROWID compaction: before=%d after=%d", beforeBytes, afterBytes)
	}
	t.Logf("search_evidence WITHOUT ROWID LiveBytes: %d -> %d (%.1f%% saved)", beforeBytes, afterBytes, float64(beforeBytes-afterBytes)*100/float64(beforeBytes))

	// Verify MatchingSearch + Prune work cleanly on WITHOUT ROWID table.
	r, err := tr.BeginRead(ctx)
	if err != nil {
		t.Fatal(err)
	}
	var matched int
	err = r.MatchingSearch(ctx, 0, base.Add(-time.Hour), base.Add(24*time.Hour), []string{"application"}, "host-42.example.com", func(TrafficKey) error {
		matched++
		return nil
	})
	_ = r.Close()
	if err != nil {
		t.Fatal(err)
	}
	if matched != 1 {
		t.Fatalf("expected 1 MatchingSearch hit, got %d", matched)
	}

	pruned, err := tr.Prune(ctx, TrafficCutoffs{Aggregates: base.Add(24 * time.Hour)}, Limits{Rows: 1000, Duration: 5 * time.Second})
	if err != nil {
		t.Fatalf("Prune WITHOUT ROWID search_evidence failed: %v", err)
	}
	if pruned.Deleted != 600 || pruned.More {
		t.Fatalf("expected 600 pruned with More=false, got %+v", pruned)
	}
	_ = filepath.Join(dir, trafficFile)
}
