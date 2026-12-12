import Foundation

/// 已审核、随 App 打包的公开品牌映射；来源 URL 仅供归档，不由运行时下载。
/// 域名匹配使用反转标签前缀树（Suffix Trie），避免每次查询做 O(N log N) 排序。
struct ObjectIconCatalog: Decodable {
  struct Asset: Decodable { let file: String }
  var assets: [String: Asset] = [:]
  var applications: [String: String] = [:]
  var names: [String: String] = [:]
  var commands: [String: String] = [:]
  var domains: [String: String] = [:]
  var processSymbols: [String: String] = [:]

  private var domainTrie: DomainSuffixTrie = .empty

  private enum CodingKeys: String, CodingKey {
    case assets, applications, names, commands, domains, processSymbols
  }

  init() {}

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    assets = try container.decodeIfPresent([String: Asset].self, forKey: .assets) ?? [:]
    applications =
      try container.decodeIfPresent([String: String].self, forKey: .applications) ?? [:]
    names = try container.decodeIfPresent([String: String].self, forKey: .names) ?? [:]
    commands = try container.decodeIfPresent([String: String].self, forKey: .commands) ?? [:]
    domains = try container.decodeIfPresent([String: String].self, forKey: .domains) ?? [:]
    processSymbols =
      try container.decodeIfPresent([String: String].self, forKey: .processSymbols) ?? [:]
    domainTrie = DomainSuffixTrie(domains: domains)
  }

  static func resourceURL(_ name: String) -> URL? {
    Bundle.module.url(forResource: name, withExtension: "png", subdirectory: "ObjectIcons/brands")
  }

  static func bundled() -> Self {
    guard
      let url = Bundle.module.url(
        forResource: "catalog", withExtension: "json", subdirectory: "ObjectIcons"),
      let data = try? Data(contentsOf: url), data.count <= 256 * 1024,
      let catalog = try? JSONDecoder().decode(Self.self, from: data), catalog.assets.count <= 64
    else { return Self() }
    return catalog
  }

  func asset(kind: WorkbenchObjectIcons.Kind, id: String, name: String) -> String? {
    switch kind {
    case .application:
      return applications[id]
        ?? Self.commandKeys(id: id, name: name).lazy.compactMap { commands[$0] }.first
        ?? names[name.lowercased()]
    case .domain:
      return domainTrie.longestMatch(for: name)
    case .ip:
      return nil
    }
  }

  func symbol(id: String, name: String) -> String? {
    return Self.commandKeys(id: id, name: name).lazy.compactMap { processSymbols[$0] }.first
      ?? ((id.hasPrefix("process:") || id.hasPrefix("/")) ? "terminal" : nil)
  }

  /// 路径末段（如版本号文件名）之外，也尝试守护进程给出的展示名，使别名可匹配。
  private static func commandKeys(id: String, name: String) -> [String] {
    let path = id.hasPrefix("process:") ? String(id.dropFirst(8)) : id
    guard path.hasPrefix("/") else { return [name] }
    return [URL(fileURLWithPath: path).lastPathComponent, name, name.lowercased()]
  }
}

/// 反转标签后缀 Trie：将 "github.com" 存为 ["com", "github"]，
/// 查询 "api.github.com" 时 O(len(host)) 直接命中，零排序开销。
private struct DomainSuffixTrie: Sendable {
  final class Node: @unchecked Sendable {
    var children: [String: Node] = [:]
    var asset: String?
  }

  static let empty = DomainSuffixTrie(domains: [:])
  private let root: Node

  init(domains: [String: String]) {
    let root = Node()
    for (rawDomain, asset) in domains {
      let cleaned = rawDomain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
      guard !cleaned.isEmpty else { continue }
      var node = root
      for label in cleaned.split(separator: ".").reversed() {
        let key = String(label)
        if let next = node.children[key] {
          node = next
        } else {
          let next = Node()
          node.children[key] = next
          node = next
        }
      }
      node.asset = asset
    }
    self.root = root
  }

  func longestMatch(for rawHost: String) -> String? {
    guard !rawHost.isEmpty else { return nil }
    var end = rawHost.endIndex
    while end > rawHost.startIndex, rawHost[rawHost.index(before: end)] == "." {
      end = rawHost.index(before: end)
    }
    var start = rawHost.startIndex
    while start < end, rawHost[start] == "." {
      start = rawHost.index(after: start)
    }
    guard start < end else { return nil }

    var node = root
    var matched: String? = root.asset
    var labelEnd = end
    while labelEnd > start {
      var labelStart = labelEnd
      while labelStart > start {
        let prev = rawHost.index(before: labelStart)
        if rawHost[prev] == "." { break }
        labelStart = prev
      }
      let label = rawHost[labelStart..<labelEnd].lowercased()
      guard let next = node.children[label] else { break }
      node = next
      if let asset = node.asset { matched = asset }
      if labelStart == start { break }
      labelEnd = rawHost.index(before: labelStart)
    }
    return matched
  }
}
