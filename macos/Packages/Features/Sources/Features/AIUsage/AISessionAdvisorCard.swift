import AppKit
import PaxCore
import PaxUI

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

  func configure(
    item: AISessionAdvisorItem, selected: Bool, english: Bool = false,
    onClick: @escaping () -> Void
  ) {
    card.configure(item: item, selected: selected, english: english, onClick: onClick)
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

  func configure(
    item: AISessionAdvisorItem, selected: Bool, english: Bool = false,
    onClick: @escaping () -> Void
  ) {
    func t(_ zh: String, _ en: String) -> String { english ? en : zh }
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
      ? t(
        "上下文 \(item.ctxK)k / \(item.limitK)k 翻倍线", "Context \(item.ctxK)k / \(item.limitK)k 2× tier"
      )
      : t(
        "上下文 \(item.ctxK)k / 建议 \(item.limitK)k", "Context \(item.ctxK)k / \(item.limitK)k target")
    let curCost = item.keepStepCost(1)
    let baseCost = item.baselineStepCost
    let ratio = baseCost > 0 ? curCost / baseCost : 1.0
    let curStr = AISessionAdvisorFormat.money(curCost)
    let baseStr = AISessionAdvisorFormat.money(baseCost)
    let multStr = ratio >= 10 ? "\(Int(ratio.rounded()))" : String(format: "%.1f", ratio)
    if !item.isMuted, ratio >= 1.35 {
      stepLabel.stringValue =
        english ? "\(curStr)/step · \(multStr)×" : "当前 \(curStr)/步 · 贵 \(multStr)×"
    } else if !item.isMuted, ratio <= 0.75 {
      let dropPct = max(1, Int(((1 - ratio) * 100).rounded()))
      stepLabel.stringValue =
        english ? "\(curStr)/step · -\(dropPct)%" : "当前 \(curStr)/步 · 降 \(dropPct)%"
    } else {
      stepLabel.stringValue = english ? "\(curStr)/step" : "当前 \(curStr)/步"
    }
    let stepColor =
      (item.ctxK > item.limitK && !item.isMuted)
      ? PaxTheme.DashboardColor.redLabel
      : (ratio <= 0.75 ? PaxTheme.DashboardColor.greenLabel : item.urgency.labelColor)
    stepLabel.textColor = stepColor
    stepHelp.configure(
      title: t("当前单步输入成本", "Current Per-Step Input Cost"),
      metric:
        ratio >= 1.35
        ? t(
          "\(curStr)/步（初期 \(baseStr)/步 · \(multStr)×）",
          "\(curStr)/step (baseline \(baseStr) · \(multStr)×)")
        : t("\(curStr)/步（初期约 \(baseStr)/步）", "\(curStr)/step (baseline ~\(baseStr))"),
      note: t(
        "按本会话最新命中缓存的真实输入成本计算，与起步正常水位对比；倍数越高说明上下文负担越重。",
        "Based on the latest cached input cost compared to early-session baseline."),
      accent: stepColor)

    contextBar.apply(
      ctxK: item.ctxK, limitK: item.limitK, urgency: item.urgency, isMuted: item.isMuted)
    let compactTag =
      item.compactOps > 0
      ? (english ? " · Compacted \(item.compactOps)×" : " · 曾压缩 \(item.compactOps) 次") : ""
    footLeft.stringValue =
      english
      ? "\(item.stepsSoFar) steps · \(AISessionAdvisorFormat.money(item.spent)) spent\(compactTag)"
      : "\(item.stepsSoFar) 步 · 已花 \(AISessionAdvisorFormat.money(item.spent))\(compactTag)"

    if item.isMuted {
      footRight.stringValue = t("费用较低", "Low cost")
      footRight.textColor = PaxTheme.Color.textSecondary
      footHelp.isHidden = true
    } else if item.urgency == .info {
      footRight.stringValue = t("剩余较少建议先做完", "Finish first")
      footRight.textColor = item.urgency.labelColor
      footHelp.isHidden = true
    } else if item.urgency == .ok {
      footRight.stringValue = item.isPositive ? item.badge : t("无需调整", "No action needed")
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
        footRight.stringValue =
          english ? "Switch saves \(s10)–\(s20)" : "换模型 10–20 步省 \(s10)–\(s20)"
        footHelp.configure(
          title: t("切换低价模型 10–20 步预测", "Model Switch 10–20 Step Forecast"),
          metric: t("10 步省 \(s10) · 20 步省 \(s20)", "10 steps: \(s10) · 20 steps: \(s20)"),
          note: t(
            "按切换后低价模型缓存读取单价估算，已扣除首次缓存重建费。",
            "Estimated from the cheaper model's cache-read rate minus rebuild cost."),
          accent: PaxTheme.DashboardColor.amber)
      } else if item.group == .claudeTTL {
        footRight.stringValue =
          english ? "1h TTL saves \(s10)–\(s20)" : "改 1h 10–20 步省 \(s10)–\(s20)"
        footHelp.configure(
          title: t("调整 Claude 缓存有效期预测", "Claude 1h Cache TTL Forecast"),
          metric: t("10 步省 \(s10) · 20 步省 \(s20)", "10 steps: \(s10) · 20 steps: \(s20)"),
          note: t(
            "将主会话缓存从 5m 改为 1h 后，避免停顿触发整段上下文重复写入。",
            "Avoids full cache rewrites after short pauses over 5 minutes."),
          accent: PaxTheme.DashboardColor.amber)
      } else if item.hasBothCompactAndRestart {
        footRight.stringValue =
          english
          ? "Compact \(c10)–\(c20) · New \(r10)–\(r20)"
          : "压缩省 \(c10)–\(c20) · 新开省 \(r10)–\(r20)"
        footHelp.configure(
          title: t("后续 10–20 步省钱预测", "Next 10–20 Step Savings"),
          metric: t(
            "压缩 \(c10)–\(c20) · 新开 \(r10)–\(r20)", "Compact \(c10)–\(c20) · New \(r10)–\(r20)"),
          note: t(
            "已按本会话真实增速计算，并扣除压缩摘要费或新开冷启动费。继续同一任务选压缩，换话题直接新开最省。",
            "Net savings after compact summary or cold-start rebuild fees."),
          accent: PaxTheme.DashboardColor.green)
      } else {
        footRight.stringValue =
          english ? "Save \(s10)–\(s20) (10–20 steps)" : "10–20 步省 \(s10)–\(s20)"
        footHelp.configure(
          title: t("后续 10–20 步省钱预测", "Next 10–20 Step Savings"),
          metric: t("10 步省 \(s10) · 20 步省 \(s20)", "10 steps: \(s10) · 20 steps: \(s20)"),
          note: t(
            "已按本会话真实增速计算，并扣除压缩摘要费或新开冷启动费。",
            "Net savings after compact summary or cold-start rebuild fees."),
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
