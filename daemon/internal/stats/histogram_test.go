package stats

import (
	"encoding/json"
	"testing"
)

func TestLogHistogram32QuantilesAndMerge(t *testing.T) {
	var h1, h2 LogHistogram32
	h1.Add(100)
	h1.Add(100)
	h2.Add(1000)

	h1.Merge(h2)
	if got := h1.Count(); got != 3 {
		t.Fatalf("Count = %d, want 3", got)
	}
	if p50 := h1.Quantile(50, 1000); p50 < 100 || p50 > 125 {
		t.Fatalf("P50 = %d, want in [100, 125]", p50)
	}
	if p95 := h1.Quantile(95, 1000); p95 != 1000 {
		t.Fatalf("P95 = %d, want 1000", p95)
	}
	if p99 := h1.Quantile(99, 850); p99 != 850 {
		t.Fatalf("P99 clamped = %d, want 850", p99)
	}
}

func TestLogHistogram32BinaryAndLegacyJSON(t *testing.T) {
	var h LogHistogram32
	for _, ms := range []uint64{0, 1, 15, 100, 420, 2500, 15000} {
		h.Add(ms)
	}
	raw := h.EncodeBinary()
	if len(raw) == 0 {
		t.Fatal("expected non-empty binary encoding")
	}
	decoded, err := DecodeLogHistogram32(raw)
	if err != nil {
		t.Fatalf("DecodeLogHistogram32 binary failed: %v", err)
	}
	if decoded != h {
		t.Fatalf("roundtrip mismatch:\ngot:  %v\nwant: %v", decoded.Bins, h.Bins)
	}

	// Legacy JSON compatibility: bin 22 -> ceil(1.25^21) = 109 ms -> maps to bin 14 (125ms)
	legacy, _ := json.Marshal(map[int]uint64{0: 1, 22: 2, 32: 1})
	fromJSON, err := DecodeLogHistogram32(legacy)
	if err != nil {
		t.Fatalf("DecodeLogHistogram32 legacy JSON failed: %v", err)
	}
	if fromJSON.Count() != 4 {
		t.Fatalf("legacy Count = %d, want 4", fromJSON.Count())
	}
	if fromJSON.Bins[0] != 1 {
		t.Fatalf("legacy bin 0 = %d, want 1", fromJSON.Bins[0])
	}

	// Empty histogram
	var empty LogHistogram32
	if empty.EncodeBinary() != nil {
		t.Fatal("expected nil binary for empty histogram")
	}
	emptyDecoded, err := DecodeLogHistogram32(nil)
	if err != nil || !emptyDecoded.IsEmpty() {
		t.Fatalf("empty decode failed: %v, empty=%v", err, emptyDecoded.IsEmpty())
	}
}

func TestRingBuffer(t *testing.T) {
	var r RingBuffer[int]
	if r.Len() != 0 || r.Slice() != nil {
		t.Fatal("expected empty ring buffer")
	}
	for i := 1; i <= 5; i++ {
		r.Push(i)
	}
	if r.Len() != 5 {
		t.Fatalf("Len = %d, want 5", r.Len())
	}
	for i := 6; i <= 25; i++ {
		r.Push(i)
	}
	if r.Len() != RingBufferCap {
		t.Fatalf("Len = %d, want %d", r.Len(), RingBufferCap)
	}
	got := r.Slice()
	for i := 0; i < RingBufferCap; i++ {
		want := i + 6
		if got[i] != want || r.At(i) != want {
			t.Fatalf("index %d: got slice=%d at=%d, want %d", i, got[i], r.At(i), want)
		}
	}
	r.Reset()
	if r.Len() != 0 {
		t.Fatalf("after Reset Len = %d, want 0", r.Len())
	}
}
