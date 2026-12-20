package historystore

import (
	"context"
	"sync"
	"time"
)

const DefaultMemoryJournalCapacity = 8192

// MemoryJournal is a zero-disk, bounded in-memory observation ring used by the
// single-process pax-engine (Stage 1) to eliminate the legacy JSON .wal two-hop
// write/read path while preserving full cursor semantics for historyLogs and
// historyTraffic single-writers.
type MemoryJournal struct {
	mu      sync.RWMutex
	cap     int
	entries []Observation
	head    int // index of oldest live entry when len > 0
	count   int
	cursor  Cursor
	hasCur  bool
	tail    Cursor
	closed  bool
}

// NewMemoryJournal creates a bounded in-memory journal ring.
func NewMemoryJournal(capacity int) *MemoryJournal {
	if capacity <= 0 {
		capacity = DefaultMemoryJournalCapacity
	}
	return &MemoryJournal{
		cap:     capacity,
		entries: make([]Observation, capacity),
	}
}

// Append records batch into the in-memory ring and advances the ingest cursor.
// Zero disk I/O is performed; oldest entries are evicted only when capacity is exceeded.
func (m *MemoryJournal) Append(ctx context.Context, _ time.Time, batch []Observation, cursor Cursor) error {
	if err := ctx.Err(); err != nil {
		return err
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.closed {
		return nil
	}
	for _, obs := range batch {
		if m.count < m.cap {
			idx := (m.head + m.count) % m.cap
			m.entries[idx] = obs
			m.count++
		} else {
			m.entries[m.head] = obs
			m.head = (m.head + 1) % m.cap
		}
		if obs.Session != "" {
			m.tail = Cursor{Session: obs.Session, Seq: obs.Seq}
		}
	}
	if !cursor.IsZero() {
		m.cursor = cursor
		m.hasCur = true
	}
	return nil
}

// ReadAfter returns up to limit observations strictly after the entry matching after.
// If after is zero or has already been evicted from the ring, reading begins at the oldest
// available observation.
func (m *MemoryJournal) ReadAfter(ctx context.Context, after Cursor, limit int) ([]Observation, error) {
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	if limit <= 0 {
		return nil, nil
	}
	m.mu.RLock()
	defer m.mu.RUnlock()
	if m.count == 0 {
		return nil, nil
	}
	startOffset := 0
	if !after.IsZero() {
		// Scan from newest backward so caught-up consumers return in O(1).
		for off := m.count - 1; off >= 0; off-- {
			obs := m.entries[(m.head+off)%m.cap]
			if obs.Session == after.Session && obs.Seq == after.Seq {
				startOffset = off + 1
				break
			}
		}
	}
	if startOffset >= m.count {
		return nil, nil
	}
	avail := m.count - startOffset
	if avail > limit {
		avail = limit
	}
	out := make([]Observation, avail)
	for i := 0; i < avail; i++ {
		out[i] = m.entries[(m.head+startOffset+i)%m.cap]
	}
	return out, nil
}

// Tail returns the cursor of the newest observation currently held in the ring.
func (m *MemoryJournal) Tail(ctx context.Context) (Cursor, error) {
	if err := ctx.Err(); err != nil {
		return Cursor{}, err
	}
	m.mu.RLock()
	defer m.mu.RUnlock()
	return m.tail, nil
}

// Cursor returns the latest ingest cursor committed to the ring.
func (m *MemoryJournal) Cursor(ctx context.Context) (Cursor, bool, error) {
	if err := ctx.Err(); err != nil {
		return Cursor{}, false, err
	}
	m.mu.RLock()
	defer m.mu.RUnlock()
	return m.cursor, m.hasCur, nil
}

// HourOf returns false since MemoryJournal has no hourly disk files to prune.
func (m *MemoryJournal) HourOf(context.Context, Cursor) (time.Time, bool, error) {
	return time.Time{}, false, nil
}

// Files returns nil since MemoryJournal writes zero disk files.
func (m *MemoryJournal) Files() ([]JournalFile, error) { return nil, nil }

// DeleteHour is a no-op for the in-memory ring.
func (m *MemoryJournal) DeleteHour(time.Time) error { return nil }

// TakeDropped returns nil (no corrupt disk segments exist).
func (m *MemoryJournal) TakeDropped() []Dropped { return nil }

// PendingLosses returns nil (no disk journal recovery needed).
func (m *MemoryJournal) PendingLosses(context.Context) ([]Dropped, error) { return nil, nil }

// Close releases buffered observations once all writers stop.
// Safe to call multiple times because logs, traffic, and ingest share one ring.
func (m *MemoryJournal) Close() error { return nil }

// Shutdown explicitly closes the shared ring and clears memory references.
func (m *MemoryJournal) Shutdown() {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.closed = true
	clear(m.entries)
	m.head = 0
	m.count = 0
}
