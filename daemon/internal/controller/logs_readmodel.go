package controller

import (
	"bytes"
	"context"
	"encoding/binary"
	"hash/crc32"
	"log/slog"
	"os"
	"path/filepath"
	"sync"
	"sync/atomic"
	"time"

	"google.golang.org/protobuf/proto"
	"google.golang.org/protobuf/types/known/timestamppb"

	pb "pax-connect/daemon/gen/proto/paxv1"
	"pax-connect/daemon/internal/historystore"
	"pax-connect/daemon/internal/storage"
)

const (
	logsSnapMagic          uint64 = 0x313053474C584150 // "PAXLGS01" little-endian
	logsSnapVersion        uint32 = 1
	logsSnapFile                  = "logs.snap"
	logsSnapHeader                = 8 + 4 + 4 + 4 // magic(8) + ver(4) + crc32(4) + payloadLen(4)
	logsSnapMaxSize               = 4 << 20
	logsReadModelWindow           = 3 * time.Hour
	logsReadModelLimit            = 100
	logsReadModelRefresh          = 3 * time.Second
	logsReadModelSnapEvery        = 15 * time.Second
)

// logsReadModel is the independent CQRS materialized read model for LogsWorkbench page 1
// (default 30m window, application/domain/system dimensions, level=all, include_dns=false).
// Hot reads are lock-free (atomic.Pointer) with 0 SQLite queries and persisted to cache/logs.snap.
type logsReadModel struct {
	mu           sync.Mutex
	epoch        uint64
	hydrated     bool
	clearGen     uint64
	deletionGen  uint64
	summaryGen   string
	journalGen   string
	logsRevision uint64
	dirty        bool

	published atomic.Pointer[pb.LogsDigest]
	wake      chan struct{}
}

func newLogsReadModel() *logsReadModel {
	return &logsReadModel{
		wake: make(chan struct{}, 1),
	}
}

func (m *logsReadModel) current() *pb.LogsDigest {
	if m == nil {
		return nil
	}
	return m.published.Load()
}

func (m *logsReadModel) poke() {
	if m == nil {
		return
	}
	select {
	case m.wake <- struct{}{}:
	default:
	}
}

func (m *logsReadModel) seedFromSnapshot(d *pb.LogsDigest) bool {
	if m == nil || d == nil {
		return false
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.hydrated {
		return false
	}
	cloned := proto.Clone(d).(*pb.LogsDigest)
	cloned.Hydrated = false
	if cloned.Epoch > m.epoch {
		m.epoch = cloned.Epoch
	}
	m.deletionGen = cloned.LogDeletionGeneration
	m.summaryGen = cloned.SummaryGeneration
	m.journalGen = cloned.JournalGeneration
	m.logsRevision = cloned.LogsRevision
	m.published.Store(cloned)
	return true
}

func (m *logsReadModel) publishHydrated(now, from time.Time, meta historystore.LogsMeta, slices []*pb.LogsDigestSlice) *pb.LogsDigest {
	if m == nil {
		return nil
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	m.epoch++
	m.hydrated = true
	m.dirty = false
	m.clearGen = meta.ClearGeneration
	m.deletionGen = meta.LogDeletionGeneration
	m.summaryGen = meta.SummaryGeneration
	m.journalGen = meta.JournalGeneration
	m.logsRevision = meta.LogsRevision
	out := &pb.LogsDigest{
		Epoch:                 m.epoch,
		AsOf:                  timestamppb.New(now),
		From:                  timestamppb.New(from),
		Hydrated:              true,
		LogDeletionGeneration: meta.LogDeletionGeneration,
		SummaryGeneration:     meta.SummaryGeneration,
		JournalGeneration:     meta.JournalGeneration,
		LogsRevision:          meta.LogsRevision,
		Slices:                slices,
	}
	m.published.Store(out)
	return out
}

// onLogMetaSync reacts to committed logs.db metadata updates.
// Returns (invalidatedDigest, shouldRefresh): if logs were cleared/rebuilt, immediately emits
// a cleared digest; if new logs arrived, marks dirty so StartLogsReadModel refreshes in background.
func (m *logsReadModel) onLogMetaSync(now time.Time, meta historystore.LogsMeta) (*pb.LogsDigest, bool) {
	if m == nil {
		return nil, false
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	hardReset := m.summaryGen != "" && ((m.clearGen != 0 && m.clearGen != meta.ClearGeneration) ||
		m.summaryGen != meta.SummaryGeneration ||
		m.journalGen != meta.JournalGeneration)
	fullDelete := m.deletionGen != 0 && m.deletionGen != meta.LogDeletionGeneration && meta.LogRemovalBeforeMs == 0
	if hardReset || fullDelete {
		m.epoch++
		m.clearGen = meta.ClearGeneration
		m.deletionGen = meta.LogDeletionGeneration
		m.summaryGen = meta.SummaryGeneration
		m.journalGen = meta.JournalGeneration
		m.logsRevision = meta.LogsRevision
		m.dirty = true
		empty := &pb.LogsDigest{
			Epoch:                 m.epoch,
			AsOf:                  timestamppb.New(now),
			From:                  timestamppb.New(now.Add(-logsReadModelWindow)),
			Hydrated:              true,
			LogDeletionGeneration: meta.LogDeletionGeneration,
			SummaryGeneration:     meta.SummaryGeneration,
			JournalGeneration:     meta.JournalGeneration,
			LogsRevision:          meta.LogsRevision,
		}
		m.published.Store(empty)
		return empty, true
	}
	if meta.LogsRevision != m.logsRevision || meta.LogDeletionGeneration != m.deletionGen {
		m.dirty = true
		return nil, true
	}
	return nil, false
}

func (m *logsReadModel) isDirty() bool {
	if m == nil {
		return false
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.dirty
}

func (c *Controller) logsSnapPath() (string, uint32, bool) {
	if c.history == nil || c.history.storageDirectory == "" {
		return "", 0, false
	}
	return filepath.Join(c.history.storageDirectory, "cache", logsSnapFile), c.history.storageOwner, true
}

func encodeLogsSnap(d *pb.LogsDigest) ([]byte, error) {
	if d == nil {
		return nil, nil
	}
	payload, err := proto.Marshal(d)
	if err != nil || len(payload) == 0 || len(payload) > logsSnapMaxSize {
		return nil, err
	}
	sum := crc32.ChecksumIEEE(payload)
	var buf bytes.Buffer
	buf.Grow(logsSnapHeader + len(payload))
	_ = binary.Write(&buf, binary.LittleEndian, logsSnapMagic)
	_ = binary.Write(&buf, binary.LittleEndian, logsSnapVersion)
	_ = binary.Write(&buf, binary.LittleEndian, sum)
	_ = binary.Write(&buf, binary.LittleEndian, uint32(len(payload)))
	buf.Write(payload)
	return buf.Bytes(), nil
}

func decodeLogsSnap(raw []byte) (*pb.LogsDigest, bool) {
	if len(raw) < logsSnapHeader {
		return nil, false
	}
	magic := binary.LittleEndian.Uint64(raw[0:8])
	ver := binary.LittleEndian.Uint32(raw[8:12])
	wantCRC := binary.LittleEndian.Uint32(raw[12:16])
	n := binary.LittleEndian.Uint32(raw[16:20])
	if magic != logsSnapMagic || ver != logsSnapVersion || n == 0 || int(n) != len(raw)-logsSnapHeader {
		return nil, false
	}
	payload := raw[logsSnapHeader:]
	if crc32.ChecksumIEEE(payload) != wantCRC {
		return nil, false
	}
	var out pb.LogsDigest
	if err := proto.Unmarshal(payload, &out); err != nil {
		return nil, false
	}
	return &out, true
}

// LoadLogsSnap restores CRC32-verified cache/logs.snap in <0.5ms on Stage-0 boot
// so Snapshot.logs_digest is ready before SQLite databases finish opening.
func (c *Controller) LoadLogsSnap() bool {
	if c.logsModel == nil {
		return false
	}
	path, _, ok := c.logsSnapPath()
	if !ok {
		return false
	}
	raw, err := os.ReadFile(path)
	if err != nil {
		return false
	}
	digest, valid := decodeLogsSnap(raw)
	if !valid {
		_ = os.Remove(path)
		return false
	}
	if !c.logsModel.seedFromSnapshot(digest) {
		return false
	}
	c.setCurrentLogsDigest(c.logsModel.current())
	return true
}

func (c *Controller) persistLogsSnap(d *pb.LogsDigest) {
	if d == nil {
		return
	}
	path, owner, ok := c.logsSnapPath()
	if !ok {
		return
	}
	raw, err := encodeLogsSnap(d)
	if err != nil || len(raw) == 0 {
		return
	}
	if err := storage.PreparePrivateDirectory(filepath.Dir(path), owner); err != nil {
		return
	}
	_ = storage.NewPrivateFile(path, owner, logsSnapMaxSize).Write(context.Background(), raw)
}

func (c *Controller) removeLogsSnap() {
	path, _, ok := c.logsSnapPath()
	if !ok {
		return
	}
	_ = os.Remove(path)
}

func (c *Controller) setCurrentLogsDigest(d *pb.LogsDigest) {
	if d == nil {
		return
	}
	c.mu.Lock()
	c.current.LogsDigest = proto.Clone(d).(*pb.LogsDigest)
	c.mu.Unlock()
}

func (c *Controller) publishLogsDigest(d *pb.LogsDigest, force bool) {
	if d == nil {
		return
	}
	cloned := proto.Clone(d).(*pb.LogsDigest)
	c.mu.Lock()
	c.current.LogsDigest = cloned
	if len(c.subscribers) == 0 || (!force && !c.views["logs"]) {
		c.mu.Unlock()
		return
	}
	c.snapshotSeq++
	c.current.SnapshotVersion = c.snapshotSeq
	c.fanoutLocked(&pb.WatchEvent{
		Seq:             c.snapshotSeq,
		SnapshotVersion: c.snapshotSeq,
		Payload:         &pb.WatchEvent_LogsDigest{LogsDigest: cloned},
	})
	c.mu.Unlock()
}

func (c *Controller) hydrateLogsReadModel(ctx context.Context) bool {
	if c.logsModel == nil {
		return true
	}
	meta, ok := c.logStateSnapshot()
	if !ok {
		if job, err := c.logJob(); err == nil && job != nil {
			if m, merr := job.logs.SnapshotMeta(ctx); merr == nil {
				meta, ok = m, true
			}
		}
	}
	if !ok {
		return false
	}

	now := c.now()
	from := now.Add(-logsReadModelWindow)
	fromPB := timestamppb.New(from)
	untilPB := timestamppb.New(now)

	type dimSpec struct {
		dimension string
		scope     string
		appPage   bool
	}
	specs := []dimSpec{
		{dimension: "application", scope: "access", appPage: true},
		{dimension: "domain", scope: "access", appPage: false},
		{dimension: "system", scope: "system", appPage: false},
	}

	slices := make([]*pb.LogsDigestSlice, len(specs))
	var (
		wg  sync.WaitGroup
		any atomic.Bool
	)
	for i, sp := range specs {
		wg.Add(1)
		go func(idx int, spec dimSpec) {
			defer wg.Done()
			qCtx, cancel := context.WithTimeout(ctx, 10*time.Second)
			defer cancel()
			q := &pb.LogQuery{
				Scope:                    spec.scope,
				View:                     "activity",
				Dimension:                spec.dimension,
				From:                     fromPB,
				Until:                    untilPB,
				Limit:                    logsReadModelLimit,
				ApplicationWorkbenchPage: spec.appPage,
			}
			var (
				objPage *pb.LogObjectPage
				logPage *pb.LogPage
				objErr  error
				logErr  error
				inner   sync.WaitGroup
			)
			inner.Add(2)
			go func() {
				defer inner.Done()
				objPage, objErr = c.QueryLogObjects(qCtx, q)
				if objPage != nil && objPage.ReadToken != "" {
					c.readTokens.release(objPage.ReadToken)
				}
			}()
			go func() {
				defer inner.Done()
				logPage, logErr = c.QueryLogs(qCtx, q)
				if logPage != nil && logPage.ReadToken != "" {
					c.readTokens.release(logPage.ReadToken)
				}
			}()
			inner.Wait()
			if objErr != nil || logErr != nil || objPage == nil || logPage == nil {
				if objErr != nil {
					slog.Debug("logs readmodel objects hydrate failed", "dimension", spec.dimension, "error", objErr)
				}
				if logErr != nil {
					slog.Debug("logs readmodel page hydrate failed", "dimension", spec.dimension, "error", logErr)
				}
				return
			}
			nextCursor := logPage.NextCursor
			if nextCursor == "" && logPage.Total > uint64(len(logPage.Records)) {
				nextCursor = "digest-more"
			}
			slices[idx] = &pb.LogsDigestSlice{
				Dimension:        spec.dimension,
				Objects:          objPage.Items,
				TotalEvents:      objPage.TotalEvents,
				Records:          logPage.Records,
				RecordTotal:      logPage.Total,
				NextCursor:       nextCursor,
				ObjectNextCursor: objPage.NextCursor,
			}
			any.Store(true)
		}(i, sp)
	}
	wg.Wait()
	if !any.Load() {
		return false
	}
	compact := make([]*pb.LogsDigestSlice, 0, len(slices))
	for _, s := range slices {
		if s != nil {
			compact = append(compact, s)
		}
	}
	digest := c.logsModel.publishHydrated(now, from, meta, compact)
	if digest != nil {
		c.publishLogsDigest(digest, true)
		c.persistLogsSnap(digest)
	}
	return len(compact) == len(specs)
}

func (c *Controller) logsViewVisible() bool {
	c.mu.Lock()
	visible := len(c.subscribers) > 0 && c.views["logs"]
	c.mu.Unlock()
	return visible
}

// StartLogsReadModel prewarms the 10-min column rollup, hydrates the 3 default LogsWorkbench
// slices concurrently, pushes LogsDigest to Watch clients, and persists cache/logs.snap.
func (c *Controller) StartLogsReadModel(ctx context.Context) {
	if c.logsModel == nil {
		return
	}
	c.prewarmLogRollup(ctx)
	if !c.hydrateLogsReadModel(ctx) {
		for _, delay := range []time.Duration{1 * time.Second, 2 * time.Second, 5 * time.Second} {
			select {
			case <-ctx.Done():
				return
			case <-time.After(delay):
			}
			if c.hydrateLogsReadModel(ctx) {
				break
			}
		}
	}

	refreshTicker := time.NewTicker(logsReadModelRefresh)
	defer refreshTicker.Stop()
	snapTicker := time.NewTicker(logsReadModelSnapEvery)
	defer snapTicker.Stop()

	var lastPersistedEpoch uint64
	var lastHydrated time.Time
	if cur := c.logsModel.current(); cur != nil {
		lastPersistedEpoch = cur.Epoch
		lastHydrated = time.Now()
	}

	for {
		select {
		case <-ctx.Done():
			if cur := c.logsModel.current(); cur != nil && cur.Epoch != lastPersistedEpoch {
				c.persistLogsSnap(cur)
			}
			return
		case <-c.logsModel.wake:
			// Hydrate immediately when the user switches into Logs and data is dirty;
			// while Logs is not visible, skip background SQLite scans completely.
			if c.logsViewVisible() && c.logsModel.isDirty() && time.Since(lastHydrated) >= logsReadModelRefresh {
				if c.hydrateLogsReadModel(ctx) {
					lastHydrated = time.Now()
				}
			}
		case <-refreshTicker.C:
			if c.logsViewVisible() && c.logsModel.isDirty() {
				if c.hydrateLogsReadModel(ctx) {
					lastHydrated = time.Now()
				}
			}
		case <-snapTicker.C:
			if cur := c.logsModel.current(); cur != nil && cur.Epoch != lastPersistedEpoch {
				c.persistLogsSnap(cur)
				lastPersistedEpoch = cur.Epoch
			}
		}
	}
}
