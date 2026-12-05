import AppKit
import PaxCore
import PaxUI

@MainActor
enum AIClientMark {
  static func shortName(_ code: String) -> String {
    switch code {
    case "claude": "Claude"
    case "codex": "Codex"
    case "dsh": "DeepSeek"
    case "antigravity": AIClient.antigravity.rawValue
    default: code
    }
  }
  private static let brandIcon: CGFloat = 24
  static func image(_ client: AIClient) -> NSImage? {
    let name: String
    switch client {
    case .claude: name = "claude"
    case .codex: name = "codex"
    case .harness: name = "harness"
    case .antigravity:
      return NSImage(systemSymbolName: client.symbol, accessibilityDescription: client.rawValue)
    }
    guard
      let url = Bundle.module.url(
        forResource: name, withExtension: "png", subdirectory: "AIClients")
    else { return nil }
    return NSImage(contentsOf: url)
      ?? NSImage(systemSymbolName: client.symbol, accessibilityDescription: client.rawValue)
  }
  static func client(for code: String) -> AIClient? {
    switch code {
    case "claude": .claude
    case "codex": .codex
    case "dsh": .harness
    case "antigravity": .antigravity
    default: nil
    }
  }
  static func icon(_ code: String, size: CGFloat = 16) -> NSView {
    let image = NSImageView()
    if let client = client(for: code) {
      image.image = self.image(client)
    }
    image.imageScaling = .scaleProportionallyUpOrDown
    image.widthAnchor.constraint(equalToConstant: size).isActive = true
    image.heightAnchor.constraint(equalToConstant: size).isActive = true
    image.setAccessibilityElement(false)
    return image
  }
  static func view(_ client: AIClient) -> NSView {
    icon(client.code, size: brandIcon)
  }
}
