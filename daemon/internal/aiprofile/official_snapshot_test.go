package aiprofile

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestRestoreDeletesAppliedAndKeepsWorkspaceHealthy(t *testing.T) {
	t.Parallel()
	home, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	claudeDir := filepath.Join(home, ".claude")
	if err := os.Mkdir(claudeDir, 0755); err != nil {
		t.Fatal(err)
	}
	initial := []byte("{\n  \"model\": \"claude-sonnet-4-6\",\n  \"env\": {\n    \"ANTHROPIC_BASE_URL\": \"https://api.example.test\",\n    \"ANTHROPIC_AUTH_TOKEN\": \"sk-old\",\n    \"KEEP_ME\": \"1\"\n  }\n}\n")
	if err := os.WriteFile(filepath.Join(claudeDir, "settings.json"), initial, 0600); err != nil {
		t.Fatal(err)
	}
	dir := filepath.Join(home, "profiles")
	m, err := New(Options{Directory: dir, Home: home, Owner: uint32(os.Geteuid())})
	if err != nil {
		t.Fatal(err)
	}
	ctx := context.Background()
	w, err := m.Mutate(ctx, Mutation{
		Action:      "save",
		OperationID: "save-api",
		Profile: Profile{
			ID:         "11111111-1111-4111-8111-111111111111",
			Name:       "Relay",
			BaseURL:    "https://relay.example.test",
			Multiplier: 0.2,
		},
		Key: "sk-relay",
	})
	if err != nil {
		t.Fatal(err)
	}
	var claudeBinding Binding
	for _, b := range w.Bindings {
		if b.CLI == Claude {
			claudeBinding = b
		}
	}
	plan, err := m.Plan(ctx, PlanRequest{
		CLI:          Claude,
		ProfileID:    "11111111-1111-4111-8111-111111111111",
		Revision:     1,
		InspectionID: claudeBinding.InspectionID,
	})
	if err != nil {
		t.Fatalf("plan apply failed: %v", err)
	}
	w, err = m.Apply(ctx, ApplyRequest{PlanID: plan.ID, OperationID: "apply-1"})
	if err != nil {
		t.Fatalf("apply failed: %v", err)
	}
	for _, b := range w.Bindings {
		if b.CLI == Claude {
			claudeBinding = b
		}
	}
	restorePlan, err := m.Plan(ctx, PlanRequest{
		CLI:          Claude,
		Restore:      true,
		InspectionID: claudeBinding.InspectionID,
	})
	if err != nil {
		t.Fatalf("plan restore failed: %v", err)
	}
	w, err = m.Apply(ctx, ApplyRequest{PlanID: restorePlan.ID, OperationID: "restore-1"})
	if err != nil {
		t.Fatalf("apply restore failed: %v", err)
	}
	// Idempotent retry must succeed.
	if _, err = m.Apply(ctx, ApplyRequest{PlanID: restorePlan.ID, OperationID: "restore-1"}); err != nil {
		t.Fatalf("idempotent restore retry failed: %v", err)
	}
	// Workspace must remain queryable without StoreInvalid, both immediately and after restart.
	if err := m.Close(); err != nil {
		t.Fatal(err)
	}
	m, err = New(Options{Directory: dir, Home: home, Owner: uint32(os.Geteuid())})
	if err != nil {
		t.Fatalf("reopen after restore failed: %v", err)
	}
	defer func() { _ = m.Close() }()
	w, err = m.Query(ctx)
	if err != nil {
		t.Fatalf("query after restore failed: %v", err)
	}
	for _, b := range w.Bindings {
		if b.CLI == Claude && b.ProfileID != "" {
			t.Fatalf("expected unbound claude after restore, got %q", b.ProfileID)
		}
	}
	data, err := os.ReadFile(filepath.Join(claudeDir, "settings.json"))
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(string(data), "ANTHROPIC_BASE_URL") || strings.Contains(string(data), "ANTHROPIC_AUTH_TOKEN") {
		t.Fatalf("third-party keys were not stripped: %s", string(data))
	}
	if !strings.Contains(string(data), `"KEEP_ME": "1"`) {
		t.Fatalf("unrelated env key was lost: %s", string(data))
	}
}

func TestLegacyEmptyAppliedSelfHealsOnLoad(t *testing.T) {
	t.Parallel()
	home, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	dir := filepath.Join(home, "profiles")
	m, err := New(Options{Directory: dir, Home: home, Owner: uint32(os.Geteuid())})
	if err != nil {
		t.Fatal(err)
	}
	if err := m.Close(); err != nil {
		t.Fatal(err)
	}
	corrupt := recoveryState{
		Schema: 2,
		Applied: map[CLI]application{
			Claude: {Schema: 2, ProfileID: "", PlanID: "old-plan", OperationID: "old-op"},
		},
	}
	b, _ := json.Marshal(corrupt)
	if err := os.WriteFile(filepath.Join(dir, "recovery.json"), b, 0600); err != nil {
		t.Fatal(err)
	}
	m, err = New(Options{Directory: dir, Home: home, Owner: uint32(os.Geteuid())})
	if err != nil {
		t.Fatalf("reopen with empty applied profile_id failed: %v", err)
	}
	defer func() { _ = m.Close() }()
	if _, err := m.Query(context.Background()); err != nil {
		t.Fatalf("query should self-heal empty applied entry, got: %v", err)
	}
}

func TestOfficialSnapshotPlanApplyAndMetadataEditPreserveTokens(t *testing.T) {
	t.Parallel()
	home, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	codexDir := filepath.Join(home, ".codex")
	if err := os.Mkdir(codexDir, 0755); err != nil {
		t.Fatal(err)
	}
	tomlContent := "# User comment must survive\nmodel = \"gpt-5\"\nmodel_provider = \"krill\"\n\n[model_providers.krill]\nbase_url = \"https://api.kbsfdxc.net/codex/v1\"\nwire_api = \"responses\"\n\n[mcp_servers.demo]\ncommand = \"npx\"\n"
	oauthAuth := `{"tokens":{"refresh_token":"rt-secret-123"}}`
	if err := os.WriteFile(filepath.Join(codexDir, "config.toml"), []byte(tomlContent), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(codexDir, "auth.json"), []byte(oauthAuth), 0600); err != nil {
		t.Fatal(err)
	}

	dir := filepath.Join(home, "profiles")
	m, err := New(Options{Directory: dir, Home: home, Owner: uint32(os.Geteuid())})
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = m.Close() }()
	ctx := context.Background()

	// 1. Save official Codex snapshot while OAuth tokens are present.
	offID := "22222222-2222-4222-8222-222222222222"
	w, err := m.Mutate(ctx, Mutation{
		Action:      "save",
		OperationID: "create-official",
		Profile: Profile{
			ID:         offID,
			Name:       "Codex Work",
			Kind:       "native",
			NativeCLI:  Codex,
			Multiplier: 1,
		},
	})
	if err != nil {
		t.Fatalf("create official failed: %v", err)
	}
	// 2. Overwrite local auth.json with third-party API key (simulating switch away).
	if err := os.WriteFile(filepath.Join(codexDir, "auth.json"), []byte(`{"OPENAI_API_KEY":"sk-third"}`), 0600); err != nil {
		t.Fatal(err)
	}
	// 3. Rename inactive official profile — must NOT overwrite saved OAuth snapshot!
	w, err = m.Mutate(ctx, Mutation{
		Action:           "save",
		OperationID:      "rename-official",
		ExpectedRevision: 1,
		Profile: Profile{
			ID:         offID,
			Name:       "Codex Main",
			Kind:       "native",
			NativeCLI:  Codex,
			Multiplier: 1,
		},
	})
	if err != nil {
		t.Fatalf("rename official failed: %v", err)
	}
	var codexBinding Binding
	for _, b := range w.Bindings {
		if b.CLI == Codex {
			codexBinding = b
		}
	}
	// 4. Plan + Apply official profile must succeed and restore OAuth tokens + comments.
	plan, err := m.Plan(ctx, PlanRequest{
		CLI:          Codex,
		ProfileID:    offID,
		Revision:     2,
		InspectionID: codexBinding.InspectionID,
	})
	if err != nil {
		t.Fatalf("plan official apply failed: %v", err)
	}
	if _, err := m.Apply(ctx, ApplyRequest{PlanID: plan.ID, OperationID: "apply-official"}); err != nil {
		t.Fatalf("apply official failed: %v", err)
	}
	restoredAuth, err := os.ReadFile(filepath.Join(codexDir, "auth.json"))
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(restoredAuth), "rt-secret-123") {
		t.Fatalf("expected OAuth refresh token to survive rename + apply, got: %s", string(restoredAuth))
	}
	restoredTOML, err := os.ReadFile(filepath.Join(codexDir, "config.toml"))
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(restoredTOML), "# User comment must survive") {
		t.Fatalf("TOML comment was lost: %s", string(restoredTOML))
	}
	if strings.Contains(string(restoredTOML), "model_provider =") {
		t.Fatalf("top-level model_provider should have been stripped: %s", string(restoredTOML))
	}
	if !strings.Contains(string(restoredTOML), "[mcp_servers.demo]") {
		t.Fatalf("MCP server section was lost: %s", string(restoredTOML))
	}
}

func TestCodexAndClaudeRestoreThenSwitchBackToThirdPartyAPI(t *testing.T) {
	t.Parallel()
	home, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	codexDir := filepath.Join(home, ".codex")
	if err := os.Mkdir(codexDir, 0755); err != nil {
		t.Fatal(err)
	}
	initialTOML := "# keep me\nmodel = \"gpt-5.3-codex\"\nmodel_provider = \"krill\"\n\n[model_providers.krill]\nbase_url = \"https://api.kbsfdxc.net/codex/v1\"\nwire_api = \"responses\"\n\n[mcp_servers.tools]\ncommand = \"npx\"\n"
	if err := os.WriteFile(filepath.Join(codexDir, "config.toml"), []byte(initialTOML), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(codexDir, "auth.json"), []byte(`{"auth_mode":"apikey","OPENAI_API_KEY":"sk-old"}`), 0600); err != nil {
		t.Fatal(err)
	}
	claudeDir := filepath.Join(home, ".claude")
	if err := os.Mkdir(claudeDir, 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(claudeDir, "settings.json"), []byte("{\"model\":\"claude-sonnet-4-6\"}\n"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(home, ".claude.json"), []byte(`{"oauthAccount":{"accountUuid":"acc-1"}}`), 0600); err != nil {
		t.Fatal(err)
	}

	dir := filepath.Join(home, "profiles")
	m, err := New(Options{Directory: dir, Home: home, Owner: uint32(os.Geteuid())})
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = m.Close() }()
	ctx := context.Background()

	apiID := "33333333-3333-4333-8333-333333333333"
	w, err := m.Mutate(ctx, Mutation{
		Action:      "save",
		OperationID: "save-api",
		Profile: Profile{
			ID:         apiID,
			Name:       "Derouter",
			BaseURL:    "https://api.derouter.ai/proxy",
			Multiplier: 0.3,
		},
		Key: "sk-derouter",
	})
	if err != nil {
		t.Fatal(err)
	}
	findBinding := func(ws Workspace, cli CLI) Binding {
		for _, b := range ws.Bindings {
			if b.CLI == cli {
				return b
			}
		}
		t.Fatalf("missing binding for %s", cli)
		return Binding{}
	}

	// 1. Codex: Restore ("无") -> must become clean "missing" (NOT "invalid"), then switch to third-party API.
	cb := findBinding(w, Codex)
	rp, err := m.Plan(ctx, PlanRequest{CLI: Codex, Restore: true, InspectionID: cb.InspectionID})
	if err != nil {
		t.Fatalf("codex restore plan failed: %v", err)
	}
	w, err = m.Apply(ctx, ApplyRequest{PlanID: rp.ID, OperationID: "codex-restore"})
	if err != nil {
		t.Fatalf("codex restore apply failed: %v", err)
	}
	cb = findBinding(w, Codex)
	if cb.State == "invalid" {
		t.Fatalf("codex became invalid after restore: %+v", cb)
	}
	p2, err := m.Plan(ctx, PlanRequest{CLI: Codex, ProfileID: apiID, Revision: 1, InspectionID: cb.InspectionID})
	if err != nil {
		t.Fatalf("codex switch back to third-party API plan failed: %v", err)
	}
	w, err = m.Apply(ctx, ApplyRequest{PlanID: p2.ID, OperationID: "codex-apply-2"})
	if err != nil {
		t.Fatalf("codex switch back to third-party API apply failed: %v", err)
	}
	if got := findBinding(w, Codex); got.State != "applied" || got.ProfileID != apiID {
		t.Fatalf("expected codex applied to %s, got %+v", apiID, got)
	}
	tomlAfter, _ := os.ReadFile(filepath.Join(codexDir, "config.toml"))
	if !strings.Contains(string(tomlAfter), "# keep me") || !strings.Contains(string(tomlAfter), "[mcp_servers.tools]") {
		t.Fatalf("codex comments or MCP lost: %s", string(tomlAfter))
	}

	// 2. Claude: starts in official OAuth "account" state -> switch directly to third-party API.
	clb := findBinding(w, Claude)
	if clb.State != "account" {
		t.Fatalf("expected claude account state, got %s", clb.State)
	}
	cp, err := m.Plan(ctx, PlanRequest{CLI: Claude, ProfileID: apiID, Revision: 1, InspectionID: clb.InspectionID})
	if err != nil {
		t.Fatalf("claude switch from account to third-party API plan failed: %v", err)
	}
	w, err = m.Apply(ctx, ApplyRequest{PlanID: cp.ID, OperationID: "claude-apply-from-account"})
	if err != nil {
		t.Fatalf("claude switch from account to third-party API apply failed: %v", err)
	}
	if got := findBinding(w, Claude); got.State != "applied" || got.ProfileID != apiID {
		t.Fatalf("expected claude applied to %s, got %+v", apiID, got)
	}
}
