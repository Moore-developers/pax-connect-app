import AppKit

/// 内高光/阴影绘制：裁切到内容内部，把外部反向路径的柔和阴影投向内侧。
@MainActor
enum PaxSurfaceHighlight {
  static func draw(
    in rect: NSRect, radius: CGFloat, topOpacity: CGFloat, sideOpacity: CGFloat,
    bottomShade: NSColor? = nil, blur: CGFloat = PaxTheme.Surface.highlightBlur,
    topShade: NSColor? = nil
  ) {
    guard rect.width > 0, rect.height > 0 else { return }
    NSGraphicsContext.saveGraphicsState()
    let clip = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
    clip.addClip()
    let inverse = NSBezierPath(
      rect: rect.insetBy(
        dx: -PaxTheme.Surface.highlightExtent, dy: -PaxTheme.Surface.highlightExtent))
    inverse.append(clip)
    inverse.windingRule = .evenOdd
    var edges: [(NSSize, NSColor)] = [
      (PaxTheme.Surface.topOffset, topShade ?? NSColor.white.withAlphaComponent(topOpacity)),
      (PaxTheme.Surface.leftOffset, NSColor.white.withAlphaComponent(sideOpacity)),
      (PaxTheme.Surface.rightOffset, NSColor.white.withAlphaComponent(sideOpacity)),
    ]
    if let bottomShade { edges.append((PaxTheme.Surface.bottomOffset, bottomShade)) }
    for (offset, color) in edges {
      NSGraphicsContext.saveGraphicsState()
      let shadow = NSShadow()
      shadow.shadowColor = color
      shadow.shadowBlurRadius = blur
      shadow.shadowOffset = offset
      shadow.set()
      NSColor.white.setFill()
      inverse.fill()
      NSGraphicsContext.restoreGraphicsState()
    }
    NSGraphicsContext.restoreGraphicsState()
  }
}

/// 绘制层在所有卡片内容之上；使用全局复用的 9-Slice `contentsCenter` 硬件拉伸，
/// 窗口缩放或卡片高度变化时零位图重建、零主线程模糊开销。
final class PaxInnerHighlight: NSView {
  private struct CacheKey: Hashable {
    let appearance: NSAppearance.Name
    let scale: CGFloat
  }
  @MainActor private static var sliceCache: [CacheKey: CGImage] = [:]
  @MainActor static func trimMemory() {
    sliceCache.removeAll(keepingCapacity: false)
  }
  private static let sliceSize: CGFloat = 64
  private static let capInset: CGFloat = 24

  private var appliedKey: CacheKey?
  override var isFlipped: Bool { true }
  override var wantsUpdateLayer: Bool { true }
  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
    layerContentsRedrawPolicy = .onSetNeedsDisplay
    layer?.zPosition = PaxTheme.Surface.highlightLayer
    let unitCap = Self.capInset / Self.sliceSize
    layer?.contentsCenter = CGRect(
      x: unitCap, y: unitCap, width: 1 - unitCap * 2, height: 1 - unitCap * 2)
    setAccessibilityElement(false)
  }
  convenience init() { self.init(frame: .zero) }
  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("代码构建") }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    appliedKey = nil
    needsDisplay = true
  }
  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    appliedKey = nil
    needsDisplay = true
  }
  override func updateLayer() {
    let scale = window?.backingScaleFactor ?? 1
    let key = CacheKey(appearance: effectiveAppearance.name, scale: scale)
    guard appliedKey != key else { return }
    appliedKey = key
    let image = Self.sliceCache[key] ?? {
      let created = makeNineSlice(scale: scale)
      if let created { Self.sliceCache[key] = created }
      return created
    }()
    layer?.contentsScale = scale
    layer?.contents = image
  }
  private func makeNineSlice(scale: CGFloat) -> CGImage? {
    let size = NSSize(width: Self.sliceSize, height: Self.sliceSize)
    guard
      let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(ceil(size.width * scale)),
        pixelsHigh: Int(ceil(size.height * scale)), bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0),
      let context = NSGraphicsContext(bitmapImageRep: bitmap)
    else { return nil }
    bitmap.size = size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context.cgContext, flipped: true)
    context.cgContext.clear(CGRect(x: 0, y: 0, width: bitmap.pixelsWide, height: bitmap.pixelsHigh))
    context.cgContext.translateBy(x: 0, y: CGFloat(bitmap.pixelsHigh))
    context.cgContext.scaleBy(x: scale, y: -scale)
    effectiveAppearance.performAsCurrentDrawingAppearance {
      let inset = PaxTheme.Layout.cardBorder
      PaxSurfaceHighlight.draw(
        in: NSRect(origin: .zero, size: size).insetBy(dx: inset, dy: inset),
        radius: PaxTheme.Radius.card - inset,
        topOpacity: PaxTheme.Surface.cardTopHighlight,
        sideOpacity: PaxTheme.Surface.cardSideHighlight)
    }
    NSGraphicsContext.restoreGraphicsState()
    return bitmap.cgImage
  }
}
