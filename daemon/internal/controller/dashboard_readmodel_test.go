package controller

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"testing"
	"time"

	pb "pax-connect/daemon/gen/proto/paxv1"
	"pax-connect/daemon/internal/config"
	"pax-connect/daemon/internal/historystore"
)

func TestDashboardReadModelShadowParityAndSequenceDedup(t *testing.T) {
	t.Parallel()
	now := time.Date(2026, 12, 14, 10, 0, 0, 0, time.Local)
	m := newDashboardReadModel()
	m.now = func() time.Time { return now }
	m.Hydrate(now, nil, nil, nil, nil, nil, 1000, 2000, 2500, 500, 1, true)

	apps := []config.RoutingApplication{{ID: "bundle:com.google.Chrome", Name: "Chrome", Bundle: true}}
	f1 := config.FlowFact{
		Key:           "s1/1",
		ApplicationID: "bundle:com.google.Chrome",
		Application:   "Chrome",
		Domain:        "api.openai.com",
		Direction:     "proxy",
		RouteID:       "r-us",
		RouteName:     "US-1",
		ResponseKnown: true,
		ResponseMS:    88,
	}
	batch := config.ObservationBatch{
		Session:    "s1",
		Collecting: true,
		Records: []config.Observation{
			{Session: "s1", Sequence: 1, At: now, Kind: "started", Flow: &f1, Upload: 120, Download: 480},
			{Session: "s1", Sequence: 2, At: now.Add(time.Second), Kind: "sample", Flow: &f1, Upload: 80, Download: 520},
		},
	}
	if !m.ObserveBatch(batch, now, apps) {
		t.Fatal("expected first batch to mark dirty")
	}
	// Replaying the exact same sequence range must not double-count.
	if m.ObserveBatch(batch, now, apps) {
		t.Fatal("expected replayed sequence batch to be deduplicated")
	}
	d, changed := m.FlushDirty()
	if !changed || d == nil {
		t.Fatal("expected changed digest")
	}
	if len(d.TopApplications) != 1 || d.TopApplications[0].Upload != 200 || d.TopApplications[0].Download != 1000 || d.TopApplications[0].Connections != 1 {
		t.Fatalf("app parity mismatch: %+v", d.TopApplications)
	}
	if len(d.TopDomains) != 1 || d.TopDomains[0].Upload != 200 || d.TopDomains[0].Download != 1000 {
		t.Fatalf("domain parity mismatch: %+v", d.TopDomains)
	}
	if d.MonthUploadBytes != 1200 || d.MonthDownloadBytes != 3000 || d.MonthProxiedBytes != 3700 {
		t.Fatalf("month parity mismatch: up=%d dn=%d proxied=%d", d.MonthUploadBytes, d.MonthDownloadBytes, d.MonthProxiedBytes)
	}
}

func TestDashboardReadModelBoundedHeavyHitterCap(t *testing.T) {
	t.Parallel()
	now := time.Date(2026, 12, 14, 11, 0, 0, 0, time.Local)
	m := newDashboardReadModel()
	m.now = func() time.Time { return now }

	var records []config.Observation
	var apps []config.RoutingApplication
	for i := 1; i <= 320; i++ {
		id := fmt.Sprintf("bundle:com.test.app%d", i)
		apps = append(apps, config.RoutingApplication{ID: id, Name: fmt.Sprintf("App%d", i), Bundle: true})
		f := config.FlowFact{Key: fmt.Sprintf("k/%d", i), ApplicationID: id, Domain: fmt.Sprintf("d%d.example.com", i), Direction: "proxy", RouteID: "r1"}
		records = append(records, config.Observation{Session: "cap", Sequence: uint64(i), At: now, Kind: "started", Flow: &f, Upload: 10, Download: 20})
	}
	m.ObserveBatch(config.ObservationBatch{Session: "cap", Records: records}, now, apps)
	if len(m.apps) > dashReadModelMaxApps+1 {
		t.Fatalf("apps map exceeded bounded cap: got %d, max %d", len(m.apps), dashReadModelMaxApps+1)
	}
	d, _ := m.FlushDirty()
	if len(d.TopApplications) != dashReadModelTopLimit {
		t.Fatalf("expected top %d applications, got %d", dashReadModelTopLimit, len(d.TopApplications))
	}
}

func TestDashboardReadModelMidnightRolloverAndClearReset(t *testing.T) {
	t.Parallel()
	cur := time.Date(2026, 12, 14, 23, 59, 50, 0, time.Local)
	m := newDashboardReadModel()
	m.now = func() time.Time { return cur }

	op := config.HistoryEvent{ID: "op-1", At: cur, Source: "Pax", Kind: "operation", Title: "开启代理", Level: "info"}
	if !m.ObserveEvent(op, cur) {
		t.Fatal("expected operation event recorded")
	}
	d1, _ := m.FlushDirty()
	if len(d1.RecentOperations) != 1 {
		t.Fatalf("expected 1 operation, got %d", len(d1.RecentOperations))
	}

	// Rolling retention prune (same ClearGeneration) must NOT wipe recent operations.
	if m.OnLogMetaSync(historystore.LogsMeta{ClearGeneration: 1, LogDeletionGeneration: 10}) {
		t.Fatal("initial clearGen adoption should not wipe")
	}
	if m.OnLogMetaSync(historystore.LogsMeta{ClearGeneration: 1, LogDeletionGeneration: 11}) {
		t.Fatal("rolling retention prune must not wipe recent operations")
	}
	// Explicit ClearLogs bumps ClearGeneration and must wipe immediately.
	if !m.OnLogMetaSync(historystore.LogsMeta{ClearGeneration: 2, LogDeletionGeneration: 12}) {
		t.Fatal("explicit clear must reset operations/problems")
	}
	d2, _ := m.FlushDirty()
	if len(d2.RecentOperations) != 0 {
		t.Fatalf("expected 0 operations after clear, got %d", len(d2.RecentOperations))
	}

	// Add data before midnight, then advance past midnight -> buckets must roll over cleanly.
	f := config.FlowFact{Key: "mid/1", Domain: "before.test", Direction: "direct"}
	m.ObserveBatch(config.ObservationBatch{Session: "m", Records: []config.Observation{{Session: "m", Sequence: 1, At: cur, Kind: "started", Flow: &f, Download: 99}}}, cur, nil)
	_, _ = m.FlushDirty()
	cur = cur.Add(20 * time.Second) // 00:00:10 next day
	d3, changed := m.FlushDirty()
	if !changed || len(d3.TopDomains) != 0 {
		t.Fatalf("expected midnight rollover to clear yesterday domains, changed=%v domains=%d", changed, len(d3.TopDomains))
	}
}

func TestDashboardSnapRoundTripAndCorruptFallback(t *testing.T) {
	t.Parallel()
	dir, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	_ = os.Chmod(dir, 0700)
	c := New("test", "test")
	c.history = &historyOwner{storageDirectory: dir, storageOwner: uint32(os.Geteuid())}
	now := time.Now()
	d := &pb.DashboardDigest{
		Epoch:           7,
		DayKey:          cubeDayKey(now),
		Hydrated:        true,
		TopApplications: []*pb.TrafficRow{{Id: "app:1", Name: "Safari", Download: 4096}},
		MonthKnown:      true,
		MonthDownloadBytes: 99999,
	}
	c.persistDashboardSnap(d)
	snapPath := filepath.Join(dir, "cache", dashboardSnapFile)
	if _, err := os.Stat(snapPath); err != nil {
		t.Fatalf("expected dashboard.snap written: %v", err)
	}

	c2 := New("test", "test")
	c2.history = &historyOwner{storageDirectory: dir, storageOwner: uint32(os.Geteuid())}
	if !c2.LoadDashboardSnap() {
		t.Fatal("expected valid dashboard.snap to load")
	}
	got := c2.dashModel.current()
	if got == nil || got.Epoch != 7 || len(got.TopApplications) != 1 || got.MonthDownloadBytes != 99999 {
		t.Fatalf("unexpected loaded digest: %+v", got)
	}

	// Flip a byte to simulate crash corruption -> CRC32 must reject and remove file cleanly.
	raw, err := os.ReadFile(snapPath)
	if err != nil {
		t.Fatal(err)
	}
	raw[len(raw)-1] ^= 0xff
	if err := os.WriteFile(snapPath, raw, 0600); err != nil {
		t.Fatal(err)
	}
	c3 := New("test", "test")
	c3.history = &historyOwner{storageDirectory: dir, storageOwner: uint32(os.Geteuid())}
	if c3.LoadDashboardSnap() {
		t.Fatal("expected corrupt dashboard.snap to be rejected")
	}
	if _, err := os.Stat(snapPath); !os.IsNotExist(err) {
		t.Fatal("expected corrupt dashboard.snap to be removed")
	}
}

func TestDashboardReadModelHydrateAndWatchPush(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	c, _ := newTrafficRPCFixture(t)
	now := SetHistoryFixtureClock(c)
	c.dashModel.now = func() time.Time { return now }

	fact := &config.FlowFact{
		Key:           "dash-h1",
		StartedAt:     now.Add(-time.Minute),
		Domain:        "github.com",
		ApplicationID: "bundle:com.apple.Safari",
		Application:   "Safari",
		Direction:     "proxy",
		RouteID:       "r1",
		RouteName:     "HK-1",
	}
	if err := FeedHistoryFixture(t, c, ctx, config.ObservationBatch{
		Session:    "dash-s1",
		Collecting: true,
		Records: []config.Observation{{
			Session:  "dash-s1",
			Sequence: 1,
			At:       now.Add(-time.Minute),
			Kind:     "flow_open",
			Flow:     fact,
			Upload:   300,
			Download: 700,
		}},
	}); err != nil {
		t.Fatal(err)
	}

	c.HydrateDashboardReadModel(ctx)
	snap, err := c.GetSnapshot(ctx, &pb.GetSnapshotRequest{})
	if err != nil {
		t.Fatal(err)
	}
	if snap.DashboardDigest == nil || !snap.DashboardDigest.Hydrated || len(snap.DashboardDigest.TopDomains) != 1 {
		t.Fatalf("expected hydrated DashboardDigest in Snapshot: %+v", snap.DashboardDigest)
	}
	if snap.DashboardDigest.TopDomains[0].Download != 700 {
		t.Fatalf("expected domain download=700, got %d", snap.DashboardDigest.TopDomains[0].Download)
	}
}
