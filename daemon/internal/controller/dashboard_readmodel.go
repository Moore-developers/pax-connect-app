package controller

import (
	"sort"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"google.golang.org/protobuf/proto"
	"google.golang.org/protobuf/types/known/timestamppb"

	pb "pax-connect/daemon/gen/proto/paxv1"
	"pax-connect/daemon/internal/config"
	"pax-connect/daemon/internal/historystore"
)

const (
	dashReadModelMaxApps     = 256
	dashReadModelMaxDomains  = 2048
	dashReadModelMaxSystems  = 128
	dashReadModelTopLimit    = 15
	dashReadModelMaxLogs     = 20
	dashReadModelPushWindow  = 250 * time.Millisecond
	dashReadModelSnapCadence = 15 * time.Second
)

// dashboardReadModel is the single authoritative in-memory CQRS projection for P01 Dashboard.
// Hot reads are lock-free (atomic.Pointer) with zero SQLite queries and zero readTokenCache coupling.
type dashboardReadModel struct {
	mu             sync.Mutex
	now            func() time.Time
	dayKey         string
	epoch          uint64
	hydrated       bool
	clearGen       uint64
	seenSeq        historystore.Cursor
	apps           map[string]*pb.TrafficRow
	domains        map[string]*pb.TrafficRow
	systems        map[string]*pb.TrafficRow
	recentOps      []*pb.ProductLog
	recentProblems []*pb.ProductLog
	monthUpload    uint64
	monthDownload  uint64
	monthProxied   uint64
	monthDirect    uint64
	monthBlocked   uint64
	monthKnown     bool
	todayUpload    uint64
	todayDownload  uint64
	todayProxied   uint64
	todayDirect    uint64
	todayBlocked   uint64
	activeConns    uint32
	todayKnown     bool
	unknownSource  *pb.TrafficRow
	dnsSummary     *pb.TrafficRow
	totalApps      uint64
	totalDomains   uint64
	totalSystems   uint64
	systemUpload   uint64
	systemDownload uint64
	otherUpload    uint64
	otherDownload  uint64
	otherConns     uint64
	dirty          bool

	published atomic.Pointer[pb.DashboardDigest]
	wake      chan struct{}
}

func newDashboardReadModel() *dashboardReadModel {
	m := &dashboardReadModel{
		now:     time.Now,
		apps:    make(map[string]*pb.TrafficRow, 32),
		domains: make(map[string]*pb.TrafficRow, 64),
		systems: make(map[string]*pb.TrafficRow, 16),
		wake:    make(chan struct{}, 1),
	}
	m.dayKey = cubeDayKey(m.now())
	return m
}

func (m *dashboardReadModel) current() *pb.DashboardDigest {
	if m == nil {
		return nil
	}
	return m.published.Load()
}

func (m *dashboardReadModel) poke() {
	if m == nil {
		return
	}
	select {
	case m.wake <- struct{}{}:
	default:
	}
}

func (m *dashboardReadModel) ensureDayLocked(now time.Time) {
	key := cubeDayKey(now)
	if m.dayKey == key {
		return
	}
	m.dayKey = key
	clear(m.apps)
	clear(m.domains)
	clear(m.systems)
	m.recentOps = m.recentOps[:0]
	m.recentProblems = m.recentProblems[:0]
	m.todayUpload = 0
	m.todayDownload = 0
	m.todayProxied = 0
	m.todayDirect = 0
	m.todayBlocked = 0
	m.activeConns = 0
	m.unknownSource = nil
	m.dnsSummary = nil
	m.totalApps = 0
	m.totalDomains = 0
	m.totalSystems = 0
	m.systemUpload = 0
	m.systemDownload = 0
	m.otherUpload = 0
	m.otherDownload = 0
	m.otherConns = 0
	m.dirty = true
}

// SeedFromSnapshot adopts a CRC32-verified dashboard.snap immediately at boot (<0.5ms)
// before Stage-1 SQLite databases finish opening.
func (m *dashboardReadModel) SeedFromSnapshot(d *pb.DashboardDigest) bool {
	if m == nil || d == nil {
		return false
	}
	now := m.now()
	today := cubeDayKey(now)
	if d.DayKey != today {
		return false
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.hydrated {
		return false
	}
	m.dayKey = today
	seedRowMap(m.apps, d.TopApplications, dashReadModelMaxApps)
	seedRowMap(m.domains, d.TopDomains, dashReadModelMaxDomains)
	seedRowMap(m.systems, d.TopSystems, dashReadModelMaxSystems)
	m.recentOps = cloneProductLogs(d.RecentOperations, dashReadModelMaxLogs)
	m.recentProblems = cloneProductLogs(d.RecentProblems, dashReadModelMaxLogs)
	m.monthUpload = d.MonthUploadBytes
	m.monthDownload = d.MonthDownloadBytes
	m.monthProxied = d.MonthProxiedBytes
	m.monthDirect = d.MonthDirectBytes
	m.monthBlocked = d.MonthBlockedCount
	m.monthKnown = d.MonthKnown
	m.todayUpload = d.TodayUploadBytes
	m.todayDownload = d.TodayDownloadBytes
	m.todayProxied = d.TodayProxiedBytes
	m.todayDirect = d.TodayDirectBytes
	m.todayBlocked = d.TodayBlockedCount
	m.activeConns = d.ActiveConnections
	m.todayKnown = d.TodayKnown
	if d.UnknownSource != nil {
		m.unknownSource = proto.Clone(d.UnknownSource).(*pb.TrafficRow)
	}
	if d.DnsSummary != nil {
		m.dnsSummary = proto.Clone(d.DnsSummary).(*pb.TrafficRow)
	}
	m.totalApps = d.TotalApplications
	m.totalDomains = d.TotalDomains
	m.totalSystems = d.TotalSystems
	m.systemUpload = d.SystemUpload
	m.systemDownload = d.SystemDownload
	m.otherUpload = d.OtherProcessUpload
	m.otherDownload = d.OtherProcessDownload
	m.otherConns = d.OtherProcessConnections
	if d.Epoch > m.epoch {
		m.epoch = d.Epoch
	}
	snap := m.buildDigestLocked(now)
	m.published.Store(snap)
	return true
}

type dashboardHydratePatch struct {
	apps          []*pb.TrafficRow
	appsTotal     uint64
	unknownSource *pb.TrafficRow
	systemUp      uint64
	systemDown    uint64
	otherUp       uint64
	otherDown     uint64
	otherConns    uint64
	appsOK        bool
	domains       []*pb.TrafficRow
	domainsTotal  uint64
	domainsOK     bool
	systems       []*pb.TrafficRow
	systemsTotal  uint64
	dnsSummary    *pb.TrafficRow
	systemsOK     bool
	ops           []*pb.ProductLog
	opsOK         bool
	problems      []*pb.ProductLog
	problemsOK    bool
	monthUp       uint64
	monthDown     uint64
	monthProxy    uint64
	monthDir      uint64
	monthBlock    uint64
	monthOK       bool
	todayUp       uint64
	todayDown     uint64
	todayProxy    uint64
	todayDir      uint64
	todayBlock    uint64
	activeConns   uint32
	todayOK       bool
	complete      bool
}

// Hydrate replaces the in-memory maps with exact SQLite aggregates once Stage-1 is ready.
func (m *dashboardReadModel) Hydrate(
	now time.Time,
	apps, domains, systems []*pb.TrafficRow,
	ops, problems []*pb.ProductLog,
	monthUp, monthDown, monthProxied, monthDirect, monthBlocked uint64,
	monthKnown bool,
) *pb.DashboardDigest {
	return m.HydratePartial(now, dashboardHydratePatch{
		apps: apps, appsOK: true,
		domains: domains, domainsOK: true,
		systems: systems, systemsOK: true,
		ops: ops, opsOK: true,
		problems: problems, problemsOK: true,
		monthUp: monthUp, monthDown: monthDown, monthProxy: monthProxied,
		monthDir: monthDirect, monthBlock: monthBlocked, monthOK: monthKnown,
		complete: true,
	})
}

// HydratePartial merges only the slices that succeeded without wiping previously seeded data,
// and only marks hydrated=true once all required slices succeed.
func (m *dashboardReadModel) HydratePartial(now time.Time, p dashboardHydratePatch) *pb.DashboardDigest {
	if m == nil {
		return nil
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	m.dayKey = cubeDayKey(now)
	if p.appsOK {
		clear(m.apps)
		seedRowMap(m.apps, p.apps, dashReadModelMaxApps)
		m.totalApps = max(p.appsTotal, uint64(len(m.apps)))
		if p.unknownSource != nil {
			m.unknownSource = proto.Clone(p.unknownSource).(*pb.TrafficRow)
		} else {
			m.unknownSource = nil
		}
		m.systemUpload = p.systemUp
		m.systemDownload = p.systemDown
		m.otherUpload = p.otherUp
		m.otherDownload = p.otherDown
		m.otherConns = p.otherConns
	}
	if p.domainsOK {
		clear(m.domains)
		seedRowMap(m.domains, p.domains, dashReadModelMaxDomains)
		m.totalDomains = max(p.domainsTotal, uint64(len(m.domains)))
	}
	if p.systemsOK {
		clear(m.systems)
		seedRowMap(m.systems, p.systems, dashReadModelMaxSystems)
		m.totalSystems = max(p.systemsTotal, uint64(len(m.systems)))
		if p.dnsSummary != nil {
			m.dnsSummary = proto.Clone(p.dnsSummary).(*pb.TrafficRow)
		} else {
			m.dnsSummary = nil
		}
	}
	if p.opsOK {
		m.recentOps = cloneProductLogs(p.ops, dashReadModelMaxLogs)
	}
	if p.problemsOK {
		m.recentProblems = cloneProductLogs(p.problems, dashReadModelMaxLogs)
	}
	if p.monthOK {
		m.monthUpload = p.monthUp
		m.monthDownload = p.monthDown
		m.monthProxied = p.monthProxy
		m.monthDirect = p.monthDir
		m.monthBlocked = p.monthBlock
		m.monthKnown = true
	}
	if p.todayOK {
		m.todayUpload = p.todayUp
		m.todayDownload = p.todayDown
		m.todayProxied = p.todayProxy
		m.todayDirect = p.todayDir
		m.todayBlocked = p.todayBlock
		m.activeConns = p.activeConns
		m.todayKnown = true
	}
	if p.complete {
		m.hydrated = true
	}
	m.dirty = false
	m.epoch++
	snap := m.buildDigestLocked(now)
	m.published.Store(snap)
	return snap
}

// ObserveBatch folds live core observations in O(1) memory with sequence deduplication
// and bounded Heavy-Hitter caps (hard ceiling <= 4 MB).
func (m *dashboardReadModel) ObserveBatch(batch config.ObservationBatch, now time.Time, userApps []config.RoutingApplication) bool {
	if m == nil || len(batch.Records) == 0 {
		return false
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	m.ensureDayLocked(now)
	changed := false
	for _, o := range batch.Records {
		if batch.Session != "" && o.Session == batch.Session {
			if m.seenSeq.Session == batch.Session && o.Sequence <= m.seenSeq.Seq {
				continue
			}
			m.seenSeq = historystore.Cursor{Session: batch.Session, Seq: o.Sequence}
		}
		if o.Flow == nil {
			continue
		}
		f := *o.Flow
		// DNS control / hijack flows belong to dns_summary, never to user app/domain/system traffic rows.
		if config.IsDNSControl(f) || f.Direction == "dns" {
			continue
		}
		atMs := o.At.UnixMilli()
		if atMs <= 0 {
			atMs = now.UnixMilli()
		}
		isStart := o.Kind == "started" || o.Kind == "flow_open"
		isRejected := o.Kind == "rejected" || f.Direction == "blocked"
		ms, latKnown := config.FlowLatency(f)
		dir := f.Direction
		if dir == "" {
			if f.RouteID == "direct" {
				dir = "direct"
			} else if f.RouteID != "" && f.RouteID != "unattributed" {
				dir = "proxy"
			}
		}
		if o.Upload == 0 && o.Download == 0 && dir == "" && !isRejected && !latKnown {
			continue
		}
		if m.monthKnown {
			m.monthUpload += o.Upload
			m.monthDownload += o.Download
			switch dir {
			case "direct":
				m.monthDirect += o.Upload + o.Download
			case "blocked":
				if isRejected {
					m.monthBlocked++
				}
			case "proxy":
				m.monthProxied += o.Upload + o.Download
			}
		}
		if o.Upload > 0 || o.Download > 0 || isRejected {
			m.todayUpload += o.Upload
			m.todayDownload += o.Download
			m.todayKnown = true
			switch dir {
			case "direct":
				m.todayDirect += o.Upload + o.Download
			case "blocked":
				if isRejected {
					m.todayBlocked++
				}
			case "proxy":
				m.todayProxied += o.Upload + o.Download
			}
		}
		if isStart {
			m.activeConns++
		} else if (o.Kind == "closed" || o.Kind == "flow_close" || isRejected) && m.activeConns > 0 {
			m.activeConns--
		}
		// 1. Application vs System classification matching dashboard rules.
		if app, ok := userApplicationMatch(f.ApplicationID, f.Process, userApps); ok {
			key := resolveExistingRowKey(m.apps, "application:"+app.ID, app.ID, app.Name)
			m.foldRowLocked(m.apps, dashReadModelMaxApps, key, app.ID, app.Name, "application", "application", f, dir, o.Upload, o.Download, isStart, isRejected, ms, latKnown, atMs)
			changed = true
		} else if sysID, sysName := readModelSystemIdentity(f); sysID != "" {
			key := resolveExistingRowKey(m.systems, "system:"+sysID, sysID, sysName)
			m.foldRowLocked(m.systems, dashReadModelMaxSystems, key, sysID, sysName, "system", "system", f, dir, o.Upload, o.Download, isStart, isRejected, ms, latKnown, atMs)
			changed = true
		}
		// 2. Domain dimension.
		if dom := strings.TrimSpace(f.Domain); dom != "" {
			routeKey := f.RouteID
			if routeKey == "" {
				routeKey = dir
			}
			key := resolveExistingRowKey(m.domains, "domain:"+dom+"|"+dir+"|"+routeKey, dom, dom)
			m.foldRowLocked(m.domains, dashReadModelMaxDomains, key, dom, dom, "domain", "", f, dir, o.Upload, o.Download, isStart, isRejected, ms, latKnown, atMs)
			changed = true
		}
	}
	if changed {
		m.dirty = true
	}
	return changed
}

// ObserveEvent records a new operation or problem event into the in-memory ring.
func (m *dashboardReadModel) ObserveEvent(e config.HistoryEvent, now time.Time) bool {
	if m == nil || validLogEvent(e) != nil {
		return false
	}
	isOp := logViewKey(e, "operations") != ""
	isProb := logViewKey(e, "problems") != ""
	if !isOp && !isProb {
		return false
	}
	item := eventProto(e)
	m.mu.Lock()
	defer m.mu.Unlock()
	m.ensureDayLocked(now)
	if isOp {
		m.recentOps = prependUniqueProductLog(m.recentOps, item, dashReadModelMaxLogs)
	}
	if isProb {
		m.recentProblems = prependUniqueProductLog(m.recentProblems, item, dashReadModelMaxLogs)
	}
	m.dirty = true
	return true
}

// OnLogMetaSync resets in-memory operations/problems on explicit ClearLogs (clearGen advance).
func (m *dashboardReadModel) OnLogMetaSync(meta historystore.LogsMeta) bool {
	if m == nil {
		return false
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.clearGen != 0 && meta.ClearGeneration != m.clearGen {
		m.clearGen = meta.ClearGeneration
		m.recentOps = m.recentOps[:0]
		m.recentProblems = m.recentProblems[:0]
		m.dirty = true
		return true
	}
	m.clearGen = meta.ClearGeneration
	return false
}

// FlushDirty builds and publishes a new immutable DashboardDigest if dirty.
func (m *dashboardReadModel) FlushDirty() (*pb.DashboardDigest, bool) {
	if m == nil {
		return nil, false
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	now := m.now()
	m.ensureDayLocked(now)
	if !m.dirty {
		return m.published.Load(), false
	}
	m.dirty = false
	m.epoch++
	snap := m.buildDigestLocked(now)
	m.published.Store(snap)
	return snap, true
}

func (m *dashboardReadModel) foldRowLocked(
	bucket map[string]*pb.TrafficRow, capLimit int,
	id, objectID, name, kind, sourceKind string,
	f config.FlowFact, dir string, up, down uint64,
	isStart, isRejected bool, ms uint64, latKnown bool, atMs int64,
) {
	row, ok := bucket[id]
	if !ok {
		if len(bucket) >= capLimit {
			id = kind + ":other"
			objectID = "other"
			name = "其他"
			row, ok = bucket[id]
		}
		if !ok {
			row = &pb.TrafficRow{
				Id:         id,
				ObjectId:   objectID,
				Name:       name,
				Kind:       kind,
				SourceKind: sourceKind,
				Direction:  dir,
				RouteId:    f.RouteID,
				RouteName:  f.RouteName,
				BytesKnown: true,
			}
			bucket[id] = row
		}
	}
	row.Upload += up
	row.Download += down
	if isStart {
		row.Connections++
	}
	if isRejected {
		row.FailedCount++
		row.BlockedCount++
	}
	if atMs > row.LastActiveAt {
		row.LastActiveAt = atMs
		if dir != "" {
			row.Direction = dir
		}
		if f.RouteID != "" {
			row.RouteId = f.RouteID
		}
		if f.RouteName != "" {
			row.RouteName = f.RouteName
		}
	}
	if f.Rule != "" {
		matchAt := f.RoutingMatchedAt
		if matchAt.IsZero() {
			matchAt = time.UnixMilli(atMs)
		}
		if row.LatestMatch == nil || row.LatestMatch.At == nil || !matchAt.Before(row.LatestMatch.At.AsTime()) {
			row.LatestMatch = &pb.TrafficRoutingMatch{
				At:            timestamppb.New(matchAt),
				Rule:          f.Rule,
				Source:        f.RuleSource,
				ApplicationId: f.ApplicationID,
				Application:   f.Application,
				Identity:      f.Key,
				Direction:     dir,
				RouteName:     f.RouteName,
			}
		}
		if row.Basis == "" {
			row.Basis = f.Rule
		}
		foldRowBasis(row, f.Rule, f.RuleSource, isStart)
	}
	foldRowExit(row, dir, f.RouteID, f.RouteName, up, down, isStart)
	if latKnown && ms > 0 {
		row.LatencyKnown = true
		row.LatencySampled = true
		row.LatestLatencyMs = ms
		row.LatestLatencyAt = timestamppb.New(time.UnixMilli(atMs))
		if ms > row.SlowestLatencyMs {
			row.SlowestLatencyMs = ms
		}
		row.ValidLatencyCount++
		startedAt := f.StartedAt
		if startedAt.IsZero() {
			startedAt = time.UnixMilli(atMs)
		}
		appendRowResponse(row, f.Key, startedAt, ms)
	}
}

func foldRowExit(row *pb.TrafficRow, dir, routeID, routeName string, up, down uint64, isStart bool) {
	if dir == "" && routeID == "" && routeName == "" {
		return
	}
	for _, ex := range row.Exits {
		if ex.Direction == dir && ex.RouteId == routeID {
			ex.Upload += up
			ex.Download += down
			if isStart {
				ex.Connections++
			}
			if ex.RouteName == "" && routeName != "" {
				ex.RouteName = routeName
			}
			return
		}
	}
	if len(row.Exits) >= 8 {
		return
	}
	ex := &pb.TrafficExit{
		Direction: dir,
		RouteId:   routeID,
		RouteName: routeName,
		Upload:    up,
		Download:  down,
	}
	if isStart {
		ex.Connections = 1
	}
	row.Exits = append(row.Exits, ex)
}

func appendRowResponse(row *pb.TrafficRow, connKey string, startedAt time.Time, ms uint64) {
	const maxPoints = 12
	pt := &pb.TrafficResponsePoint{
		ConnectionKey: connKey,
		StartedAt:     timestamppb.New(startedAt),
		Milliseconds:  ms,
	}
	replaced := false
	if connKey != "" {
		for i, existing := range row.RecentResponses {
			if existing.ConnectionKey == connKey {
				row.RecentResponses[i] = pt
				replaced = true
				break
			}
		}
	}
	if !replaced {
		row.RecentResponses = append(row.RecentResponses, pt)
		if len(row.RecentResponses) > maxPoints {
			row.RecentResponses = row.RecentResponses[len(row.RecentResponses)-maxPoints:]
		}
	}
	row.RecentResponsesState = "ready"
	vals := make([]uint64, len(row.RecentResponses))
	for i, r := range row.RecentResponses {
		vals[i] = r.Milliseconds
	}
	sort.Slice(vals, func(i, j int) bool { return vals[i] < vals[j] })
	row.P50Ms = vals[(len(vals)-1)*50/100]
	row.P95Ms = vals[(len(vals)-1)*95/100]
}

func (m *dashboardReadModel) buildDigestLocked(now time.Time) *pb.DashboardDigest {
	return &pb.DashboardDigest{
		Epoch:                   m.epoch,
		DayKey:                  m.dayKey,
		AsOf:                    timestamppb.New(now),
		Hydrated:                m.hydrated,
		TopApplications:         rankTopRows(m.apps, dashReadModelTopLimit),
		TopDomains:              rankTopRows(m.domains, dashReadModelTopLimit),
		TopSystems:              rankTopRows(m.systems, dashReadModelTopLimit),
		RecentOperations:        cloneProductLogs(m.recentOps, dashReadModelMaxLogs),
		RecentProblems:          cloneProductLogs(m.recentProblems, dashReadModelMaxLogs),
		MonthUploadBytes:        m.monthUpload,
		MonthDownloadBytes:      m.monthDownload,
		MonthProxiedBytes:       m.monthProxied,
		MonthDirectBytes:        m.monthDirect,
		MonthBlockedCount:       m.monthBlocked,
		MonthKnown:              m.monthKnown,
		TodayUploadBytes:        m.todayUpload,
		TodayDownloadBytes:      m.todayDownload,
		TodayProxiedBytes:       m.todayProxied,
		TodayDirectBytes:        m.todayDirect,
		TodayBlockedCount:       m.todayBlocked,
		ActiveConnections:       m.activeConns,
		TodayKnown:              m.todayKnown,
		UnknownSource:           cloneTrafficRow(m.unknownSource),
		DnsSummary:              cloneTrafficRow(m.dnsSummary),
		TotalApplications:       max(m.totalApps, uint64(len(m.apps))),
		TotalDomains:            max(m.totalDomains, uint64(len(m.domains))),
		TotalSystems:            max(m.totalSystems, uint64(len(m.systems))),
		SystemUpload:            m.systemUpload,
		SystemDownload:          m.systemDownload,
		OtherProcessUpload:      m.otherUpload,
		OtherProcessDownload:    m.otherDownload,
		OtherProcessConnections: m.otherConns,
	}
}
