import AppKit
import QuartzCore

final class PaxDataRowView: NSTableRowView {
  private static let activeHoverByTable = NSMapTable<NSTableView, PaxDataRowView>.weakToWeakObjects()

  static func clearHover(in table: NSTableView, animated: Bool) {
    if let current = activeHoverByTable.object(forKey: table) {
      current.deactivateHover(animated: animated)
    }
  }

  var hasCustomContent = false
  var readout: PaxHoverReadout?
  var readoutContent: (() -> NSView?)?
  private var hoverTracking: NSTrackingArea?
  private var hoverDwellTask: Task<Void, Never>?
  private var isRowHovered = false
  private var hoverLayer: CAGradientLayer?
  private var hoverColorsInitialized = false
  private var fillGradientLayer: CAGradientLayer?
  private var selectionLayer: CALayer?
  private var railLayer: CALayer?
  private var separatorLayer: CALayer?
  private var lastRowIndex: Int = -1
  private var lastAppearanceName: NSAppearance.Name?

  var rowStyle: PaxDataTable.RowAppearance = .normal {
    didSet {
      if oldValue != rowStyle {
        if isTelemetryRow {
          ensureHoverLayer()
        } else {
          deactivateHover(animated: false)
          hoverLayer?.isHidden = true
        }
        needsDisplay = true
        updateTrackingAreas()
      }
    }
  }
  var current: Bool {
    get { rowStyle == .current }
    set { rowStyle = newValue ? .current : (rowStyle == .current ? .normal : rowStyle) }
  }
  var highlightsSelection = false {
    didSet { if oldValue != highlightsSelection { needsDisplay = true } }
  }
  var rowSeparators = true {
    didSet { if oldValue != rowSeparators { needsDisplay = true } }
  }
  var selectionInset: CGFloat = 0 {
    didSet {
      if oldValue != selectionInset {
        needsLayout = true
        needsDisplay = true
      }
    }
  }
  var selectionRail = false {
    didSet { if oldValue != selectionRail { needsDisplay = true } }
  }
  var fill = PaxTheme.Table.fill {
    didSet { needsDisplay = true }
  }
  var alternateFill: NSColor? {
    didSet { needsDisplay = true }
  }
  weak var table: NSTableView? {
    didSet { needsDisplay = true }
  }

  private var isTelemetryRow: Bool {
    rowStyle == .telemetryActive || rowStyle == .telemetryIdle
  }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
    layerContentsRedrawPolicy = .onSetNeedsDisplay
    selectionHighlightStyle = .none
    super.backgroundColor = .clear
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("代码构建") }

  /// `PaxDataRowView` renders its own background via `layer.backgroundColor` / decoration layers
  /// inside `syncLayerAppearance()`. Suppressing `NSTableRowView.backgroundColor` prevents AppKit
  /// from installing a separate internal background layer cached with an offscreen appearance.
  override var backgroundColor: NSColor {
    get { .clear }
    set { super.backgroundColor = .clear }
  }

  override var selectionHighlightStyle: NSTableView.SelectionHighlightStyle {
    get { .none }
    set { super.selectionHighlightStyle = .none }
  }

  override var wantsUpdateLayer: Bool { true }

  override var isSelected: Bool {
    didSet {
      if oldValue != isSelected { needsDisplay = true }
    }
  }

  override var isEmphasized: Bool {
    didSet {
      if oldValue != isEmphasized { needsDisplay = true }
    }
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let hoverTracking { removeTrackingArea(hoverTracking) }
    guard readout != nil || isTelemetryRow else { return }
    let area = NSTrackingArea(
      rect: .zero,
      options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
      owner: self)
    hoverTracking = area
    addTrackingArea(area)
  }

  override var isOpaque: Bool {
    isTelemetryRow || rowStyle == .telemetryBand
  }

  private func ensureHoverLayer() {
    wantsLayer = true
    if let hoverLayer {
      hoverLayer.isHidden = false
      if !hoverColorsInitialized { refreshHoverColors() }
      return
    }
    let grad = CAGradientLayer()
    grad.startPoint = CGPoint(x: 0, y: 0.5)
    grad.endPoint = CGPoint(x: 1, y: 0.5)
    grad.locations = [0.0, 0.52, 1.0]
    grad.opacity = 0
    grad.zPosition = -1
    layer?.insertSublayer(grad, at: 0)
    hoverLayer = grad
    refreshHoverColors()
    needsLayout = true
  }

  private func ensureFillGradientLayer() -> CAGradientLayer {
    if let existing = fillGradientLayer { return existing }
    let grad = CAGradientLayer()
    grad.zPosition = -3
    layer?.insertSublayer(grad, at: 0)
    fillGradientLayer = grad
    return grad
  }

  private func ensureSelectionLayer() -> CALayer {
    if let existing = selectionLayer { return existing }
    let l = CALayer()
    l.zPosition = -2
    l.cornerCurve = .continuous
    layer?.insertSublayer(l, at: 0)
    selectionLayer = l
    return l
  }

  private func ensureRailLayer() -> CALayer {
    if let existing = railLayer { return existing }
    let l = CALayer()
    l.zPosition = -0.5
    layer?.insertSublayer(l, at: 0)
    railLayer = l
    return l
  }

  private func ensureSeparatorLayer() -> CALayer {
    if let existing = separatorLayer { return existing }
    let l = CALayer()
    l.zPosition = -0.5
    layer?.insertSublayer(l, at: 0)
    separatorLayer = l
    return l
  }

  private func refreshHoverColors() {
    guard let hoverLayer else { return }
    hoverColorsInitialized = true
    effectiveAppearance.performAsCurrentDrawingAppearance {
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      let clear = PaxTheme.Telemetry.activeRowFill.withAlphaComponent(0).cgColor
      hoverLayer.colors = [
        PaxTheme.Telemetry.hoverSkyStart.cgColor,
        PaxTheme.Telemetry.hoverSkyMid.cgColor,
        clear,
      ]
      CATransaction.commit()
    }
  }

  private func setHoverLayerVisible(_ visible: Bool, animated: Bool) {
    ensureHoverLayer()
    guard let hoverLayer else { return }
    let target: Float = visible ? 1 : 0
    let from = hoverLayer.presentation()?.opacity ?? hoverLayer.opacity
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    hoverLayer.opacity = target
    CATransaction.commit()
    if animated && window != nil && abs(from - target) > 0.001 {
      PaxMotion.animateLayer(
        hoverLayer, keyPath: "opacity", from: from, to: target, preset: .snappy, key: "pax.hover")
    } else {
      hoverLayer.removeAnimation(forKey: "pax.hover")
    }
  }

  /// 120Hz GPU 排位晋级微光：行排名上升滑位后闪过极淡天蓝微光，不触发 CPU 重绘。
  func flashPromotion() {
    guard isTelemetryRow, window != nil, !PaxMotion.reducesMotion, PaxMotion.durationScale > 0,
      !isRowHovered
    else { return }
    ensureHoverLayer()
    guard let hoverLayer else { return }
    let glint = CAKeyframeAnimation(keyPath: "opacity")
    glint.values = [Float(0), Float(0.82), Float(0)]
    glint.keyTimes = [0, 0.25, 1.0]
    glint.duration = 0.44 * PaxMotion.durationScale
    glint.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
    glint.preferredFrameRateRange = PaxMotion.frameRateRange120
    hoverLayer.add(glint, forKey: "pax.rank.glint")
  }

  override func layout() {
    super.layout()
    let rowIdx = table?.row(for: self) ?? -1
    let appName = effectiveAppearance.name
    if rowIdx != lastRowIndex || appName != lastAppearanceName {
      lastRowIndex = rowIdx
      syncLayerAppearance()
    } else {
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      layoutDecorationLayers()
      CATransaction.commit()
    }
  }

  private func layoutDecorationLayers() {
    hoverLayer?.frame = bounds
    fillGradientLayer?.frame = bounds
    if let selectionLayer, !selectionLayer.isHidden {
      selectionLayer.frame = bounds.insetBy(dx: selectionInset, dy: selectionInset)
    }
    if let railLayer, !railLayer.isHidden {
      railLayer.frame = NSRect(x: 0, y: 0, width: PaxTheme.Routes.railWidth, height: bounds.height)
    }
    if let separatorLayer, !separatorLayer.isHidden {
      let h = PaxTheme.Layout.cardBorder
      separatorLayer.frame = NSRect(x: 0, y: bounds.height - h, width: bounds.width, height: h)
    }
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    if hoverLayer != nil { refreshHoverColors() }
    syncLayerAppearance()
  }

  override func prepareForReuse() {
    super.prepareForReuse()
    deactivateHover(animated: false)
    hoverDwellTask?.cancel()
    hoverDwellTask = nil
    lastRowIndex = -1
    lastAppearanceName = nil
    needsDisplay = true
  }

  private func activateHover() {
    guard isTelemetryRow,
      PaxTransientOverlayGuard.isAllowedToPresent(from: self, requirePointerHit: true)
    else { return }
    if let table {
      if let prev = Self.activeHoverByTable.object(forKey: table), prev !== self {
        prev.deactivateHover(animated: true)
      }
      Self.activeHoverByTable.setObject(self, forKey: table)
    }
    if !isRowHovered {
      isRowHovered = true
      setHoverLayerVisible(true, animated: true)
    }
  }

  func deactivateHover(animated: Bool) {
    if let table, Self.activeHoverByTable.object(forKey: table) === self {
      Self.activeHoverByTable.removeObject(forKey: table)
    }
    if isRowHovered || (hoverLayer?.opacity ?? 0) > 0.001 {
      isRowHovered = false
      setHoverLayerVisible(false, animated: animated)
    }
  }

  override func mouseEntered(with event: NSEvent) {
    activateHover()
    scheduleReadout()
  }

  override func mouseMoved(with event: NSEvent) {
    if isTelemetryRow && !isRowHovered {
      activateHover()
    }
    scheduleReadout()
  }

  override func mouseExited(with event: NSEvent) {
    deactivateHover(animated: true)
    hoverDwellTask?.cancel()
    hoverDwellTask = nil
    readout?.leave(from: self)
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window == nil {
      deactivateHover(animated: false)
      hoverDwellTask?.cancel()
      hoverDwellTask = nil
      readout?.close(from: self)
    } else {
      if hoverLayer != nil { refreshHoverColors() }
      syncLayerAppearance()
    }
  }

  private func scheduleReadout() {
    // Short-circuit BEFORE calling readoutContent?() while scrolling, occluded, or already showing,
    // so zero popover view trees are allocated during 120fps scrolling or behind modal overlays.
    guard let readout, readout.canShow(in: window), !readout.isShowing(from: self),
      PaxTransientOverlayGuard.isAllowedToPresent(from: self, requirePointerHit: true)
    else {
      hoverDwellTask?.cancel()
      hoverDwellTask = nil
      return
    }
    if hoverDwellTask != nil { return }
    hoverDwellTask = Task { @MainActor [weak self] in
      do { try await Task.sleep(for: .milliseconds(75)) } catch { return }
      guard let self else { return }
      self.hoverDwellTask = nil
      guard PaxTransientOverlayGuard.isAllowedToPresent(from: self, requirePointerHit: true) else {
        return
      }
      self.showReadout()
    }
  }

  func showReadout(focus: Bool = false) {
    hoverDwellTask?.cancel()
    hoverDwellTask = nil
    guard let readout, readout.canShow(in: window), !readout.isShowing(from: self),
      let content = readoutContent?()
    else {
      return
    }
    readout.show(content, from: self)
    if focus { readout.focus() }
  }

  override func accessibilityPerformShowMenu() -> Bool {
    guard readoutContent != nil else { return super.accessibilityPerformShowMenu() }
    showReadout()
    readout?.focus()
    return true
  }

  override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }

  override func updateLayer() {
    syncLayerAppearance()
  }

  private func syncLayerAppearance() {
    guard let root = layer else { return }
    let showSelection = isSelected && highlightsSelection
    let index = table?.row(for: self) ?? -1
    lastRowIndex = index
    let appearance = window?.effectiveAppearance ?? effectiveAppearance
    lastAppearanceName = appearance.name

    appearance.performAsCurrentDrawingAppearance {
      CATransaction.begin()
      CATransaction.setDisableActions(true)

      var needsGradient = false
      var needsSelectionBox = false
      var showRail = false

      if showSelection {
        if isTelemetryRow {
          root.backgroundColor = nil
          let grad = ensureFillGradientLayer()
          grad.isHidden = false
          grad.startPoint = CGPoint(x: 0, y: 0.5)
          grad.endPoint = CGPoint(x: 1, y: 0.5)
          grad.colors = [
            PaxTheme.Telemetry.selectedSkyStart.cgColor,
            PaxTheme.Telemetry.selectedSkyEnd.cgColor,
          ]
          needsGradient = true
        } else if selectionInset > 0 {
          let base = index >= 0 && index % 2 == 1 ? (alternateFill ?? fill) : fill
          root.backgroundColor = (current ? PaxTheme.Routes.selectionFill : base).cgColor
          let sel = ensureSelectionLayer()
          sel.isHidden = false
          sel.backgroundColor = PaxTheme.Table.selected.cgColor
          sel.cornerRadius = PaxTheme.Table.selectionRadius
          needsSelectionBox = true
          showRail = selectionRail
        } else {
          root.backgroundColor = PaxTheme.Table.selected.cgColor
          showRail = selectionRail
        }
      } else {
        switch rowStyle {
        case .telemetryActive:
          root.backgroundColor = PaxTheme.Telemetry.activeRowFill.cgColor
        case .telemetryIdle:
          root.backgroundColor = PaxTheme.Telemetry.idleRowFill.cgColor
        case .telemetryBand:
          root.backgroundColor = nil
          let grad = ensureFillGradientLayer()
          grad.isHidden = false
          grad.startPoint = CGPoint(x: 0.5, y: 0)
          grad.endPoint = CGPoint(x: 0.5, y: 1)
          grad.colors = [
            PaxTheme.Telemetry.subbarTop.cgColor,
            PaxTheme.Telemetry.subbarBottom.cgColor,
          ]
          needsGradient = true
        case .normal, .current:
          let base = index >= 0 && index % 2 == 1 ? (alternateFill ?? fill) : fill
          root.backgroundColor = (current ? PaxTheme.Routes.selectionFill : base).cgColor
          showRail = current
        }
      }

      if !needsGradient { fillGradientLayer?.isHidden = true }
      if !needsSelectionBox { selectionLayer?.isHidden = true }

      if showRail {
        let rail = ensureRailLayer()
        rail.isHidden = false
        rail.backgroundColor = PaxTheme.Table.rail.cgColor
      } else {
        railLayer?.isHidden = true
      }

      if rowSeparators {
        let sep = ensureSeparatorLayer()
        sep.isHidden = false
        let sepColor =
          (isTelemetryRow || rowStyle == .telemetryBand)
          ? PaxTheme.Telemetry.divider : PaxTheme.Table.line
        sep.backgroundColor = sepColor.cgColor
      } else {
        separatorLayer?.isHidden = true
      }

      layoutDecorationLayers()
      CATransaction.commit()
    }
  }
}
