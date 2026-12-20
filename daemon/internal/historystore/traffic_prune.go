package historystore

import (
	"context"
	"time"
)

// Prune removes expired traffic aggregates and marks within limits.
// Call it repeatedly while Pruned.More is true.
func (t *Traffic) Prune(ctx context.Context, cutoffs TrafficCutoffs, limits Limits) (Pruned, error) {
	var targets []pruneTarget
	add := func(at time.Time, table, column, where, pkCols string) {
		if !at.IsZero() {
			targets = append(targets, pruneTarget{table: table, column: column, before: at.UnixMilli(), where: where, rowValueCols: pkCols})
		}
	}
	add(cutoffs.Aggregates, "search_evidence", "bucket_ms", "resolution=0", searchEvidencePKCols)
	add(cutoffs.Recent, "search_evidence", "bucket_ms", "resolution=1", searchEvidencePKCols)
	add(cutoffs.Aggregates, "traffic_5m", "bucket_ms", "", "")
	cutoff1h := cutoffs.Aggregates1h
	if cutoff1h.IsZero() {
		cutoff1h = cutoffs.Aggregates
	}
	add(cutoff1h, "traffic_1h", "bucket_ms", "", "")
	add(cutoffs.Aggregates, "traffic_1d", "bucket_ms", "", "")
	add(cutoffs.Aggregates, "coverage_5m", "bucket_ms", "", "")
	add(cutoffs.AppDomains, "app_domain_5m", "bucket_ms", "", "")
	add(cutoffs.Recent, "recent_5s", "bucket_ms", "", "")
	add(cutoffs.Recent, "recent_cuts", "bucket_ms", "", "")
	add(cutoffs.Recent, "app_domain_cuts", "bucket_ms", "", "")
	add(cutoffs.ClosedMarks, "flow_marks", "last_at_ms", "closed = 1", "")
	add(cutoffs.OpenMarks, "flow_marks", "last_at_ms", "closed = 0", "")
	return t.prune(ctx, targets, limits)
}
