import AppKit

/// SF Symbol 统一入口：字号阶驱动点阵配置，粗细按用途。
/// 业务代码不直接拼 SymbolConfiguration。
/// L0 进程内热点缓存：避免重复 CoreUI 查表与 SymbolConfiguration 分配。
@MainActor
public enum PaxIcon {
  private struct CacheKey: Hashable {
    let symbol: String
    let sizeMilli: Int32
    let weightMilli: Int32
  }

  private static var cache: [CacheKey: NSImage] = [:]

  public static func image(_ symbol: String, size: CGFloat = 14, weight: NSFont.Weight = .regular)
    -> NSImage?
  {
    let key = CacheKey(
      symbol: symbol,
      sizeMilli: Int32((size * 1000).rounded()),
      weightMilli: Int32((weight.rawValue * 1000).rounded())
    )
    if let cached = cache[key] { return cached }
    guard let base = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) else {
      return nil
    }
    let configured =
      base.withSymbolConfiguration(PaxTheme.Symbol.config(size: size, weight: weight)) ?? base
    if cache.count >= 512 {
      cache.removeAll(keepingCapacity: true)
    }
    cache[key] = configured
    return configured
  }

  public static func view(_ symbol: String, size: CGFloat = 14, weight: NSFont.Weight = .regular)
    -> NSImageView
  {
    let view = NSImageView()
    view.image = image(symbol, size: size, weight: weight)
    view.contentTintColor = PaxTheme.Color.textSecondary
    return view
  }
}
