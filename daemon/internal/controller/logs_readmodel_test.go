package controller

import (
	"testing"
	"time"

	"google.golang.org/protobuf/types/known/timestamppb"

	pb "pax-connect/daemon/gen/proto/paxv1"
	"pax-connect/daemon/internal/historystore"
)

func TestLogsReadModelSnapRoundTripAndCorruption(t *testing.T) {
	now := time.Now().Truncate(time.Second)
	in := &pb.LogsDigest{
		Epoch:                 7,
		AsOf:                  timestamppb.New(now),
		From:                  timestamppb.New(now.Add(-30 * time.Minute)),
		Hydrated:              true,
		LogDeletionGeneration: 3,
		SummaryGeneration:     "sum-1",
		JournalGeneration:     "jrn-1",
		LogsRevision:          42,
		Slices: []*pb.LogsDigestSlice{
			{
				Dimension:   "application",
				TotalEvents: 150,
				RecordTotal: 150,
				NextCursor:  "digest-more",
				Objects: []*pb.LogObject{
					{Id: "com.apple.Safari", Name: "Safari", Symbol: "app", Count: 100},
				},
				Records: []*pb.LogRecord{
					{RecordId: "rec-1", EventId: "evt-1", Title: "connected"},
				},
			},
		},
	}

	raw, err := encodeLogsSnap(in)
	if err != nil {
		t.Fatalf("encodeLogsSnap failed: %v", err)
	}
	got, ok := decodeLogsSnap(raw)
	if !ok || got == nil {
		t.Fatalf("decodeLogsSnap failed")
	}
	if got.Epoch != 7 || got.LogsRevision != 42 || len(got.Slices) != 1 || got.Slices[0].RecordTotal != 150 {
		t.Fatalf("unexpected decoded LogsDigest: %+v", got)
	}

	// Corrupt one payload byte -> CRC32 must reject.
	corrupted := append([]byte(nil), raw...)
	corrupted[len(corrupted)-1] ^= 0xff
	if _, ok := decodeLogsSnap(corrupted); ok {
		t.Fatalf("decodeLogsSnap must reject CRC32-corrupted payload")
	}
}

func TestLogsReadModelSeedAndClearInvalidation(t *testing.T) {
	m := newLogsReadModel()
	now := time.Now()
	seed := &pb.LogsDigest{
		Epoch:                 2,
		AsOf:                  timestamppb.New(now),
		From:                  timestamppb.New(now.Add(-30 * time.Minute)),
		Hydrated:              true,
		LogDeletionGeneration: 1,
		SummaryGeneration:     "sum-a",
		JournalGeneration:     "jrn-a",
		LogsRevision:          10,
	}
	if !m.seedFromSnapshot(seed) {
		t.Fatalf("seedFromSnapshot should succeed on cold model")
	}
	cur := m.current()
	if cur == nil || cur.Hydrated {
		t.Fatalf("seeded disk snapshot must have Hydrated=false until live DB confirms")
	}

	// Stage-1 first meta sync with historical ClearGeneration > 0 must NOT falsely wipe disk snapshot.
	inv, refresh := m.onLogMetaSync(now, historystore.LogsMeta{
		ClearGeneration:       2,
		LogDeletionGeneration: 1,
		SummaryGeneration:     "sum-a",
		JournalGeneration:     "jrn-a",
		LogsRevision:          11,
	})
	if inv != nil || !refresh || !m.isDirty() {
		t.Fatalf("expected dirty refresh without invalidation when summaryGen matches, got inv=%v refresh=%v dirty=%v", inv != nil, refresh, m.isDirty())
	}

	// ClearLogs changes summary generation -> immediate empty invalidation digest.
	inv, refresh = m.onLogMetaSync(now, historystore.LogsMeta{
		ClearGeneration:       1,
		LogDeletionGeneration: 2,
		SummaryGeneration:     "sum-b",
		JournalGeneration:     "jrn-a",
		LogsRevision:          12,
	})
	if inv == nil || len(inv.Slices) != 0 || !refresh {
		t.Fatalf("expected immediate empty invalidation digest on clear")
	}
}

func TestDashboardReadModelTrafficTotalsAndFooterFields(t *testing.T) {
	m := newDashboardReadModel()
	now := time.Now()
	unknown := &pb.TrafficRow{Id: "unknown", Name: "Unknown", Upload: 100, Download: 200}
	dns := &pb.TrafficRow{Id: "dns", Name: "DNS", Connections: 5}

	digest := m.HydratePartial(now, dashboardHydratePatch{
		apps:          []*pb.TrafficRow{{Id: "app:safari", Name: "Safari", Upload: 10, Download: 20}},
		appsTotal:     42,
		unknownSource: unknown,
		systemUp:      11,
		systemDown:    22,
		otherUp:       33,
		otherDown:     44,
		otherConns:    55,
		appsOK:        true,
		domains:       []*pb.TrafficRow{{Id: "domain:example.com", Name: "example.com", Upload: 5, Download: 15}},
		domainsTotal:  430,
		domainsOK:     true,
		systems:       []*pb.TrafficRow{{Id: "system:mdns", Name: "mDNSResponder", Upload: 1, Download: 2}},
		systemsTotal:  18,
		dnsSummary:    dns,
		systemsOK:     true,
		complete:      true,
	})
	if digest == nil {
		t.Fatalf("expected digest")
	}
	if digest.TotalApplications != 42 || digest.TotalDomains != 430 || digest.TotalSystems != 18 {
		t.Fatalf("totals mismatch: apps=%d domains=%d systems=%d", digest.TotalApplications, digest.TotalDomains, digest.TotalSystems)
	}
	if digest.UnknownSource == nil || digest.DnsSummary == nil {
		t.Fatalf("expected unknown_source and dns_summary to be preserved")
	}
	if digest.SystemUpload != 11 || digest.OtherProcessConnections != 55 {
		t.Fatalf("subtotal fields mismatch")
	}
}
