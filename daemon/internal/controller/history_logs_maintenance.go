package controller

import (
	"context"
	"runtime/debug"
	"strconv"
	"time"

	"pax-connect/daemon/internal/historystore"
)

const (
	logsMaintainRows             = 8000
	logsMaintainDuration         = 200 * time.Millisecond
	logsPruneGap                 = 30 * time.Second
	logsIdleVacuumGap            = time.Minute
	logsBacklogVacuumGap         = 10 * time.Second
	logsVacuumPages              = 64
	logsBacklogVacuumPages       = 8192      // 32 MiB per reclaim step
	logsFreelistReclaimThreshold = 32 << 20  // rapidly shrink file when > 32 MiB free pages remain
	logsMaxBytesHigh             = 512 << 20 // 512 MiB hard ceiling
	logsMaxBytesLow              = 420 << 20 // 420 MiB hysteresis target to avoid churn
	logsWALCheckpointThreshold   = 32 << 20  // checkpoint immediately once WAL reaches 32 MiB
	logsWALPressureBytes         = 64 << 20  // evict idle read snapshots if WAL >= 64 MiB
	logsWALPressureIdle          = 5 * time.Second
)

type logsSizeCapStore interface {
	LiveBytes(ctx context.Context) (int64, error)
	PruneOldest(ctx context.Context, limits historystore.Limits) (historystore.Pruned, error)
}

type logsFreelistStore interface {
	FreelistBytes(ctx context.Context) (int64, error)
}

type logsWALGuardStore interface {
	WALBytes() int64
	ExpireIdleSnapshots(minIdle time.Duration)
}

type logsMemoryShrinkStore interface {
	ShrinkMemory(ctx context.Context)
}

// maintain prunes by retention and 512 MiB size cap, and returns free pages and
// truncates the WAL (HS-R1, HS-R2). While direct/proxy-off (pruneFrozen), logs
// are frozen intact with zero periodic disk work after one final checkpoint.
func (l *historyLogs) maintain(ctx context.Context) time.Duration {
	if l.pruneFrozen.Load() {
		if !l.freezeCheckpointed.Swap(true) {
			l.guardedCheckpoint(ctx)
			l.shrinkMemory(ctx)
		}
		return 0
	}
	now := l.now()
	forced := l.forcePrune.Swap(false)
	if forced || l.lastPrune.IsZero() || now.Before(l.lastPrune) || now.Sub(l.lastPrune) >= logsPruneGap {
		hours, err := l.retentionHours(ctx)
		if err != nil {
			return l.fail(ctx, "history_logs_maintain_failed")
		}
		limits := historystore.Limits{Rows: logsMaintainRows, Duration: logsMaintainDuration}
		pruned, err := l.logs.Prune(ctx, now.Add(-time.Duration(hours)*time.Hour), limits)
		if err != nil {
			return l.fail(ctx, "history_logs_maintain_failed")
		}
		if pruned.Deleted > 0 {
			if err = l.bumpDeletion(ctx); err != nil {
				return l.fail(ctx, "history_logs_maintain_failed")
			}
		}
		if pruned.More {
			l.backlogActive = true
			l.lastPrune = time.Time{}
			l.maybeBacklogReclaim(ctx, now)
			return 50 * time.Millisecond
		}
		if capMore, err := l.enforceSizeCap(ctx, limits); err != nil {
			return l.fail(ctx, "history_logs_maintain_failed")
		} else if capMore {
			l.backlogActive = true
			l.lastPrune = time.Time{}
			l.maybeBacklogReclaim(ctx, now)
			return 100 * time.Millisecond
		}
		l.lastPrune = now
	}
	state, _, err := l.logs.Meta(ctx, "column_upgrade_state")
	if err != nil {
		return l.fail(ctx, "history_logs_maintain_failed")
	}
	if state == "building" {
		return 0
	}
	return l.idleMaintenance(ctx)
}

func (l *historyLogs) enforceSizeCap(ctx context.Context, limits historystore.Limits) (bool, error) {
	capStore, ok := l.logs.(logsSizeCapStore)
	if !ok {
		return false, nil
	}
	live, err := capStore.LiveBytes(ctx)
	if err != nil {
		return false, err
	}
	threshold := int64(logsMaxBytesHigh)
	if l.sizeCapActive {
		threshold = logsMaxBytesLow
	}
	if live <= threshold {
		l.sizeCapActive = false
		return false, nil
	}
	l.sizeCapActive = true
	pruned, err := capStore.PruneOldest(ctx, limits)
	if err != nil {
		return false, err
	}
	if pruned.Deleted > 0 {
		if err = l.bumpDeletion(ctx); err != nil {
			return false, err
		}
	}
	return pruned.Deleted > 0 && pruned.More, nil
}

// maybeBacklogReclaim bounds logs.db-wal to ~32 MiB and steadily returns freed
// pages to the filesystem while draining a large retention or size-cap backlog.
func (l *historyLogs) maybeBacklogReclaim(ctx context.Context, now time.Time) {
	walLarge := false
	if guard, ok := l.logs.(logsWALGuardStore); ok {
		walLarge = guard.WALBytes() >= logsWALCheckpointThreshold
	}
	if !walLarge && !l.lastVacuum.IsZero() && now.Sub(l.lastVacuum) < logsBacklogVacuumGap {
		return
	}
	l.lastVacuum = now
	_ = l.logs.IncrementalVacuum(ctx, logsBacklogVacuumPages)
	l.guardedCheckpoint(ctx)
	l.shrinkMemory(ctx)
}

func (l *historyLogs) guardedCheckpoint(ctx context.Context) {
	if l.reads != nil {
		l.reads.releaseIdleColumnSnapshots(0)
	}
	if guard, ok := l.logs.(logsWALGuardStore); ok {
		guard.ExpireIdleSnapshots(0)
		if guard.WALBytes() >= logsWALPressureBytes {
			if l.reads != nil {
				l.reads.releaseIdleColumnSnapshots(logsWALPressureIdle)
			}
			guard.ExpireIdleSnapshots(logsWALPressureIdle)
		}
	}
	_, _ = l.logs.Checkpoint(ctx)
}

func (l *historyLogs) shrinkMemory(ctx context.Context) {
	if shrinker, ok := l.logs.(logsMemoryShrinkStore); ok {
		shrinker.ShrinkMemory(ctx)
	}
}

// retentionHours reads the setting written by the logs owner; the default is 24 hours.
func (l *historyLogs) retentionHours(ctx context.Context) (int, error) {
	raw, ok, err := l.logs.Meta(ctx, historystore.MetaRetentionHours)
	if err != nil {
		return 0, err
	}
	if !ok || raw == "" {
		return logsRetentionHours, nil
	}
	hours, err := strconv.Atoi(raw)
	if err != nil {
		return logsRetentionHours, nil
	}
	return normalizedRetentionHours(hours), nil
}

// idleMaintenance runs at most once a minute and is best-effort: a busy checkpoint simply
// retries later, and neither action affects writes.
func (l *historyLogs) idleMaintenance(ctx context.Context) time.Duration {
	if flStore, ok := l.logs.(logsFreelistStore); ok {
		if freeBytes, err := flStore.FreelistBytes(ctx); err == nil && freeBytes > logsFreelistReclaimThreshold {
			l.backlogActive = true
			l.lastVacuum = l.now()
			_ = l.logs.IncrementalVacuum(ctx, logsBacklogVacuumPages)
			l.guardedCheckpoint(ctx)
			l.shrinkMemory(ctx)
			return 100 * time.Millisecond
		}
	}
	if l.backlogActive {
		l.backlogActive = false
		l.guardedCheckpoint(ctx)
		l.shrinkMemory(ctx)
		// Bulk prune & freelist reclamation just finished: return transient Go heap
		// pages to macOS immediately instead of waiting for the 60s scavenge tick.
		debug.FreeOSMemory()
	}
	now := l.now()
	if !l.lastVacuum.IsZero() && now.Sub(l.lastVacuum) < logsIdleVacuumGap {
		return 0
	}
	l.lastVacuum = now
	_ = l.logs.IncrementalVacuum(ctx, logsVacuumPages)
	l.guardedCheckpoint(ctx)
	l.shrinkMemory(ctx)
	return 0
}

// normalizeRetention applies the current product limit to a database created by an
// earlier writer, independent of any retired import metadata.
func (l *historyLogs) normalizeRetention(ctx context.Context) error {
	raw, _, err := l.logs.Meta(ctx, historystore.MetaRetentionHours)
	if err != nil {
		return err
	}
	hours, _ := strconv.Atoi(raw)
	if validRetentionHours(hours) {
		return nil
	}
	return l.logs.Update(ctx, func(tx *historystore.LogsTx) error {
		revision, _, e := tx.Meta(ctx, historystore.MetaSettingsRevision)
		if e != nil {
			return e
		}
		n, _ := strconv.ParseUint(revision, 10, 64)
		if e = tx.SetMeta(ctx, historystore.MetaRetentionHours, strconv.Itoa(normalizedRetentionHours(hours))); e != nil {
			return e
		}
		return tx.SetMeta(ctx, historystore.MetaSettingsRevision, strconv.FormatUint(n+1, 10))
	})
}
