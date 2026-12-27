import AppKit

/// 与已确认原稿同源的 Lucide 1.17 矢量图标。
/// 首次加载时预光栅化为 @2x 模板位图并常驻 L0 字典，热路径零 SVG 解析、零 copy()。
@MainActor
public enum PaxRouteIcon {
  private struct CacheKey: Hashable {
    let symbol: String
    let sizeMilli: Int32
  }

  private static var cache: [CacheKey: NSImage] = [:]

  private static let names: [String: String] = [
    "point.3.connected.trianglepath.dotted": "route", "square.grid.2x2": "layout-dashboard",
    "cloud": "cloud", "network": "network", "server.rack": "server", "desktopcomputer": "monitor",
    "globe": "globe", "timer": "timer", "arrow.down": "download",
    "arrow.up.right": "arrow-up-right",
    "arrow.down.left": "arrow-down-left", "pencil": "pencil", "curlybraces": "file-json",
    "slider.horizontal.3": "sliders-horizontal", "xmark": "x", "chevron.right": "chevron-right",
    "chevron.down": "chevron-down", "checkmark": "check", "tag": "tag",
    "arrow.clockwise": "refresh-cw",
    "arrow.left.arrow.right": "arrow-right-left", "info.circle": "info", "trash": "trash-2",
    "chart.xyaxis.line": "chart-no-axes-combined", "sparkles": "sparkles", "plus": "plus",
    "arrow.up.arrow.down": "arrow-up-down", "waveform.path.ecg": "activity",
    "square.and.arrow.down": "download", "magnifyingglass": "search", "list.bullet": "list",
    "arrow.triangle.branch": "git-branch", "gearshape": "settings",
  ]

  public static func image(_ symbol: String, size: CGFloat = PaxTheme.Control.navigationIcon)
    -> NSImage?
  {
    let key = CacheKey(symbol: symbol, sizeMilli: Int32((size * 1000).rounded()))
    if let cached = cache[key] { return cached }
    guard let name = names[symbol],
      let url = Bundle.module.url(
        forResource: name, withExtension: "svg", subdirectory: "RouteIcons"),
      let vector = NSImage(contentsOf: url)
    else {
      if let fallback = PaxIcon.image(symbol, size: size) {
        if cache.count >= 256 { cache.removeAll(keepingCapacity: true) }
        cache[key] = fallback
        return fallback
      }
      return nil
    }
    let raster = rasterizeTemplate(vector, size: size) ?? vector
    raster.size = NSSize(width: size, height: size)
    raster.isTemplate = true
    if cache.count >= 256 {
      cache.removeAll(keepingCapacity: true)
    }
    cache[key] = raster
    return raster
  }

  private static func rasterizeTemplate(_ source: NSImage, size: CGFloat) -> NSImage? {
    let scale: CGFloat = 2
    let pixelSize = max(1, Int((size * scale).rounded()))
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let bitmapInfo =
      CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
    guard
      let ctx = CGContext(
        data: nil, width: pixelSize, height: pixelSize, bitsPerComponent: 8,
        bytesPerRow: pixelSize * 4, space: colorSpace, bitmapInfo: bitmapInfo
      )
    else { return nil }
    ctx.interpolationQuality = .high
    let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = nsCtx
    source.draw(
      in: NSRect(x: 0, y: 0, width: CGFloat(pixelSize), height: CGFloat(pixelSize)),
      from: .zero, operation: .copy, fraction: 1.0
    )
    NSGraphicsContext.restoreGraphicsState()
    guard let cgImage = ctx.makeImage() else { return nil }
    let image = NSImage(cgImage: cgImage, size: NSSize(width: size, height: size))
    image.isTemplate = true
    return image
  }

  public static func trimMemory() {
    cache.removeAll(keepingCapacity: false)
  }

  public static func view(_ symbol: String, size: CGFloat = PaxTheme.Control.navigationIcon)
    -> NSImageView
  {
    let view = NSImageView()
    view.image = image(symbol, size: size)
    view.contentTintColor = PaxTheme.Routes.muted
    return view
  }
}
