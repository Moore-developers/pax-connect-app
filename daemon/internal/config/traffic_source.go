package config

import (
	"path/filepath"
	"strings"
)

// TrafficSource is a read projection of saved identity evidence. It does not
// inspect today's filesystem, infer a parent process, or rewrite historical facts.
type TrafficSource struct{ Kind, ID, Name, Label, Evidence string }

// ClassifyTrafficSource is the single 5-level deterministic classifier shared by
// all traffic and log views:
//
//	L1: Non-system .app bundle (including embedded helpers)      -> app
//	L2: Plugin/helper under ~/Library/Application Support/<App>/ -> app (host attribution)
//	L3: AI agent / developer CLI / user binary (version-normed)  -> tool (grouped under application tab)
//	L4: macOS OS component / system service                      -> system
//	L5: Unattributed connection                                  -> unknown
func ClassifyTrafficSource(f FlowFact) TrafficSource {
	if IsDNSControl(f) {
		return TrafficSource{"dns", "dns", "域名解析", "DNS 查询", "已记录的 DNS 查询类型"}
	}
	path := f.Process
	if path == "" && strings.HasPrefix(f.ApplicationID, "process:") {
		path = strings.TrimPrefix(f.ApplicationID, "process:")
	}
	valid := filepath.IsAbs(path) && filepath.Clean(path) == path

	// L4 fast-path: known macOS system service roles take precedence over bundle heuristics.
	if valid {
		if name, ok := systemServiceRole(path); ok {
			return TrafficSource{"system", "process:" + path, name, filepath.Base(path), "系统服务角色及已记录路径：" + path}
		}
	}

	// L1: Outermost non-system .app bundle.
	if valid && !systemComponentPath(path) {
		for p := filepath.Dir(path); p != "/" && p != "."; p = filepath.Dir(p) {
			if strings.HasSuffix(p, ".app") {
				owner := p
				for parent := filepath.Dir(p); parent != "/" && parent != "."; parent = filepath.Dir(parent) {
					if strings.HasSuffix(parent, ".app") {
						owner = parent
					}
				}
				id, name := f.ApplicationID, f.Application
				if id == "" || strings.HasPrefix(id, "process:") {
					id = "bundle:" + owner
					name = strings.TrimSuffix(filepath.Base(owner), ".app")
				}
				if name == "" {
					name = strings.TrimSuffix(filepath.Base(owner), ".app")
				}
				return TrafficSource{"app", id, name, "应用", "已记录的软件归属：" + owner}
			}
		}
	}

	// L1b: Collector-saved non-system desktop application bundle identifier.
	if f.ApplicationID != "" && f.ApplicationID != "unknown" &&
		!systemComponentID(f.ApplicationID) &&
		!strings.HasPrefix(f.ApplicationID, "process:") &&
		!strings.HasPrefix(f.ApplicationID, "tool:") &&
		!systemComponentPath(path) {
		name := f.Application
		if name == "" {
			name = f.ApplicationID
		}
		return TrafficSource{"app", f.ApplicationID, name, "应用", "已保存的应用身份：" + f.ApplicationID}
	}

	// L2: Host application attribution for plugins/helpers under ~/Library/Application Support/<App>/.
	if valid && !systemComponentPath(path) {
		if hostID, hostName, ok := hostAppFromSupportPath(path); ok {
			return TrafficSource{"app", hostID, hostName, "应用插件", "已归并到宿主应用：" + path}
		}
	}

	// L3: Product CLIs (Codex CLI / Claude Code / Gemini CLI / gh) and developer tools (version-normalized).
	if valid && (!systemComponentPath(path) || isUserSystemCLI(path)) {
		if name, ok := productCLIName(path); ok {
			toolID, _, _ := CanonicalToolIdentity(path)
			return TrafficSource{"app", toolID, name, "CLI", "已记录的产品 CLI 安装路径：" + path}
		}
		toolID, toolName, label := CanonicalToolIdentity(path)
		return TrafficSource{"tool", toolID, toolName, label, "已记录的工具路径：" + path}
	}

	// L4 fallback: remaining protected macOS system component paths.
	if valid && systemComponentPath(path) {
		return TrafficSource{"system", "process:" + path, ExecutableDisplayName(path), "系统组件", "已记录的系统路径：" + path}
	}

	// L5: Unattributed.
	return TrafficSource{"unknown", "unknown", "未识别来源", "归属证据不足", "已保存记录不足以确认软件或系统服务身份"}
}

// Path and a known service role must agree. A directory, uid, Apple identifier,
// or lack of windows alone cannot establish that role. Unknown roles stay unknown.
func systemServiceRole(path string) (string, bool) {
	if !systemComponentPath(path) {
		return "", false
	}
	switch filepath.Base(path) {
	case "AuthenticationServicesAgent":
		return "系统认证服务", true
	case "trustd":
		return "信任与证书", true
	case "apsd":
		return "系统推送", true
	case "mDNSResponder":
		return "域名与网络发现", true
	case "configd", "networkd":
		return "系统网络配置", true
	case "nsurlsessiond":
		return "系统后台传输", true
	case "neagent", "nesessionmanager":
		return "系统网络扩展", true
	case "securityd":
		return "系统安全服务", true
	case "softwareupdated":
		return "系统软件更新", true
	case "locationd":
		return "系统定位服务", true
	case "SystemUIServer", "ControlCenter":
		return "系统界面服务", true
	case "cloudd":
		return "iCloud 同步服务", true
	}
	return "", false
}

// Without a process path, a known OS component ID is still not proof of a user app.
// Keep it unknown rather than guessing a service or counting it as software traffic.
func systemComponentID(id string) bool {
	switch strings.ToLower(id) {
	case "com.apple.authenticationservicescore.authenticationservicesagent",
		"com.apple.trustd", "com.apple.apsd", "com.apple.mdnsresponder",
		"com.apple.systemuiserver", "com.apple.controlcenter", "com.apple.nsurlsessiond",
		"com.apple.neagent", "com.apple.nesessionmanager", "com.apple.softwareupdated",
		"com.apple.locationd", "com.apple.cloudd":
		return true
	}
	return false
}
