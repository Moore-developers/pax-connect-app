package aiusage

import (
	"context"
	"database/sql"
	"fmt"
	"time"

	"google.golang.org/protobuf/proto"
)

const limitMaterializedDDL = `
CREATE TABLE IF NOT EXISTS limit_snapshots_cache(
	cache_key TEXT PRIMARY KEY,
	revision INTEGER NOT NULL,
	generation INTEGER NOT NULL,
	retained_day INTEGER NOT NULL,
	observed_ms INTEGER NOT NULL,
	from_ms INTEGER NOT NULL,
	to_ms INTEGER NOT NULL,
	comp_from_ms INTEGER NOT NULL,
	comp_to_ms INTEGER NOT NULL,
	session_cli TEXT NOT NULL,
	session_id TEXT NOT NULL,
	payload BLOB NOT NULL
);
CREATE TABLE IF NOT EXISTS limit_session_rollups(
	cli TEXT NOT NULL,
	session TEXT NOT NULL,
	payload BLOB NOT NULL,
	PRIMARY KEY(cli, session)
);`

const (
	// Active (open-ended) period snapshots stay valid for 5 minutes at the same
	// revision/generation so elapsed-day comparison windows stay fresh.
	openSnapshotMaxAgeMs = 5 * 60 * 1000
	maxCachedSnapshots   = 64
)

func limitSnapshotKey(from, to, compFrom, compTo int64, selected *SessionKey) string {
	var cli, sid string
	if selected != nil {
		cli, sid = selected.CLI, selected.Session
	}
	return fmt.Sprintf("v1:%d:%d:%d:%d:%s:%s", from, to, compFrom, compTo, cli, sid)
}

func readMetaUint64(ctx context.Context, tx *sql.Tx, key string) uint64 {
	var v int64
	if err := tx.QueryRowContext(ctx, `SELECT value FROM meta WHERE key=?`, key).Scan(&v); err != nil || v < 0 {
		return 0
	}
	return uint64(v)
}

func readMetaInt64(ctx context.Context, tx *sql.Tx, key string) int64 {
	var v int64
	if err := tx.QueryRowContext(ctx, `SELECT value FROM meta WHERE key=?`, key).Scan(&v); err != nil {
		return 0
	}
	return v
}

// AnalyzeLimitsEncoded returns the exact protobuf-encoded AIUsageAnalysis for a limits query,
// hitting the persisted limit_snapshots_cache whenever valid and writing through synchronously on miss.
func (s *Store) AnalyzeLimitsEncoded(ctx context.Context, from, to int64, keys []SessionKey, comparison ...LimitComparisonRange) ([]byte, error) {
	now := s.options.Now()
	if from <= 0 || to <= from || to-from > MaxQuerySpanMillis || len(keys) > 1 {
		return nil, ErrRange
	}
	if len(comparison) > 1 {
		return nil, ErrRange
	}
	var compFrom, compTo int64
	if len(comparison) == 1 {
		prior := comparison[0]
		if prior.From <= 0 || prior.To <= prior.From || prior.To > from || prior.To-prior.From > MaxQuerySpanMillis {
			return nil, ErrRange
		}
		compFrom, compTo = prior.From, prior.To
	}
	var selected *SessionKey
	if len(keys) == 1 {
		if !validSessionKey(keys[0]) {
			return nil, ErrRange
		}
		selected = &keys[0]
	}
	if s.RebuildRequired() {
		return proto.Marshal(EncodeAnalysis(Analysis{
			RetainedFrom: now.AddDate(0, 0, -93).UnixMilli(),
			State:        s.State(),
		}))
	}

	nowMs := now.UnixMilli()
	retainedDay := limitDayStart(now.AddDate(0, 0, -93).UnixMilli(), time.Local).UnixMilli()
	todayStart := limitDayStart(nowMs, time.Local).UnixMilli()
	cacheKey := limitSnapshotKey(from, to, compFrom, compTo, selected)

	// 1. Fast cache lookup (< 0.2ms).
	if raw, ok := s.readCachedLimitSnapshot(ctx, cacheKey, to, todayStart, nowMs, retainedDay, selected != nil); ok {
		return raw, nil
	}

	// 2. Cache miss: compute exact AnalyzeLimits and write through synchronously.
	a, err := s.AnalyzeLimits(ctx, from, to, keys, comparison...)
	if err != nil {
		return nil, err
	}
	encoded, err := proto.Marshal(EncodeAnalysis(a))
	if err != nil {
		return nil, err
	}
	if s.w != nil && a.Limits != nil && a.State.Error == "" {
		var cli, sid string
		if selected != nil {
			cli, sid = selected.CLI, selected.Session
		}
		observed := a.Limits.Summary.ObservedThrough
		if observed == 0 {
			observed = min(to, nowMs+1)
		}
		s.persistLimitSnapshotSync(cacheKey, a.State.Revision, a.State.Generation, retainedDay, observed, from, to, compFrom, compTo, cli, sid, encoded)
	}
	return encoded, nil
}

func (s *Store) readCachedLimitSnapshot(
	ctx context.Context,
	cacheKey string,
	toMs, todayStart, nowMs, retainedDay int64,
	isDetail bool,
) ([]byte, bool) {
	tx, err := s.r.BeginTx(ctx, &sql.TxOptions{ReadOnly: true})
	if err != nil {
		return nil, false
	}
	defer func() { _ = tx.Rollback() }()

	rev := readMetaUint64(ctx, tx, "revision")
	gen := readMetaUint64(ctx, tx, "generation")
	var cachedRev, cachedGen uint64
	var cachedRetained, observedMs int64
	var payload []byte
	err = tx.QueryRowContext(ctx,
		`SELECT revision,generation,retained_day,observed_ms,payload FROM limit_snapshots_cache WHERE cache_key=?`,
		cacheKey,
	).Scan(&cachedRev, &cachedGen, &cachedRetained, &observedMs, &payload)
	if err != nil || len(payload) == 0 {
		return nil, false
	}
	if cachedGen != gen || cachedRetained != retainedDay {
		return nil, false
	}
	isClosedHistory := !isDetail && toMs <= todayStart
	if isClosedHistory {
		return payload, true
	}
	if cachedRev != rev {
		return nil, false
	}
	if !isDetail && toMs > nowMs && nowMs-observedMs > openSnapshotMaxAgeMs {
		return nil, false
	}
	return payload, true
}

func (s *Store) persistLimitSnapshotSync(
	cacheKey string,
	rev, gen uint64,
	retainedDay, observedMs, fromMs, toMs, compFromMs, compToMs int64,
	cli, sid string,
	payload []byte,
) {
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	_, _ = s.w.ExecContext(ctx, limitMaterializedDDL)
	_, _ = s.w.ExecContext(ctx,
		`INSERT OR REPLACE INTO limit_snapshots_cache(cache_key,revision,generation,retained_day,observed_ms,from_ms,to_ms,comp_from_ms,comp_to_ms,session_cli,session_id,payload)
		 VALUES(?,?,?,?,?,?,?,?,?,?,?,?)`,
		cacheKey, rev, gen, retainedDay, observedMs, fromMs, toMs, compFromMs, compToMs, cli, sid, payload,
	)
	// Keep snapshot cache bounded without scanning payloads.
	_, _ = s.w.ExecContext(ctx,
		`DELETE FROM limit_snapshots_cache WHERE generation<>? OR retained_day<>?`,
		gen, retainedDay,
	)
	_, _ = s.w.ExecContext(ctx,
		`DELETE FROM limit_snapshots_cache WHERE cache_key NOT IN (
			SELECT cache_key FROM limit_snapshots_cache ORDER BY observed_ms DESC LIMIT ?
		)`,
		maxCachedSnapshots,
	)
}

// RefreshLimitsCaches ensures persisted baselines, incremental per-session lifetime rollups,
// and canonical period snapshots (Today, 7d, Month, Year + top Today session) are warm in SQLite
// so cold-start and warm-start UI reads hit in-process mmap in < 1ms.
// Returns true if any cache rows were written.
func (s *Store) RefreshLimitsCaches(ctx context.Context, dirtySessions []SessionKey) (bool, error) {
	if s.RebuildRequired() || s.w == nil {
		return false, nil
	}
	now := s.options.Now()
	nowMs := now.UnixMilli()
	retainedFrom := now.AddDate(0, 0, -93).UnixMilli()
	retainedDay := limitDayStart(retainedFrom, time.Local).UnixMilli()

	// Check current watermarks under a quick read tx.
	tx, err := s.r.BeginTx(ctx, &sql.TxOptions{ReadOnly: true})
	if err != nil {
		return false, err
	}
	rev := readMetaUint64(ctx, tx, "revision")
	gen := readMetaUint64(ctx, tx, "generation")
	rollRev := readMetaUint64(ctx, tx, "rollups_revision")
	rollGen := readMetaUint64(ctx, tx, "rollups_generation")
	rollDay := readMetaInt64(ctx, tx, "rollups_retained_day")
	snapRev := readMetaUint64(ctx, tx, "snapshots_revision")
	snapGen := readMetaUint64(ctx, tx, "snapshots_generation")
	snapDay := readMetaInt64(ctx, tx, "snapshots_retained_day")
	snapAt := readMetaInt64(ctx, tx, "snapshots_warmed_ms")
	_ = tx.Rollback()

	rollupsFresh := rollRev == rev && rollGen == gen && rollDay == retainedDay
	snapshotsFresh := snapRev == rev && snapGen == gen && snapDay == retainedDay && nowMs-snapAt < openSnapshotMaxAgeMs-30_000
	if rollupsFresh && snapshotsFresh {
		return false, nil
	}

	if _, err := s.w.ExecContext(ctx, limitMaterializedDDL); err != nil {
		return false, err
	}
	if _, err := s.w.ExecContext(ctx, limitBaselinesDDL); err != nil {
		return false, err
	}

	// 1. Refresh per-session lifetime rollups (incremental when only a few dirty sessions changed).
	if !rollupsFresh {
		if err := s.refreshSessionRollups(ctx, now, retainedFrom, retainedDay, rev, gen, rollRev, rollGen, rollDay, dirtySessions); err != nil {
			return false, err
		}
	}

	// 2. Pre-warm canonical UI period snapshots (Today, 7d + top Today session; Month/Year on
	// bootstrap, generation/day rollover, or periodic refresh so 15s live ticks stay light).
	if !snapshotsFresh {
		includeHeavy := snapRev == 0 || snapGen != gen || snapDay != retainedDay || nowMs-snapAt >= openSnapshotMaxAgeMs-30_000
		if err := s.prewarmCanonicalSnapshots(ctx, now, retainedDay, rev, gen, includeHeavy); err != nil {
			return false, err
		}
	}
	return true, nil
}

func (s *Store) refreshSessionRollups(
	ctx context.Context,
	now time.Time,
	retainedFrom, retainedDay int64,
	rev, gen, rollRev, rollGen uint64,
	rollDay int64,
	dirtySessions []SessionKey,
) error {
	tomorrow := limitDayStart(now.UnixMilli(), time.Local).AddDate(0, 0, 1).UnixMilli()
	observed := min(tomorrow, now.UnixMilli()+1)

	canIncremental := rollGen == gen && rollDay == retainedDay && rollRev > 0 && len(dirtySessions) > 0 && len(dirtySessions) <= 64
	if canIncremental {
		tx, err := s.r.BeginTx(ctx, &sql.TxOptions{ReadOnly: true})
		if err != nil {
			return err
		}
		var dv int64
		if err = tx.QueryRowContext(ctx, "PRAGMA data_version").Scan(&dv); err != nil {
			_ = tx.Rollback()
			return err
		}
		lines, err := s.baselinesCache.get(ctx, tx, s.w, retainedFrom, dv, rev, gen)
		if err != nil {
			_ = tx.Rollback()
			return err
		}
		graph, err := readAgentGraph(ctx, tx)
		if err != nil {
			_ = tx.Rollback()
			return err
		}
		roots := map[SessionKey]struct{}{}
		for _, k := range dirtySessions {
			if validSessionKey(k) {
				roots[graph.root(k)] = struct{}{}
			}
		}
		src := &sqliteLimitSource{ctx: ctx, tx: tx, graph: graph}
		active := src.activeAgents(retainedFrom, tomorrow)
		updated := make(map[SessionKey][]byte, len(roots))
		for root := range roots {
			facts, _ := src.sliceSessionFacts(root, retainedFrom, observed, lines, 100000)
			if len(facts) == 0 {
				updated[root] = nil
				continue
			}
			lim := assembleLimits(facts, graph, active, nil)
			if lim == nil || len(lim.Primary) == 0 {
				updated[root] = nil
				continue
			}
			var found *LimitRow
			for i := range lim.Primary {
				if lim.Primary[i].CLI == root.CLI && lim.Primary[i].Session == root.Session {
					found = &lim.Primary[i]
					break
				}
			}
			if found == nil {
				updated[root] = nil
				continue
			}
			pbRow := encodeLimitRows([]LimitRow{*found})[0]
			raw, err := proto.Marshal(pbRow)
			if err != nil {
				_ = tx.Rollback()
				return err
			}
			updated[root] = raw
		}
		_ = tx.Rollback()

		wtx, err := s.w.BeginTx(ctx, nil)
		if err != nil {
			return err
		}
		for k, raw := range updated {
			if len(raw) == 0 {
				if _, err := wtx.ExecContext(ctx, `DELETE FROM limit_session_rollups WHERE cli=? AND session=?`, k.CLI, k.Session); err != nil {
					_ = wtx.Rollback()
					return err
				}
				continue
			}
			if _, err := wtx.ExecContext(ctx,
				`INSERT OR REPLACE INTO limit_session_rollups(cli,session,payload) VALUES(?,?,?)`,
				k.CLI, k.Session, raw,
			); err != nil {
				_ = wtx.Rollback()
				return err
			}
		}
		if err := setRollupMeta(ctx, wtx, rev, gen, retainedDay); err != nil {
			_ = wtx.Rollback()
			return err
		}
		return wtx.Commit()
	}

	// Full rebuild of limit_session_rollups (once on bootstrap / generation change / new day).
	full, err := s.AnalyzeLimits(ctx, retainedFrom, tomorrow, nil)
	if err != nil {
		return err
	}
	wtx, err := s.w.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	if _, err := wtx.ExecContext(ctx, `DELETE FROM limit_session_rollups`); err != nil {
		_ = wtx.Rollback()
		return err
	}
	if full.Limits != nil && len(full.Limits.Primary) > 0 {
		stmt, err := wtx.PrepareContext(ctx, `INSERT OR REPLACE INTO limit_session_rollups(cli,session,payload) VALUES(?,?,?)`)
		if err != nil {
			_ = wtx.Rollback()
			return err
		}
		for _, pbRow := range encodeLimitRows(full.Limits.Primary) {
			raw, err := proto.Marshal(pbRow)
			if err != nil {
				_ = stmt.Close()
				_ = wtx.Rollback()
				return err
			}
			if _, err := stmt.ExecContext(ctx, pbRow.Cli, pbRow.SessionId, raw); err != nil {
				_ = stmt.Close()
				_ = wtx.Rollback()
				return err
			}
		}
		_ = stmt.Close()
	}
	if err := setRollupMeta(ctx, wtx, rev, gen, retainedDay); err != nil {
		_ = wtx.Rollback()
		return err
	}
	return wtx.Commit()
}

func setRollupMeta(ctx context.Context, tx *sql.Tx, rev, gen uint64, retainedDay int64) error {
	for _, kv := range []struct {
		k string
		v int64
	}{
		{"rollups_revision", int64(rev)},
		{"rollups_generation", int64(gen)},
		{"rollups_retained_day", retainedDay},
	} {
		if _, err := tx.ExecContext(ctx, `INSERT OR REPLACE INTO meta(key,value) VALUES(?,?)`, kv.k, kv.v); err != nil {
			return err
		}
	}
	return nil
}

type canonicalPeriodSpec struct {
	from, to         int64
	compFrom, compTo int64
}

func canonicalPeriodSpecs(now time.Time) []canonicalPeriodSpec {
	loc := time.Local
	today := time.Date(now.Year(), now.Month(), now.Day(), 0, 0, 0, 0, loc)
	tomorrow := today.AddDate(0, 0, 1)
	yesterday := today.AddDate(0, 0, -1)
	d7Start := today.AddDate(0, 0, -6)
	d7Prev := d7Start.AddDate(0, 0, -7)
	monthStart := time.Date(now.Year(), now.Month(), 1, 0, 0, 0, 0, loc)
	prevMonthStart := monthStart.AddDate(0, -1, 0)
	yearStart := time.Date(now.Year(), 1, 1, 0, 0, 0, 0, loc)
	prevYearStart := yearStart.AddDate(-1, 0, 0)
	return []canonicalPeriodSpec{
		{today.UnixMilli(), tomorrow.UnixMilli(), yesterday.UnixMilli(), today.UnixMilli()},
		{d7Start.UnixMilli(), tomorrow.UnixMilli(), d7Prev.UnixMilli(), d7Start.UnixMilli()},
		{monthStart.UnixMilli(), tomorrow.UnixMilli(), prevMonthStart.UnixMilli(), monthStart.UnixMilli()},
		{yearStart.UnixMilli(), tomorrow.UnixMilli(), prevYearStart.UnixMilli(), yearStart.UnixMilli()},
	}
}

func (s *Store) prewarmCanonicalSnapshots(ctx context.Context, now time.Time, retainedDay int64, rev, gen uint64, includeHeavy bool) error {
	specs := canonicalPeriodSpecs(now)
	if !includeHeavy && len(specs) > 2 {
		specs = specs[:2]
	}
	var topToday *SessionKey
	for i, sp := range specs {
		comp := LimitComparisonRange{From: sp.compFrom, To: sp.compTo}
		a, err := s.AnalyzeLimits(ctx, sp.from, sp.to, nil, comp)
		if err != nil {
			return err
		}
		if i == 0 && a.Limits != nil && len(a.Limits.Primary) > 0 {
			k := SessionKey{CLI: a.Limits.Primary[0].CLI, Session: a.Limits.Primary[0].Session}
			topToday = &k
		}
		encoded, err := proto.Marshal(EncodeAnalysis(a))
		if err != nil {
			return err
		}
		observed := min(sp.to, now.UnixMilli()+1)
		if a.Limits != nil && a.Limits.Summary.ObservedThrough > 0 {
			observed = a.Limits.Summary.ObservedThrough
		}
		key := limitSnapshotKey(sp.from, sp.to, sp.compFrom, sp.compTo, nil)
		s.persistLimitSnapshotSync(key, rev, gen, retainedDay, observed, sp.from, sp.to, sp.compFrom, sp.compTo, "", "", encoded)
	}
	// Pre-warm the auto-selected top session detail for Today so cold-start detail is also < 1ms.
	if topToday != nil {
		sp := specs[0]
		comp := LimitComparisonRange{From: sp.compFrom, To: sp.compTo}
		if _, err := s.AnalyzeLimitsEncoded(ctx, sp.from, sp.to, []SessionKey{*topToday}, comp); err != nil {
			return err
		}
	}
	wtx, err := s.w.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	for _, kv := range []struct {
		k string
		v int64
	}{
		{"snapshots_revision", int64(rev)},
		{"snapshots_generation", int64(gen)},
		{"snapshots_retained_day", retainedDay},
		{"snapshots_warmed_ms", now.UnixMilli()},
	} {
		if _, err := wtx.ExecContext(ctx, `INSERT OR REPLACE INTO meta(key,value) VALUES(?,?)`, kv.k, kv.v); err != nil {
			_ = wtx.Rollback()
			return err
		}
	}
	return wtx.Commit()
}
