import AppKit
import PaxCore
import PaxUI
import QuartzCore

/// Col 1: 120fps 全圆状态胶囊（静态符号缓存 + 测宽记忆 + 分流条 120Hz GPU 弹簧）。
@MainActor
final class TelemetryRouteCell: NSView {
  struct Segment: Equatable, Hashable {
    let direction: String
    let fraction: Double
  }

  struct Model: Equatable, Hashable {
    let primaryName: String
    let primaryDirection: String
    let segments: [Segment]
    let overflowLabel: String
    let ruleSubtitle: String
  }

  private static let directArrowGlyph = PaxIcon.image("arrow.up.right", size: 9.5)
  private static let blockedGlyph = PaxIcon.image("nosign", size: 10.5)
  private static let pillFont = PaxTheme.Typography.label(size: 12, weight: .medium)
  private static let overflowFont = PaxTheme.Typography.metric(size: 11.5, weight: .regular)

  private let pillBg = CAGradientLayer()
  private let pillBorder = CAShapeLayer()
  private let pillTopRim = CALayer()
  private let proxyDot = CAGradientLayer()
  private let pillGlyph = NSImageView()
  private let pillLabel = PaxText.label("", font: TelemetryRouteCell.pillFont)

  private let splitTrack = CALayer()
  private var splitSegmentLayers: [CAGradientLayer] = []
  private let overflowLabel = PaxText.label("", font: TelemetryRouteCell.overflowFont)
  private let ruleLabel = PaxText.label(
    "", font: PaxTheme.Typography.label(size: 11.5, weight: .regular))

  private var model: Model
  private var currentRowID: String
  private var lastColorDirection: String?
  private var lastSegmentDirections: [String] = []
  private var cachedPillTextW: CGFloat = 0
  private var cachedOverflowW: CGFloat = 0
  private var lastPillSize: CGSize = .zero
  private var pendingSplitAnimation = false

  init(_ model: Model, rowID: String = "") {
    self.model = model
    self.currentRowID = rowID
    super.init(frame: .zero)
    wantsLayer = true

    pillBg.cornerRadius = PaxTheme.Telemetry.pillRadius
    pillBg.startPoint = CGPoint(x: 0.5, y: 0)
    pillBg.endPoint = CGPoint(x: 0.5, y: 1)
    pillBg.masksToBounds = true
    layer?.addSublayer(pillBg)

    pillTopRim.backgroundColor = NSColor.white.withAlphaComponent(0.85).cgColor
    pillBg.addSublayer(pillTopRim)

    pillBorder.fillColor = nil
    pillBorder.lineWidth = 0.85
    layer?.addSublayer(pillBorder)

    proxyDot.cornerRadius = 3
    proxyDot.startPoint = CGPoint(x: 0.2, y: 0.2)
    proxyDot.endPoint = CGPoint(x: 0.85, y: 0.85)
    layer?.addSublayer(proxyDot)

    pillGlyph.imageScaling = .scaleProportionallyUpOrDown
    addSubview(pillGlyph)

    pillLabel.lineBreakMode = .byTruncatingTail
    pillLabel.maximumNumberOfLines = 1
    addSubview(pillLabel)

    splitTrack.cornerRadius = PaxTheme.Telemetry.splitGrooveHeight / 2
    splitTrack.masksToBounds = true
    layer?.addSublayer(splitTrack)

    overflowLabel.textColor = PaxTheme.Telemetry.textTertiary
    overflowLabel.lineBreakMode = .byTruncatingTail
    overflowLabel.maximumNumberOfLines = 1
    addSubview(overflowLabel)

    ruleLabel.textColor = PaxTheme.Telemetry.textSecondary
    ruleLabel.lineBreakMode = .byTruncatingTail
    ruleLabel.maximumNumberOfLines = 1
    addSubview(ruleLabel)

    apply(model, rowID: rowID, animated: false)
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }
  override var isFlipped: Bool { true }

  func apply(_ next: Model, rowID: String = "", animated: Bool = false) {
    let sameRow = !rowID.isEmpty && rowID == currentRowID
    let shouldAnimateSplit =
      sameRow && animated && window != nil && !PaxMotion.reducesMotion && PaxMotion.durationScale > 0
      && next.segments.count == model.segments.count && next.segments.count > 1
      && next.segments != model.segments
    currentRowID = rowID
    model = next

    if pillLabel.stringValue != next.primaryName {
      pillLabel.stringValue = next.primaryName
      cachedPillTextW =
        ceil((next.primaryName as NSString).size(withAttributes: [.font: Self.pillFont]).width) + 4
    }
    if overflowLabel.stringValue != next.overflowLabel {
      overflowLabel.stringValue = next.overflowLabel
      overflowLabel.isHidden = next.overflowLabel.isEmpty
      cachedOverflowW =
        next.overflowLabel.isEmpty
        ? 0
        : ceil(
          (next.overflowLabel as NSString).size(withAttributes: [.font: Self.overflowFont]).width)
          + 4
    } else if overflowLabel.isHidden != next.overflowLabel.isEmpty {
      overflowLabel.isHidden = next.overflowLabel.isEmpty
    }
    if ruleLabel.stringValue != next.ruleSubtitle {
      ruleLabel.stringValue = next.ruleSubtitle
      ruleLabel.isHidden = next.ruleSubtitle.isEmpty
    }

    switch next.primaryDirection {
    case "proxy":
      proxyDot.isHidden = false
      pillGlyph.isHidden = true
    case "direct":
      proxyDot.isHidden = true
      pillGlyph.isHidden = false
      if pillGlyph.image !== Self.directArrowGlyph { pillGlyph.image = Self.directArrowGlyph }
    case "blocked":
      proxyDot.isHidden = true
      pillGlyph.isHidden = false
      if pillGlyph.image !== Self.blockedGlyph { pillGlyph.image = Self.blockedGlyph }
    default:
      proxyDot.isHidden = false
      pillGlyph.isHidden = true
    }

    let hasSplit = next.segments.count > 1
    splitTrack.isHidden = !hasSplit

    while splitSegmentLayers.count < next.segments.count {
      let seg = CAGradientLayer()
      seg.startPoint = CGPoint(x: 0, y: 0.5)
      seg.endPoint = CGPoint(x: 1, y: 0.5)
      seg.cornerRadius = 1.5
      splitTrack.addSublayer(seg)
      splitSegmentLayers.append(seg)
    }
    for (idx, layer) in splitSegmentLayers.enumerated() {
      layer.isHidden = !hasSplit || idx >= next.segments.count
    }

    let segDirs = next.segments.map(\.direction)
    if lastColorDirection != next.primaryDirection || lastSegmentDirections != segDirs {
      refreshColors()
    }
    if shouldAnimateSplit {
      pendingSplitAnimation = true
    }
    needsLayout = true
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    lastColorDirection = nil
    refreshColors()
  }

  private func refreshColors() {
    lastColorDirection = model.primaryDirection
    lastSegmentDirections = model.segments.map(\.direction)
    effectiveAppearance.performAsCurrentDrawingAppearance {
      CATransaction.begin()
      CATransaction.setDisableActions(true)

      switch model.primaryDirection {
      case "proxy":
        pillBg.colors = [PaxTheme.Telemetry.proxyTop.cgColor, PaxTheme.Telemetry.proxyBottom.cgColor]
        pillBorder.strokeColor = PaxTheme.Telemetry.proxyBorder.cgColor
        pillBorder.lineDashPattern = nil
        pillLabel.textColor = PaxTheme.Telemetry.proxyText
        proxyDot.colors = [
          PaxTheme.Telemetry.proxyBarStart.cgColor, PaxTheme.Telemetry.proxyBarEnd.cgColor,
        ]
      case "direct":
        pillBg.colors = [PaxTheme.Telemetry.directTop.cgColor, PaxTheme.Telemetry.directBottom.cgColor]
        pillBorder.strokeColor = PaxTheme.Telemetry.directBorder.cgColor
        pillBorder.lineDashPattern = nil
        pillLabel.textColor = PaxTheme.Telemetry.directText
        pillGlyph.contentTintColor = PaxTheme.Telemetry.directText
      case "blocked":
        pillBg.colors = [
          PaxTheme.Telemetry.blockedTop.cgColor, PaxTheme.Telemetry.blockedBottom.cgColor,
        ]
        pillBorder.strokeColor = PaxTheme.Telemetry.blockedBorder.cgColor
        pillBorder.lineDashPattern = [3, 2]
        pillLabel.textColor = PaxTheme.Telemetry.blockedText
        pillGlyph.contentTintColor = PaxTheme.Telemetry.blockedText
      default:
        pillBg.colors = [
          PaxTheme.Telemetry.unknownTop.cgColor, PaxTheme.Telemetry.unknownBottom.cgColor,
        ]
        pillBorder.strokeColor = PaxTheme.Telemetry.unknownBorder.cgColor
        pillBorder.lineDashPattern = nil
        pillLabel.textColor = PaxTheme.Telemetry.textSecondary
        proxyDot.colors = [
          PaxTheme.Telemetry.textTertiary.cgColor, PaxTheme.Telemetry.textTertiary.cgColor,
        ]
      }

      splitTrack.backgroundColor = PaxTheme.Telemetry.satinTrack.cgColor

      var proxySeen = 0
      for (idx, seg) in model.segments.enumerated() where idx < splitSegmentLayers.count {
        let layer = splitSegmentLayers[idx]
        switch seg.direction {
        case "proxy":
          if proxySeen == 0 {
            layer.colors = [
              PaxTheme.Telemetry.proxyBarStart.cgColor, PaxTheme.Telemetry.proxyBarEnd.cgColor,
            ]
          } else if proxySeen == 1 {
            layer.colors = [
              PaxTheme.Telemetry.proxyAltStart.cgColor, PaxTheme.Telemetry.proxyAltEnd.cgColor,
            ]
          } else {
            layer.colors = [
              PaxTheme.Telemetry.proxyThirdStart.cgColor, PaxTheme.Telemetry.proxyThirdEnd.cgColor,
            ]
          }
          proxySeen += 1
        case "direct":
          layer.colors = [
            PaxTheme.Telemetry.directBarStart.cgColor, PaxTheme.Telemetry.directBarEnd.cgColor,
          ]
        default:
          layer.colors = [
            PaxTheme.Telemetry.blockedBarStart.cgColor, PaxTheme.Telemetry.blockedBarEnd.cgColor,
          ]
        }
      }
      CATransaction.commit()
    }
  }

  override var intrinsicContentSize: NSSize {
    NSSize(width: 210, height: PaxTheme.Telemetry.rowHeight)
  }

  override func layout() {
    super.layout()
    let animateSplit = pendingSplitAnimation
    pendingSplitAnimation = false

    CATransaction.begin()
    CATransaction.setDisableActions(true)

    let pillH = PaxTheme.Telemetry.pillHeight
    let ruleH: CGFloat = 15
    let lineGap: CGFloat = 4.5
    let topY =
      ruleLabel.isHidden
      ? floor((bounds.height - pillH) / 2)
      : floor((bounds.height - (pillH + lineGap + ruleH)) / 2)

    let hasSplit = model.segments.count > 1
    let overflowW = cachedOverflowW
    let splitTotalW: CGFloat =
      hasSplit
      ? (8 + PaxTheme.Telemetry.splitGrooveWidth + (overflowW > 0 ? 6 + overflowW : 0))
      : (overflowW > 0 ? 6 + overflowW : 0)

    let leadingPad: CGFloat = 8
    let trailingPad: CGFloat = 9
    let iconW: CGFloat = !pillGlyph.isHidden ? 10.5 : 6
    let iconGap: CGFloat = 5
    let rawPillW = leadingPad + iconW + iconGap + cachedPillTextW + trailingPad
    let maxPillW = max(58, min(192, bounds.width - splitTotalW))
    let pillW = min(rawPillW, maxPillW)

    let pillRect = CGRect(x: 0, y: topY, width: pillW, height: pillH)
    let r = pillH / 2
    pillBg.frame = pillRect
    pillBg.cornerRadius = r
    pillTopRim.frame = CGRect(x: r * 0.6, y: 0.75, width: max(0, pillW - r * 1.2), height: 1)

    pillBorder.frame = pillRect
    if lastPillSize != pillRect.size {
      lastPillSize = pillRect.size
      pillBorder.path = CGPath(
        roundedRect: CGRect(origin: .zero, size: pillRect.size).insetBy(dx: 0.5, dy: 0.5),
        cornerWidth: r - 0.5, cornerHeight: r - 0.5, transform: nil)
    }

    if !proxyDot.isHidden {
      proxyDot.frame = CGRect(
        x: leadingPad, y: topY + floor((pillH - 6) / 2), width: 6, height: 6)
    }
    if !pillGlyph.isHidden {
      pillGlyph.frame = NSRect(
        x: leadingPad, y: topY + floor((pillH - 10.5) / 2), width: 10.5, height: 10.5)
    }

    let labelX = leadingPad + iconW + iconGap - 2
    let labelH: CGFloat = 15
    pillLabel.alignment = .left
    pillLabel.frame = NSRect(
      x: labelX, y: topY + floor((pillH - labelH) / 2) - 0.5,
      width: max(1, pillW - labelX - trailingPad + 3), height: labelH)

    var cursorX = pillRect.maxX
    if hasSplit {
      let grooveX = cursorX + 8
      let grooveW = PaxTheme.Telemetry.splitGrooveWidth
      let grooveH = PaxTheme.Telemetry.splitGrooveHeight
      let grooveY = topY + floor((pillH - grooveH) / 2)
      splitTrack.frame = CGRect(x: grooveX, y: grooveY, width: grooveW, height: grooveH)

      let gap: CGFloat = 1
      let innerW = max(1, grooveW - gap * CGFloat(max(0, model.segments.count - 1)))
      let weights = model.segments.map { max(0.14, $0.fraction) }
      let weightSum = max(0.001, weights.reduce(0, +))
      var segX: CGFloat = 0
      for (idx, w) in weights.enumerated() where idx < splitSegmentLayers.count {
        let segW =
          idx == weights.count - 1
          ? max(2, grooveW - segX)
          : max(2, floor(innerW * (w / weightSum)))
        let segLayer = splitSegmentLayers[idx]
        let nextFrame = CGRect(x: segX, y: 0, width: segW, height: grooveH)
        let prevBounds = segLayer.presentation()?.bounds ?? segLayer.bounds
        let prevPos = segLayer.presentation()?.position ?? segLayer.position
        segLayer.frame = nextFrame
        if animateSplit && prevBounds.width > 0 && abs(prevBounds.width - nextFrame.width) > 0.5 {
          PaxMotion.animateLayer(
            segLayer, keyPath: "bounds", from: prevBounds, to: segLayer.bounds,
            preset: .snappy, key: "pax.split.b")
          PaxMotion.animateLayer(
            segLayer, keyPath: "position", from: prevPos, to: segLayer.position,
            preset: .snappy, key: "pax.split.p")
        }
        segX += segW + gap
      }
      cursorX = splitTrack.frame.maxX
    }

    if !overflowLabel.isHidden {
      let ox = cursorX + 6
      let ow = max(0, bounds.width - ox)
      overflowLabel.frame = NSRect(
        x: ox, y: topY + floor((pillH - 14) / 2), width: ow, height: 14)
    }

    if !ruleLabel.isHidden {
      ruleLabel.frame = NSRect(
        x: 2, y: topY + pillH + lineGap, width: max(1, bounds.width - 2), height: ruleH)
    }

    CATransaction.commit()
  }
}
