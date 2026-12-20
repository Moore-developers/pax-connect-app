package historystore

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"net/url"
	"os"
	"strconv"
	"strings"
	"time"

	"pax-connect/daemon/internal/sqlitedriver"
	"pax-connect/daemon/internal/storage"
)

const (
	busyTimeoutMs    = 5000
	readerConns      = 4
	readerMaxIdle    = 2
	readerMaxIdleAge = 30 * time.Second
	// sqliteCorrupt and sqliteNotADB are the primary result codes that mean the file itself is unusable.
	sqliteCorrupt = 11
	sqliteNotADB  = 26
)

var errIntegrity = errors.New("historystore: integrity check failed")

// storeSpec describes one database file: its tables and the reader pool size (0 = no pool).
type storeSpec struct {
	ddl     string
	version int
	readers int
}

// store is one SQLite file with a single writer connection and a read-only pool.
type store struct {
	path  string
	owner uint32
	w     *sql.DB
	r     *sql.DB
}

// prepareDirectory makes directory 0700 and owned by owner via the storage package.
func prepareDirectory(directory string, owner uint32) error {
	if err := storage.PreparePrivateDirectory(directory, owner); err != nil {
		return fmt.Errorf("historystore: directory: %w", err)
	}
	return nil
}

func dataSource(path string, readOnly bool) string {
	fastTest := os.Getenv("PAX_FAST_TEST_DB") == "1"
	query := url.Values{}
	query.Add("_pragma", "busy_timeout("+strconv.Itoa(busyTimeoutMs)+")")
	query.Add("_pragma", "temp_store(MEMORY)")
	if !fastTest {
		query.Add("_pragma", "mmap_size(134217728)")
	}
	if readOnly {
		query.Set("mode", "ro")
		query.Add("_pragma", "query_only(1)")
		// Bound the hot page working set per reader (2 MiB cap, M1 storage budget).
		query.Add("_pragma", "cache_size(-2048)")
	} else {
		// Cap writer page cache at 2 MiB and WAL truncation ceiling at 8 MiB; idle maintenance calls PRAGMA shrink_memory.
		query.Add("_pragma", "cache_size(-2048)")
		query.Add("_pragma", "journal_size_limit(8388608)")
		if fastTest {
			query.Add("_pragma", "synchronous(OFF)")
		} else {
			query.Add("_pragma", "synchronous(NORMAL)")
		}
		query.Set("_txlock", "immediate")
	}
	return (&url.URL{Scheme: "file", Path: path, RawQuery: query.Encode()}).String()
}

func isCorrupt(err error) bool {
	if errors.Is(err, errIntegrity) {
		return true
	}
	if code, ok := sqlitedriver.ErrorCode(err); ok {
		primary := code & 0xff
		return primary == sqliteCorrupt || primary == sqliteNotADB
	}
	return false
}

// openStore opens or creates path. A corrupt file is quarantined and replaced
// once (HS-R6); a schema version mismatch returns ErrSchemaVersion untouched.
func openStore(ctx context.Context, path string, owner uint32, spec storeSpec) (*store, Recovered, error) {
	var recovered Recovered
	for attempt := 0; ; attempt++ {
		s, err := tryOpen(ctx, path, owner, spec)
		if err == nil {
			return s, recovered, nil
		}
		if attempt > 0 || !isCorrupt(err) {
			return nil, recovered, err
		}
		target, qerr := quarantine(path, "corrupt")
		if qerr != nil {
			return nil, recovered, qerr
		}
		recovered = Recovered{Quarantined: target}
	}
}

func tryOpen(ctx context.Context, path string, owner uint32, spec storeSpec) (*store, error) {
	if err := guardFile(path, owner); err != nil {
		return nil, err
	}
	w, err := sql.Open("sqlite", dataSource(path, false))
	if err != nil {
		return nil, fmt.Errorf("historystore: open writer: %w", err)
	}
	w.SetMaxOpenConns(1)
	w.SetMaxIdleConns(1)
	s := &store{path: path, owner: owner, w: w}
	if err = s.initialize(ctx, spec); err != nil {
		_ = w.Close()
		return nil, err
	}
	ensureSidecarOwner(path, owner)
	if spec.readers > 0 {
		s.r, err = openReader(path, spec.readers)
		if err != nil {
			_ = w.Close()
			return nil, err
		}
	}
	return s, nil
}

// openReader opens a read-only pool on an existing database file.
func openReader(path string, conns int) (*sql.DB, error) {
	r, err := sql.Open("sqlite", dataSource(path, true))
	if err != nil {
		return nil, fmt.Errorf("historystore: open reader: %w", err)
	}
	r.SetMaxOpenConns(conns)
	r.SetMaxIdleConns(min(conns, readerMaxIdle))
	r.SetConnMaxIdleTime(readerMaxIdleAge)
	return r, nil
}

// initialize checks schema and fixes the persistent pragmas (auto_vacuum must
// precede table creation). Full B-tree quick_check is O(DB_size) and avoided on
// startup; header/root corruption still fails SQLite reads below and triggers quarantine.
func (s *store) initialize(ctx context.Context, spec storeSpec) error {
	var schemaVersion int
	if err := s.w.QueryRowContext(ctx, "PRAGMA schema_version").Scan(&schemaVersion); err != nil {
		return err
	}
	var autoVacuum int
	if err := s.w.QueryRowContext(ctx, "PRAGMA auto_vacuum").Scan(&autoVacuum); err != nil {
		return fmt.Errorf("historystore: auto_vacuum: %w", err)
	}
	if autoVacuum != 2 {
		if _, err := s.w.ExecContext(ctx, "PRAGMA auto_vacuum=INCREMENTAL"); err != nil {
			return fmt.Errorf("historystore: auto_vacuum: %w", err)
		}
	}
	var mode string
	if err := s.w.QueryRowContext(ctx, "PRAGMA journal_mode").Scan(&mode); err != nil {
		return fmt.Errorf("historystore: journal_mode: %w", err)
	}
	if !strings.EqualFold(mode, "wal") {
		if err := s.w.QueryRowContext(ctx, "PRAGMA journal_mode=WAL").Scan(&mode); err != nil || !strings.EqualFold(mode, "wal") {
			return fmt.Errorf("historystore: journal_mode %q: %w", mode, err)
		}
	}
	var tables int
	if err := s.w.QueryRowContext(ctx, "SELECT count(*) FROM sqlite_master WHERE type='table'").Scan(&tables); err != nil {
		return fmt.Errorf("historystore: schema: %w", err)
	}
	if tables > 0 {
		return checkVersion(ctx, s.w, spec.version)
	}
	tx, err := s.w.BeginTx(ctx, nil)
	if err != nil {
		return fmt.Errorf("historystore: schema: %w", err)
	}
	defer func() { _ = tx.Rollback() }()
	if err = tx.QueryRowContext(ctx, "SELECT count(*) FROM sqlite_master WHERE type='table'").Scan(&tables); err != nil {
		return fmt.Errorf("historystore: schema: %w", err)
	}
	if tables == 0 {
		if _, err = tx.ExecContext(ctx, "CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT NOT NULL) WITHOUT ROWID;"+spec.ddl); err != nil {
			return fmt.Errorf("historystore: schema: %w", err)
		}
		if _, err = tx.ExecContext(ctx, "INSERT INTO meta(key,value) VALUES('schema_version',?)", strconv.Itoa(spec.version)); err != nil {
			return fmt.Errorf("historystore: schema: %w", err)
		}
	} else if err = checkVersion(ctx, tx, spec.version); err != nil {
		return err
	}
	if err = tx.Commit(); err != nil {
		return fmt.Errorf("historystore: schema: %w", err)
	}
	return nil
}

// checkVersion returns ErrSchemaVersion unless meta.schema_version equals want.
func checkVersion(ctx context.Context, q queryer, want int) error {
	var value string
	err := q.QueryRowContext(ctx, "SELECT value FROM meta WHERE key='schema_version'").Scan(&value)
	if err != nil {
		if isCorrupt(err) {
			return err
		}
		return fmt.Errorf("%w: unreadable version", ErrSchemaVersion)
	}
	if value != strconv.Itoa(want) {
		return fmt.Errorf("%w: have %s want %d", ErrSchemaVersion, value, want)
	}
	return nil
}

func quickCheck(ctx context.Context, db *sql.DB) error {
	var result string
	if err := db.QueryRowContext(ctx, "PRAGMA quick_check(1)").Scan(&result); err != nil {
		return err
	}
	if result != "ok" {
		return errIntegrity
	}
	return nil
}

// update runs fn in one immediate write transaction on the writer connection.
// fn must not call other methods of the same store: it holds the only writer.
func (s *store) update(ctx context.Context, fn func(*sql.Tx) error) error {
	tx, err := s.w.BeginTx(ctx, nil)
	if err != nil {
		return fmt.Errorf("historystore: begin: %w", err)
	}
	defer func() { _ = tx.Rollback() }()
	if err = fn(tx); err != nil {
		return err
	}
	if err = tx.Commit(); err != nil {
		return fmt.Errorf("historystore: commit: %w", err)
	}
	ensureSidecarOwner(s.path, s.owner)
	return nil
}

// Reader returns the read-only pool (at most 4 connections). Callers must keep read transactions short.
func (s *store) Reader() *sql.DB { return s.r }

// ShrinkMemory asks SQLite to release unused page cache memory on writer and
// reader connections back to the allocator / OS.
func (s *store) ShrinkMemory(ctx context.Context) {
	if s == nil {
		return
	}
	if s.w != nil {
		_, _ = s.w.ExecContext(ctx, "PRAGMA shrink_memory")
	}
	if s.r != nil {
		_, _ = s.r.ExecContext(ctx, "PRAGMA shrink_memory")
	}
}

// WALBytes returns the current size in bytes of the database's -wal companion
// file, or 0 if absent or unreadable.
func (s *store) WALBytes() int64 {
	if s == nil || s.path == "" {
		return 0
	}
	info, err := os.Stat(s.path + "-wal")
	if err != nil {
		return 0
	}
	return info.Size()
}

// Close checkpoints the WAL best-effort and closes both pools.
func (s *store) Close() error {
	var errs []error
	if s.r != nil {
		errs = append(errs, s.r.Close())
	}
	_, _ = s.w.ExecContext(context.Background(), "PRAGMA wal_checkpoint(TRUNCATE)")
	errs = append(errs, s.w.Close())
	return errors.Join(errs...)
}
