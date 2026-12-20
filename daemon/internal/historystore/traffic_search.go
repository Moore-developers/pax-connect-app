package historystore

import (
	"context"
	"database/sql"
	"fmt"
	"strings"
	"time"
)

const searchEvidencePKCols = "resolution,bucket_ms,dimension,object,route,direction,evidence"

// WITHOUT ROWID eliminates the duplicate full-width sqlite_autoindex_search_evidence_1
// copy (~43% of search_evidence size) and the redundant search_evidence_time index
// since every query & prune predicate leads with (resolution, bucket_ms).
const trafficSearchDDL = `CREATE TABLE IF NOT EXISTS search_evidence(
 resolution INTEGER NOT NULL,bucket_ms INTEGER NOT NULL,dimension TEXT NOT NULL,object TEXT NOT NULL,
 route TEXT NOT NULL,direction TEXT NOT NULL,evidence TEXT NOT NULL,
 PRIMARY KEY(resolution,bucket_ms,dimension,object,route,direction,evidence)) WITHOUT ROWID;`

// CompactSearchEvidence upgrades a legacy ROWID search_evidence table in-place into
// a WITHOUT ROWID clustered B-tree and drops the redundant search_evidence_time index.
// Safe, atomic, and O(1) memoized once compacted.
func (t *Traffic) CompactSearchEvidence(ctx context.Context) (bool, error) {
	if t == nil || t.store == nil {
		return false, nil
	}
	if t.searchEvidenceCompacted.Load() {
		return false, nil
	}
	var tableSQL string
	err := t.w.QueryRowContext(ctx, "SELECT COALESCE(sql,'') FROM sqlite_master WHERE type='table' AND name='search_evidence'").Scan(&tableSQL)
	if err != nil {
		return false, err
	}
	if tableSQL == "" {
		t.searchEvidenceCompacted.Store(true)
		return false, nil
	}
	if strings.Contains(strings.ToUpper(tableSQL), "WITHOUT ROWID") {
		_, _ = t.w.ExecContext(ctx, "DROP INDEX IF EXISTS search_evidence_time")
		t.searchEvidenceCompacted.Store(true)
		return false, nil
	}
	err = t.update(ctx, func(tx *sql.Tx) error {
		if _, e := tx.ExecContext(ctx, `DROP TABLE IF EXISTS search_evidence_v2;
CREATE TABLE search_evidence_v2(
 resolution INTEGER NOT NULL,bucket_ms INTEGER NOT NULL,dimension TEXT NOT NULL,object TEXT NOT NULL,
 route TEXT NOT NULL,direction TEXT NOT NULL,evidence TEXT NOT NULL,
 PRIMARY KEY(resolution,bucket_ms,dimension,object,route,direction,evidence)) WITHOUT ROWID;`); e != nil {
			return e
		}
		if _, e := tx.ExecContext(ctx, `INSERT OR IGNORE INTO search_evidence_v2 SELECT resolution,bucket_ms,dimension,object,route,direction,evidence FROM search_evidence`); e != nil {
			return e
		}
		if _, e := tx.ExecContext(ctx, `DROP TABLE search_evidence; ALTER TABLE search_evidence_v2 RENAME TO search_evidence;`); e != nil {
			return e
		}
		_, e := tx.ExecContext(ctx, `INSERT OR REPLACE INTO meta(key,value) VALUES('search_evidence_without_rowid','1')`)
		return e
	})
	if err != nil {
		return false, fmt.Errorf("historystore: compact search_evidence: %w", err)
	}
	// Best-effort one-time VACUUM immediately returns both dropped autoindex pages
	// and accumulated B-tree fragmentation to the OS (~50% size cut on mature DBs).
	_, _ = t.w.ExecContext(ctx, "VACUUM")
	_, _ = t.Checkpoint(ctx)
	t.searchEvidenceCompacted.Store(true)
	return true, nil
}

// PutSearchEvidence appends distinct text, without rewriting the aggregate row's
// accumulated index. resolution is 0 for five-minute buckets, 1 for exact cuts.
func (t *TrafficTx) PutSearchEvidence(ctx context.Context, resolution int, key TrafficKey, text string) error {
	if text == "" {
		return nil
	}
	if t.searchInsert == nil {
		var err error
		t.searchInsert, err = t.tx.PrepareContext(ctx, `INSERT OR IGNORE INTO search_evidence VALUES(?,?,?,?,?,?,?)`)
		if err != nil {
			return err
		}
	}
	_, err := t.searchInsert.ExecContext(ctx, resolution, key.BucketMs, key.Dimension, key.Object, key.Route, key.Direction, strings.ToLower(text))
	return err
}

func (t *TrafficTx) closeStatements() {
	if t.searchInsert != nil {
		_ = t.searchInsert.Close()
	}
	for _, s := range t.stmts {
		_ = s.Close()
	}
	t.stmts = nil
}

// MatchingSearch visits object identities whose retained evidence matches term.
// Normalization uses Go Unicode case folding, matching controller search policy.
func (r *TrafficRead) MatchingSearch(ctx context.Context, resolution int, from, until time.Time, dimensions []string, term string, visit func(TrafficKey) error) error {
	query := `SELECT DISTINCT dimension,object,route,direction FROM search_evidence WHERE resolution=? AND bucket_ms>=? AND bucket_ms<? AND instr(evidence,?)>0`
	args := []any{resolution, from.UnixMilli(), until.UnixMilli(), strings.ToLower(term)}
	if len(dimensions) > 0 {
		query += " AND dimension IN (" + strings.TrimSuffix(strings.Repeat("?,", len(dimensions)), ",") + ")"
		for _, d := range dimensions {
			args = append(args, d)
		}
	}
	rows, err := r.tx.QueryContext(ctx, query, args...)
	if err != nil {
		return fmt.Errorf("historystore: search evidence: %w", err)
	}
	defer func() { _ = rows.Close() }()
	for rows.Next() {
		var key TrafficKey
		if err = rows.Scan(&key.Dimension, &key.Object, &key.Route, &key.Direction); err != nil {
			return err
		}
		if err = visit(key); err != nil {
			return err
		}
	}
	return rows.Err()
}
