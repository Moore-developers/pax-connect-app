package controller

import (
	"context"
	"net"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"google.golang.org/grpc"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/credentials/insecure"
	"google.golang.org/grpc/status"
	pb "pax-connect/daemon/gen/proto/paxv1"
	"pax-connect/daemon/internal/aiprofile"
)

func TestAIProfiles_UnixSocketE2E_FullLifecycle(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()

	rawTmp := t.TempDir()
	tmp, err := filepath.EvalSymlinks(rawTmp)
	if err != nil {
		t.Fatal(err)
	}
	home := filepath.Join(tmp, "home")
	codexDir := filepath.Join(home, ".codex")
	if err := os.MkdirAll(codexDir, 0o700); err != nil {
		t.Fatal(err)
	}
	origAuth := `{"auth_mode":"chatgpt","tokens":{"access_token":"tok-initial-oauth","refresh_token":"ref-initial-oauth","account_id":"acct-e2e-1"}}`
	origTOML := "# User comment\nmodel = \"gpt-5\"\n\n[mcp_servers.fs]\ncommand = \"npx\"\n"
	if err := os.WriteFile(filepath.Join(codexDir, "auth.json"), []byte(origAuth), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(codexDir, "config.toml"), []byte(origTOML), 0o600); err != nil {
		t.Fatal(err)
	}

	mgr, err := aiprofile.New(aiprofile.Options{
		Directory: filepath.Join(tmp, "data"),
		Home:      home,
		Owner:     uint32(os.Geteuid()),
	})
	if err != nil {
		t.Fatalf("aiprofile.New: %v", err)
	}
	srv := NewAIProfilesServer(mgr)
	defer srv.Close()

	sockDir, err := os.MkdirTemp("", "px")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.RemoveAll(sockDir) })
	sock := filepath.Join(sockDir, "p.sock")
	lis, err := net.Listen("unix", sock)
	if err != nil {
		t.Fatalf("listen unix: %v", err)
	}
	gs := grpc.NewServer()
	pb.RegisterAIProfilesServiceServer(gs, srv)
	go func() { _ = gs.Serve(lis) }()
	defer gs.Stop()

	conn, err := grpc.NewClient(
		"unix://"+sock,
		grpc.WithTransportCredentials(insecure.NewCredentials()),
	)
	if err != nil {
		t.Fatalf("grpc dial: %v", err)
	}
	defer func() { _ = conn.Close() }()
	client := pb.NewAIProfilesServiceClient(conn)

	findBinding := func(w *pb.AIProfilesWorkspace, cli string) *pb.AIClientBinding {
		for _, b := range w.Bindings {
			if b.Cli == cli {
				return b
			}
		}
		t.Fatalf("binding %s not found", cli)
		return nil
	}
	profileRev := func(w *pb.AIProfilesWorkspace, id string) uint64 {
		for _, p := range w.Profiles {
			if p.Id == id {
				return p.Revision
			}
		}
		t.Fatalf("profile %s not found", id)
		return 0
	}

	// 1. Initial Query: local Codex official login detected as "account".
	w, err := client.QueryAIProfiles(ctx, &pb.AIProfilesQuery{})
	if err != nil {
		t.Fatalf("step 1 QueryAIProfiles: %v", err)
	}
	b := findBinding(w, "codex")
	if b.State != "account" {
		t.Fatalf("step 1 want state=account, got %q", b.State)
	}

	apiID := "11111111-1111-4111-8111-111111111111"
	officialID := "22222222-2222-4222-8222-222222222222"
	emptyOfficialID := "33333333-3333-4333-8333-333333333333"

	// 2. Create third-party API profile and apply it; verify baseline freeze & MCP preservation.
	w, err = client.MutateAIProfile(ctx, &pb.AIProfileMutation{
		OperationId: "e2e-save-api",
		Action: &pb.AIProfileMutation_Save{
			Save: &pb.AIProfileSave{
				Profile: &pb.AIProfileSummary{
					Id:         apiID,
					Name:       "Relay One",
					BaseUrl:    "https://relay.example.test/v1",
					Multiplier: 0.25,
				},
				ReplaceKey: true,
				ApiKey:     "sk-e2e-relay-key",
			},
		},
	})
	if err != nil {
		t.Fatalf("step 2 MutateAIProfile save api: %v", err)
	}
	b = findBinding(w, "codex")
	plan, err := client.PlanAIProfileApply(ctx, &pb.AIProfilePlanRequest{
		Cli:          "codex",
		ProfileId:    apiID,
		Revision:     profileRev(w, apiID),
		InspectionId: b.InspectionId,
	})
	if err != nil {
		t.Fatalf("step 2 PlanAIProfileApply: %v", err)
	}
	if _, err = client.ApplyAIProfile(ctx, &pb.AIProfileApplyRequest{
		PlanId:      plan.Id,
		OperationId: "e2e-apply-api",
	}); err != nil {
		t.Fatalf("step 2 ApplyAIProfilePlan: %v", err)
	}
	w, err = client.QueryAIProfiles(ctx, &pb.AIProfilesQuery{})
	if err != nil {
		t.Fatalf("step 2 Query after apply: %v", err)
	}
	b = findBinding(w, "codex")
	if b.State != "applied" || b.ProfileId != apiID {
		t.Fatalf("step 2 want applied/%s, got %s/%s", apiID, b.State, b.ProfileId)
	}
	tomlBytes, err := os.ReadFile(filepath.Join(codexDir, "config.toml"))
	if err != nil || !strings.Contains(string(tomlBytes), "[mcp_servers.fs]") {
		t.Fatalf("step 2 MCP section lost: %q (%v)", string(tomlBytes), err)
	}

	// 3. Restore Baseline: original OAuth login comes back intact.
	plan, err = client.PlanAIProfileApply(ctx, &pb.AIProfilePlanRequest{
		Cli:          "codex",
		InspectionId: b.InspectionId,
		Restore:      true,
	})
	if err != nil {
		t.Fatalf("step 3 Plan restore: %v", err)
	}
	if _, err = client.ApplyAIProfile(ctx, &pb.AIProfileApplyRequest{
		PlanId:      plan.Id,
		OperationId: "e2e-restore-baseline",
	}); err != nil {
		t.Fatalf("step 3 Apply restore: %v", err)
	}
	w, err = client.QueryAIProfiles(ctx, &pb.AIProfilesQuery{})
	if err != nil {
		t.Fatalf("step 3 Query after restore: %v", err)
	}
	b = findBinding(w, "codex")
	if b.State != "account" {
		t.Fatalf("step 3 want state=account after baseline restore, got %q", b.State)
	}
	authBytes, err := os.ReadFile(filepath.Join(codexDir, "auth.json"))
	if err != nil || !strings.Contains(string(authBytes), "ref-initial-oauth") {
		t.Fatalf("step 3 original oauth not restored: %q (%v)", string(authBytes), err)
	}

	// 4. Save current official login as isolated Official Profile.
	w, err = client.MutateAIProfile(ctx, &pb.AIProfileMutation{
		OperationId: "e2e-save-official",
		Action: &pb.AIProfileMutation_Save{
			Save: &pb.AIProfileSave{
				Profile: &pb.AIProfileSummary{
					Id:         officialID,
					Name:       "Codex Official Main",
					Multiplier: 1,
					Kind:       "native",
					NativeCli:  "codex",
				},
			},
		},
	})
	if err != nil {
		t.Fatalf("step 4 MutateAIProfile save official: %v", err)
	}
	b = findBinding(w, "codex")

	// 5. Clean Reset (clear_local = true): deletes auth.json, strips providers, preserves MCP & Pax profiles.
	plan, err = client.PlanAIProfileApply(ctx, &pb.AIProfilePlanRequest{
		Cli:          "codex",
		InspectionId: b.InspectionId,
		ClearLocal:   true,
	})
	if err != nil {
		t.Fatalf("step 5 Plan clear_local: %v", err)
	}
	if _, err = client.ApplyAIProfile(ctx, &pb.AIProfileApplyRequest{
		PlanId:      plan.Id,
		OperationId: "e2e-clear-local",
	}); err != nil {
		t.Fatalf("step 5 Apply clear_local: %v", err)
	}
	if _, err = os.Stat(filepath.Join(codexDir, "auth.json")); !os.IsNotExist(err) {
		t.Fatalf("step 5 expected auth.json removed, stat err=%v", err)
	}
	tomlBytes, err = os.ReadFile(filepath.Join(codexDir, "config.toml"))
	if err != nil || strings.Contains(string(tomlBytes), "model_provider") || !strings.Contains(string(tomlBytes), "[mcp_servers.fs]") {
		t.Fatalf("step 5 unexpected config.toml after clean reset: %q (%v)", string(tomlBytes), err)
	}
	w, err = client.QueryAIProfiles(ctx, &pb.AIProfilesQuery{})
	if err != nil {
		t.Fatalf("step 5 Query after clear_local: %v", err)
	}
	if len(w.Profiles) != 2 {
		t.Fatalf("step 5 expected 2 saved profiles preserved, got %d", len(w.Profiles))
	}
	b = findBinding(w, "codex")

	// 6. Reject capturing empty official login after clean reset.
	_, err = client.MutateAIProfile(ctx, &pb.AIProfileMutation{
		OperationId: "e2e-save-empty-official",
		Action: &pb.AIProfileMutation_Save{
			Save: &pb.AIProfileSave{
				Profile: &pb.AIProfileSummary{
					Id:         emptyOfficialID,
					Name:       "Should Fail",
					Multiplier: 1,
					Kind:       "native",
					NativeCli:  "codex",
				},
			},
		},
	})
	if status.Code(err) != codes.FailedPrecondition || status.Convert(err).Message() != "ai_official_login_missing" {
		t.Fatalf("step 6 want FailedPrecondition/ai_official_login_missing, got %v", err)
	}

	// 7. Re-apply saved Official Profile from vault after clean reset.
	plan, err = client.PlanAIProfileApply(ctx, &pb.AIProfilePlanRequest{
		Cli:          "codex",
		ProfileId:    officialID,
		Revision:     profileRev(w, officialID),
		InspectionId: b.InspectionId,
	})
	if err != nil {
		t.Fatalf("step 7 Plan re-apply official: %v", err)
	}
	if _, err = client.ApplyAIProfile(ctx, &pb.AIProfileApplyRequest{
		PlanId:      plan.Id,
		OperationId: "e2e-reapply-official",
	}); err != nil {
		t.Fatalf("step 7 Apply re-apply official: %v", err)
	}
	w, err = client.QueryAIProfiles(ctx, &pb.AIProfilesQuery{})
	if err != nil {
		t.Fatalf("step 7 Query after re-apply: %v", err)
	}
	b = findBinding(w, "codex")
	if b.State != "applied" || b.ProfileId != officialID {
		t.Fatalf("step 7 want applied/%s, got %s/%s", officialID, b.State, b.ProfileId)
	}

	// 8. Switch to API and delete Official Profile cleanly (no StoreInvalid).
	plan, err = client.PlanAIProfileApply(ctx, &pb.AIProfilePlanRequest{
		Cli:          "codex",
		ProfileId:    apiID,
		Revision:     profileRev(w, apiID),
		InspectionId: b.InspectionId,
	})
	if err != nil {
		t.Fatalf("step 8 Plan switch back to api: %v", err)
	}
	if _, err = client.ApplyAIProfile(ctx, &pb.AIProfileApplyRequest{
		PlanId:      plan.Id,
		OperationId: "e2e-switch-api-2",
	}); err != nil {
		t.Fatalf("step 8 Apply switch back to api: %v", err)
	}
	w, err = client.QueryAIProfiles(ctx, &pb.AIProfilesQuery{})
	if err != nil {
		t.Fatalf("step 8 Query before delete: %v", err)
	}
	var offRev uint64
	for _, p := range w.Profiles {
		if p.Id == officialID {
			offRev = p.Revision
		}
	}
	w, err = client.MutateAIProfile(ctx, &pb.AIProfileMutation{
		OperationId: "e2e-delete-official",
		Action: &pb.AIProfileMutation_Delete{
			Delete: &pb.AIProfileDelete{
				ProfileId:        officialID,
				ExpectedRevision: offRev,
			},
		},
	})
	if err != nil {
		t.Fatalf("step 8 Delete official profile failed: %v", err)
	}
	if len(w.Profiles) != 1 || w.Profiles[0].Id != apiID {
		t.Fatalf("step 8 want only %s remaining, got %d profiles", apiID, len(w.Profiles))
	}
}
