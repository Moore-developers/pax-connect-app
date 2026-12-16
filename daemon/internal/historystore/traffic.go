package historystore

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"path/filepath"
	"regexp"
	"time"
)

const (
	trafficFile    = "traffic.db"
	trafficVersion = 1
)

const trafficColumns = `bucket_ms INTEGER NOT NULL, dimension TEXT NOT NULL, object TEXT NOT NULL, route TEXT NOT NULL, direction TEXT NOT NULL,
 name TEXT NOT NULL DEFAULT '', source_kind TEXT NOT NULL DEFAULT '', route_name TEXT NOT NULL DEFAULT '',
 up_bytes INTEGER NOT NULL DEFAULT 0, down_bytes INTEGER NOT NULL DEFAULT 0,
 new_conns INTEGER NOT NULL DEFAULT 0, failures INTEGER NOT NULL DEFAULT 0,
 latency_ms INTEGER NOT NULL DEFAULT 0, latency_at_ms INTEGER NOT NULL DEFAULT 0, max_latency_ms INTEGER NOT NULL DEFAULT 0,
 latency_hist BLOB, rule_basis BLOB, search TEXT NOT NULL DEFAULT '',
 PRIMARY KEY(bucket_ms, dimension, object, route, direction)`

const trafficRollupColumns = `bucket_ms INTEGER NOT NULL, dimension TEXT NOT NULL, object TEXT NOT NULL, route TEXT NOT NULL, direction TEXT NOT NULL,
 name TEXT NOT NULL DEFAULT '', source_kind TEXT NOT NULL DEFAULT '', route_name TEXT NOT NULL DEFAULT '',
 up_bytes INTEGER NOT NULL DEFAULT 0, down_bytes INTEGER NOT NULL DEFAULT 0,
 new_conns INTEGER NOT NULL DEFAULT 0, failures INTEGER NOT NULL DEFAULT 0,
 latency_ms INTEGER NOT NULL DEFAULT 0, latency_at_ms INTEGER NOT NULL DEFAULT 0, max_latency_ms INTEGER NOT NULL DEFAULT 0,
 latency_hist BLOB, rule_basis BLOB, search TEXT NOT NULL DEFAULT '',
 last_bucket_ms INTEGER NOT NULL DEFAULT 0,
 PRIMARY KEY(bucket_ms, dimension, object, route, direction)`

const trafficDDL = `
CREATE TABLE traffic_5m(` + trafficColumns + `);
CREATE INDEX traffic_5m_object ON traffic_5m(dimension, object, bucket_ms);
CREATE INDEX traffic_5m_route_dim_bucket ON traffic_5m(route, dimension, bucket_ms);
CREATE TABLE recent_5s(` + trafficColumns + `);
CREATE TABLE coverage_5m(bucket_ms INTEGER PRIMARY KEY, bits BLOB NOT NULL);
CREATE TABLE flow_marks(
 flow_key TEXT PRIMARY KEY, started INTEGER NOT NULL DEFAULT 0, failed INTEGER NOT NULL DEFAULT 0,
 responded INTEGER NOT NULL DEFAULT 0, closed INTEGER NOT NULL DEFAULT 0, last_at_ms INTEGER NOT NULL);
CREATE INDEX flow_marks_last ON flow_marks(last_at_ms);
CREATE TABLE job_cursor(name TEXT PRIMARY KEY, session TEXT NOT NULL, seq INTEGER NOT NULL) WITHOUT ROWID;
`

// TrafficKey identifies one bucket row. BucketMs is the bucket start in Unix milliseconds
// (5 minutes for traffic_5m, 5 seconds for recent_5s).
type TrafficKey struct {
	BucketMs                            int64
	Dimension, Object, Route, Direction string
}

// TrafficRow is one aggregate row. LatencyHist and RuleBasis are opaque encodings owned by the caller.
type TrafficRow struct {
	TrafficKey
	Name, SourceKind, RouteName string
	UpBytes, DownBytes          int64
	NewConns, Failures          int64
	LatencyMs, LatencyAtMs      int64
	MaxLatencyMs                int64
	LatencyHist, RuleBasis      []byte
	Search                      string
	LastBucketMs                int64 // optional 5m sub-bucket timestamp for 1h/1d rollups
	LegacyGap                   bool  // read projection; never changes byte attribution
}

// Coverage is the 300-bit collection bitmap of one 5-minute bucket.
type Coverage struct {
	BucketMs int64
	Bits     []byte
}

// FlowMark records which one-shot counters a connection has already contributed.
// Closed marks expire shortly after LastAtMs; open ones after a day (see TrafficCutoffs).
type FlowMark struct {
	FlowKey                            string
	Started, Failed, Responded, Closed bool
	LastAtMs                           int64
}

// TrafficCutoffs gives per-table exclusive time bounds for Traffic.Prune; a zero time skips that table.
type TrafficCutoffs struct {
	// Aggregates bounds traffic_5m, traffic_1h, traffic_1d and coverage_5m by bucket.
	Aggregates time.Time
	// Aggregates1h optionally bounds traffic_1h separately (defaults to Aggregates when zero).
	Aggregates1h time.Time
	// Recent bounds recent_5s and recent_cuts by bucket.
	Recent time.Time
	// AppDomains bounds app_domain_5m by bucket.
	AppDomains time.Time
	// ClosedMarks and OpenMarks bound flow_marks by last_at for closed and never-closed flows.
	ClosedMarks, OpenMarks time.Time
}

// AppDomainKey identifies a per-route source-to-target byte bucket.
type AppDomainKey struct {
	BucketMs              int64
	Route, Source, Target string
}

// AppDomainRow holds the aggregated bytes for one route, source, and target pair.
type AppDomainRow struct {
	AppDomainKey
	TargetName         string
	UpBytes, DownBytes int64
}

// Traffic is the 30-day traffic database (traffic.db).
type Traffic struct{ *store }

// TrafficTx is the write transaction handed to Traffic.Update; it is valid only inside the callback.
// Cursor, flow marks and aggregate rows written in one callback commit atomically.
type TrafficTx struct {
	baseTx
	searchInsert *sql.Stmt
	stmts        map[string]*sql.Stmt
}

func (t *TrafficTx) prepare(ctx context.Context, key, query string) (*sql.Stmt, error) {
	if s := t.stmts[key]; s != nil {
		return s, nil
	}
	s, err := t.tx.PrepareContext(ctx, query)
	if err != nil {
		return nil, err
	}
	if t.stmts == nil {
		t.stmts = make(map[string]*sql.Stmt, 8)
	}
	t.stmts[key] = s
	return s, nil
}

// OpenTraffic opens or creates traffic.db under historyDir. A corrupt file is renamed aside and
// replaced (see Recovered); an unsupported schema version returns ErrSchemaVersion.
func OpenTraffic(ctx context.Context, historyDir string, owner uint32) (*Traffic, Recovered, error) {
	if err := prepareDirectory(historyDir, owner); err != nil {
		return nil, Recovered{}, err
	}
	s, recovered, err := openStore(ctx, filepath.Join(historyDir, trafficFile), owner, storeSpec{ddl: trafficDDL, version: trafficVersion, readers: readerConns})
	if err != nil {
		return nil, recovered, err
	}
	var auxVersion string
	_ = s.w.QueryRowContext(ctx, "SELECT value FROM meta WHERE key='traffic_aux_version'").Scan(&auxVersion)
	if auxVersion != "3" {
		if _, err = s.w.ExecContext(ctx, `CREATE INDEX IF NOT EXISTS traffic_5m_route_dim_bucket ON traffic_5m(route, dimension, bucket_ms);
CREATE TABLE IF NOT EXISTS recent_cuts(`+trafficColumns+`); CREATE INDEX IF NOT EXISTS recent_cuts_time ON recent_cuts(bucket_ms);
CREATE TABLE IF NOT EXISTS traffic_1h(`+trafficRollupColumns+`); CREATE INDEX IF NOT EXISTS traffic_1h_object ON traffic_1h(dimension, object, bucket_ms);
CREATE TABLE IF NOT EXISTS traffic_1d(`+trafficRollupColumns+`); CREATE INDEX IF NOT EXISTS traffic_1d_object ON traffic_1d(dimension, object, bucket_ms);
CREATE TABLE IF NOT EXISTS app_domain_5m(bucket_ms INTEGER NOT NULL, route TEXT NOT NULL, source_key TEXT NOT NULL, target_id TEXT NOT NULL, target_name TEXT NOT NULL DEFAULT '', up_bytes INTEGER NOT NULL DEFAULT 0, down_bytes INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(bucket_ms, route, source_key, target_id));
CREATE TABLE IF NOT EXISTS app_domain_cuts(bucket_ms INTEGER NOT NULL, route TEXT NOT NULL, source_key TEXT NOT NULL, target_id TEXT NOT NULL, target_name TEXT NOT NULL DEFAULT '', up_bytes INTEGER NOT NULL DEFAULT 0, down_bytes INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(bucket_ms, route, source_key, target_id));
CREATE INDEX IF NOT EXISTS app_domain_cuts_time ON app_domain_cuts(bucket_ms);`+trafficSearchDDL); err != nil {
			_ = s.Close()
			return nil, recovered, err
		}
		// Fresh databases (no pre-existing traffic_5m rows) are eligible for 1h rollups once written via the batch path.
		var has5m int
		if err = s.w.QueryRowContext(ctx, "SELECT EXISTS(SELECT 1 FROM traffic_5m LIMIT 1)").Scan(&has5m); err == nil && has5m == 0 {
			_, _ = s.w.ExecContext(ctx, "INSERT OR IGNORE INTO meta(key, value) VALUES('rollup_eligible', '1')")
		}
		_, _ = s.w.ExecContext(ctx, "INSERT OR REPLACE INTO meta(key, value) VALUES('traffic_aux_version', '3')")
	}
	pruneQuarantine(historyDir, regexp.MustCompile(`^traffic\.db$`))
	return &Traffic{s}, recovered, nil
}

// Update runs fn in one write transaction and commits it, or rolls back when fn fails.
func (t *Traffic) Update(ctx context.Context, fn func(*TrafficTx) error) error {
	return t.update(ctx, func(tx *sql.Tx) error {
		v := &TrafficTx{baseTx: baseTx{tx}}
		defer v.closeStatements()
		return fn(v)
	})
}

const trafficSelect = `SELECT name,source_kind,route_name,up_bytes,down_bytes,new_conns,failures,latency_ms,latency_at_ms,max_latency_ms,
latency_hist,rule_basis,search FROM %s WHERE bucket_ms=? AND dimension=? AND object=? AND route=? AND direction=?`

func (t *TrafficTx) getRow(ctx context.Context, table string, k TrafficKey) (TrafficRow, bool, error) {
	stmt, err := t.prepare(ctx, "get:"+table, fmt.Sprintf(trafficSelect, table))
	if err != nil {
		return TrafficRow{}, false, fmt.Errorf("historystore: get %s: %w", table, err)
	}
	row := TrafficRow{TrafficKey: k}
	err = stmt.QueryRowContext(ctx, k.BucketMs, k.Dimension, k.Object, k.Route, k.Direction).Scan(
		&row.Name, &row.SourceKind, &row.RouteName, &row.UpBytes, &row.DownBytes, &row.NewConns, &row.Failures,
		&row.LatencyMs, &row.LatencyAtMs, &row.MaxLatencyMs, &row.LatencyHist, &row.RuleBasis, &row.Search)
	if errors.Is(err, sql.ErrNoRows) {
		return TrafficRow{}, false, nil
	}
	if err != nil {
		return TrafficRow{}, false, fmt.Errorf("historystore: get %s: %w", table, err)
	}
	return row, true, nil
}

func (t *TrafficTx) putRow(ctx context.Context, table string, r TrafficRow) error {
	stmt, err := t.prepare(ctx, "put:"+table, fmt.Sprintf(`INSERT OR REPLACE INTO %s(bucket_ms,dimension,object,route,direction,name,source_kind,route_name,
up_bytes,down_bytes,new_conns,failures,latency_ms,latency_at_ms,max_latency_ms,latency_hist,rule_basis,search)
VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)`, table))
	if err != nil {
		return wrapPut(table, err)
	}
	_, err = stmt.ExecContext(ctx,
		r.BucketMs, r.Dimension, r.Object, r.Route, r.Direction, r.Name, r.SourceKind, r.RouteName, r.UpBytes, r.DownBytes,
		r.NewConns, r.Failures, r.LatencyMs, r.LatencyAtMs, r.MaxLatencyMs, r.LatencyHist, r.RuleBasis, r.Search)
	return wrapPut(table, err)
}

// Traffic5m reads one traffic_5m row inside the transaction, for read-modify-write merging.
func (t *TrafficTx) Traffic5m(ctx context.Context, k TrafficKey) (TrafficRow, bool, error) {
	return t.getRow(ctx, "traffic_5m", k)
}

// PutTraffic5m inserts or fully replaces a traffic_5m row.
func (t *TrafficTx) PutTraffic5m(ctx context.Context, r TrafficRow) error {
	return t.putRow(ctx, "traffic_5m", r)
}

// Traffic1h reads one traffic_1h rollup row inside the transaction.
func (t *TrafficTx) Traffic1h(ctx context.Context, k TrafficKey) (TrafficRow, bool, error) {
	return t.getRollupRow(ctx, "traffic_1h", k)
}

// PutTraffic1h inserts or fully replaces a traffic_1h rollup row.
func (t *TrafficTx) PutTraffic1h(ctx context.Context, r TrafficRow) error {
	return t.putRollupRow(ctx, "traffic_1h", r)
}

// Traffic1d reads one traffic_1d rollup row inside the transaction.
func (t *TrafficTx) Traffic1d(ctx context.Context, k TrafficKey) (TrafficRow, bool, error) {
	return t.getRollupRow(ctx, "traffic_1d", k)
}

// PutTraffic1d inserts or fully replaces a traffic_1d rollup row.
func (t *TrafficTx) PutTraffic1d(ctx context.Context, r TrafficRow) error {
	return t.putRollupRow(ctx, "traffic_1d", r)
}

const rollupTrafficSelect = `SELECT name,source_kind,route_name,up_bytes,down_bytes,new_conns,failures,latency_ms,latency_at_ms,max_latency_ms,
latency_hist,rule_basis,search,last_bucket_ms FROM %s WHERE bucket_ms=? AND dimension=? AND object=? AND route=? AND direction=?`

func (t *TrafficTx) getRollupRow(ctx context.Context, table string, k TrafficKey) (TrafficRow, bool, error) {
	stmt, err := t.prepare(ctx, "get:"+table, fmt.Sprintf(rollupTrafficSelect, table))
	if err != nil {
		return TrafficRow{}, false, fmt.Errorf("historystore: get %s: %w", table, err)
	}
	row := TrafficRow{TrafficKey: k}
	err = stmt.QueryRowContext(ctx, k.BucketMs, k.Dimension, k.Object, k.Route, k.Direction).Scan(
		&row.Name, &row.SourceKind, &row.RouteName, &row.UpBytes, &row.DownBytes, &row.NewConns, &row.Failures,
		&row.LatencyMs, &row.LatencyAtMs, &row.MaxLatencyMs, &row.LatencyHist, &row.RuleBasis, &row.Search, &row.LastBucketMs)
	if errors.Is(err, sql.ErrNoRows) {
		return TrafficRow{}, false, nil
	}
	if err != nil {
		return TrafficRow{}, false, fmt.Errorf("historystore: get %s: %w", table, err)
	}
	return row, true, nil
}

func (t *TrafficTx) putRollupRow(ctx context.Context, table string, r TrafficRow) error {
	stmt, err := t.prepare(ctx, "put:"+table, fmt.Sprintf(`INSERT OR REPLACE INTO %s(bucket_ms,dimension,object,route,direction,name,source_kind,route_name,
up_bytes,down_bytes,new_conns,failures,latency_ms,latency_at_ms,max_latency_ms,latency_hist,rule_basis,search,last_bucket_ms)
VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)`, table))
	if err != nil {
		return wrapPut(table, err)
	}
	_, err = stmt.ExecContext(ctx,
		r.BucketMs, r.Dimension, r.Object, r.Route, r.Direction, r.Name, r.SourceKind, r.RouteName, r.UpBytes, r.DownBytes,
		r.NewConns, r.Failures, r.LatencyMs, r.LatencyAtMs, r.MaxLatencyMs, r.LatencyHist, r.RuleBasis, r.Search, r.LastBucketMs)
	return wrapPut(table, err)
}

// Recent5s reads one recent_5s row inside the transaction.
func (t *TrafficTx) Recent5s(ctx context.Context, k TrafficKey) (TrafficRow, bool, error) {
	return t.getRow(ctx, "recent_5s", k)
}

// PutRecent5s inserts or fully replaces a recent_5s row.
func (t *TrafficTx) PutRecent5s(ctx context.Context, r TrafficRow) error {
	return t.putRow(ctx, "recent_5s", r)
}

// Coverage reads a bucket's coverage bitmap inside the transaction.
func (t *TrafficTx) Coverage(ctx context.Context, bucketMs int64) (Coverage, bool, error) {
	c := Coverage{BucketMs: bucketMs}
	err := t.tx.QueryRowContext(ctx, "SELECT bits FROM coverage_5m WHERE bucket_ms=?", bucketMs).Scan(&c.Bits)
	if errors.Is(err, sql.ErrNoRows) {
		return Coverage{}, false, nil
	}
	if err != nil {
		return Coverage{}, false, fmt.Errorf("historystore: get coverage: %w", err)
	}
	return c, true, nil
}

// PutCoverage inserts or replaces a bucket's coverage bitmap.
func (t *TrafficTx) PutCoverage(ctx context.Context, c Coverage) error {
	_, err := t.tx.ExecContext(ctx, "INSERT OR REPLACE INTO coverage_5m(bucket_ms,bits) VALUES(?,?)", c.BucketMs, c.Bits)
	return wrapPut("coverage", err)
}

// FlowMark reads a connection's counting mark inside the transaction.
func (t *TrafficTx) FlowMark(ctx context.Context, flowKey string) (FlowMark, bool, error) {
	m := FlowMark{FlowKey: flowKey}
	err := t.tx.QueryRowContext(ctx, "SELECT started,failed,responded,closed,last_at_ms FROM flow_marks WHERE flow_key=?", flowKey).
		Scan(&m.Started, &m.Failed, &m.Responded, &m.Closed, &m.LastAtMs)
	if errors.Is(err, sql.ErrNoRows) {
		return FlowMark{}, false, nil
	}
	if err != nil {
		return FlowMark{}, false, fmt.Errorf("historystore: get flow mark: %w", err)
	}
	return m, true, nil
}

// PutFlowMark inserts or replaces a connection's counting mark.
func (t *TrafficTx) PutFlowMark(ctx context.Context, m FlowMark) error {
	_, err := t.tx.ExecContext(ctx, "INSERT OR REPLACE INTO flow_marks(flow_key,started,failed,responded,closed,last_at_ms) VALUES(?,?,?,?,?,?)",
		m.FlowKey, m.Started, m.Failed, m.Responded, m.Closed, m.LastAtMs)
	return wrapPut("flow mark", err)
}

// FlowMarks returns every counting mark through the read pool. The table only holds
// active connections, so it stays small; the controller uses it to restore the pending delta.
func (t *Traffic) FlowMarks(ctx context.Context) ([]FlowMark, error) {
	rows, err := t.r.QueryContext(ctx, "SELECT flow_key,started,failed,responded,closed,last_at_ms FROM flow_marks")
	if err != nil {
		return nil, fmt.Errorf("historystore: flow marks: %w", err)
	}
	defer func() { _ = rows.Close() }()
	var out []FlowMark
	for rows.Next() {
		var m FlowMark
		if err = rows.Scan(&m.FlowKey, &m.Started, &m.Failed, &m.Responded, &m.Closed, &m.LastAtMs); err != nil {
			return nil, fmt.Errorf("historystore: flow marks: %w", err)
		}
		out = append(out, m)
	}
	if err = rows.Err(); err != nil {
		return nil, fmt.Errorf("historystore: flow marks: %w", err)
	}
	return out, nil
}

// Prune deletes rows older than the given cutoffs in one bounded transaction.
// Call it repeatedly while Pruned.More is true.
func (t *Traffic) Prune(ctx context.Context, cutoffs TrafficCutoffs, limits Limits) (Pruned, error) {
	var targets []pruneTarget
	add := func(at time.Time, table, column, where string) {
		if !at.IsZero() {
			targets = append(targets, pruneTarget{table: table, column: column, before: at.UnixMilli(), where: where})
		}
	}
	add(cutoffs.Aggregates, "search_evidence", "bucket_ms", "resolution=0")
	add(cutoffs.Recent, "search_evidence", "bucket_ms", "resolution=1")
	add(cutoffs.Aggregates, "traffic_5m", "bucket_ms", "")
	cutoff1h := cutoffs.Aggregates1h
	if cutoff1h.IsZero() {
		cutoff1h = cutoffs.Aggregates
	}
	add(cutoff1h, "traffic_1h", "bucket_ms", "")
	add(cutoffs.Aggregates, "traffic_1d", "bucket_ms", "")
	add(cutoffs.Aggregates, "coverage_5m", "bucket_ms", "")
	add(cutoffs.AppDomains, "app_domain_5m", "bucket_ms", "")
	add(cutoffs.Recent, "recent_5s", "bucket_ms", "")
	add(cutoffs.Recent, "recent_cuts", "bucket_ms", "")
	add(cutoffs.Recent, "app_domain_cuts", "bucket_ms", "")
	add(cutoffs.ClosedMarks, "flow_marks", "last_at_ms", "closed = 1")
	add(cutoffs.OpenMarks, "flow_marks", "last_at_ms", "closed = 0")
	return t.prune(ctx, targets, limits)
}

// AppDomain5m reads one app_domain_5m row inside the transaction.
func (t *TrafficTx) AppDomain5m(ctx context.Context, k AppDomainKey) (AppDomainRow, bool, error) {
	return getAppDomainRow(ctx, t.tx, "app_domain_5m", k)
}

// PutAppDomain5m inserts or replaces one app_domain_5m row.
func (t *TrafficTx) PutAppDomain5m(ctx context.Context, r AppDomainRow) error {
	return putAppDomainRow(ctx, t.tx, "app_domain_5m", r)
}

// AppDomainCut reads one app_domain_cuts row inside the transaction.
func (t *TrafficTx) AppDomainCut(ctx context.Context, k AppDomainKey) (AppDomainRow, bool, error) {
	return getAppDomainRow(ctx, t.tx, "app_domain_cuts", k)
}

// PutAppDomainCut inserts or replaces one app_domain_cuts row.
func (t *TrafficTx) PutAppDomainCut(ctx context.Context, r AppDomainRow) error {
	return putAppDomainRow(ctx, t.tx, "app_domain_cuts", r)
}

func getAppDomainRow(ctx context.Context, q queryer, table string, k AppDomainKey) (AppDomainRow, bool, error) {
	row := AppDomainRow{AppDomainKey: k}
	err := q.QueryRowContext(ctx, fmt.Sprintf("SELECT target_name,up_bytes,down_bytes FROM %s WHERE bucket_ms=? AND route=? AND source_key=? AND target_id=?", table),
		k.BucketMs, k.Route, k.Source, k.Target).Scan(&row.TargetName, &row.UpBytes, &row.DownBytes)
	if errors.Is(err, sql.ErrNoRows) {
		return AppDomainRow{}, false, nil
	}
	if err != nil {
		return AppDomainRow{}, false, fmt.Errorf("historystore: get %s: %w", table, err)
	}
	return row, true, nil
}

func putAppDomainRow(ctx context.Context, tx *sql.Tx, table string, r AppDomainRow) error {
	_, err := tx.ExecContext(ctx, fmt.Sprintf(`INSERT OR REPLACE INTO %s(bucket_ms,route,source_key,target_id,target_name,up_bytes,down_bytes) VALUES(?,?,?,?,?,?,?)`, table),
		r.BucketMs, r.Route, r.Source, r.Target, r.TargetName, r.UpBytes, r.DownBytes)
	return wrapPut(table, err)
}

// RecentCut reads an exact observation-time row for cutoff queries inside a 5-second bucket.
func (t *TrafficTx) RecentCut(ctx context.Context, k TrafficKey) (TrafficRow, bool, error) {
	return t.getRow(ctx, "recent_cuts", k)
}

// PutRecentCut stores a cutoff contribution, atomically with both aggregate resolutions.
func (t *TrafficTx) PutRecentCut(ctx context.Context, r TrafficRow) error {
	return t.putRow(ctx, "recent_cuts", r)
}
