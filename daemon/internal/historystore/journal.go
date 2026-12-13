package historystore

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"sync"
	"time"
)

const (
	journalDir     = "journal"
	journalVersion = 1
	hourLayout     = "2006010215"
	metaCursorSess = "cursor_session"
	metaCursorSeq  = "cursor_seq"
)

var hourFile = regexp.MustCompile(`^\d{10}\.(?:wal|db)$`)

// Observation is one append-only journal record; Body is the observation JSON.
type Observation struct {
	Session string
	Seq     uint64
	AtMs    int64
	Kind    string
	FlowKey string
	Body    []byte
}

// JournalFile describes one hour file; Bytes includes SQLite WAL for legacy .db files.
type JournalFile struct {
	Hour  time.Time
	Bytes int64
}

// Dropped reports an hour file that was renamed aside because it was corrupt
// or carried another schema version (HS-R6). The controller records the gap.
type Dropped struct {
	ID          string
	Hour        time.Time
	Quarantined string
	Reason      string
}

// Journal is the append-only collection log: one binary WAL file per UTC hour
// (YYYYMMDDHH.wal), with read/delete backward compatibility for legacy SQLite
// segments (YYYYMMDDHH.db). Append and DeleteHour belong to the single capture
// owner; the read methods may run concurrently from other goroutines.
type Journal struct {
	dir   string
	owner uint32

	mu         sync.Mutex // guards writer, writerHour and dropped
	writer     *walWriter
	writerHour time.Time
	dropped    []Dropped

	cache *journalCache
}

// OpenJournal prepares historyDir/journal (0700, owner-checked). Hour files open lazily.
func OpenJournal(historyDir string, owner uint32) (*Journal, error) {
	if err := prepareDirectory(historyDir, owner); err != nil {
		return nil, err
	}
	dir := filepath.Join(historyDir, journalDir)
	if err := prepareDirectory(dir, owner); err != nil {
		return nil, err
	}
	j := &Journal{dir: dir, owner: owner, cache: sharedJournalCache(dir)}
	state, err := j.losses()
	if err != nil {
		return nil, err
	}
	if len(state.Pending) == 0 {
		pruneQuarantine(dir, hourFile)
	}
	return j, nil
}

func (j *Journal) path(hour time.Time) string {
	return filepath.Join(j.dir, hour.UTC().Format(hourLayout)+".wal")
}

func (j *Journal) legacyPath(hour time.Time) string {
	return filepath.Join(j.dir, hour.UTC().Format(hourLayout)+".db")
}

// segmentPath resolves the active file for hour, preferring binary .wal and
// falling back to legacy SQLite .db if present.
func (j *Journal) segmentPath(hour time.Time) (path string, legacy bool) {
	wal := j.path(hour)
	if _, err := os.Lstat(wal); err == nil {
		return wal, false
	}
	db := j.legacyPath(hour)
	if _, err := os.Lstat(db); err == nil {
		return db, true
	}
	return wal, false
}

// Append writes batch and cursor to the hour file of at in ONE atomic WAL frame,
// so a file that holds records always holds the cursor that covers them. Replayed
// (session, seq) records are ignored. An empty batch still advances the cursor.
func (j *Journal) Append(ctx context.Context, at time.Time, batch []Observation, cursor Cursor) error {
	if err := ctx.Err(); err != nil {
		return err
	}
	if err := cursor.validate(); err != nil {
		return err
	}
	j.mu.Lock()
	defer j.mu.Unlock()
	hour := at.UTC().Truncate(time.Hour)
	w, err := j.writerFor(ctx, hour)
	if err != nil {
		return err
	}
	committed, err := w.appendBatch(batch, cursor)
	if err != nil {
		return err
	}
	j.cache.recordAppend(j.writerHour, j.path(j.writerHour), committed)
	return nil
}

// writerFor returns the writer for hour, rotating to a new file when the hour advanced.
// A clock that moves backwards keeps writing to the current file. Caller holds mu.
func (j *Journal) writerFor(ctx context.Context, hour time.Time) (*walWriter, error) {
	if j.writer != nil && !hour.After(j.writerHour) {
		return j.writer, nil
	}
	if err := j.closeWriter(); err != nil {
		return nil, err
	}
	path := j.path(hour)
	w, err := openWALWriter(path, j.owner)
	if isCorrupt(err) || errors.Is(err, ErrSchemaVersion) {
		reason := "corrupt"
		if errors.Is(err, ErrSchemaVersion) {
			reason = "schema"
		}
		dropped, e := j.loseLocked(ctx, hour, reason)
		if e != nil {
			return nil, e
		}
		j.dropped = append(j.dropped, dropped)
		j.cache.invalidate()
		w, err = openWALWriter(path, j.owner)
	}
	if err != nil {
		return nil, err
	}
	j.writer, j.writerHour = w, hour
	return w, nil
}

func (j *Journal) closeWriter() error {
	if j.writer == nil {
		return nil
	}
	err := j.writer.Close()
	j.writer = nil
	return err
}

// TakeDropped returns and clears the hour files dropped since the last call.
func (j *Journal) TakeDropped() []Dropped {
	j.mu.Lock()
	defer j.mu.Unlock()
	out := j.dropped
	j.dropped = nil
	return out
}

// Files lists the hour files oldest first.
func (j *Journal) Files() ([]JournalFile, error) {
	entries, err := os.ReadDir(j.dir)
	if err != nil {
		return nil, fmt.Errorf("historystore: journal list: %w", err)
	}
	byHour := make(map[int64]*JournalFile, len(entries))
	for _, e := range entries {
		name := e.Name()
		if !hourFile.MatchString(name) {
			continue
		}
		hour, err := time.ParseInLocation(hourLayout, name[:10], time.UTC)
		if err != nil {
			continue
		}
		var size int64
		if strings.HasSuffix(name, ".db") {
			for _, suffix := range append([]string{""}, sidecars[:1]...) {
				if info, err := os.Lstat(filepath.Join(j.dir, name+suffix)); err == nil {
					size += info.Size()
				}
			}
		} else {
			if info, err := os.Lstat(filepath.Join(j.dir, name)); err == nil {
				size = info.Size()
			}
		}
		key := hour.Unix()
		if existing, ok := byHour[key]; ok {
			existing.Bytes += size
		} else {
			byHour[key] = &JournalFile{Hour: hour, Bytes: size}
		}
	}
	files := make([]JournalFile, 0, len(byHour))
	for _, f := range byHour {
		files = append(files, *f)
	}
	sort.Slice(files, func(a, b int) bool { return files[a].Hour.Before(files[b].Hour) })
	return files, nil
}

// DeleteHour removes the hour file and any legacy SQLite companions; a missing file is not an error.
func (j *Journal) DeleteHour(hour time.Time) error {
	hour = hour.UTC().Truncate(time.Hour)
	j.mu.Lock()
	defer j.mu.Unlock()
	return j.removeLocked(hour)
}

func (j *Journal) removeLocked(hour time.Time) error {
	j.cache.invalidate()
	if j.writer != nil && j.writerHour.Equal(hour) {
		if err := j.closeWriter(); err != nil {
			return err
		}
	}
	if err := os.Remove(j.path(hour)); err != nil && !errors.Is(err, os.ErrNotExist) {
		return fmt.Errorf("historystore: journal delete: %w", err)
	}
	legacy := j.legacyPath(hour)
	for _, suffix := range append([]string{""}, sidecars...) {
		if err := os.Remove(legacy + suffix); err != nil && !errors.Is(err, os.ErrNotExist) {
			return fmt.Errorf("historystore: journal delete: %w", err)
		}
	}
	return nil
}

// Close closes the current writer.
func (j *Journal) Close() error {
	j.mu.Lock()
	defer j.mu.Unlock()
	if j.writer != nil {
		j.cache.invalidate()
	}
	return j.closeWriter()
}
