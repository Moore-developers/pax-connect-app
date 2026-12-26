import AppKit

/// Explicit appearance choice for offscreen share card rendering.
public enum PaxShareAppearance: Int, CaseIterable, Sendable {
  case system = 0
  case light = 1
  case dark = 2

  @MainActor public func resolvedAppearance() -> NSAppearance {
    switch self {
    case .light:
      return NSAppearance(named: .aqua) ?? NSAppearance.currentDrawing()
    case .dark:
      return NSAppearance(named: .darkAqua) ?? NSAppearance.currentDrawing()
    case .system:
      return NSApp?.effectiveAppearance ?? NSAppearance(named: .aqua) ?? NSAppearance.currentDrawing()
    }
  }
}

/// Output of an offscreen Retina share card render.
public struct PaxShareRenderResult {
  public let image: NSImage
  public let pngData: Data
  public let logicalSize: NSSize
}

/// Reusable offscreen 2× Retina AppKit share card renderer and pasteboard writer.
/// Shared by IP inspection cards now and future AI usage / routing share cards.
@MainActor
public enum PaxShareCanvas {
  public static let defaultWidth: CGFloat = 680
  public static let defaultPadding: CGFloat = 20

  public static func render(
    cardView: NSView,
    totalWidth: CGFloat = defaultWidth,
    padding: CGFloat = defaultPadding,
    appearance: PaxShareAppearance = .system,
    scale: CGFloat = 2
  ) -> PaxShareRenderResult? {
    let resolved = appearance.resolvedAppearance()
    let wrapper = PaxShareBackdropView(cardView: cardView, padding: padding)
    wrapper.appearance = resolved

    let cardWidth = max(320, totalWidth - padding * 2)
    let widthConstraint = cardView.widthAnchor.constraint(equalToConstant: cardWidth)
    widthConstraint.isActive = true

    var renderedSize = NSSize.zero
    resolved.performAsCurrentDrawingAppearance {
      wrapper.layoutSubtreeIfNeeded()
      let fit = wrapper.fittingSize
      let finalHeight = ceil(max(fit.height, 120))
      renderedSize = NSSize(width: ceil(totalWidth), height: finalHeight)
      wrapper.frame = NSRect(origin: .zero, size: renderedSize)
      wrapper.layoutSubtreeIfNeeded()
    }

    let pixelWidth = max(1, Int((renderedSize.width * scale).rounded()))
    let pixelHeight = max(1, Int((renderedSize.height * scale).rounded()))
    guard
      let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelWidth,
        pixelsHigh: pixelHeight,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0)
    else { return nil }
    rep.size = renderedSize

    resolved.performAsCurrentDrawingAppearance {
      wrapper.cacheDisplay(in: wrapper.bounds, to: rep)
    }

    guard let png = rep.representation(using: .png, properties: [:]) else { return nil }
    let image = NSImage(size: renderedSize)
    image.addRepresentation(rep)
    return PaxShareRenderResult(image: image, pngData: png, logicalSize: renderedSize)
  }

  /// Writes both PNG (preferred by browsers/Telegram/WeChat) and TIFF fallback for macOS apps.
  @discardableResult
  public static func copyImageToPasteboard(_ result: PaxShareRenderResult) -> Bool {
    let pb = NSPasteboard.general
    pb.clearContents()
    let item = NSPasteboardItem()
    item.setData(result.pngData, forType: .png)
    if let tiff = result.image.tiffRepresentation {
      item.setData(tiff, forType: .tiff)
    }
    return pb.writeObjects([item])
  }

  @discardableResult
  public static func copyTextToPasteboard(_ text: String) -> Bool {
    let pb = NSPasteboard.general
    pb.clearContents()
    return pb.setString(text, forType: .string)
  }
}

/// Clean Apple-style outer canvas backdrop so white cards retain crisp edges on light forums.
final class PaxShareBackdropView: NSView {
  private static let backdropColor = PaxTheme.Color.adaptive(
    "PaxShareBackdrop", light: 0xf1f4f8, dark: 0x111318)

  init(cardView: NSView, padding: CGFloat) {
    super.init(frame: .zero)
    cardView.translatesAutoresizingMaskIntoConstraints = false
    addSubview(cardView)
    NSLayoutConstraint.activate([
      cardView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: padding),
      cardView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -padding),
      cardView.topAnchor.constraint(equalTo: topAnchor, constant: padding),
      cardView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -padding),
    ])
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  override var isFlipped: Bool { true }

  override func draw(_ dirtyRect: NSRect) {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      Self.backdropColor.setFill()
      bounds.fill()
    }
  }
}

/// Draw-based rounded card surface (guaranteed deterministic inside offscreen `cacheDisplay`).
final class PaxShareCardSurface: NSView {
  enum Style { case primary, inset, pill }
  private let style: Style
  private let radius: CGFloat
  private let topAccent: NSColor?
  private static let insetLight = PaxTheme.Color.adaptive(
    "PaxShareInset", light: 0xf6f8fb, dark: 0x20232b)
  private static let pillSurface = PaxTheme.Color.adaptive(
    "PaxSharePill", light: 0xeef2f7, dark: 0x262a34)
  private static let cardBorder = PaxTheme.Color.adaptive(
    "PaxShareCardBorder", light: 0xdce2ec, dark: 0x2e3340)

  init(
    content: NSView,
    insets: NSEdgeInsets,
    style: Style = .primary,
    radius: CGFloat = 14,
    topAccent: NSColor? = nil
  ) {
    self.style = style
    self.radius = radius
    self.topAccent = topAccent
    super.init(frame: .zero)
    content.translatesAutoresizingMaskIntoConstraints = false
    addSubview(content)
    NSLayoutConstraint.activate([
      content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: insets.left),
      content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -insets.right),
      content.topAnchor.constraint(equalTo: topAnchor, constant: insets.top),
      content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -insets.bottom),
    ])
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  override var isFlipped: Bool { true }

  override func draw(_ dirtyRect: NSRect) {
    guard let ctx = NSGraphicsContext.current?.cgContext else { return }
    effectiveAppearance.performAsCurrentDrawingAppearance {
      let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
      let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)

      switch style {
      case .primary:
        ctx.saveGState()
        ctx.setShadow(
          offset: CGSize(width: 0, height: 3),
          blur: 10,
          color: NSColor.black.withAlphaComponent(0.08).cgColor)
        PaxTheme.Color.card.setFill()
        path.fill()
        ctx.restoreGState()

        if let accent = topAccent {
          ctx.saveGState()
          path.addClip()
          accent.setFill()
          NSRect(x: 0, y: 0, width: bounds.width, height: 3.5).fill()
          ctx.restoreGState()
        }

        Self.cardBorder.setStroke()
        path.lineWidth = 1
        path.stroke()

      case .inset:
        Self.insetLight.setFill()
        path.fill()
        Self.cardBorder.withAlphaComponent(0.65).setStroke()
        path.lineWidth = 0.75
        path.stroke()

      case .pill:
        Self.pillSurface.setFill()
        path.fill()
      }
    }
  }
}
