package controller

import (
	"context"
	"sort"
	"sync"
	"time"

	"google.golang.org/protobuf/proto"
	"google.golang.org/protobuf/types/known/timestamppb"

	pb "pax-connect/daemon/gen/proto/paxv1"
	"pax-connect/daemon/internal/config"
	"pax-connect/daemon/internal/historystore"
	"pax-connect/daemon/internal/telemetry"
)

const (
	hotRingMaxSummaries  = 512
	hotRingMaxGroups     = 512
	hotRingMaxRecentLogs = 32
	hotRingMaxDeltaBatch = 64
)

// logHotRing is a bounded in-memory ring of recent observations and activity records.
// It serves two roles on the live path without touching SQLite:
//  1. Emits real-time LogLiveDelta frames over Watch when the logs page is visible.
//  2. Serves recentLogs() in publishHistory from memory once seeded.
type logHotRing struct {
	mu           sync.Mutex
	apps         *applicationIdentities
	clearedAt    time.Time
	seeded       bool
	clearGen     uint64
	deletionGen  uint64
	summaryGen   string
	journalGen   string
	seenSeq      historystore.Cursor
	recent       []*pb.ProductLog
	recentByID   map[string]struct{}
	summaries    map[string]config.LogConnectionSummary
	summaryOrder []string
	groups       map[string]*logViewGroupState
	groupOrder   []string
}

func newLogHotRing() *logHotRing {
	return &logHotRing{
		apps:       newApplicationIdentities(),
		recentByID: make(map[string]struct{}, hotRingMaxRecentLogs),
		summaries:  make(map[string]config.LogConnectionSummary, 64),
		groups:     make(map[string]*logViewGroupState, 64),
	}
}

// syncMeta aligns the ring's generation markers with committed logs.db metadata.
// Explicit clear or library rebuild wipes the ring; routine retention prunes only drop older entries.
func (r *logHotRing) syncMeta(meta historystore.LogsMeta) {
	if r == nil {
		return
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	hardReset := r.summaryGen != "" && (r.clearGen != meta.ClearGeneration ||
		r.summaryGen != meta.SummaryGeneration ||
		r.journalGen != meta.JournalGeneration)
	if hardReset {
		r.clearLocked()
	} else if r.deletionGen != 0 && r.deletionGen != meta.LogDeletionGeneration {
		if meta.LogRemovalBeforeMs > 0 {
			r.pruneBeforeLocked(time.UnixMilli(meta.LogRemovalBeforeMs))
		} else {
			r.clearLocked()
		}
	}
	r.clearGen = meta.ClearGeneration
	r.deletionGen = meta.LogDeletionGeneration
	r.summaryGen = meta.SummaryGeneration
	r.journalGen = meta.JournalGeneration
	r.clearedAt = meta.ClearedAt
}

func (r *logHotRing) clearLocked() {
	r.seeded = false
	r.recent = r.recent[:0]
	clear(r.recentByID)
	clear(r.summaries)
	r.summaryOrder = r.summaryOrder[:0]
	clear(r.groups)
	r.groupOrder = r.groupOrder[:0]
}

func (r *logHotRing) pruneBeforeLocked(cutoff time.Time) {
	kept := r.recent[:0]
	clear(r.recentByID)
	for _, item := range r.recent {
		if item.GetAt() != nil && item.GetAt().AsTime().Before(cutoff) {
			continue
		}
		kept = append(kept, item)
		if item.EventId != "" {
			r.recentByID[item.EventId] = struct{}{}
		}
	}
	r.recent = kept
}

// seedRecent initializes the recent-logs ring once from SQLite on cold start.
func (r *logHotRing) seedRecent(rows []*pb.ProductLog, meta historystore.LogsMeta) {
	if r == nil {
		return
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.summaryGen != "" && (r.clearGen != meta.ClearGeneration ||
		r.summaryGen != meta.SummaryGeneration ||
		r.journalGen != meta.JournalGeneration) {
		return
	}
	r.clearGen = meta.ClearGeneration
	r.deletionGen = meta.LogDeletionGeneration
	r.summaryGen = meta.SummaryGeneration
	r.journalGen = meta.JournalGeneration
	r.clearedAt = meta.ClearedAt
	// Merge SQLite seed (oldest-first) with any live events already observed before first publish.
	merged := make([]*pb.ProductLog, 0, len(rows)+len(r.recent))
	seen := make(map[string]struct{}, len(rows)+len(r.recent))
	for _, item := range rows {
		if item == nil {
			continue
		}
		if item.EventId != "" {
			if _, ok := seen[item.EventId]; ok {
				continue
			}
			seen[item.EventId] = struct{}{}
		}
		merged = append(merged, proto.Clone(item).(*pb.ProductLog))
	}
	for _, item := range r.recent {
		if item == nil {
			continue
		}
		if item.EventId != "" {
			if _, ok := seen[item.EventId]; ok {
				continue
			}
			seen[item.EventId] = struct{}{}
		}
		merged = append(merged, item)
	}
	if len(merged) > hotRingMaxRecentLogs {
		merged = merged[len(merged)-hotRingMaxRecentLogs:]
	}
	r.recent = merged
	clear(r.recentByID)
	for _, item := range r.recent {
		if item.EventId != "" {
			r.recentByID[item.EventId] = struct{}{}
		}
	}
	r.seeded = true
}

// recentProductLogs returns the newest n events in chronological order if the ring is warm
// and matches meta's invalidation generations.
func (r *logHotRing) recentProductLogs(limit int, meta historystore.LogsMeta) ([]*pb.ProductLog, bool) {
	if r == nil || limit <= 0 {
		return nil, false
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	if !r.seeded {
		return nil, false
	}
	if r.clearGen != meta.ClearGeneration ||
		r.deletionGen != meta.LogDeletionGeneration ||
		r.summaryGen != meta.SummaryGeneration ||
		r.journalGen != meta.JournalGeneration {
		return nil, false
	}
	start := 0
	if len(r.recent) > limit {
		start = len(r.recent) - limit
	}
	out := make([]*pb.ProductLog, 0, len(r.recent)-start)
	for _, item := range r.recent[start:] {
		out = append(out, proto.Clone(item).(*pb.ProductLog))
	}
	return out, true
}

// observeBatch folds one core ObservationBatch into the hot ring and returns the
// incremental activity LogRecords (newest first, capped at hotRingMaxDeltaBatch).
func (r *logHotRing) observeBatch(batch config.ObservationBatch, now time.Time, userApps []config.RoutingApplication, collection string) []*pb.LogRecord {
	if r == nil || len(batch.Records) == 0 {
		return nil
	}
	// Resolve process/application identities outside the ring mutex.
	cloned := make([]config.Observation, len(batch.Records))
	for i, o := range batch.Records {
		if o.Flow != nil {
			f := cloneFlowFact(*o.Flow)
			r.apps.identifyContext(context.Background(), &f)
			o.Flow = &f
		}
		cloned[i] = o
	}

	r.mu.Lock()
	defer r.mu.Unlock()

	touched := make(map[string]struct{}, len(cloned))
	for _, o := range cloned {
		if batch.Session != "" && o.Session == batch.Session {
			if r.seenSeq.Session == batch.Session && o.Sequence <= r.seenSeq.Seq {
				continue
			}
			r.seenSeq = historystore.Cursor{Session: batch.Session, Seq: o.Sequence}
		}
		if o.Flow == nil {
			e := telemetry.ProductEvent(o)
			if e == nil || validLogEvent(*e) != nil {
				continue
			}
			if key := r.foldEventLocked(*e); key != "" {
				touched[key] = struct{}{}
			}
			continue
		}
		key := o.Flow.Key
		summary := r.summaries[key]
		o.Flow = telemetry.MergeAcceptedFlow(&summary.Fact, o.Flow)
		summary, _ = telemetry.ApplyLogObservation(summary, o, false, r.clearedAt)
		e := telemetry.ProductEvent(o)
		if e != nil && validLogEvent(*e) == nil {
			summary = telemetry.CheckpointLogEvent(summary, e)
			r.putSummaryLocked(key, summary)
			if gkey := r.foldEventLocked(*e); gkey != "" {
				touched[gkey] = struct{}{}
			}
			continue
		}
		r.putSummaryLocked(key, summary)
		gkey := accessRecordID(key)
		if _, ok := r.groups[gkey]; ok {
			touched[gkey] = struct{}{}
		}
	}
	return r.materializeTouchedLocked(touched, now, userApps, collection)
}

// observeEvent folds one explicit product/system HistoryEvent into the hot ring.
func (r *logHotRing) observeEvent(e config.HistoryEvent, now time.Time, userApps []config.RoutingApplication, collection string) []*pb.LogRecord {
	if r == nil || validLogEvent(e) != nil {
		return nil
	}
	if e.Flow != nil {
		f := cloneFlowFact(*e.Flow)
		r.apps.identifyContext(context.Background(), &f)
		e.Flow = &f
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	if e.Flow != nil {
		if summary, ok := r.summaries[e.Flow.Key]; ok {
			summary = telemetry.CheckpointLogEvent(summary, &e)
			r.putSummaryLocked(e.Flow.Key, summary)
		}
	}
	key := r.foldEventLocked(e)
	if key == "" {
		return nil
	}
	return r.materializeTouchedLocked(map[string]struct{}{key: {}}, now, userApps, collection)
}

func (r *logHotRing) foldEventLocked(e config.HistoryEvent) string {
	telemetry.LimitEventRaw(&e)
	r.appendRecentLocked(eventProto(e))
	key := logViewKey(e, "activity")
	if key == "" {
		return ""
	}
	state, ok := r.groups[key]
	if !ok {
		state = &logViewGroupState{}
		r.groups[key] = state
		r.groupOrder = append(r.groupOrder, key)
		if len(r.groupOrder) > hotRingMaxGroups {
			evict := r.groupOrder[0]
			r.groupOrder = r.groupOrder[1:]
			delete(r.groups, evict)
		}
	}
	state.observe(e, "activity")
	return key
}

func (r *logHotRing) putSummaryLocked(key string, summary config.LogConnectionSummary) {
	if _, ok := r.summaries[key]; !ok {
		r.summaryOrder = append(r.summaryOrder, key)
		if len(r.summaryOrder) > hotRingMaxSummaries {
			evict := r.summaryOrder[0]
			r.summaryOrder = r.summaryOrder[1:]
			delete(r.summaries, evict)
		}
	}
	r.summaries[key] = summary
}

func (r *logHotRing) appendRecentLocked(item *pb.ProductLog) {
	if item == nil {
		return
	}
	if item.EventId != "" {
		if _, dup := r.recentByID[item.EventId]; dup {
			return
		}
		r.recentByID[item.EventId] = struct{}{}
	}
	r.recent = append(r.recent, item)
	if len(r.recent) > hotRingMaxRecentLogs {
		dropped := r.recent[0]
		r.recent = r.recent[1:]
		if dropped != nil && dropped.EventId != "" {
			delete(r.recentByID, dropped.EventId)
		}
	}
}

func (r *logHotRing) materializeTouchedLocked(touched map[string]struct{}, now time.Time, userApps []config.RoutingApplication, collection string) []*pb.LogRecord {
	if len(touched) == 0 {
		return nil
	}
	records := make([]*pb.LogRecord, 0, len(touched))
	for key := range touched {
		state := r.groups[key]
		if state == nil || state.count == 0 {
			continue
		}
		row := state.product(key, "activity", 1)
		var latest config.LogConnectionSummary
		if row.ConnectionKey != "" {
			latest = r.summaries[row.ConnectionKey]
		}
		until := now
		if state.last.After(until) {
			until = state.last
		}
		if latest.Metrics.AsOf.After(until) {
			until = latest.Metrics.AsOf
		}
		metrics := config.ConnectionMetrics{BytesState: "unknown", Reason: "missing_metrics"}
		if state.event.Metrics != nil {
			metrics = *state.event.Metrics
		}
		rec := activitySummaryRecord(row, state.event.Flow, metrics, latest, until, collection)
		rec.AsOf = timestamppb.New(until)
		if rec.Flow != nil {
			if app, ok := userApplicationMatch(rec.Flow.ApplicationId, rec.Flow.Process, userApps); ok {
				rec.CategoryName, rec.CategorySymbol = app.Name, "app"
			} else {
				_, rec.CategoryName = logSystemSource(rec)
				rec.CategorySymbol = "gearshape"
			}
		}
		records = append(records, rec)
	}
	sort.Slice(records, func(i, j int) bool {
		ti := records[i].GetLastAt().AsTime()
		tj := records[j].GetLastAt().AsTime()
		if !ti.Equal(tj) {
			return ti.After(tj)
		}
		return records[i].RecordId > records[j].RecordId
	})
	if len(records) > hotRingMaxDeltaBatch {
		records = records[:hotRingMaxDeltaBatch]
	}
	return records
}

// cachedUserApplications returns the already-cached application inventory without blocking on disk I/O.
func (c *Controller) cachedUserApplications() []config.RoutingApplication {
	if c.history == nil {
		return nil
	}
	c.history.appMu.Lock()
	cached := c.history.applicationInventory
	c.history.appMu.Unlock()
	if cached == nil {
		return nil
	}
	return cached.Apps
}

func (c *Controller) observeLiveBatch(batch config.ObservationBatch, now time.Time) {
	if len(batch.Records) == 0 {
		return
	}
	c.observePassiveProxyBatch(batch)
	if c.trafficCube != nil {
		logMeta, _ := c.logStateSnapshot()
		clearGen := c.publishedTrafficMeta().ClearGeneration
		if logMeta.ClearGeneration > clearGen {
			clearGen = logMeta.ClearGeneration
		}
		c.trafficCube.observeBatch(batch, logMeta.LogDeletionGeneration, clearGen)
	}
	if c.dashModel != nil {
		if c.dashModel.ObserveBatch(batch, now, c.cachedUserApplications()) {
			c.dashModel.poke()
		}
	}
	if c.ViewVisible("dashboard") || c.ViewVisible("traffic") {
		select {
		case c.logsChanged <- struct{}{}:
		default:
		}
	}
	if c.logRing == nil {
		return
	}
	records := c.logRing.observeBatch(batch, now, c.cachedUserApplications(), c.publishedTrafficMeta().Collection)
	c.publishLiveLogRecords(records)
}

func (c *Controller) observeLiveEvent(e config.HistoryEvent) {
	if c.dashModel != nil {
		if c.dashModel.ObserveEvent(e, c.now()) {
			c.dashModel.poke()
		}
	}
	if c.logRing == nil {
		return
	}
	records := c.logRing.observeEvent(e, c.now(), c.cachedUserApplications(), c.publishedTrafficMeta().Collection)
	c.publishLiveLogRecords(records)
}

func (c *Controller) publishLiveLogRecords(records []*pb.LogRecord) {
	if len(records) == 0 {
		return
	}
	meta, _ := c.logStateSnapshot()
	delta := &pb.LogLiveDelta{
		Records:               records,
		LogDeletionGeneration: meta.LogDeletionGeneration,
		SummaryGeneration:     meta.SummaryGeneration,
		JournalGeneration:     meta.JournalGeneration,
	}
	c.mu.Lock()
	if len(c.subscribers) == 0 || !c.views["logs"] {
		c.mu.Unlock()
		return
	}
	c.snapshotSeq++
	c.current.SnapshotVersion = c.snapshotSeq
	c.fanoutLocked(&pb.WatchEvent{
		Seq:             c.snapshotSeq,
		SnapshotVersion: c.snapshotSeq,
		Payload:         &pb.WatchEvent_LogLiveDelta{LogLiveDelta: delta},
	})
	c.mu.Unlock()
}
