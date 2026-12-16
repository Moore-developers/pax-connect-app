package aiusage

import (
	"context"
	"database/sql"
	"time"
)

// AnalyzeLimits reads a consistent, bounded limits projection without changing the ledger.
// Date-window aggregates include descendants; the trend ignores dates and excludes agents.
func (s *Store) AnalyzeLimits(ctx context.Context, from, to int64, keys []SessionKey, comparison ...LimitComparisonRange) (Analysis, error) {
	now := s.options.Now()
	out := Analysis{RetainedFrom: now.AddDate(0, 0, -93).UnixMilli()}
	if from <= 0 || to <= from || to-from > MaxQuerySpanMillis || len(keys) > 1 {
		return out, ErrRange
	}
	if len(comparison) > 1 {
		return out, ErrRange
	}
	if len(comparison) == 1 {
		prior := comparison[0]
		if prior.From <= 0 || prior.To <= prior.From || prior.To > from || prior.To-prior.From > MaxQuerySpanMillis {
			return out, ErrRange
		}
	}
	if len(keys) == 1 && !validSessionKey(keys[0]) {
		return out, ErrRange
	}
	if s.RebuildRequired() {
		out.State = s.State()
		return out, nil
	}

	tx, err := s.r.BeginTx(ctx, &sql.TxOptions{ReadOnly: true})
	if err != nil {
		return out, ErrUnavailable
	}
	defer func() { _ = tx.Rollback() }()

	var dv int64
	if err = tx.QueryRowContext(ctx, "PRAGMA data_version").Scan(&dv); err != nil {
		return out, ErrUnavailable
	}
	var rev, gen, catRev uint64
	var catReady bool
	if err = tx.QueryRowContext(ctx, `SELECT (SELECT value FROM meta WHERE key='revision'),(SELECT value FROM meta WHERE key='generation'),(SELECT value FROM meta WHERE key='catalog_revision'),(SELECT value FROM meta WHERE key='catalog_ready')`).Scan(&rev, &gen, &catRev, &catReady); err != nil {
		return out, ErrUnavailable
	}
	out.State.Revision = rev
	out.State.Generation = gen
	out.State.CatalogRevision = catRev
	out.State.CatalogReady = catReady

	lines, err := s.baselinesCache.get(ctx, tx, s.w, out.RetainedFrom, dv, rev, gen)
	if err != nil {
		return out, ErrUnavailable
	}
	graph, err := readAgentGraph(ctx, tx)
	if err != nil {
		return out, ErrUnavailable
	}
	src := &sqliteLimitSource{ctx: ctx, tx: tx, graph: graph}

	// The upper bound is exclusive; include requests stamped in the current
	// millisecond, but never extend a completed caller-specified range.
	observed := min(to, now.UnixMilli()+1)
	var selected *SessionKey
	if len(keys) == 1 {
		selected = &keys[0]
	}
	if selected == nil {
		facts, partial := src.sliceFacts(max(from, out.RetainedFrom), observed, lines, 100000)
		active := src.activeAgents(from, to)
		out.Limits = assembleLimits(facts, graph, active, nil)
		out.Limits.Summary.ObservedThrough = observed
		out.Limits.Summary.Days = limitDays(facts, graph, nil, from, to, observed, out.RetainedFrom, partial, time.Local)
		out.Truncated = partial
		out.Limits.Summary.Comparison = computeLimitComparison(src, lines, nil, from, to, observed, out.RetainedFrom, out.Limits.Summary.Days, partial, time.Local, comparison...)
	} else {
		facts, partial := src.sliceSessionFacts(*selected, max(from, out.RetainedFrom), observed, lines, 100000)
		active := src.activeAgents(from, to)
		out.Limits = assembleLimits(facts, graph, active, selected)
		summary := &out.Limits.Summary
		summary.ObservedThrough = observed
		summary.Days = limitDays(facts, graph, selected, from, to, observed, out.RetainedFrom, partial, time.Local)
		summary.Comparison = computeLimitComparison(src, lines, selected, from, to, observed, out.RetainedFrom, summary.Days, partial, time.Local, comparison...)
		out.Truncated = partial
		main, truncated := src.trendFacts(*selected, out.RetainedFrom, lines, 10000)
		out.Truncated = out.Truncated || truncated
		trend := limitTrend(main)
		out.Limits.Trend = &trend
		if len(main) > 0 {
			last := main[len(main)-1]
			current := &LimitCurrent{
				Context: last.row.Input, Band: limitBand(last.row.Input, last.lines),
				NativeContextLimit: last.nativeContextLimit,
			}
			if last.lines != nil {
				current.Limit = &last.lines.Limit
			}
			out.Limits.Summary.Current = current
		}
	}
	state := s.State()
	out.State.Backfilling = state.Backfilling
	out.State.Error = state.Error
	out.State.CatalogError = state.CatalogError
	out.Limits.AgentsIncomplete = out.Limits.AgentsIncomplete || state.CatalogError != ""
	return out, nil
}
