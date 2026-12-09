package aiprofile

import (
	"bytes"
	"encoding/json"
	"os"
	"path/filepath"
	"strconv"
	"strings"

	"github.com/pelletier/go-toml/v2"
)

type officialSnapshot struct {
	Schema             int             `json:"schema"`
	CLI                CLI             `json:"cli"`
	Files              []nativeFile    `json:"files"`
	ClaudeKeychain     string          `json:"claude_keychain,omitempty"`
	ClaudeOAuthAccount json.RawMessage `json:"claude_oauth_account,omitempty"`
	AccountFingerprint string          `json:"account_fingerprint,omitempty"`
}

func (m *Manager) officialSnapshotPath(profileID string) string {
	return filepath.Join(m.dir, "profiles", profileID, "official_snapshot.json")
}

func (m *Manager) loadOfficialSnapshot(profileID string) (officialSnapshot, bool, error) {
	b, err := os.ReadFile(m.officialSnapshotPath(profileID))
	if os.IsNotExist(err) {
		return officialSnapshot{}, false, nil
	}
	if err != nil {
		return officialSnapshot{}, false, err
	}
	var snap officialSnapshot
	if err := json.Unmarshal(b, &snap); err != nil {
		return officialSnapshot{}, false, err
	}
	return snap, true, nil
}

// resolveNativeTargetFiles is shared by Plan and Apply so both phases compute identical targets.
func (m *Manager) resolveNativeTargetFiles(profile savedProfile, cli CLI, current []nativeFile) ([]nativeFile, error) {
	if snap, hasSnap, snapErr := m.loadOfficialSnapshot(profile.ID); snapErr == nil && hasSnap && len(snap.Files) > 0 {
		return snap.Files, nil
	}
	if files, err := m.loadGenerated(profile, cli, template{}); err == nil {
		return files, nil
	}
	return stripThirdPartyOverrides(cli, current), nil
}

// resolveAPITargetFiles patches an existing API config in place when possible, or cleanly
// transitions from an official account / restored / dormant non-API state without touching
// malformed or ambiguous configurations.
func (m *Manager) resolveAPITargetFiles(cli CLI, files []nativeFile, base, key, model string) ([]nativeFile, error) {
	if patched, err := patchCurrent(cli, files, base, key); err == nil {
		return patched, nil
	} else if cli != Claude && cli != Codex {
		return nil, err
	}
	switch cli {
	case Claude:
		account, _ := m.claudeAccount()
		return switchClaudeToAPI(files, base, key, account)
	case Codex:
		return switchCodexToAPI(files, base, key, model)
	default:
		return nil, Unsupported
	}
}

func switchClaudeToAPI(files []nativeFile, base, key string, allowCreateForAccount bool) ([]nativeFile, error) {
	raw := fileData(files, "settings.json")
	if len(bytes.TrimSpace(raw)) == 0 {
		for _, f := range files {
			if f.Name == "settings.json" && f.Exists {
				return nil, Invalid
			}
		}
		if !allowCreateForAccount {
			return nil, Unsupported
		}
		raw = []byte("{}\n")
	}
	cfg, err := jsonObject(raw)
	if err != nil {
		return nil, err
	}
	if cfg["apiKeyHelper"] != nil {
		return nil, Unsupported
	}
	env := map[string]any{}
	if existing, ok := cfg["env"]; ok {
		parsed, good := existing.(map[string]any)
		if !good {
			return nil, Unsupported
		}
		for _, k := range []string{"CLAUDE_CODE_USE_BEDROCK", "CLAUDE_CODE_USE_VERTEX", "CLAUDE_CODE_USE_FOUNDRY"} {
			if _, exists := parsed[k]; exists {
				return nil, Unsupported
			}
		}
		if _, hasTok := parsed["ANTHROPIC_AUTH_TOKEN"]; hasTok {
			if _, hasKey := parsed["ANTHROPIC_API_KEY"]; hasKey {
				return nil, Unsupported
			}
		}
		for k, v := range parsed {
			if k == "ANTHROPIC_BASE_URL" || k == "ANTHROPIC_AUTH_TOKEN" || k == "ANTHROPIC_API_KEY" {
				continue
			}
			env[k] = v
		}
	}
	env["ANTHROPIC_BASE_URL"] = base
	env["ANTHROPIC_AUTH_TOKEN"] = key
	encoded, err := json.Marshal(env)
	if err != nil {
		return nil, Invalid
	}
	next, err := insertJSONProperty(raw, "env", encoded)
	if err != nil {
		return nil, err
	}
	out := replaceData(files, "settings.json", next)
	if _, v, err := transform(Claude, out, "", ""); err != nil || v.url != base || v.key != key {
		return nil, Invalid
	}
	return out, nil
}

func switchCodexToAPI(files []nativeFile, base, key, model string) ([]nativeFile, error) {
	rawTOML := fileData(files, "config.toml")
	cfg := map[string]any{}
	if len(rawTOML) > 0 {
		if toml.Unmarshal(rawTOML, &cfg) != nil {
			return nil, Invalid
		}
	}
	if provider := text(cfg["model_provider"]); provider != "" && provider != "openai" && provider != "pax" {
		// Allow self-healing a stale custom provider when auth.json is missing; reject only if auth.json has another key.
		if rawAuth := fileData(files, "auth.json"); len(rawAuth) > 0 {
			return nil, Unsupported
		}
	}
	if cfg["profile"] != nil || cfg["chatgpt_base_url"] != nil {
		return nil, Unsupported
	}
	if store := text(cfg["cli_auth_credentials_store"]); store != "" && store != "auto" && store != "file" {
		return nil, Unsupported
	}
	if mode := text(cfg["forced_login_method"]); mode != "" && mode != "api" {
		return nil, Unsupported
	}
	if rawAuth := fileData(files, "auth.json"); len(rawAuth) > 0 {
		auth, err := jsonObject(rawAuth)
		if err != nil {
			return nil, Invalid
		}
		if text(auth["OPENAI_API_KEY"]) != "" {
			return nil, Unsupported
		}
	}
	cleaned := rawTOML
	if len(cleaned) > 0 {
		if stripped, ok := stripCodexModelProviderPreservingTOML(cleaned); ok {
			cleaned = stripped
		}
	}
	if existing, ok := cfg["model"]; ok {
		if text(existing) == "" {
			return nil, Unsupported
		}
	} else {
		chosen := strings.TrimSpace(model)
		if chosen == "" {
			chosen = "gpt-5.3-codex"
		}
		cleaned = append([]byte("model = "+strconv.Quote(chosen)+"\n"), cleaned...)
	}
	cleaned = append([]byte("model_provider = \"pax\"\n"), cleaned...)
	cleaned = append(cleaned, []byte("\n[model_providers.pax]\nname = \"Pax API\"\nbase_url = "+strconv.Quote(base)+"\nwire_api = \"responses\"\nrequires_openai_auth = true\n")...)
	authBytes, err := json.Marshal(map[string]string{"auth_mode": "apikey", "OPENAI_API_KEY": key})
	if err != nil {
		return nil, Invalid
	}
	out := replaceData(replaceData(files, "config.toml", cleaned), "auth.json", authBytes)
	if _, v, err := transform(Codex, out, "", ""); err != nil || v.url != base || v.key != key {
		return nil, Invalid
	}
	return out, nil
}

// writeBackActiveOfficial refreshes the currently active official profile's snapshot
// before switching away, preserving rotated OAuth refresh tokens on disk/Keychain.
// It refuses to overwrite if the user logged into a different account externally in Terminal.
func (m *Manager) writeBackActiveOfficial(cli CLI, current []nativeFile) error {
	var a application
	ok, err := m.readState("applied", string(cli), &a)
	if err != nil || !ok || a.ProfileID == "" {
		return nil
	}
	prev, exists := m.profiles[a.ProfileID]
	if !exists || prev.Kind != "native" || prev.NativeCLI != cli {
		return nil
	}
	curSnap, hasLogin, err := m.captureOfficialState(cli, current)
	if err != nil {
		return err
	}
	if !hasLogin {
		return nil
	}
	if existingSnap, hasExisting, loadErr := m.loadOfficialSnapshot(prev.ID); loadErr == nil && hasExisting {
		if existingSnap.AccountFingerprint != "" && curSnap.AccountFingerprint != "" && existingSnap.AccountFingerprint != curSnap.AccountFingerprint {
			// Disk now holds a different account (e.g., user ran `claude login` / `codex login` for a new account);
			// never overwrite the previous official profile's vault with another account's tokens.
			return nil
		}
	}
	return writePrivateJSONAtomic(m.officialSnapshotPath(prev.ID), curSnap)
}

// stripThirdPartyOverrides removes third-party API base_url/key overrides while preserving
// official OAuth tokens, comments, and all unrelated user settings.
func stripThirdPartyOverrides(cli CLI, files []nativeFile) []nativeFile {
	out := append([]nativeFile(nil), files...)
	switch cli {
	case Claude:
		for i, f := range out {
			if f.Name != "settings.json" || !f.Exists || len(f.Data) == 0 {
				continue
			}
			obj, err := jsonObject(f.Data)
			if err != nil {
				continue
			}
			if env, ok := obj["env"].(map[string]any); ok {
				delete(env, "ANTHROPIC_BASE_URL")
				delete(env, "ANTHROPIC_AUTH_TOKEN")
				delete(env, "ANTHROPIC_API_KEY")
				if len(env) == 0 {
					delete(obj, "env")
				}
			}
			if b, err := json.MarshalIndent(obj, "", "  "); err == nil {
				out[i].Data = append(b, '\n')
			}
		}
	case Codex:
		for i, f := range out {
			if f.Name == "auth.json" && f.Exists && len(f.Data) > 0 {
				obj, err := jsonObject(f.Data)
				if err != nil {
					continue
				}
				delete(obj, "OPENAI_API_KEY")
				if mode, ok := obj["auth_mode"].(string); ok && mode == "apikey" {
					delete(obj, "auth_mode")
				}
				if len(obj) == 0 {
					out[i].Exists = false
					out[i].Data = nil
				} else if b, err := json.MarshalIndent(obj, "", "  "); err == nil {
					out[i].Data = append(b, '\n')
				}
			}
			if f.Name == "config.toml" && f.Exists && len(f.Data) > 0 {
				if stripped, ok := stripCodexModelProviderPreservingTOML(f.Data); ok {
					out[i].Data = stripped
				}
			}
		}
	}
	return out
}

// stripCodexModelProviderPreservingTOML removes the top-level model_provider assignment
// and its associated [model_providers.<id>] table (plus any [model_providers.pax] table)
// without rewriting comments or unrelated tables.
func stripCodexModelProviderPreservingTOML(raw []byte) ([]byte, bool) {
	var parsed map[string]any
	if err := toml.Unmarshal(raw, &parsed); err != nil {
		return nil, false
	}
	if parsed == nil {
		return raw, true
	}
	activeProvider := text(parsed["model_provider"])
	dropTables := map[string]bool{
		"[model_providers.pax]":   true,
		`[model_providers."pax"]`: true,
		"[model_providers.'pax']": true,
	}
	if activeProvider != "" && activeProvider != "openai" {
		dropTables["[model_providers."+activeProvider+"]"] = true
		dropTables[`[model_providers."`+activeProvider+`"]`] = true
		dropTables["[model_providers.'"+activeProvider+"']"] = true
	}
	lines := strings.SplitAfter(string(raw), "\n")
	var out strings.Builder
	inSection := ""
	skipTable := false
	for _, line := range lines {
		trimmed := strings.TrimSpace(line)
		if strings.HasPrefix(trimmed, "[") {
			header := trimmed
			if idx := strings.Index(header, "#"); idx >= 0 {
				header = strings.TrimSpace(header[:idx])
			}
			inSection = header
			if dropTables[header] {
				skipTable = true
				continue
			}
			skipTable = false
		}
		if skipTable {
			continue
		}
		if inSection == "" && isTopLevelTOMLKey(trimmed, "model_provider") {
			continue
		}
		out.WriteString(line)
	}
	candidate := []byte(out.String())
	if bytes.Equal(candidate, raw) {
		return raw, true
	}
	var check map[string]any
	if err := toml.Unmarshal(candidate, &check); err != nil {
		return nil, false
	}
	return candidate, true
}

func isTopLevelTOMLKey(trimmed, key string) bool {
	if !strings.HasPrefix(trimmed, key) {
		return false
	}
	rest := strings.TrimSpace(trimmed[len(key):])
	return strings.HasPrefix(rest, "=")
}

// clearLocalFiles prepares a clean slate (no API overrides, no local Codex auth.json / providers)
// while preserving unrelated user preferences, comments, and MCP definitions.
func clearLocalFiles(cli CLI, files []nativeFile) []nativeFile {
	out := stripThirdPartyOverrides(cli, files)
	if cli != Codex {
		return out
	}
	for i, f := range out {
		if f.Name == "auth.json" {
			out[i].Exists = false
			out[i].Data = nil
		}
		if f.Name == "config.toml" && f.Exists && len(f.Data) > 0 {
			if stripped, ok := stripAllCodexModelProvidersPreservingTOML(f.Data); ok {
				out[i].Data = stripped
			}
		}
	}
	return out
}

func stripAllCodexModelProvidersPreservingTOML(raw []byte) ([]byte, bool) {
	var parsed map[string]any
	if err := toml.Unmarshal(raw, &parsed); err != nil {
		return nil, false
	}
	if parsed == nil {
		return raw, true
	}
	lines := strings.SplitAfter(string(raw), "\n")
	var out strings.Builder
	inSection := ""
	skipTable := false
	for _, line := range lines {
		trimmed := strings.TrimSpace(line)
		if strings.HasPrefix(trimmed, "[") {
			header := trimmed
			if idx := strings.Index(header, "#"); idx >= 0 {
				header = strings.TrimSpace(header[:idx])
			}
			inSection = header
			if strings.HasPrefix(header, "[model_providers.") || header == "[model_providers]" {
				skipTable = true
				continue
			}
			skipTable = false
		}
		if skipTable {
			continue
		}
		if inSection == "" && isTopLevelTOMLKey(trimmed, "model_provider") {
			continue
		}
		out.WriteString(line)
	}
	candidate := []byte(out.String())
	if bytes.Equal(candidate, raw) {
		return raw, true
	}
	var check map[string]any
	if err := toml.Unmarshal(candidate, &check); err != nil {
		return nil, false
	}
	return candidate, true
}
