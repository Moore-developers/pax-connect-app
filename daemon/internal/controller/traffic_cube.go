package controller

import (
	"context"
	"sync"
	"sync/atomic"
	"time"

	"google.golang.org/protobuf/types/known/timestamppb"

	pb "pax-connect/daemon/gen/proto/paxv1"
	"pax-connect/daemon/internal/config"
	"pax-connect/daemon/internal/historystore"
	"pax-connect/daemon/internal/stats"
)

// cubeWindowKey identifies a hot aggregate QueryTraffic view cached in TrafficCube.
type cubeWindowKey struct {
	window            string
	dimension         string
	direction         string
	groupApplications bool
}

// cubeStamp is the version vector that validates an immutable RCU snapshot.
type cubeStamp struct {
	dayKey             string
	trafficRevision    uint64
	trafficDeletionGen uint64
	logDeletionGen     uint64
	clearGen           uint64
	summaryGen         string
	logPartial         bool
	logErrorCode       string
	liveMark           historystore.Cursor
	liveKnown          bool
	collectionState    string
	partial            bool
}

func (s cubeStamp) matchesWindow(other cubeStamp, window string) bool {
	if s.dayKey != other.dayKey ||
		s.trafficRevision != other.trafficRevision ||
		s.trafficDeletionGen != other.trafficDeletionGen ||
		s.logDeletionGen != other.logDeletionGen ||
		s.clearGen != other.clearGen ||
		s.summaryGen != other.summaryGen ||
		s.logPartial != other.logPartial ||
		s.logErrorCode != other.logErrorCode ||
		s.partial != other.partial {
		return false
	}
	if window == "yesterday" {
		return true
	}
	return s.liveMark == other.liveMark &&
		s.liveKnown == other.liveKnown &&
		s.collectionState == other.collectionState
}

// trafficTodayCache is the RCU immutable snapshot for Controller.trafficToday().
type trafficTodayCache struct {
	dayKey             string
	trafficRevision    uint64
	trafficDeletionGen uint64
	clearGen           uint64
	liveMark           historystore.Cursor
	liveKnown          bool
	upload             uint64
	download           uint64
	direct             uint64
	proxied            uint64
	unclassified       uint64
	blocked            uint64
	partial            bool
	collectionState    string
}

func (s *trafficTodayCache) matches(dayKey string, meta historyMetadata, liveMark historystore.Cursor, liveKnown bool) bool {
	return s != nil &&
		s.dayKey == dayKey &&
		s.trafficRevision == meta.TrafficRevision &&
		s.trafficDeletionGen == meta.TrafficDeletionGeneration &&
		s.clearGen == meta.ClearGeneration &&
		s.liveMark == liveMark &&
		s.liveKnown == liveKnown
}

// trafficCubeEntry is an immutable precomputed QueryTraffic window snapshot.
type trafficCubeEntry struct {
	stamp         cubeStamp
	read          *historyRead
	outputRows    []*pb.TrafficRow
	outputUnknown *pb.TrafficRow
	outputDNS     *pb.TrafficRow
}

type recentRingKey struct {
	dimension string
	object    string
	route     string
	direction string
	anyExit   bool
}

type recentResponseEntry struct {
	key string
	at  time.Time
	ms  uint64
}

type recentRingSlot struct {
	seeded     bool
	seededFrom time.Time
	ring       stats.RingBuffer[recentResponseEntry]
}

// trafficCube provides lock-free RCU snapshots for hot traffic queries and an
// in-memory 20-slot ring buffer per object for recent latency responses.
type trafficCube struct {
	today   atomic.Pointer[trafficTodayCache]
	windows atomic.Pointer[map[cubeWindowKey]*trafficCubeEntry]
	winMu   sync.Mutex // serializes copy-on-write map swaps only

	recentMu       sync.RWMutex
	recentDelGen   uint64
	recentClearGen uint64
	recentRings    map[recentRingKey]*recentRingSlot
}

func newTrafficCube() *trafficCube {
	tc := &trafficCube{
		recentRings: make(map[recentRingKey]*recentRingSlot),
	}
	empty := make(map[cubeWindowKey]*trafficCubeEntry)
	tc.windows.Store(&empty)
	return tc
}

func cubeDayKey(now time.Time) string {
	return now.In(time.Local).Format("2006-01-02 MST -0700")
}

func (c *Controller) currentLiveStamp() (historystore.Cursor, bool) {
	live := c.liveView.Load()
	if live == nil {
		return historystore.Cursor{}, false
	}
	live.mu.RLock()
	mark := live.mark
	known := live.collecting && live.seeded
	live.mu.RUnlock()
	return mark, known
}

func (c *Controller) currentCubeStamp(now time.Time) cubeStamp {
	trafficMeta := c.publishedTrafficMeta()
	logMeta, _ := c.logStateSnapshot()
	liveMark, liveKnown := c.currentLiveStamp()
	clearGen := trafficMeta.ClearGeneration
	if logMeta.ClearGeneration > clearGen {
		clearGen = logMeta.ClearGeneration
	}
	return cubeStamp{
		dayKey:             cubeDayKey(now),
		trafficRevision:    trafficMeta.TrafficRevision,
		trafficDeletionGen: trafficMeta.TrafficDeletionGeneration,
		logDeletionGen:     logMeta.LogDeletionGeneration,
		clearGen:           clearGen,
		summaryGen:         logMeta.SummaryGeneration,
		logPartial:         logMeta.Partial,
		logErrorCode:       logMeta.ErrorCode,
		liveMark:           liveMark,
		liveKnown:          liveKnown,
		collectionState:    trafficMeta.Collection,
		partial:            trafficMeta.Partial,
	}
}

func (tc *trafficCube) lookupWindow(key cubeWindowKey, stamp cubeStamp) *trafficCubeEntry {
	m := tc.windows.Load()
	if m == nil {
		return nil
	}
	entry := (*m)[key]
	if entry == nil || !entry.stamp.matchesWindow(stamp, key.window) {
		return nil
	}
	return entry
}

func (tc *trafficCube) storeWindow(key cubeWindowKey, entry *trafficCubeEntry) {
	tc.winMu.Lock()
	defer tc.winMu.Unlock()
	old := tc.windows.Load()
	next := make(map[cubeWindowKey]*trafficCubeEntry, len(*old)+1)
	for k, v := range *old {
		if k != key && v.stamp.dayKey == entry.stamp.dayKey && v.stamp.clearGen == entry.stamp.clearGen {
			next[k] = v
		}
	}
	next[key] = entry
	tc.windows.Store(&next)
}

func (tc *trafficCube) invalidateAll() {
	tc.today.Store(nil)
	tc.winMu.Lock()
	empty := make(map[cubeWindowKey]*trafficCubeEntry)
	tc.windows.Store(&empty)
	tc.winMu.Unlock()
	tc.recentMu.Lock()
	clear(tc.recentRings)
	tc.recentMu.Unlock()
}

// observeBatch folds live flow observations into the in-memory recent-response rings.
func (tc *trafficCube) observeBatch(batch config.ObservationBatch, logDelGen, clearGen uint64) {
	if len(batch.Records) == 0 {
		return
	}
	tc.recentMu.Lock()
	defer tc.recentMu.Unlock()
	if tc.recentDelGen != logDelGen || tc.recentClearGen != clearGen {
		clear(tc.recentRings)
		tc.recentDelGen = logDelGen
		tc.recentClearGen = clearGen
	}
	for _, o := range batch.Records {
		if o.Flow == nil || o.Flow.StartedAt.IsZero() {
			continue
		}
		ms, known := config.FlowLatency(*o.Flow)
		if !known {
			continue
		}
		entry := recentResponseEntry{key: o.Flow.Key, at: o.Flow.StartedAt, ms: ms}
		for _, id := range aggregateIdentities(*o.Flow) {
			tc.pushRecentLocked(recentRingKey{
				dimension: id.Dimension,
				object:    id.Object,
				route:     id.Route,
				direction: id.Direction,
			}, entry)
			if id.Dimension == "application" {
				tc.pushRecentLocked(recentRingKey{
					dimension: "application",
					object:    id.Object,
					anyExit:   true,
				}, entry)
			}
			if id.Dimension == "unknown" || id.Dimension == "dns" {
				tc.pushRecentLocked(recentRingKey{
					dimension: id.Dimension,
					object:    id.Object,
					anyExit:   true,
				}, entry)
			}
		}
	}
}

func (tc *trafficCube) pushRecentLocked(k recentRingKey, e recentResponseEntry) {
	slot := tc.recentRings[k]
	if slot == nil {
		if len(tc.recentRings) >= 4096 {
			return
		}
		slot = &recentRingSlot{}
		tc.recentRings[k] = slot
	}
	if n := slot.ring.Len(); n > 0 && slot.ring.At(n-1).key == e.key {
		return
	}
	slot.ring.Push(e)
}

func (tc *trafficCube) seedRecent(f historystore.ColumnTrafficFilter, points []*pb.TrafficResponsePoint, logDelGen, clearGen uint64) {
	if f.DNSGroupID != "" || f.Buckets != nil || (f.Direction != "" && f.Direction != "all") {
		return
	}
	k := recentKeyFromFilter(f)
	tc.recentMu.Lock()
	defer tc.recentMu.Unlock()
	if tc.recentDelGen != logDelGen || tc.recentClearGen != clearGen {
		clear(tc.recentRings)
		tc.recentDelGen = logDelGen
		tc.recentClearGen = clearGen
	}
	slot := tc.recentRings[k]
	if slot == nil {
		if len(tc.recentRings) >= 4096 {
			return
		}
		slot = &recentRingSlot{}
		tc.recentRings[k] = slot
	}
	if slot.seeded && !f.From.Before(slot.seededFrom) {
		return
	}
	slot.ring.Reset()
	for _, p := range points {
		slot.ring.Push(recentResponseEntry{key: p.ConnectionKey, at: p.StartedAt.AsTime(), ms: p.Milliseconds})
	}
	slot.seeded = true
	slot.seededFrom = f.From
}

func (tc *trafficCube) recentForFilter(f historystore.ColumnTrafficFilter, logDelGen, clearGen uint64) ([]*pb.TrafficResponsePoint, bool) {
	if f.DNSGroupID != "" || f.Buckets != nil || (f.Direction != "" && f.Direction != "all") {
		return nil, false
	}
	k := recentKeyFromFilter(f)
	tc.recentMu.RLock()
	defer tc.recentMu.RUnlock()
	if tc.recentDelGen != logDelGen || tc.recentClearGen != clearGen {
		return nil, false
	}
	slot := tc.recentRings[k]
	if slot == nil {
		return nil, false
	}
	n := slot.ring.Len()
	full := n == stats.RingBufferCap && slot.ring.At(0).at.After(f.From)
	if !full && (!slot.seeded || f.From.Before(slot.seededFrom)) {
		return nil, false
	}
	var out []*pb.TrafficResponsePoint
	for i := 0; i < n; i++ {
		e := slot.ring.At(i)
		if e.at.After(f.From) && !e.at.After(f.Until) {
			out = append(out, &pb.TrafficResponsePoint{
				ConnectionKey: e.key,
				StartedAt:     timestamppb.New(e.at),
				Milliseconds:  e.ms,
			})
		}
	}
	return out, true
}

func recentKeyFromFilter(f historystore.ColumnTrafficFilter) recentRingKey {
	anyExit := f.AnyExit || f.Dimension == "dns" || f.Dimension == "unknown"
	k := recentRingKey{
		dimension: f.Dimension,
		object:    f.Object,
		anyExit:   anyExit,
	}
	if !anyExit {
		k.route = f.Route
		k.direction = f.MemberDirection
	}
	return k
}

func isCubeHotQuery(q *pb.TrafficQuery) bool {
	if q.ReadToken != "" || q.Cursor != "" || q.Search != "" || q.Until != nil {
		return false
	}
	switch q.Window {
	case "today", "yesterday", "week", "month":
		return true
	default:
		return false
	}
}

func (c *Controller) queryTrafficFromCube(ctx context.Context, q *pb.TrafficQuery) (*pb.TrafficPage, bool, error) {
	if c.trafficCube == nil || !isCubeHotQuery(q) {
		return nil, false, nil
	}
	now := c.now()
	stamp := c.currentCubeStamp(now)
	key := cubeWindowKey{
		window:            q.Window,
		dimension:         q.Dimension,
		direction:         q.Direction,
		groupApplications: q.GroupApplications,
	}
	entry := c.trafficCube.lookupWindow(key, stamp)
	if entry == nil {
		return nil, false, nil
	}
	if entry.read.columnSnapshot != nil && (!entry.read.columnSnapshot.Valid() || entry.read.columnSnapshot.Removed() || !entry.read.columnSnapshot.IsCurrent()) {
		return nil, false, nil
	}
	// Shallow clone the read shell so each RPC gets its own readToken lifecycle
	// without copying the immutable row/trend slices, while preserving the frozen MVCC snapshot.
	shell := *entry.read
	start, end, err := historyBoundPage("", len(entry.read.rows), int(q.Limit), 100, shell.signature)
	if err != nil {
		return nil, true, err
	}
	if end > len(entry.outputRows) {
		return nil, false, nil
	}
	token, err := c.readTokens.save(&shell)
	if err != nil {
		return nil, true, err
	}
	items := make([]*pb.TrafficRow, end-start)
	copy(items, entry.outputRows[start:end])
	out := &pb.TrafficPage{
		UnknownSource:           entry.outputUnknown,
		DnsSummary:              entry.outputDNS,
		Items:                   items,
		ReadToken:               token,
		NextCursor:              historyBoundNext(end, len(entry.read.rows), shell.signature),
		AsOf:                    timestamppb.New(shell.at),
		From:                    timestamppb.New(shell.from),
		Upload:                  shell.upload,
		Download:                shell.download,
		Connections:             shell.connections,
		SystemUpload:            shell.systemUpload,
		SystemDownload:          shell.systemDownload,
		OtherProcessUpload:      shell.otherProcessUpload,
		OtherProcessDownload:    shell.otherProcessDownload,
		OtherProcessConnections: shell.otherProcessConnections,
		Trend:                   shell.trend,
		History:                 aggregateHistoryState(&shell),
		Window:                  shell.window,
		TotalRows:               uint64(len(entry.read.rows)),
	}
	return out, true, nil
}

func (c *Controller) publishTrafficCubeWindow(q *pb.TrafficQuery, r *historyRead, outputRows []*pb.TrafficRow, unknown, dns *pb.TrafficRow) {
	if c.trafficCube == nil || !isCubeHotQuery(q) || r == nil || !r.aggregate || r.recentResponsesError != "" {
		return
	}
	now := c.now()
	stamp := c.currentCubeStamp(now)
	key := cubeWindowKey{
		window:            q.Window,
		dimension:         q.Dimension,
		direction:         q.Direction,
		groupApplications: q.GroupApplications,
	}
	frozen := *r
	rowsCopy := make([]*pb.TrafficRow, len(outputRows))
	copy(rowsCopy, outputRows)
	entry := &trafficCubeEntry{
		stamp:         stamp,
		read:          &frozen,
		outputRows:    rowsCopy,
		outputUnknown: unknown,
		outputDNS:     dns,
	}
	c.trafficCube.storeWindow(key, entry)
}

func sameTrafficCounters(a, b *pb.TrafficSnapshot) bool {
	if a == nil || b == nil {
		return a == b
	}
	return a.UploadBytes == b.UploadBytes &&
		a.DownloadBytes == b.DownloadBytes &&
		a.DirectBytes == b.DirectBytes &&
		a.ProxiedBytes == b.ProxiedBytes &&
		a.UnclassifiedBytes == b.UnclassifiedBytes &&
		a.ActiveConnections == b.ActiveConnections &&
		a.ActiveConnectionsKnown == b.ActiveConnectionsKnown &&
		a.UploadBps == b.UploadBps &&
		a.DownloadBps == b.DownloadBps &&
		a.BlockedCount == b.BlockedCount &&
		a.Partial == b.Partial &&
		a.CollectionState == b.CollectionState
}

func (c *Controller) trafficTodayCached(ctx context.Context) (*pb.TrafficSnapshot, error) {
	now := c.now()
	if c.trafficCube != nil {
		dayKey := cubeDayKey(now)
		trafficMeta := c.publishedTrafficMeta()
		liveMark, liveKnown := c.currentLiveStamp()
		if cached := c.trafficCube.today.Load(); cached.matches(dayKey, trafficMeta, liveMark, liveKnown) {
			out := &pb.TrafficSnapshot{
				AsOf:              timestamppb.New(now.UTC().Truncate(time.Second)),
				UploadBytes:       cached.upload,
				DownloadBytes:     cached.download,
				DirectBytes:       cached.direct,
				ProxiedBytes:      cached.proxied,
				UnclassifiedBytes: cached.unclassified,
				BlockedCount:      cached.blocked,
				Partial:           cached.partial,
				CollectionState:   cached.collectionState,
			}
			applyLiveTrafficSnapshot(out, c.liveView.Load(), now)
			return out, nil
		}
	}
	out, err := c.computeTrafficToday(ctx, now)
	if err != nil {
		return nil, err
	}
	if c.trafficCube != nil {
		trafficMeta := c.publishedTrafficMeta()
		liveMark, liveKnown := c.currentLiveStamp()
		c.trafficCube.today.Store(&trafficTodayCache{
			dayKey:             cubeDayKey(now),
			trafficRevision:    trafficMeta.TrafficRevision,
			trafficDeletionGen: trafficMeta.TrafficDeletionGeneration,
			clearGen:           trafficMeta.ClearGeneration,
			liveMark:           liveMark,
			liveKnown:          liveKnown,
			upload:             out.UploadBytes,
			download:           out.DownloadBytes,
			direct:             out.DirectBytes,
			proxied:            out.ProxiedBytes,
			unclassified:       out.UnclassifiedBytes,
			blocked:            out.BlockedCount,
			partial:            out.Partial,
			collectionState:    out.CollectionState,
		})
	}
	return out, nil
}
