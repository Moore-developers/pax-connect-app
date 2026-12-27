import AppKit
import PaxCore
import PaxUI

@MainActor
enum AIClientMark {
  nonisolated static func shortName(_ code: String) -> String {
    switch code {
    case "claude": "Claude"
    case "codex": "Codex"
    case "dsh": "DeepSeek"
    case "antigravity": AIClient.antigravity.rawValue
    default: code
    }
  }
  private static let brandIcon: CGFloat = 24
  private static let imageCache: NSCache<NSString, NSImage> = {
    let cache = NSCache<NSString, NSImage>()
    cache.countLimit = 16
    cache.totalCostLimit = 2 * 1024 * 1024
    return cache
  }()
  static func trimMemory() {
    imageCache.removeAllObjects()
  }
  static func image(_ client: AIClient) -> NSImage? {
    let key = client.code as NSString
    if let cached = imageCache.object(forKey: key) { return cached }
    let resolved: NSImage?
    switch client {
    case .claude:
      resolved = loadBundledPNG("claude")
        ?? NSImage(systemSymbolName: client.symbol, accessibilityDescription: client.rawValue)
    case .codex:
      resolved = loadBundledPNG("codex")
        ?? NSImage(systemSymbolName: client.symbol, accessibilityDescription: client.rawValue)
    case .harness:
      resolved = loadBundledPNG("harness")
        ?? NSImage(systemSymbolName: client.symbol, accessibilityDescription: client.rawValue)
    case .antigravity:
      resolved = NSImage(systemSymbolName: client.symbol, accessibilityDescription: client.rawValue)
    }
    if let resolved { imageCache.setObject(resolved, forKey: key, cost: 64 * 64 * 4) }
    return resolved
  }
  private static func loadBundledPNG(_ name: String) -> NSImage? {
    guard
      let url = Bundle.module.url(
        forResource: name, withExtension: "png", subdirectory: "AIClients")
    else { return nil }
    return ImageIODownsampler.load(url: url, pointSize: brandIcon, maxPixels: 64)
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
