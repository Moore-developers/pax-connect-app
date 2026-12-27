import AppKit

/// 概览「流量分析」外壳：标题、维度与去向页签、空态。列表由调用方注入，
/// 列、单元格与行高同流量页共用同一份定义，本类不持有业务数据。
public final class PaxTrafficAnalysisCard: PaxCard {
  public var onDimension: ((Int) -> Void)?
  public var onFilter: ((Int) -> Void)?
  private let badgeShadow = NSView()
  private let badgeView = NSView()
  private let badgeGradient = CAGradientLayer()
  private let badgeTopRim = CALayer()
  private let badgeGlyph = NSImageView()
  private let titleLabel = PaxText.label(
    "今日流量分析", font: PaxTheme.Typography.label(size: 14, weight: .semibold))
  private let hint = PaxText.label("", secondary: true)
  private let dimension: PaxTabs
  private let filter = PaxTabs(["全部", "代理", "直连"])
  private let empty = PaxText.label("", font: PaxTheme.Typography.caption(), secondary: true)
  private var table: PaxDataTable?
  public var preferredHeight: CGFloat {
    PaxTheme.Dashboard.headerHeight + (table?.intrinsicContentSize.height ?? 0)
      + PaxTheme.Dashboard.inset
  }
  public override var isFlipped: Bool { true }
  public init(periodTitle: String, dimensions: [String]) {
    dimension = PaxTabs(dimensions)
    super.init(insets: NSEdgeInsets())
    clipsContent = true

    badgeShadow.wantsLayer = true
    badgeView.wantsLayer = true
    badgeView.layer?.cornerRadius = 7
    badgeView.layer?.cornerCurve = .continuous
    badgeView.layer?.masksToBounds = true
    badgeGradient.startPoint = CGPoint(x: 0.2, y: 0)
    badgeGradient.endPoint = CGPoint(x: 0.85, y: 1)
    badgeView.layer?.addSublayer(badgeGradient)
    badgeTopRim.backgroundColor = NSColor.white.withAlphaComponent(0.55).cgColor
    badgeView.layer?.addSublayer(badgeTopRim)
    badgeGlyph.image = PaxIcon.image("waveform.path.ecg", size: 13)
    badgeGlyph.contentTintColor = .white
    badgeGlyph.imageScaling = .scaleProportionallyUpOrDown
    badgeView.addSubview(badgeGlyph)
    badgeShadow.addSubview(badgeView)

    titleLabel.stringValue = "流量分析 · " + periodTitle
    titleLabel.textColor = PaxTheme.Telemetry.textPrimary
    titleLabel.lineBreakMode = .byTruncatingTail

    for v in [badgeShadow, titleLabel, dimension, filter, hint, empty] { addSubview(v) }
    empty.alignment = .center
    dimension.onSelect = { [weak self] in self?.onDimension?($0) }
    filter.onSelect = { [weak self] in self?.onFilter?($0) }
    dimension.setAccessibilityIdentifier("workbench-dimension")
    filter.setAccessibilityIdentifier("workbench-direction")
    setAccessibilityIdentifier("workbench-traffic-table")
    refreshTelemetryBadgeColors()
  }
  @available(*, unavailable) public required init?(coder: NSCoder) { fatalError("代码构建") }
  private func refreshTelemetryBadgeColors() {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      badgeGradient.colors = [
        PaxTheme.Telemetry.proxyBarStart.cgColor,
        PaxTheme.Telemetry.proxyBarEnd.cgColor,
      ]
      badgeShadow.layer?.shadowColor = PaxTheme.Telemetry.proxyShadow.cgColor
      badgeShadow.layer?.shadowOpacity = 0.42
      badgeShadow.layer?.shadowRadius = 5
      badgeShadow.layer?.shadowOffset = CGSize(width: 0, height: -2)
      CATransaction.commit()
    }
  }
  public override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    refreshTelemetryBadgeColors()
  }
  public func applyCopy(title: String, dimensions: [String], directions: [String], hint: String) {
    self.hint.stringValue = hint
    titleLabel.stringValue = title
    dimension.apply(labels: dimensions)
    filter.apply(labels: directions)
    needsLayout = true
  }
  public func applyFilterLabels(_ directions: [String]) {
    filter.apply(labels: directions)
    needsLayout = true
  }
  /// 展示给定表格；维度切换时可换成另一张表，旧表只摘下不销毁。
  public func show(_ next: PaxDataTable) {
    guard next !== table else { return }
    table?.removeFromSuperview()
    table = next
    next.wantsLayer = true
    next.layer?.cornerRadius = 12
    next.layer?.cornerCurve = .continuous
    next.layer?.borderWidth = 1
    effectiveAppearance.performAsCurrentDrawingAppearance {
      next.layer?.borderColor = PaxTheme.CurrentRoute.line.cgColor
    }
    next.layer?.masksToBounds = true
    addSubview(next, positioned: .below, relativeTo: empty)
    needsLayout = true
  }
  /// `emptyMessage` 非空时显示在占位行上方；数据行数只用于辅助功能描述。
  public func apply(
    dimensionIndex: Int, filterIndex: Int, accessibilityTitle: String, emptyMessage: String?,
    controlsEnabled: Bool = true
  ) {
    if dimension.isEnabled != controlsEnabled { dimension.isEnabled = controlsEnabled }
    if filter.isEnabled != controlsEnabled { filter.isEnabled = controlsEnabled }
    if dimension.selectedIndex != dimensionIndex { dimension.selectedIndex = dimensionIndex }
    if filter.selectedIndex != filterIndex { filter.selectedIndex = filterIndex }
    if accessibilityLabel() != accessibilityTitle { setAccessibilityLabel(accessibilityTitle) }
    let message = emptyMessage ?? ""
    if empty.stringValue != message { empty.stringValue = message }
    if empty.isHidden != (emptyMessage == nil) { empty.isHidden = emptyMessage == nil }
  }
  public override func layout() {
    super.layout()
    let d = PaxTheme.Dashboard.self
    let fw = filter.intrinsicContentSize.width
    let dw = dimension.intrinsicContentSize.width
    let hw = hint.stringValue.isEmpty ? 0 : hint.intrinsicContentSize.width
    hint.isHidden = hw == 0
    hint.frame = NSRect(x: bounds.width - d.inset - hw, y: d.inset + 4, width: hw, height: 22)
    let filterX = hw > 0 ? (hint.frame.minX - 10 - fw) : (bounds.width - d.inset - fw)
    filter.frame = NSRect(x: filterX, y: d.inset, width: fw, height: d.tabHeight)
    let badgeSz: CGFloat = 24
    let badgeY = d.inset + floor((d.tabHeight - badgeSz) / 2)
    badgeShadow.frame = NSRect(x: d.inset, y: badgeY, width: badgeSz, height: badgeSz)
    badgeView.frame = NSRect(origin: .zero, size: badgeShadow.bounds.size)
    badgeShadow.layer?.shadowPath = CGPath(
      roundedRect: CGRect(origin: .zero, size: badgeShadow.bounds.size),
      cornerWidth: 7, cornerHeight: 7, transform: nil)
    badgeGradient.frame = badgeView.bounds
    badgeTopRim.frame = CGRect(x: 2, y: 0.5, width: badgeSz - 4, height: 1)
    let glyphSz: CGFloat = 14
    badgeGlyph.frame = NSRect(
      x: floor((badgeSz - glyphSz) / 2), y: floor((badgeSz - glyphSz) / 2),
      width: glyphSz, height: glyphSz)

    let titleFont = titleLabel.font ?? PaxTheme.Typography.label(size: 14, weight: .semibold)
    let titleW =
      ceil((titleLabel.stringValue as NSString).size(withAttributes: [.font: titleFont]).width) + 4
    let titleX = badgeShadow.frame.maxX + 8
    titleLabel.frame = NSRect(
      x: titleX, y: d.inset + floor((d.tabHeight - 19) / 2), width: titleW, height: 19)

    let dimX = titleLabel.frame.maxX + 12
    dimension.frame = NSRect(
      x: dimX, y: d.inset, width: min(dw, max(0, filterX - 10 - dimX)), height: d.tabHeight)
    table?.frame = NSRect(
      x: d.inset, y: d.headerHeight,
      width: bounds.width - d.inset * 2,
      height: max(0, bounds.height - d.headerHeight - d.inset))
    empty.frame = NSRect(
      x: d.inset, y: d.headerHeight + d.tableHeader + d.rowHeight * 2,
      width: bounds.width - d.inset * 2, height: d.rowHeight)
  }
}
