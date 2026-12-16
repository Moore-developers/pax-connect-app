package controller

import (
	"context"
	"database/sql"
	"fmt"
	"path/filepath"
	"testing"
	"time"

	"google.golang.org/protobuf/types/known/timestamppb"
	pb "pax-connect/daemon/gen/proto/paxv1"
	"pax-connect/daemon/internal/config"
)

func TestHourlyRetentionPrunesAndSurvivesRestart(t *testing.T) {
	t.Parallel()
	for _, hours := range []uint32{3} {
		t.Run(fmt.Sprint(hours), func(t *testing.T) {
			ctx := context.Background()
			dir := newLogsTestDir(t)
			c, _ := newLogsTestController(t, dir)
			var err error
			now := time.Now()
			for _, age := range []time.Duration{30 * time.Minute, time.Duration(hours)*time.Hour + time.Minute} {
				if err = c.RecordEvent(ctx, config.HistoryEvent{ID: age.String(), At: now.Add(-age), Kind: "operation", Title: "fixture", Level: "info"}); err != nil {
					t.Fatal(err)
				}
			}
			snapshot, err := c.GetSnapshot(ctx, &pb.GetSnapshotRequest{})
			if err != nil {
				t.Fatal(err)
			}
			request := &pb.UpdateSettingsRequest{Settings: &pb.Settings{LogRetentionHours: hours}, FieldMask: []string{"log_retention_hours"}, ExpectedRevision: snapshot.Settings.Revision, OperationId: "retention", RequestedAt: timestamppb.Now()}
			if _, err = c.UpdateSettings(ctx, request); err != nil {
				t.Fatal(err)
			}
			stopLogsTestController(t, c)
			c, _ = newLogsTestController(t, dir)
			snapshot, err = c.GetSnapshot(ctx, &pb.GetSnapshotRequest{})
			if err != nil || snapshot.Settings.LogRetentionHours != hours {
				t.Fatalf("hour value lost: %v", err)
			}
			if _, err = c.GetLogDetail(ctx, &pb.LogDetailRequest{EventId: "30m0s"}); err != nil {
				t.Fatal("recent event removed", err)
			}
			if _, err = c.GetLogDetail(ctx, &pb.LogDetailRequest{EventId: (time.Duration(hours)*time.Hour + time.Minute).String()}); err == nil {
				t.Fatal("expired event retained")
			}
			request.Settings.LogRetentionHours = 168
			request.ExpectedRevision = snapshot.Settings.Revision
			request.OperationId = "invalid"
			if _, err = c.UpdateSettings(ctx, request); err == nil {
				t.Fatal("unsupported retention accepted")
			}
		})
	}
}

func TestLegacyRetentionNormalizesToSupportedHours(t *testing.T) {
	t.Parallel()
	for days, hours := range map[int]int{0: logsRetentionHours, 1: logsRetentionHours, 7: logsRetentionHours, 30: logsRetentionHours} {
		meta := historyMetadata{Retention: days}
		meta.normalizeRetention()
		if meta.RetentionHours != hours {
			t.Fatalf("days=%d hours=%d", days, meta.RetentionHours)
		}
	}
}

func TestRetentionRejectsFormerLongPeriods(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	c, _ := newLogsTestController(t, newLogsTestDir(t))
	snap, e := c.GetSnapshot(ctx, &pb.GetSnapshotRequest{})
	if e != nil {
		t.Fatal(e)
	}
	for _, hours := range []uint32{0, 72, 720} {
		if _, e = c.UpdateSettings(ctx, &pb.UpdateSettingsRequest{Settings: &pb.Settings{LogRetentionHours: hours}, FieldMask: []string{"log_retention_hours"}, ExpectedRevision: snap.Settings.Revision, OperationId: fmt.Sprint(hours), RequestedAt: timestamppb.Now()}); e == nil {
			t.Fatalf("accepted invalid hours %d", hours)
		}
	}
}

func TestExistingLogsRetentionAbove24HoursIgnoresRetiredImportMetadata(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	dir := newLogsTestDir(t)
	c, _ := newLogsTestController(t, dir)
	stopLogsTestController(t, c)
	editLogsDatabase(t, filepath.Join(dir, "history", "logs.db"), func(db *sql.DB) error {
		_, err := db.Exec("UPDATE meta SET value='72' WHERE key='retention_hours'")
		if err != nil {
			return err
		}
		_, err = db.Exec("INSERT OR REPLACE INTO meta(key,value) VALUES('migration_complete','1')")
		return err
	})
	c, p := newLogsTestController(t, dir)
	p.barrier()
	meta, e := c.logs.logs.SnapshotMeta(ctx)
	if e != nil || meta.RetentionHours != logsRetentionHours {
		t.Fatalf("stored unsupported retention survived: %+v %v", meta, e)
	}
}

func TestLogsDirectModeFreezePreservesLogsUntilProxyEnabled(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	c, p := newLogsTestController(t, newLogsTestDir(t))
	// Freeze retention (direct / proxy-off mode).
	c.logs.setPruneFrozen(true)
	oldAt := time.Now().Add(-6 * time.Hour)
	if err := c.RecordEvent(ctx, config.HistoryEvent{ID: "frozen-6h", At: oldAt, Kind: "operation", Title: "frozen fixture", Level: "info"}); err != nil {
		t.Fatal(err)
	}
	// Trigger maintenance via barrier while frozen: 6h-old log must remain preserved and readable.
	p.barrier()
	if _, err := c.GetLogDetail(ctx, &pb.LogDetailRequest{EventId: "frozen-6h"}); err != nil {
		t.Fatalf("frozen direct-mode log detail was unexpectedly pruned or hidden: %v", err)
	}
	// Unfreeze (proxy enabled / switched): immediate rolling 3h prune removes 6h-old log.
	c.logs.setPruneFrozen(false)
	p.barrier()
	p.barrier()
	if _, err := c.GetLogDetail(ctx, &pb.LogDetailRequest{EventId: "frozen-6h"}); err == nil {
		t.Fatal("expected 6h-old log pruned after unfreezing")
	}
}

func TestReadTokenReleaseClosesColumnSnapshotImmediately(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	c, p := newLogsTestController(t, newLogsTestDir(t))
	at := time.Now().Add(-time.Minute)
	f := config.FlowFact{Key: "s/rel/1", StartedAt: at, Domain: "release.test", Direction: "direct"}
	p.observe(config.ObservationBatch{Session: "s", HighWater: 1, Collecting: true, Records: []config.Observation{{Session: "s", Sequence: 1, Kind: "started", At: at, Flow: &f}}})
	page, err := c.QueryLogs(ctx, &pb.LogQuery{View: "activity"})
	if err != nil || page.ReadToken == "" {
		t.Fatalf("QueryLogs failed: %v", err)
	}
	r, err := c.readTokens.take(page.ReadToken, "logs")
	if err != nil || r.columnSnapshot == nil || !r.columnSnapshot.Valid() {
		t.Fatalf("expected live column snapshot before release: %v", err)
	}
	snap := r.columnSnapshot
	c.readTokens.release(page.ReadToken)
	if snap.Valid() {
		t.Fatal("ColumnSnapshot stayed open after readTokens.release")
	}
}
