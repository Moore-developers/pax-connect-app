package mcpserver

import (
	"context"
	"database/sql"
	"net/url"
	"os"
	"path/filepath"
	"time"

	"pax-connect/daemon/internal/sqlitedriver"
)

func (s *Server) directSQLiteAllowed() bool {
	if os.Getenv("PAX_DISABLE_DIRECT_SQLITE") == "1" {
		return false
	}
	if s.options.DataDir == "" && os.Getenv("PAX_DATA_DIR") == "" && s.options.SocketPath != "" {
		return false
	}
	return true
}

func (s *Server) resolveHistoryDBPath(filename string) string {
	var base string
	if s.options.DataDir != "" {
		base = s.options.DataDir
	} else if envDir := os.Getenv("PAX_DATA_DIR"); envDir != "" {
		base = envDir
	} else {
		home, err := os.UserHomeDir()
		if err != nil || home == "" {
			return ""
		}
		base = filepath.Join(home, "Library", "Application Support", "Pax Connect")
	}
	p := filepath.Join(base, "history", filename)
	if abs, err := filepath.Abs(p); err == nil {
		return abs
	}
	return p
}

func isDirectSQLiteCantOpen(err error) bool {
	code, ok := sqlitedriver.ErrorCode(err)
	return ok && (code&0xff) == 14
}

func isCleanClosedDirectSQLite(dbPath string) bool {
	info, err := os.Lstat(dbPath)
	if err != nil || !info.Mode().IsRegular() {
		return false
	}
	for _, suffix := range []string{"-wal", "-shm"} {
		if _, err := os.Lstat(dbPath + suffix); !os.IsNotExist(err) {
			return false
		}
	}
	return true
}

func openDirectReadOnlySQLite(ctx context.Context, dbPath string) (*sql.DB, int, bool) {
	if dbPath == "" {
		return nil, 0, false
	}
	if _, err := os.Stat(dbPath); err != nil {
		return nil, 0, false
	}
	openAndProbe := func(immutable bool) (*sql.DB, int, error) {
		q := url.Values{}
		q.Set("mode", "ro")
		if immutable {
			q.Set("immutable", "1")
		}
		q.Add("_pragma", "query_only(1)")
		q.Add("_pragma", "busy_timeout(500)")
		q.Add("_pragma", "cache_size(-2048)")
		q.Add("_pragma", "temp_store(MEMORY)")
		q.Add("_pragma", "mmap_size(67108864)")
		dsn := (&url.URL{Scheme: "file", Path: dbPath, RawQuery: q.Encode()}).String()
		db, err := sql.Open("sqlite", dsn)
		if err != nil {
			return nil, 0, err
		}
		db.SetMaxOpenConns(1)
		var version int
		if err := db.QueryRowContext(ctx, "PRAGMA user_version").Scan(&version); err != nil {
			_ = db.Close()
			return nil, 0, err
		}
		return db, version, nil
	}

	db, version, err := openAndProbe(false)
	if err == nil {
		return db, version, true
	}
	if !isDirectSQLiteCantOpen(err) || !isCleanClosedDirectSQLite(dbPath) {
		return nil, 0, false
	}
	db, version, err = openAndProbe(true)
	if err != nil {
		return nil, 0, false
	}
	return db, version, true
}

// tryDirectTraffic serves pax_traffic window summaries directly from history/traffic.db
// without dialing pax-connectd (Pax Connect 2.0 M2 Batch 4B).
func (s *Server) tryDirectTraffic(ctx context.Context, args map[string]any) (map[string]any, bool) {
	if !s.directSQLiteAllowed() {
		return nil, false
	}
	if stringArg(args, "row_id", "") != "" || stringArg(args, "search", "") != "" {
		return nil, false
	}
	dim := stringArg(args, "dimension", "application")
	if dim != "application" && dim != "domain" && dim != "route" {
		return nil, false
	}
	dir := stringArg(args, "direction", "all")
	if dir != "all" && dir != "proxy" && dir != "direct" {
		return nil, false
	}
	window := stringArg(args, "window", "today")
	now := time.Now()
	from, until, preferHourly, ok := directTrafficWindow(window, now)
	if !ok {
		return nil, false
	}
	limit := intArg(args, "limit", 20, 1, 50)

	db, _, ok := openDirectReadOnlySQLite(ctx, s.resolveHistoryDBPath("traffic.db"))
	if !ok {
		return nil, false
	}
	defer func() { _ = db.Close() }()

	table := "traffic_5m"
	if preferHourly {
		var exists int
		if err := db.QueryRowContext(ctx, "SELECT 1 FROM sqlite_master WHERE type='table' AND name='traffic_1h' LIMIT 1").Scan(&exists); err == nil {
			table = "traffic_1h"
		}
	}

	dirClause := ""
	queryArgs := []any{from.UnixMilli(), until.UnixMilli(), dim}
	if dir != "all" {
		dirClause = " AND direction = ?"
		queryArgs = append(queryArgs, dir)
	}
	queryArgs = append(queryArgs, limit)

	rows, err := db.QueryContext(ctx,
		`SELECT object, MAX(name), MAX(source_kind), MAX(direction),
		        COALESCE(SUM(up_bytes),0) AS u, COALESCE(SUM(down_bytes),0) AS d,
		        COALESCE(SUM(new_conns),0), COALESCE(SUM(failures),0)
		   FROM `+table+`
		  WHERE bucket_ms >= ? AND bucket_ms < ? AND dimension = ?`+dirClause+`
		  GROUP BY object
		  ORDER BY (u + d) DESC, object ASC
		  LIMIT ?`, queryArgs...)
	if err != nil {
		return nil, false
	}
	defer func() { _ = rows.Close() }()

	items := make([]any, 0, limit)
	var totalUp, totalDown, totalConns, totalFail int64
	for rows.Next() {
		var obj, name, kind, d string
		var up, down, conns, fails int64
		if err := rows.Scan(&obj, &name, &kind, &d, &up, &down, &conns, &fails); err != nil {
			return nil, false
		}
		if name == "" {
			name = obj
		}
		totalUp += up
		totalDown += down
		totalConns += conns
		totalFail += fails
		items = append(items, map[string]any{
			"id":          obj,
			"name":        name,
			"sourceKind":  kind,
			"direction":   d,
			"upload":      up,
			"download":    down,
			"connections": conns,
			"failures":    fails,
		})
	}
	if err := rows.Err(); err != nil {
		return nil, false
	}

	trimmed, truncated := trimSliceToBudget(items, limit, arrayByteBudget)
	out := map[string]any{
		"dimension": dim,
		"direction": dir,
		"window":    window,
		"from":      from.UTC().Format(time.RFC3339),
		"until":     until.UTC().Format(time.RFC3339),
		"totals": map[string]any{
			"upload":      totalUp,
			"download":    totalDown,
			"connections": totalConns,
			"failures":    totalFail,
		},
		"rows":      trimmed,
		"truncated": truncated,
		"source":    "direct_sqlite",
	}
	redact(out)
	return out, true
}

func directTrafficWindow(window string, now time.Time) (time.Time, time.Time, bool, bool) {
	loc := now.Location()
	midnight := time.Date(now.Year(), now.Month(), now.Day(), 0, 0, 0, 0, loc)
	switch window {
	case "today":
		return midnight, now, false, true
	case "yesterday":
		return midnight.AddDate(0, 0, -1), midnight, false, true
	case "week":
		return midnight.AddDate(0, 0, -6), now, true, true
	case "month":
		first := time.Date(now.Year(), now.Month(), 1, 0, 0, 0, 0, loc)
		return first, now, true, true
	default:
		return time.Time{}, time.Time{}, false, false
	}
}

// tryDirectLogs serves pax_logs recent event listings directly from history/logs.db
// without dialing pax-connectd (Pax Connect 2.0 M2 Batch 4B).
func (s *Server) tryDirectLogs(ctx context.Context, args map[string]any) (map[string]any, bool) {
	if !s.directSQLiteAllowed() {
		return nil, false
	}
	if stringArg(args, "record_id", "") != "" || stringArg(args, "event_id", "") != "" ||
		stringArg(args, "search", "") != "" || stringArg(args, "route_id", "") != "" ||
		stringArg(args, "level", "") != "" {
		return nil, false
	}
	quick := stringArg(args, "quick", "all")
	if quick != "all" {
		return nil, false
	}
	from, until, err := parseTimeRange(args, time.Hour, 24*time.Hour)
	if err != nil {
		return nil, false
	}
	limit := intArg(args, "limit", 25, 1, 50)

	db, _, ok := openDirectReadOnlySQLite(ctx, s.resolveHistoryDBPath("logs.db"))
	if !ok {
		return nil, false
	}
	defer func() { _ = db.Close() }()

	rows, err := db.QueryContext(ctx,
		`SELECT e.event_id, e.seq, e.at_ns, e.kind, e.title, e.level, e.result,
		        COALESCE(i.application,''), COALESCE(i.domain,''),
		        COALESCE(i.direction,''), COALESCE(i.route_name,''),
		        COALESCE(e.upload,0), COALESCE(e.download,0)
		   FROM col_events e
		   LEFT JOIN col_identities i ON i.id = e.identity_id
		  WHERE e.at_ns >= ? AND e.at_ns < ?
		  ORDER BY e.at_ns DESC, e.seq DESC
		  LIMIT ?`, from.UnixNano(), until.UnixNano(), limit)
	if err != nil {
		return nil, false
	}
	defer func() { _ = rows.Close() }()

	events := make([]any, 0, limit)
	for rows.Next() {
		var id, kind, title, level, result, app, dom, dir, routeName string
		var seq, atNs, up, down int64
		if err := rows.Scan(&id, &seq, &atNs, &kind, &title, &level, &result,
			&app, &dom, &dir, &routeName, &up, &down); err != nil {
			return nil, false
		}
		events = append(events, map[string]any{
			"eventId":     id,
			"sequence":    seq,
			"at":          time.Unix(0, atNs).UTC().Format(time.RFC3339Nano),
			"kind":        kind,
			"title":       title,
			"level":       level,
			"result":      result,
			"application": app,
			"domain":      dom,
			"direction":   dir,
			"routeName":   routeName,
			"upload":      up,
			"download":    down,
		})
	}
	if err := rows.Err(); err != nil {
		return nil, false
	}

	trimmed, truncated := trimSliceToBudget(events, limit, arrayByteBudget)
	out := map[string]any{
		"from":      from.UTC().Format(time.RFC3339),
		"until":     until.UTC().Format(time.RFC3339),
		"events":    trimmed,
		"truncated": truncated,
		"source":    "direct_sqlite",
	}
	redact(out)
	return out, true
}
