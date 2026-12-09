package aiprofile

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"net/http"
	"net/url"
	"os/exec"
	"path/filepath"
	"strings"
	"time"

	"github.com/pelletier/go-toml/v2"
)

// ValidateResult reports the health of a Profile or local baseline without returning secrets.
type ValidateResult struct {
	State     string `json:"state"`  // "valid" | "warning" | "invalid" | "expired"
	Reason    string `json:"reason"` // machine code: ok, missing_key, invalid_url, protocol_mismatch, invalid_key, endpoint_mismatch, unreachable, official_login_missing, token_expired
	Detail    string `json:"detail"` // concise human-readable diagnostic (secret-free)
	LatencyMS int64  `json:"latency_ms"`
}

// Validate checks a saved Profile (when profileID != "") or the current local/baseline CLI config.
func (m *Manager) Validate(ctx context.Context, cli CLI, profileID string) (ValidateResult, error) {
	if cli != Codex && cli != Claude {
		return ValidateResult{}, Unsupported
	}
	if ctx.Err() != nil {
		return ValidateResult{}, ctx.Err()
	}

	m.mu.Lock()
	var targetProfile *savedProfile
	var files []nativeFile
	var snap officialSnapshot
	var hasSnap bool
	var err error
	if profileID != "" {
		p, ok := m.profiles[profileID]
		if !ok {
			m.mu.Unlock()
			return ValidateResult{}, Conflict
		}
		cp := p
		targetProfile = &cp
		if p.Kind == "native" {
			snap, hasSnap, err = m.loadOfficialSnapshot(p.ID)
		}
	} else {
		files, err = m.native(cli)
	}
	client := m.modelClient
	home := m.home
	targetDir := m.targetDir(cli)
	m.mu.Unlock()

	if err != nil {
		return ValidateResult{State: "invalid", Reason: err.Error(), Detail: err.Error()}, nil
	}

	// Case 1: Validate a saved Profile.
	if targetProfile != nil {
		if targetProfile.Kind == "native" {
			if targetProfile.NativeCLI != "" && targetProfile.NativeCLI != cli {
				return ValidateResult{
					State:  "invalid",
					Reason: "protocol_mismatch",
					Detail: "Official profile belongs to " + string(targetProfile.NativeCLI),
				}, nil
			}
			if !hasSnap {
				return ValidateResult{
					State:  "invalid",
					Reason: "official_login_missing",
					Detail: "No saved official login snapshot found",
				}, nil
			}
			return validateOfficialSnapshot(cli, snap), nil
		}
		return validateThirdPartyAPI(ctx, client, cli, targetProfile.BaseURL, targetProfile.Key), nil
	}

	// Case 2: Validate current local/baseline CLI configuration.
	_, v, transformErr := transform(cli, files, "", "")
	if transformErr == nil {
		res := validateThirdPartyAPI(ctx, client, cli, v.url, v.key)
		return res, nil
	}

	// Check local official login state.
	m.mu.Lock()
	localSnap, hasLocal, capErr := m.captureOfficialState(cli, files)
	m.mu.Unlock()
	if capErr != nil {
		return ValidateResult{State: "invalid", Reason: capErr.Error(), Detail: capErr.Error()}, nil
	}
	if hasLocal {
		res := validateOfficialSnapshot(cli, localSnap)
		if cli == Codex && res.State == "valid" {
			if statusRes, ok := probeLocalCodexCLIStatus(ctx, home, targetDir); ok {
				return statusRes, nil
			}
		}
		return res, nil
	}
	return ValidateResult{
		State:  "warning",
		Reason: "official_login_missing",
		Detail: "No local official login or API config found",
	}, nil
}

// evaluateLocalValidation performs fast, zero-network validation during Query/inspect.
func (m *Manager) evaluateLocalValidation(cli CLI, files []nativeFile, b Binding, v nativeValue, transformErr error) (string, string) {
	if b.State == "invalid" || b.State == "recovery_required" {
		return "invalid", b.Reason
	}
	if b.State == "missing" {
		return "", ""
	}
	if b.State == "account" || b.ServiceSource == "official_account" {
		snap, hasLogin, err := m.captureOfficialState(cli, files)
		if err != nil {
			return "invalid", err.Error()
		}
		if !hasLogin {
			return "warning", "official_login_missing"
		}
		res := validateOfficialSnapshot(cli, snap)
		return res.State, res.Detail
	}
	if transformErr == nil {
		if !validEndpoint(v.url) {
			return "invalid", "invalid_url"
		}
		if strings.TrimSpace(v.key) == "" {
			return "invalid", "missing_key"
		}
		if msg := checkProtocolHint(cli, v.url); msg != "" {
			return "warning", msg
		}
		return "valid", ""
	}
	return "", ""
}

func validateThirdPartyAPI(ctx context.Context, client *http.Client, cli CLI, baseURL, apiKey string) ValidateResult {
	if !validEndpoint(baseURL) {
		return ValidateResult{State: "invalid", Reason: "invalid_url", Detail: "Invalid API Base URL"}
	}
	if strings.TrimSpace(apiKey) == "" {
		return ValidateResult{State: "invalid", Reason: "missing_key", Detail: "API Key is missing"}
	}
	protoWarn := checkProtocolHint(cli, baseURL)

	hc := client
	if hc == nil {
		hc = &http.Client{Timeout: 5 * time.Second}
	}
	probeCtx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()

	probeURL := strings.TrimRight(baseURL, "/") + "/models"
	if cli == Claude && !strings.HasSuffix(strings.TrimRight(baseURL, "/"), "/v1") {
		probeURL = strings.TrimRight(baseURL, "/") + "/v1/models"
	}
	req, err := http.NewRequestWithContext(probeCtx, http.MethodGet, probeURL, nil)
	if err != nil {
		return ValidateResult{State: "invalid", Reason: "invalid_url", Detail: err.Error()}
	}
	if cli == Claude {
		req.Header.Set("x-api-key", apiKey)
		req.Header.Set("Authorization", "Bearer "+apiKey)
		req.Header.Set("anthropic-version", "2023-06-01")
	} else {
		req.Header.Set("Authorization", "Bearer "+apiKey)
	}

	start := time.Now()
	resp, err := hc.Do(req)
	latency := time.Since(start).Milliseconds()
	if err != nil {
		return ValidateResult{
			State:     "warning",
			Reason:    "unreachable",
			Detail:    "Endpoint unreachable or timed out",
			LatencyMS: latency,
		}
	}
	defer func() { _ = resp.Body.Close() }()

	switch {
	case resp.StatusCode >= 200 && resp.StatusCode < 300:
		if protoWarn != "" {
			return ValidateResult{State: "warning", Reason: "protocol_mismatch", Detail: protoWarn, LatencyMS: latency}
		}
		return ValidateResult{State: "valid", Reason: "ok", Detail: "OK", LatencyMS: latency}
	case resp.StatusCode == http.StatusUnauthorized || resp.StatusCode == http.StatusForbidden:
		return ValidateResult{State: "invalid", Reason: "invalid_key", Detail: "API Key rejected (HTTP " + http.StatusText(resp.StatusCode) + ")", LatencyMS: latency}
	case resp.StatusCode == http.StatusNotFound || resp.StatusCode == http.StatusMethodNotAllowed:
		return ValidateResult{State: "warning", Reason: "endpoint_mismatch", Detail: "Models endpoint returned HTTP " + http.StatusText(resp.StatusCode), LatencyMS: latency}
	default:
		return ValidateResult{State: "warning", Reason: "unreachable", Detail: "Upstream returned HTTP " + http.StatusText(resp.StatusCode), LatencyMS: latency}
	}
}

func checkProtocolHint(cli CLI, baseURL string) string {
	u, err := url.Parse(baseURL)
	if err != nil {
		return ""
	}
	p := strings.ToLower(u.Path)
	host := strings.ToLower(u.Hostname())
	switch cli {
	case Claude:
		if (strings.Contains(p, "/codex") || strings.Contains(p, "/openai") || host == "api.openai.com") && !strings.Contains(p, "anthropic") && !strings.Contains(p, "claude") {
			return "Endpoint looks OpenAI/Codex-specific"
		}
		if strings.HasSuffix(strings.TrimRight(p, "/"), "/v1") {
			return "Claude Code appends /v1/messages automatically; trailing /v1 may fail"
		}
	case Codex:
		if (strings.Contains(p, "/anthropic") || strings.Contains(p, "/claude") || host == "api.anthropic.com") && !strings.Contains(p, "codex") && !strings.Contains(p, "openai") {
			return "Endpoint looks Anthropic/Claude-specific"
		}
	}
	return ""
}

func validateOfficialSnapshot(cli CLI, snap officialSnapshot) ValidateResult {
	switch cli {
	case Claude:
		if strings.TrimSpace(snap.ClaudeKeychain) == "" {
			if len(snap.ClaudeOAuthAccount) > 0 {
				return ValidateResult{State: "warning", Reason: "official_login_missing", Detail: "Account metadata present, Keychain token missing"}
			}
			return ValidateResult{State: "invalid", Reason: "official_login_missing", Detail: "No Claude official credentials"}
		}
		var doc map[string]any
		if json.Unmarshal([]byte(snap.ClaudeKeychain), &doc) == nil {
			oauth := object(doc["claudeAiOauth"])
			if text(oauth["accessToken"]) == "" && text(oauth["refreshToken"]) == "" {
				return ValidateResult{State: "invalid", Reason: "official_login_missing", Detail: "Claude OAuth payload has no tokens"}
			}
			if expMs, ok := oauth["expiresAt"].(float64); ok && expMs > 0 {
				if time.Now().UnixMilli() > int64(expMs) && text(oauth["refreshToken"]) == "" {
					return ValidateResult{State: "expired", Reason: "token_expired", Detail: "Claude OAuth token expired"}
				}
			}
		}
		return ValidateResult{State: "valid", Reason: "ok", Detail: "Claude official credentials valid"}
	case Codex:
		raw := fileData(snap.Files, "auth.json")
		if len(raw) == 0 {
			return ValidateResult{State: "invalid", Reason: "official_login_missing", Detail: "Missing auth.json"}
		}
		auth, err := jsonObject(raw)
		if err != nil {
			return ValidateResult{State: "invalid", Reason: "ai_profile_invalid", Detail: "Invalid auth.json"}
		}
		tokens := object(auth["tokens"])
		access := text(tokens["access_token"])
		refresh := text(tokens["refresh_token"])
		if access == "" && refresh == "" {
			return ValidateResult{State: "invalid", Reason: "official_login_missing", Detail: "No ChatGPT OAuth tokens in auth.json"}
		}
		if jwtExpired(access) && refresh == "" {
			return ValidateResult{State: "expired", Reason: "token_expired", Detail: "Codex OAuth access token expired"}
		}
		return ValidateResult{State: "valid", Reason: "ok", Detail: "Codex official credentials valid"}
	}
	return ValidateResult{State: "warning", Reason: "unsupported", Detail: "Unsupported CLI"}
}

func jwtExpired(token string) bool {
	parts := strings.Split(token, ".")
	if len(parts) != 3 {
		return false
	}
	payload, err := base64.RawURLEncoding.DecodeString(parts[1])
	if err != nil {
		return false
	}
	var claims map[string]any
	if json.Unmarshal(payload, &claims) != nil {
		return false
	}
	if exp, ok := claims["exp"].(float64); ok && exp > 0 {
		return time.Now().Unix() > int64(exp)
	}
	return false
}

func probeLocalCodexCLIStatus(ctx context.Context, home, targetDir string) (ValidateResult, bool) {
	bin, err := exec.LookPath("codex")
	if err != nil {
		return ValidateResult{}, false
	}
	probeCtx, cancel := context.WithTimeout(ctx, 2*time.Second)
	defer cancel()
	cmd := exec.CommandContext(probeCtx, bin, "login", "status")
	cmd.Env = append(cmd.Environ(), "CODEX_HOME="+targetDir, "HOME="+home)
	start := time.Now()
	out, runErr := cmd.CombinedOutput()
	latency := time.Since(start).Milliseconds()
	txt := strings.TrimSpace(string(out))
	if runErr == nil {
		return ValidateResult{State: "valid", Reason: "ok", Detail: txt, LatencyMS: latency}, true
	}
	if strings.Contains(strings.ToLower(txt), "not logged in") {
		return ValidateResult{State: "invalid", Reason: "official_login_missing", Detail: txt, LatencyMS: latency}, true
	}
	return ValidateResult{}, false
}

// computeExternalDiff produces sanitized field-level diffs when local CLI files diverge from
// the last Profile written by Pax. Never includes raw API keys or tokens.
func computeExternalDiff(cli CLI, expected savedProfile, current []nativeFile, curVal nativeValue, curErr error) []string {
	var diffs []string
	if expected.Kind == "native" {
		if curErr == nil && curVal.url != "" {
			diffs = append(diffs, "Auth Mode: Official Account -> Third-Party API")
			diffs = append(diffs, "Base URL: (official) -> "+curVal.url)
		} else {
			diffs = append(diffs, "Official login files modified externally")
		}
		return diffs
	}
	// Expected a third-party API profile.
	if curErr != nil {
		diffs = append(diffs, "Auth Mode: Third-Party API -> Official / Unconfigured")
		return diffs
	}
	if curVal.url != expected.BaseURL {
		diffs = append(diffs, "Base URL: "+expected.BaseURL+" -> "+curVal.url)
	}
	if curVal.key != expected.Key {
		diffs = append(diffs, "API Key: modified externally")
	}
	if cli == Codex {
		var cfg map[string]any
		if toml.Unmarshal(fileData(current, "config.toml"), &cfg) == nil {
			if prov := text(cfg["model_provider"]); prov != "" && prov != "pax" {
				diffs = append(diffs, "model_provider: pax -> "+prov)
			}
		}
	}
	if len(diffs) == 0 {
		diffs = append(diffs, filepath.Base(cliTargetFileName(cli))+" modified externally")
	}
	return diffs
}

func cliTargetFileName(cli CLI) string {
	if cli == Codex {
		return "config.toml"
	}
	return "settings.json"
}
