package mcpserver

import (
	"context"
	"database/sql"
	"errors"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestDirectAIUsageWorksWithoutDaemon(t *testing.T) {
	dir := t.TempDir()
	dbPath := filepath.Join(dir, "ai_usage.db")
	seedMCPTestAIUsageDB(t, dbPath, 13)

	s, err := New(Options{Allow: "read", DataDir: dir})
	if err != nil {
		t.Fatalf("New: %v", err)
	}
	// Guarantee the gRPC backend is never dialed.
	s.open = func(context.Context) (*backend, error) {
		return nil, errors.New("daemon_should_not_be_dialed")
	}

	ctx := context.Background()
	out, ok := s.tryDirectAIUsage(ctx, map[string]any{
		"include_buckets": true,
		"granularity":     "day",
		"from":            "2026-12-15T00:00:00Z",
		"until":           "2026-12-17T00:00:00Z",
	})
	if !ok {
		t.Fatalf("expected direct SQLite path to succeed without daemon")
	}
	summary, _ := out["summary"].(map[string]any)
	buckets, _ := summary["buckets"].([]any)
	if len(buckets) != 1 {
		t.Fatalf("expected 1 summary bucket, got %d (%v)", len(buckets), summary)
	}
	rangeObj, _ := out["buckets"].(map[string]any)
	rangeBuckets, _ := rangeObj["buckets"].([]any)
	if len(rangeBuckets) != 1 {
		t.Fatalf("expected 1 day bucket, got %d", len(rangeBuckets))
	}

	// analysis != "" falls back to gRPC when no pax-ai-helper binary is present.
	if _, ok := s.tryDirectAIUsage(ctx, map[string]any{"analysis": "limits"}); ok {
		t.Fatalf("expected analysis=limits without helper binary to fall back to gRPC")
	}
}

func TestDirectAISessionsAndLogsWorkWithoutDaemon(t *testing.T) {
	dir := t.TempDir()
	dbPath := filepath.Join(dir, "ai_usage.db")
	seedMCPTestAIUsageDB(t, dbPath, 13)

	db, err := sql.Open("sqlite", dbPath)
	if err != nil {
		t.Fatal(err)
	}
	reqAt := time.Date(2026, 12, 16, 2, 30, 0, 0, time.UTC).UnixMilli()
	if _, err := db.Exec(`
		DROP TABLE requests;
		CREATE TABLE requests(
			cli TEXT NOT NULL, request_key TEXT NOT NULL, at INTEGER NOT NULL,
			session TEXT NOT NULL DEFAULT '', profile_id TEXT NOT NULL DEFAULT '',
			profile_name TEXT NOT NULL DEFAULT '', model TEXT NOT NULL DEFAULT '',
			streaming INTEGER NOT NULL DEFAULT 0, succeeded INTEGER NOT NULL DEFAULT 1,
			error TEXT NOT NULL DEFAULT '', input INTEGER NOT NULL DEFAULT 0,
			read INTEGER NOT NULL DEFAULT 0, write INTEGER NOT NULL DEFAULT 0,
			output INTEGER NOT NULL DEFAULT 0, input_price REAL, output_price REAL,
			multiplier REAL NOT NULL DEFAULT 1, tps REAL, elapsed REAL,
			cost INTEGER NOT NULL DEFAULT 0, c0 INTEGER NOT NULL DEFAULT 0,
			c1 INTEGER NOT NULL DEFAULT 0, c2 INTEGER NOT NULL DEFAULT 0,
			c3 INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(cli,request_key)
		);
		INSERT INTO requests(cli,request_key,at,session,profile_id,profile_name,model,succeeded,input,output,cost)
		VALUES('claude','r1',?,'sess-alpha-123456','p1','Work','claude-sonnet-4',1,1200,300,50000);
		CREATE TABLE session_catalog(
			cli TEXT NOT NULL, session TEXT NOT NULL, title TEXT NOT NULL,
			title_source TEXT NOT NULL, title_status TEXT NOT NULL,
			last_activity INTEGER NOT NULL, is_child INTEGER NOT NULL DEFAULT 0,
			project_name TEXT NOT NULL DEFAULT '', PRIMARY KEY(cli,session)
		);
		INSERT INTO session_catalog VALUES('claude','sess-alpha-123456','Secret prompt text','first_prompt','ready',?,0,'pax-connect');
		CREATE TABLE session_agents(cli TEXT NOT NULL, session TEXT NOT NULL, agent TEXT NOT NULL, parent TEXT NOT NULL DEFAULT '');
		CREATE TABLE session_catalog_status(cli TEXT PRIMARY KEY, error TEXT NOT NULL DEFAULT '');
	`, reqAt, reqAt); err != nil {
		t.Fatal(err)
	}
	_ = db.Close()

	s, err := New(Options{Allow: "read", DataDir: dir})
	if err != nil {
		t.Fatal(err)
	}
	s.open = func(context.Context) (*backend, error) {
		return nil, errors.New("daemon_should_not_be_dialed")
	}
	ctx := context.Background()

	sessOut, ok := s.tryDirectAISessions(ctx, map[string]any{
		"mode":  "sessions",
		"from":  "2026-12-15T00:00:00Z",
		"until": "2026-12-17T00:00:00Z",
	})
	if !ok {
		t.Fatalf("expected direct pax_ai_sessions(mode=sessions) to succeed")
	}
	items, _ := sessOut["items"].([]any)
	if len(items) != 1 {
		t.Fatalf("expected 1 session item, got %v", sessOut)
	}
	first, _ := items[0].(map[string]any)
	if first["title_redacted"] != true || first["title"] == "Secret prompt text" {
		t.Fatalf("expected prompt-derived title to be redacted: %v", first)
	}

	logsOut, ok := s.tryDirectAISessions(ctx, map[string]any{
		"mode":  "logs",
		"cli":   "claude",
		"from":  "2026-12-15T00:00:00Z",
		"until": "2026-12-17T00:00:00Z",
	})
	if !ok {
		t.Fatalf("expected direct pax_ai_sessions(mode=logs) to succeed")
	}
	reqs, _ := logsOut["requests"].([]any)
	if len(reqs) != 1 {
		t.Fatalf("expected 1 log request, got %v", logsOut)
	}
}

func TestDirectAIUsageSchemaMismatchFallsBack(t *testing.T) {
	dir := t.TempDir()
	dbPath := filepath.Join(dir, "ai_usage.db")
	seedMCPTestAIUsageDB(t, dbPath, 12)

	s, err := New(Options{Allow: "read", DataDir: dir})
	if err != nil {
		t.Fatalf("New: %v", err)
	}
	if _, ok := s.tryDirectAIUsage(context.Background(), map[string]any{}); ok {
		t.Fatalf("expected user_version=12 to fall back to gRPC")
	}
}

func TestDirectTrafficAndLogsWorkWithoutDaemon(t *testing.T) {
	dir := t.TempDir()
	histDir := filepath.Join(dir, "history")
	if err := os.MkdirAll(histDir, 0700); err != nil {
		t.Fatal(err)
	}
	now := time.Now()
	bucketMs := time.Date(now.Year(), now.Month(), now.Day(), now.Hour(), 0, 0, 0, now.Location()).UnixMilli()

	// Seed traffic.db
	tdb, err := sql.Open("sqlite", filepath.Join(histDir, "traffic.db"))
	if err != nil {
		t.Fatal(err)
	}
	if _, err := tdb.Exec(`
		PRAGMA journal_mode = WAL;
		CREATE TABLE traffic_5m(
			bucket_ms INTEGER NOT NULL, dimension TEXT NOT NULL, object TEXT NOT NULL,
			route TEXT NOT NULL, direction TEXT NOT NULL, name TEXT NOT NULL DEFAULT '',
			source_kind TEXT NOT NULL DEFAULT '', route_name TEXT NOT NULL DEFAULT '',
			up_bytes INTEGER NOT NULL DEFAULT 0, down_bytes INTEGER NOT NULL DEFAULT 0,
			new_conns INTEGER NOT NULL DEFAULT 0, failures INTEGER NOT NULL DEFAULT 0,
			PRIMARY KEY(bucket_ms, dimension, object, route, direction)
		);
	`); err != nil {
		t.Fatal(err)
	}
	if _, err := tdb.Exec(`INSERT INTO traffic_5m VALUES(?,'application','app:safari','r1','proxy','Safari','app','US',100,900,5,0)`, bucketMs); err != nil {
		t.Fatal(err)
	}
	_ = tdb.Close()

	// Seed logs.db
	ldb, err := sql.Open("sqlite", filepath.Join(histDir, "logs.db"))
	if err != nil {
		t.Fatal(err)
	}
	if _, err := ldb.Exec(`
		PRAGMA journal_mode = WAL;
		CREATE TABLE col_identities(id INTEGER PRIMARY KEY, application TEXT, domain TEXT, direction TEXT, route_name TEXT);
		CREATE TABLE col_events(seq INTEGER, event_id TEXT PRIMARY KEY, at_ns INTEGER, kind TEXT, title TEXT, level TEXT, result TEXT, identity_id INTEGER, upload INTEGER, download INTEGER);
		INSERT INTO col_identities VALUES(1,'Safari','apple.com','proxy','US');
	`); err != nil {
		t.Fatal(err)
	}
	if _, err := ldb.Exec(`INSERT INTO col_events VALUES(1,'ev-1',?,'connection','connected','info','ok',1,100,900)`, now.Add(-5*time.Minute).UnixNano()); err != nil {
		t.Fatal(err)
	}
	_ = ldb.Close()

	s, err := New(Options{Allow: "read", DataDir: dir})
	if err != nil {
		t.Fatal(err)
	}
	s.open = func(context.Context) (*backend, error) {
		return nil, errors.New("daemon_should_not_be_dialed")
	}

	ctx := context.Background()
	tout, ok := s.tryDirectTraffic(ctx, map[string]any{"dimension": "application", "window": "today", "limit": 10})
	if !ok {
		t.Fatalf("expected tryDirectTraffic to succeed without daemon")
	}
	if rows, _ := tout["rows"].([]any); len(rows) != 1 {
		t.Fatalf("expected 1 traffic row, got %v", tout)
	}

	lout, ok := s.tryDirectLogs(ctx, map[string]any{"limit": 10})
	if !ok {
		t.Fatalf("expected tryDirectLogs to succeed without daemon")
	}
	if events, _ := lout["events"].([]any); len(events) != 1 {
		t.Fatalf("expected 1 log event, got %v", lout)
	}
}

func TestDirectSQLiteReadsClosedWALWithoutSidecars(t *testing.T) {
	dir := t.TempDir()
	histDir := filepath.Join(dir, "history")
	if err := os.MkdirAll(histDir, 0700); err != nil {
		t.Fatal(err)
	}

	aiPath := filepath.Join(dir, "ai_usage.db")
	seedMCPTestAIUsageDB(t, aiPath, 13)

	now := time.Now()
	bucketMs := time.Date(now.Year(), now.Month(), now.Day(), now.Hour(), 0, 0, 0, now.Location()).UnixMilli()

	trafficPath := filepath.Join(histDir, "traffic.db")
	tdb, err := sql.Open("sqlite", trafficPath)
	if err != nil {
		t.Fatal(err)
	}
	tdb.SetMaxOpenConns(1)
	if _, err := tdb.Exec(`
		PRAGMA journal_mode = WAL;
		CREATE TABLE traffic_5m(
			bucket_ms INTEGER NOT NULL, dimension TEXT NOT NULL, object TEXT NOT NULL,
			route TEXT NOT NULL, direction TEXT NOT NULL, name TEXT NOT NULL DEFAULT '',
			source_kind TEXT NOT NULL DEFAULT '', route_name TEXT NOT NULL DEFAULT '',
			up_bytes INTEGER NOT NULL DEFAULT 0, down_bytes INTEGER NOT NULL DEFAULT 0,
			new_conns INTEGER NOT NULL DEFAULT 0, failures INTEGER NOT NULL DEFAULT 0,
			PRIMARY KEY(bucket_ms, dimension, object, route, direction)
		);
		INSERT INTO traffic_5m VALUES(?,'application','app:safari','r1','proxy','Safari','app','US',100,900,5,0);
	`, bucketMs); err != nil {
		_ = tdb.Close()
		t.Fatal(err)
	}
	// Ensure ai_usage.db is checkpointed cleanly before stripping sidecars.
	adb, err := sql.Open("sqlite", aiPath)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := adb.Exec("PRAGMA wal_checkpoint(TRUNCATE)"); err != nil {
		_ = adb.Close()
		t.Fatal(err)
	}
	if err := adb.Close(); err != nil {
		t.Fatal(err)
	}

	if _, err := tdb.Exec("PRAGMA wal_checkpoint(TRUNCATE)"); err != nil {
		_ = tdb.Close()
		t.Fatal(err)
	}
	if err := tdb.Close(); err != nil {
		t.Fatal(err)
	}

	logsPath := filepath.Join(histDir, "logs.db")
	ldb, err := sql.Open("sqlite", logsPath)
	if err != nil {
		t.Fatal(err)
	}
	ldb.SetMaxOpenConns(1)
	if _, err := ldb.Exec(`
		PRAGMA journal_mode = WAL;
		CREATE TABLE col_identities(id INTEGER PRIMARY KEY, application TEXT, domain TEXT, direction TEXT, route_name TEXT);
		CREATE TABLE col_events(seq INTEGER, event_id TEXT PRIMARY KEY, at_ns INTEGER, kind TEXT, title TEXT, level TEXT, result TEXT, identity_id INTEGER, upload INTEGER, download INTEGER);
		INSERT INTO col_identities VALUES(1,'Safari','apple.com','proxy','US');
		INSERT INTO col_events VALUES(1,'ev-1',?,'connection','connected','info','ok',1,100,900);
		PRAGMA wal_checkpoint(TRUNCATE);
	`, now.Add(-5*time.Minute).UnixNano()); err != nil {
		_ = ldb.Close()
		t.Fatal(err)
	}
	if err := ldb.Close(); err != nil {
		t.Fatal(err)
	}

	for _, p := range []string{aiPath, trafficPath, logsPath} {
		for _, suffix := range []string{"-wal", "-shm"} {
			_ = os.Remove(p + suffix)
			if _, err := os.Stat(p + suffix); !os.IsNotExist(err) {
				t.Fatalf("expected %s without %s sidecar, stat err=%v", p, suffix, err)
			}
		}
		// Verify header is genuinely WAL (writer=2, read=2 at bytes 18..19) and sidecars are absent.
		hdr, err := os.ReadFile(p)
		if err != nil || len(hdr) < 20 || hdr[18] != 2 || hdr[19] != 2 {
			t.Fatalf("%s is not in WAL mode (hdr[18:20]=%v err=%v)", p, hdr[18:20], err)
		}
	}

	s, err := New(Options{Allow: "read", DataDir: dir})
	if err != nil {
		t.Fatal(err)
	}
	s.open = func(context.Context) (*backend, error) {
		return nil, errors.New("daemon_should_not_be_dialed")
	}

	ctx := context.Background()
	if _, ok := s.tryDirectAIUsage(ctx, map[string]any{"include_buckets": false}); !ok {
		t.Fatalf("expected tryDirectAIUsage to read closed WAL DB without sidecars")
	}
	if _, ok := s.tryDirectTraffic(ctx, map[string]any{"dimension": "application", "window": "today", "limit": 10}); !ok {
		t.Fatalf("expected tryDirectTraffic to read closed WAL DB without sidecars")
	}
	if _, ok := s.tryDirectLogs(ctx, map[string]any{"limit": 10}); !ok {
		t.Fatalf("expected tryDirectLogs to read closed WAL DB without sidecars")
	}
	for _, p := range []string{aiPath, trafficPath, logsPath} {
		for _, suffix := range []string{"-wal", "-shm"} {
			if _, err := os.Stat(p + suffix); !os.IsNotExist(err) {
				t.Fatalf("direct read-only query created %s%s", p, suffix)
			}
		}
	}

	// Safety boundary: when a -wal sidecar exists without -shm in a read-only directory
	// (so normal mode=ro hits SQLITE_CANTOPEN), openDirectReadOnlySQLite must NOT fall back to immutable=1.
	roDir := filepath.Join(dir, "ro-wal")
	if err := os.MkdirAll(roDir, 0700); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.Chmod(roDir, 0700) })
	crashPath := filepath.Join(roDir, "ai_usage.db")
	seedMCPTestAIUsageDB(t, crashPath, 13)
	for _, suffix := range []string{"-wal", "-shm"} {
		_ = os.Remove(crashPath + suffix)
	}
	if err := os.WriteFile(crashPath+"-wal", []byte("uncheckpointed-wal-bytes"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.Chmod(roDir, 0500); err != nil {
		t.Fatal(err)
	}
	if db, _, ok := openDirectReadOnlySQLite(ctx, crashPath); ok {
		_ = db.Close()
		t.Fatalf("expected openDirectReadOnlySQLite to refuse immutable fallback when -wal exists without -shm")
	}
}

func BenchmarkDirectMCPAIUsageRealDemoDB(b *testing.B) {
	demoDir := filepath.Clean("../../../build/demo-data")
	if _, err := os.Stat(filepath.Join(demoDir, "ai_usage.db")); err != nil {
		b.Skip("build/demo-data/ai_usage.db not present")
	}
	s, err := New(Options{Allow: "read", DataDir: demoDir})
	if err != nil {
		b.Fatal(err)
	}
	ctx := context.Background()
	args := map[string]any{
		"include_buckets": true,
		"granularity":     "day",
		"from":            time.Now().AddDate(0, 0, -7).UTC().Format(time.RFC3339),
		"until":           time.Now().UTC().Format(time.RFC3339),
	}
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		if _, ok := s.tryDirectAIUsage(ctx, args); !ok {
			b.Fatal("expected direct read to succeed")
		}
	}
}

func seedMCPTestAIUsageDB(t *testing.T, dbPath string, userVersion int) {
	t.Helper()
	db, err := sql.Open("sqlite", dbPath)
	if err != nil {
		t.Fatalf("sql.Open: %v", err)
	}
	defer func() { _ = db.Close() }()
	hour1 := time.Date(2026, 12, 16, 1, 0, 0, 0, time.UTC).UnixMilli()
	hour2 := time.Date(2026, 12, 16, 2, 0, 0, 0, time.UTC).UnixMilli()
	reqAt := time.Date(2026, 12, 16, 2, 30, 0, 0, time.UTC).UnixMilli()
	ddl := `
		PRAGMA journal_mode = WAL;
		CREATE TABLE meta(key TEXT PRIMARY KEY, value INTEGER NOT NULL);
		INSERT INTO meta VALUES('revision', 9),('generation', 2),('catalog_revision', 4),('catalog_ready', 1);
		CREATE TABLE usage_hourly(
			hour INTEGER NOT NULL, cli TEXT NOT NULL, profile_id TEXT NOT NULL, model TEXT NOT NULL,
			profile_name TEXT NOT NULL, count INTEGER NOT NULL, success INTEGER NOT NULL,
			input INTEGER NOT NULL, read INTEGER NOT NULL, write INTEGER NOT NULL, output INTEGER NOT NULL,
			c0 INTEGER NOT NULL, c1 INTEGER NOT NULL, c2 INTEGER NOT NULL, c3 INTEGER NOT NULL,
			cost INTEGER NOT NULL, tps_sum REAL NOT NULL, elapsed_sum REAL NOT NULL,
			tps_count INTEGER NOT NULL, elapsed_count INTEGER NOT NULL,
			b0 INTEGER NOT NULL, b1 INTEGER NOT NULL, b2 INTEGER NOT NULL, b3 INTEGER NOT NULL,
			service_source TEXT NOT NULL DEFAULT '', unconfirmed_channel INTEGER NOT NULL DEFAULT 0,
			PRIMARY KEY(hour,cli,profile_id,model,service_source)
		);
		CREATE TABLE requests(cli TEXT NOT NULL, request_key TEXT NOT NULL, at INTEGER NOT NULL, PRIMARY KEY(cli,request_key));
	`
	if _, err := db.Exec(ddl); err != nil {
		t.Fatalf("ddl: %v", err)
	}
	if _, err := db.Exec(`INSERT INTO usage_hourly VALUES
		(?,'claude','p1','claude-sonnet-4','Work',4,4,4000,500,200,1000,100000,50000,50000,200000,400000,100,4,4,4,100000,50000,50000,200000,'',0),
		(?,'claude','p1','claude-sonnet-4','Work',2,2,2000,250,100,500,50000,25000,25000,100000,200000,50,2,2,2,50000,25000,25000,100000,'',0)`,
		hour1, hour2); err != nil {
		t.Fatalf("insert hourly: %v", err)
	}
	if _, err := db.Exec(`INSERT INTO requests VALUES('claude','r1',?)`, reqAt); err != nil {
		t.Fatalf("insert req: %v", err)
	}
	if _, err := db.Exec(`PRAGMA user_version = ` + string(rune('0'+userVersion/10)) + string(rune('0'+userVersion%10))); err != nil {
		t.Fatalf("user_version: %v", err)
	}
}
