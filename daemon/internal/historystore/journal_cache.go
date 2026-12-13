package historystore

import (
	"os"
	"path/filepath"
	"sync"
	"syscall"
	"time"
)

const (
	journalTailRingCapacity = 1024
	journalTailRingMaxBytes = 2 << 20 // 2 MiB hard memory ceiling for cached tail observations
	walOffsetCacheLimit     = 32
)

// sharedJournalCaches maps canonical journal directory paths to a shared *journalCache so that
// separate Journal handles opened on the same directory (ingest writer + logs/traffic readers)
// share both the in-memory tail ring and WAL byte-offset cache.
var sharedJournalCaches sync.Map // map[string]*journalCache

func sharedJournalCache(dir string) *journalCache {
	key := filepath.Clean(dir)
	if v, ok := sharedJournalCaches.Load(key); ok {
		return v.(*journalCache)
	}
	c := &journalCache{}
	actual, _ := sharedJournalCaches.LoadOrStore(key, c)
	return actual.(*journalCache)
}

type walFileID struct {
	dev uint64
	ino uint64
}

type walFileStamp struct {
	id          walFileID
	size        int64
	modTimeNano int64
}

func statWALFile(path string) (walFileStamp, bool) {
	info, err := os.Lstat(path)
	if err != nil {
		return walFileStamp{}, false
	}
	st, ok := info.Sys().(*syscall.Stat_t)
	if !ok {
		return walFileStamp{}, false
	}
	return walFileStamp{
		id:          walFileID{dev: uint64(st.Dev), ino: st.Ino},
		size:        info.Size(),
		modTimeNano: info.ModTime().UnixNano(),
	}, true
}

// walResumePos pinpoints the exact resume offset inside a binary .wal hour file.
// frameOffset points either to the start of the frame containing the last returned record
// (with inFrameSkip > 0) or to the exact end of that frame (with inFrameSkip == 0).
type walResumePos struct {
	hour        time.Time
	id          walFileID
	frameOffset int64
	inFrameSkip int
	seen        seqSet
}

func cloneObservation(o Observation) Observation {
	if len(o.Body) > 0 {
		cp := make([]byte, len(o.Body))
		copy(cp, o.Body)
		o.Body = cp
	}
	return o
}

// journalCache accelerates Journal.ReadAfter via two layers:
//  1. A bounded in-memory tail ring (4096 records) populated strictly AFTER Append commits to disk.
//  2. A bounded cursor -> byte-offset cache for O(1) seek during cold-start or lagged catch-up.
type journalCache struct {
	mu sync.RWMutex

	// Layer 1: bounded in-memory tail ring.
	ring          []Observation
	ringHead      int
	ringCount     int
	ringBytes     int
	ringHour      time.Time
	ringFileStamp walFileStamp
	ringHasStamp  bool

	// Layer 2: cursor -> exact WAL byte offset.
	offsets    map[Cursor]walResumePos
	offsetKeys []Cursor
}

func (c *journalCache) invalidate() {
	c.mu.Lock()
	defer c.mu.Unlock()
	for i := 0; i < c.ringCount; i++ {
		c.ring[(c.ringHead+i)%journalTailRingCapacity] = Observation{}
	}
	c.ringHead = 0
	c.ringCount = 0
	c.ringBytes = 0
	c.ringHasStamp = false
	c.offsets = nil
	c.offsetKeys = nil
}

func observationBytes(o Observation) int {
	return len(o.Body) + len(o.Session) + len(o.Kind) + len(o.FlowKey) + 64
}

// recordAppend pushes committed (already deduplicated and written-to-disk) records into the tail ring.
func (c *journalCache) recordAppend(hour time.Time, path string, committed []Observation) {
	stamp, hasStamp := statWALFile(path)

	c.mu.Lock()
	defer c.mu.Unlock()

	if len(committed) > 0 {
		if c.ring == nil {
			c.ring = make([]Observation, journalTailRingCapacity)
		}
		for _, o := range committed {
			copied := cloneObservation(o)
			sz := observationBytes(copied)
			if c.ringCount < journalTailRingCapacity {
				idx := (c.ringHead + c.ringCount) % journalTailRingCapacity
				c.ring[idx] = copied
				c.ringCount++
				c.ringBytes += sz
			} else {
				c.ringBytes -= observationBytes(c.ring[c.ringHead])
				c.ring[c.ringHead] = copied
				c.ringHead = (c.ringHead + 1) % journalTailRingCapacity
				c.ringBytes += sz
			}
			for c.ringCount > 1 && c.ringBytes > journalTailRingMaxBytes {
				c.ringBytes -= observationBytes(c.ring[c.ringHead])
				c.ring[c.ringHead] = Observation{}
				c.ringHead = (c.ringHead + 1) % journalTailRingCapacity
				c.ringCount--
			}
		}
	}
	c.ringHour = hour
	c.ringFileStamp = stamp
	c.ringHasStamp = hasStamp
}

// tryReadTail serves ReadAfter directly from the in-memory tail ring when:
//   - after is non-zero and matches an exact (Session, Seq) record in the ring;
//   - the newest hour file on disk still matches the stamp recorded at the last Append.
func (c *journalCache) tryReadTail(
	after Cursor,
	limit int,
	newestHour time.Time,
	newestPath string,
) ([]Observation, bool) {
	if after.IsZero() || limit <= 0 {
		return nil, false
	}
	c.mu.RLock()
	defer c.mu.RUnlock()

	if c.ringCount == 0 || !c.ringHasStamp || !c.ringHour.Equal(newestHour) {
		return nil, false
	}
	// Verify disk file hasn't been externally replaced, truncated, or modified.
	curStamp, ok := statWALFile(newestPath)
	if !ok || curStamp != c.ringFileStamp {
		return nil, false
	}

	// Scan backwards from the newest entry (most consumers are at or near the tail).
	matchPos := -1
	for i := c.ringCount - 1; i >= 0; i-- {
		entry := c.ring[(c.ringHead+i)%journalTailRingCapacity]
		if entry.Session == after.Session && entry.Seq == after.Seq {
			matchPos = i
			break
		}
	}
	if matchPos < 0 {
		return nil, false
	}

	avail := c.ringCount - 1 - matchPos
	if avail <= 0 {
		return nil, true
	}
	take := avail
	if take > limit {
		take = limit
	}
	out := make([]Observation, take)
	for i := 0; i < take; i++ {
		out[i] = c.ring[(c.ringHead+matchPos+1+i)%journalTailRingCapacity]
	}
	return out, true
}

func (c *journalCache) lookupOffset(cursor Cursor) (walResumePos, bool) {
	if cursor.IsZero() {
		return walResumePos{}, false
	}
	c.mu.RLock()
	defer c.mu.RUnlock()
	pos, ok := c.offsets[cursor]
	if !ok {
		return walResumePos{}, false
	}
	pos.seen = pos.seen.clone()
	return pos, true
}

func (c *journalCache) storeOffset(cursor Cursor, pos walResumePos) {
	if cursor.IsZero() || pos.frameOffset < walHeaderSize {
		return
	}
	pos.seen = pos.seen.clone()
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.offsets == nil {
		c.offsets = make(map[Cursor]walResumePos, walOffsetCacheLimit)
	}
	if _, exists := c.offsets[cursor]; !exists {
		if len(c.offsetKeys) >= walOffsetCacheLimit {
			evict := c.offsetKeys[0]
			c.offsetKeys = c.offsetKeys[1:]
			delete(c.offsets, evict)
		}
		c.offsetKeys = append(c.offsetKeys, cursor)
	}
	c.offsets[cursor] = pos
}
