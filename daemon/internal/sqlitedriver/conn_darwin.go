//go:build darwin && cgo

package sqlitedriver

/*
#cgo LDFLAGS: -lsqlite3
#include "cgo_helpers_darwin.h"
#include <stdlib.h>
*/
import "C"

import (
	"context"
	"database/sql"
	"database/sql/driver"
	"errors"
	"fmt"
	"sync"
	"sync/atomic"
	"unsafe"
)

func init() {
	sql.Register("sqlite", &sysDriver{})
}

// BackendName identifies the active SQLite driver implementation.
func BackendName() string { return "libsqlite3" }

func registerScalarBackend(_ string, _ int, _ bool, _ ScalarFunc) {
	// Functions are registered per connection in Open() from snapshotScalars().
}

type sysDriver struct{}

func (d *sysDriver) Open(dsn string) (driver.Conn, error) {
	parsed, err := parseDSN(dsn)
	if err != nil {
		return nil, err
	}
	flags := C.int(C.SQLITE_OPEN_URI | C.SQLITE_OPEN_EXRESCODE)
	if parsed.readOnly {
		flags |= C.SQLITE_OPEN_READONLY
	} else {
		flags |= C.SQLITE_OPEN_READWRITE | C.SQLITE_OPEN_CREATE
	}

	cURI := C.CString(parsed.uri)
	defer C.free(unsafe.Pointer(cURI))

	var db *C.sqlite3
	rc := C.sqlite3_open_v2(cURI, &db, flags, nil)
	if rc != C.SQLITE_OK {
		err := makeSQLiteError(db, rc)
		if db != nil {
			C.sqlite3_close_v2(db)
		}
		return nil, err
	}
	C.sqlite3_extended_result_codes(db, 1)

	c := &sysConn{
		db:       db,
		txLock:   parsed.txLock,
		readOnly: parsed.readOnly,
	}
	if err := c.registerScalars(); err != nil {
		_ = c.Close()
		return nil, err
	}
	for _, pragma := range parsed.pragmas {
		if _, err := c.execSQL(context.Background(), pragma, nil); err != nil {
			_ = c.Close()
			return nil, fmt.Errorf("sqlitedriver: %s: %w", pragma, err)
		}
	}
	return c, nil
}

type sysConn struct {
	closeMu  sync.RWMutex
	closed   bool
	db       *C.sqlite3
	txLock   string
	readOnly bool
}

func (c *sysConn) registerScalars() error {
	specs := snapshotScalars()
	for i, sp := range specs {
		cName := C.CString(sp.name)
		det := C.int(0)
		if sp.deterministic {
			det = 1
		}
		fastKind := fastUDFKind(sp.name)
		rc := C.pax_sqlite3_register_func(c.db, cName, C.int(sp.nArgs), det, C.uintptr_t(i), C.int(fastKind))
		C.free(unsafe.Pointer(cName))
		if rc != C.SQLITE_OK {
			return c.lastError(rc)
		}
	}
	return nil
}

func fastUDFKind(name string) int {
	switch name {
	case "pax_time_ns":
		return C.PAX_UDF_TIME_NS
	case "column_lower":
		return C.PAX_UDF_COLUMN_LOWER
	case "column_uint_ge":
		return C.PAX_UDF_COLUMN_UINT_GE
	case "pax_traffic_contains":
		return C.PAX_UDF_TRAFFIC_CONTAINS
	default:
		return C.PAX_UDF_GO
	}
}

// interrupt safely interrupts an in-flight SQLite call under THREADSAFE=2 by
// holding closeMu.RLock so sqlite3_close_v2 cannot race with sqlite3_interrupt.
func (c *sysConn) interrupt() {
	c.closeMu.RLock()
	if !c.closed && c.db != nil {
		C.sqlite3_interrupt(c.db)
	}
	c.closeMu.RUnlock()
}

func (c *sysConn) watchContext(ctx context.Context) func() {
	if ctx == nil || ctx.Done() == nil {
		return func() {}
	}
	var stopped atomic.Bool
	done := make(chan struct{})
	exited := make(chan struct{})
	go func() {
		defer close(exited)
		select {
		case <-ctx.Done():
			if !stopped.Load() {
				c.interrupt()
			}
		case <-done:
		}
	}()
	return func() {
		stopped.Store(true)
		close(done)
		<-exited
	}
}

func (c *sysConn) Close() error {
	c.closeMu.Lock()
	if c.closed {
		c.closeMu.Unlock()
		return nil
	}
	c.closed = true
	db := c.db
	c.db = nil
	c.closeMu.Unlock()
	if db == nil {
		return nil
	}
	rc := C.sqlite3_close_v2(db)
	if rc != C.SQLITE_OK {
		return &Error{code: int(rc)}
	}
	return nil
}

func (c *sysConn) Ping(ctx context.Context) error {
	if ctx != nil && ctx.Err() != nil {
		return ctx.Err()
	}
	c.closeMu.RLock()
	bad := c.closed || c.db == nil
	c.closeMu.RUnlock()
	if bad {
		return driver.ErrBadConn
	}
	return nil
}

func (c *sysConn) Prepare(query string) (driver.Stmt, error) {
	return c.PrepareContext(context.Background(), query)
}

func (c *sysConn) PrepareContext(ctx context.Context, query string) (driver.Stmt, error) {
	if ctx != nil && ctx.Err() != nil {
		return nil, ctx.Err()
	}
	stmt, _, err := c.prepareOne(query)
	if err != nil {
		return nil, err
	}
	if stmt == nil {
		return &sysStmt{conn: c}, nil
	}
	return &sysStmt{conn: c, stmt: stmt}, nil
}

func (c *sysConn) Begin() (driver.Tx, error) {
	return c.BeginTx(context.Background(), driver.TxOptions{})
}

func (c *sysConn) BeginTx(ctx context.Context, opts driver.TxOptions) (driver.Tx, error) {
	if opts.Isolation != driver.IsolationLevel(sql.LevelDefault) &&
		opts.Isolation != driver.IsolationLevel(sql.LevelSerializable) {
		return nil, fmt.Errorf("sqlitedriver: unsupported isolation level %v", opts.Isolation)
	}
	beginSQL := "BEGIN"
	if opts.ReadOnly || c.readOnly {
		beginSQL = "BEGIN DEFERRED"
	} else {
		switch c.txLock {
		case "immediate":
			beginSQL = "BEGIN IMMEDIATE"
		case "exclusive":
			beginSQL = "BEGIN EXCLUSIVE"
		}
	}
	if _, err := c.execSQL(ctx, beginSQL, nil); err != nil {
		return nil, err
	}
	return &sysTx{conn: c}, nil
}

func (c *sysConn) ExecContext(ctx context.Context, query string, args []driver.NamedValue) (driver.Result, error) {
	return c.execSQL(ctx, query, args)
}

func (c *sysConn) QueryContext(ctx context.Context, query string, args []driver.NamedValue) (driver.Rows, error) {
	if ctx != nil && ctx.Err() != nil {
		return nil, ctx.Err()
	}
	stmt, _, err := c.prepareOne(query)
	if err != nil {
		return nil, err
	}
	if stmt == nil {
		return &sysRows{conn: c, done: true}, nil
	}
	if err := bindNamedValues(c, stmt, args); err != nil {
		C.sqlite3_finalize(stmt)
		return nil, err
	}
	return &sysRows{conn: c, stmt: stmt, owned: true, ctx: ctx, stopWatch: c.watchContext(ctx)}, nil
}

func (c *sysConn) CheckNamedValue(nv *driver.NamedValue) error {
	return driver.ErrSkip
}

func (c *sysConn) ResetSession(ctx context.Context) error {
	if ctx != nil && ctx.Err() != nil {
		return ctx.Err()
	}
	c.closeMu.RLock()
	bad := c.closed || c.db == nil
	c.closeMu.RUnlock()
	if bad {
		return driver.ErrBadConn
	}
	return nil
}

func (c *sysConn) lastError(rc C.int) error {
	return makeSQLiteError(c.db, rc)
}

func makeSQLiteError(db *C.sqlite3, rc C.int) error {
	var msg string
	if db != nil {
		if cm := C.sqlite3_errmsg(db); cm != nil {
			msg = C.GoString(cm)
		}
	}
	if msg == "" {
		if cm := C.sqlite3_errstr(rc); cm != nil {
			msg = C.GoString(cm)
		}
	}
	return &Error{code: int(rc), msg: msg}
}

var _ driver.Conn = (*sysConn)(nil)
var _ driver.ConnPrepareContext = (*sysConn)(nil)
var _ driver.ConnBeginTx = (*sysConn)(nil)
var _ driver.ExecerContext = (*sysConn)(nil)
var _ driver.QueryerContext = (*sysConn)(nil)
var _ driver.Pinger = (*sysConn)(nil)
var _ driver.NamedValueChecker = (*sysConn)(nil)
var _ driver.SessionResetter = (*sysConn)(nil)

func isInterruptErr(rc C.int, ctx context.Context) error {
	if ctx != nil && ctx.Err() != nil && (rc == C.SQLITE_INTERRUPT || errors.Is(ctx.Err(), context.Canceled) || errors.Is(ctx.Err(), context.DeadlineExceeded)) {
		return ctx.Err()
	}
	return nil
}
