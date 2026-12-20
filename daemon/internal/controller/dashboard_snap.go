package controller

import (
	"bytes"
	"context"
	"encoding/binary"
	"hash/crc32"
	"log/slog"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"time"

	"google.golang.org/protobuf/proto"
	"google.golang.org/protobuf/types/known/timestamppb"

	pb "pax-connect/daemon/gen/proto/paxv1"
	"pax-connect/daemon/internal/config"
	"pax-connect/daemon/internal/storage"
)

const (
	dashboardSnapMagic   uint64 = 0x3130505344584150 // "PAXDSP01" little-endian
	dashboardSnapVersion uint32 = 1
	dashboardSnapFile           = "dashboard.snap"
	dashboardSnapHeader         = 8 + 4 + 4 + 4 // magic(8) + ver(4) + crc32(4) + payloadLen(4)
	dashboardSnapMaxSize        = 2 << 20
)

func (c *Controller) dashboardSnapPath() (string, uint32, bool) {
	if c.history == nil || c.history.storageDirectory == "" {
		return "", 0, false
	}
	return filepath.Join(c.history.storageDirectory, "cache", dashboardSnapFile), c.history.storageOwner, true
}

func encodeDashboardSnap(d *pb.DashboardDigest) ([]byte, error) {
	if d == nil {
		return nil, nil
	}
	payload, err := proto.Marshal(d)
	if err != nil || len(payload) == 0 || len(payload) > dashboardSnapMaxSize {
		return nil, err
	}
	sum := crc32.ChecksumIEEE(payload)
	var buf bytes.Buffer
	buf.Grow(dashboardSnapHeader + len(payload))
	_ = binary.Write(&buf, binary.LittleEndian, dashboardSnapMagic)
	_ = binary.Write(&buf, binary.LittleEndian, dashboardSnapVersion)
	_ = binary.Write(&buf, binary.LittleEndian, sum)
	_ = binary.Write(&buf, binary.LittleEndian, uint32(len(payload)))
	buf.Write(payload)
	return buf.Bytes(), nil
}

func decodeDashboardSnap(raw []byte) (*pb.DashboardDigest, bool) {
	if len(raw) < dashboardSnapHeader {
		return nil, false
	}
	magic := binary.LittleEndian.Uint64(raw[0:8])
	ver := binary.LittleEndian.Uint32(raw[8:12])
	wantCRC := binary.LittleEndian.Uint32(raw[12:16])
	n := binary.LittleEndian.Uint32(raw[16:20])
	if magic != dashboardSnapMagic || ver != dashboardSnapVersion || n == 0 || int(n) != len(raw)-dashboardSnapHeader {
		return nil, false
	}
	payload := raw[dashboardSnapHeader:]
	if crc32.ChecksumIEEE(payload) != wantCRC {
		return nil, false
	}
	var out pb.DashboardDigest
	if err := proto.Unmarshal(payload, &out); err != nil {
		return nil, false
	}
	return &out, true
}

// LoadDashboardSnap restores the CRC32-verified dashboard.snap in <0.5ms on boot
// so Snapshot.dashboard_digest is populated before Stage-1 databases finish opening.
func (c *Controller) LoadDashboardSnap() bool {
	if c.dashModel == nil {
		return false
	}
	path, _, ok := c.dashboardSnapPath()
	if !ok {
		return false
	}
	raw, err := os.ReadFile(path)
	if err != nil {
		return false
	}
	digest, valid := decodeDashboardSnap(raw)
	if !valid {
		_ = os.Remove(path)
		return false
	}
	if !c.dashModel.SeedFromSnapshot(digest) {
		return false
	}
	c.setCurrentDashboardDigest(c.dashModel.current())
	return true
}

func (c *Controller) persistDashboardSnap(d *pb.DashboardDigest) {
	if d == nil {
		return
	}
	path, owner, ok := c.dashboardSnapPath()
	if !ok {
		return
	}
	raw, err := encodeDashboardSnap(d)
	if err != nil || len(raw) == 0 {
		return
	}
	if err := storage.PreparePrivateDirectory(filepath.Dir(path), owner); err != nil {
		return
	}
	_ = storage.NewPrivateFile(path, owner, dashboardSnapMaxSize).Write(context.Background(), raw)
}

func (c *Controller) setCurrentDashboardDigest(d *pb.DashboardDigest) {
	if d == nil {
		return
	}
	c.mu.Lock()
	c.current.DashboardDigest = proto.Clone(d).(*pb.DashboardDigest)
	c.mu.Unlock()
}

func (c *Controller) publishDashboardDigest(d *pb.DashboardDigest, force bool) {
	if d == nil {
		return
	}
	cloned := proto.Clone(d).(*pb.DashboardDigest)
	c.mu.Lock()
	c.current.DashboardDigest = cloned
	if len(c.subscribers) == 0 || (!force && !c.views["dashboard"] && !c.views["traffic"]) {
		c.mu.Unlock()
		return
	}
	c.snapshotSeq++
	c.current.SnapshotVersion = c.snapshotSeq
	c.fanoutLocked(&pb.WatchEvent{
		Seq:             c.snapshotSeq,
		SnapshotVersion: c.snapshotSeq,
		Payload:         &pb.WatchEvent_DashboardDigest{DashboardDigest: cloned},
	})
	c.mu.Unlock()
}

type dashboardHydrateDone struct {
	apps     bool
	domains  bool
	systems  bool
	ops      bool
	problems bool
	month    bool
	today    bool
}

func (d dashboardHydrateDone) coreComplete() bool {
	return d.apps && d.domains && d.systems && d.ops && d.problems
}

// HydrateDashboardReadModel seeds the in-memory read model concurrently from authoritative SQLite
// stores (each slice with an independent timeout) and pushes the DashboardDigest to Watch clients.
func (c *Controller) HydrateDashboardReadModel(ctx context.Context) {
	var done dashboardHydrateDone
	c.hydrateDashboardRound(ctx, &done)
}

func (c *Controller) hydrateDashboardRound(ctx context.Context, done *dashboardHydrateDone) bool {
	if c.dashModel == nil {
		return true
	}
	now := c.now()
	dayStart := time.Date(now.Year(), now.Month(), now.Day(), 0, 0, 0, 0, now.Location())
	fromPB := timestamppb.New(dayStart)

	var (
		wg    sync.WaitGroup
		mu    sync.Mutex
		patch dashboardHydratePatch
	)
	run := func(needed bool, fn func(context.Context)) {
		if !needed {
			return
		}
		wg.Add(1)
		go func() {
			defer wg.Done()
			qCtx, cancel := context.WithTimeout(ctx, 15*time.Second)
			defer cancel()
			fn(qCtx)
		}()
	}

	run(!done.apps, func(qCtx context.Context) {
		p, err := c.QueryTraffic(qCtx, &pb.TrafficQuery{
			Dimension: "application", Direction: "all", Window: "today",
			Limit: dashReadModelTopLimit, GroupApplications: true,
		})
		if err != nil || p == nil {
			if err != nil {
				slog.Warn("dashboard hydrate apps failed", "error", err)
			}
			return
		}
		mu.Lock()
		patch.apps = p.Items
		patch.appsTotal = p.TotalRows
		patch.unknownSource = p.UnknownSource
		patch.systemUp = p.SystemUpload
		patch.systemDown = p.SystemDownload
		patch.otherUp = p.OtherProcessUpload
		patch.otherDown = p.OtherProcessDownload
		patch.otherConns = p.OtherProcessConnections
		patch.appsOK = true
		done.apps = true
		mu.Unlock()
	})

	run(!done.domains, func(qCtx context.Context) {
		p, err := c.QueryTraffic(qCtx, &pb.TrafficQuery{
			Dimension: "domain", Direction: "all", Window: "today", Limit: dashReadModelTopLimit,
		})
		if err != nil || p == nil {
			if err != nil {
				slog.Warn("dashboard hydrate domains failed", "error", err)
			}
			return
		}
		mu.Lock()
		patch.domains = p.Items
		patch.domainsTotal = p.TotalRows
		patch.domainsOK = true
		done.domains = true
		mu.Unlock()
	})

	run(!done.systems, func(qCtx context.Context) {
		p, err := c.QueryTraffic(qCtx, &pb.TrafficQuery{
			Dimension: "system", Direction: "all", Window: "today", Limit: dashReadModelTopLimit,
		})
		if err != nil || p == nil {
			if err != nil {
				slog.Warn("dashboard hydrate systems failed", "error", err)
			}
			return
		}
		mu.Lock()
		patch.systems = p.Items
		patch.systemsTotal = p.TotalRows
		patch.dnsSummary = p.DnsSummary
		patch.systemsOK = true
		done.systems = true
		mu.Unlock()
	})

	run(!done.ops, func(qCtx context.Context) {
		lp, err := c.QueryLogs(qCtx, &pb.LogQuery{View: "operations", From: fromPB, Limit: dashReadModelMaxLogs})
		if err != nil || lp == nil {
			if err != nil {
				slog.Warn("dashboard hydrate operations failed", "error", err)
			}
			return
		}
		mu.Lock()
		patch.ops = lp.Items
		patch.opsOK = true
		done.ops = true
		mu.Unlock()
	})

	run(!done.problems, func(qCtx context.Context) {
		lp, err := c.QueryLogs(qCtx, &pb.LogQuery{View: "problems", From: fromPB, Limit: dashReadModelMaxLogs})
		if err != nil || lp == nil {
			if err != nil {
				slog.Warn("dashboard hydrate problems failed", "error", err)
			}
			return
		}
		mu.Lock()
		patch.problems = lp.Items
		patch.problemsOK = true
		done.problems = true
		mu.Unlock()
	})

	run(!done.month, func(qCtx context.Context) {
		mp, err := c.QueryTraffic(qCtx, &pb.TrafficQuery{
			Dimension: "network", Direction: "all", Window: "month", Limit: 200,
		})
		if err != nil || mp == nil {
			if err != nil {
				slog.Warn("dashboard hydrate month failed", "error", err)
			}
			return
		}
		var mProxied, mDirect, mBlocked uint64
		for _, item := range mp.Items {
			switch {
			case item.Direction == "blocked" || item.ObjectId == "blocked":
				mBlocked += max(item.BlockedCount, item.FailedCount)
			case item.Direction == "direct" || item.ObjectId == "direct":
				mDirect += item.Upload + item.Download
			case item.Direction == "proxy" || (item.ObjectId != "" && item.ObjectId != "unattributed"):
				mProxied += item.Upload + item.Download
			}
		}
		if mProxied == 0 && mDirect == 0 && (mp.Upload+mp.Download) > 0 {
			if pp, perr := c.QueryTraffic(qCtx, &pb.TrafficQuery{Dimension: "network", Direction: "proxy", Window: "month", Limit: 1}); perr == nil && pp != nil {
				mProxied = pp.Upload + pp.Download
			}
			if dp, derr := c.QueryTraffic(qCtx, &pb.TrafficQuery{Dimension: "network", Direction: "direct", Window: "month", Limit: 1}); derr == nil && dp != nil {
				mDirect = dp.Upload + dp.Download
			}
		}
		mu.Lock()
		patch.monthUp = mp.Upload
		patch.monthDown = mp.Download
		patch.monthProxy = mProxied
		patch.monthDir = mDirect
		patch.monthBlock = mBlocked
		patch.monthOK = true
		done.month = true
		mu.Unlock()
	})

	run(!done.today, func(qCtx context.Context) {
		snap, err := c.trafficToday(qCtx)
		if err != nil || snap == nil {
			if err != nil {
				slog.Warn("dashboard hydrate today failed", "error", err)
			}
			return
		}
		mu.Lock()
		patch.todayUp = snap.UploadBytes
		patch.todayDown = snap.DownloadBytes
		patch.todayProxy = snap.ProxiedBytes
		patch.todayDir = snap.DirectBytes
		patch.todayBlock = snap.BlockedCount
		patch.activeConns = uint32(snap.ActiveConnections)
		patch.todayOK = true
		done.today = true
		mu.Unlock()
	})

	wg.Wait()
	patch.complete = done.coreComplete()
	if !patch.appsOK && !patch.domainsOK && !patch.systemsOK && !patch.opsOK && !patch.problemsOK && !patch.monthOK && !patch.todayOK {
		return false
	}
	digest := c.dashModel.HydratePartial(now, patch)
	if digest != nil {
		c.publishDashboardDigest(digest, true)
		c.persistDashboardSnap(digest)
	}
	return patch.complete && done.month && done.today
}

// StartDashboardReadModel hydrates concurrently after Stage-1 DBs open (retrying any transient
// cold-boot slice failures), then coalesces live O(1) memory updates into 250ms Watch pushes
// and persists dashboard.snap every 15s (and on shutdown).
func (c *Controller) StartDashboardReadModel(ctx context.Context) {
	if c.dashModel == nil {
		return
	}
	var done dashboardHydrateDone
	if !c.hydrateDashboardRound(ctx, &done) {
		for _, delay := range []time.Duration{1 * time.Second, 2 * time.Second, 4 * time.Second, 8 * time.Second} {
			select {
			case <-ctx.Done():
				return
			case <-time.After(delay):
			}
			if c.hydrateDashboardRound(ctx, &done) {
				break
			}
		}
	}

	// Event-driven coalescing (M2/M4): arm the 250ms flush timer only when `wake` fires,
	// eliminating 4 Hz idle CPU wakeups when no dashboard updates are arriving.
	var pushTimer *time.Timer
	var pushC <-chan time.Time
	stopPushTimer := func() {
		if pushTimer != nil {
			pushTimer.Stop()
			pushTimer = nil
			pushC = nil
		}
	}
	defer stopPushTimer()

	snapTicker := time.NewTicker(dashReadModelSnapCadence)
	defer snapTicker.Stop()

	var lastPersistedEpoch uint64
	if cur := c.dashModel.current(); cur != nil {
		lastPersistedEpoch = cur.Epoch
	}

	for {
		select {
		case <-ctx.Done():
			if d, changed := c.dashModel.FlushDirty(); changed && d != nil {
				c.persistDashboardSnap(d)
			} else if cur := c.dashModel.current(); cur != nil && cur.Epoch != lastPersistedEpoch {
				c.persistDashboardSnap(cur)
			}
			return
		case <-c.dashModel.wake:
			if pushTimer == nil {
				pushTimer = time.NewTimer(dashReadModelPushWindow)
				pushC = pushTimer.C
			}
		case <-pushC:
			pushTimer = nil
			pushC = nil
			if d, changed := c.dashModel.FlushDirty(); changed && d != nil {
				c.publishDashboardDigest(d, false)
			}
		case <-snapTicker.C:
			if cur := c.dashModel.current(); cur != nil && cur.Epoch != lastPersistedEpoch {
				c.persistDashboardSnap(cur)
				lastPersistedEpoch = cur.Epoch
			}
		}
	}
}

func cloneTrafficRow(r *pb.TrafficRow) *pb.TrafficRow {
	if r == nil {
		return nil
	}
	return proto.Clone(r).(*pb.TrafficRow)
}

func seedRowMap(dst map[string]*pb.TrafficRow, rows []*pb.TrafficRow, capLimit int) {
	for _, r := range rows {
		if r == nil || r.Id == "" || len(dst) >= capLimit {
			continue
		}
		dst[r.Id] = proto.Clone(r).(*pb.TrafficRow)
	}
}

func rankTopRows(src map[string]*pb.TrafficRow, limit int) []*pb.TrafficRow {
	if len(src) == 0 {
		return nil
	}
	all := make([]*pb.TrafficRow, 0, len(src))
	for _, r := range src {
		if r.Upload == 0 && r.Download == 0 && r.Connections == 0 && r.FailedCount == 0 {
			continue
		}
		all = append(all, r)
	}
	sort.Slice(all, func(i, j int) bool {
		if all[i].LastActiveAt != all[j].LastActiveAt {
			return all[i].LastActiveAt > all[j].LastActiveAt
		}
		ti := all[i].Upload + all[i].Download
		tj := all[j].Upload + all[j].Download
		if ti != tj {
			return ti > tj
		}
		return all[i].Id < all[j].Id
	})
	if len(all) > limit {
		all = all[:limit]
	}
	out := make([]*pb.TrafficRow, len(all))
	for i, r := range all {
		out[i] = proto.Clone(r).(*pb.TrafficRow)
	}
	return out
}

func cloneProductLogs(src []*pb.ProductLog, limit int) []*pb.ProductLog {
	if len(src) == 0 {
		return nil
	}
	n := min(len(src), limit)
	out := make([]*pb.ProductLog, n)
	for i := 0; i < n; i++ {
		out[i] = proto.Clone(src[i]).(*pb.ProductLog)
	}
	return out
}

func prependUniqueProductLog(list []*pb.ProductLog, item *pb.ProductLog, limit int) []*pb.ProductLog {
	if item == nil {
		return list
	}
	cloned := proto.Clone(item).(*pb.ProductLog)
	out := make([]*pb.ProductLog, 0, min(len(list)+1, limit))
	out = append(out, cloned)
	for _, existing := range list {
		if len(out) >= limit {
			break
		}
		if existing == nil || (cloned.EventId != "" && existing.EventId == cloned.EventId) {
			continue
		}
		out = append(out, existing)
	}
	return out
}

func readModelSystemIdentity(f config.FlowFact) (string, string) {
	if name := strings.TrimSpace(f.Application); name != "" {
		return strings.ToLower(name), name
	}
	if proc := strings.TrimSpace(f.Process); proc != "" {
		base := proc
		if idx := strings.LastIndex(base, "/"); idx >= 0 && idx+1 < len(base) {
			base = base[idx+1:]
		}
		return strings.ToLower(base), base
	}
	return "", ""
}

func resolveExistingRowKey(bucket map[string]*pb.TrafficRow, preferred, objectID, name string) string {
	if _, ok := bucket[preferred]; ok {
		return preferred
	}
	for id, row := range bucket {
		if row == nil {
			continue
		}
		if objectID != "" && strings.EqualFold(row.ObjectId, objectID) {
			return id
		}
		if name != "" && strings.EqualFold(row.Name, name) && row.ObjectId == "" {
			return id
		}
	}
	return preferred
}

func extractRowObjectID(rowID string) string {
	for _, prefix := range []string{"application:", "app:", "system:", "domain:"} {
		if strings.HasPrefix(rowID, prefix) {
			rest := strings.TrimPrefix(rowID, prefix)
			if i := strings.IndexByte(rest, '|'); i >= 0 {
				rest = rest[:i]
			}
			return strings.TrimSpace(rest)
		}
	}
	return strings.TrimSpace(rowID)
}

func foldRowBasis(row *pb.TrafficRow, rule, source string, isStart bool) {
	if row == nil || rule == "" {
		return
	}
	for _, b := range row.Bases {
		if b.Rule == rule && b.Source == source {
			if isStart || b.Connections == 0 {
				b.Connections++
			}
			return
		}
	}
	if len(row.Bases) >= 8 {
		return
	}
	conns := uint64(1)
	row.Bases = append(row.Bases, &pb.TrafficBasis{
		Rule:        rule,
		Source:      source,
		Connections: conns,
	})
}
