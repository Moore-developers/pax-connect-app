package historystore

import (
	"context"
	"testing"
	"time"
)

func TestMemoryJournalRingAndMultiConsumerCursors(t *testing.T) {
	ctx := context.Background()
	mj := NewMemoryJournal(4)
	defer mj.Shutdown()

	now := time.Now().UTC()
	batch1 := []Observation{
		{Session: "s1", Seq: 1, AtMs: now.UnixMilli(), Kind: "flow"},
		{Session: "s1", Seq: 2, AtMs: now.UnixMilli(), Kind: "flow"},
		{Session: "s1", Seq: 3, AtMs: now.UnixMilli(), Kind: "log"},
	}
	if err := mj.Append(ctx, now, batch1, Cursor{Session: "s1", Seq: 3}); err != nil {
		t.Fatalf("append batch1: %v", err)
	}

	cur, ok, err := mj.Cursor(ctx)
	if err != nil || !ok || cur != (Cursor{Session: "s1", Seq: 3}) {
		t.Fatalf("unexpected cursor: %+v ok=%v err=%v", cur, ok, err)
	}
	tail, err := mj.Tail(ctx)
	if err != nil || tail != (Cursor{Session: "s1", Seq: 3}) {
		t.Fatalf("unexpected tail: %+v err=%v", tail, err)
	}

	// Consumer 1 reads first 2 rows.
	rows, err := mj.ReadAfter(ctx, Cursor{}, 2)
	if err != nil || len(rows) != 2 || rows[0].Seq != 1 || rows[1].Seq != 2 {
		t.Fatalf("consumer 1 initial read: %+v err=%v", rows, err)
	}
	// Consumer 1 resumes from seq=2 -> gets seq=3.
	rows, err = mj.ReadAfter(ctx, Cursor{Session: "s1", Seq: 2}, 10)
	if err != nil || len(rows) != 1 || rows[0].Seq != 3 {
		t.Fatalf("consumer 1 resume read: %+v err=%v", rows, err)
	}
	// Caught-up consumer gets empty slice in O(1).
	rows, err = mj.ReadAfter(ctx, Cursor{Session: "s1", Seq: 3}, 10)
	if err != nil || len(rows) != 0 {
		t.Fatalf("caught-up read should be empty, got %+v err=%v", rows, err)
	}

	// Append 3 more rows -> wraps capacity=4, keeping seq 3,4,5,6.
	batch2 := []Observation{
		{Session: "s1", Seq: 4, AtMs: now.UnixMilli(), Kind: "flow"},
		{Session: "s1", Seq: 5, AtMs: now.UnixMilli(), Kind: "flow"},
		{Session: "s1", Seq: 6, AtMs: now.UnixMilli(), Kind: "flow"},
	}
	if err := mj.Append(ctx, now, batch2, Cursor{Session: "s1", Seq: 6}); err != nil {
		t.Fatalf("append batch2: %v", err)
	}
	// Consumer whose cursor (seq=1) was evicted resumes at oldest live entry (seq=3).
	rows, err = mj.ReadAfter(ctx, Cursor{Session: "s1", Seq: 1}, 10)
	if err != nil || len(rows) != 4 || rows[0].Seq != 3 || rows[3].Seq != 6 {
		t.Fatalf("evicted cursor read: %+v err=%v", rows, err)
	}
	if files, err := mj.Files(); err != nil || len(files) != 0 {
		t.Fatalf("memory journal must write zero files: %+v err=%v", files, err)
	}
}
