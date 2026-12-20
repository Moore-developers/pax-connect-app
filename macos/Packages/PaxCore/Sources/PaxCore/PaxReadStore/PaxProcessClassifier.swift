import Foundation

/// Swift mirror of Go `daemon/internal/config/traffic_source.go` + `traffic_identity.go`.
/// Keeps direct SQLite WAL reads (`PaxTrafficReadStore` / `PaxLogsReadStore`) 100% aligned
/// with Go daemon classification, host-app attribution, and version normalization.
public enum PaxProcessClassifier {
  public enum Category: String, Sendable, Equatable {
    case application
    case system
    case unknown
  }

  public enum Kind: String, Sendable, Equatable {
    case app
    case tool
    case system
    case unknown
  }

  public struct Result: Sendable, Equatable {
    public let category: Category
    public let kind: Kind
    public let id: String
    public let name: String
    public let isCLI: Bool

    public init(category: Category, kind: Kind, id: String, name: String, isCLI: Bool) {
      self.category = category
      self.kind = kind
      self.id = id
      self.name = name
      self.isCLI = isCLI
    }
  }

  private static let systemPrefixes = [
    "/System/", "/usr/libexec/", "/usr/sbin/", "/sbin/", "/Library/Apple/",
  ]

  private static let userSystemCLIs: Set<String> = [
    "curl", "ssh", "scp", "sftp", "rsync", "git", "python3", "python",
    "ruby", "perl", "nc", "dig", "nslookup", "host", "whois", "ftp",
    "openssl", "make", "xcodebuild", "xcrun", "swift", "clang",
  ]

  private static let systemServiceRoles: [String: String] = [
    "AuthenticationServicesAgent": "系统认证服务",
    "trustd": "信任与证书",
    "apsd": "系统推送",
    "mDNSResponder": "域名与网络发现",
    "configd": "系统网络配置",
    "networkd": "系统网络配置",
    "nsurlsessiond": "系统后台传输",
    "neagent": "系统网络扩展",
    "nesessionmanager": "系统网络扩展",
    "securityd": "系统安全服务",
    "softwareupdated": "系统软件更新",
    "locationd": "系统定位服务",
    "SystemUIServer": "系统界面服务",
    "ControlCenter": "系统界面服务",
    "cloudd": "iCloud 同步服务",
  ]

  private static let hostSupportApps: [String: (id: String, name: String)] = [
    "Code": ("com.microsoft.VSCode", "Visual Studio Code"),
    "Code - Insiders": ("com.microsoft.VSCodeInsiders", "Visual Studio Code - Insiders"),
    "Cursor": ("com.todesktop.230313mzl4w4u92", "Cursor"),
    "Antigravity": ("com.google.antigravity", "Antigravity"),
    "v2rayN": ("app:v2rayN", "v2rayN"),
  ]

  /// Classifies a stored object ID / process path / display name using the same
  /// 5-level deterministic decision tree as Go `config.ClassifyTrafficSource`.
  public static func classify(
    objectID: String, processPath: String = "", displayName: String = "", sourceKind: String = ""
  ) -> Result {
    let rawPath: String
    if !processPath.isEmpty {
      rawPath = processPath
    } else if objectID.hasPrefix("process:") {
      rawPath = String(objectID.dropFirst("process:".count))
    } else {
      rawPath = ""
    }

    if !rawPath.isEmpty, rawPath.hasPrefix("/") {
      let base = (rawPath as NSString).lastPathComponent
      let isSysPath = systemPrefixes.contains { rawPath.hasPrefix($0) }

      if isSysPath, let role = systemServiceRoles[base] {
        return Result(
          category: .system, kind: .system, id: "process:" + rawPath, name: role, isCLI: false)
      }
      if !isSysPath, let app = enclosingAppBundle(rawPath) {
        let id =
          (!objectID.isEmpty && !objectID.hasPrefix("process:")) ? objectID : "bundle:" + app.path
        let name = displayName.isEmpty ? app.name : displayName
        return Result(category: .application, kind: .app, id: id, name: name, isCLI: false)
      }
      if !isSysPath, let host = hostAppFromSupport(rawPath) {
        return Result(
          category: .application, kind: .app, id: host.id, name: host.name, isCLI: false)
      }
      if !isSysPath || (rawPath.hasPrefix("/usr/bin/") && userSystemCLIs.contains(base)) {
        if let ai = aiCLI(rawPath) {
          return Result(
            category: .application, kind: .app, id: ai.id, name: ai.name, isCLI: true)
        }
        let tool = canonicalTool(rawPath)
        return Result(
          category: .application, kind: .tool, id: tool.id, name: tool.name, isCLI: true)
      }
      if isSysPath {
        return Result(
          category: .system, kind: .system, id: "process:" + rawPath, name: base, isCLI: false)
      }
    }

    if objectID.hasPrefix("tool:") {
      let name = displayName.isEmpty ? String(objectID.dropFirst(5)) : displayName
      return Result(category: .application, kind: .tool, id: objectID, name: name, isCLI: true)
    }

    if !objectID.isEmpty, objectID != "unknown", !objectID.hasPrefix("process:") {
      if sourceKind == "system" {
        return Result(
          category: .system, kind: .system, id: objectID,
          name: displayName.isEmpty ? objectID : displayName, isCLI: false)
      }
      let name = displayName.isEmpty ? objectID : displayName
      return Result(category: .application, kind: .app, id: objectID, name: name, isCLI: false)
    }

    return Result(category: .unknown, kind: .unknown, id: "unknown", name: "未识别来源", isCLI: false)
  }

  private static func enclosingAppBundle(_ path: String) -> (path: String, name: String)? {
    var cur = (path as NSString).deletingLastPathComponent
    var owner: String?
    while cur != "/" && !cur.isEmpty && cur != "." {
      if cur.hasSuffix(".app") {
        owner = cur
      }
      let parent = (cur as NSString).deletingLastPathComponent
      if parent == cur { break }
      cur = parent
    }
    guard let owner else { return nil }
    let base = (owner as NSString).lastPathComponent
    let name = base.hasSuffix(".app") ? String(base.dropLast(4)) : base
    return (owner, name)
  }

  private static func hostAppFromSupport(_ path: String) -> (id: String, name: String)? {
    let marker = "/Library/Application Support/"
    guard let range = path.range(of: marker) else { return nil }
    let rest = path[range.upperBound...]
    guard let slash = rest.firstIndex(of: "/") else { return nil }
    let folder = String(rest[..<slash])
    return hostSupportApps[folder]
  }

  private static func aiCLI(_ path: String) -> (id: String, name: String)? {
    let lower = path.lowercased()
    let base = (path as NSString).lastPathComponent.lowercased()
    if base == "codex" && (lower.contains("/.codex/") || lower.contains("/@openai/codex")) {
      return ("tool:codex", "Codex CLI")
    }
    if lower.contains("/.local/share/claude/versions/")
      || (base == "claude" && lower.contains("/@anthropic-ai/claude-code"))
    {
      return ("tool:claude", "Claude Code")
    }
    if base == "gemini" && (lower.contains("/.gemini/") || lower.contains("/@google/gemini-cli")) {
      return ("tool:gemini", "Gemini CLI")
    }
    return nil
  }

  private static func canonicalTool(_ path: String) -> (id: String, name: String) {
    let raw = (path as NSString).lastPathComponent
    var clean = raw.replacingOccurrences(
      of: #"-(?:darwin|macos|osx)(?:-(?:arm64|amd64|x86_64|universal))?$"#,
      with: "", options: [.regularExpression, .caseInsensitive])
    clean = clean.replacingOccurrences(
      of: #"[_-]v?\d+(?:[._-]\d+)+.*$"#, with: "", options: .regularExpression)
    clean = clean.trimmingCharacters(in: .whitespacesAndNewlines)
    if clean.isEmpty { clean = raw }
    return ("tool:" + clean.lowercased(), clean)
  }
}
