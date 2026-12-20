package telemetry

import (
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"sync"
	"syscall"
	"time"
)

// Diagnostic contains only stage codes, booleans and timings; never addresses or credentials.
type Diagnostic struct {
	OperationID string    `json:"operation_id,omitempty"`
	Phase       string    `json:"phase,omitempty"`
	Reason      string    `json:"reason,omitempty"`
	Route       string    `json:"route,omitempty"`
	Time        time.Time `json:"time"`
	Stage       string    `json:"stage"`
	Code        string    `json:"code"`
	DurationMS  int64     `json:"duration_ms"`
	BudgetMS    int64     `json:"remaining_budget_ms"`
	Success     bool      `json:"success"`
	Observed    bool      `json:"observed"`
}

var diagnostics struct {
	sync.Mutex
	path string
	file *os.File
	ino  uint64
}

// ConfigureDiagnostics selects a private file owned by the composition layer.
func ConfigureDiagnostics(path string) {
	diagnostics.Lock()
	defer diagnostics.Unlock()
	if diagnostics.file != nil {
		_ = diagnostics.file.Close()
		diagnostics.file = nil
		diagnostics.ino = 0
	}
	diagnostics.path = path
}

func openDiagnosticsLocked() (*os.File, bool) {
	info, lerr := os.Lstat(diagnostics.path)
	if lerr == nil && info.Mode().IsRegular() {
		st, _ := info.Sys().(*syscall.Stat_t)
		if info.Size() >= 1<<20 {
			if diagnostics.file != nil {
				_ = diagnostics.file.Close()
				diagnostics.file = nil
				diagnostics.ino = 0
			}
			if os.Rename(diagnostics.path, diagnostics.path+".previous") != nil {
				return nil, false
			}
		} else if diagnostics.file != nil && st != nil && st.Ino == diagnostics.ino {
			return diagnostics.file, true
		}
	}
	if diagnostics.file != nil {
		_ = diagnostics.file.Close()
		diagnostics.file = nil
		diagnostics.ino = 0
	}
	file, err := os.OpenFile(diagnostics.path, os.O_CREATE|os.O_APPEND|os.O_WRONLY|syscall.O_NOFOLLOW|syscall.O_NONBLOCK, 0600)
	if err != nil {
		return nil, false
	}
	finfo, err := file.Stat()
	if err != nil || !finfo.Mode().IsRegular() {
		_ = file.Close()
		return nil, false
	}
	st, ok := finfo.Sys().(*syscall.Stat_t)
	if !ok {
		_ = file.Close()
		return nil, false
	}
	euid := uint32(os.Geteuid())
	if st.Uid != euid {
		// Root pax-engine legitimately appends to diagnostics.jsonl created by
		// pre-auth --unprivileged pax-engine inside the user's private data dir,
		// provided the file owner matches the parent directory owner.
		if euid != 0 {
			_ = file.Close()
			return nil, false
		}
		dirInfo, derr := os.Lstat(filepath.Dir(diagnostics.path))
		dirStat, dok := dirInfo.Sys().(*syscall.Stat_t)
		if derr != nil || !dok || st.Uid != dirStat.Uid {
			_ = file.Close()
			return nil, false
		}
	}
	if file.Chmod(0600) != nil {
		_ = file.Close()
		return nil, false
	}
	diagnostics.file = file
	diagnostics.ino = finfo.Sys().(*syscall.Stat_t).Ino
	return file, true
}

// RecordDiagnostic appends a bounded, allowlisted observation. Logging cannot fail an operation.
func RecordDiagnostic(event Diagnostic) {
	diagnostics.Lock()
	defer diagnostics.Unlock()
	if diagnostics.path == "" {
		return
	}
	event.Time = time.Now().UTC()
	data, err := json.Marshal(event)
	if err != nil {
		return
	}
	file, ok := openDiagnosticsLocked()
	if !ok {
		return
	}
	if _, err := file.Write(append(data, '\n')); err != nil {
		_ = file.Close()
		diagnostics.file = nil
		diagnostics.ino = 0
	}
}

// RouteToken correlates local route records without exposing names, addresses or credentials.
func RouteToken(id string) string {
	if id == "" {
		return ""
	}
	digest := sha256.Sum256([]byte(id))
	return fmt.Sprintf("%x", digest[:6])
}
