package historystore

import (
	"context"
	"database/sql"
	"fmt"
	"strconv"
	"time"
)

const pruneBulkChunk = 4096

// Prune removes bounded facts and their query projections atomically. The
// projector refreshes only groups touched by removed events or summaries.
func (l *Logs) Prune(ctx context.Context, before time.Time, limits Limits) (Pruned, error) {
	if err := limits.validate(); err != nil {
		return Pruned{}, err
	}
	var result Pruned
	err := l.Update(ctx, func(t *LogsTx) error {
		deadline := time.Now().Add(limits.Duration)
		cutoff := before.UnixMilli()
		if limits.Rows >= pruneBulkChunk {
			fast, total, ferr := t.tryPruneAllExpired(ctx, cutoff)
			if ferr != nil {
				return ferr
			}
			if fast {
				result.Deleted = total
				if total > 0 {
					if _, err := t.tx.ExecContext(ctx, `INSERT INTO meta(key,value) VALUES(?,?) ON CONFLICT(key) DO UPDATE SET value=CAST(max(CAST(value AS INTEGER),CAST(excluded.value AS INTEGER)) AS TEXT)`, MetaLogRemovalBefore, strconv.FormatInt(cutoff, 10)); err != nil {
						return err
					}
				}
				return nil
			}
		}
		for _, kind := range []string{"connections", "events", "diagnostics"} {
			for result.Deleted < limits.Rows && time.Now().Before(deadline) {
				n, err := t.pruneColumnChunk(ctx, kind, cutoff, min(pruneBulkChunk, limits.Rows-result.Deleted))
				if err != nil {
					return err
				}
				result.Deleted += n
				if n == 0 {
					break
				}
			}
		}
		if result.Deleted > 0 {
			if _, err := t.tx.ExecContext(ctx, `INSERT INTO meta(key,value) VALUES(?,?) ON CONFLICT(key) DO UPDATE SET value=CAST(max(CAST(value AS INTEGER),CAST(excluded.value AS INTEGER)) AS TEXT)`, MetaLogRemovalBefore, strconv.FormatInt(cutoff, 10)); err != nil {
				return err
			}

		}
		for _, q := range []string{"SELECT EXISTS(SELECT 1 FROM col_connections WHERE last_activity_ms<?)", "SELECT EXISTS(SELECT 1 FROM col_events WHERE at_ns<?)", "SELECT EXISTS(SELECT 1 FROM diagnostics WHERE at_ms<?)"} {
			edge := cutoff
			if q == "SELECT EXISTS(SELECT 1 FROM col_events WHERE at_ns<?)" {
				edge = columnMillisNS(cutoff)
			}
			var more bool
			if err := t.tx.QueryRowContext(ctx, q, edge).Scan(&more); err != nil {
				return err
			}
			result.More = result.More || more
		}
		return nil
	})
	return result, err
}

// PruneOldest removes the oldest bounded chunk of log facts regardless of
// timestamp, used to enforce the hard database size cap (e.g. 512 MiB).
func (l *Logs) PruneOldest(ctx context.Context, limits Limits) (Pruned, error) {
	if err := limits.validate(); err != nil {
		return Pruned{}, err
	}
	var result Pruned
	err := l.Update(ctx, func(t *LogsTx) error {
		deadline := time.Now().Add(limits.Duration)
		var maxRemovedMs int64
		for _, kind := range []string{"events", "connections", "diagnostics"} {
			for result.Deleted < limits.Rows && time.Now().Before(deadline) {
				chunk := min(pruneBulkChunk, limits.Rows-result.Deleted)
				cutoff, ok, err := t.oldestChunkCutoff(ctx, kind, chunk)
				if err != nil {
					return err
				}
				if !ok {
					break
				}
				n, err := t.pruneColumnChunk(ctx, kind, cutoff+1, chunk)
				if err != nil {
					return err
				}
				result.Deleted += n
				if n > 0 && cutoff+1 > maxRemovedMs {
					maxRemovedMs = cutoff + 1
				}
				if n < chunk {
					break
				}
			}
		}
		if result.Deleted > 0 && maxRemovedMs > 0 {
			if _, err := t.tx.ExecContext(ctx, `INSERT INTO meta(key,value) VALUES(?,?) ON CONFLICT(key) DO UPDATE SET value=CAST(max(CAST(value AS INTEGER),CAST(excluded.value AS INTEGER)) AS TEXT)`, MetaLogRemovalBefore, strconv.FormatInt(maxRemovedMs, 10)); err != nil {
				return err
			}
		}
		result.More = result.Deleted >= limits.Rows
		return nil
	})
	return result, err
}

func (t *LogsTx) tryPruneAllExpired(ctx context.Context, cutoff int64) (bool, int, error) {
	var hasSurviving bool
	if err := t.tx.QueryRowContext(ctx,
		`SELECT EXISTS(SELECT 1 FROM col_connections WHERE last_activity_ms>=?)
		     OR EXISTS(SELECT 1 FROM col_events WHERE at_ns>=?)
		     OR EXISTS(SELECT 1 FROM diagnostics WHERE at_ms>=?)`,
		cutoff, columnMillisNS(cutoff), cutoff,
	).Scan(&hasSurviving); err != nil {
		return false, 0, err
	}
	if hasSurviving {
		return false, 0, nil
	}
	var total int
	if err := t.tx.QueryRowContext(ctx,
		`SELECT (SELECT count(*) FROM col_connections) + (SELECT count(*) FROM col_events) + (SELECT count(*) FROM diagnostics)`,
	).Scan(&total); err != nil {
		return false, 0, err
	}
	if total == 0 {
		return true, 0, nil
	}
	if err := t.ClearLogTables(ctx); err != nil {
		return false, 0, err
	}
	// All log and projection tables were just truncated; no orphan scan needed.
	if t.columns != nil {
		t.columns.removed = false
	}
	return true, total, nil
}

func (t *LogsTx) oldestChunkCutoff(ctx context.Context, kind string, limit int) (int64, bool, error) {
	var q string
	var nsToMs bool
	switch kind {
	case "connections":
		q = "SELECT max(last_activity_ms) FROM (SELECT last_activity_ms FROM col_connections ORDER BY last_activity_ms LIMIT ?)"
	case "events":
		q = "SELECT max(at_ns) FROM (SELECT at_ns FROM col_events ORDER BY at_ns LIMIT ?)"
		nsToMs = true
	case "diagnostics":
		q = "SELECT max(at_ms) FROM (SELECT at_ms FROM diagnostics ORDER BY at_ms LIMIT ?)"
	default:
		return 0, false, fmt.Errorf("historystore: unknown prune target %s", kind)
	}
	var v sql.NullInt64
	if err := t.tx.QueryRowContext(ctx, q, limit).Scan(&v); err != nil {
		return 0, false, err
	}
	if !v.Valid {
		return 0, false, nil
	}
	if nsToMs {
		return v.Int64 / int64(time.Millisecond), true, nil
	}
	return v.Int64, true, nil
}

func (t *LogsTx) pruneColumnChunk(ctx context.Context, kind string, cutoff int64, limit int) (int, error) {
	switch kind {
	case "connections":
		return t.pruneConnectionsBulk(ctx, cutoff, limit)
	case "events":
		return t.pruneEventsBulk(ctx, cutoff, limit)
	case "diagnostics":
		res, err := t.tx.ExecContext(ctx, "DELETE FROM diagnostics WHERE rowid IN(SELECT rowid FROM diagnostics WHERE at_ms<? LIMIT ?)", cutoff, limit)
		if err != nil {
			return 0, err
		}
		n, err := res.RowsAffected()
		return int(n), err
	}
	return 0, fmt.Errorf("historystore: unknown prune target %s", kind)
}

func (t *LogsTx) pruneConnectionsBulk(ctx context.Context, cutoff int64, limit int) (int, error) {
	if _, err := t.tx.ExecContext(ctx, "CREATE TEMP TABLE IF NOT EXISTS _pax_prune_k(k TEXT PRIMARY KEY) WITHOUT ROWID"); err != nil {
		return 0, err
	}
	if _, err := t.tx.ExecContext(ctx, "DELETE FROM _pax_prune_k"); err != nil {
		return 0, err
	}
	res, err := t.tx.ExecContext(ctx, "INSERT OR IGNORE INTO _pax_prune_k(k) SELECT flow_key FROM col_connections WHERE last_activity_ms<? ORDER BY last_activity_ms LIMIT ?", cutoff, limit)
	if err != nil {
		return 0, err
	}
	inserted, err := res.RowsAffected()
	if err != nil || inserted == 0 {
		return 0, err
	}
	// Only connections that still have live events in col_event_index need projector group refresh.
	// Uses partial covering index col_e_flow(flow_key, at_ns, event_id) WHERE flow_key<>''.
	rows, err := t.tx.QueryContext(ctx, "SELECT k FROM _pax_prune_k WHERE EXISTS(SELECT 1 FROM col_event_index WHERE flow_key=k AND flow_key<>'')")
	if err != nil {
		return 0, err
	}
	liveKeys, err := scanColumnKeys(rows)
	if err != nil {
		return 0, err
	}
	if len(t.summaries) > 0 {
		allRows, aerr := t.tx.QueryContext(ctx, "SELECT k FROM _pax_prune_k")
		if aerr != nil {
			return 0, aerr
		}
		allKeys, aerr := scanColumnKeys(allRows)
		if aerr != nil {
			return 0, aerr
		}
		for _, k := range allKeys {
			delete(t.summaries, k)
		}
	}
	for _, q := range [...]string{
		"DELETE FROM col_connections WHERE flow_key IN(SELECT k FROM _pax_prune_k)",
		"DELETE FROM col_traffic WHERE flow_key IN(SELECT k FROM _pax_prune_k)",
		"DELETE FROM col_members WHERE flow_key IN(SELECT k FROM _pax_prune_k)",
		"DELETE FROM col_answers WHERE owner_kind=1 AND owner_key IN(SELECT k FROM _pax_prune_k)",
	} {
		if _, err = t.tx.ExecContext(ctx, q); err != nil {
			return 0, err
		}
	}
	if t.columns != nil {
		t.columns.removed = true
	}
	if t.batch != nil && len(liveKeys) > 0 {
		t.batch.RemovedConnections = append(t.batch.RemovedConnections, liveKeys...)
	}
	return int(inserted), nil
}

func (t *LogsTx) pruneEventsBulk(ctx context.Context, cutoff int64, limit int) (int, error) {
	if _, err := t.tx.ExecContext(ctx, "CREATE TEMP TABLE IF NOT EXISTS _pax_prune_k(k TEXT PRIMARY KEY) WITHOUT ROWID"); err != nil {
		return 0, err
	}
	if _, err := t.tx.ExecContext(ctx, "DELETE FROM _pax_prune_k"); err != nil {
		return 0, err
	}
	res, err := t.tx.ExecContext(ctx, "INSERT OR IGNORE INTO _pax_prune_k(k) SELECT event_id FROM col_events WHERE at_ns<? ORDER BY at_ns LIMIT ?", columnMillisNS(cutoff), limit)
	if err != nil {
		return 0, err
	}
	inserted, err := res.RowsAffected()
	if err != nil || inserted == 0 {
		return 0, err
	}
	// Capture only distinct flow_keys whose connection still survives in col_connections.
	flowRows, err := t.tx.QueryContext(ctx, "SELECT DISTINCT i.flow_key FROM col_events e JOIN _pax_prune_k p ON p.k=e.event_id JOIN col_identities i ON i.id=e.identity_id WHERE i.flow_key<>'' AND EXISTS(SELECT 1 FROM col_connections c WHERE c.flow_key=i.flow_key)")
	if err != nil {
		return 0, err
	}
	survivingFlows, err := scanColumnKeys(flowRows)
	if err != nil {
		return 0, err
	}
	if _, err = t.tx.ExecContext(ctx, "CREATE TEMP TABLE IF NOT EXISTS _pax_prune_g(v TEXT NOT NULL, g TEXT NOT NULL, PRIMARY KEY(v, g)) WITHOUT ROWID"); err != nil {
		return 0, err
	}
	if _, err = t.tx.ExecContext(ctx, "DELETE FROM _pax_prune_g"); err != nil {
		return 0, err
	}
	if _, err = t.tx.ExecContext(ctx, `INSERT OR IGNORE INTO _pax_prune_g(v, g)
		SELECT 'activity', activity FROM col_event_index WHERE event_id IN(SELECT k FROM _pax_prune_k) AND activity<>''
		UNION ALL SELECT 'access', access FROM col_event_index WHERE event_id IN(SELECT k FROM _pax_prune_k) AND access<>''
		UNION ALL SELECT 'problems', problem FROM col_event_index WHERE event_id IN(SELECT k FROM _pax_prune_k) AND problem<>''
		UNION ALL SELECT 'operations', operation FROM col_event_index WHERE event_id IN(SELECT k FROM _pax_prune_k) AND operation<>''`); err != nil {
		return 0, err
	}
	for _, q := range [...]string{
		"DELETE FROM col_events WHERE event_id IN(SELECT k FROM _pax_prune_k)",
		"DELETE FROM col_event_index WHERE event_id IN(SELECT k FROM _pax_prune_k)",
		"DELETE FROM col_raw WHERE event_id IN(SELECT k FROM _pax_prune_k)",
		"DELETE FROM col_texts WHERE event_id IN(SELECT k FROM _pax_prune_k)",
		"DELETE FROM col_sections WHERE event_id IN(SELECT k FROM _pax_prune_k)",
		"DELETE FROM col_fields WHERE event_id IN(SELECT k FROM _pax_prune_k)",
		"DELETE FROM col_answers WHERE owner_kind=0 AND owner_key IN(SELECT k FROM _pax_prune_k)",
	} {
		if _, err = t.tx.ExecContext(ctx, q); err != nil {
			return 0, err
		}
	}
	// Bulk-delete completely empty groups directly in SQL using col_e_* partial indexes.
	for _, q := range [...]string{
		"DELETE FROM col_groups WHERE view='activity' AND group_key IN(SELECT g FROM _pax_prune_g WHERE v='activity') AND NOT EXISTS(SELECT 1 FROM col_event_index WHERE activity=col_groups.group_key)",
		"DELETE FROM col_groups WHERE view='access' AND group_key IN(SELECT g FROM _pax_prune_g WHERE v='access') AND NOT EXISTS(SELECT 1 FROM col_event_index WHERE access=col_groups.group_key AND access<>'')",
		"DELETE FROM col_groups WHERE view='problems' AND group_key IN(SELECT g FROM _pax_prune_g WHERE v='problems') AND NOT EXISTS(SELECT 1 FROM col_event_index WHERE problem=col_groups.group_key AND problem<>'')",
		"DELETE FROM col_groups WHERE view='operations' AND group_key IN(SELECT g FROM _pax_prune_g WHERE v='operations') AND NOT EXISTS(SELECT 1 FROM col_event_index WHERE operation=col_groups.group_key AND operation<>'')",
	} {
		if _, err = t.tx.ExecContext(ctx, q); err != nil {
			return 0, err
		}
	}
	// Pass only the small set of surviving boundary groups to the projector for recount.
	gRows, err := t.tx.QueryContext(ctx, `SELECT v, g FROM _pax_prune_g WHERE
		(v='activity' AND EXISTS(SELECT 1 FROM col_event_index WHERE activity=g)) OR
		(v='access' AND EXISTS(SELECT 1 FROM col_event_index WHERE access=g AND access<>'')) OR
		(v='problems' AND EXISTS(SELECT 1 FROM col_event_index WHERE problem=g AND problem<>'')) OR
		(v='operations' AND EXISTS(SELECT 1 FROM col_event_index WHERE operation=g AND operation<>''))`)
	if err != nil {
		return 0, err
	}
	var survivingGroups []ColumnEventIndex
	for gRows.Next() {
		var view, key string
		if err = gRows.Scan(&view, &key); err != nil {
			break
		}
		var idx ColumnEventIndex
		switch view {
		case "activity":
			idx.Activity = key
		case "access":
			idx.Access = key
		case "problems":
			idx.Problem = key
		case "operations":
			idx.Operation = key
		}
		survivingGroups = append(survivingGroups, idx)
	}
	gErr := gRows.Err()
	_ = gRows.Close()
	if err != nil {
		return 0, err
	}
	if gErr != nil {
		return 0, gErr
	}
	if t.columns != nil {
		t.columns.removed = true
		t.columns.events = nil
	}
	if t.batch != nil {
		if len(survivingFlows) > 0 {
			t.batch.RemovedFlows = append(t.batch.RemovedFlows, survivingFlows...)
		}
		if len(survivingGroups) > 0 {
			t.batch.RemovedGroups = append(t.batch.RemovedGroups, survivingGroups...)
		}
	}
	return int(inserted), nil
}

func scanColumnKeys(rows *sql.Rows) ([]string, error) {
	var keys []string
	var err error
	for rows.Next() {
		var key string
		if err = rows.Scan(&key); err != nil {
			break
		}
		keys = append(keys, key)
	}
	re := rows.Err()
	_ = rows.Close()
	if err != nil {
		return nil, err
	}
	return keys, re
}

func (t *ColumnsTx) pruneColumnOrphans(ctx context.Context, limit int) error {
	for _, q := range []string{
		`DELETE FROM col_group_options WHERE group_key IN(SELECT group_key FROM col_group_options o WHERE NOT EXISTS(SELECT 1 FROM col_groups g WHERE g.view='activity' AND g.group_key=o.group_key) LIMIT ?)`,
		`DELETE FROM col_option_values WHERE id IN(SELECT id FROM col_option_values v WHERE id NOT IN(SELECT app_id FROM col_group_options UNION SELECT route_id FROM col_group_options UNION SELECT rule_id FROM col_group_options) LIMIT ?)`,
		`DELETE FROM col_traffic WHERE flow_key IN(SELECT flow_key FROM col_traffic t WHERE NOT EXISTS(SELECT 1 FROM col_connections c WHERE c.flow_key=t.flow_key) LIMIT ?)`,
		// The key is view + NUL + group key. SQLite TEXT substr stops at NUL,
		// so split the BLOB and cast back before probing the group primary key.
		`DELETE FROM col_answers WHERE owner_kind=2 AND owner_key IN(SELECT a.owner_key FROM col_answers a WHERE a.owner_kind=2 AND NOT EXISTS(SELECT 1 FROM col_groups g WHERE g.view=CAST(substr(CAST(a.owner_key AS BLOB),1,instr(CAST(a.owner_key AS BLOB),x'00')-1) AS TEXT) AND g.group_key=CAST(substr(CAST(a.owner_key AS BLOB),instr(CAST(a.owner_key AS BLOB),x'00')+1) AS TEXT)) LIMIT ?)`,
		`DELETE FROM col_objects WHERE id IN(SELECT id FROM col_objects o WHERE NOT EXISTS(SELECT 1 FROM col_members m WHERE m.object_id=o.id) LIMIT ?)`,
		`DELETE FROM col_identities WHERE id IN(SELECT id FROM col_identities i WHERE NOT EXISTS(SELECT 1 FROM col_events e WHERE e.identity_id=i.id) AND NOT EXISTS(SELECT 1 FROM col_connections c WHERE c.identity_id=i.id) AND NOT EXISTS(SELECT 1 FROM col_groups g WHERE g.identity_id=i.id) LIMIT ?)`,
	} {
		if _, err := t.tx.ExecContext(ctx, q, limit); err != nil {
			return err
		}
	}
	return nil
}
