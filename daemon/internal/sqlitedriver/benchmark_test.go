package sqlitedriver_test

import (
	"database/sql"
	"fmt"
	"path/filepath"
	"testing"
)

func setupBenchDB(b *testing.B, rows int) *sql.DB {
	b.Helper()
	path := filepath.Join(b.TempDir(), "bench.db")
	db, err := sql.Open("sqlite", "file:"+path+"?_pragma=busy_timeout(5000)&_pragma=synchronous(NORMAL)&_pragma=temp_store(MEMORY)&_pragma=cache_size(-16384)&_txlock=immediate")
	if err != nil {
		b.Fatal(err)
	}
	if _, err := db.Exec(`
		PRAGMA journal_mode=WAL;
		CREATE TABLE events (
			id INTEGER PRIMARY KEY,
			domain TEXT NOT NULL,
			at TEXT NOT NULL,
			latency INTEGER NOT NULL,
			bytes INTEGER NOT NULL
		);
		CREATE INDEX events_domain ON events(domain);
	`); err != nil {
		b.Fatal(err)
	}
	tx, err := db.Begin()
	if err != nil {
		b.Fatal(err)
	}
	stmt, err := tx.Prepare("INSERT INTO events(id, domain, at, latency, bytes) VALUES (?, ?, ?, ?, ?)")
	if err != nil {
		b.Fatal(err)
	}
	domains := []string{"API.GitHub.COM", "www.Google.COM", "cdn.Cloudflare.NET", "api.Anthropic.COM", "api.OpenAI.COM"}
	for i := 0; i < rows; i++ {
		if _, err := stmt.Exec(i+1, domains[i%len(domains)], "2026-12-09T03:46:01.123456789Z", int64((i%2000)+10), int64((i%8192)+64)); err != nil {
			b.Fatal(err)
		}
	}
	_ = stmt.Close()
	if err := tx.Commit(); err != nil {
		b.Fatal(err)
	}
	b.Cleanup(func() { _ = db.Close() })
	return db
}

func BenchmarkSQLiteScanAndAggregate50k(b *testing.B) {
	db := setupBenchDB(b, 50_000)
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		rows, err := db.Query("SELECT domain, count(*), sum(bytes), avg(latency) FROM events GROUP BY domain")
		if err != nil {
			b.Fatal(err)
		}
		for rows.Next() {
			var d string
			var cnt, sum int64
			var avg float64
			if err := rows.Scan(&d, &cnt, &sum, &avg); err != nil {
				b.Fatal(err)
			}
		}
		_ = rows.Close()
	}
}

func BenchmarkSQLiteHotUDFs50k(b *testing.B) {
	db := setupBenchDB(b, 50_000)
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		var cnt int64
		err := db.QueryRow(`
			SELECT count(*) FROM events
			WHERE pax_time_ns(at) > 0
			  AND column_uint_ge(latency, '1000') = 1
			  AND instr(column_lower(domain), 'api.') > 0
		`).Scan(&cnt)
		if err != nil {
			b.Fatal(err)
		}
		if cnt == 0 {
			b.Fatal("expected matches")
		}
	}
}

func BenchmarkSQLiteBatchInsert1k(b *testing.B) {
	path := filepath.Join(b.TempDir(), "insert.db")
	db, err := sql.Open("sqlite", "file:"+path+"?_pragma=busy_timeout(5000)&_pragma=synchronous(NORMAL)&_txlock=immediate")
	if err != nil {
		b.Fatal(err)
	}
	defer func() { _ = db.Close() }()
	if _, err := db.Exec("PRAGMA journal_mode=WAL; CREATE TABLE t(id INTEGER PRIMARY KEY, k TEXT, v INTEGER);"); err != nil {
		b.Fatal(err)
	}
	b.ResetTimer()
	seq := 0
	for i := 0; i < b.N; i++ {
		tx, err := db.Begin()
		if err != nil {
			b.Fatal(err)
		}
		stmt, err := tx.Prepare("INSERT INTO t(id, k, v) VALUES (?, ?, ?)")
		if err != nil {
			b.Fatal(err)
		}
		for j := 0; j < 1000; j++ {
			seq++
			if _, err := stmt.Exec(seq, fmt.Sprintf("key-%d", seq), j); err != nil {
				b.Fatal(err)
			}
		}
		_ = stmt.Close()
		if err := tx.Commit(); err != nil {
			b.Fatal(err)
		}
	}
}
