package aiusage

import (
	"context"
	"os"
	"path/filepath"
	"testing"
	"time"

	"pax-connect/daemon/internal/cadence"
)

func TestSessionCatalogProjectNameAndV12Upgrade(t *testing.T) {
	ctx := context.Background()
	h := home(t)
	now := time.Date(2026, 12, 6, 10, 0, 0, 0, time.UTC)

	claudeDir := filepath.Join(h, ".claude", "projects", "p")
	codexDir := filepath.Join(h, ".codex", "sessions", "2026", "12", "06")
	if err := os.MkdirAll(claudeDir, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(codexDir, 0o755); err != nil {
		t.Fatal(err)
	}

	claudeLine := `{"type":"user","sessionId":"c-proj","cwd":"/Users/sean/AI/develop/pax-connect/","message":{"content":"hello"},"timestamp":"2026-12-06T09:58:00Z"}` + "\n" +
		`{"type":"assistant","sessionId":"c-proj","cwd":"/Users/sean/AI/develop/pax-connect","requestId":"r1","timestamp":"2026-12-06T09:58:05Z","message":{"id":"m1","model":"claude-opus-5-5","stop_reason":"end_turn","usage":{"input_tokens":1000,"cache_read_input_tokens":50000,"output_tokens":120}}}` + "\n"
	if err := os.WriteFile(filepath.Join(claudeDir, "c-proj.jsonl"), []byte(claudeLine), 0o600); err != nil {
		t.Fatal(err)
	}
	codexLine := `{"timestamp":"2026-12-06T09:59:00Z","type":"session_meta","payload":{"id":"x-proj","cwd":"/Users/sean/work/super-menu"}}` + "\n" +
		`{"timestamp":"2026-12-06T09:59:01Z","type":"turn_context","payload":{"model":"gpt-6.2-sol"}}` + "\n" +
		`{"timestamp":"2026-12-06T09:59:02Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":80000,"cached_input_tokens":75000,"output_tokens":200}}}}` + "\n"
	if err := os.WriteFile(filepath.Join(codexDir, "rollout-1.jsonl"), []byte(codexLine), 0o600); err != nil {
		t.Fatal(err)
	}

	s := openAt(t, h, &now, nil)
	// Simulate upgrading from schema v12 (without project_name column).
	if _, err := s.w.Exec(`ALTER TABLE session_catalog DROP COLUMN project_name; PRAGMA user_version=12`); err != nil {
		t.Fatal(err)
	}
	if err := s.Close(ctx); err != nil {
		t.Fatal(err)
	}

	s = openAt(t, h, &now, nil)
	defer func() { _ = s.Close(ctx) }()

	if err := s.Scan(ctx); err != nil {
		t.Fatal(err)
	}

	page, err := s.ListSessions(ctx, SessionCatalogQuery{})
	if err != nil {
		t.Fatal(err)
	}
	projects := map[SessionKey]string{}
	for _, item := range page.Items {
		projects[item.Key] = item.ProjectName
	}
	if projects[SessionKey{"claude", "c-proj"}] != "pax-connect" {
		t.Fatalf("claude project_name = %q, want pax-connect", projects[SessionKey{"claude", "c-proj"}])
	}
	if projects[SessionKey{"codex", "x-proj"}] != "super-menu" {
		t.Fatalf("codex project_name = %q, want super-menu", projects[SessionKey{"codex", "x-proj"}])
	}

	from := now.Add(-2 * time.Hour).UnixMilli()
	to := now.Add(time.Hour).UnixMilli()
	analysis, err := s.AnalyzeLimits(ctx, from, to, nil)
	if err != nil || analysis.Limits == nil {
		t.Fatalf("AnalyzeLimits: %v", err)
	}
	rowProjects := map[string]string{}
	for _, row := range analysis.Limits.Primary {
		rowProjects[row.CLI+":"+row.Session] = row.ProjectName
	}
	if rowProjects["claude:c-proj"] != "pax-connect" || rowProjects["codex:x-proj"] != "super-menu" {
		t.Fatalf("limit rows project_name = %+v", rowProjects)
	}
}

func TestAIUsageAdaptiveCadence(t *testing.T) {
	if got := cadence.AIUsageWithActivity(true, false, 30*time.Minute); got != cadence.AIUsageVisible {
		t.Fatalf("foreground = %v, want %v", got, cadence.AIUsageVisible)
	}
	if got := cadence.AIUsageWithActivity(false, false, time.Second); got != cadence.AIUsageHidden {
		t.Fatalf("hidden without monitor = %v, want %v", got, cadence.AIUsageHidden)
	}
	if got := cadence.AIUsageWithActivity(false, true, 2*time.Minute); got != cadence.AIUsageMonitorActive {
		t.Fatalf("monitor active = %v, want %v", got, cadence.AIUsageMonitorActive)
	}
	if got := cadence.AIUsageWithActivity(false, true, 10*time.Minute); got != cadence.AIUsageMonitorWarm {
		t.Fatalf("monitor warm = %v, want %v", got, cadence.AIUsageMonitorWarm)
	}
	if got := cadence.AIUsageWithActivity(false, true, 20*time.Minute); got != cadence.AIUsageHidden {
		t.Fatalf("monitor idle = %v, want %v", got, cadence.AIUsageHidden)
	}
}

func TestSessionCompactionCountAndCost(t *testing.T) {
	facts := []limitFact{
		{row: AnalysisRow{Model: "gpt-6.2-sol", At: 1000, Summary: Summary{Input: 240000, Read: 230000, Costs: [4]int64{10000, 120000, 0, 0}}}},
		// First compaction: sharp drop 240k -> 50k.
		{row: AnalysisRow{Model: "gpt-6.2-sol", At: 2000, Compressed: true, Summary: Summary{Input: 50000, Read: 45000, Costs: [4]int64{5000, 25000, 0, 0}}}},
		// Grows back to 220k and compacts a second time -> 60k, even without follow-up turns yet.
		{row: AnalysisRow{Model: "gpt-6.2-sol", At: 3000, Summary: Summary{Input: 220000, Read: 210000, Costs: [4]int64{10000, 110000, 0, 0}}}},
		{row: AnalysisRow{Model: "gpt-6.2-sol", At: 4000, Compressed: true, Summary: Summary{Input: 60000, Read: 55000, Costs: [4]int64{5000, 30000, 0, 0}}}},
	}
	res := sessionRealizedSavingsAndPause("codex", facts, []int{0, 1, 2, 3})
	if res.compactCount != 2 {
		t.Fatalf("compactCount = %d, want 2", res.compactCount)
	}
	if res.compactCostUSD == nil || *res.compactCostUSD < 0.30 || *res.compactCostUSD > 0.45 {
		t.Fatalf("compactCostUSD = %v, want ~0.36", res.compactCostUSD)
	}
}
