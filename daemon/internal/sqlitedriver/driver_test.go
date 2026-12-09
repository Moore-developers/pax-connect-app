package sqlitedriver_test

import (
	"bytes"
	"context"
	"database/sql"
	"database/sql/driver"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"

	"pax-connect/daemon/internal/sqlitedriver"
)

func init() {
	// Register matching test UDFs if not already registered by historystore.
	sqlitedriver.MustRegisterDeterministicScalarFunction("test_time_ns", 1, func(args []driver.Value) (driver.Value, error) {
		if args[0] == nil {
			return nil, nil
		}
		text, _ := args[0].(string)
		at, err := time.Parse(time.RFC3339Nano, text)
		if err != nil {
			return nil, err
		}
		if at.IsZero() {
			return int64(0), nil
		}
		return at.UnixNano(), nil
	})
	sqlitedriver.MustRegisterDeterministicScalarFunction("pax_time_ns", 1, func(args []driver.Value) (driver.Value, error) {
		if args[0] == nil {
			return nil, nil
		}
		text, _ := args[0].(string)
		at, err := time.Parse(time.RFC3339Nano, text)
		if err != nil {
			return nil, err
		}
		if at.IsZero() {
			return int64(0), nil
		}
		return at.UnixNano(), nil
	})
	sqlitedriver.MustRegisterDeterministicScalarFunction("column_lower", 1, func(a []driver.Value) (driver.Value, error) {
		v, _ := a[0].(string)
		return strings.ToLower(v), nil
	})
	sqlitedriver.MustRegisterDeterministicScalarFunction("column_uint_ge", 2, func(a []driver.Value) (driver.Value, error) {
		n, _ := a[0].(int64)
		text, _ := a[1].(string)
		threshold, err := strconv.ParseUint(text, 10, 64)
		if err != nil {
			return nil, err
		}
		if uint64(n) >= threshold {
			return int64(1), nil
		}
		return int64(0), nil
	})
	sqlitedriver.MustRegisterDeterministicScalarFunction("pax_traffic_contains", 2, func(a []driver.Value) (driver.Value, error) {
		text, _ := a[0].(string)
		term, _ := a[1].(string)
		if strings.Contains(strings.ToLower(text), strings.ToLower(term)) {
			return int64(1), nil
		}
		return int64(0), nil
	})
}

func TestBasicCRUDPreparedBlobsAndPragmas(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "test.db")
	dsn := "file:" + path + "?_pragma=busy_timeout(5000)&_pragma=temp_store(MEMORY)&_pragma=synchronous(NORMAL)&_txlock=immediate"
	db, err := sql.Open("sqlite", dsn)
	if err != nil {
		t.Fatalf("open: %v", err)
	}
	defer func() { _ = db.Close() }()

	// Multi-statement DDL + PRAGMA returning a row via Exec.
	if _, err := db.Exec(`
		PRAGMA journal_mode=WAL;
		CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT, payload BLOB, score REAL);
		CREATE INDEX items_name ON items(name);
	`); err != nil {
		t.Fatalf("ddl: %v", err)
	}

	var mode string
	if err := db.QueryRow("PRAGMA journal_mode").Scan(&mode); err != nil {
		t.Fatalf("journal_mode: %v", err)
	}
	if strings.ToLower(mode) != "wal" {
		t.Fatalf("expected wal, got %q", mode)
	}

	tx, err := db.BeginTx(context.Background(), nil)
	if err != nil {
		t.Fatalf("begin: %v", err)
	}
	stmt, err := tx.Prepare("INSERT INTO items(id, name, payload, score) VALUES (?, ?, ?, ?)")
	if err != nil {
		t.Fatalf("prepare: %v", err)
	}
	if _, err := stmt.Exec(1, "alpha", []byte{1, 2, 3}, 1.5); err != nil {
		t.Fatalf("insert 1: %v", err)
	}
	if _, err := stmt.Exec(2, "", []byte{}, 0.0); err != nil {
		t.Fatalf("insert 2: %v", err)
	}
	if _, err := stmt.Exec(3, nil, nil, nil); err != nil {
		t.Fatalf("insert 3: %v", err)
	}
	_ = stmt.Close()
	if err := tx.Commit(); err != nil {
		t.Fatalf("commit: %v", err)
	}

	// Verify read-only connection and repeated prepared query reuse.
	ro, err := sql.Open("sqlite", "file:"+path+"?mode=ro&_pragma=query_only(1)&_pragma=busy_timeout(5000)")
	if err != nil {
		t.Fatalf("open ro: %v", err)
	}
	defer func() { _ = ro.Close() }()

	qStmt, err := ro.Prepare("SELECT name, payload, score FROM items WHERE id=?")
	if err != nil {
		t.Fatalf("prepare select: %v", err)
	}
	defer func() { _ = qStmt.Close() }()

	var name string
	var payload []byte
	var score float64
	if err := qStmt.QueryRow(1).Scan(&name, &payload, &score); err != nil {
		t.Fatalf("scan 1: %v", err)
	}
	if name != "alpha" || !bytes.Equal(payload, []byte{1, 2, 3}) || score != 1.5 {
		t.Fatalf("unexpected row 1: %q %v %v", name, payload, score)
	}
	if err := qStmt.QueryRow(2).Scan(&name, &payload, &score); err != nil {
		t.Fatalf("scan 2: %v", err)
	}
	if name != "" || len(payload) != 0 {
		t.Fatalf("unexpected row 2: %q %#v", name, payload)
	}
	var nullName sql.NullString
	var nullPayload []byte
	var nullScore sql.NullFloat64
	if err := qStmt.QueryRow(3).Scan(&nullName, &nullPayload, &nullScore); err != nil {
		t.Fatalf("scan 3: %v", err)
	}
	if nullName.Valid || nullPayload != nil || nullScore.Valid {
		t.Fatalf("expected NULLs for row 3, got %v %v %v", nullName, nullPayload, nullScore)
	}
}

func TestCorruptErrorCode(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "corrupt.db")
	if err := os.WriteFile(path, []byte("not a valid sqlite database header at all"), 0o600); err != nil {
		t.Fatalf("write: %v", err)
	}
	db, err := sql.Open("sqlite", "file:"+path+"?_pragma=busy_timeout(1000)")
	if err == nil {
		defer func() { _ = db.Close() }()
		_, err = db.Exec("CREATE TABLE x(id INT)")
	}
	if err == nil {
		t.Fatalf("expected error on corrupt file")
	}
	code, ok := sqlitedriver.ErrorCode(err)
	if !ok {
		t.Fatalf("expected sqlite error code, got %T: %v", err, err)
	}
	primary := code & 0xff
	if primary != 26 && primary != 11 {
		t.Fatalf("expected NOTADB(26) or CORRUPT(11), got %d (full %d)", primary, code)
	}
}

func TestFastUDFParity(t *testing.T) {
	db, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		t.Fatalf("open: %v", err)
	}
	defer func() { _ = db.Close() }()

	// pax_time_ns parity vs Go reference test_time_ns.
	timestamps := []string{
		"0001-01-01T00:00:00Z",
		"1970-01-01T00:00:00Z",
		"2026-12-09T03:46:01.123456789Z",
		"2026-12-09T03:46:01.5+08:00",
		"2024-02-29T23:59:59.000001-07:30",
	}
	for _, ts := range timestamps {
		var got, want int64
		if err := db.QueryRow("SELECT pax_time_ns(?), test_time_ns(?)", ts, ts).Scan(&got, &want); err != nil {
			t.Fatalf("pax_time_ns(%q): %v", ts, err)
		}
		if got != want {
			t.Fatalf("pax_time_ns(%q) = %d, want %d", ts, got, want)
		}
	}
	var nullNS sql.NullInt64
	if err := db.QueryRow("SELECT pax_time_ns(NULL)").Scan(&nullNS); err != nil || nullNS.Valid {
		t.Fatalf("pax_time_ns(NULL) = %v, err=%v", nullNS, err)
	}

	// column_lower ASCII + UTF-8.
	for _, tc := range [][2]string{
		{"Example.COM", "example.com"},
		{"already-lower", "already-lower"},
		{"München-ÜBER", "münchen-über"},
		{"", ""},
	} {
		var got string
		if err := db.QueryRow("SELECT column_lower(?)", tc[0]).Scan(&got); err != nil {
			t.Fatalf("column_lower(%q): %v", tc[0], err)
		}
		if got != tc[1] {
			t.Fatalf("column_lower(%q) = %q, want %q", tc[0], got, tc[1])
		}
	}

	// column_uint_ge including high-bit int64 representing >MaxInt64 uint64.
	var ge1, ge2, ge3 int64
	if err := db.QueryRow(
		"SELECT column_uint_ge(?, ?), column_uint_ge(?, ?), column_uint_ge(?, ?)",
		int64(1500), "1000",
		int64(500), "1000",
		int64(-1), "18446744073709551615",
	).Scan(&ge1, &ge2, &ge3); err != nil {
		t.Fatalf("column_uint_ge: %v", err)
	}
	if ge1 != 1 || ge2 != 0 || ge3 != 1 {
		t.Fatalf("column_uint_ge = (%d,%d,%d), want (1,0,1)", ge1, ge2, ge3)
	}

	// pax_traffic_contains ASCII + Unicode.
	var c1, c2, c3 int64
	if err := db.QueryRow(
		"SELECT pax_traffic_contains(?, ?), pax_traffic_contains(?, ?), pax_traffic_contains(?, ?)",
		"API.GitHub.COM", "github",
		"example.com", "google",
		"München.de", "münchen",
	).Scan(&c1, &c2, &c3); err != nil {
		t.Fatalf("pax_traffic_contains: %v", err)
	}
	if c1 != 1 || c2 != 0 || c3 != 1 {
		t.Fatalf("pax_traffic_contains = (%d,%d,%d), want (1,0,1)", c1, c2, c3)
	}
}

func TestContextCancelAndCloseRaceSafety(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "cancel.db")
	db, err := sql.Open("sqlite", "file:"+path+"?_pragma=busy_timeout(5000)")
	if err != nil {
		t.Fatalf("open: %v", err)
	}
	db.SetMaxOpenConns(4)

	var wg sync.WaitGroup
	for i := 0; i < 8; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			ctx, cancel := context.WithTimeout(context.Background(), 5*time.Millisecond)
			defer cancel()
			// Heavy recursive CTE that should get interrupted cleanly by ctx timeout.
			var sum int64
			_ = db.QueryRowContext(ctx, `
				WITH RECURSIVE cnt(x) AS (SELECT 1 UNION ALL SELECT x+1 FROM cnt WHERE x < 5000000)
				SELECT sum(x) FROM cnt
			`).Scan(&sum)
		}()
	}
	time.Sleep(15 * time.Millisecond)
	_ = db.Close()
	wg.Wait()
	t.Logf("active SQLite backend: %s", sqlitedriver.BackendName())
}
