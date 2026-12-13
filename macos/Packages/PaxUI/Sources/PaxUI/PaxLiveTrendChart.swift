import AppKit
import QuartzCore

/// 120Hz GPU-composited trend chart supporting 1..N series on a shared Y axis.
@MainActor
public final class PaxLiveTrendChart: NSView {
  private let hairline = NSBox()
  private let captionLabel = PaxText.label("", font: PaxTheme.Typography.caption(), secondary: true)
  private let plotHost = NSView()
  private var plotTopConstraint: NSLayoutConstraint?

  private let baselineLayer = CALayer()
  private let seriesContainerLayer = CALayer()
  private let hoverLine = CAShapeLayer()
  private let hoverDotsLayer = CALayer()
  private var tracks: [PaxLiveTrendSeriesTrack] = []

  private let hoverCard = NSVisualEffectView()
  private let hoverTitleLabel = PaxText.label(
    "", font: PaxTheme.Typography.label(size: 10, weight: .medium), secondary: true)
  private let hoverRowsStack = NSStackView()
  private var hoverRows: [PaxLiveTrendHoverRowView] = []

  private var seriesData: [PaxLiveTrendSeries] = []
  private var minScale: Double = 1
  private var baselineZero: Bool = true
  private var smoothKernel: Bool = true
  private var lastPlotBounds = CGRect.zero
  private var hoverIndex: Int?
  private var trackingArea: NSTrackingArea?

  public var hoverFormatter: ((_ index: Int, _ count: Int, _ value: Double) -> PaxLiveTrendHoverInfo)?
  public var multiHoverFormatter:
    ((_ index: Int, _ count: Int, _ values: [Double]) -> PaxLiveTrendMultiHoverInfo)?

  /// Optional 0-based series index to emphasize.
  public var highlightedSeriesIndex: Int? = nil {
    didSet {
      guard oldValue != highlightedSeriesIndex else { return }
      applySeriesHighlight()
    }
  }

  public var showsTopHairline: Bool = true {
    didSet {
      hairline.isHidden = !showsTopHairline
      updatePlotTopInset()
    }
  }

  public var caption: String = "" {
    didSet {
      if captionLabel.stringValue != caption { captionLabel.stringValue = caption }
      captionLabel.isHidden = caption.isEmpty
      updatePlotTopInset()
    }
  }

  public override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    hairline.boxType = .separator
    hairline.translatesAutoresizingMaskIntoConstraints = false

    captionLabel.alignment = .right
    captionLabel.isHidden = true
    captionLabel.translatesAutoresizingMaskIntoConstraints = false

    plotHost.wantsLayer = true
    plotHost.layer?.masksToBounds = false
    plotHost.translatesAutoresizingMaskIntoConstraints = false

    hoverLine.fillColor = nil
    hoverLine.lineWidth = 1
    hoverLine.lineDashPattern = [3, 3]
    hoverLine.isHidden = true

    plotHost.layer?.addSublayer(baselineLayer)
    plotHost.layer?.addSublayer(seriesContainerLayer)
    plotHost.layer?.addSublayer(hoverLine)
    plotHost.layer?.addSublayer(hoverDotsLayer)

    setupHoverCard()

    addSubview(hairline)
    addSubview(captionLabel)
    addSubview(plotHost)
    addSubview(hoverCard)

    let topC = plotHost.topAnchor.constraint(equalTo: topAnchor, constant: 15)
    plotTopConstraint = topC

    NSLayoutConstraint.activate([
      hairline.leadingAnchor.constraint(equalTo: leadingAnchor),
      hairline.trailingAnchor.constraint(equalTo: trailingAnchor),
      hairline.topAnchor.constraint(equalTo: topAnchor),

      captionLabel.trailingAnchor.constraint(equalTo: trailingAnchor),
      captionLabel.topAnchor.constraint(equalTo: hairline.bottomAnchor, constant: 4),

      plotHost.leadingAnchor.constraint(equalTo: leadingAnchor),
      plotHost.trailingAnchor.constraint(equalTo: trailingAnchor),
      topC,
      plotHost.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
    updatePlotTopInset()
  }
  @available(*, unavailable) public required init?(coder: NSCoder) { fatalError("代码构建") }

  private func updatePlotTopInset() {
    let inset: CGFloat
    if showsTopHairline && !caption.isEmpty {
      inset = 16
    } else if !caption.isEmpty {
      inset = 14
    } else if showsTopHairline {
      inset = 8
    } else {
      inset = 0
    }
    if plotTopConstraint?.constant != inset {
      plotTopConstraint?.constant = inset
    }
  }

  private func setupHoverCard() {
    hoverCard.material = .popover
    hoverCard.blendingMode = .withinWindow
    hoverCard.state = .active
    hoverCard.wantsLayer = true
    hoverCard.layer?.cornerRadius = 7
    hoverCard.layer?.cornerCurve = .continuous
    hoverCard.layer?.borderWidth = 0.5
    hoverCard.layer?.shadowOpacity = 0.14
    hoverCard.layer?.shadowRadius = 6
    hoverCard.layer?.shadowOffset = CGSize(width: 0, height: -2)
    hoverCard.isHidden = true

    hoverRowsStack.orientation = .vertical
    hoverRowsStack.alignment = .leading
    hoverRowsStack.spacing = 3

    let stack = NSStackView(views: [hoverTitleLabel, hoverRowsStack])
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 3
    stack.translatesAutoresizingMaskIntoConstraints = false
    hoverCard.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: hoverCard.leadingAnchor, constant: 8),
      stack.trailingAnchor.constraint(equalTo: hoverCard.trailingAnchor, constant: -8),
      stack.topAnchor.constraint(equalTo: hoverCard.topAnchor, constant: 5),
      stack.bottomAnchor.constraint(equalTo: hoverCard.bottomAnchor, constant: -5),
    ])
  }

  private func ensureHoverRows(_ count: Int) {
    while hoverRows.count < count {
      let row = PaxLiveTrendHoverRowView()
      hoverRows.append(row)
      hoverRowsStack.addArrangedSubview(row.container)
      row.container.widthAnchor.constraint(equalTo: hoverRowsStack.widthAnchor).isActive = true
    }
  }

  public override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let existing = trackingArea { removeTrackingArea(existing) }
    let area = NSTrackingArea(
      rect: bounds,
      options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
      owner: self, userInfo: nil)
    addTrackingArea(area)
    trackingArea = area
  }

  public override func mouseMoved(with event: NSEvent) {
    guard let refPoints = primaryPlottedPoints(), !refPoints.isEmpty else {
      clearHover()
      return
    }
    let pt = plotHost.convert(event.locationInWindow, from: nil)
    guard pt.x >= -4 && pt.x <= plotHost.bounds.width + 4 && pt.y >= -6
      && pt.y <= plotHost.bounds.height + 14
    else {
      clearHover()
      return
    }
    var bestIdx = 0
    var bestDist = CGFloat.greatestFiniteMagnitude
    for (i, p) in refPoints.enumerated() {
      let d = abs(p.x - pt.x)
      if d < bestDist {
        bestDist = d
        bestIdx = i
      }
    }
    hoverIndex = bestIdx
    updateHoverOverlay()
  }

  public override func mouseExited(with event: NSEvent) {
    clearHover()
  }

  private func primaryPlottedPoints() -> [CGPoint]? {
    tracks.first(where: { !$0.plottedPoints.isEmpty })?.plottedPoints
  }

  private func clearHover() {
    guard hoverIndex != nil || !hoverCard.isHidden else { return }
    hoverIndex = nil
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    hoverLine.isHidden = true
    for track in tracks { track.hoverDot.isHidden = true }
    CATransaction.commit()
    hoverCard.isHidden = true
  }

  /// Backward-compatible single-series update.
  public func update(
    values: [Double],
    color: NSColor,
    caption: String? = nil,
    minScale: Double = 1,
    baselineZero: Bool = true,
    smooth: Bool = true,
    animate: Bool = true
  ) {
    let series = values.isEmpty ? [] : [PaxLiveTrendSeries(values: values, color: color, fillArea: true)]
    update(
      series: series, caption: caption, minScale: minScale, baselineZero: baselineZero,
      smooth: smooth, animate: animate)
  }

  /// Multi-series update rendered on a shared Y axis.
  public func update(
    series: [PaxLiveTrendSeries],
    caption: String? = nil,
    minScale: Double = 1,
    baselineZero: Bool = true,
    smooth: Bool = true,
    animate: Bool = true
  ) {
    if let caption { self.caption = caption }
    seriesData = series
    self.minScale = max(minScale, 0.0001)
    self.baselineZero = baselineZero
    self.smoothKernel = smooth
    syncTrackCount(series.count)
    render(animate: animate)
  }

  private func syncTrackCount(_ count: Int) {
    while tracks.count < count {
      let track = PaxLiveTrendSeriesTrack()
      track.attach(to: seriesContainerLayer, hoverContainer: hoverDotsLayer)
      tracks.append(track)
    }
    while tracks.count > count {
      tracks.removeLast().detach()
    }
  }

  public override func layout() {
    super.layout()
    render(animate: false)
  }

  public override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    render(animate: false)
  }

  private func applySeriesHighlight() {
    let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    CATransaction.begin()
    CATransaction.setDisableActions(reduceMotion)
    CATransaction.setAnimationDuration(0.16)
    for (idx, track) in tracks.enumerated() {
      let emphasized = highlightedSeriesIndex == nil || highlightedSeriesIndex == idx
      let lineOpacity: Float = emphasized ? 1.0 : 0.22
      let fillOpacity: Float = highlightedSeriesIndex == idx ? 1.0 : (emphasized ? 1.0 : 0.12)
      track.lineLayer.opacity = lineOpacity
      track.endpointDot.opacity = lineOpacity
      track.fillGradient.opacity = fillOpacity
      track.lineLayer.lineWidth =
        highlightedSeriesIndex == idx
        ? PaxTheme.ChartPlot.lineWidth + 0.5 : PaxTheme.ChartPlot.lineWidth
    }
    CATransaction.commit()
  }

  private func render(animate: Bool) {
    let bounds = plotHost.bounds
    guard bounds.width > 8, bounds.height > 8 else { return }
    let plot = CGRect(x: 2, y: 4, width: bounds.width - 8, height: bounds.height - 8)
    let sizeChanged = lastPlotBounds != bounds
    lastPlotBounds = bounds

    effectiveAppearance.performAsCurrentDrawingAppearance {
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      baselineLayer.frame = CGRect(x: plot.minX, y: plot.minY, width: plot.width, height: 0.5)
      baselineLayer.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.38).cgColor
      seriesContainerLayer.frame = bounds
      hoverLine.frame = bounds
      hoverDotsLayer.frame = bounds
      hoverLine.strokeColor = NSColor.separatorColor.cgColor
      hoverCard.layer?.borderColor = NSColor.separatorColor.cgColor
      CATransaction.commit()

      let nonEmpty = seriesData.filter { !$0.values.isEmpty }
      guard !nonEmpty.isEmpty else {
        for track in tracks { track.clear() }
        clearHover()
        return
      }

      let smoothedSeries: [[Double]] = seriesData.map { s in
        guard !s.values.isEmpty else { return [] }
        return smoothKernel ? PaxLiveTrendCurveMath.gentleSmooth(s.values) : s.values
      }

      var rawMax = -Double.greatestFiniteMagnitude
      var rawMin = Double.greatestFiniteMagnitude
      for vals in smoothedSeries where !vals.isEmpty {
        if let mx = vals.max(), mx > rawMax { rawMax = mx }
        if let mn = vals.min(), mn < rawMin { rawMin = mn }
      }
      if !rawMax.isFinite { rawMax = 0 }
      if !rawMin.isFinite { rawMin = 0 }

      let low: Double
      let high: Double
      if baselineZero {
        low = 0
        high = max(minScale, rawMax * 1.12)
      } else {
        let span = max(minScale, (rawMax - rawMin) * 1.4)
        let mid = (rawMax + rawMin) / 2
        low = max(0, mid - span / 2)
        high = low + span
      }

      for (idx, s) in seriesData.enumerated() {
        let track = tracks[idx]
        track.strokeColor = s.color
        track.fillArea = s.fillArea
        renderTrack(
          track, values: smoothedSeries[idx], color: s.color, fillArea: s.fillArea,
          bounds: bounds, plot: plot, low: low, high: high,
          animate: animate && !sizeChanged)
      }
      applySeriesHighlight()
      updateHoverOverlay()
    }
  }

  private func renderTrack(
    _ track: PaxLiveTrendSeriesTrack,
    values: [Double],
    color: NSColor,
    fillArea: Bool,
    bounds: CGRect,
    plot: CGRect,
    low: Double,
    high: Double,
    animate: Bool
  ) {
    let cgColor = color.cgColor
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    track.fillGradient.frame = bounds
    track.fillMask.frame = bounds
    track.lineLayer.frame = bounds
    track.lineLayer.strokeColor = cgColor
    track.fillGradient.isHidden = !fillArea
    if fillArea {
      let topAlpha =
        seriesData.count > 1
        ? PaxTheme.ChartPlot.fadingAreaOpacity * 0.72 : PaxTheme.ChartPlot.fadingAreaOpacity
      track.fillGradient.colors = [
        cgColor.copy(alpha: topAlpha) ?? cgColor,
        cgColor.copy(alpha: 0) ?? cgColor,
      ]
    }
    CATransaction.commit()

    guard !values.isEmpty else {
      track.clear()
      return
    }

    let pts = PaxLiveTrendCurveMath.mapPoints(values, plot: plot, low: low, high: high)
    track.plottedPoints = pts

    if pts.count == 1 {
      let pt = pts[0]
      let r: CGFloat = 3.0
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      track.lineLayer.removeAllAnimations()
      track.fillMask.removeAllAnimations()
      track.lineLayer.path = nil
      track.fillMask.path = nil
      track.endpointDot.frame = CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2)
      track.endpointDot.cornerRadius = r
      track.endpointDot.backgroundColor = cgColor
      track.endpointDot.isHidden = false
      CATransaction.commit()
      track.hasRendered = true
      return
    }

    let sampled = PaxLiveTrendCurveMath.resampleMonotoneCubic(
      pts, count: PaxLiveTrendCurveMath.morphSegments)
    let strokePath = CGMutablePath()
    strokePath.move(to: sampled[0])
    for pt in sampled.dropFirst() { strokePath.addLine(to: pt) }

    let areaPath = CGMutablePath()
    if fillArea {
      areaPath.move(to: sampled[0])
      for pt in sampled.dropFirst() { areaPath.addLine(to: pt) }
      areaPath.addLine(to: CGPoint(x: sampled[sampled.count - 1].x, y: plot.minY))
      areaPath.addLine(to: CGPoint(x: sampled[0].x, y: plot.minY))
      areaPath.closeSubpath()
    }

    let endPt = sampled[sampled.count - 1]
    let dotR: CGFloat = 2.8
    let dotFrame = CGRect(x: endPt.x - dotR, y: endPt.y - dotR, width: dotR * 2, height: dotR * 2)

    let shouldAnimate =
      animate && track.hasRendered
      && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    if shouldAnimate, let prevStroke = track.lineLayer.presentation()?.path ?? track.lineLayer.path {
      let timing = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
      let duration: CFTimeInterval = 0.28

      let strokeAnim = CABasicAnimation(keyPath: "path")
      strokeAnim.fromValue = prevStroke
      strokeAnim.toValue = strokePath
      strokeAnim.duration = duration
      strokeAnim.timingFunction = timing
      track.lineLayer.add(strokeAnim, forKey: "morph")

      if fillArea, let prevArea = track.fillMask.presentation()?.path ?? track.fillMask.path {
        let areaAnim = CABasicAnimation(keyPath: "path")
        areaAnim.fromValue = prevArea
        areaAnim.toValue = areaPath
        areaAnim.duration = duration
        areaAnim.timingFunction = timing
        track.fillMask.add(areaAnim, forKey: "morph")
      }

      if !track.endpointDot.isHidden {
        let prevPos = track.endpointDot.presentation()?.position ?? track.endpointDot.position
        let posAnim = CABasicAnimation(keyPath: "position")
        posAnim.fromValue = NSValue(point: prevPos)
        posAnim.toValue = NSValue(point: CGPoint(x: dotFrame.midX, y: dotFrame.midY))
        posAnim.duration = duration
        posAnim.timingFunction = timing
        track.endpointDot.add(posAnim, forKey: "morph")
      }
    } else {
      track.lineLayer.removeAllAnimations()
      track.fillMask.removeAllAnimations()
      track.endpointDot.removeAllAnimations()
    }

    CATransaction.begin()
    CATransaction.setDisableActions(true)
    track.lineLayer.path = strokePath
    track.fillMask.path = fillArea ? areaPath : nil
    track.endpointDot.frame = dotFrame
    track.endpointDot.cornerRadius = dotR
    track.endpointDot.backgroundColor = cgColor
    track.endpointDot.isHidden = false
    CATransaction.commit()
    track.hasRendered = true
  }

  private func updateHoverOverlay() {
    guard let idx = hoverIndex, let refPoints = primaryPlottedPoints(),
      idx >= 0, idx < refPoints.count
    else {
      clearHover()
      return
    }
    let count = refPoints.count
    let anchorX = refPoints[idx].x
    var sumY: CGFloat = 0
    var dotCount = 0

    let rawAtIdx: [Double] = seriesData.map { s in
      idx < s.values.count ? s.values[idx] : 0
    }

    let payload: PaxLiveTrendMultiHoverInfo
    if let multiFormatter = multiHoverFormatter {
      payload = multiFormatter(idx, count, rawAtIdx)
    } else if let formatter = hoverFormatter, let first = seriesData.first, idx < first.values.count {
      let single = formatter(idx, first.values.count, first.values[idx])
      payload = PaxLiveTrendMultiHoverInfo(
        title: single.title,
        entries: [
          PaxLiveTrendHoverEntry(
            color: first.color, label: single.metricLabel, valueText: single.valueText)
        ])
    } else {
      let ago = count - 1 - idx
      let entries = seriesData.enumerated().compactMap { i, s -> PaxLiveTrendHoverEntry? in
        guard idx < s.values.count else { return nil }
        return PaxLiveTrendHoverEntry(
          color: s.color, label: "", valueText: String(format: "%.1f", s.values[idx]))
      }
      payload = PaxLiveTrendMultiHoverInfo(title: ago == 0 ? "Now" : "-\(ago)s", entries: entries)
    }

    effectiveAppearance.performAsCurrentDrawingAppearance {
      let linePath = CGMutablePath()
      linePath.move(to: CGPoint(x: anchorX, y: 2))
      linePath.addLine(to: CGPoint(x: anchorX, y: plotHost.bounds.height - 2))

      let r: CGFloat = 3.8
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      hoverLine.path = linePath
      hoverLine.isHidden = false
      for track in tracks {
        if idx < track.plottedPoints.count {
          let pt = track.plottedPoints[idx]
          sumY += pt.y
          dotCount += 1
          track.hoverDot.frame = CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2)
          track.hoverDot.cornerRadius = r
          track.hoverDot.backgroundColor = track.strokeColor.cgColor
          track.hoverDot.borderColor = NSColor.controlBackgroundColor.cgColor
          track.hoverDot.isHidden = false
        } else {
          track.hoverDot.isHidden = true
        }
      }
      CATransaction.commit()

      hoverTitleLabel.stringValue = payload.title
      ensureHoverRows(payload.entries.count)
      for (i, row) in hoverRows.enumerated() {
        if i < payload.entries.count {
          row.apply(payload.entries[i])
        } else {
          row.container.isHidden = true
        }
      }

      let cardSize = hoverCard.fittingSize
      let midY = dotCount > 0 ? sumY / CGFloat(dotCount) : plotHost.bounds.midY
      let anchorInSelf = convert(CGPoint(x: anchorX, y: midY), from: plotHost)
      var x = anchorInSelf.x + 10
      if x + cardSize.width > bounds.width - 2 {
        x = anchorInSelf.x - cardSize.width - 10
      }
      x = max(2, min(x, bounds.width - cardSize.width - 2))
      var y = anchorInSelf.y - cardSize.height / 2
      y = max(2, min(y, bounds.height - cardSize.height - 2))
      hoverCard.frame = CGRect(x: x, y: y, width: cardSize.width, height: cardSize.height)
      hoverCard.isHidden = false
    }
  }
}
