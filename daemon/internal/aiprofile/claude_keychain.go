package aiprofile

import (
	"bytes"
	"context"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"os/user"
	"path/filepath"
	"runtime"
	"strings"
	"time"
)

const (
	claudeKeychainService = "Claude Code-credentials"

	OfficialLoginMissing Failure = "ai_official_login_missing"
	KeychainDenied       Failure = "ai_keychain_denied"
)

// claudeKeychain abstracts macOS Keychain access for Claude Code OAuth credentials
// so tests remain hermetically isolated from the host login keychain.
type claudeKeychain interface {
	Read() (secret string, found bool, err error)
	Write(secret string) error
	Delete() error
}

type macOSClaudeKeychain struct{}

func (macOSClaudeKeychain) Read() (string, bool, error) {
	if runtime.GOOS != "darwin" {
		return "", false, nil
	}
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, "/usr/bin/security", "find-generic-password", "-s", claudeKeychainService, "-w")
	var stdout, stderr bytes.Buffer
	cmd.Stdout = &stdout
	cmd.Stderr = &stderr
	err := cmd.Run()
	if err != nil {
		var exitErr *exec.ExitError
		if errors.As(err, &exitErr) {
			switch exitErr.ExitCode() {
			case 44: // errSecItemNotFound
				return "", false, nil
			case 36, 51, 128: // auth failed / user cancelled / interaction not allowed
				return "", false, KeychainDenied
			}
		}
		if strings.Contains(strings.ToLower(stderr.String()), "could not be found") {
			return "", false, nil
		}
		return "", false, KeychainDenied
	}
	secret := strings.TrimSpace(stdout.String())
	if secret == "" {
		return "", false, nil
	}
	return secret, true, nil
}

func (macOSClaudeKeychain) Write(secret string) error {
	if runtime.GOOS != "darwin" || strings.TrimSpace(secret) == "" {
		return nil
	}
	account := "claude"
	if u, err := user.Current(); err == nil && u.Username != "" {
		account = u.Username
	}
	// Pass the secret over stdin via `security -i` using -X hex so it never appears in process argv.
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, "/usr/bin/security", "-i")
	hexPayload := hex.EncodeToString([]byte(secret))
	script := fmt.Sprintf("add-generic-password -U -a %q -s %q -X %s\n", account, claudeKeychainService, hexPayload)
	cmd.Stdin = strings.NewReader(script)
	var stderr bytes.Buffer
	cmd.Stderr = &stderr
	if err := cmd.Run(); err != nil {
		return KeychainDenied
	}
	return nil
}

func (macOSClaudeKeychain) Delete() error {
	if runtime.GOOS != "darwin" {
		return nil
	}
	// Loop up to 8 times in case duplicate keychain items exist for the same service.
	for range 8 {
		ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
		cmd := exec.CommandContext(ctx, "/usr/bin/security", "delete-generic-password", "-s", claudeKeychainService)
		var stderr bytes.Buffer
		cmd.Stderr = &stderr
		err := cmd.Run()
		cancel()
		if err == nil {
			continue
		}
		var exitErr *exec.ExitError
		if errors.As(err, &exitErr) {
			switch exitErr.ExitCode() {
			case 44: // errSecItemNotFound
				return nil
			case 36, 51, 128:
				return KeychainDenied
			}
		}
		if strings.Contains(strings.ToLower(stderr.String()), "could not be found") {
			return nil
		}
		return KeychainDenied
	}
	return nil
}

func (m *Manager) claudeKeychainStore() claudeKeychain {
	if m.keychain != nil {
		return m.keychain
	}
	// Only touch the real macOS Keychain when operating on the user's real home (~/.claude),
	// never during isolated directory tests unless a fake keychain is injected.
	if m.directories[Claude] != "" || strings.HasPrefix(m.home, os.TempDir()) || strings.HasPrefix(m.home, "/private/var/folders/") {
		return nil
	}
	return macOSClaudeKeychain{}
}

func (m *Manager) claudeJSONPath() string {
	if m.directories[Claude] != "" {
		return filepath.Join(m.targetDir(Claude), ".claude.json")
	}
	return filepath.Join(m.home, ".claude.json")
}

func (m *Manager) readClaudeOAuthAccount() (json.RawMessage, error) {
	b, err := os.ReadFile(m.claudeJSONPath())
	if errors.Is(err, os.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, Unsafe
	}
	cfg, err := jsonObject(b)
	if err != nil {
		return nil, Invalid
	}
	rawAccount, ok := cfg["oauthAccount"]
	if !ok || rawAccount == nil {
		return nil, nil
	}
	encoded, err := json.Marshal(rawAccount)
	if err != nil {
		return nil, Invalid
	}
	return json.RawMessage(encoded), nil
}

func (m *Manager) writeClaudeOAuthAccount(account json.RawMessage) error {
	if len(bytes.TrimSpace(account)) == 0 {
		return nil
	}
	path := m.claudeJSONPath()
	raw, err := os.ReadFile(path)
	if errors.Is(err, os.ErrNotExist) {
		raw = []byte("{}\n")
	} else if err != nil {
		return Unsafe
	}
	if len(bytes.TrimSpace(raw)) == 0 {
		raw = []byte("{}\n")
	}
	next, err := insertJSONProperty(raw, "oauthAccount", account)
	if err != nil {
		return err
	}
	dir := filepath.Dir(path)
	if err := os.MkdirAll(dir, 0700); err != nil {
		return Unsafe
	}
	tmp, err := os.CreateTemp(dir, ".pax-claude-json-")
	if err != nil {
		return Unsafe
	}
	tmpName := tmp.Name()
	defer func() { _ = os.Remove(tmpName) }()
	if err := tmp.Chmod(0600); err != nil {
		_ = tmp.Close()
		return Unsafe
	}
	if _, err := tmp.Write(next); err != nil {
		_ = tmp.Close()
		return Unsafe
	}
	if err := tmp.Sync(); err != nil {
		_ = tmp.Close()
		return Uncertain
	}
	if err := tmp.Close(); err != nil {
		return Unsafe
	}
	return os.Rename(tmpName, path)
}

func codexHasOfficialOAuth(files []nativeFile) bool {
	raw := fileData(files, "auth.json")
	if len(bytes.TrimSpace(raw)) == 0 {
		return false
	}
	auth, err := jsonObject(raw)
	if err != nil {
		return false
	}
	tokens := object(auth["tokens"])
	return text(tokens["access_token"]) != "" || text(tokens["refresh_token"]) != ""
}

func codexAccountFingerprint(files []nativeFile) string {
	raw := fileData(files, "auth.json")
	if len(bytes.TrimSpace(raw)) == 0 {
		return ""
	}
	auth, err := jsonObject(raw)
	if err != nil {
		return ""
	}
	tokens := object(auth["tokens"])
	if id := text(tokens["account_id"]); id != "" {
		return "codex:" + id
	}
	return ""
}

func claudeAccountFingerprint(raw json.RawMessage) string {
	if len(bytes.TrimSpace(raw)) == 0 {
		return ""
	}
	obj, err := jsonObject(raw)
	if err != nil {
		return ""
	}
	if id := text(obj["accountUuid"]); id != "" {
		return "claude:" + id
	}
	if email := text(obj["emailAddress"]); email != "" {
		return "claude:" + strings.ToLower(strings.TrimSpace(email))
	}
	return ""
}

func (m *Manager) captureOfficialState(cli CLI, current []nativeFile) (officialSnapshot, bool, error) {
	clean := stripThirdPartyOverrides(cli, current)
	snap := officialSnapshot{Schema: 2, CLI: cli, Files: clean}
	switch cli {
	case Codex:
		snap.AccountFingerprint = codexAccountFingerprint(current)
		return snap, codexHasOfficialOAuth(current), nil
	case Claude:
		hasLogin := false
		if kc := m.claudeKeychainStore(); kc != nil {
			secret, found, err := kc.Read()
			if err != nil {
				return officialSnapshot{}, false, err
			}
			if found && secret != "" {
				snap.ClaudeKeychain = secret
				hasLogin = true
			}
		}
		if acc, err := m.readClaudeOAuthAccount(); err == nil && len(acc) > 0 {
			snap.ClaudeOAuthAccount = acc
			snap.AccountFingerprint = claudeAccountFingerprint(acc)
			hasLogin = true
		}
		if cred, err := m.accountMarker(filepath.Join(m.targetDir(Claude), ".credentials.json"), "claudeAiOauth"); err == nil && cred {
			hasLogin = true
		}
		return snap, hasLogin, nil
	default:
		return snap, false, nil
	}
}

func (m *Manager) restoreClaudeCredentials(snap officialSnapshot) error {
	if snap.ClaudeKeychain != "" {
		if kc := m.claudeKeychainStore(); kc != nil {
			if err := kc.Write(snap.ClaudeKeychain); err != nil {
				return err
			}
		}
	}
	if len(snap.ClaudeOAuthAccount) > 0 {
		if err := m.writeClaudeOAuthAccount(snap.ClaudeOAuthAccount); err != nil {
			return err
		}
	}
	return nil
}

func (m *Manager) deleteClaudeOAuthAccount() error {
	path := m.claudeJSONPath()
	raw, err := os.ReadFile(path)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return Unsafe
	}
	cfg, err := jsonObject(raw)
	if err != nil {
		return Invalid
	}
	if _, exists := cfg["oauthAccount"]; !exists {
		return nil
	}
	delete(cfg, "oauthAccount")
	b, err := json.MarshalIndent(cfg, "", "  ")
	if err != nil {
		return Invalid
	}
	b = append(b, '\n')
	dir := filepath.Dir(path)
	tmp, err := os.CreateTemp(dir, ".pax-claude-json-")
	if err != nil {
		return Unsafe
	}
	tmpName := tmp.Name()
	defer func() { _ = os.Remove(tmpName) }()
	if err := tmp.Chmod(0600); err != nil {
		_ = tmp.Close()
		return Unsafe
	}
	if _, err := tmp.Write(b); err != nil {
		_ = tmp.Close()
		return Unsafe
	}
	if err := tmp.Sync(); err != nil {
		_ = tmp.Close()
		return Uncertain
	}
	if err := tmp.Close(); err != nil {
		return Unsafe
	}
	return os.Rename(tmpName, path)
}

func (m *Manager) clearClaudeLocalCredentials() error {
	if kc := m.claudeKeychainStore(); kc != nil {
		if err := kc.Delete(); err != nil {
			return err
		}
	}
	credPath := filepath.Join(m.targetDir(Claude), ".credentials.json")
	if err := os.Remove(credPath); err != nil && !errors.Is(err, os.ErrNotExist) {
		return Unsafe
	}
	return m.deleteClaudeOAuthAccount()
}
