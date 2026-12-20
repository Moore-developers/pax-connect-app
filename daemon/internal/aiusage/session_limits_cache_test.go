package aiusage

import (
	"context"
	"testing"
	"time"
)

func TestCacheBandsThresholdsAndColdStart(t *testing.T) {
	ctx := context.Background()
	now := time.Date(2026, 12, 4, 12, 0, 0, 0, time.UTC)
	s := openAt(t, home(t), &now, nil)
	defer func() { _ = s.Close(ctx) }()
	from := now.Add(-2 * time.Hour).UnixMilli()
	to := now.Add(time.Hour).UnixMilli()
	price := 2.0
	requests := []Request{
		// seq 0 cold start: 100% uncached stays normal cache (0)
		{CLI: "codex", Key: "r0", Session: "s1", Model: "gpt-6.1-sol", At: from + 1000, Input: 100000, Read: 0, Costs: [4]int64{10000, 0, 0, 0}, Details: Details{Prices: [4]*float64{&price}}, turn: "t0"},
		// seq 1: (100000 - 70001) / 100000 = 0.29999 < 0.30 -> normal cache (0)
		{CLI: "codex", Key: "r1", Session: "s1", Model: "gpt-6.1-sol", At: from + 2000, Input: 100000, Read: 70001, Costs: [4]int64{5000, 5000, 0, 0}, Details: Details{Prices: [4]*float64{&price}}, turn: "t1"},
		// seq 2: (100000 - 70000) / 100000 = 0.30 -> cache rewrite (1)
		{CLI: "codex", Key: "r2", Session: "s1", Model: "gpt-6.1-sol", At: from + 3000, Input: 100000, Read: 70000, Costs: [4]int64{20000, 10000, 0, 0}, Details: Details{Prices: [4]*float64{&price}}, turn: "t2"},
		// seq 3: input 280000 > limit 272000 -> over limit (2) despite high hit rate
		{CLI: "codex", Key: "r3", Session: "s1", Model: "gpt-6.1-sol", At: from + 4000, Input: 280000, Read: 270000, Costs: [4]int64{40000, 30000, 0, 0}, Details: Details{Prices: [4]*float64{&price}}, turn: "t3"},
		// separate custom unconfigured model session: cold start normal, rewrite contributes to Summary.CacheBands
		{CLI: "dsh", Key: "d0", Session: "s2", Model: "custom-model", At: from + 1000, Input: 400000, Read: 0, Costs: [4]int64{25000, 0, 0, 0}, Details: Details{Prices: [4]*float64{&price}}},
		{CLI: "dsh", Key: "d1", Session: "s2", Model: "custom-model", At: from + 2000, Input: 500000, Read: 200000, Costs: [4]int64{35000, 5000, 0, 0}, Details: Details{Prices: [4]*float64{&price}}},
	}
	if err := s.commit(ctx, requests, cursor{Path: "cache-bands-fixture"}); err != nil {
		t.Fatal(err)
	}
	if _, err := s.w.ExecContext(ctx, `INSERT INTO analysis_turns VALUES('codex','s1','t2',?,1,1)`, from+3000); err != nil {
		t.Fatal(err)
	}

	all, err := s.AnalyzeLimits(ctx, from, to, nil)
	if err != nil {
		t.Fatal(err)
	}
	sum := all.Limits.Summary
	// Normal: s1(0.01+0.01) + s2(0.025) = 0.045; Rewrite: s1(0.03) + s2(0.04) = 0.07; Over: s1(0.07)
	closeLimit(t, sum.CacheBands[0].Money.Official, 0.045)
	closeLimit(t, sum.CacheBands[1].Money.Official, 0.070)
	closeLimit(t, sum.CacheBands[2].Money.Official, 0.070)
	if sum.CacheBands[0].Requests != 3 || sum.CacheBands[1].Requests != 2 || sum.CacheBands[2].Requests != 1 {
		t.Fatalf("cache band requests %+v", sum.CacheBands)
	}
	closeLimit(t, sum.Input.Official, 0.185)
	// Both sessions have problemSpend < $1.00 materiality floor, so neither flags ProblemSessions.
	if sum.ProblemSessions != 0 || sum.Sessions != 2 || len(sum.Clients) != 2 {
		t.Fatalf("summary counts %+v", sum)
	}
	if sum.Clients[0].CLI != "codex" || sum.Clients[1].CLI != "dsh" {
		t.Fatalf("clients order %+v", sum.Clients)
	}

	sel, err := s.AnalyzeLimits(ctx, from, to, []SessionKey{{"codex", "s1"}})
	if err != nil {
		t.Fatal(err)
	}
	reqs := sel.Limits.Trend.Requests
	if len(reqs) != 4 {
		t.Fatalf("trend count %d", len(reqs))
	}
	wantBands := []int32{0, 0, 1, 2}
	for i, w := range wantBands {
		if reqs[i].CacheBand != w {
			t.Fatalf("req %d cacheBand got %d want %d", i, reqs[i].CacheBand, w)
		}
	}
	if reqs[2].Compressed != true || reqs[1].Compressed || reqs[3].Compressed {
		t.Fatalf("compressed flags %+v", reqs)
	}
}

func TestMaterialityGatePresetsReadMultipleAndMixedTrendLine(t *testing.T) {
	// Verify presets: gpt-6-astra aligned to real 272k cliff; gemini-4-hydrogen/carbon/argon added.
	if l := modelLimit("gpt-6-astra"); l == nil || l.Warn != 250000 || l.Limit != 272000 || l.ReadBaseline == nil {
		t.Fatalf("gpt-6-astra preset %+v", l)
	}
	for _, m := range []string{"gemini-4-hydrogen", "gemini-4-helium", "gemini-helium-tiered-xhigh", "gemini-4-hydrogen-tiered-high", "gemini-4-carbon", "gemini-4-argon"} {
		l := modelLimit(m)
		if l == nil || l.Model != m || l.Warn != 300000 || l.Limit != 350000 || l.ReadBaseline == nil {
			t.Fatalf("%s preset %+v", m, l)
		}
		if (m == "gemini-4-helium" || m == "gemini-helium-tiered-xhigh" || m == "gemini-4-hydrogen-tiered-high") && *l.ReadBaseline != .0075 {
			t.Fatalf("%s read baseline got %v want 0.0075", m, *l.ReadBaseline)
		}
	}

	// Trimmed mean drops extreme low/high outliers.
	if got, ok := trimmedMean([]float64{0.001, 0.050, 0.052, 0.054, 0.999}); !ok || got < 0.0519 || got > 0.0521 {
		t.Fatalf("trimmedMean got %.4f ok=%v want 0.0520", got, ok)
	}

	ctx := context.Background()
	now := time.Date(2026, 12, 4, 12, 0, 0, 0, time.UTC)
	s := openAt(t, home(t), &now, nil)
	defer func() { _ = s.Close(ctx) }()
	from := now.Add(-2 * time.Hour).UnixMilli()
	to := now.Add(time.Hour).UnixMilli()
	price := 3.0

	// Session 1: gemini-4-neon (readBaseline = $0.015) has turn t1 with 4 high-waterline steps (~$0.075 read -> 5x),
	// then switches to an unconfigured custom model at low context; trend must retain the 350k reference line
	// and session ProblemSessions must count s1 (problemSpend >= $1.00) while ignoring low-dollar s2 ($0.20).
	requests := []Request{
		{CLI: "antigravity", Key: "g0", Session: "s1", Model: "gemini-4-neon", At: from + 1000, Input: 50000, Read: 0, Costs: [4]int64{150000, 0, 0, 0}, Details: Details{Prices: [4]*float64{&price}}, turn: "t0"},
		{CLI: "antigravity", Key: "g1", Session: "s1", Model: "gemini-4-neon", At: from + 2000, Input: 490000, Read: 485000, Costs: [4]int64{300000, 74000, 0, 0}, Details: Details{Prices: [4]*float64{&price}}, turn: "t1"},
		{CLI: "antigravity", Key: "g2", Session: "s1", Model: "gemini-4-neon", At: from + 3000, Input: 500000, Read: 495000, Costs: [4]int64{300000, 75000, 0, 0}, Details: Details{Prices: [4]*float64{&price}}, turn: "t1"},
		{CLI: "antigravity", Key: "g3", Session: "s1", Model: "gemini-4-neon", At: from + 4000, Input: 505000, Read: 500000, Costs: [4]int64{300000, 75000, 0, 0}, Details: Details{Prices: [4]*float64{&price}}, turn: "t1"},
		{CLI: "antigravity", Key: "g4", Session: "s1", Model: "gemini-4-neon", At: from + 5000, Input: 510000, Read: 505000, Costs: [4]int64{300000, 76000, 0, 0}, Details: Details{Prices: [4]*float64{&price}}, turn: "t1"},
		{CLI: "antigravity", Key: "g5", Session: "s1", Model: "custom-unconfigured", At: from + 6000, Input: 40000, Read: 35000, Costs: [4]int64{10000, 3000, 0, 0}, Details: Details{Prices: [4]*float64{&price}}, turn: "t2"},
		// Low-dollar deepseek session (< $1.00 problem spend) should NOT inflate ProblemSessions.
		{CLI: "dsh", Key: "d0", Session: "s2", Model: "deepseek-flash", At: from + 1000, Input: 320000, Read: 310000, Costs: [4]int64{100000, 100000, 0, 0}, Details: Details{Prices: [4]*float64{&price}}, turn: "t0"},
	}
	if err := s.commit(ctx, requests, cursor{Path: "materiality-fixture"}); err != nil {
		t.Fatal(err)
	}

	all, err := s.AnalyzeLimits(ctx, from, to, nil)
	if err != nil {
		t.Fatal(err)
	}
	if all.Limits.Summary.ProblemSessions != 1 {
		t.Fatalf("expected 1 material problem session, got %d", all.Limits.Summary.ProblemSessions)
	}
	var s1Row *LimitRow
	for i := range all.Limits.Primary {
		if all.Limits.Primary[i].Session == "s1" {
			s1Row = &all.Limits.Primary[i]
			break
		}
	}
	if s1Row == nil || s1Row.ReadMultiple == nil {
		t.Fatalf("expected ReadMultiple on s1 row, got %+v", s1Row)
	}
	// Turn t1 trimmed mean of [0.074, 0.075, 0.075, 0.076] = 0.075; anchor = 0.015 -> 5.0x.
	closeLimit(t, *s1Row.ReadMultiple, 5.0)

	sel, err := s.AnalyzeLimits(ctx, from, to, []SessionKey{{"antigravity", "s1"}})
	if err != nil {
		t.Fatal(err)
	}
	if sel.Limits.Trend == nil || sel.Limits.Trend.Lines == nil || sel.Limits.Trend.Lines.Limit != 350000 {
		t.Fatalf("expected mixed-model trend to retain 350k line, got %+v", sel.Limits.Trend)
	}
}

func TestCacheBandsRootRowSubagentsAndAgentChains(t *testing.T) {
	s, from, to := agentFixture(t)
	all, err := s.AnalyzeLimits(context.Background(), from, to, nil)
	if err != nil {
		t.Fatal(err)
	}
	got := map[string]int64{}
	for _, row := range all.Limits.Primary {
		got[row.CLI] = row.Subagents
	}
	if got["codex"] != 3 || got["claude"] != 1 || got["dsh"] != 1 {
		t.Fatalf("row subagents %+v", got)
	}
}

func TestLimitsCacheIncrementalAndInvalidation(t *testing.T) {
	ctx := context.Background()
	now := time.Date(2026, 12, 4, 12, 0, 0, 0, time.UTC)
	s := openAt(t, home(t), &now, nil)
	defer func() { _ = s.Close(ctx) }()
	from := now.Add(-2 * time.Hour).UnixMilli()
	to := now.Add(time.Hour).UnixMilli()
	price := 2.0

	// Initial commit + cold load
	r1 := Request{CLI: "codex", Key: "k1", Session: "s1", Model: "gpt-6.1-sol", At: from + 1000, Input: 100000, Read: 0, Costs: [4]int64{10000, 0, 0, 0}, Details: Details{Prices: [4]*float64{&price}}}
	if err := s.commit(ctx, []Request{r1}, cursor{Path: "inc-1"}); err != nil {
		t.Fatal(err)
	}
	a1, err := s.AnalyzeLimits(ctx, from, to, nil)
	if err != nil || a1.Limits.Summary.Requests != 1 {
		t.Fatalf("initial %+v %v", a1.Limits, err)
	}
	if s.baselinesCache.lines == nil {
		t.Fatal("expected populated lightweight baselines cache")
	}

	// Second read with no writes reuses lightweight baselines cache and returns detail accurately
	rev1 := s.baselinesCache.revision
	a1b, err := s.AnalyzeLimits(ctx, from, to, []SessionKey{{"codex", "s1"}})
	if err != nil || len(a1b.Limits.Trend.Requests) != 1 || s.baselinesCache.revision != rev1 {
		t.Fatalf("expected baselines cache hit for detail query")
	}

	// Incremental commit appends a new request and updates snapshot without stale reads
	r2 := Request{CLI: "codex", Key: "k2", Session: "s2", Model: "gpt-6.1-sol", At: from + 2000, Input: 280000, Read: 250000, Costs: [4]int64{50000, 0, 0, 0}, Details: Details{Prices: [4]*float64{&price}}}
	if err := s.commit(ctx, []Request{r2}, cursor{Path: "inc-2"}); err != nil {
		t.Fatal(err)
	}
	a2, err := s.AnalyzeLimits(ctx, from, to, nil)
	if err != nil || a2.Limits.Summary.Requests != 2 || a2.Limits.Summary.Sessions != 2 {
		t.Fatalf("after incremental commit %+v %v", a2.Limits, err)
	}
	if a2.Limits.Summary.Curve != nil {
		t.Fatalf("unused curve should stay empty, got %d", len(a2.Limits.Summary.Curve))
	}
	detail2, err := s.AnalyzeLimits(ctx, from, to, []SessionKey{{"codex", "s2"}})
	if err != nil || len(detail2.Limits.Trend.Requests) != 1 || detail2.Limits.Summary.Requests != 1 {
		t.Fatalf("detail s2 %+v %v", detail2.Limits, err)
	}
}
