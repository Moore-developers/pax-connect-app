//go:build darwin && cgo

package sqlitedriver

/*
#include "cgo_helpers_darwin.h"
#include <stdlib.h>
*/
import "C"

import (
	"context"
	"database/sql/driver"
	"fmt"
	"io"
	"time"
	"unsafe"
)

func (c *sysConn) prepareOne(query string) (*C.sqlite3_stmt, string, error) {
	if c.db == nil {
		return nil, "", driver.ErrBadConn
	}
	cQuery := C.CString(query)
	defer C.free(unsafe.Pointer(cQuery))

	var stmt *C.sqlite3_stmt
	var tail *C.char
	rc := C.sqlite3_prepare_v2(c.db, cQuery, C.int(len(query)), &stmt, &tail)
	if rc != C.SQLITE_OK {
		return nil, "", c.lastError(rc)
	}
	var rest string
	if tail != nil {
		consumed := int(uintptr(unsafe.Pointer(tail)) - uintptr(unsafe.Pointer(cQuery)))
		if consumed >= 0 && consumed < len(query) {
			rest = query[consumed:]
		}
	}
	return stmt, rest, nil
}

func (c *sysConn) execSQL(ctx context.Context, query string, args []driver.NamedValue) (driver.Result, error) {
	if ctx != nil && ctx.Err() != nil {
		return nil, ctx.Err()
	}
	stopWatch := c.watchContext(ctx)
	defer stopWatch()

	rest := query
	argOffset := 0
	for len(rest) > 0 {
		stmt, next, err := c.prepareOne(rest)
		if err != nil {
			return nil, err
		}
		rest = next
		if stmt == nil {
			continue
		}
		nParams := int(C.sqlite3_bind_parameter_count(stmt))
		if nParams > 0 && len(args) > argOffset {
			end := argOffset + nParams
			if end > len(args) {
				end = len(args)
			}
			stmtArgs := make([]driver.NamedValue, end-argOffset)
			for i := range stmtArgs {
				stmtArgs[i] = args[argOffset+i]
				if stmtArgs[i].Name == "" {
					stmtArgs[i].Ordinal = i + 1
				}
			}
			argOffset = end
			if err := bindNamedValues(c, stmt, stmtArgs); err != nil {
				C.sqlite3_finalize(stmt)
				return nil, err
			}
		}
		err = stepToDone(c, stmt, ctx)
		C.sqlite3_finalize(stmt)
		if err != nil {
			return nil, err
		}
	}
	return sysResult{
		lastID:  int64(C.sqlite3_last_insert_rowid(c.db)),
		changes: int64(C.sqlite3_changes(c.db)),
	}, nil
}

func stepToDone(c *sysConn, stmt *C.sqlite3_stmt, ctx context.Context) error {
	for {
		rc := C.sqlite3_step(stmt)
		switch rc {
		case C.SQLITE_DONE:
			return nil
		case C.SQLITE_ROW:
			continue
		default:
			if err := isInterruptErr(rc, ctx); err != nil {
				return err
			}
			return c.lastError(rc)
		}
	}
}

func bindNamedValues(c *sysConn, stmt *C.sqlite3_stmt, args []driver.NamedValue) error {
	for _, arg := range args {
		pos := C.int(arg.Ordinal)
		if arg.Name != "" {
			idx := findParamIndex(stmt, arg.Name)
			if idx == 0 {
				return fmt.Errorf("sqlitedriver: unknown named parameter %q", arg.Name)
			}
			pos = idx
		}
		if err := bindOne(c, stmt, pos, arg.Value); err != nil {
			return err
		}
	}
	return nil
}

func findParamIndex(stmt *C.sqlite3_stmt, name string) C.int {
	for _, prefix := range []string{":", "@", "$", ""} {
		cn := C.CString(prefix + name)
		idx := C.sqlite3_bind_parameter_index(stmt, cn)
		C.free(unsafe.Pointer(cn))
		if idx > 0 {
			return idx
		}
	}
	return 0
}

func bindOne(c *sysConn, stmt *C.sqlite3_stmt, pos C.int, val any) error {
	var rc C.int
	switch v := val.(type) {
	case nil:
		rc = C.sqlite3_bind_null(stmt, pos)
	case int64:
		rc = C.sqlite3_bind_int64(stmt, pos, C.sqlite3_int64(v))
	case float64:
		rc = C.sqlite3_bind_double(stmt, pos, C.double(v))
	case bool:
		if v {
			rc = C.sqlite3_bind_int64(stmt, pos, 1)
		} else {
			rc = C.sqlite3_bind_int64(stmt, pos, 0)
		}
	case string:
		if len(v) == 0 {
			rc = C.pax_sqlite3_bind_text(stmt, pos, nil, 0)
		} else {
			cs := C.CString(v)
			rc = C.pax_sqlite3_bind_text(stmt, pos, cs, C.int(len(v)))
			C.free(unsafe.Pointer(cs))
		}
	case []byte:
		if v == nil {
			rc = C.sqlite3_bind_null(stmt, pos)
		} else if len(v) == 0 {
			rc = C.pax_sqlite3_bind_blob(stmt, pos, nil, 0)
		} else {
			rc = C.pax_sqlite3_bind_blob(stmt, pos, unsafe.Pointer(&v[0]), C.int(len(v)))
		}
	case time.Time:
		s := v.UTC().Format(time.RFC3339Nano)
		cs := C.CString(s)
		rc = C.pax_sqlite3_bind_text(stmt, pos, cs, C.int(len(s)))
		C.free(unsafe.Pointer(cs))
	default:
		return fmt.Errorf("sqlitedriver: unsupported parameter type %T", val)
	}
	if rc != C.SQLITE_OK {
		return c.lastError(rc)
	}
	return nil
}

type sysResult struct {
	lastID  int64
	changes int64
}

func (r sysResult) LastInsertId() (int64, error) { return r.lastID, nil }
func (r sysResult) RowsAffected() (int64, error) { return r.changes, nil }

type sysTx struct {
	conn *sysConn
}

func (t *sysTx) Commit() error {
	_, err := t.conn.execSQL(context.Background(), "COMMIT", nil)
	return err
}

func (t *sysTx) Rollback() error {
	if t.conn.db != nil && C.sqlite3_get_autocommit(t.conn.db) != 0 {
		return nil
	}
	_, err := t.conn.execSQL(context.Background(), "ROLLBACK", nil)
	return err
}

type sysStmt struct {
	conn *sysConn
	stmt *C.sqlite3_stmt
}

func (s *sysStmt) Close() error {
	if s.stmt == nil {
		return nil
	}
	rc := C.sqlite3_finalize(s.stmt)
	s.stmt = nil
	if rc != C.SQLITE_OK {
		return s.conn.lastError(rc)
	}
	return nil
}

func (s *sysStmt) NumInput() int {
	if s.stmt == nil {
		return 0
	}
	return int(C.sqlite3_bind_parameter_count(s.stmt))
}

func (s *sysStmt) Exec(args []driver.Value) (driver.Result, error) {
	return s.ExecContext(context.Background(), toNamedValues(args))
}

func (s *sysStmt) ExecContext(ctx context.Context, args []driver.NamedValue) (driver.Result, error) {
	if ctx != nil && ctx.Err() != nil {
		return nil, ctx.Err()
	}
	if s.stmt == nil {
		return sysResult{}, nil
	}
	stopWatch := s.conn.watchContext(ctx)
	defer stopWatch()

	C.sqlite3_reset(s.stmt)
	C.sqlite3_clear_bindings(s.stmt)
	if err := bindNamedValues(s.conn, s.stmt, args); err != nil {
		return nil, err
	}
	err := stepToDone(s.conn, s.stmt, ctx)
	C.sqlite3_reset(s.stmt)
	C.sqlite3_clear_bindings(s.stmt)
	if err != nil {
		return nil, err
	}
	return sysResult{
		lastID:  int64(C.sqlite3_last_insert_rowid(s.conn.db)),
		changes: int64(C.sqlite3_changes(s.conn.db)),
	}, nil
}

func (s *sysStmt) Query(args []driver.Value) (driver.Rows, error) {
	return s.QueryContext(context.Background(), toNamedValues(args))
}

func (s *sysStmt) QueryContext(ctx context.Context, args []driver.NamedValue) (driver.Rows, error) {
	if ctx != nil && ctx.Err() != nil {
		return nil, ctx.Err()
	}
	if s.stmt == nil {
		return &sysRows{conn: s.conn, done: true}, nil
	}
	C.sqlite3_reset(s.stmt)
	C.sqlite3_clear_bindings(s.stmt)
	if err := bindNamedValues(s.conn, s.stmt, args); err != nil {
		return nil, err
	}
	return &sysRows{conn: s.conn, stmt: s.stmt, owned: false, ctx: ctx, stopWatch: s.conn.watchContext(ctx)}, nil
}

func toNamedValues(args []driver.Value) []driver.NamedValue {
	out := make([]driver.NamedValue, len(args))
	for i, v := range args {
		out[i] = driver.NamedValue{Ordinal: i + 1, Value: v}
	}
	return out
}

type sysRows struct {
	conn      *sysConn
	stmt      *C.sqlite3_stmt
	owned     bool
	done      bool
	cols      []string
	ctx       context.Context
	stopWatch func()
}

func (r *sysRows) stop() {
	if r.stopWatch != nil {
		r.stopWatch()
		r.stopWatch = nil
	}
}

func (r *sysRows) Columns() []string {
	if r.cols != nil {
		return r.cols
	}
	if r.stmt == nil {
		r.cols = []string{}
		return r.cols
	}
	n := int(C.sqlite3_column_count(r.stmt))
	cols := make([]string, n)
	for i := 0; i < n; i++ {
		if cn := C.sqlite3_column_name(r.stmt, C.int(i)); cn != nil {
			cols[i] = C.GoString(cn)
		}
	}
	r.cols = cols
	return cols
}

func (r *sysRows) Close() error {
	r.stop()
	if r.stmt == nil {
		return nil
	}
	stmt := r.stmt
	r.stmt = nil
	r.done = true
	if r.owned {
		C.sqlite3_finalize(stmt)
		return nil
	}
	C.sqlite3_reset(stmt)
	C.sqlite3_clear_bindings(stmt)
	return nil
}

func (r *sysRows) Next(dest []driver.Value) error {
	if r.done || r.stmt == nil {
		return io.EOF
	}
	rc := C.sqlite3_step(r.stmt)
	if rc == C.SQLITE_DONE {
		r.done = true
		r.stop()
		return io.EOF
	}
	if rc != C.SQLITE_ROW {
		r.done = true
		r.stop()
		if err := isInterruptErr(rc, r.ctx); err != nil {
			return err
		}
		return r.conn.lastError(rc)
	}
	for i := range dest {
		ci := C.int(i)
		switch C.sqlite3_column_type(r.stmt, ci) {
		case C.SQLITE_NULL:
			dest[i] = nil
		case C.SQLITE_INTEGER:
			dest[i] = int64(C.sqlite3_column_int64(r.stmt, ci))
		case C.SQLITE_FLOAT:
			dest[i] = float64(C.sqlite3_column_double(r.stmt, ci))
		case C.SQLITE_TEXT:
			n := C.sqlite3_column_bytes(r.stmt, ci)
			if n == 0 {
				dest[i] = ""
			} else {
				p := (*C.char)(unsafe.Pointer(C.sqlite3_column_text(r.stmt, ci)))
				dest[i] = C.GoStringN(p, n)
			}
		case C.SQLITE_BLOB:
			n := C.sqlite3_column_bytes(r.stmt, ci)
			if n == 0 {
				dest[i] = []byte{}
			} else {
				p := C.sqlite3_column_blob(r.stmt, ci)
				dest[i] = C.GoBytes(p, n)
			}
		}
	}
	return nil
}

//export paxSQLiteCallUDF
func paxSQLiteCallUDF(idx C.uintptr_t, ctx *C.sqlite3_context, argc C.int, argv **C.sqlite3_value) {
	scalarMu.RLock()
	i := int(idx)
	if i < 0 || i >= len(scalarFuncs) {
		scalarMu.RUnlock()
		msg := "sqlitedriver: invalid scalar function index"
		cs := C.CString(msg)
		C.pax_sqlite3_result_error(ctx, cs, C.int(len(msg)))
		C.free(unsafe.Pointer(cs))
		return
	}
	fn := scalarFuncs[i].fn
	scalarMu.RUnlock()

	n := int(argc)
	var args []driver.Value
	if n > 0 {
		args = make([]driver.Value, n)
		vals := unsafe.Slice(argv, n)
		for j, v := range vals {
			switch C.sqlite3_value_type(v) {
			case C.SQLITE_NULL:
				args[j] = nil
			case C.SQLITE_INTEGER:
				args[j] = int64(C.sqlite3_value_int64(v))
			case C.SQLITE_FLOAT:
				args[j] = float64(C.sqlite3_value_double(v))
			case C.SQLITE_TEXT:
				nb := C.sqlite3_value_bytes(v)
				if nb == 0 {
					args[j] = ""
				} else {
					p := (*C.char)(unsafe.Pointer(C.sqlite3_value_text(v)))
					args[j] = C.GoStringN(p, nb)
				}
			case C.SQLITE_BLOB:
				nb := C.sqlite3_value_bytes(v)
				if nb == 0 {
					args[j] = []byte{}
				} else {
					p := C.sqlite3_value_blob(v)
					args[j] = C.GoBytes(p, nb)
				}
			}
		}
	}

	res, err := fn(args)
	if err != nil {
		msg := err.Error()
		cs := C.CString(msg)
		C.pax_sqlite3_result_error(ctx, cs, C.int(len(msg)))
		C.free(unsafe.Pointer(cs))
		return
	}
	switch v := res.(type) {
	case nil:
		C.sqlite3_result_null(ctx)
	case int64:
		C.sqlite3_result_int64(ctx, C.sqlite3_int64(v))
	case float64:
		C.sqlite3_result_double(ctx, C.double(v))
	case bool:
		if v {
			C.sqlite3_result_int64(ctx, 1)
		} else {
			C.sqlite3_result_int64(ctx, 0)
		}
	case string:
		if len(v) == 0 {
			C.pax_sqlite3_result_text(ctx, nil, 0)
		} else {
			cs := C.CString(v)
			C.pax_sqlite3_result_text(ctx, cs, C.int(len(v)))
			C.free(unsafe.Pointer(cs))
		}
	case []byte:
		if v == nil {
			C.sqlite3_result_null(ctx)
		} else if len(v) == 0 {
			C.pax_sqlite3_result_blob(ctx, nil, 0)
		} else {
			C.pax_sqlite3_result_blob(ctx, unsafe.Pointer(&v[0]), C.int(len(v)))
		}
	default:
		msg := fmt.Sprintf("sqlitedriver: unsupported UDF return type %T", res)
		cs := C.CString(msg)
		C.pax_sqlite3_result_error(ctx, cs, C.int(len(msg)))
		C.free(unsafe.Pointer(cs))
	}
}
