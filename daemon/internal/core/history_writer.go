package core

import (
	"context"
	"encoding/json"
	"sync"
	"time"

	"pax-connect/daemon/internal/config"
	"pax-connect/daemon/internal/historystore"
)

const (
	coreHistoryBatchLimit = 256
	coreHistoryFlushDelay = 1500 * time.Millisecond
)

// directHistoryWriter persists pax-core observations directly into the hourly append-only
// historystore.Journal (YYYYMMDDHH.wal, owned by OwnerUID) so zero logs/traffic are lost
// when the main window and ephemeral pax-connectd have exited (Pax Connect 2.0 M4).
type directHistoryWriter struct {
	journal *historystore.Journal
	ch      chan config.Observation
	done    chan struct{}
	cancel  context.CancelFunc
	once    sync.Once
}

func startDirectHistoryWriter(parentCtx context.Context, historyDir string, ownerUID uint32) (*directHistoryWriter, error) {
	if historyDir == "" {
		return nil, nil
	}
	journal, err := historystore.OpenJournal(historyDir, ownerUID)
	if err != nil {
		return nil, err
	}
	ctx, cancel := context.WithCancel(parentCtx)
	w := &directHistoryWriter{
		journal: journal,
		ch:      make(chan config.Observation, coreHistoryBatchLimit*2),
		done:    make(chan struct{}),
		cancel:  cancel,
	}
	go w.loop(ctx)
	return w, nil
}

// Enqueue records one observation non-blockingly into the bounded batch ring.
func (w *directHistoryWriter) Enqueue(obs config.Observation) {
	if w == nil {
		return
	}
	select {
	case w.ch <- obs:
	default:
		// Bounded backpressure: never block sing-box packet forwarding.
	}
}

func (w *directHistoryWriter) loop(ctx context.Context) {
	defer close(w.done)
	defer func() { _ = w.journal.Close() }()

	buf := make([]historystore.Observation, 0, coreHistoryBatchLimit)
	var lastSession string
	var lastSeq uint64

	var timer *time.Timer
	var timerC <-chan time.Time
	stopTimer := func() {
		if timer != nil {
			timer.Stop()
			timer = nil
			timerC = nil
		}
	}
	defer stopTimer()

	flush := func() {
		stopTimer()
		if len(buf) == 0 || lastSession == "" {
			buf = buf[:0]
			return
		}
		cur := historystore.Cursor{Session: lastSession, Seq: lastSeq}
		_ = w.journal.Append(context.Background(), time.Now().UTC(), buf, cur)
		buf = buf[:0]
	}

	for {
		select {
		case <-ctx.Done():
			for {
				select {
				case obs := <-w.ch:
					if row, ok := encodeJournalObservation(obs); ok {
						buf = append(buf, row)
						lastSession = obs.Session
						lastSeq = obs.Sequence
						if len(buf) >= coreHistoryBatchLimit {
							flush()
						}
					}
				default:
					flush()
					return
				}
			}
		case obs := <-w.ch:
			if row, ok := encodeJournalObservation(obs); ok {
				buf = append(buf, row)
				lastSession = obs.Session
				lastSeq = obs.Sequence
				if len(buf) >= coreHistoryBatchLimit {
					flush()
				} else if timer == nil {
					timer = time.NewTimer(coreHistoryFlushDelay)
					timerC = timer.C
				}
			}
		case <-timerC:
			flush()
		}
	}
}

func encodeJournalObservation(obs config.Observation) (historystore.Observation, bool) {
	if obs.Session == "" {
		return historystore.Observation{}, false
	}
	body, err := json.Marshal(obs)
	if err != nil {
		return historystore.Observation{}, false
	}
	flowKey := ""
	if obs.Flow != nil {
		flowKey = obs.Flow.Key
	}
	atMs := obs.At.UnixMilli()
	if atMs <= 0 {
		atMs = time.Now().UnixMilli()
	}
	return historystore.Observation{
		Session: obs.Session,
		Seq:     obs.Sequence,
		AtMs:    atMs,
		Kind:    obs.Kind,
		FlowKey: flowKey,
		Body:    body,
	}, true
}

func (w *directHistoryWriter) Close() {
	if w == nil {
		return
	}
	w.once.Do(func() {
		w.cancel()
		<-w.done
	})
}
