package controller

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"testing"
	"time"

	"pax-connect/daemon/internal/config"
	"pax-connect/daemon/internal/historystore"
)

var logsEpoch = time.Date(2026, 10, 26, 8, 0, 0, 0, time.UTC)

type logsHarness struct {
	t         *testing.T
	base, dir string
	journal   *historystore.Journal
	logs      *historystore.Logs
	l         *historyLogs
	consumers *journalConsumers
	clock     time.Time
}

func newLogsHarness(t *testing.T) *logsHarness {
	t.Helper()
	parent, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	base := filepath.Join(parent, "Application Support")
	if err = os.Mkdir(base, 0700); err != nil {
		t.Fatal(err)
	}
	dir := filepath.Join(base, "history")
	ctx := context.Background()
	j, err := historystore.OpenJournal(dir, uint32(os.Geteuid()))
	if err != nil {
		t.Fatal(err)
	}
	logs, _, err := historystore.OpenLogs(ctx, dir, uint32(os.Geteuid()))
	if err != nil {
		_ = j.Close()
		t.Fatal(err)
	}
	h := &logsHarness{t: t, base: base, dir: dir, journal: j, logs: logs, clock: logsEpoch}
	h.consumers = newJournalConsumers()
	if err = h.consumers.Register(HistoryConsumerLogs, historystore.Cursor{}); err != nil {
		t.Fatal(err)
	}
	h.l, err = newHistoryLogs(ctx, logs, j, h.consumers)
	if err != nil {
		t.Fatal(err)
	}
	h.l.now = func() time.Time { return h.clock }
	t.Cleanup(func() {
		_ = j.Close()
		_ = logs.Close()
	})
	return h
}

func (h *logsHarness) appendRows(rows []config.Observation) historystore.Cursor {
	h.t.Helper()
	jrows := make([]historystore.Observation, 0, len(rows))
	var cursor historystore.Cursor
	at := h.clock
	for _, o := range rows {
		jrows = append(jrows, journalRecord(o))
		cursor = historystore.Cursor{Session: o.Session, Seq: o.Sequence}
		at = o.At
	}
	if err := h.journal.Append(context.Background(), at, jrows, cursor); err != nil {
		h.t.Fatal(err)
	}
	return cursor
}

func (h *logsHarness) appendGap(g journalGap, at time.Time, rows []config.Observation) historystore.Cursor {
	h.t.Helper()
	jrows := []historystore.Observation{g.observation(at)}
	var cursor historystore.Cursor
	for _, o := range rows {
		jrows = append(jrows, journalRecord(o))
		cursor = historystore.Cursor{Session: o.Session, Seq: o.Sequence}
	}
	if err := h.journal.Append(context.Background(), at, jrows, cursor); err != nil {
		h.t.Fatal(err)
	}
	return cursor
}

// settle runs one-pass steps until the writer goes idle at the poll interval.
func (h *logsHarness) settle() {
	h.t.Helper()
	for range 100 {
		switch d := h.l.step(context.Background()); d {
		case logsPollInterval:
			return
		case 0:
		default:
			h.t.Fatalf("writer backed off by %v", d)
		}
	}
	h.t.Fatal("writer never went idle")
}

func testLogFlow(key string) *config.FlowFact {
	return &config.FlowFact{Key: key, StartedAt: logsEpoch, Direction: "proxy", RouteID: "route-a",
		RouteName: "Route A", Domain: key + ".example.test", Transport: "tcp", ApplicationID: "app-a", Application: "App A"}
}

func cloneLogFlow(f *config.FlowFact) *config.FlowFact {
	copy := *f
	return &copy
}

func logObservation(seq uint64, kind string, f *config.FlowFact, up, down uint64, raw, level string) config.Observation {
	return config.Observation{Session: "s", Sequence: seq, At: logsEpoch.Add(time.Duration(seq) * time.Second),
		Kind: kind, Flow: f, Upload: up, Download: down, Raw: raw, Level: level}
}

func readLogState(t *testing.T, logs *historystore.Logs) (map[string]config.LogConnectionSummary, []config.HistoryEvent, map[string]string) {
	t.Helper()
	summaries := map[string]config.LogConnectionSummary{}
	diagnostics := map[string]string{}
	ctx := context.Background()
	if err := logs.Columns().EachConnection(ctx, func(v config.LogConnectionSummary) error { summaries[v.Fact.Key] = v; return nil }); err != nil {
		t.Fatal(err)
	}
	var events []config.HistoryEvent
	if err := logs.Columns().EachEvent(ctx, func(e config.HistoryEvent) error { events = append(events, e); return nil }); err != nil {
		t.Fatal(err)
	}
	rows, err := logs.Reader().Query(`SELECT flow_key,seq,at_ms,text FROM diagnostics ORDER BY flow_key,seq`)
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = rows.Close() }()
	for rows.Next() {
		var flow, text string
		var seq, at int64
		if err = rows.Scan(&flow, &seq, &at, &text); err != nil {
			t.Fatal(err)
		}
		diagnostics[fmt.Sprintf("%s|%020d", flow, seq)] = fmt.Sprintf("%d|%s", at, text)
	}
	if err = rows.Err(); err != nil {
		t.Fatal(err)
	}
	return summaries, events, diagnostics
}

func pretty(v any) string {
	raw, _ := json.MarshalIndent(v, "", "  ")
	return string(raw)
}
