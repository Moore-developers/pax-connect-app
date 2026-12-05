package aiusage

import (
	"context"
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
	snap, err := s.limitsCache.get(ctx, s.r, out.RetainedFrom)
	if err != nil {
		return out, ErrUnavailable
	}
	out.State.Revision = snap.revision
	out.State.Generation = snap.generation
	out.State.CatalogRevision = snap.catalogRevision
	out.State.CatalogReady = snap.catalogReady

	lines, baselineStart := snap.baselinesFor(out.RetainedFrom)
	// The upper bound is exclusive; include requests stamped in the current
	// millisecond, but never extend a completed caller-specified range.
	observed := min(to, now.UnixMilli()+1)
	var selected *SessionKey
	if len(keys) == 1 {
		selected = &keys[0]
	}
	if selected == nil {
		startIdx, endIdx := snap.rangeIndices(max(from, out.RetainedFrom), observed)
		cacheKey := allLimitsCacheKey{
			from:               from,
			to:                 to,
			startIdx:           startIdx,
			endIdx:             endIdx,
			retainedDay:        limitDayStart(out.RetainedFrom, time.Local).UnixMilli(),
			observedDay:        limitDayStart(observed, time.Local).UnixMilli(),
			retainedBeforeFrom: out.RetainedFrom <= from,
			baselineStart:      baselineStart,
		}
		if cached, partial, ok := snap.lookupAll(cacheKey); ok {
			out.Limits = cached
			out.Truncated = partial
			out.Limits.Summary.ObservedThrough = observed
			out.Limits.Summary.Comparison = computeLimitComparison(snap, lines, nil, from, to, observed, out.RetainedFrom, out.Limits.Summary.Days, partial, time.Local, comparison...)
		} else {
			facts, partial := snap.sliceFacts(max(from, out.RetainedFrom), observed, lines, 100000)
			active := snap.activeAgents(from, to)
			out.Limits = assembleLimits(facts, snap.graph, active, nil)
			out.Limits.Summary.ObservedThrough = observed
			out.Limits.Summary.Days = limitDays(facts, snap.graph, nil, from, to, observed, out.RetainedFrom, partial, time.Local)
			out.Truncated = partial
			snap.storeAll(cacheKey, out.Limits, partial)
			out.Limits.Summary.Comparison = computeLimitComparison(snap, lines, nil, from, to, observed, out.RetainedFrom, out.Limits.Summary.Days, partial, time.Local, comparison...)
		}
	} else {
		facts, partial := snap.sliceSessionFacts(*selected, max(from, out.RetainedFrom), observed, lines, 100000)
		active := snap.activeAgents(from, to)
		out.Limits = assembleLimits(facts, snap.graph, active, selected)
		summary := &out.Limits.Summary
		summary.ObservedThrough = observed
		summary.Days = limitDays(facts, snap.graph, selected, from, to, observed, out.RetainedFrom, partial, time.Local)
		summary.Comparison = computeLimitComparison(snap, lines, selected, from, to, observed, out.RetainedFrom, summary.Days, partial, time.Local, comparison...)
		out.Truncated = partial
		main, truncated := snap.trendFacts(*selected, out.RetainedFrom, lines, 10000)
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
