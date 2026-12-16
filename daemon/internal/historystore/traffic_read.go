package historystore

import (
	"context"
	"database/sql"
	"fmt"
	"strconv"
	"time"
)

// TrafficRead is a WAL read transaction. Its first metadata read pins the database
// version before the controller copies its matching uncommitted memory tail.
type TrafficRead struct {
	tx               *sql.Tx
	legacyMetaLoaded bool
	legacyBefore     int64
}

// RouteDimensionRankRow is a SQL-aggregated (dimension, object, source_kind) summary for one route.
type RouteDimensionRankRow struct {
	Dimension  string
	Object     string
	SourceKind string
	Name       string
	UpBytes    int64
	DownBytes  int64
}

// BeginRead opens a query-only transaction and pins its WAL snapshot.
func (t *Traffic) BeginRead(ctx context.Context) (*TrafficRead, error) {
	tx, err := t.r.BeginTx(ctx, &sql.TxOptions{ReadOnly: true})
	if err != nil {
		return nil, err
	}
	var n int
	if err = tx.QueryRowContext(ctx, "SELECT count(*) FROM meta").Scan(&n); err != nil {
		_ = tx.Rollback()
		return nil, err
	}
	return &TrafficRead{tx: tx}, nil
}

// Close releases the read transaction and its WAL snapshot.
func (r *TrafficRead) Close() error { return r.tx.Rollback() }

// Meta reads metadata at this read's pinned version.
func (r *TrafficRead) Meta(ctx context.Context, key string) (string, bool, error) {
	return readMeta(ctx, r.tx, key)
}

// Rows streams aggregates in [from,until), with an optional dimension filter. recent
// selects tail cutoff rows; false selects the 5-minute history.
func (r *TrafficRead) Rows(ctx context.Context, recent bool, from, until time.Time, dimensions []string, fn func(TrafficRow) error) error {
	table := "traffic_5m"
	if recent {
		table = "recent_cuts"
	}
	return r.RowsForTable(ctx, table, from, until, dimensions, fn)
}

// RowsForTable streams aggregates from one of the rollup tables (traffic_5m, traffic_1h,
// traffic_1d, or recent_cuts) in [from,until).
func (r *TrafficRead) RowsForTable(ctx context.Context, table string, from, until time.Time, dimensions []string, fn func(TrafficRow) error) error {
	switch table {
	case "traffic_5m", "traffic_1h", "traffic_1d", "recent_cuts":
	default:
		return fmt.Errorf("historystore: invalid traffic table %q", table)
	}
	extraCol := ""
	if table == "traffic_1h" || table == "traffic_1d" {
		extraCol = ",last_bucket_ms"
	}
	query := `SELECT bucket_ms,dimension,object,route,direction,name,source_kind,route_name,up_bytes,down_bytes,new_conns,failures,
 latency_ms,latency_at_ms,max_latency_ms,latency_hist,rule_basis,search` + extraCol + ` FROM ` + table + ` WHERE bucket_ms>=? AND bucket_ms<?`
	args := []any{from.UnixMilli(), until.UnixMilli()}
	if len(dimensions) > 0 {
		query += " AND dimension IN ("
		for i, d := range dimensions {
			if i > 0 {
				query += ","
			}
			query += "?"
			args = append(args, d)
		}
		query += ")"
	}
	query += " ORDER BY bucket_ms,dimension,object,route,direction"
	if !r.legacyMetaLoaded {
		if imported, _, err := r.Meta(ctx, "legacy_route_imported"); err != nil {
			return err
		} else if imported == "1" {
			raw, _, err := r.Meta(ctx, "coverage_start_ms")
			if err != nil {
				return err
			}
			r.legacyBefore, _ = strconv.ParseInt(raw, 10, 64)
		}
		r.legacyMetaLoaded = true
	}
	legacyBefore := r.legacyBefore
	rows, err := r.tx.QueryContext(ctx, query, args...)
	if err != nil {
		return fmt.Errorf("historystore: traffic range: %w", err)
	}
	defer func() { _ = rows.Close() }()
	for rows.Next() {
		var v TrafficRow
		if extraCol != "" {
			err = rows.Scan(&v.BucketMs, &v.Dimension, &v.Object, &v.Route, &v.Direction, &v.Name, &v.SourceKind, &v.RouteName, &v.UpBytes, &v.DownBytes, &v.NewConns, &v.Failures, &v.LatencyMs, &v.LatencyAtMs, &v.MaxLatencyMs, &v.LatencyHist, &v.RuleBasis, &v.Search, &v.LastBucketMs)
		} else {
			err = rows.Scan(&v.BucketMs, &v.Dimension, &v.Object, &v.Route, &v.Direction, &v.Name, &v.SourceKind, &v.RouteName, &v.UpBytes, &v.DownBytes, &v.NewConns, &v.Failures, &v.LatencyMs, &v.LatencyAtMs, &v.MaxLatencyMs, &v.LatencyHist, &v.RuleBasis, &v.Search)
		}
		if err != nil {
			return err
		}
		v.LegacyGap = v.Dimension == "route" && (v.SourceKind == "legacy" || legacyBefore > 0 && v.BucketMs < legacyBefore)
		if err = fn(v); err != nil {
			return err
		}
	}
	return rows.Err()
}

// RouteDimensionRanks pushes route + dimension filtering and byte aggregation into SQLite,
// using traffic_5m_route_dim_bucket and skipping latency_hist/rule_basis/search BLOBs.
func (r *TrafficRead) RouteDimensionRanks(
	ctx context.Context, table, route string, from, until time.Time, dimensions []string,
	fn func(RouteDimensionRankRow) error,
) error {
	switch table {
	case "traffic_5m", "traffic_1h", "traffic_1d", "recent_cuts":
	default:
		return fmt.Errorf("historystore: invalid traffic table %q", table)
	}
	query := `SELECT dimension, object, source_kind, MAX(name), SUM(up_bytes), SUM(down_bytes) FROM ` + table + ` WHERE route=? AND bucket_ms>=? AND bucket_ms<? AND source_kind!='legacy'`
	args := []any{route, from.UnixMilli(), until.UnixMilli()}
	if len(dimensions) > 0 {
		query += " AND dimension IN ("
		for i, d := range dimensions {
			if i > 0 {
				query += ","
			}
			query += "?"
			args = append(args, d)
		}
		query += ")"
	}
	query += " GROUP BY dimension, object, source_kind"
	rows, err := r.tx.QueryContext(ctx, query, args...)
	if err != nil {
		return fmt.Errorf("historystore: route dimension ranks: %w", err)
	}
	defer func() { _ = rows.Close() }()
	for rows.Next() {
		var v RouteDimensionRankRow
		if err = rows.Scan(&v.Dimension, &v.Object, &v.SourceKind, &v.Name, &v.UpBytes, &v.DownBytes); err != nil {
			return err
		}
		if err = fn(v); err != nil {
			return err
		}
	}
	return rows.Err()
}

// Coverage streams the coverage bitmaps intersecting [from,until).
func (r *TrafficRead) Coverage(ctx context.Context, from, until time.Time, fn func(Coverage) error) error {
	rows, err := r.tx.QueryContext(ctx, "SELECT bucket_ms,bits FROM coverage_5m WHERE bucket_ms>=? AND bucket_ms<?", from.Truncate(5*time.Minute).UnixMilli(), until.UnixMilli())
	if err != nil {
		return err
	}
	defer func() { _ = rows.Close() }()
	for rows.Next() {
		var v Coverage
		if err = rows.Scan(&v.BucketMs, &v.Bits); err != nil {
			return err
		}
		if err = fn(v); err != nil {
			return err
		}
	}
	return rows.Err()
}

// AppDomainRows streams per-route source-to-target rows in [from, until).
func (r *TrafficRead) AppDomainRows(ctx context.Context, recent bool, from, until time.Time, route string, fn func(AppDomainRow) error) error {
	table := "app_domain_5m"
	if recent {
		table = "app_domain_cuts"
	}
	query := "SELECT bucket_ms,route,source_key,target_id,target_name,up_bytes,down_bytes FROM " + table + " WHERE bucket_ms>=? AND bucket_ms<? AND route=?"
	rows, err := r.tx.QueryContext(ctx, query, from.UnixMilli(), until.UnixMilli(), route)
	if err != nil {
		return fmt.Errorf("historystore: app_domain range: %w", err)
	}
	defer func() { _ = rows.Close() }()
	for rows.Next() {
		var v AppDomainRow
		if err = rows.Scan(&v.BucketMs, &v.Route, &v.Source, &v.Target, &v.TargetName, &v.UpBytes, &v.DownBytes); err != nil {
			return err
		}
		if err = fn(v); err != nil {
			return err
		}
	}
	return rows.Err()
}
