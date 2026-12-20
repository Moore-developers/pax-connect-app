package aihelper

import (
	"bytes"
	"context"
	"os"
	"path/filepath"
	"testing"

	"google.golang.org/protobuf/proto"
	pb "pax-connect/daemon/gen/proto/paxv1"
)

func TestShortLivedAIProfilesLifecycleAcrossFreshInvocations(t *testing.T) {
	tmp, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatalf("EvalSymlinks: %v", err)
	}
	home := filepath.Join(tmp, "home")
	claudeDir := filepath.Join(home, ".claude")
	if err := os.MkdirAll(claudeDir, 0o700); err != nil {
		t.Fatalf("mkdir claudeDir: %v", err)
	}
	settingsPath := filepath.Join(claudeDir, "settings.json")
	if err := os.WriteFile(settingsPath, []byte(`{"env":{"ANTHROPIC_BASE_URL":"https://api.anthropic.com","ANTHROPIC_AUTH_TOKEN":"sk-initial"}}`), 0o600); err != nil {
		t.Fatalf("write initial settings: %v", err)
	}
	t.Setenv("HOME", home)
	t.Setenv("CLAUDE_CONFIG_DIR", claudeDir)
	t.Setenv("CODEX_HOME", filepath.Join(home, ".codex"))
	t.Setenv("DSH_HOME", filepath.Join(home, ".dsh"))

	dir := filepath.Join(tmp, "data")
	ctx := context.Background()

	// 1. Fresh --profiles-query
	var queryOut bytes.Buffer
	if code := runProfilesQuery(ctx, dir, &queryOut); code != 0 {
		t.Fatalf("runProfilesQuery exit=%d", code)
	}
	var ws pb.AIProfilesWorkspace
	if err := proto.Unmarshal(queryOut.Bytes(), &ws); err != nil {
		t.Fatalf("unmarshal workspace: %v", err)
	}
	var claudeBinding *pb.AIClientBinding
	for _, b := range ws.Bindings {
		if b.Cli == "claude" {
			claudeBinding = b
			break
		}
	}
	if claudeBinding == nil || claudeBinding.InspectionId == "" {
		t.Fatalf("expected claude binding with non-empty inspection id, got %+v", claudeBinding)
	}

	const profileID = "4eb87612-9a70-49d3-88e0-a54d40245269"
	// 2. Fresh --profiles-mutate (save official/custom API profile)
	saveReq, err := proto.Marshal(&pb.AIProfileMutation{
		OperationId: "op-save-1",
		Action: &pb.AIProfileMutation_Save{
			Save: &pb.AIProfileSave{
				Profile: &pb.AIProfileSummary{
					Id:         profileID,
					Name:       "Test Provider",
					BaseUrl:    "http://127.0.0.1:1/v1",
					Multiplier: 1.5,
				},
				ReplaceKey: true,
				ApiKey:     "sk-test-1234567890",
			},
		},
	})
	if err != nil {
		t.Fatalf("marshal save: %v", err)
	}
	var saveOut bytes.Buffer
	if code := runProfilesMutate(ctx, dir, bytes.NewReader(saveReq), &saveOut); code != 0 {
		t.Fatalf("runProfilesMutate(save) exit=%d", code)
	}
	var savedWS pb.AIProfilesWorkspace
	if err := proto.Unmarshal(saveOut.Bytes(), &savedWS); err != nil {
		t.Fatalf("unmarshal saved workspace: %v", err)
	}
	if len(savedWS.Profiles) == 0 {
		t.Fatalf("expected saved profile in workspace")
	}
	var prof *pb.AIProfileSummary
	for _, p := range savedWS.Profiles {
		if p.Id == profileID {
			prof = p
			break
		}
	}
	if prof == nil {
		t.Fatalf("saved profile %s not found", profileID)
	}

	// 3. Cross-process --profiles-plan using InspectionID from step 1
	planReqBytes, err := proto.Marshal(&pb.AIProfilePlanRequest{
		Cli:              "claude",
		ProfileId:        prof.Id,
		Revision:         prof.Revision,
		TemplateRevision: claudeBinding.TemplateRevision,
		InspectionId:     claudeBinding.InspectionId,
	})
	if err != nil {
		t.Fatalf("marshal plan: %v", err)
	}
	var planOut bytes.Buffer
	if code := runProfilesPlan(ctx, dir, bytes.NewReader(planReqBytes), &planOut); code != 0 {
		t.Fatalf("runProfilesPlan exit=%d", code)
	}
	var plan pb.AIProfilePlan
	if err := proto.Unmarshal(planOut.Bytes(), &plan); err != nil {
		t.Fatalf("unmarshal plan: %v", err)
	}
	if plan.Id == "" || plan.Cli != "claude" {
		t.Fatalf("unexpected plan: %+v", &plan)
	}

	// 4. External tamper before apply must reject with non-zero exit (ai_target_changed)
	if err := os.WriteFile(settingsPath, []byte(`{"env":{"ANTHROPIC_BASE_URL":"https://tampered.example","ANTHROPIC_AUTH_TOKEN":"sk-tampered"}}`), 0o600); err != nil {
		t.Fatalf("write tamper: %v", err)
	}
	var tamperedOut bytes.Buffer
	if code := runProfilesApply(ctx, dir, bytes.NewReader(planReqBytes), &tamperedOut); code == 0 {
		t.Fatalf("expected runProfilesApply to reject after external tamper")
	}

	// 5. Re-query to get updated InspectionID, then atomic --profiles-apply succeeds
	queryOut.Reset()
	if code := runProfilesQuery(ctx, dir, &queryOut); code != 0 {
		t.Fatalf("second runProfilesQuery exit=%d", code)
	}
	ws.Reset()
	if err := proto.Unmarshal(queryOut.Bytes(), &ws); err != nil {
		t.Fatalf("unmarshal second ws: %v", err)
	}
	for _, b := range ws.Bindings {
		if b.Cli == "claude" {
			claudeBinding = b
			break
		}
	}
	freshPlanReqBytes, _ := proto.Marshal(&pb.AIProfilePlanRequest{
		Cli:              "claude",
		ProfileId:        prof.Id,
		Revision:         prof.Revision,
		TemplateRevision: claudeBinding.TemplateRevision,
		InspectionId:     claudeBinding.InspectionId,
	})
	var applyOut bytes.Buffer
	if code := runProfilesApply(ctx, dir, bytes.NewReader(freshPlanReqBytes), &applyOut); code != 0 {
		t.Fatalf("runProfilesApply exit=%d", code)
	}

	// 6. --profiles-history returns the applied event
	histReq, _ := proto.Marshal(&pb.AIProfileHistoryQuery{Cli: "claude"})
	var histOut bytes.Buffer
	if code := runProfilesHistory(ctx, dir, bytes.NewReader(histReq), &histOut); code != 0 {
		t.Fatalf("runProfilesHistory exit=%d", code)
	}
	var histPage pb.AIProfileHistoryPage
	if err := proto.Unmarshal(histOut.Bytes(), &histPage); err != nil {
		t.Fatalf("unmarshal history: %v", err)
	}
	if len(histPage.Events) == 0 {
		t.Fatalf("expected at least 1 profile history event after apply")
	}

	// 7. Concurrent --ingest-ai-usage and --profiles-query must serialize cleanly with zero conflict
	errCh := make(chan int, 2)
	go func() { errCh <- runIngestAIUsage(ctx, dir) }()
	go func() {
		var out bytes.Buffer
		errCh <- runProfilesQuery(ctx, dir, &out)
	}()
	for i := 0; i < 2; i++ {
		if code := <-errCh; code != 0 {
			t.Fatalf("concurrent ingest/profiles-query returned non-zero exit=%d", code)
		}
	}
}
