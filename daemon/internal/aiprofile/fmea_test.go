package aiprofile

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

type fakeClaudeKeychain struct {
	secret   string
	readErr  error
	writeErr error
}

func (f *fakeClaudeKeychain) Read() (string, bool, error) {
	if f.readErr != nil {
		return "", false, f.readErr
	}
	if f.secret == "" {
		return "", false, nil
	}
	return f.secret, true, nil
}

func (f *fakeClaudeKeychain) Write(secret string) error {
	if f.writeErr != nil {
		return f.writeErr
	}
	f.secret = secret
	return nil
}

func (f *fakeClaudeKeychain) Delete() error {
	if f.writeErr != nil {
		return f.writeErr
	}
	f.secret = ""
	return nil
}

func TestFMEA_UnsavedCodexOfficialLoginPreservedByBaselineOnThirdPartySwitch(t *testing.T) {
	t.Parallel()
	home, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	codexDir := filepath.Join(home, ".codex")
	if err := os.Mkdir(codexDir, 0755); err != nil {
		t.Fatal(err)
	}
	oauthJSON := `{"tokens":{"access_token":"acc-orig","refresh_token":"rt-precious-original"}}`
	if err := os.WriteFile(filepath.Join(codexDir, "config.toml"), []byte("model = \"gpt-5.3-codex\"\n"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(codexDir, "auth.json"), []byte(oauthJSON), 0600); err != nil {
		t.Fatal(err)
	}

	m, err := New(Options{Directory: filepath.Join(home, "profiles"), Home: home, Owner: uint32(os.Geteuid())})
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = m.Close() }()
	ctx := context.Background()

	apiID := "44444444-4444-4444-8444-444444444444"
	w, err := m.Mutate(ctx, Mutation{
		Action: "save", OperationID: "save-api",
		Profile: Profile{ID: apiID, Name: "Relay", BaseURL: "https://relay.example/v1", Multiplier: 0.2},
		Key:     "sk-relay",
	})
	if err != nil {
		t.Fatal(err)
	}
	var cb Binding
	for _, b := range w.Bindings {
		if b.CLI == Codex {
			cb = b
		}
	}
	// Switch directly from unsaved official OAuth login to third-party API.
	plan, err := m.Plan(ctx, PlanRequest{CLI: Codex, ProfileID: apiID, Revision: 1, InspectionID: cb.InspectionID})
	if err != nil {
		t.Fatalf("plan switch from unsaved official failed: %v", err)
	}
	w, err = m.Apply(ctx, ApplyRequest{PlanID: plan.ID, OperationID: "apply-api"})
	if err != nil {
		t.Fatalf("apply third-party failed: %v", err)
	}
	// Now click "无 (Restore)" -> must restore the original pre-Pax OAuth refresh_token!
	for _, b := range w.Bindings {
		if b.CLI == Codex {
			cb = b
		}
	}
	rPlan, err := m.Plan(ctx, PlanRequest{CLI: Codex, Restore: true, InspectionID: cb.InspectionID})
	if err != nil {
		t.Fatalf("plan restore baseline failed: %v", err)
	}
	if _, err := m.Apply(ctx, ApplyRequest{PlanID: rPlan.ID, OperationID: "restore-baseline"}); err != nil {
		t.Fatalf("apply restore baseline failed: %v", err)
	}
	gotAuth, err := os.ReadFile(filepath.Join(codexDir, "auth.json"))
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(gotAuth), "rt-precious-original") {
		t.Fatalf("expected original OAuth refresh_token to be restored from baseline, got: %s", string(gotAuth))
	}
}

func TestFMEA_OfficialCaptureRejectsEmptyLoginWhenOnThirdPartyAPI(t *testing.T) {
	t.Parallel()
	home, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	codexDir := filepath.Join(home, ".codex")
	if err := os.Mkdir(codexDir, 0755); err != nil {
		t.Fatal(err)
	}
	// Codex is currently on third-party API (no OAuth tokens).
	if err := os.WriteFile(filepath.Join(codexDir, "config.toml"), []byte("model_provider = \"pax\"\n[model_providers.pax]\nbase_url = \"https://relay.test/v1\"\n"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(codexDir, "auth.json"), []byte(`{"auth_mode":"apikey","OPENAI_API_KEY":"sk-only"}`), 0600); err != nil {
		t.Fatal(err)
	}
	m, err := New(Options{Directory: filepath.Join(home, "profiles"), Home: home, Owner: uint32(os.Geteuid())})
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = m.Close() }()

	_, err = m.Mutate(context.Background(), Mutation{
		Action: "save", OperationID: "empty-official",
		Profile: Profile{
			ID:   "55555555-5555-4555-8555-555555555555",
			Name: "Empty Official", Kind: "native", NativeCLI: Codex, Multiplier: 1,
		},
	})
	if !errors.Is(err, OfficialLoginMissing) {
		t.Fatalf("expected OfficialLoginMissing when creating official profile without OAuth tokens, got: %v", err)
	}
}

func TestFMEA_ClaudeMultiOfficialAccountsSwitchWithKeychainAndWriteBack(t *testing.T) {
	t.Parallel()
	home, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	claudeDir := filepath.Join(home, ".claude")
	if err := os.Mkdir(claudeDir, 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(claudeDir, "settings.json"), []byte("{\"model\":\"claude-sonnet-4-6\"}\n"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(home, ".claude.json"), []byte(`{"oauthAccount":{"emailAddress":"a@example.com"}}`), 0600); err != nil {
		t.Fatal(err)
	}
	kc := &fakeClaudeKeychain{secret: `{"claudeAiOauth":{"refreshToken":"rt-A-v1"}}`}

	m, err := New(Options{
		Directory: filepath.Join(home, "profiles"),
		Home:      home,
		Owner:     uint32(os.Geteuid()),
		keychain:  kc,
	})
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = m.Close() }()
	ctx := context.Background()

	// 1. Capture Official Account A.
	idA := "66666666-6666-4666-8666-666666666666"
	w, err := m.Mutate(ctx, Mutation{
		Action: "save", OperationID: "cap-a",
		Profile: Profile{ID: idA, Name: "Claude A", Kind: "native", NativeCLI: Claude, Multiplier: 1},
	})
	if err != nil {
		t.Fatalf("capture Claude A failed: %v", err)
	}
	// Apply A so it becomes active.
	var clb Binding
	for _, b := range w.Bindings {
		if b.CLI == Claude {
			clb = b
		}
	}
	pA, err := m.Plan(ctx, PlanRequest{CLI: Claude, ProfileID: idA, Revision: 1, InspectionID: clb.InspectionID})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := m.Apply(ctx, ApplyRequest{PlanID: pA.ID, OperationID: "apply-a"}); err != nil {
		t.Fatal(err)
	}

	// 2. Simulate user logging into Account B in Terminal and capturing Official Account B.
	kc.secret = `{"claudeAiOauth":{"refreshToken":"rt-B-v1"}}`
	if err := os.WriteFile(filepath.Join(home, ".claude.json"), []byte(`{"oauthAccount":{"emailAddress":"b@example.com"}}`), 0600); err != nil {
		t.Fatal(err)
	}
	idB := "77777777-7777-4777-8777-777777777777"
	w, err = m.Mutate(ctx, Mutation{
		Action: "save", OperationID: "cap-b",
		Profile: Profile{ID: idB, Name: "Claude B", Kind: "native", NativeCLI: Claude, Multiplier: 1},
	})
	if err != nil {
		t.Fatalf("capture Claude B failed: %v", err)
	}

	// 3. Switch to B, then simulate token rotation on B (rt-B-v2), then switch back to A -> A must restore rt-A-v1!
	for _, b := range w.Bindings {
		if b.CLI == Claude {
			clb = b
		}
	}
	pB, err := m.Plan(ctx, PlanRequest{CLI: Claude, ProfileID: idB, Revision: 1, InspectionID: clb.InspectionID})
	if err != nil {
		t.Fatal(err)
	}
	w, err = m.Apply(ctx, ApplyRequest{PlanID: pB.ID, OperationID: "apply-b"})
	if err != nil {
		t.Fatal(err)
	}
	kc.secret = `{"claudeAiOauth":{"refreshToken":"rt-B-v2-rotated"}}`
	for _, b := range w.Bindings {
		if b.CLI == Claude {
			clb = b
		}
	}
	pA2, err := m.Plan(ctx, PlanRequest{CLI: Claude, ProfileID: idA, Revision: 1, InspectionID: clb.InspectionID})
	if err != nil {
		t.Fatal(err)
	}
	w, err = m.Apply(ctx, ApplyRequest{PlanID: pA2.ID, OperationID: "apply-a-2"})
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(kc.secret, "rt-A-v1") {
		t.Fatalf("expected keychain to restore Claude A token, got: %s", kc.secret)
	}
	claudeJSON, _ := os.ReadFile(filepath.Join(home, ".claude.json"))
	if !strings.Contains(string(claudeJSON), "a@example.com") {
		t.Fatalf("expected .claude.json to restore account A, got: %s", string(claudeJSON))
	}

	// 4. Switch back to B -> must restore rotated rt-B-v2-rotated (write-back worked!).
	for _, b := range w.Bindings {
		if b.CLI == Claude {
			clb = b
		}
	}
	pB2, err := m.Plan(ctx, PlanRequest{CLI: Claude, ProfileID: idB, Revision: 1, InspectionID: clb.InspectionID})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := m.Apply(ctx, ApplyRequest{PlanID: pB2.ID, OperationID: "apply-b-2"}); err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(kc.secret, "rt-B-v2-rotated") {
		t.Fatalf("expected write-back rotated token for Claude B, got: %s", kc.secret)
	}
}

func TestFMEA_CleanResetClearsClaudeKeychainAndCodexAuthAndPreservesSavedProfiles(t *testing.T) {
	t.Parallel()
	home, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	claudeDir := filepath.Join(home, ".claude")
	codexDir := filepath.Join(home, ".codex")
	for _, d := range []string{claudeDir, codexDir} {
		if err := os.Mkdir(d, 0755); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.WriteFile(filepath.Join(claudeDir, "settings.json"), []byte("{\"model\":\"claude-sonnet-4-6\",\"env\":{\"ANTHROPIC_BASE_URL\":\"https://relay.test\",\"ANTHROPIC_AUTH_TOKEN\":\"sk-1\",\"KEEP\":\"ok\"}}\n"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(claudeDir, ".credentials.json"), []byte(`{"claudeAiOauth":{"accessToken":"tok"}}`), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(home, ".claude.json"), []byte(`{"theme":"dark","oauthAccount":{"accountUuid":"u-1","emailAddress":"u@example.com"}}`), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(codexDir, "config.toml"), []byte("# keep comment\nmodel = \"gpt-5.3-codex\"\nmodel_provider = \"krill\"\n\n[model_providers.krill]\nbase_url = \"https://relay.test/codex/v1\"\n\n[mcp_servers.demo]\ncommand = \"npx\"\n"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(codexDir, "auth.json"), []byte(`{"tokens":{"access_token":"acc-1","refresh_token":"rt-1"}}`), 0600); err != nil {
		t.Fatal(err)
	}

	kc := &fakeClaudeKeychain{secret: `{"claudeAiOauth":{"refreshToken":"rt-claude-clean"}}`}
	m, err := New(Options{Directory: filepath.Join(home, "profiles"), Home: home, Owner: uint32(os.Geteuid()), keychain: kc})
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = m.Close() }()
	ctx := context.Background()

	// Save official profiles for both Claude and Codex first.
	claudeOffID := "88888888-8888-4888-8888-888888888888"
	codexOffID := "99999999-9999-4999-8999-999999999999"
	if _, err := m.Mutate(ctx, Mutation{
		Action: "save", OperationID: "save-cl-off",
		Profile: Profile{ID: claudeOffID, Name: "Claude Off", Kind: "native", NativeCLI: Claude, Multiplier: 1},
	}); err != nil {
		t.Fatalf("save claude official failed: %v", err)
	}
	w, err := m.Mutate(ctx, Mutation{
		Action: "save", OperationID: "save-cx-off",
		Profile: Profile{ID: codexOffID, Name: "Codex Off", Kind: "native", NativeCLI: Codex, Multiplier: 1},
	})
	if err != nil {
		t.Fatalf("save codex official failed: %v", err)
	}
	find := func(ws Workspace, cli CLI) Binding {
		for _, b := range ws.Bindings {
			if b.CLI == cli {
				return b
			}
		}
		t.Fatalf("missing binding %s", cli)
		return Binding{}
	}

	// Clean Reset Claude -> keychain empty, .credentials.json deleted, oauthAccount stripped, env API stripped, theme kept.
	clPlan, err := m.Plan(ctx, PlanRequest{CLI: Claude, ClearLocal: true, InspectionID: find(w, Claude).InspectionID})
	if err != nil {
		t.Fatalf("plan claude clear_local failed: %v", err)
	}
	w, err = m.Apply(ctx, ApplyRequest{PlanID: clPlan.ID, OperationID: "clear-claude"})
	if err != nil {
		t.Fatalf("apply claude clear_local failed: %v", err)
	}
	if kc.secret != "" {
		t.Fatalf("expected claude keychain to be cleared, got: %s", kc.secret)
	}
	if _, err := os.Stat(filepath.Join(claudeDir, ".credentials.json")); !os.IsNotExist(err) {
		t.Fatalf("expected .credentials.json removed")
	}
	claudeJSON, _ := os.ReadFile(filepath.Join(home, ".claude.json"))
	if strings.Contains(string(claudeJSON), "oauthAccount") || !strings.Contains(string(claudeJSON), `"theme"`) {
		t.Fatalf("unexpected .claude.json after clear: %s", string(claudeJSON))
	}
	claudeSettings, _ := os.ReadFile(filepath.Join(claudeDir, "settings.json"))
	if strings.Contains(string(claudeSettings), "ANTHROPIC_BASE_URL") || !strings.Contains(string(claudeSettings), `"KEEP": "ok"`) {
		t.Fatalf("unexpected settings.json after clear: %s", string(claudeSettings))
	}

	// Clean Reset Codex -> auth.json deleted, model_provider & [model_providers.*] removed, comments & MCP preserved.
	cxPlan, err := m.Plan(ctx, PlanRequest{CLI: Codex, ClearLocal: true, InspectionID: find(w, Codex).InspectionID})
	if err != nil {
		t.Fatalf("plan codex clear_local failed: %v", err)
	}
	w, err = m.Apply(ctx, ApplyRequest{PlanID: cxPlan.ID, OperationID: "clear-codex"})
	if err != nil {
		t.Fatalf("apply codex clear_local failed: %v", err)
	}
	if _, err := os.Stat(filepath.Join(codexDir, "auth.json")); !os.IsNotExist(err) {
		t.Fatalf("expected codex auth.json removed")
	}
	codexTOML, _ := os.ReadFile(filepath.Join(codexDir, "config.toml"))
	if strings.Contains(string(codexTOML), "model_provider") || !strings.Contains(string(codexTOML), "# keep comment") || !strings.Contains(string(codexTOML), "[mcp_servers.demo]") {
		t.Fatalf("unexpected codex config.toml after clear: %s", string(codexTOML))
	}
	if got := find(w, Codex).State; got != "missing" {
		t.Fatalf("expected codex state missing after clear, got %s", got)
	}

	// Verify saved official profiles still exist and can be deleted cleanly (no StoreInvalid from snapshot file!).
	if _, err := m.Mutate(ctx, Mutation{
		Action: "delete", OperationID: "del-cl-off", ExpectedRevision: 1,
		Profile: Profile{ID: claudeOffID},
	}); err != nil {
		t.Fatalf("delete official profile failed: %v", err)
	}
	if _, err := os.Stat(filepath.Join(home, "profiles", "profiles", claudeOffID)); !os.IsNotExist(err) {
		t.Fatalf("expected deleted official profile dir removed cleanly")
	}
}
