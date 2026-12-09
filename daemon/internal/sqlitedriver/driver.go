package sqlitedriver

import (
	"database/sql/driver"
	"errors"
	"fmt"
	"net/url"
	"strings"
	"sync"
)

// ScalarFunc is the driver-neutral signature for custom SQLite scalar functions.
type ScalarFunc func(args []driver.Value) (driver.Value, error)

type scalarSpec struct {
	name          string
	nArgs         int
	deterministic bool
	fn            ScalarFunc
}

var (
	scalarMu    sync.RWMutex
	scalarFuncs []scalarSpec
)

// MustRegisterScalarFunction registers a non-deterministic SQLite scalar function
// for every connection opened through the "sqlite" database/sql driver.
func MustRegisterScalarFunction(name string, nArgs int, fn ScalarFunc) {
	registerScalar(name, nArgs, false, fn)
}

// MustRegisterDeterministicScalarFunction registers a deterministic SQLite scalar
// function for every connection opened through the "sqlite" database/sql driver.
func MustRegisterDeterministicScalarFunction(name string, nArgs int, fn ScalarFunc) {
	registerScalar(name, nArgs, true, fn)
}

func registerScalar(name string, nArgs int, deterministic bool, fn ScalarFunc) {
	if name == "" || fn == nil {
		panic("sqlitedriver: invalid scalar function registration")
	}
	scalarMu.Lock()
	scalarFuncs = append(scalarFuncs, scalarSpec{
		name:          name,
		nArgs:         nArgs,
		deterministic: deterministic,
		fn:            fn,
	})
	scalarMu.Unlock()
	registerScalarBackend(name, nArgs, deterministic, fn)
}

func snapshotScalars() []scalarSpec {
	scalarMu.RLock()
	out := make([]scalarSpec, len(scalarFuncs))
	copy(out, scalarFuncs)
	scalarMu.RUnlock()
	return out
}

// ErrorCode extracts the SQLite result code from driver errors returned by
// either the native libsqlite3 backend or the modernc fallback backend.
func ErrorCode(err error) (int, bool) {
	if err == nil {
		return 0, false
	}
	var coded interface{ Code() int }
	if errors.As(err, &coded) {
		return coded.Code(), true
	}
	return 0, false
}

// Error represents a SQLite error with its extended result code.
type Error struct {
	code int
	msg  string
}

func (e *Error) Error() string {
	if e.msg != "" {
		return fmt.Sprintf("sqlite: %s (%d)", e.msg, e.code)
	}
	return fmt.Sprintf("sqlite: error code %d", e.code)
}

// Code returns the SQLite extended result code.
func (e *Error) Code() int { return e.code }

type parsedDSN struct {
	uri      string
	pragmas  []string
	txLock   string
	readOnly bool
}

// parseDSN parses modernc-compatible SQLite DSNs:
//   - file:/path/to/db?mode=ro&_pragma=busy_timeout(5000)&_txlock=immediate
//   - /path/to/db
//   - :memory:
func parseDSN(dsn string) (parsedDSN, error) {
	out := parsedDSN{uri: dsn}
	if !strings.HasPrefix(dsn, "file:") {
		return out, nil
	}
	qIdx := strings.IndexByte(dsn, '?')
	if qIdx < 0 {
		return out, nil
	}
	rawQuery := dsn[qIdx+1:]
	vals, err := url.ParseQuery(rawQuery)
	if err != nil {
		return out, fmt.Errorf("sqlitedriver: parse dsn query: %w", err)
	}
	if vals.Get("mode") == "ro" {
		out.readOnly = true
	}
	if tl := strings.ToLower(strings.TrimSpace(vals.Get("_txlock"))); tl != "" {
		switch tl {
		case "deferred", "immediate", "exclusive":
			out.txLock = tl
		default:
			return out, fmt.Errorf("sqlitedriver: unsupported _txlock %q", tl)
		}
		vals.Del("_txlock")
	}
	// Preserve exact _pragma order from rawQuery.
	for _, part := range strings.Split(rawQuery, "&") {
		if part == "" {
			continue
		}
		k, v, ok := strings.Cut(part, "=")
		if !ok {
			continue
		}
		dk, err := url.QueryUnescape(k)
		if err != nil || dk != "_pragma" {
			continue
		}
		dv, err := url.QueryUnescape(v)
		if err != nil {
			return out, fmt.Errorf("sqlitedriver: unescape _pragma: %w", err)
		}
		pragmaSQL, err := formatPragma(dv)
		if err != nil {
			return out, err
		}
		out.pragmas = append(out.pragmas, pragmaSQL)
	}
	vals.Del("_pragma")
	encoded := vals.Encode()
	if encoded == "" {
		out.uri = dsn[:qIdx]
	} else {
		out.uri = dsn[:qIdx] + "?" + encoded
	}
	return out, nil
}

func formatPragma(spec string) (string, error) {
	s := strings.TrimSpace(spec)
	if s == "" {
		return "", fmt.Errorf("sqlitedriver: empty _pragma")
	}
	if openIdx := strings.IndexByte(s, '('); openIdx > 0 && strings.HasSuffix(s, ")") {
		name := strings.TrimSpace(s[:openIdx])
		val := strings.TrimSpace(s[openIdx+1 : len(s)-1])
		if name == "" {
			return "", fmt.Errorf("sqlitedriver: invalid _pragma %q", spec)
		}
		return "PRAGMA " + name + " = " + val, nil
	}
	return "PRAGMA " + s, nil
}
