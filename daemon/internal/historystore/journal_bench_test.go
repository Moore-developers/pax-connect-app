package historystore

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func BenchmarkJournalAppend256(b *testing.B) {
	parent, err := filepath.EvalSymlinks(b.TempDir())
	if err != nil {
		b.Fatal(err)
	}
	base := filepath.Join(parent, "Application Support")
	if err = os.Mkdir(base, 0700); err != nil {
		b.Fatal(err)
	}
	dir := filepath.Join(base, "history")
	ctx := context.Background()
	j, err := OpenJournal(dir, uint32(os.Geteuid()))
	if err != nil {
		b.Fatal(err)
	}
	defer func() { _ = j.Close() }()

	body := []byte(`{"Session":"bench","Sequence":1,"At":"2026-12-07T00:00:00Z","Kind":"started","Flow":{"Key":"bench/1/1","Domain":"api.example.com","IP":"93.184.216.34","Port":443,"Transport":"tcp","RouteID":"pax-node-1","RouteName":"Tokyo 01","Direction":"proxy","Process":"/Applications/Safari.app/Contents/MacOS/Safari"}}`)
	hour := time.Date(2026, 12, 7, 10, 0, 0, 0, time.UTC)
	batch := make([]Observation, 256)
	var seq uint64
	b.ReportAllocs()
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		for k := range batch {
			seq++
			batch[k] = Observation{
				Session: "bench",
				Seq:     seq,
				AtMs:    hour.UnixMilli() + int64(seq),
				Kind:    "started",
				FlowKey: fmt.Sprintf("bench/1/%d", seq),
				Body:    body,
			}
		}
		if err := j.Append(ctx, hour, batch, Cursor{Session: "bench", Seq: seq}); err != nil {
			b.Fatal(err)
		}
	}
	b.StopTimer()
	events := float64(b.N * 256)
	b.ReportMetric(events/b.Elapsed().Seconds(), "events/s")
}
