package controller

import (
	"strconv"
	"strings"
	"sync"
	"time"

	"google.golang.org/protobuf/proto"

	pb "pax-connect/daemon/gen/proto/paxv1"
	"pax-connect/daemon/internal/historystore"
)

const (
	logHotMaxPages   = 64
	logHotMaxObjects = 64
)

type logHotVersion struct {
	logsRevision   uint64
	commitSerial   uint64
	deletionGen    uint64
	summaryGen     string
	journalGen     string
	clearGen       uint64
	collection     string
	retentionHours int
	partial        bool
	errorCode      string
}

func makeLogHotVersion(m historystore.LogsMeta, collection string, commitSerial uint64) logHotVersion {
	return logHotVersion{
		logsRevision:   m.LogsRevision,
		commitSerial:   commitSerial,
		deletionGen:    m.LogDeletionGeneration,
		summaryGen:     m.SummaryGeneration,
		journalGen:     m.JournalGeneration,
		clearGen:       m.ClearGeneration,
		collection:     collection,
		retentionHours: m.RetentionHours,
		partial:        m.Partial,
		errorCode:      m.ErrorCode,
	}
}

// makeOpLogHotVersion decouples operations/problems caching from high-frequency activity traffic
// writes and unrelated rolling retention prunes strictly before the query start.
func makeOpLogHotVersion(m historystore.LogsMeta, collection string, nonActivitySerial uint64, scopedSafe bool) logHotVersion {
	delGen := m.LogDeletionGeneration
	if scopedSafe {
		delGen = 0
	}
	return logHotVersion{
		commitSerial:   nonActivitySerial,
		deletionGen:    delGen,
		summaryGen:     m.SummaryGeneration,
		journalGen:     m.JournalGeneration,
		clearGen:       m.ClearGeneration,
		collection:     collection,
		retentionHours: m.RetentionHours,
		partial:        m.Partial,
		errorCode:      m.ErrorCode,
	}
}

// logHotCache is a bounded in-memory hot cache keyed by committed logs.db metadata version.
// Any write, clear, retention prune, or collection-state transition atomically invalidates it.
type logHotCache struct {
	mu        sync.RWMutex
	version   logHotVersion
	pages     map[string]*pb.LogPage
	objects   map[string]*pb.LogObjectPage
	opVersion logHotVersion
	opPages   map[string]*pb.LogPage
	rollup    *historystore.ColumnRollup
	buildDone chan struct{}
}

func newLogHotCache() *logHotCache {
	return &logHotCache{
		pages:   make(map[string]*pb.LogPage, 16),
		objects: make(map[string]*pb.LogObjectPage, 16),
		opPages: make(map[string]*pb.LogPage, 8),
	}
}

func (h *logHotCache) invalidate(meta historystore.LogsMeta) {
	if h == nil {
		return
	}
	h.mu.Lock()
	h.version = logHotVersion{}
	clear(h.pages)
	clear(h.objects)
	// Hard-drop the rollup ONLY on explicit user ClearLogs / library rebuild (ClearGeneration,
	// SummaryGeneration, JournalGeneration). Routine time-prefix retention pruning (LogDeletionGeneration)
	// and appends (LogsRevision) stay stale-while-revalidate because ColumnRollup already enforces Cutoff.
	if h.rollup != nil && (h.rollup.Meta.ClearGeneration != meta.ClearGeneration ||
		h.rollup.Meta.SummaryGeneration != meta.SummaryGeneration ||
		h.rollup.Meta.JournalGeneration != meta.JournalGeneration) {
		h.rollup = nil
	}
	h.mu.Unlock()
}

func (h *logHotCache) getRollup(meta historystore.LogsMeta) (*historystore.ColumnRollup, bool) {
	if h == nil {
		return nil, false
	}
	h.mu.RLock()
	r := h.rollup
	h.mu.RUnlock()
	if r == nil {
		return nil, false
	}
	if r.Meta.ClearGeneration != meta.ClearGeneration ||
		r.Meta.SummaryGeneration != meta.SummaryGeneration ||
		r.Meta.JournalGeneration != meta.JournalGeneration {
		return nil, false
	}
	stale := r.Meta.LogsRevision != meta.LogsRevision || r.Meta.LogDeletionGeneration != meta.LogDeletionGeneration
	return r, stale
}

func (h *logHotCache) setRollup(r *historystore.ColumnRollup) {
	if h == nil || r == nil {
		return
	}
	h.mu.Lock()
	h.rollup = r
	h.mu.Unlock()
}

// beginOrWaitRollup implements singleflight: the first caller receives (true, nil) and must call
// finishRollupBuild() when done; concurrent callers receive (false, waitCh) so they wait for the
// in-flight load instead of falling back to a 5s full-table slow scan.
func (h *logHotCache) beginOrWaitRollup() (leader bool, wait <-chan struct{}) {
	if h == nil {
		return false, nil
	}
	h.mu.Lock()
	if h.buildDone != nil {
		ch := h.buildDone
		h.mu.Unlock()
		return false, ch
	}
	h.buildDone = make(chan struct{})
	h.mu.Unlock()
	return true, nil
}

func (h *logHotCache) finishRollupBuild() {
	if h == nil {
		return
	}
	h.mu.Lock()
	if h.buildDone != nil {
		close(h.buildDone)
		h.buildDone = nil
	}
	h.mu.Unlock()
}

func (h *logHotCache) getPage(ver logHotVersion, key string) (*pb.LogPage, bool) {
	if h == nil || key == "" {
		return nil, false
	}
	h.mu.RLock()
	if h.version != ver {
		h.mu.RUnlock()
		return nil, false
	}
	p, ok := h.pages[key]
	h.mu.RUnlock()
	if !ok || p == nil {
		return nil, false
	}
	return proto.Clone(p).(*pb.LogPage), true
}

func (h *logHotCache) putPage(ver logHotVersion, key string, page *pb.LogPage) {
	if h == nil || key == "" || page == nil {
		return
	}
	cloned := proto.Clone(page).(*pb.LogPage)
	h.mu.Lock()
	if h.version != ver {
		h.version = ver
		clear(h.pages)
		clear(h.objects)
	}
	if len(h.pages) >= logHotMaxPages {
		clear(h.pages)
	}
	h.pages[key] = cloned
	h.mu.Unlock()
}

func (h *logHotCache) getOpPage(ver logHotVersion, key string) (*pb.LogPage, bool) {
	if h == nil || key == "" {
		return nil, false
	}
	h.mu.RLock()
	if h.opVersion != ver {
		h.mu.RUnlock()
		return nil, false
	}
	p, ok := h.opPages[key]
	h.mu.RUnlock()
	if !ok || p == nil {
		return nil, false
	}
	return proto.Clone(p).(*pb.LogPage), true
}

func (h *logHotCache) putOpPage(ver logHotVersion, key string, page *pb.LogPage) {
	if h == nil || key == "" || page == nil {
		return
	}
	cloned := proto.Clone(page).(*pb.LogPage)
	h.mu.Lock()
	if h.opVersion != ver {
		h.opVersion = ver
		clear(h.opPages)
	}
	if len(h.opPages) >= logHotMaxPages {
		clear(h.opPages)
	}
	h.opPages[key] = cloned
	h.mu.Unlock()
}

func (h *logHotCache) getObjects(ver logHotVersion, key string) (*pb.LogObjectPage, bool) {
	if h == nil || key == "" {
		return nil, false
	}
	h.mu.RLock()
	if h.version != ver {
		h.mu.RUnlock()
		return nil, false
	}
	p, ok := h.objects[key]
	h.mu.RUnlock()
	if !ok || p == nil {
		return nil, false
	}
	return proto.Clone(p).(*pb.LogObjectPage), true
}

func (h *logHotCache) putObjects(ver logHotVersion, key string, page *pb.LogObjectPage) {
	if h == nil || key == "" || page == nil {
		return
	}
	cloned := proto.Clone(page).(*pb.LogObjectPage)
	h.mu.Lock()
	if h.version != ver {
		h.version = ver
		clear(h.pages)
		clear(h.objects)
	}
	if len(h.objects) >= logHotMaxObjects {
		clear(h.objects)
	}
	h.objects[key] = cloned
	h.mu.Unlock()
}

func bucketTime(t time.Time, bucketSec int64) int64 {
	if t.IsZero() {
		return 0
	}
	return t.Unix() / bucketSec
}

func logHotQueryKey(q *pb.LogQuery, now time.Time) string {
	// Skip caching advanced criteria queries to keep memory bounded and exact.
	if q == nil || hasLogCriteria(q.GetCriteria()) || q.ConnectionKey != "" || q.ProblemId != "" {
		return ""
	}
	from := now.Add(-24 * time.Hour)
	until := now
	if q.From != nil {
		from = q.From.AsTime()
	}
	if q.Until != nil {
		until = q.Until.AsTime()
	}
	// If the caller asks for an exact historical cutoff far in the past, use 1s granularity;
	// for rolling live windows (within 3s of now), bucket at 5s; for fixed-start operations/problems
	// windows (e.g. dashboard "from=today 00:00, until=now"), key by exact start + "now" so hits
	// stay 100% in-memory until an actual operation/problem write or clear advances the version.
	liveFixedSummary := (q.View == "operations" || q.View == "problems") &&
		q.From != nil && now.Sub(until).Abs() <= 3*time.Second && until.Sub(from) >= 5*time.Minute
	bucket := int64(1)
	if !liveFixedSummary && now.Sub(until).Abs() <= 3*time.Second {
		bucket = 5
	}
	var b strings.Builder
	b.Grow(128)
	b.WriteString(q.View)
	b.WriteByte('|')
	b.WriteString(q.Scope)
	b.WriteByte('|')
	b.WriteString(q.Dimension)
	b.WriteByte('|')
	b.WriteString(q.ObjectId)
	b.WriteByte('|')
	b.WriteString(q.Level)
	b.WriteByte('|')
	b.WriteString(q.Quick)
	b.WriteByte('|')
	b.WriteString(q.RouteId)
	b.WriteByte('|')
	b.WriteString(q.Search)
	b.WriteByte('|')
	b.WriteString(q.ReadToken)
	b.WriteByte('|')
	b.WriteString(q.Cursor)
	b.WriteByte('|')
	b.WriteString(strconv.FormatUint(uint64(q.Limit), 10))
	b.WriteByte('|')
	if q.IncludeDns {
		b.WriteByte('1')
	} else {
		b.WriteByte('0')
	}
	if q.ApplicationWorkbenchPage {
		b.WriteByte('1')
	} else {
		b.WriteByte('0')
	}
	b.WriteByte('|')
	if liveFixedSummary {
		b.WriteString(strconv.FormatInt(from.Unix(), 10))
		b.WriteString(":now")
	} else {
		b.WriteString(strconv.FormatInt(bucketTime(from, bucket), 10))
		b.WriteByte(':')
		b.WriteString(strconv.FormatInt(bucketTime(until, bucket), 10))
	}
	return b.String()
}
