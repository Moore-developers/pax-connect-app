package historystore

import (
	"context"
	"errors"
	"os"
	"sync"
	"testing"
	"time"
)

func TestJournalCacheMidFramePaginationRingAndOffsetCache(t *testing.T) {
	dir := historyDir(t)
	ctx := context.Background()
	j := mustJournal(t, dir)

	// Single WAL frame with 10 records.
	batch := make([]Observation, 10)
	for i := range batch {
		batch[i] = obs("s", uint64(i+1))
	}
	if err := j.Append(ctx, baseHour, batch, Cursor{"s", 10}); err != nil {
		t.Fatal(err)
	}

	// Verify mid-frame pagination via Tail Ring (live Journal).
	verifyPaginated := func(label string, jr *Journal) {
		t.Helper()
		var got []uint64
		cur := Cursor{}
		for {
			rows, err := jr.ReadAfter(ctx, cur, 3)
			if err != nil {
				t.Fatalf("%s: ReadAfter(%+v): %v", label, cur, err)
			}
			if len(rows) == 0 {
				break
			}
			for _, r := range rows {
				got = append(got, r.Seq)
			}
			last := rows[len(rows)-1]
			cur = Cursor{Session: last.Session, Seq: last.Seq}
		}
		if len(got) != 10 {
			t.Fatalf("%s: got %d records (%v), want 10", label, len(got), got)
		}
		for i, seq := range got {
			if seq != uint64(i+1) {
				t.Fatalf("%s: idx %d got seq %d, want %d", label, i, seq, i+1)
			}
		}
	}

	verifyPaginated("live-ring", j)
	if err := j.Close(); err != nil {
		t.Fatal(err)
	}

	// Reopen Journal (empty Tail Ring) to exercise cold-start + Offset Cache mid-frame seek.
	restarted := mustJournal(t, dir)
	verifyPaginated("restarted-offset-cache", restarted)
}

func TestJournalCacheRingOverflowFallsBackToOffsetCache(t *testing.T) {
	dir := historyDir(t)
	ctx := context.Background()
	j := mustJournal(t, dir)

	const total = journalTailRingCapacity + 400
	const batchSize = 50
	for start := 1; start <= total; start += batchSize {
		end := start + batchSize - 1
		if end > total {
			end = total
		}
		batch := make([]Observation, 0, end-start+1)
		for seq := start; seq <= end; seq++ {
			batch = append(batch, obs("s", uint64(seq)))
		}
		hour := baseHour
		if start > total/2 {
			hour = baseHour.Add(time.Hour)
		}
		if err := j.Append(ctx, hour, batch, Cursor{"s", uint64(end)}); err != nil {
			t.Fatal(err)
		}
	}

	// Read from seq 1 (evicted from 4096-slot ring) in chunks of 173 (misaligned with batchSize=50).
	cur := Cursor{Session: "s", Seq: 1}
	var count int
	wantSeq := uint64(2)
	for {
		rows, err := j.ReadAfter(ctx, cur, 173)
		if err != nil {
			t.Fatalf("ReadAfter(%+v): %v", cur, err)
		}
		if len(rows) == 0 {
			break
		}
		for _, r := range rows {
			if r.Seq != wantSeq {
				t.Fatalf("got seq %d, want %d", r.Seq, wantSeq)
			}
			wantSeq++
			count++
		}
		last := rows[len(rows)-1]
		cur = Cursor{Session: last.Session, Seq: last.Seq}
	}
	if count != total-1 {
		t.Fatalf("read %d records, want %d", count, total-1)
	}
}

func TestJournalCacheDetectsExternalCorruption(t *testing.T) {
	dir := historyDir(t)
	ctx := context.Background()
	j := mustJournal(t, dir)

	if err := j.Append(ctx, baseHour, []Observation{obs("s", 1), obs("s", 2)}, Cursor{"s", 2}); err != nil {
		t.Fatal(err)
	}
	// Warm both caches.
	if rows, err := j.ReadAfter(ctx, Cursor{"s", 1}, 10); err != nil || len(rows) != 1 {
		t.Fatalf("warm read: rows=%d err=%v", len(rows), err)
	}

	// Externally corrupt the active WAL file (different size/mtime).
	path := j.path(baseHour)
	if err := os.WriteFile(path, []byte("corrupted-wal-bytes"), 0600); err != nil {
		t.Fatal(err)
	}
	_, err := j.ReadAfter(ctx, Cursor{"s", 2}, 10)
	var dmg *JournalDamage
	if !errors.As(err, &dmg) {
		t.Fatalf("expected JournalDamage after external corruption, got %v", err)
	}
}

func TestJournalCacheConcurrentWriterAndMultiConsumers(t *testing.T) {
	dir := historyDir(t)
	ctx := context.Background()
	j := mustJournal(t, dir)

	const total = 1200
	var wg sync.WaitGroup
	errs := make(chan error, 3)

	// Writer goroutine across 2 hours.
	wg.Add(1)
	go func() {
		defer wg.Done()
		for seq := 1; seq <= total; seq += 10 {
			batch := make([]Observation, 0, 10)
			for s := seq; s < seq+10 && s <= total; s++ {
				batch = append(batch, obs("live", uint64(s)))
			}
			hour := baseHour
			if seq > total/2 {
				hour = baseHour.Add(time.Hour)
			}
			last := batch[len(batch)-1]
			if err := j.Append(ctx, hour, batch, Cursor{"live", last.Seq}); err != nil {
				errs <- err
				return
			}
		}
	}()

	// Two independent consumers with different batch limits.
	for _, limit := range []int{7, 31} {
		wg.Add(1)
		go func(lim int) {
			defer wg.Done()
			cur := Cursor{}
			var got uint64
			deadline := time.Now().Add(10 * time.Second)
			for got < total {
				if time.Now().After(deadline) {
					errs <- errors.New("consumer timed out waiting for records")
					return
				}
				rows, err := j.ReadAfter(ctx, cur, lim)
				if err != nil {
					errs <- err
					return
				}
				for _, r := range rows {
					got++
					if r.Seq != got {
						errs <- errors.New("out-of-order or duplicate record")
						return
					}
				}
				if len(rows) > 0 {
					last := rows[len(rows)-1]
					cur = Cursor{Session: last.Session, Seq: last.Seq}
				} else {
					time.Sleep(time.Millisecond)
				}
			}
		}(limit)
	}

	wg.Wait()
	close(errs)
	for err := range errs {
		t.Fatal(err)
	}
}
