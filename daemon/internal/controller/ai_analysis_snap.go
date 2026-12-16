package controller

import (
	"bytes"
	"context"
	"encoding/binary"
	"encoding/json"
	"hash/crc32"
	"os"
	"path/filepath"
	"sync"
	"time"

	"google.golang.org/protobuf/proto"

	pb "pax-connect/daemon/gen/proto/paxv1"
	"pax-connect/daemon/internal/aiusage"
	"pax-connect/daemon/internal/storage"
)

const (
	aiSessionsSnapMagic   uint64 = 0x3130535349415850 // "PAXAISS01"
	aiSessionsSnapVersion uint32 = 1
	aiSessionsSnapFile           = "ai_sessions.snap"
	aiSessionsSnapHeader         = 8 + 4 + 4 + 4
	aiSessionsSnapMaxSize        = 4 << 20
	aiSessionsSnapMaxEntries     = 8
	aiSessionsPrewarmSettleDelay = 3 * time.Second
	aiSessionsPrewarmMinInterval = 60 * time.Second
)

type aiSessionsSnapKey struct {
	FromMs     int64 `json:"f"`
	ToMs       int64 `json:"t"`
	HasComp    bool  `json:"hc"`
	CompFromMs int64 `json:"cf"`
	CompToMs   int64 `json:"ct"`
}

type aiSessionsSnapStamp struct {
	Revision        uint64 `json:"r"`
	Generation      uint64 `json:"g"`
	CatalogRevision uint64 `json:"cr"`
	CatalogReady    bool   `json:"cd"`
}

type aiSessionsSnapDiskEntry struct {
	Key     aiSessionsSnapKey   `json:"k"`
	Stamp   aiSessionsSnapStamp `json:"s"`
	Payload []byte              `json:"p"`
}

type aiSessionsSnapMemEntry struct {
	key   aiSessionsSnapKey
	stamp aiSessionsSnapStamp
	resp  *pb.AIUsageAnalysis
}

// aiSessionsSnapCache is a bounded, CRC32-verified disk+memory cache for hot
// LimitsOnly all-sessions QueryAIUsageAnalysis responses. Cold-start hits return
// in < 1ms with zero SQLite scans and zero limitsCache allocation.
type aiSessionsSnapCache struct {
	dir   string
	owner uint32

	mu      sync.Mutex
	entries []aiSessionsSnapMemEntry
}

func newAISessionsSnapCache(store *aiusage.Store) *aiSessionsSnapCache {
	if store == nil {
		return nil
	}
	dir, owner := store.StorageLocation()
	if dir == "" {
		return nil
	}
	c := &aiSessionsSnapCache{dir: dir, owner: owner}
	c.loadFromDisk()
	return c
}

func (c *aiSessionsSnapCache) snapPath() string {
	return filepath.Join(c.dir, "cache", aiSessionsSnapFile)
}

func currentAIUsageStamp(s *aiusage.Store) (aiSessionsSnapStamp, bool) {
	if s == nil || s.RebuildRequired() {
		return aiSessionsSnapStamp{}, false
	}
	st := s.State()
	if st.Backfilling || st.Error != "" || st.CatalogError != "" {
		return aiSessionsSnapStamp{}, false
	}
	return aiSessionsSnapStamp{
		Revision:        st.Revision,
		Generation:      st.Generation,
		CatalogRevision: st.CatalogRevision,
		CatalogReady:    st.CatalogReady,
	}, true
}

func (c *aiSessionsSnapCache) has(key aiSessionsSnapKey, stamp aiSessionsSnapStamp) bool {
	if c == nil {
		return false
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	for i := range c.entries {
		e := &c.entries[i]
		if e.key == key && e.stamp == stamp && e.resp != nil {
			return true
		}
	}
	return false
}

func (c *aiSessionsSnapCache) lookup(key aiSessionsSnapKey, stamp aiSessionsSnapStamp) (*pb.AIUsageAnalysis, bool) {
	if c == nil {
		return nil, false
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	for i := range c.entries {
		e := &c.entries[i]
		if e.key == key && e.stamp == stamp && e.resp != nil {
			return proto.Clone(e.resp).(*pb.AIUsageAnalysis), true
		}
	}
	return nil, false
}

func (c *aiSessionsSnapCache) put(key aiSessionsSnapKey, stamp aiSessionsSnapStamp, resp *pb.AIUsageAnalysis) {
	if c == nil || resp == nil {
		return
	}
	cloned := proto.Clone(resp).(*pb.AIUsageAnalysis)
	c.mu.Lock()
	next := make([]aiSessionsSnapMemEntry, 0, aiSessionsSnapMaxEntries)
	next = append(next, aiSessionsSnapMemEntry{key: key, stamp: stamp, resp: cloned})
	for _, e := range c.entries {
		if e.key == key || e.stamp != stamp {
			continue
		}
		if len(next) >= aiSessionsSnapMaxEntries {
			break
		}
		next = append(next, e)
	}
	c.entries = next
	snapshot := make([]aiSessionsSnapMemEntry, len(next))
	copy(snapshot, next)
	c.mu.Unlock()

	go c.persistToDisk(snapshot)
}

func (c *aiSessionsSnapCache) loadFromDisk() {
	raw, err := os.ReadFile(c.snapPath())
	if err != nil || len(raw) < aiSessionsSnapHeader || len(raw) > aiSessionsSnapMaxSize {
		return
	}
	magic := binary.LittleEndian.Uint64(raw[0:8])
	ver := binary.LittleEndian.Uint32(raw[8:12])
	wantCRC := binary.LittleEndian.Uint32(raw[12:16])
	n := binary.LittleEndian.Uint32(raw[16:20])
	if magic != aiSessionsSnapMagic || ver != aiSessionsSnapVersion || n == 0 || int(n) != len(raw)-aiSessionsSnapHeader {
		return
	}
	payload := raw[aiSessionsSnapHeader:]
	if crc32.ChecksumIEEE(payload) != wantCRC {
		return
	}
	var disk []aiSessionsSnapDiskEntry
	if json.Unmarshal(payload, &disk) != nil || len(disk) == 0 {
		return
	}
	loaded := make([]aiSessionsSnapMemEntry, 0, min(len(disk), aiSessionsSnapMaxEntries))
	for _, d := range disk {
		if len(loaded) >= aiSessionsSnapMaxEntries || len(d.Payload) == 0 {
			break
		}
		var resp pb.AIUsageAnalysis
		if proto.Unmarshal(d.Payload, &resp) != nil {
			continue
		}
		loaded = append(loaded, aiSessionsSnapMemEntry{key: d.Key, stamp: d.Stamp, resp: &resp})
	}
	if len(loaded) > 0 {
		c.mu.Lock()
		c.entries = loaded
		c.mu.Unlock()
	}
}

func (c *aiSessionsSnapCache) persistToDisk(entries []aiSessionsSnapMemEntry) {
	disk := make([]aiSessionsSnapDiskEntry, 0, len(entries))
	for _, e := range entries {
		if e.resp == nil {
			continue
		}
		pbBytes, err := proto.Marshal(e.resp)
		if err != nil || len(pbBytes) == 0 {
			continue
		}
		disk = append(disk, aiSessionsSnapDiskEntry{Key: e.key, Stamp: e.stamp, Payload: pbBytes})
	}
	if len(disk) == 0 {
		return
	}
	payload, err := json.Marshal(disk)
	if err != nil || len(payload) == 0 || aiSessionsSnapHeader+len(payload) > aiSessionsSnapMaxSize {
		return
	}
	var buf bytes.Buffer
	buf.Grow(aiSessionsSnapHeader + len(payload))
	_ = binary.Write(&buf, binary.LittleEndian, aiSessionsSnapMagic)
	_ = binary.Write(&buf, binary.LittleEndian, aiSessionsSnapVersion)
	_ = binary.Write(&buf, binary.LittleEndian, crc32.ChecksumIEEE(payload))
	_ = binary.Write(&buf, binary.LittleEndian, uint32(len(payload)))
	buf.Write(payload)

	path := c.snapPath()
	if err := storage.PreparePrivateDirectory(filepath.Dir(path), c.owner); err != nil {
		return
	}
	_ = storage.NewPrivateFile(path, c.owner, aiSessionsSnapMaxSize).Write(context.Background(), buf.Bytes())
}

type prewarmSessionWindow struct {
	key  aiSessionsSnapKey
	from int64
	to   int64
	comp []aiusage.LimitComparisonRange
}

func hotSessionPrewarmWindows(now time.Time) []prewarmSessionWindow {
	local := now.In(time.Local)
	todayStart := time.Date(local.Year(), local.Month(), local.Day(), 0, 0, 0, 0, time.Local)
	todayEnd := todayStart.AddDate(0, 0, 1)
	yesterdayStart := todayStart.AddDate(0, 0, -1)
	sevenStart := todayStart.AddDate(0, 0, -6)
	sevenCompStart := sevenStart.AddDate(0, 0, -7)
	retainedStart := todayEnd.AddDate(0, 0, -93)

	mk := func(from, to time.Time, compFrom, compTo *time.Time) prewarmSessionWindow {
		w := prewarmSessionWindow{
			key:  aiSessionsSnapKey{FromMs: from.UnixMilli(), ToMs: to.UnixMilli()},
			from: from.UnixMilli(),
			to:   to.UnixMilli(),
		}
		if compFrom != nil && compTo != nil {
			cf, ct := compFrom.UnixMilli(), compTo.UnixMilli()
			w.key.HasComp, w.key.CompFromMs, w.key.CompToMs = true, cf, ct
			w.comp = []aiusage.LimitComparisonRange{{From: cf, To: ct}}
		}
		return w
	}
	return []prewarmSessionWindow{
		mk(todayStart, todayEnd, &yesterdayStart, &todayStart),
		mk(sevenStart, todayEnd, &sevenCompStart, &sevenStart),
		mk(retainedStart, todayEnd, nil, nil),
	}
}

// StartPrewarm keeps today's default 24h session-analysis snapshot fresh after
// ingests without causing write amplification: bursts coalesce to at most one
// background refresh per aiSessionsPrewarmMinInterval, and identical stamps are
// skipped with zero SQLite work.
func (s *AIUsageServer) StartPrewarm(ctx context.Context) {
	if s == nil || s.store == nil || s.sessionsSnap == nil {
		return
	}
	go func() {
		settle := time.NewTimer(aiSessionsPrewarmSettleDelay)
		select {
		case <-ctx.Done():
			settle.Stop()
			return
		case <-settle.C:
		}
		lastRun := time.Now()
		s.prewarmTodaySnapshot(ctx)
		for {
			select {
			case <-ctx.Done():
				return
			case <-s.store.Changes():
			}
			if wait := aiSessionsPrewarmMinInterval - time.Since(lastRun); wait > 0 {
				t := time.NewTimer(wait)
				select {
				case <-ctx.Done():
					t.Stop()
					return
				case <-t.C:
				}
			}
			lastRun = time.Now()
			s.prewarmTodaySnapshot(ctx)
		}
	}()
}

func (s *AIUsageServer) prewarmTodaySnapshot(ctx context.Context) {
	now := time.Now()
	if stamp, ok := currentAIUsageStamp(s.store); ok && s.sessionsSnap != nil {
		for _, w := range hotSessionPrewarmWindows(now) {
			if ctx.Err() != nil {
				return
			}
			if s.sessionsSnap.has(w.key, stamp) {
				continue
			}
			qctx, cancel := context.WithTimeout(ctx, 5*time.Second)
			a, err := s.store.AnalyzeLimits(qctx, w.from, w.to, nil, w.comp...)
			cancel()
			if err != nil || a.State.Backfilling || a.State.Error != "" || a.State.CatalogError != "" {
				continue
			}
			st := aiSessionsSnapStamp{
				Revision:        a.State.Revision,
				Generation:      a.State.Generation,
				CatalogRevision: a.State.CatalogRevision,
				CatalogReady:    a.State.CatalogReady,
			}
			if st.Revision < stamp.Revision {
				continue
			}
			s.sessionsSnap.put(w.key, st, &pb.AIUsageAnalysis{
				State:          usageState(a.State),
				Truncated:      a.Truncated,
				RetainedFromMs: a.RetainedFrom,
				Limits:         sessionLimits(a.Limits),
			})
		}
	}
	s.prewarmOverviewSnapshots(ctx, now)
}

func (s *AIUsageServer) prewarmOverviewSnapshots(ctx context.Context, now time.Time) {
	stamp, ok := currentOverviewStamp(s.store)
	if !ok || s.overviewSnap == nil {
		return
	}
	local := now.In(time.Local)
	todayStart := time.Date(local.Year(), local.Month(), local.Day(), 0, 0, 0, 0, time.Local)
	todayEnd := todayStart.AddDate(0, 0, 1)
	sevenStart := todayStart.AddDate(0, 0, -6)
	keys := []aiOverviewSnapKey{
		{FromMs: todayStart.UnixMilli(), ToMs: todayEnd.UnixMilli(), Granularity: "hour"},
		{FromMs: sevenStart.UnixMilli(), ToMs: todayEnd.UnixMilli(), Granularity: "day"},
	}
	for _, key := range keys {
		if ctx.Err() != nil || s.overviewSnap.has(key, stamp) {
			continue
		}
		qctx, cancel := context.WithTimeout(ctx, 5*time.Second)
		_, _ = s.QueryAIUsageBuckets(qctx, &pb.AIUsageQuery{
			FromMs:      key.FromMs,
			ToMs:        key.ToMs,
			Granularity: key.Granularity,
		})
		cancel()
	}
}
