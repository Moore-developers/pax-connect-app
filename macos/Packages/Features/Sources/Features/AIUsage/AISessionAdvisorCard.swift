import AppKit
import PaxCore
import PaxUI

/// Clean two-segment capsule context bar:
/// - Under limit (`ctxK <= limitK`): single smooth fill on `0 -> limitK` scale.
/// - Over limit (`ctxK > limitK`): left soft-green normal segment (`limitK`), 2pt gap,
///   right coral-red exceeded segment (`+overK`).
final class AISessionContextBarView: NSView {
  private var ctxK = 0
  private var limitK = 200
  private var urgency: AISessionAdvisorUrgency = .ok
  private var isMuted = false

  override init(frame: NSRect) {
    super.init(frame: frame)
    heightAnchor.constraint(equalToConstant: 16).isActive = true
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  func apply(ctxK: Int, limitK: Int, urgency: AISessionAdvisorUrgency, isMuted: Bool) {
    self.ctxK = ctxK
    self.limitK = max(1, limitK)
    self.urgency = urgency
    self.isMuted = isMuted
    needsDisplay = true
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }

  override func draw(_ dirtyRect: NSRect) {
    let h = bounds.height
    let r = h / 2
    PaxTheme.Color.cardBorder.withAlphaComponent(0.55).setFill()
    NSBezierPath(roundedRect: bounds, xRadius: r, yRadius: r).fill()

    if isMuted {
      let pct = min(1, CGFloat(ctxK) / CGFloat(max(ctxK, limitK)))
      let w = max(36, bounds.width * pct)
      PaxTheme.Color.textSecondary.withAlphaComponent(0.62).setFill()
      NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: w, height: h), xRadius: r, yRadius: r)
        .fill()
      drawInsideText("\(ctxK)k", in: NSRect(x: 0, y: 0, width: w, height: h), alignRight: true)
      return
    }

    if ctxK > limitK {
      let gap: CGFloat = 2
      let usable = max(0, bounds.width - gap)
      let normFrac = min(0.76, max(0.28, CGFloat(limitK) / CGFloat(ctxK)))
      let leftW = usable * normFrac
      let rightW = usable - leftW

      let leftRect = NSRect(x: 0, y: 0, width: leftW, height: h)
      AISessionAdvisorUrgency.rgb(0x34d399, dark: 0x10b981).setFill()
      roundedSegment(leftRect, leftRadius: r, rightRadius: 2).fill()
      if leftW >= 42 { drawInsideText("\(limitK)k", in: leftRect, alignRight: false) }

      let rightRect = NSRect(x: leftW + gap, y: 0, width: rightW, height: h)
      PaxTheme.DashboardColor.red.setFill()
      roundedSegment(rightRect, leftRadius: 2, rightRadius: r).fill()
      if rightW >= 40 { drawInsideText("+\(ctxK - limitK)k", in: rightRect, alignRight: true) }
      return
    }

    let frac = min(1, max(0.18, CGFloat(ctxK) / CGFloat(limitK)))
    let w = max(38, bounds.width * frac)
    let fillCol = urgency.barColor
    let rect = NSRect(x: 0, y: 0, width: w, height: h)
    fillCol.setFill()
    NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r).fill()
    drawInsideText("\(ctxK)k", in: rect, alignRight: true)
  }

  private func roundedSegment(_ rect: NSRect, leftRadius lr: CGFloat, rightRadius rr: CGFloat)
    -> NSBezierPath
  {
    let p = NSBezierPath()
    let minX = rect.minX
    let maxX = rect.maxX
    let minY = rect.minY
    let maxY = rect.maxY
    p.move(to: NSPoint(x: minX + lr, y: minY))
    p.line(to: NSPoint(x: maxX - rr, y: minY))
    p.appendArc(
      withCenter: NSPoint(x: maxX - rr, y: minY + rr), radius: rr, startAngle: 270, endAngle: 0)
    p.line(to: NSPoint(x: maxX, y: maxY - rr))
    p.appendArc(
      withCenter: NSPoint(x: maxX - rr, y: maxY - rr), radius: rr, startAngle: 0, endAngle: 90)
    p.line(to: NSPoint(x: minX + lr, y: maxY))
    p.appendArc(
      withCenter: NSPoint(x: minX + lr, y: maxY - lr), radius: lr, startAngle: 90, endAngle: 180)
    p.line(to: NSPoint(x: minX, y: minY + lr))
    p.appendArc(
      withCenter: NSPoint(x: minX + lr, y: minY + lr), radius: lr, startAngle: 180, endAngle: 270)
    p.close()
    return p
  }

  private func drawInsideText(_ text: String, in rect: NSRect, alignRight: Bool) {
    let attrs: [NSAttributedString.Key: Any] = [
      .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold),
      .foregroundColor: NSColor.white,
    ]
    let size = (text as NSString).size(withAttributes: attrs)
    let x = alignRight ? rect.maxX - size.width - 7 : rect.minX + 8
    let y = rect.midY - size.height / 2
    (text as NSString).draw(at: NSPoint(x: x, y: y), withAttributes: attrs)
  }
}

/// Reusable virtualized NSTableCellView wrapping a single-column Style-3 session card.
@MainActor final class AISessionAdvisorCardCell: NSTableCellView {
  static let reuseID = NSUserInterfaceItemIdentifier("AISessionAdvisorCardCell")
  private let card = AISessionAdvisorCardView()

  override init(frame: NSRect) {
    super.init(frame: frame)
    card.translatesAutoresizingMaskIntoConstraints = false
    addSubview(card)
    NSLayoutConstraint.activate([
      card.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
      card.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
      card.topAnchor.constraint(equalTo: topAnchor, constant: 5),
      card.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5),
    ])
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  func configure(item: AISessionAdvisorItem, selected: Bool, onClick: @escaping () -> Void) {
    card.configure(item: item, selected: selected, onClick: onClick)
  }
}

/// Reusable Style-3 soft-porcelain card view (zero subview rebuilds on scroll/reuse!).
@MainActor final class AISessionAdvisorCardView: NSView {
  private var urgency: AISessionAdvisorUrgency = .ok
  private var isSelected = false
  private var onClick: (() -> Void)?
  private let gradientLayer = CAGradientLayer()
  private var trackingArea: NSTrackingArea?
  private var hovered = false { didSet { refreshSurface() } }

  private let cliDot = NSView()
  private let metaLabel = NSTextField(labelWithString: "")
  private let titleLabel = NSTextField(labelWithString: "")
  private let badge = AISessionAdvisorBadge(text: "", urgency: .ok)
  private let ctxLabel = NSTextField(labelWithString: "")
  private let stepLabel = NSTextField(labelWithString: "")
  private let stepHelp = AIAdvisorHelpIcon()
  private let contextBar = AISessionContextBarView()
  private let footLeft = NSTextField(labelWithString: "")
  private let footRight = NSTextField(labelWithString: "")
  private let footHelp = AIAdvisorHelpIcon()

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer?.addSublayer(gradientLayer)
    buildStaticHierarchy()
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  func configure(item: AISessionAdvisorItem, selected: Bool, onClick: @escaping () -> Void) {
    self.urgency = item.urgency
    self.isSelected = selected
    self.onClick = onClick

    cliDot.layer?.backgroundColor = AISessionAdvisorFormat.clientColor(item.cli).cgColor
    let timePart = item.lastSeen.isEmpty ? "" : " · \(item.lastSeen)"
    metaLabel.stringValue = "\(item.cli) · \(item.model)\(timePart)"
    titleLabel.stringValue = item.title
    badge.apply(text: item.badge, urgency: item.urgency)

    ctxLabel.stringValue =
      item.hasDoubleTier
      ? "上下文 \(item.ctxK)k / \(item.limitK)k 翻倍线"
      : "上下文 \(item.ctxK)k / 建议 \(item.limitK)k"
    let curCost = item.keepStepCost(1)
    let baseCost = item.baselineStepCost
    let ratio = baseCost > 0 ? curCost / baseCost : 1.0
    let curStr = AISessionAdvisorFormat.money(curCost)
    let baseStr = AISessionAdvisorFormat.money(baseCost)
    let multStr = ratio >= 10 ? "\(Int(ratio.rounded()))" : String(format: "%.1f", ratio)
    if !item.isMuted, ratio >= 1.35 {
      stepLabel.stringValue = "当前 \(curStr)/步 · 贵 \(multStr)×"
    } else if !item.isMuted, ratio <= 0.75 {
      let dropPct = max(1, Int(((1 - ratio) * 100).rounded()))
      stepLabel.stringValue = "当前 \(curStr)/步 · 降 \(dropPct)%"
    } else {
      stepLabel.stringValue = "当前 \(curStr)/步"
    }
    let stepColor =
      (item.ctxK > item.limitK && !item.isMuted)
      ? PaxTheme.DashboardColor.redLabel
      : (ratio <= 0.75 ? PaxTheme.DashboardColor.greenLabel : item.urgency.labelColor)
    stepLabel.textColor = stepColor
    stepHelp.configure(
      title: "当前单步输入成本",
      metric:
        ratio >= 1.35
        ? "\(curStr)/步（初期 \(baseStr)/步 · \(multStr)×）"
        : "\(curStr)/步（初期约 \(baseStr)/步）",
      note: "按本会话最新命中缓存的真实输入成本计算，与起步正常水位对比；倍数越高说明上下文负担越重。",
      accent: stepColor)

    contextBar.apply(
      ctxK: item.ctxK, limitK: item.limitK, urgency: item.urgency, isMuted: item.isMuted)
    let compactTag = item.compactOps > 0 ? " · 曾压缩 \(item.compactOps) 次" : ""
    footLeft.stringValue =
      "\(item.stepsSoFar) 步 · 已花 \(AISessionAdvisorFormat.money(item.spent))\(compactTag)"

    if item.isMuted {
      footRight.stringValue = "费用较低"
      footRight.textColor = PaxTheme.Color.textSecondary
      footHelp.isHidden = true
    } else if item.urgency == .info {
      footRight.stringValue = "剩余较少建议先做完"
      footRight.textColor = item.urgency.labelColor
      footHelp.isHidden = true
    } else if item.urgency == .ok {
      footRight.stringValue = item.isPositive ? item.badge : "无需调整"
      footRight.textColor = PaxTheme.DashboardColor.greenLabel
      footHelp.isHidden = true
    } else {
      footHelp.isHidden = false
      let c10 = AISessionAdvisorFormat.money(item.compactSavings10)
      let c20 = AISessionAdvisorFormat.money(item.compactSavings20)
      let r10 = AISessionAdvisorFormat.money(item.restartSavings10)
      let r20 = AISessionAdvisorFormat.money(item.restartSavings20)
      let s10 = AISessionAdvisorFormat.money(item.savings10())
      let s20 = AISessionAdvisorFormat.money(item.savings20())
      if item.group == .switchModel {
        footRight.stringValue = "换模型 10–20 步省 \(s10)–\(s20)"
        footHelp.configure(
          title: "切换低价模型 10–20 步预测",
          metric: "10 步省 \(s10) · 20 步省 \(s20)",
          note: "按切换后低价模型缓存读取单价估算，已扣除首次缓存重建费。",
          accent: PaxTheme.DashboardColor.amber)
      } else if item.group == .claudeTTL {
        footRight.stringValue = "改 1h 10–20 步省 \(s10)–\(s20)"
        footHelp.configure(
          title: "调整 Claude 缓存有效期预测",
          metric: "10 步省 \(s10) · 20 步省 \(s20)",
          note: "将主会话缓存从 5m 改为 1h 后，避免停顿触发整段上下文重复写入。",
          accent: PaxTheme.DashboardColor.amber)
      } else if item.hasBothCompactAndRestart {
        footRight.stringValue = "压缩省 \(c10)–\(c20) · 新开省 \(r10)–\(r20)"
        footHelp.configure(
          title: "后续 10–20 步省钱预测",
          metric: "压缩 \(c10)–\(c20) · 新开 \(r10)–\(r20)",
          note: "已按本会话真实增速计算，并扣除压缩摘要费或新开冷启动费。继续同一任务选压缩，换话题直接新开最省。",
          accent: PaxTheme.DashboardColor.green)
      } else {
        footRight.stringValue = "10–20 步省 \(s10)–\(s20)"
        footHelp.configure(
          title: "后续 10–20 步省钱预测",
          metric: "10 步省 \(s10) · 20 步省 \(s20)",
          note: "已按本会话真实增速计算，并扣除压缩摘要费或新开冷启动费。",
          accent: PaxTheme.DashboardColor.green)
      }
      footRight.textColor = PaxTheme.DashboardColor.greenLabel
    }
    refreshSurface()
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let trackingArea { removeTrackingArea(trackingArea) }
    let area = NSTrackingArea(
      rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
      owner: self)
    addTrackingArea(area)
    trackingArea = area
  }

  override func mouseEntered(with event: NSEvent) { hovered = true }
  override func mouseExited(with event: NSEvent) { hovered = false }

  override func layout() {
    super.layout()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    gradientLayer.frame = bounds
    gradientLayer.cornerRadius = 20
    CATransaction.commit()
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    refreshSurface()
  }

  private func refreshSurface() {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      layer?.cornerRadius = 20
      layer?.backgroundColor = PaxTheme.Color.card.cgColor

      if urgency == .critical || urgency == .warn || urgency == .info {
        gradientLayer.isHidden = false
        gradientLayer.colors = [urgency.softTint.cgColor, NSColor.clear.cgColor]
        gradientLayer.locations = [0.0, 0.52]
        gradientLayer.startPoint = CGPoint(x: 0.5, y: 1.0)
        gradientLayer.endPoint = CGPoint(x: 0.5, y: 0.0)
      } else {
        gradientLayer.isHidden = true
      }

      if isSelected {
        layer?.borderColor = urgency.selectedBorder.cgColor
        layer?.borderWidth = 1.5
        layer?.shadowColor = urgency.barColor.cgColor
        layer?.shadowOpacity = 0.22
        layer?.shadowRadius = 6
        layer?.shadowOffset = .zero
      } else {
        layer?.borderColor =
          (hovered
          ? PaxTheme.Color.textSecondary.withAlphaComponent(0.35)
          : PaxTheme.Color.cardBorder).cgColor
        layer?.borderWidth = 1
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.03
        layer?.shadowRadius = 3
        layer?.shadowOffset = NSSize(width: 0, height: -1)
      }
    }
  }

  private func buildStaticHierarchy() {
    cliDot.wantsLayer = true
    cliDot.layer?.cornerRadius = 3.5
    NSLayoutConstraint.activate([
      cliDot.widthAnchor.constraint(equalToConstant: 7),
      cliDot.heightAnchor.constraint(equalToConstant: 7),
    ])

    metaLabel.font = PaxTheme.Typography.label(size: 11)
    metaLabel.textColor = PaxTheme.Color.textSecondary
    metaLabel.lineBreakMode = .byTruncatingTail
    metaLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    titleLabel.font = PaxTheme.Typography.label(size: 13.5, weight: .semibold)
    titleLabel.textColor = PaxTheme.Color.text
    titleLabel.lineBreakMode = .byTruncatingTail
    titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    let metaRow = NSStackView(views: [cliDot, metaLabel])
    metaRow.orientation = .horizontal
    metaRow.alignment = .centerY
    metaRow.spacing = 6

    let leftHead = NSStackView(views: [metaRow, titleLabel])
    leftHead.orientation = .vertical
    leftHead.alignment = .leading
    leftHead.spacing = 3

    let topRow = NSStackView(views: [leftHead, NSView(), badge])
    topRow.orientation = .horizontal
    topRow.alignment = .top
    topRow.spacing = 8

    ctxLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
    ctxLabel.textColor = PaxTheme.Color.textSecondary
    stepLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
    let stepGroup = NSStackView(views: [stepLabel, stepHelp])
    stepGroup.orientation = .horizontal
    stepGroup.alignment = .centerY
    stepGroup.spacing = 4
    let barHead = NSStackView(views: [ctxLabel, NSView(), stepGroup])
    barHead.orientation = .horizontal
    barHead.alignment = .centerY

    let barBlock = NSStackView(views: [barHead, contextBar])
    barBlock.orientation = .vertical
    barBlock.spacing = 5
    barHead.widthAnchor.constraint(equalTo: barBlock.widthAnchor).isActive = true
    contextBar.widthAnchor.constraint(equalTo: barBlock.widthAnchor).isActive = true

    footLeft.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
    footLeft.textColor = PaxTheme.Color.textSecondary
    footLeft.lineBreakMode = .byTruncatingTail
    footLeft.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    footRight.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
    let footRightGroup = NSStackView(views: [footRight, footHelp])
    footRightGroup.orientation = .horizontal
    footRightGroup.alignment = .centerY
    footRightGroup.spacing = 4
    let footRow = NSStackView(views: [footLeft, NSView(), footRightGroup])
    footRow.orientation = .horizontal
    footRow.alignment = .centerY

    let stack = NSStackView(views: [topRow, barBlock, footRow])
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 8
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
      stack.topAnchor.constraint(equalTo: topAnchor, constant: 12),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
      topRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
      barBlock.widthAnchor.constraint(equalTo: stack.widthAnchor),
      footRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
    ])
  }
}

/// Reusable section header row inside the virtualized session table.
@MainActor final class AISessionAdvisorSectionCell: NSTableCellView {
  static let reuseID = NSUserInterfaceItemIdentifier("AISessionAdvisorSectionCell")
  private let dot = NSView()
  private let titleLabel = NSTextField(labelWithString: "")
  private let countLabel = NSTextField(labelWithString: "")
  private let hintLabel = NSTextField(labelWithString: "")

  override init(frame: NSRect) {
    super.init(frame: frame)
    dot.wantsLayer = true
    dot.layer?.cornerRadius = 4
    NSLayoutConstraint.activate([
      dot.widthAnchor.constraint(equalToConstant: 8),
      dot.heightAnchor.constraint(equalToConstant: 8),
    ])
    titleLabel.font = PaxTheme.Typography.label(size: 13, weight: .semibold)
    titleLabel.textColor = PaxTheme.Color.text
    countLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    countLabel.textColor = PaxTheme.Color.textSecondary
    hintLabel.font = PaxTheme.Typography.caption()
    hintLabel.textColor = PaxTheme.Color.textSecondary

    let row = NSStackView(views: [dot, titleLabel, countLabel, NSView(), hintLabel])
    row.orientation = .horizontal
    row.alignment = .centerY
    row.spacing = 6
    row.translatesAutoresizingMaskIntoConstraints = false
    addSubview(row)
    NSLayoutConstraint.activate([
      row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
      row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
      row.centerYAnchor.constraint(equalTo: centerYAnchor),
    ])
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  func configure(title: String, count: Int, active: Bool, hint: String) {
    dot.isHidden = !active
    dot.layer?.backgroundColor = PaxTheme.DashboardColor.green.cgColor
    titleLabel.stringValue = title
    titleLabel.textColor = active ? PaxTheme.Color.text : PaxTheme.Color.textSecondary
    countLabel.stringValue = "\(count)"
    hintLabel.stringValue = hint
  }
}
