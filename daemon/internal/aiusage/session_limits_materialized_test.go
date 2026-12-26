package aiusage

import (
	"bytes"
	"context"
	"encoding/json"
	"testing"
	"time"

	"google.golang.org/protobuf/proto"
	pb "pax-connect/daemon/gen/proto/paxv1"
)

func TestParseRawLimitDetailsExactParityWithJSON(t *testing.T) {
	p0 := 3.0
	p1 := 0.15
	ctxLimit := int64(512000)
	samples := []string{
		"",
		"{}",
		`{"ServiceSource":"official_account","Prices":[null,null,null,null],"Billed":[0,0,0,0]}`,
		`{"ServiceSource":"relay_api","Prices":[3,0.15,null,15],"Billed":[120,340,560,780],"ReasoningEffort":"high","NativeContextLimit":1000000}`,
		`{"ServiceSource":"unknown","ReasoningEffort":"x\"high","Prices":[1.5],"Billed":[1,2,3]}`,
		`{"Nested":{"a":[1,{"b":"c"}]},"NativeContextLimit":null,"Prices":[null],"Billed":[10,20,30]}`,
	}
	marshaled, err := json.Marshal(Details{
		ServiceSource:      "unknown",
		Prices:             [4]*float64{&p0, &p1, nil, nil},
		Billed:             [4]int64{111, 222, 333, 444},
		ReasoningEffort:    "medium",
		NativeContextLimit: &ctxLimit,
		PriceVersion:       antigravityPriceVersion,
	})
	if err != nil {
		t.Fatal(err)
	}
	samples = append(samples, string(marshaled))

	for i, raw := range samples {
		var got parsedLimitDetails
		if !parseRawLimitDetails(raw, &got) {
			t.Fatalf("sample %d failed fast/fallback parse: %q", i, raw)
		}
		var want fallbackLimitDetails
		if raw != "" && raw != "{}" {
			if err := json.Unmarshal([]byte(raw), &want); err != nil {
				t.Fatalf("sample %d invalid json: %v", i, err)
			}
		}
		wantHasPrice := len(want.Prices[0]) > 0 && string(want.Prices[0]) != "null"
		if got.ServiceSource != want.ServiceSource ||
			got.HasInputPrice != wantHasPrice ||
			got.Billed != want.Billed ||
			got.ReasoningEffort != want.ReasoningEffort ||
			(got.NativeContextLimit == nil) != (want.NativeContextLimit == nil) ||
			(got.NativeContextLimit != nil && *got.NativeContextLimit != *want.NativeContextLimit) {
			t.Fatalf("sample %d mismatch:\n got=%+v\nwant=%+v (hasPrice=%v)\nraw=%s", i, got, want, wantHasPrice, raw)
		}
	}
}

func TestAnalyzeLimitsEncodedSnapshotCacheAndClosedHistory(t *testing.T) {
	ctx := context.Background()
	loc := time.Local
	today := time.Date(2026, 12, 26, 0, 0, 0, 0, loc)
	now := today.Add(2 * time.Hour)
	tomorrow := today.AddDate(0, 0, 1)
	yesterday := today.AddDate(0, 0, -1)
	dayBefore := today.AddDate(0, 0, -2)

	h := home(t)
	s := openAt(t, h, &now, nil)
	price := 3.0
	reqs := []Request{
		{CLI: "antigravity", Key: "y1", Session: "s-old", Model: "gemini-4-neon", At: yesterday.Add(time.Hour).UnixMilli(), Input: 50000, Read: 40000, Costs: [4]int64{30000, 6000, 0, 10000}, Details: Details{Prices: [4]*float64{&price}}},
		{CLI: "antigravity", Key: "t1", Session: "s-today", Model: "gemini-4-neon", At: today.Add(30 * time.Minute).UnixMilli(), Input: 80000, Read: 60000, Costs: [4]int64{60000, 9000, 0, 15000}, Details: Details{Prices: [4]*float64{&price}}},
	}
	if err := s.commit(ctx, reqs, cursor{Path: "snap-1"}); err != nil {
		t.Fatal(err)
	}

	// 1. Cold query populates limit_snapshots_cache synchronously (must match fresh AnalyzeLimits byte-for-byte).
	compY := LimitComparisonRange{From: dayBefore.UnixMilli(), To: yesterday.UnixMilli()}
	encodedY, err := s.AnalyzeLimitsEncoded(ctx, yesterday.UnixMilli(), today.UnixMilli(), nil, compY)
	if err != nil {
		t.Fatal(err)
	}
	freshY, err := s.AnalyzeLimits(ctx, yesterday.UnixMilli(), today.UnixMilli(), nil, compY)
	if err != nil {
		t.Fatal(err)
	}
	wantY, err := proto.Marshal(EncodeAnalysis(freshY))
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(encodedY, wantY) {
		t.Fatalf("encoded yesterday snapshot diverged from fresh AnalyzeLimits")
	}

	// Verify persisted synchronously across reopen (reproduces short-lived pax-ai-helper exit).
	if err := s.Close(ctx); err != nil {
		t.Fatal(err)
	}
	s = openAt(t, h, &now, nil)
	defer func() { _ = s.Close(ctx) }()

	var cachedCount int
	if err := s.r.QueryRowContext(ctx, `SELECT count(*) FROM limit_snapshots_cache`).Scan(&cachedCount); err != nil || cachedCount != 1 {
		t.Fatalf("expected 1 persisted snapshot after reopen, got %d err=%v", cachedCount, err)
	}
	var baselineCount int
	if err := s.r.QueryRowContext(ctx, `SELECT count(*) FROM limit_baselines_cache`).Scan(&baselineCount); err != nil || baselineCount != 1 {
		t.Fatalf("expected 1 persisted baseline after reopen, got %d err=%v", baselineCount, err)
	}

	// 2. Append a new request TODAY (bumps revision); closed yesterday snapshot must stay valid,
	// while today snapshot must reflect the new request.
	compT := LimitComparisonRange{From: yesterday.UnixMilli(), To: today.UnixMilli()}
	encodedT1, err := s.AnalyzeLimitsEncoded(ctx, today.UnixMilli(), tomorrow.UnixMilli(), nil, compT)
	if err != nil {
		t.Fatal(err)
	}
	if err := s.commit(ctx, []Request{
		{CLI: "antigravity", Key: "t2", Session: "s-today", Model: "gemini-4-neon", At: today.Add(time.Hour).UnixMilli(), Input: 120000, Read: 100000, Costs: [4]int64{60000, 15000, 0, 20000}, Details: Details{Prices: [4]*float64{&price}}},
	}, cursor{Path: "snap-2"}); err != nil {
		t.Fatal(err)
	}
	// Closed yesterday cache hit: exact same bytes even after today's revision bump.
	encodedYAfter, err := s.AnalyzeLimitsEncoded(ctx, yesterday.UnixMilli(), today.UnixMilli(), nil, compY)
	if err != nil || !bytes.Equal(encodedYAfter, wantY) {
		t.Fatalf("closed yesterday snapshot should remain valid after today's commit: err=%v", err)
	}
	// Open today window must invalidate and show 2 requests.
	encodedT2, err := s.AnalyzeLimitsEncoded(ctx, today.UnixMilli(), tomorrow.UnixMilli(), nil, compT)
	if err != nil || bytes.Equal(encodedT2, encodedT1) {
		t.Fatalf("today snapshot did not refresh after revision bump: err=%v", err)
	}
	var pbT2 pb.AIUsageAnalysis
	if err := proto.Unmarshal(encodedT2, &pbT2); err != nil || pbT2.Limits.Summary.Requests != 2 {
		t.Fatalf("expected 2 requests in updated today snapshot, got %+v err=%v", pbT2.Limits, err)
	}
}

func TestRefreshLimitsCachesIncrementalRollupExactParity(t *testing.T) {
	ctx := context.Background()
	loc := time.Local
	today := time.Date(2026, 12, 26, 0, 0, 0, 0, loc)
	now := today.Add(3 * time.Hour)
	tomorrow := today.AddDate(0, 0, 1)
	yesterday := today.AddDate(0, 0, -1)
	retainedFrom := now.AddDate(0, 0, -93).UnixMilli()

	s := openAt(t, home(t), &now, nil)
	defer func() { _ = s.Close(ctx) }()
	price := 3.0

	if err := s.commit(ctx, []Request{
		{CLI: "antigravity", Key: "a1", Session: "s1", Model: "gemini-4-neon", At: yesterday.Add(time.Hour).UnixMilli(), Input: 50000, Read: 40000, Costs: [4]int64{30000, 6000, 0, 10000}, Details: Details{Prices: [4]*float64{&price}}},
		{CLI: "codex", Key: "b1", Session: "s2", Model: "gpt-6.1-sol", At: yesterday.Add(2 * time.Hour).UnixMilli(), Input: 90000, Read: 70000, Costs: [4]int64{40000, 7000, 0, 12000}, Details: Details{Prices: [4]*float64{&price}}},
		{CLI: "antigravity", Key: "a2", Session: "s1", Model: "gemini-4-neon", At: today.Add(time.Hour).UnixMilli(), Input: 150000, Read: 120000, Costs: [4]int64{90000, 18000, 0, 25000}, Details: Details{Prices: [4]*float64{&price}}},
	}, cursor{Path: "roll-1"}); err != nil {
		t.Fatal(err)
	}

	// Bootstrap full rollups + canonical snapshots.
	wrote, err := s.RefreshLimitsCaches(ctx, s.DrainDirtySessions())
	if err != nil || !wrote {
		t.Fatalf("bootstrap RefreshLimitsCaches wrote=%v err=%v", wrote, err)
	}
	// Second immediate call must be a no-op (< 1ms).
	wroteAgain, err := s.RefreshLimitsCaches(ctx, nil)
	if err != nil || wroteAgain {
		t.Fatalf("expected second RefreshLimitsCaches to be no-op: wrote=%v err=%v", wroteAgain, err)
	}

	// Incremental update to ONLY s1.
	if err := s.commit(ctx, []Request{
		{CLI: "antigravity", Key: "a3", Session: "s1", Model: "gemini-4-neon", At: today.Add(2 * time.Hour).UnixMilli(), Input: 400000, Read: 360000, Costs: [4]int64{120000, 54000, 0, 40000}, Details: Details{Prices: [4]*float64{&price}}},
	}, cursor{Path: "roll-2"}); err != nil {
		t.Fatal(err)
	}
	dirty := s.DrainDirtySessions()
	if len(dirty) != 1 || dirty[0] != (SessionKey{CLI: "antigravity", Session: "s1"}) {
		t.Fatalf("unexpected dirty sessions: %+v", dirty)
	}
	wroteInc, err := s.RefreshLimitsCaches(ctx, dirty)
	if err != nil || !wroteInc {
		t.Fatalf("incremental RefreshLimitsCaches wrote=%v err=%v", wroteInc, err)
	}

	// Golden Reference parity: every row in limit_session_rollups must match fresh full 93d AnalyzeLimits byte-for-byte.
	golden, err := s.AnalyzeLimits(ctx, retainedFrom, tomorrow.UnixMilli(), nil)
	if err != nil || golden.Limits == nil {
		t.Fatalf("golden AnalyzeLimits: %v", err)
	}
	goldenByKey := map[SessionKey][]byte{}
	for _, pbRow := range encodeLimitRows(golden.Limits.Primary) {
		raw, err := proto.Marshal(pbRow)
		if err != nil {
			t.Fatal(err)
		}
		goldenByKey[SessionKey{CLI: pbRow.Cli, Session: pbRow.SessionId}] = raw
	}

	rows, err := s.r.QueryContext(ctx, `SELECT cli,session,payload FROM limit_session_rollups`)
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = rows.Close() }()
	seen := 0
	for rows.Next() {
		var cli, sid string
		var payload []byte
		if err := rows.Scan(&cli, &sid, &payload); err != nil {
			t.Fatal(err)
		}
		seen++
		k := SessionKey{CLI: cli, Session: sid}
		want, ok := goldenByKey[k]
		if !ok {
			t.Fatalf("unexpected rollup key %+v", k)
		}
		if !bytes.Equal(payload, want) {
			t.Fatalf("rollup parity mismatch for %+v", k)
		}
	}
	if seen != len(goldenByKey) {
		t.Fatalf("rollup count mismatch: got %d want %d", seen, len(goldenByKey))
	}
}
