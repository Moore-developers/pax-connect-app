import Foundation

/// Pure presentation helpers for imported route display (zero custom drawing).
enum RouteRegionFlag {
  private static let keywords: [(String, String)] = [
    ("香港", "🇭🇰"), ("日本", "🇯🇵"), ("东京", "🇯🇵"), ("大阪", "🇯🇵"),
    ("美国", "🇺🇸"), ("洛杉矶", "🇺🇸"), ("圣何塞", "🇺🇸"), ("纽约", "🇺🇸"), ("硅谷", "🇺🇸"),
    ("新加坡", "🇸🇬"), ("狮城", "🇸🇬"), ("台湾", "🇹🇼"), ("台北", "🇹🇼"),
    ("韩国", "🇰🇷"), ("首尔", "🇰🇷"), ("英国", "🇬🇧"), ("伦敦", "🇬🇧"),
    ("德国", "🇩🇪"), ("法兰克福", "🇩🇪"), ("法国", "🇫🇷"), ("巴黎", "🇫🇷"),
    ("荷兰", "🇳🇱"), ("阿姆斯特丹", "🇳🇱"), ("加拿大", "🇨🇦"), ("多伦多", "🇨🇦"),
    ("澳大利亚", "🇦🇺"), ("澳洲", "🇦🇺"), ("悉尼", "🇦🇺"), ("瑞典", "🇸🇪"),
    ("瑞士", "🇨🇭"), ("爱尔兰", "🇮🇪"), ("印度", "🇮🇳"), ("土耳其", "🇹🇷"),
    ("巴西", "🇧🇷"), ("俄罗斯", "🇷🇺"),
  ]

  static func extract(from name: String) -> (flag: String?, displayName: String) {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    if let first = trimmed.first, isFlagEmoji(first) {
      let rest = trimmed.dropFirst().trimmingCharacters(in: .whitespaces)
      return (String(first), rest.isEmpty ? trimmed : rest)
    }
    for (kw, flag) in keywords where trimmed.contains(kw) {
      return (flag, trimmed)
    }
    return (nil, trimmed)
  }

  static func protocolLabel(for raw: String) -> String {
    switch raw.lowercased() {
    case "shadowsocks": return "SS"
    case "hysteria2": return "HY2"
    case "hysteria": return "HY1"
    case "shadowtls", "shadow-tls": return "STLS"
    default: return raw.uppercased()
    }
  }

  private static func isFlagEmoji(_ ch: Character) -> Bool {
    let scalars = ch.unicodeScalars
    return scalars.count == 2
      && scalars.allSatisfy { $0.value >= 0x1F1E6 && $0.value <= 0x1F1FF }
  }
}
