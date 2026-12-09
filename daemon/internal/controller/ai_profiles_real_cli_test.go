package controller

import (
	"context"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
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

func TestAIProfiles_RealCLI_12CaseIntegrationSuite(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 45*time.Second)
	defer cancel()

	// Real local HTTP mock server for ValidateAIProfile probes (200 / 401 / 404).
	mockAPI := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/ok/v1/models":
			w.WriteHeader(http.StatusOK)
			_, _ = w.Write([]byte(`{"data":[{"id":"gpt-5"}]}`))
		case "/unauth/v1/models":
			w.WriteHeader(http.StatusUnauthorized)
		case "/missing/v1/models":
			w.WriteHeader(http.StatusNotFound)
		default:
			w.WriteHeader(http.StatusNotFound)
		}
	}))
	defer mockAPI.Close()

	rawTmp := t.TempDir()
	tmp, err := filepath.EvalSymlinks(rawTmp)
	if err != nil {
		t.Fatal(err)
	}
	home := filepath.Join(tmp, "home")
	codexDir := filepath.Join(home, ".codex")
	claudeDir := filepath.Join(home, ".claude")
	if err := os.MkdirAll(codexDir, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(filepath.Join(claudeDir, "projects", "demo"), 0o700); err != nil {
		t.Fatal(err)
	}

	// Seed real-world complex Codex config (with pre-existing [model_providers.Sub2API] + [mcp_servers.fs]).
	origCodexAuth := `{"auth_mode":"chatgpt","tokens":{"access_token":"tok-real-e2e","refresh_token":"ref-real-e2e","account_id":"acct-real-1"}}`
	origCodexTOML := "model = \"gpt-5\"\n\n[model_providers]\n[model_providers.Sub2API]\nbase_url = \"https://api.derouter.ai/proxy\"\nname = 'Sub2API Local'\nwire_api = 'responses'\n\n[mcp_servers.fs]\ncommand = \"npx\"\n"
	if err := os.WriteFile(filepath.Join(codexDir, "auth.json"), []byte(origCodexAuth), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(codexDir, "config.toml"), []byte(origCodexTOML), 0o600); err != nil {
		t.Fatal(err)
	}

	// Seed Claude directory with chat history, settings.json, and ~/.claude.json.
	if err := os.WriteFile(filepath.Join(claudeDir, "projects", "demo", "session.jsonl"), []byte("{\"msg\":\"keep\"}\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(claudeDir, "history.jsonl"), []byte("{\"prompt\":\"hi\"}\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(claudeDir, "settings.json"), []byte(`{"theme":"dark","env":{"ANTHROPIC_BASE_URL":"https://relay.claude.test","ANTHROPIC_AUTH_TOKEN":"sk-ant-old"}}`), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(home, ".claude.json"), []byte(`{"hasCompletedOnboarding":true,"oauthAccount":{"emailAddress":"user@example.com"}}`), 0o600); err != nil {
		t.Fatal(err)
	}

	dataDir := filepath.Join(tmp, "data")
	mgr, err := aiprofile.New(aiprofile.Options{
		Directory:   dataDir,
		Home:        home,
		Owner:       uint32(os.Geteuid()),
		ModelClient: mockAPI.Client(),
	})
	if err != nil {
		t.Fatalf("aiprofile.New: %v", err)
	}
	srv := NewAIProfilesServer(mgr)
	defer srv.Close()

	sockDir, err := os.MkdirTemp("", "pxr")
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

	conn, err := grpc.NewClient("unix://"+sock, grpc.WithTransportCredentials(insecure.NewCredentials()))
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
		t.Fatalf("binding %s missing", cli)
		return nil
	}
	profileRev := func(w *pb.AIProfilesWorkspace, id string) uint64 {
		for _, p := range w.Profiles {
			if p.Id == id {
				return p.Revision
			}
		}
		t.Fatalf("profile %s missing", id)
		return 0
	}

	// Case 1 & 5: Complex config.toml with inactive [model_providers.Sub2API] is recognized as "account" (NOT invalid),
	// and automatic baseline validation reports "valid".
	w, err := client.QueryAIProfiles(ctx, &pb.AIProfilesQuery{})
	if err != nil {
		t.Fatalf("QueryAIProfiles: %v", err)
	}
	b := findBinding(w, "codex")
	if b.State != "account" {
		t.Fatalf("Case 1 failed: want codex state=account with inactive Sub2API table, got %q (reason=%q)", b.State, b.Reason)
	}
	if b.ValidationState != "valid" {
		t.Fatalf("Case 5 failed: want automatic baseline validation_state=valid, got %q (%q)", b.ValidationState, b.ValidationDetail)
	}

	// Case 4 & 10: Create 3 API profiles (ok / 401 / 404) with per-model multipliers and verify ValidateAIProfile.
	okID := "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
	unauthID := "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
	notFoundID := "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
	saveAPI := func(id, name, endpoint string, mult map[string]float64) *pb.AIProfilesWorkspace {
		ws, err := client.MutateAIProfile(ctx, &pb.AIProfileMutation{
			OperationId: "save-" + id,
			Action: &pb.AIProfileMutation_Save{
				Save: &pb.AIProfileSave{
					Profile: &pb.AIProfileSummary{
						Id:               id,
						Name:             name,
						BaseUrl:          endpoint,
						Multiplier:       0.5,
						ModelMultipliers: mult,
					},
					ReplaceKey: true,
					ApiKey:     "sk-secret-key-" + id[:4],
				},
			},
		})
		if err != nil {
			t.Fatalf("save %s: %v", name, err)
		}
		return ws
	}
	w = saveAPI(okID, "Valid Relay", mockAPI.URL+"/ok/v1", map[string]float64{"gpt-5": 0.25})
	_ = saveAPI(unauthID, "Bad Key Relay", mockAPI.URL+"/unauth/v1", nil)
	w = saveAPI(notFoundID, "404 Relay", mockAPI.URL+"/missing/v1", nil)

	// Verify Case 10: per-model multiplier persisted.
	foundRate := 0.0
	for _, p := range w.Profiles {
		if p.Id == okID {
			foundRate = p.ModelMultipliers["gpt-5"]
		}
	}
	if foundRate != 0.25 {
		t.Fatalf("Case 10 failed: want gpt-5 multiplier 0.25, got %v", foundRate)
	}

	// Verify Case 4: ValidateAIProfile states.
	vOK, err := client.ValidateAIProfile(ctx, &pb.AIProfileValidateRequest{Cli: "codex", ProfileId: okID})
	if err != nil || vOK.State != "valid" {
		t.Fatalf("Case 4 (200) failed: got %+v err=%v", vOK, err)
	}
	v401, err := client.ValidateAIProfile(ctx, &pb.AIProfileValidateRequest{Cli: "codex", ProfileId: unauthID})
	if err != nil || v401.State != "invalid" || v401.Reason != "invalid_key" {
		t.Fatalf("Case 4 (401) failed: got %+v err=%v", v401, err)
	}
	v404, err := client.ValidateAIProfile(ctx, &pb.AIProfileValidateRequest{Cli: "codex", ProfileId: notFoundID})
	if err != nil || v404.State != "warning" || v404.Reason != "endpoint_mismatch" {
		t.Fatalf("Case 4 (404) failed: got %+v err=%v", v404, err)
	}

	// Case 2: Apply valid third-party API to Codex and verify with REAL installed `codex login status`!
	b = findBinding(w, "codex")
	plan, err := client.PlanAIProfileApply(ctx, &pb.AIProfilePlanRequest{
		Cli: "codex", ProfileId: okID, Revision: profileRev(w, okID), InspectionId: b.InspectionId,
	})
	if err != nil {
		t.Fatalf("Case 2 plan: %v", err)
	}
	if _, err := client.ApplyAIProfile(ctx, &pb.AIProfileApplyRequest{PlanId: plan.Id, OperationId: "apply-ok"}); err != nil {
		t.Fatalf("Case 2 apply: %v", err)
	}
	if codexBin, lookErr := exec.LookPath("codex"); lookErr == nil {
		cmd := exec.CommandContext(ctx, codexBin, "login", "status")
		cmd.Env = append(os.Environ(), "CODEX_HOME="+codexDir, "HOME="+home)
		out, runErr := cmd.CombinedOutput()
		if runErr != nil || !strings.Contains(strings.ToLower(string(out)), "api key") {
			t.Fatalf("Case 2 real codex binary failed: rc=%v out=%q", runErr, string(out))
		}
	}

	// Case 11a: Bound profile delete is rejected with ai_profile_in_use.
	w, _ = client.QueryAIProfiles(ctx, &pb.AIProfilesQuery{})
	_, err = client.MutateAIProfile(ctx, &pb.AIProfileMutation{
		OperationId: "del-bound",
		Action: &pb.AIProfileMutation_Delete{
			Delete: &pb.AIProfileDelete{ProfileId: okID, ExpectedRevision: profileRev(w, okID)},
		},
	})
	if status.Code(err) != codes.FailedPrecondition || status.Convert(err).Message() != "ai_profile_in_use" {
		t.Fatalf("Case 11a failed: want ai_profile_in_use, got %v", err)
	}

	// Case 6: External modification detected with sanitized field-level ExternalDiff (no raw secret leaked!).
	tamperedTOML, _ := os.ReadFile(filepath.Join(codexDir, "config.toml"))
	tampered := strings.Replace(string(tamperedTOML), mockAPI.URL+"/ok/v1", "https://external-tool.example/v1", 1)
	if err := os.WriteFile(filepath.Join(codexDir, "config.toml"), []byte(tampered), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(codexDir, "auth.json"), []byte(`{"auth_mode":"apikey","OPENAI_API_KEY":"sk-super-secret-external"}`), 0o600); err != nil {
		t.Fatal(err)
	}
	w, err = client.QueryAIProfiles(ctx, &pb.AIProfilesQuery{})
	if err != nil {
		t.Fatalf("Case 6 query: %v", err)
	}
	b = findBinding(w, "codex")
	if b.State != "changed" || len(b.ExternalDiff) == 0 {
		t.Fatalf("Case 6 failed: want state=changed with external_diff, got state=%q diff=%v", b.State, b.ExternalDiff)
	}
	joinedDiff := strings.Join(b.ExternalDiff, " | ")
	if !strings.Contains(joinedDiff, "external-tool.example") || strings.Contains(joinedDiff, "sk-super-secret-external") {
		t.Fatalf("Case 6 diff must show URL change and never leak secret: %q", joinedDiff)
	}

	// Case 7: Restore initial baseline -> original OAuth returns cleanly without invalid state.
	plan, err = client.PlanAIProfileApply(ctx, &pb.AIProfilePlanRequest{
		Cli: "codex", InspectionId: b.InspectionId, Restore: true,
	})
	if err != nil {
		t.Fatalf("Case 7 plan restore: %v", err)
	}
	if _, err := client.ApplyAIProfile(ctx, &pb.AIProfileApplyRequest{PlanId: plan.Id, OperationId: "restore-1"}); err != nil {
		t.Fatalf("Case 7 apply restore: %v", err)
	}
	w, _ = client.QueryAIProfiles(ctx, &pb.AIProfilesQuery{})
	b = findBinding(w, "codex")
	if b.State != "account" {
		t.Fatalf("Case 7 failed: want account after baseline restore, got %q", b.State)
	}

	// Case 3 & 8: Clean Reset (clear_local=true, wipe_directory=false) -> real `codex login status` says Not logged in,
	// [mcp_servers.fs] preserved, Pax profiles preserved, and empty official capture rejected.
	plan, err = client.PlanAIProfileApply(ctx, &pb.AIProfilePlanRequest{
		Cli: "codex", InspectionId: b.InspectionId, ClearLocal: true,
	})
	if err != nil {
		t.Fatalf("Case 3 plan clear_local: %v", err)
	}
	if _, err := client.ApplyAIProfile(ctx, &pb.AIProfileApplyRequest{PlanId: plan.Id, OperationId: "clear-1"}); err != nil {
		t.Fatalf("Case 3 apply clear_local: %v", err)
	}
	if codexBin, lookErr := exec.LookPath("codex"); lookErr == nil {
		cmd := exec.CommandContext(ctx, codexBin, "login", "status")
		cmd.Env = append(os.Environ(), "CODEX_HOME="+codexDir, "HOME="+home)
		out, runErr := cmd.CombinedOutput()
		if runErr == nil || !strings.Contains(strings.ToLower(string(out)), "not logged in") {
			t.Fatalf("Case 3 real codex binary should report Not logged in: rc=%v out=%q", runErr, string(out))
		}
	}
	afterCleanTOML, _ := os.ReadFile(filepath.Join(codexDir, "config.toml"))
	if !strings.Contains(string(afterCleanTOML), "[mcp_servers.fs]") {
		t.Fatalf("Case 3 lost MCP section after clear_local")
	}

	// Case 8: Reject saving empty official login after clean reset.
	_, err = client.MutateAIProfile(ctx, &pb.AIProfileMutation{
		OperationId: "save-empty-off",
		Action: &pb.AIProfileMutation_Save{
			Save: &pb.AIProfileSave{
				Profile: &pb.AIProfileSummary{
					Id: "dddddddd-dddd-4ddd-8ddd-dddddddddddd", Name: "Empty Official", Multiplier: 1, Kind: "native", NativeCli: "codex",
				},
			},
		},
	})
	if status.Code(err) != codes.FailedPrecondition || status.Convert(err).Message() != "ai_official_login_missing" {
		t.Fatalf("Case 8 failed: want ai_official_login_missing, got %v", err)
	}

	// Case 9: Claude Clean Reset (wipe_directory=false) clears env.ANTHROPIC_* & oauthAccount,
	// while preserving projects/demo/session.jsonl, history.jsonl, and hasCompletedOnboarding!
	w, _ = client.QueryAIProfiles(ctx, &pb.AIProfilesQuery{})
	cb := findBinding(w, "claude")
	cPlan, err := client.PlanAIProfileApply(ctx, &pb.AIProfilePlanRequest{
		Cli: "claude", InspectionId: cb.InspectionId, ClearLocal: true,
	})
	if err != nil {
		t.Fatalf("Case 9 claude plan clear_local: %v", err)
	}
	if _, err := client.ApplyAIProfile(ctx, &pb.AIProfileApplyRequest{PlanId: cPlan.Id, OperationId: "claude-clear-1"}); err != nil {
		t.Fatalf("Case 9 claude apply clear_local: %v", err)
	}
	if _, err := os.Stat(filepath.Join(claudeDir, "projects", "demo", "session.jsonl")); err != nil {
		t.Fatalf("Case 9 deleted Claude chat history!")
	}
	cj, _ := os.ReadFile(filepath.Join(home, ".claude.json"))
	if !strings.Contains(string(cj), "hasCompletedOnboarding") || strings.Contains(string(cj), "oauthAccount") {
		t.Fatalf("Case 9 unexpected ~/.claude.json: %q", string(cj))
	}

	// Case 12a: Full-directory wipe WITH backup (wipe_directory=true, backup_directory=true).
	w, _ = client.QueryAIProfiles(ctx, &pb.AIProfilesQuery{})
	cb = findBinding(w, "claude")
	wipePlan, err := client.PlanAIProfileApply(ctx, &pb.AIProfilePlanRequest{
		Cli: "claude", InspectionId: cb.InspectionId, ClearLocal: true, WipeDirectory: true, BackupDirectory: true,
	})
	if err != nil || wipePlan.BackupPath == "" {
		t.Fatalf("Case 12a plan wipe+backup failed: plan=%+v err=%v", wipePlan, err)
	}
	if _, err := client.ApplyAIProfile(ctx, &pb.AIProfileApplyRequest{PlanId: wipePlan.Id, OperationId: "claude-wipe-backup"}); err != nil {
		t.Fatalf("Case 12a apply wipe+backup: %v", err)
	}
	if _, err := os.Stat(claudeDir); !os.IsNotExist(err) {
		t.Fatalf("Case 12a expected ~/.claude removed, stat err=%v", err)
	}
	if _, err := os.Stat(filepath.Join(home, ".claude.json")); !os.IsNotExist(err) {
		t.Fatalf("Case 12a expected ~/.claude.json removed, stat err=%v", err)
	}
	if _, err := os.Stat(filepath.Join(wipePlan.BackupPath, ".claude", "projects", "demo", "session.jsonl")); err != nil {
		t.Fatalf("Case 12a backup missing chat history: %v", err)
	}
	if _, err := os.Stat(filepath.Join(wipePlan.BackupPath, ".claude.json")); err != nil {
		t.Fatalf("Case 12a backup missing .claude.json: %v", err)
	}

	// Case 12b: Full-directory wipe WITHOUT backup on Codex (wipe_directory=true, backup_directory=false).
	w, _ = client.QueryAIProfiles(ctx, &pb.AIProfilesQuery{})
	b = findBinding(w, "codex")
	wipeNoBak, err := client.PlanAIProfileApply(ctx, &pb.AIProfilePlanRequest{
		Cli: "codex", InspectionId: b.InspectionId, ClearLocal: true, WipeDirectory: true, BackupDirectory: false,
	})
	if err != nil || wipeNoBak.BackupPath != "" {
		t.Fatalf("Case 12b plan wipe-no-backup failed: plan=%+v err=%v", wipeNoBak, err)
	}
	if _, err := client.ApplyAIProfile(ctx, &pb.AIProfileApplyRequest{PlanId: wipeNoBak.Id, OperationId: "codex-wipe-nobak"}); err != nil {
		t.Fatalf("Case 12b apply wipe-no-backup: %v", err)
	}
	if _, err := os.Stat(codexDir); !os.IsNotExist(err) {
		t.Fatalf("Case 12b expected ~/.codex removed, stat err=%v", err)
	}

	// Case 11b: Pax saved profiles remain intact after all wipes, and unbound delete succeeds cleanly.
	w, _ = client.QueryAIProfiles(ctx, &pb.AIProfilesQuery{})
	if len(w.Profiles) != 3 {
		t.Fatalf("Case 11b expected 3 saved profiles preserved after wipes, got %d", len(w.Profiles))
	}

	// Case 13 (Self-Heal regression): Half-configured Codex (model_provider="pax" with missing auth.json)
	// must NOT soft-lock switching to a third-party API profile!
	if err := os.MkdirAll(codexDir, 0o700); err != nil {
		t.Fatal(err)
	}
	halfBrokenTOML := "model_provider = \"pax\"\nmodel = \"gpt-5\"\n\n[model_providers]\n[model_providers.Sub2API]\nbase_url = \"https://api.derouter.ai/proxy\"\n\n[model_providers.pax]\nbase_url = \"https://stale.example/v1\"\nwire_api = \"responses\"\n"
	if err := os.WriteFile(filepath.Join(codexDir, "config.toml"), []byte(halfBrokenTOML), 0o600); err != nil {
		t.Fatal(err)
	}
	w, _ = client.QueryAIProfiles(ctx, &pb.AIProfilesQuery{})
	b = findBinding(w, "codex")
	healPlan, err := client.PlanAIProfileApply(ctx, &pb.AIProfilePlanRequest{
		Cli: "codex", ProfileId: okID, Revision: profileRev(w, okID), InspectionId: b.InspectionId,
	})
	if err != nil {
		t.Fatalf("Case 13 self-heal plan failed: %v", err)
	}
	if _, err := client.ApplyAIProfile(ctx, &pb.AIProfileApplyRequest{PlanId: healPlan.Id, OperationId: "heal-codex-api"}); err != nil {
		t.Fatalf("Case 13 self-heal apply failed: %v", err)
	}
	w, _ = client.QueryAIProfiles(ctx, &pb.AIProfilesQuery{})
	b = findBinding(w, "codex")
	if b.State != "applied" || b.ProfileId != okID {
		t.Fatalf("Case 13 want applied/%s after self-heal, got %s/%s", okID, b.State, b.ProfileId)
	}
	// Restore back to clean default so okID can be deleted below.
	rPlan, err := client.PlanAIProfileApply(ctx, &pb.AIProfilePlanRequest{
		Cli: "codex", InspectionId: b.InspectionId, ClearLocal: true,
	})
	if err != nil {
		t.Fatalf("Case 13 clear: %v", err)
	}
	if _, err := client.ApplyAIProfile(ctx, &pb.AIProfileApplyRequest{PlanId: rPlan.Id, OperationId: "heal-clear"}); err != nil {
		t.Fatalf("Case 13 apply clear: %v", err)
	}
	w, _ = client.QueryAIProfiles(ctx, &pb.AIProfilesQuery{})

	w, err = client.MutateAIProfile(ctx, &pb.AIProfileMutation{
		OperationId: "del-unbound",
		Action: &pb.AIProfileMutation_Delete{
			Delete: &pb.AIProfileDelete{ProfileId: okID, ExpectedRevision: profileRev(w, okID)},
		},
	})
	if err != nil || len(w.Profiles) != 2 {
		t.Fatalf("Case 11b unbound delete failed: len=%d err=%v", len(w.Profiles), err)
	}
}
