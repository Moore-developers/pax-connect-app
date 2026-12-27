import AppKit

/// SF Symbol 统一入口：字号阶驱动点阵配置，粗细按用途。
/// 首次加载在 `autoreleasepool` 内预光栅化为 @2x 模板位图并常驻有界 L0 缓存，
/// 立即释放底层 CoreSVG DOM 树与 CGPath 矢量对象，保留精确 `size`/`alignmentRect` 与模板着色。
@MainActor
public enum PaxIcon {
  private struct CacheKey: Hashable {
    let symbol: String
    let sizeMilli: Int32
    let weightMilli: Int32
  }

  private static var cache: [CacheKey: NSImage] = [:]
  private static let maxEntries = 128

  public static func image(_ symbol: String, size: CGFloat = 14, weight: NSFont.Weight = .regular)
    -> NSImage?
  {
    let key = CacheKey(
      symbol: symbol,
      sizeMilli: Int32((size * 1000).rounded()),
      weightMilli: Int32((weight.rawValue * 1000).rounded())
    )
    if let cached = cache[key] { return cached }
    let resolved: NSImage? = autoreleasepool {
      guard let base = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) else {
        return nil
      }
      let configured =
        base.withSymbolConfiguration(PaxTheme.Symbol.config(size: size, weight: weight)) ?? base
      return rasterizeTemplate(configured, fallbackPointSize: size) ?? configured
    }
    guard let resolved else { return nil }
    if cache.count >= maxEntries {
      cache.removeAll(keepingCapacity: false)
    }
    cache[key] = resolved
    return resolved
  }

  /// Creates a non-template tinted bitmap from any template `NSImage` (rasterized SF Symbol or
  /// Lucide icon) without retaining vector representations.
  public static func tinted(_ source: NSImage, color: NSColor) -> NSImage {
    let ptSize = source.size
    guard ptSize.width > 0, ptSize.height > 0 else { return source }
    let scale: CGFloat = 2
    let pxW = max(1, Int((ptSize.width * scale).rounded(.up)))
    let pxH = max(1, Int((ptSize.height * scale).rounded(.up)))
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let bitmapInfo =
      CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
    guard
      let ctx = CGContext(
        data: nil, width: pxW, height: pxH, bitsPerComponent: 8,
        bytesPerRow: pxW * 4, space: colorSpace, bitmapInfo: bitmapInfo)
    else { return source }
    ctx.interpolationQuality = .high
    ctx.scaleBy(x: scale, y: scale)
    let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = nsCtx
    let rect = NSRect(origin: .zero, size: ptSize)
    source.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1.0)
    color.setFill()
    rect.fill(using: .sourceAtop)
    NSGraphicsContext.restoreGraphicsState()
    guard let cg = ctx.makeImage() else { return source }
    let result = NSImage(cgImage: cg, size: ptSize)
    result.alignmentRect = source.alignmentRect
    result.isTemplate = false
    return result
  }

  private static func rasterizeTemplate(_ source: NSImage, fallbackPointSize: CGFloat) -> NSImage? {
    let ptSize =
      source.size.width > 0 && source.size.height > 0
      ? source.size : NSSize(width: fallbackPointSize, height: fallbackPointSize)
    let scale: CGFloat = 2
    let pxW = max(1, Int((ptSize.width * scale).rounded(.up)))
    let pxH = max(1, Int((ptSize.height * scale).rounded(.up)))
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let bitmapInfo =
      CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
    guard
      let ctx = CGContext(
        data: nil, width: pxW, height: pxH, bitsPerComponent: 8,
        bytesPerRow: pxW * 4, space: colorSpace, bitmapInfo: bitmapInfo)
    else { return nil }
    ctx.interpolationQuality = .high
    ctx.scaleBy(x: scale, y: scale)
    let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = nsCtx
    source.draw(
      in: NSRect(origin: .zero, size: ptSize), from: .zero, operation: .copy, fraction: 1.0)
    NSGraphicsContext.restoreGraphicsState()
    guard let cg = ctx.makeImage() else { return nil }
    let image = NSImage(cgImage: cg, size: ptSize)
    image.alignmentRect = source.alignmentRect
    image.isTemplate = true
    return image
  }

  public static func trimIfNeeded(limit: Int = 96) {
    if cache.count > limit {
      cache.removeAll(keepingCapacity: false)
    }
  }

  public static func trimMemory() {
    cache.removeAll(keepingCapacity: false)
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

/// Process-wide transient UI cache purge called on window close or memory pressure so
/// CoreSVG / CGPath / CGImage backing buffers release before `malloc_zone_pressure_relief`.
@MainActor
public enum PaxUICaches {
  public static func trimMemory() {
    PaxIcon.trimMemory()
    PaxRouteIcon.trimMemory()
    PaxInnerHighlight.trimMemory()
    PaxImageInk.trimMemory()
    PaxTimeSeriesPinMemory.trimMemory()
  }
}
