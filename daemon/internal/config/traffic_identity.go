package config

import (
	"path/filepath"
	"regexp"
	"strings"
)

var (
	trailingVersionSuffix = regexp.MustCompile(`[_-]v?\d+(?:[._-]\d+)+.*$`)
	platformSuffix        = regexp.MustCompile(`(?i)-(?:darwin|macos|osx)(?:-(?:arm64|amd64|x86_64|universal))?$`)
)

// systemComponentPath identifies protected OS component locations, not a service role.
func systemComponentPath(path string) bool {
	for _, root := range []string{
		"/System/",
		"/usr/libexec/",
		"/usr/sbin/",
		"/sbin/",
		"/Library/Apple/",
	} {
		if strings.HasPrefix(path, root) {
			return true
		}
	}
	return false
}

// userCLIWhitelist lists macOS /usr/bin executables that are explicitly invoked by users
// or developer workflows rather than OS background daemons.
func isUserSystemCLI(path string) bool {
	if !strings.HasPrefix(path, "/usr/bin/") {
		return false
	}
	switch filepath.Base(path) {
	case "curl", "ssh", "scp", "sftp", "rsync", "git", "python3", "python", "ruby", "perl", "nc", "dig", "nslookup", "host", "whois", "ftp", "openssl", "make", "xcodebuild", "xcrun", "swift", "clang":
		return true
	}
	return false
}

// aiCLIName recognizes dedicated AI agent / CLI installation paths (including versioned
// releases under ~/.codex, ~/.local/share/claude, npm @openai/codex, @anthropic-ai/claude-code)
// and returns a stable canonical tool ID + display name.
func aiCLIName(path string) (id, name string, ok bool) {
	lower := strings.ToLower(path)
	base := strings.ToLower(filepath.Base(path))

	// Codex CLI app-server-daemon (~/.codex/packages/.../bin/codex)
	if base == "codex" && strings.Contains(lower, "/.codex/") {
		return "tool:codex", "Codex CLI", true
	}
	// Claude Code (~/.local/share/claude/versions/<ver>)
	parts := strings.Split(strings.TrimPrefix(path, "/"), "/")
	home := len(parts) > 2 && (parts[0] == "Users" && parts[1] != "" || parts[0] == "var" && parts[1] == "root")
	if home && len(parts) == 7 && parts[2] == ".local" && parts[3] == "share" && parts[4] == "claude" && parts[5] == "versions" && versionComponent.MatchString(parts[6]) {
		return "tool:claude", "Claude Code", true
	}
	for _, pkg := range []struct{ suffix, executable, id, name string }{
		{"/node_modules/@openai/codex/", "codex", "tool:codex", "Codex CLI"},
		{"/node_modules/@anthropic-ai/claude-code/", "claude", "tool:claude", "Claude Code"},
	} {
		if at := strings.Index(path, pkg.suffix); at >= 0 {
			relative := path[at+len(pkg.suffix):]
			if pkg.name == "Codex CLI" {
				relative = strings.TrimPrefix(relative, "node_modules/@openai/codex-darwin-arm64/")
			}
			if filepath.Base(relative) == pkg.executable && strings.HasPrefix(relative, "vendor/") && !strings.Contains(relative, "/../") {
				return pkg.id, pkg.name, true
			}
		}
	}
	// Gemini CLI
	if base == "gemini" && (strings.Contains(lower, "/.gemini/") || strings.Contains(lower, "/@google/gemini-cli")) {
		return "tool:gemini", "Gemini CLI", true
	}
	return "", "", false
}

// hostAppFromSupportPath attributes helper/plugin binaries inside
// ~/Library/Application Support/<App>/ back to their well-known host desktop app.
func hostAppFromSupportPath(path string) (id, name string, ok bool) {
	const marker = "/Library/Application Support/"
	idx := strings.Index(path, marker)
	if idx < 0 {
		return "", "", false
	}
	rest := path[idx+len(marker):]
	slash := strings.IndexByte(rest, '/')
	if slash <= 0 {
		return "", "", false
	}
	folder := rest[:slash]
	switch folder {
	case "Code":
		return "com.microsoft.VSCode", "Visual Studio Code", true
	case "Code - Insiders":
		return "com.microsoft.VSCodeInsiders", "Visual Studio Code - Insiders", true
	case "Cursor":
		return "com.todesktop.230313mzl4w4u92", "Cursor", true
	case "Antigravity":
		return "com.google.antigravity", "Antigravity", true
	case "v2rayN":
		return "app:v2rayN", "v2rayN", true
	}
	return "", "", false
}

// CanonicalToolIdentity normalizes versioned binary paths (e.g. Cellar/go/1.27.3/bin/go,
// nvm/versions/node/v24.18.1/bin/node, gk_3_1_80, workerd-darwin-arm64/bin/workerd) into a
// single stable `tool:<name>` identifier and clean display name.
func CanonicalToolIdentity(path string) (id, name, label string) {
	if aiID, aiName, ok := aiCLIName(path); ok {
		return aiID, aiName, "AI 工具"
	}
	base := ExecutableDisplayName(path)
	clean := platformSuffix.ReplaceAllString(base, "")
	clean = trailingVersionSuffix.ReplaceAllString(clean, "")
	clean = strings.TrimSpace(clean)
	if clean == "" {
		clean = base
	}
	lower := strings.ToLower(clean)
	label = "命令行工具"
	if !strings.Contains(path, "/bin/") && !strings.Contains(path, "/sbin/") &&
		!strings.HasPrefix(path, "/opt/homebrew/") && !strings.HasPrefix(path, "/usr/local/") &&
		!strings.HasPrefix(path, "/usr/bin/") {
		label = "独立程序"
	}
	return "tool:" + lower, clean, label
}

// TrafficTarget identifies the observed target without inferring a domain from an IP.
// Reserved non-domain keys keep IP-only and wholly missing targets separate.
func TrafficTarget(f FlowFact) (id, name string) {
	if domain := MainDomain(f.Domain); domain != "" {
		return domain, domain
	}
	if f.IP != "" {
		return "target:ip-only", "仅记录 IP（域名未识别）"
	}
	return "target:unknown", "目标未采集"
}

// productCLIName is kept for compatibility with existing tests; delegates to aiCLIName + gh.
func productCLIName(path string) (string, bool) {
	if _, name, ok := aiCLIName(path); ok {
		return name, true
	}
	parts := strings.Split(strings.TrimPrefix(path, "/opt/homebrew/Cellar/gh/"), "/")
	if strings.HasPrefix(path, "/opt/homebrew/Cellar/gh/") && len(parts) == 3 && versionComponent.MatchString(parts[0]) && parts[1] == "bin" && parts[2] == "gh" {
		return "gh", true
	}
	return "", false
}
