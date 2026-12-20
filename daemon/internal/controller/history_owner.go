package controller

import (
	"context"
	pb "pax-connect/daemon/gen/proto/paxv1"
	"pax-connect/daemon/internal/cadence"
	"pax-connect/daemon/internal/historystore"
	"sync"
	"time"
)

// historyOwner only schedules bounded state publication; storage is owned by the
// independent log/traffic writers and collection by historyIngest.
type historyOwner struct {
	appMu                     sync.Mutex
	applicationInventory      *historyApplicationInventory
	cancel                    context.CancelFunc
	done                      chan struct{}
	lastPublished             time.Time
	storageDirectory          string
	storageOwner              uint32
	storageSampledAt          time.Time
	sqliteStorage             *pb.SQLiteStorageUsage
	publishedHistory          *pb.HistoryState
	publishedSettingsRevision uint64
	publishedDay              string
	publishedLiveCursor       historystore.Cursor
	publishedLiveKnown        bool
	meta                      historyMetadata
	clock                     func() time.Time // read-side clock; nil means time.Now (tests inject)
}

// now is the read-side wall clock for calendar-window queries.
func (c *Controller) now() time.Time {
	if h := c.history; h != nil && h.clock != nil {
		return h.clock()
	}
	return time.Now()
}

// timeUntilNextMidnight computes the exact duration until the next local calendar day rollover (+1s)
// so history_publish wakes once per day when idle instead of polling periodically.
func timeUntilNextMidnight(now time.Time) time.Duration {
	local := now.In(time.Local)
	next := time.Date(local.Year(), local.Month(), local.Day()+1, 0, 0, 1, 0, time.Local)
	d := next.Sub(local)
	if d < time.Second {
		return time.Second
	}
	return d
}

// ConfigureHistory initializes history publication without opening or mutating the old library.
func (c *Controller) ConfigureHistory(ctx context.Context, directory string, owner uint32) error {
	lifetime, cancel := context.WithCancel(ctx)
	h := &historyOwner{cancel: cancel, done: make(chan struct{}), storageDirectory: directory, storageOwner: owner}
	c.history = h
	// R6: at most one publish per cadence.HistoryPublish. Purely event-driven via c.logsChanged;
	// a single exact-midnight one-shot timer handles calendar day rollover with zero background polling.
	loop := cadence.Loop{
		Name:     "history_publish",
		RunFirst: true,
		Interval: func() time.Duration { return timeUntilNextMidnight(c.now()) },
		Wake:     []<-chan struct{}{c.logsChanged},
		Run: func(ctx context.Context) (bool, error) {
			if wait := cadence.HistoryPublish - time.Since(h.lastPublished); wait > 0 && !cadence.Wait(ctx, wait) {
				return false, nil
			}
			c.publishHistory(ctx)
			return true, nil
		},
	}
	go func() {
		defer close(h.done)
		loop.Serve(lifetime)
	}()
	return nil
}

// CloseHistory joins the publication owner after capture and both database jobs stop.
func (c *Controller) CloseHistory(ctx context.Context) error {
	if c.history == nil {
		return nil
	}
	c.history.cancel()
	select {
	case <-c.history.done:
		return nil
	case <-ctx.Done():
		return ctx.Err()
	}
}

func (c *Controller) drainHistory(ctx context.Context) {
	if t := c.trafficJob(); t != nil {
		_ = t.Flush(ctx)
	}
}
