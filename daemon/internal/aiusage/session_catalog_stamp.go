package aiusage

import (
	"encoding/binary"
	"hash/fnv"
	"os"
	"path/filepath"
	"syscall"
)

// computeCatalogStamp computes a deterministic FNV-64a fingerprint of all inputs
// to scanCatalog: source files, source errors, external desktop DB/index files
// (including SQLite -wal), current ledger revision/generation, and 93-day floor.
// When unchanged and the previous scan reached ready=true, scanCatalog returns
// in O(files) microseconds with 0 SQL queries, 0 file opens, and 0 write locks.
func (s *Store) computeCatalogStamp(files []source, sourceErrors map[string]string) uint64 {
	h := fnv.New64a()
	var buf [8]byte
	writeU64 := func(v uint64) {
		binary.LittleEndian.PutUint64(buf[:], v)
		_, _ = h.Write(buf[:])
	}
	writeStr := func(v string) {
		writeU64(uint64(len(v)))
		_, _ = h.Write([]byte(v))
	}

	st := s.State()
	writeU64(st.Revision)
	writeU64(st.Generation)
	writeU64(st.CatalogRevision)
	writeStr(s.options.Now().AddDate(0, 0, -93).Format("2006-01-02"))

	for _, cli := range []string{"claude", "codex", "dsh", antigravity} {
		writeStr(cli)
		writeStr(sourceErrors[cli])
	}

	writeU64(uint64(len(files)))
	for _, f := range files {
		writeStr(f.cli)
		writeStr(f.path)
		if f.info != nil {
			writeU64(uint64(f.info.Size()))
			writeU64(uint64(f.info.ModTime().UnixNano()))
			if sys, ok := f.info.Sys().(*syscall.Stat_t); ok {
				writeU64(sys.Ino)
			} else {
				writeU64(0)
			}
		} else {
			writeU64(0)
		}
	}

	// Include external catalog sources read directly by scanCatalog.
	codexRoot := s.catalogRoot("codex")
	agyRoot := s.catalogRoot(antigravity)
	externalPaths := []string{
		filepath.Join(codexRoot, "state_5.sqlite"),
		filepath.Join(codexRoot, "state_5.sqlite-wal"),
		filepath.Join(codexRoot, "session_index.jsonl"),
		filepath.Join(agyRoot, "conversation_summaries.db"),
		filepath.Join(agyRoot, "conversation_summaries.db-wal"),
	}
	for _, p := range externalPaths {
		writeStr(p)
		info, err := os.Lstat(p)
		if err != nil {
			writeU64(0)
			continue
		}
		writeU64(1)
		writeU64(uint64(info.Size()))
		writeU64(uint64(info.ModTime().UnixNano()))
		if sys, ok := info.Sys().(*syscall.Stat_t); ok {
			writeU64(sys.Ino)
		}
	}
	return h.Sum64()
}
