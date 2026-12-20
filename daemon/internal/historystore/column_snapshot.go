package historystore

import (
	"context"
	"database/sql"
	"errors"
	"net/url"
	"sync"
	"sync/atomic"
	"time"
)

const (
	columnSnapshotMaxRefs  = 8
	columnSnapshotIdleTTL  = 10 * time.Second
	columnSnapshotMaxTTL   = 30 * time.Second
	columnSnapshotMaxConns = 8
)

var errColumnCursor = errors.New("history_cursor_expired")

// ColumnQuery is one short, immutable read. Main is opened read-only; TEMP
// tables may hold a bounded query window. It must not escape WithRead.
type ColumnQuery interface {
	QueryContext(context.Context, string, ...any) (*sql.Rows, error)
	QueryRowContext(context.Context, string, ...any) *sql.Row
	ExecContext(context.Context, string, ...any) (sql.Result, error)
}

// columnSnapshots coordinates WAL MVCC read snapshots on logs.db without any
// global read/write lock, TEMP triggers, or shadow version tables.
type columnSnapshots struct {
	owner           *Columns
	readers         *sql.DB
	tables          []string
	refsMu          sync.Mutex
	refs            map[uint64]*ColumnSnapshot
	maxRefs         int
	next            atomic.Uint64
	revision        atomic.Uint64
	removalRevision atomic.Uint64
	removalMeta     atomic.Pointer[LogsMeta]
}

// ColumnSnapshot holds a pinned SQLite WAL read transaction (`BEGIN DEFERRED`)
// on a read-only connection, giving lock-free MVCC isolation across concurrent
// readers and writers.
type ColumnSnapshot struct {
	state    *columnSnapshots
	id       uint64
	revision uint64
	meta     LogsMeta
	created  time.Time
	lastNs   atomic.Int64
	valid    atomic.Bool

	connMu sync.Mutex
	conn   *sql.Conn
}

var columnSnapshotInit sync.Mutex

// Snapshot pins a WAL MVCC read transaction on logs.db without blocking writers
// or other readers. The caller releases it with Close.
func (c *Columns) Snapshot(ctx context.Context) (*ColumnSnapshot, error) {
	columnSnapshotInit.Lock()
	if c.snapshots == nil {
		s, err := newColumnSnapshots(ctx, c)
		if err != nil {
			columnSnapshotInit.Unlock()
			return nil, err
		}
		c.snapshots = s
	}
	s := c.snapshots
	columnSnapshotInit.Unlock()

	s.expire()
	s.evictTo(s.maxRefs - 1)

	conn, err := s.readers.Conn(ctx)
	if err != nil {
		return nil, err
	}
	if err = s.ensureViews(ctx, conn); err != nil {
		_ = conn.Close()
		return nil, err
	}
	if _, err = conn.ExecContext(ctx, "BEGIN DEFERRED"); err != nil {
		_ = conn.Close()
		return nil, err
	}
	// Execute a lightweight read immediately so SQLite pins the WAL read mark
	// at this exact instant before any subsequent writer commit.
	var probe int
	if err = conn.QueryRowContext(ctx, "SELECT 1 FROM sqlite_master LIMIT 1").Scan(&probe); err != nil && !errors.Is(err, sql.ErrNoRows) {
		_, _ = conn.ExecContext(context.WithoutCancel(ctx), "ROLLBACK")
		_ = conn.Close()
		return nil, err
	}
	rev := s.revision.Load()
	meta, err := readSnapshotMeta(ctx, conn)
	if err != nil {
		_, _ = conn.ExecContext(context.WithoutCancel(ctx), "ROLLBACK")
		_ = conn.Close()
		return nil, err
	}

	now := time.Now()
	v := &ColumnSnapshot{
		state:    s,
		id:       s.next.Add(1),
		revision: rev,
		meta:     meta,
		created:  now,
		conn:     conn,
	}
	v.lastNs.Store(now.UnixNano())
	v.valid.Store(true)

	var evicted []*ColumnSnapshot
	s.refsMu.Lock()
	s.refs[v.id] = v
	for len(s.refs) > s.maxRefs {
		var oldest *ColumnSnapshot
		for _, cand := range s.refs {
			if cand.id == v.id {
				continue
			}
			if oldest == nil || cand.created.Before(oldest.created) {
				oldest = cand
			}
		}
		if oldest == nil {
			break
		}
		delete(s.refs, oldest.id)
		evicted = append(evicted, oldest)
	}
	s.refsMu.Unlock()
	for _, old := range evicted {
		old.closeConn()
	}
	return v, nil
}

func readSnapshotMeta(ctx context.Context, conn *sql.Conn) (LogsMeta, error) {
	var hasMeta bool
	if err := conn.QueryRowContext(ctx, "SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE name='meta' AND type='table')").Scan(&hasMeta); err != nil {
		return LogsMeta{}, err
	}
	if hasMeta {
		return readLogsMeta(ctx, conn)
	}
	meta := LogsMeta{RetentionHours: 3}
	var seq sql.NullInt64
	if err := conn.QueryRowContext(ctx, "SELECT max(seq) FROM col_events").Scan(&seq); err != nil {
		return LogsMeta{}, err
	}
	meta.HeadSequence = uint64(seq.Int64)
	return meta, nil
}

// ensureViews installs trivial flattened TEMP views `snap_col_* -> main.col_*`
// once per pooled reader connection. SQLite flattens single-table views directly
// onto main tables with zero query-plan overhead.
func (s *columnSnapshots) ensureViews(ctx context.Context, conn *sql.Conn) error {
	var ready int
	err := conn.QueryRowContext(ctx, "SELECT 1 FROM temp.sqlite_master WHERE type='table' AND name='pax_mvcc_views'").Scan(&ready)
	if err == nil && ready == 1 {
		return nil
	}
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		return err
	}
	for _, name := range s.tables {
		if _, err = conn.ExecContext(ctx, "CREATE TEMP VIEW IF NOT EXISTS snap_"+name+" AS SELECT * FROM main."+name); err != nil {
			return err
		}
	}
	_, err = conn.ExecContext(ctx, "CREATE TEMP TABLE IF NOT EXISTS pax_mvcc_views(ok INTEGER)")
	return err
}

// Meta is the committed metadata at this read's pinned WAL snapshot.
func (s *ColumnSnapshot) Meta() LogsMeta { return s.meta }

// Valid reports whether this snapshot is still open and not evicted.
func (s *ColumnSnapshot) Valid() bool { return s != nil && s.valid.Load() }

// IsCurrent reports whether no newer writer transaction has committed since
// this snapshot was pinned.
func (s *ColumnSnapshot) IsCurrent() bool {
	if s == nil || s.state == nil || !s.valid.Load() {
		return false
	}
	return s.revision == s.state.revision.Load()
}

// Removed reports a committed fact deletion after this snapshot's revision.
func (s *ColumnSnapshot) Removed() bool {
	return s != nil && s.state != nil && s.state.removalRevision.Load() > s.revision
}

// ListValid retains only a proven safe suffix following time-prefix removal.
func (s *ColumnSnapshot) ListValid(fromMs int64) bool {
	if !s.Valid() {
		return false
	}
	if !s.Removed() {
		return true
	}
	m := s.state.removalMeta.Load()
	return m != nil && m.LogRemovalBeforeMs > 0 && fromMs >= m.LogRemovalBeforeMs && m.SummaryGeneration == s.meta.SummaryGeneration && m.JournalGeneration == s.meta.JournalGeneration
}

// Close releases the pinned WAL read transaction so WAL checkpoints can advance.
func (s *ColumnSnapshot) Close() error {
	if s == nil || s.state == nil {
		return nil
	}
	s.state.refsMu.Lock()
	delete(s.state.refs, s.id)
	s.state.refsMu.Unlock()
	s.closeConn()
	return nil
}

func (s *ColumnSnapshot) closeConn() {
	if !s.valid.Swap(false) {
		return
	}
	s.connMu.Lock()
	conn := s.conn
	s.conn = nil
	if conn != nil {
		_, _ = conn.ExecContext(context.Background(), "ROLLBACK")
		_ = conn.Close()
	}
	s.connMu.Unlock()
}

// WithRead executes fn against this snapshot's pinned WAL MVCC connection.
// Different snapshots execute concurrently without any global lock.
func (s *ColumnSnapshot) WithRead(ctx context.Context, fn func(ColumnQuery) error) error {
	if s == nil || !s.valid.Load() {
		return errColumnCursor
	}
	now := time.Now()
	last := time.Unix(0, s.lastNs.Load())
	if now.Sub(last) > columnSnapshotIdleTTL || now.Sub(s.created) > columnSnapshotMaxTTL {
		_ = s.Close()
		return errColumnCursor
	}
	s.connMu.Lock()
	defer s.connMu.Unlock()
	if !s.valid.Load() || s.conn == nil {
		return errColumnCursor
	}
	s.lastNs.Store(now.UnixNano())
	return fn(s.conn)
}

// snapshotUpdate runs the single column writer transaction directly under SQLite
// WAL without any global snapshot lock or TEMP trigger capture overhead.
func (c *Columns) snapshotUpdate(ctx context.Context, fn func(*ColumnsTx) error) error {
	var removed bool
	var newIdentities map[[32]byte]int64
	var beforeDelGen, beforeClearGen uint64
	var beforeCount int64
	checkCount := c.owner == nil

	err := c.update(ctx, func(tx *sql.Tx) error {
		if c.owner != nil {
			if m, e := readLogsMeta(ctx, tx); e == nil {
				beforeDelGen = m.LogDeletionGeneration
				beforeClearGen = m.ClearGeneration
			}
		} else if checkCount {
			var c1, c2 int64
			_ = tx.QueryRowContext(ctx, "SELECT count(*) FROM col_connections").Scan(&c1)
			_ = tx.QueryRowContext(ctx, "SELECT count(*) FROM col_events").Scan(&c2)
			beforeCount = c1 + c2
		}
		t := &ColumnsTx{tx: tx, owner: c, prepared: map[string]*sql.Stmt{}}
		defer t.closeStatements()
		if err := fn(t); err != nil {
			return err
		}
		removed = t.removed
		newIdentities = t.newIdentities
		if c.owner != nil && !removed {
			if m, e := readLogsMeta(ctx, tx); e == nil {
				if m.LogDeletionGeneration != beforeDelGen || m.ClearGeneration != beforeClearGen {
					removed = true
				}
			}
		} else if checkCount && !removed {
			var c1, c2 int64
			_ = tx.QueryRowContext(ctx, "SELECT count(*) FROM col_connections").Scan(&c1)
			_ = tx.QueryRowContext(ctx, "SELECT count(*) FROM col_events").Scan(&c2)
			if c1+c2 < beforeCount {
				removed = true
			}
		}
		return nil
	})
	if err != nil {
		return err
	}
	if removed {
		c.clearIdentityCache()
	} else if len(newIdentities) > 0 {
		c.mergeIdentityCache(newIdentities)
	}
	c.commitSerial.Add(1)
	columnSnapshotInit.Lock()
	s := c.snapshots
	columnSnapshotInit.Unlock()
	if s != nil {
		rev := s.revision.Add(1)
		if removed {
			if c.owner != nil {
				if meta, err := c.owner.SnapshotMeta(context.WithoutCancel(ctx)); err == nil {
					s.removalMeta.Store(&meta)
				} else {
					s.removalMeta.Store(nil)
				}
			}
			s.removalRevision.Store(rev)
		}
	}
	return nil
}

// ExpireIdleSnapshots closes snapshots that exceeded TTL or have been idle for
// at least minIdle (when minIdle > 0) so SQLite WAL checkpoints can truncate.
func (c *Columns) ExpireIdleSnapshots(minIdle time.Duration) {
	if c == nil {
		return
	}
	columnSnapshotInit.Lock()
	s := c.snapshots
	columnSnapshotInit.Unlock()
	if s == nil {
		return
	}
	now := time.Now()
	var expired []*ColumnSnapshot
	s.refsMu.Lock()
	for id, v := range s.refs {
		last := time.Unix(0, v.lastNs.Load())
		idle := now.Sub(last)
		if idle > columnSnapshotIdleTTL || now.Sub(v.created) > columnSnapshotMaxTTL || (minIdle > 0 && idle >= minIdle) {
			delete(s.refs, id)
			expired = append(expired, v)
		}
	}
	s.refsMu.Unlock()
	for _, v := range expired {
		v.closeConn()
	}
}

// evictTo closes the oldest snapshots until len(s.refs) <= limit.
// Called before s.readers.Conn(ctx) so the reader pool can never deadlock
// when active snapshots reach maxRefs.
func (s *columnSnapshots) evictTo(limit int) {
	if limit < 0 {
		limit = 0
	}
	var evicted []*ColumnSnapshot
	s.refsMu.Lock()
	for len(s.refs) > limit {
		var oldest *ColumnSnapshot
		for _, cand := range s.refs {
			if oldest == nil || cand.created.Before(oldest.created) {
				oldest = cand
			}
		}
		if oldest == nil {
			break
		}
		delete(s.refs, oldest.id)
		evicted = append(evicted, oldest)
	}
	s.refsMu.Unlock()
	for _, old := range evicted {
		old.closeConn()
	}
}

func (s *columnSnapshots) expire() {
	now := time.Now()
	var expired []*ColumnSnapshot
	s.refsMu.Lock()
	for id, v := range s.refs {
		last := time.Unix(0, v.lastNs.Load())
		if now.Sub(last) > columnSnapshotIdleTTL || now.Sub(v.created) > columnSnapshotMaxTTL {
			delete(s.refs, id)
			expired = append(expired, v)
		}
	}
	s.refsMu.Unlock()
	for _, v := range expired {
		v.closeConn()
	}
}

func newColumnSnapshots(ctx context.Context, c *Columns) (*columnSnapshots, error) {
	rows, err := c.r.QueryContext(ctx, "SELECT name FROM sqlite_master WHERE type='table' AND name LIKE 'col_%' AND name NOT IN ('col_meta','col_import','col_projection_progress') ORDER BY name")
	if err != nil {
		return nil, err
	}
	var names []string
	for rows.Next() {
		var n string
		if err = rows.Scan(&n); err != nil {
			break
		}
		names = append(names, n)
	}
	readErr := rows.Err()
	_ = rows.Close()
	if err != nil {
		return nil, err
	}
	if readErr != nil {
		return nil, readErr
	}
	q := url.Values{
		"mode":    {"ro"},
		"_pragma": {"busy_timeout(5000)", "cache_size(-2048)", "temp_store(MEMORY)", "mmap_size(134217728)"},
	}
	readers, err := sql.Open("sqlite", (&url.URL{Scheme: "file", Path: c.path, RawQuery: q.Encode()}).String())
	if err != nil {
		return nil, err
	}
	readers.SetMaxOpenConns(columnSnapshotMaxConns)
	readers.SetMaxIdleConns(readerMaxIdle)
	readers.SetConnMaxIdleTime(readerMaxIdleAge)
	return &columnSnapshots{
		owner:   c,
		readers: readers,
		tables:  names,
		refs:    make(map[uint64]*ColumnSnapshot),
		maxRefs: columnSnapshotMaxRefs,
	}, nil
}
