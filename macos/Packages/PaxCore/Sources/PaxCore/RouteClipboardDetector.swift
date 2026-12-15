import Foundation

/// High-confidence local clipboard classifier for automatic import suggestions on app activation.
/// Never accesses the network or mutates state; redacts URL path/query secrets from display text.
public enum RouteClipboardDetector: Sendable {
  public enum Kind: Equatable, Sendable {
    case shareLink(protocolName: String)
    case shareLinks(count: Int)
    case subscription(host: String)
    case clashConfig
    case singboxConfig
  }

  public struct Match: Equatable, Sendable {
    public let kind: Kind
    public let rawText: String

    public init(kind: Kind, rawText: String) {
      self.kind = kind
      self.rawText = rawText
    }

    public var summary: String {
      switch kind {
      case .shareLink(let proto):
        return "检测到剪贴板中的 \(proto) 线路链接"
      case .shareLinks(let count):
        return "检测到剪贴板中的 \(count) 条线路链接"
      case .subscription(let host):
        return "检测到剪贴板中的订阅链接（\(host)）"
      case .clashConfig:
        return "检测到剪贴板中的 Clash 配置"
      case .singboxConfig:
        return "检测到剪贴板中的 sing-box 配置"
      }
    }
  }

  private static let maxInspectBytes = 2 * 1024 * 1024

  private static let schemeLabels: [(prefix: String, label: String)] = [
    ("vless://", "VLESS"),
    ("vmess://", "VMess"),
    ("trojan://", "Trojan"),
    ("ss://", "Shadowsocks"),
    ("ssr://", "ShadowsocksR"),
    ("hysteria2://", "Hysteria2"),
    ("hy2://", "Hysteria2"),
    ("hysteria://", "Hysteria"),
    ("tuic://", "TUIC"),
    ("anytls://", "AnyTLS"),
    ("socks5://", "SOCKS5"),
    ("socks://", "SOCKS"),
  ]

  /// High-confidence subscription path/query/host hints so ordinary web links never trigger banners.
  private static let subscriptionSignals: [String] = [
    "subscribe",
    "/sub/",
    "/sub?",
    "clash",
    "singbox",
    "sing-box",
    "v2ray",
    "mihomo",
    "shadowrocket",
    "token=",
    "flag=",
    "target=",
    "api/v1/client",
    "/link/",
    ".yaml",
    ".yml",
  ]

  public static func detect(_ raw: String?) -> Match? {
    guard let raw, !raw.isEmpty, raw.utf8.count <= maxInspectBytes else { return nil }
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }

    let lines = trimmed.split(whereSeparator: \.isNewline)
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
    var matchedLabels: [String] = []
    for line in lines {
      if let label = matchShareScheme(line) {
        matchedLabels.append(label)
      }
    }
    if matchedLabels.count == 1 && lines.count == 1 {
      return Match(kind: .shareLink(protocolName: matchedLabels[0]), rawText: trimmed)
    }
    if matchedLabels.count >= 2 {
      return Match(kind: .shareLinks(count: matchedLabels.count), rawText: trimmed)
    }

    if lines.count == 1, let host = matchHighConfidenceSubscriptionHost(lines[0]) {
      return Match(kind: .subscription(host: host), rawText: trimmed)
    }

    if isClashYAML(trimmed) {
      return Match(kind: .clashConfig, rawText: trimmed)
    }

    if isSingboxJSON(trimmed) {
      return Match(kind: .singboxConfig, rawText: trimmed)
    }

    return nil
  }

  private static func matchShareScheme(_ line: String) -> String? {
    let lower = line.lowercased()
    for (prefix, label) in schemeLabels {
      if lower.hasPrefix(prefix), line.count > prefix.count + 2 {
        return label
      }
    }
    return nil
  }

  private static func matchHighConfidenceSubscriptionHost(_ line: String) -> String? {
    let lower = line.lowercased()
    guard lower.hasPrefix("https://"), !line.contains(where: \.isWhitespace),
      let url = URL(string: line),
      let host = url.host?.lowercased(), !host.isEmpty,
      host != "localhost", host != "127.0.0.1", host != "::1"
    else {
      return nil
    }
    let pathAndQuery = (url.path + (url.query.map { "?\($0)" } ?? "")).lowercased()
    let hasHostHint = host.hasPrefix("sub.") || host.hasPrefix("subscribe.")
    let hasPathHint =
      pathAndQuery == "/sub"
      || pathAndQuery.hasSuffix("/sub")
      || subscriptionSignals.contains { pathAndQuery.contains($0) }
    guard hasHostHint || hasPathHint else { return nil }
    return host
  }

  private static func isClashYAML(_ text: String) -> Bool {
    text.hasPrefix("proxies:") || text.contains("\nproxies:")
  }

  private static func isSingboxJSON(_ text: String) -> Bool {
    guard text.hasPrefix("{"), text.hasSuffix("}") else { return false }
    return text.contains("\"outbounds\"")
  }
}

/// Deduplicates clipboard inspection by NSPasteboard.changeCount so identical content is prompted at most once.
public struct RouteClipboardTracker: Sendable {
  public private(set) var lastChangeCount: Int?

  public init() {}

  public mutating func inspect(changeCount: Int, content: () -> String?) -> RouteClipboardDetector.Match? {
    if lastChangeCount == changeCount {
      return nil
    }
    lastChangeCount = changeCount
    return RouteClipboardDetector.detect(content())
  }
}
