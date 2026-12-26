package aiusage

import (
	"context"
	"database/sql"
	"errors"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"syscall"
	"time"

	_ "pax-connect/daemon/internal/sqlitedriver"
	"pax-connect/daemon/internal/storage"
)

// Store owns one writer, a small read pool and the bounded collector lifecycle.
type Store struct {
	w, r              *sql.DB
	options           Options
	mu                sync.Mutex
	scanMu            sync.Mutex
	state             State
	foreground        func() bool
	wake              chan struct{}
	changed           chan struct{}
	scanned           bool
	lastPrune         time.Time // guarded by scanMu
	stamps            map[string]stamp
	stampMu           sync.Mutex
	catalogStamp      uint64 // guarded by scanMu
	catalogStampValid bool   // guarded by scanMu
	dirtyMu           sync.Mutex
	dirtySessions     map[SessionKey]struct{}
	baselinesCache    *limitBaselinesCache
	cancel            context.CancelFunc
	done              chan struct{}
}

// schemaVersion is PRAGMA user_version. A database from before version 5 is never migrated
// by the daemon: it reports ErrRebuildCode until `make ai-usage-rebuild` runs.
// Versions 5–7 gain additive tables/indexes atomically; analysis enrichment uses its own cursor flag.
const schemaVersion = 13

const hourlySchema = `CREATE TABLE IF NOT EXISTS usage_hourly(hour INTEGER NOT NULL,cli TEXT NOT NULL,profile_id TEXT NOT NULL,model TEXT NOT NULL,profile_name TEXT NOT NULL,count INTEGER NOT NULL,success INTEGER NOT NULL,input INTEGER NOT NULL,read INTEGER NOT NULL,write INTEGER NOT NULL,output INTEGER NOT NULL,c0 INTEGER NOT NULL,c1 INTEGER NOT NULL,c2 INTEGER NOT NULL,c3 INTEGER NOT NULL,cost INTEGER NOT NULL,tps_sum REAL NOT NULL,elapsed_sum REAL NOT NULL,tps_count INTEGER NOT NULL,elapsed_count INTEGER NOT NULL,b0 INTEGER NOT NULL,b1 INTEGER NOT NULL,b2 INTEGER NOT NULL,b3 INTEGER NOT NULL,service_source TEXT NOT NULL DEFAULT '',unconfirmed_channel INTEGER NOT NULL DEFAULT 0,PRIMARY KEY(hour,cli,profile_id,model,service_source));
CREATE INDEX IF NOT EXISTS usage_hourly_cli_hour ON usage_hourly(cli,hour);`

const schema = `
CREATE TABLE IF NOT EXISTS requests(cli TEXT NOT NULL,request_key TEXT NOT NULL,at INTEGER NOT NULL,day TEXT NOT NULL,session TEXT NOT NULL,segment TEXT NOT NULL,profile_id TEXT NOT NULL,profile_name TEXT NOT NULL,model TEXT NOT NULL,streaming INTEGER NOT NULL,succeeded INTEGER NOT NULL,error TEXT NOT NULL,input INTEGER NOT NULL,read INTEGER NOT NULL,write INTEGER NOT NULL,output INTEGER NOT NULL,input_price REAL,output_price REAL,multiplier REAL NOT NULL,tps REAL,elapsed REAL,cost INTEGER NOT NULL,c0 INTEGER NOT NULL,c1 INTEGER NOT NULL,c2 INTEGER NOT NULL,c3 INTEGER NOT NULL,details TEXT NOT NULL DEFAULT '{}',PRIMARY KEY(cli,request_key));
CREATE INDEX IF NOT EXISTS requests_at ON requests(at);
CREATE INDEX IF NOT EXISTS requests_day ON requests(day);
CREATE INDEX IF NOT EXISTS requests_profile ON requests(profile_id,at);
CREATE INDEX IF NOT EXISTS requests_model ON requests(model,at);
CREATE INDEX IF NOT EXISTS requests_cli ON requests(cli,at);
CREATE INDEX IF NOT EXISTS requests_cli_session_at ON requests(cli,session,at);
CREATE INDEX IF NOT EXISTS requests_unpriced ON requests(cli,request_key) WHERE input_price IS NULL AND output_price IS NULL;
` + hourlySchema + `
CREATE TABLE IF NOT EXISTS request_keys(key_hash BLOB PRIMARY KEY,at INTEGER NOT NULL) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS request_keys_at ON request_keys(at);
CREATE TABLE IF NOT EXISTS cursors(path TEXT PRIMARY KEY,inode INTEGER NOT NULL,size INTEGER NOT NULL,mtime INTEGER NOT NULL,offset INTEGER NOT NULL,state BLOB NOT NULL);
CREATE TABLE IF NOT EXISTS meta(key TEXT PRIMARY KEY,value INTEGER NOT NULL);
INSERT OR IGNORE INTO meta VALUES('revision',0);
INSERT OR IGNORE INTO meta VALUES('generation',0);
CREATE TABLE IF NOT EXISTS reprice_overrides(id INTEGER PRIMARY KEY AUTOINCREMENT,created_at INTEGER NOT NULL,profile_id TEXT NOT NULL,model_id TEXT NOT NULL,from_ms INTEGER NOT NULL,to_ms INTEGER NOT NULL,all_range INTEGER NOT NULL,multiplier REAL NOT NULL,models TEXT NOT NULL DEFAULT '');
CREATE INDEX IF NOT EXISTS reprice_profile ON reprice_overrides(profile_id,id);
` + codexEvidenceSchema + `
` + analysisSchema + `
` + sessionCatalogSchema + `
` + sessionAgentSchema + `
PRAGMA user_version=13;`

// Open validates private storage and schema without starting background collection.
// An older schema opens in a rebuild-required state: nothing is read, written or migrated.
func Open(ctx context.Context, o Options) (*Store, error) {
	if o.Now == nil {
		o.Now = time.Now
	}
	if e := storage.PreparePrivateDirectory(o.Directory, o.Owner); e != nil {
		return nil, ErrUnavailable
	}
	path := filepath.Join(o.Directory, "ai_usage.db")
	for _, suffix := range []string{"", "-wal", "-shm", "-journal"} {
		st, e := os.Lstat(path + suffix)
		if errors.Is(e, os.ErrNotExist) {
			continue
		}
		if e != nil {
			return nil, ErrUnavailable
		}
		stat, ok := st.Sys().(*syscall.Stat_t)
		if !ok || stat.Uid != o.Owner || stat.Nlink != 1 || !st.Mode().IsRegular() || st.Mode().Perm() != 0600 {
			return nil, ErrUnavailable
		}
	}
	f, e := os.OpenFile(path, os.O_CREATE|os.O_RDWR|syscall.O_NOFOLLOW, 0600)
	if e != nil {
		return nil, ErrUnavailable
	}
	if os.Geteuid() == 0 && o.Owner != 0 {
		_ = f.Chown(int(o.Owner), -1)
		_ = f.Chmod(0600)
	}
	if e = f.Close(); e != nil {
		return nil, ErrUnavailable
	}
	fastTest := os.Getenv("PAX_FAST_TEST_DB") == "1"
	syncMode := "NORMAL"
	if fastTest {
		syncMode = "OFF"
	}
	wQuery := url.Values{}
	wQuery.Add("_pragma", "busy_timeout(5000)")
	wQuery.Add("_pragma", "synchronous("+syncMode+")")
	wQuery.Add("_pragma", "cache_size(-2048)")
	wQuery.Add("_pragma", "temp_store(MEMORY)")
	if !fastTest {
		wQuery.Add("_pragma", "mmap_size(67108864)")
	}
	wQuery.Set("_txlock", "immediate")
	u := url.URL{Scheme: "file", Path: path, RawQuery: wQuery.Encode()}
	w, e := sql.Open("sqlite", u.String())
	if e != nil {
		return nil, ErrUnavailable
	}
	w.SetMaxOpenConns(1)
	s := &Store{w: w, options: o, wake: make(chan struct{}, 1), changed: make(chan struct{}, 1), stamps: map[string]stamp{}, baselinesCache: newLimitBaselinesCache()}
	fail := func() (*Store, error) { _ = w.Close(); return nil, ErrUnavailable }
	var v int
	if e = w.QueryRowContext(ctx, "PRAGMA user_version").Scan(&v); e != nil || v < 0 || v > schemaVersion {
		return fail()
	}
	if v != 0 && v < 5 {
		_ = w.Close()
		s.w = nil
		s.state = State{Revision: 1, Error: ErrRebuildCode}
		return s, nil
	}
	var journalMode string
	if e = w.QueryRowContext(ctx, "PRAGMA journal_mode").Scan(&journalMode); e != nil {
		return fail()
	}
	if !strings.EqualFold(journalMode, "wal") {
		if _, e = w.ExecContext(ctx, "PRAGMA journal_mode=WAL"); e != nil {
			return fail()
		}
	}
	retained := o.Now().AddDate(0, 0, -93).UnixMilli()
	needsWriteTx := v != schemaVersion
	if !needsWriteTx {
		var hasBackfill bool
		hasBackfill, e = hasBackfillablePrices(ctx, w, retained)
		if e != nil {
			return fail()
		}
		needsWriteTx = hasBackfill
	}
	if needsWriteTx {
		tx, e := w.BeginTx(ctx, nil)
		if e != nil {
			return fail()
		}
		if v >= 5 && v < 12 {
			if e = migrateHourlySources(ctx, tx); e != nil {
				_ = tx.Rollback()
				return fail()
			}
		}
		if v != schemaVersion {
			if _, e = tx.ExecContext(ctx, schema); e != nil {
				_ = tx.Rollback()
				return fail()
			}
		}
		// Existing directory rows gain classification without touching the usage ledger.
		if v == 9 {
			if _, e = tx.ExecContext(ctx, `ALTER TABLE session_catalog ADD COLUMN is_child INTEGER NOT NULL DEFAULT 0; DELETE FROM session_catalog_files;`); e != nil {
				_ = tx.Rollback()
				return fail()
			}
		}
		if v >= 9 && v < 13 {
			hasCol, colErr := tableHasColumn(ctx, tx, "session_catalog", "project_name")
			if colErr != nil {
				_ = tx.Rollback()
				return fail()
			}
			if !hasCol {
				if _, e = tx.ExecContext(ctx, `ALTER TABLE session_catalog ADD COLUMN project_name TEXT NOT NULL DEFAULT ''; DELETE FROM session_catalog_files; UPDATE meta SET value=0 WHERE key='catalog_ready'; UPDATE meta SET value=value+1 WHERE key='catalog_revision';`); e != nil {
					_ = tx.Rollback()
					return fail()
				}
			}
		}
		if v >= 5 && v < 11 {
			if _, e = tx.ExecContext(ctx, `DELETE FROM session_catalog_files; UPDATE meta SET value=0 WHERE key='catalog_ready'; UPDATE meta SET value=value+1 WHERE key='catalog_revision';`); e != nil {
				_ = tx.Rollback()
				return fail()
			}
		}
		if v >= 5 && v < 7 {
			if e = seedCodexEvidence(ctx, tx); e != nil {
				_ = tx.Rollback()
				return fail()
			}
		}
		if e = backfillMissingPrices(ctx, tx, retained); e != nil {
			_ = tx.Rollback()
			return fail()
		}
		if e = tx.Commit(); e != nil {
			_ = tx.Rollback()
			return fail()
		}
	}

	rQuery := url.Values{}
	rQuery.Set("mode", "ro")
	rQuery.Add("_pragma", "query_only(1)")
	rQuery.Add("_pragma", "busy_timeout(5000)")
	rQuery.Add("_pragma", "cache_size(-2048)")
	rQuery.Add("_pragma", "temp_store(MEMORY)")
	if !fastTest {
		rQuery.Add("_pragma", "mmap_size(67108864)")
	}
	u.RawQuery = rQuery.Encode()
	s.r, e = sql.Open("sqlite", u.String())
	if e != nil {
		return fail()
	}
	s.r.SetMaxOpenConns(4)
	s.r.SetMaxIdleConns(1)
	s.r.SetConnMaxIdleTime(30 * time.Second)
	if e = s.r.QueryRowContext(ctx, "SELECT (SELECT value FROM meta WHERE key='revision'),(SELECT value FROM meta WHERE key='generation'),(SELECT value FROM meta WHERE key='catalog_revision'),(SELECT value FROM meta WHERE key='catalog_ready')").Scan(&s.state.Revision, &s.state.Generation, &s.state.CatalogRevision, &s.state.CatalogReady); e != nil {
		_ = s.r.Close()
		return fail()
	}
	return s, nil
}

func tableHasColumn(ctx context.Context, tx *sql.Tx, table, column string) (bool, error) {
	rows, err := tx.QueryContext(ctx, "PRAGMA table_info("+table+")")
	if err != nil {
		return false, err
	}
	defer func() { _ = rows.Close() }()
	for rows.Next() {
		var cid int
		var name, typ string
		var notNull, pk int
		var dflt sql.NullString
		if err = rows.Scan(&cid, &name, &typ, &notNull, &dflt, &pk); err != nil {
			return false, err
		}
		if name == column {
			return true, nil
		}
	}
	return false, rows.Err()
}

// RebuildRequired reports a database from an older schema, which only the rebuild
// program may replace.
func (s *Store) RebuildRequired() bool { return s.w == nil }

// State reads collection status. Reading never changes the collection cadence.
func (s *Store) State() State {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.state
}

// SetForeground installs the visibility probe: true while an AI usage page (or the
// dashboard) is on screen. Without one the collector stays on the background cadence.
func (s *Store) SetForeground(f func() bool) {
	s.mu.Lock()
	s.foreground = f
	s.mu.Unlock()
}

// Wake runs the next collection round now, e.g. when a usage page becomes visible.
func (s *Store) Wake() {
	select {
	case s.wake <- struct{}{}:
	default:
	}
}

// Changes signals (coalesced) that State differs from what an earlier State call returned.
func (s *Store) Changes() <-chan struct{} { return s.changed }

// mutate applies f to the state and signals Changes only when the state really changed.
func (s *Store) mutate(f func(*State)) {
	s.mu.Lock()
	before := s.state
	f(&s.state)
	changed := s.state != before
	s.mu.Unlock()
	if changed {
		select {
		case s.changed <- struct{}{}:
		default:
		}
	}
}

// Close cancels collection and waits within the caller's deadline before closing storage.
func (s *Store) Close(ctx context.Context) error {
	s.mu.Lock()
	cancel, done := s.cancel, s.done
	s.mu.Unlock()
	if cancel != nil {
		cancel()
		select {
		case <-done:
		case <-ctx.Done():
			return ctx.Err()
		}
	}
	s.scanMu.Lock()
	defer s.scanMu.Unlock()
	if s.RebuildRequired() {
		return nil
	}
	rErr := s.r.Close()
	_, _ = s.w.ExecContext(context.Background(), "PRAGMA wal_checkpoint(TRUNCATE)")
	return errors.Join(rErr, s.w.Close())
}

// ShrinkMemory asks SQLite to release unused page cache memory on writer and
// reader connections back to the allocator / OS.
func (s *Store) ShrinkMemory(ctx context.Context) {
	if s == nil || s.RebuildRequired() {
		return
	}
	if s.w != nil {
		_, _ = s.w.ExecContext(ctx, "PRAGMA shrink_memory")
	}
	if s.r != nil {
		_, _ = s.r.ExecContext(ctx, "PRAGMA shrink_memory")
	}
}

// CheckpointPassive best-effort checkpoints ai_usage.db-wal without blocking readers.
func (s *Store) CheckpointPassive(ctx context.Context) {
	if s == nil || s.RebuildRequired() || s.w == nil {
		return
	}
	_, _ = s.w.ExecContext(ctx, "PRAGMA wal_checkpoint(PASSIVE)")
}

// StorageLocation returns the private data directory and owner UID backing ai_usage.db.
func (s *Store) StorageLocation() (string, uint32) {
	if s == nil {
		return "", 0
	}
	return s.options.Directory, s.options.Owner
}

type cursor struct {
	Path                       string
	Inode, Size, Mtime, Offset int64
	State                      parseState
}

func (s *Store) cursor(ctx context.Context, path string) (cursor, error) {
	c := cursor{Path: path}
	var raw []byte
	e := s.r.QueryRowContext(ctx, "SELECT inode,size,mtime,offset,state FROM cursors WHERE path=?", path).Scan(&c.Inode, &c.Size, &c.Mtime, &c.Offset, &raw)
	if errors.Is(e, sql.ErrNoRows) {
		return c, nil
	}
	if e != nil {
		return c, ErrUnavailable
	}
	if e = decodeState(raw, &c.State); e != nil {
		return c, ErrUnavailable
	}
	return c, nil
}
