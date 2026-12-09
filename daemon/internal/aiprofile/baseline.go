package aiprofile

import (
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
)

// baselineSnapshot freezes a CLI's pre-Pax local state (including official OAuth tokens)
// before Pax ever overwrites it, guaranteeing lossless recovery on Restore.
type baselineSnapshot struct {
	Schema             int             `json:"schema"`
	CLI                CLI             `json:"cli"`
	HasOfficialLogin   bool            `json:"has_official_login"`
	Files              []nativeFile    `json:"files"`
	ClaudeKeychain     string          `json:"claude_keychain,omitempty"`
	ClaudeOAuthAccount json.RawMessage `json:"claude_oauth_account,omitempty"`
}

func (m *Manager) baselinePath(cli CLI) string {
	return filepath.Join(m.dir, "baselines", string(cli)+".json")
}

// ensureBaseline captures the unmanaged local CLI state once before Pax modifies it.
// An existing baseline is never overwritten so the user's original pre-Pax login survives.
func (m *Manager) ensureBaseline(cli CLI, current []nativeFile) error {
	if cli != Claude && cli != Codex {
		return nil
	}
	path := m.baselinePath(cli)
	if _, err := os.Lstat(path); err == nil {
		return nil
	} else if !errors.Is(err, os.ErrNotExist) {
		return StoreInvalid
	}
	snap, hasOfficial, err := m.captureOfficialState(cli, current)
	if err != nil {
		// Do not block API switching if Keychain is unavailable during baseline capture;
		// Claude API switching only edits settings.json and leaves Keychain untouched.
		if cli == Claude && errors.Is(err, KeychainDenied) {
			snap = officialSnapshot{Schema: 2, CLI: cli, Files: current}
			hasOfficial = false
		} else {
			return err
		}
	}
	base := baselineSnapshot{
		Schema:             1,
		CLI:                cli,
		HasOfficialLogin:   hasOfficial,
		Files:              current,
		ClaudeKeychain:     snap.ClaudeKeychain,
		ClaudeOAuthAccount: snap.ClaudeOAuthAccount,
	}
	if hasOfficial {
		base.Files = snap.Files
	}
	return writePrivateJSONAtomic(path, base)
}

func (m *Manager) loadBaseline(cli CLI) (baselineSnapshot, bool, error) {
	b, err := os.ReadFile(m.baselinePath(cli))
	if errors.Is(err, os.ErrNotExist) {
		return baselineSnapshot{}, false, nil
	}
	if err != nil {
		return baselineSnapshot{}, false, err
	}
	var base baselineSnapshot
	if err := json.Unmarshal(b, &base); err != nil {
		return baselineSnapshot{}, false, err
	}
	return base, true, nil
}

func writePrivateJSONAtomic(path string, value any) error {
	b, err := json.MarshalIndent(value, "", "  ")
	if err != nil {
		return err
	}
	dir := filepath.Dir(path)
	if err := os.MkdirAll(dir, 0700); err != nil {
		return StoreInvalid
	}
	tmp, err := os.CreateTemp(dir, ".pax-snap-")
	if err != nil {
		return StoreInvalid
	}
	tmpName := tmp.Name()
	defer func() { _ = os.Remove(tmpName) }()
	if err := tmp.Chmod(0600); err != nil {
		_ = tmp.Close()
		return StoreInvalid
	}
	if _, err := tmp.Write(b); err != nil {
		_ = tmp.Close()
		return StoreInvalid
	}
	if err := tmp.Sync(); err != nil {
		_ = tmp.Close()
		return Uncertain
	}
	if err := tmp.Close(); err != nil {
		return StoreInvalid
	}
	return os.Rename(tmpName, path)
}
