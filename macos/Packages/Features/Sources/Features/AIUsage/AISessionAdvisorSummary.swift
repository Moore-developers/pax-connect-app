import AppKit
import PaxCore
import PaxUI

/// Three clean, low-density Style-3 top KPI cards: 预计可省 / 需要处理 / 已节省.
@MainActor final class AISessionAdvisorSummaryView: NSView {
  private let saveTitle = AISessionAdvisorSummaryView.caption()
  private let saveSub = AISessionAdvisorSummaryView.caption()
  private let saveValue = AISessionAdvisorSummaryView.bigMetric()
  private let forecastBreakdown = AIAdvisorSourceBreakdownView()

  private let queueSub = AISessionAdvisorSummaryView.caption()
  private let queueValue = NSTextField(labelWithString: "")
  private let queueFoot = NSTextField(labelWithString: "")
  private let donutHost = NSView()

  private let doneTitle = AISessionAdvisorSummaryView.caption()
  private let doneSub = AISessionAdvisorSummaryView.caption()
  private let doneValue = AISessionAdvisorSummaryView.bigMetric()
  private let doneFoot = AISessionAdvisorSummaryView.caption()
  private let savedBreakdown = AIAdvisorSourceBreakdownView()
  private var defaultDoneFoot = ""

  override init(frame: NSRect) {
    super.init(frame: frame)
    let c1 = makeSaveCard()
    let c2 = makeQueueCard()
    let c3 = makeDoneCard()
    let row = NSStackView(views: [c1, c2, c3])
    row.orientation = .horizontal
    row.distribution = .fillEqually
    row.spacing = PaxTheme.Spacing.medium
    row.translatesAutoresizingMaskIntoConstraints = false
    addSubview(row)
    NSLayoutConstraint.activate([
      row.leadingAnchor.constraint(equalTo: leadingAnchor),
      row.trailingAnchor.constraint(equalTo: trailingAnchor),
      row.topAnchor.constraint(equalTo: topAnchor),
      row.bottomAnchor.constraint(equalTo: bottomAnchor),
      heightAnchor.constraint(equalToConstant: 112),
    ])
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  func apply(_ snap: AISessionAdvisorSnapshot) {
    var compact10 = 0.0
    var compact20 = 0.0
    var compactOnly20 = 0.0
    var restartOnly20 = 0.0
    var switch10 = 0.0
    var switch20 = 0.0
    for item in snap.items
    where !item.isMuted && !item.isPositive && item.urgency != .ok
      && item.urgency != .info
    {
      if item.group == .switchModel {
        switch10 += item.savings10()
        switch20 += item.savings20()
      } else {
        compact10 += item.savings10()
        compact20 += item.savings20()
        compactOnly20 += item.compactSavings20
        restartOnly20 += item.restartSavings20
      }
    }
    let m = snap.saveMultiplier
    let c10 = compact10 * m
    let c20 = compact20 * m
    let cComp20 = compactOnly20 * m
    let cRest20 = restartOnly20 * m
    let s10 = switch10 * m
    let s20 = switch20 * m
    let totalSave = c20 + s20

    saveTitle.stringValue = "\(snap.periodLabel)预计可省"
    saveSub.stringValue = "10–20 步预测（悬停详情）"
    saveValue.stringValue = AISessionAdvisorFormat.money(totalSave)
    saveValue.textColor = PaxTheme.DashboardColor.greenLabel
    let fMax = max(c20, s20, 0.01)
    forecastBreakdown.apply(
      rows: [
        .init(
          title: "压缩 / 新开", amount: c20, fraction: CGFloat(c20 / fMax),
          color: PaxTheme.DashboardColor.red,
          popTitle: "上下文压缩 / 新开会话预测",
          popMetric:
            "10 步约省 \(AISessionAdvisorFormat.money(c10)) · 20 步约省 \(AISessionAdvisorFormat.money(c20))",
          popNote:
            "按 20 步估算：压缩可省 \(AISessionAdvisorFormat.money(cComp20))；若直接新开（无摘要费）可省 \(AISessionAdvisorFormat.money(cRest20))"
        ),
        .init(
          title: "换低价模型", amount: s20, fraction: CGFloat(s20 / fMax),
          color: PaxTheme.DashboardColor.amber,
          popTitle: "切换低价模型预测",
          popMetric:
            "10 步约省 \(AISessionAdvisorFormat.money(s10)) · 20 步约省 \(AISessionAdvisorFormat.money(s20))",
          popNote: "按高价长会话切换低价模型后 10–20 步净省估算（已扣重建费）"
        ),
      ],
      emptyText: nil)

    let liveCompact = snap.items.filter {
      $0.group == .compact || $0.group == .claudeTTL
    }.count
    let liveSwitch = snap.items.filter { $0.group == .switchModel }.count
    let mult = snap.saveMultiplier > 1.0 ? snap.saveMultiplier * 0.42 : 1.0
    let actCompact = Int((Double(liveCompact) * mult).rounded())
    let actSwitch = Int((Double(liveSwitch) * mult).rounded())
    let actHealthy = max(0, snap.totalSessions - actCompact - actSwitch)
    let actNeed = actCompact + actSwitch

    queueSub.stringValue = "共 \(snap.totalSessions) 个会话"
    let qAttr = NSMutableAttributedString(
      string: "\(actNeed)",
      attributes: [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 30, weight: .regular),
        .foregroundColor: actNeed > 0
          ? PaxTheme.DashboardColor.redLabel : PaxTheme.DashboardColor.greenLabel,
      ])
    qAttr.append(
      NSAttributedString(
        string: " 个会话",
        attributes: [
          .font: PaxTheme.Typography.label(size: 13),
          .foregroundColor: PaxTheme.Color.textSecondary,
        ]))
    queueValue.attributedStringValue = qAttr

    let foot = NSMutableAttributedString()
    appendDot(foot, color: PaxTheme.DashboardColor.red, text: "压缩 \(actCompact)  ")
    appendDot(foot, color: PaxTheme.DashboardColor.amber, text: "换模型 \(actSwitch)  ")
    appendDot(foot, color: PaxTheme.DashboardColor.green, text: "正常 \(actHealthy)")
    queueFoot.attributedStringValue = foot
    queueFoot.lineBreakMode = .byTruncatingTail
    queueFoot.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    for sub in donutHost.subviews { sub.removeFromSuperview() }
    let hasAny = actHealthy + actSwitch + actCompact > 0
    let donut = PaxDonutChart(
      segments: hasAny
        ? [
          .init("正常", value: Double(actHealthy)),
          .init("换模型", value: Double(actSwitch)),
          .init("压缩/新开", value: Double(actCompact)),
        ] : [.init("暂无", value: 1)],
      center: "", compact: true,
      colors: hasAny
        ? [
          PaxTheme.DashboardColor.green, PaxTheme.DashboardColor.amber, PaxTheme.DashboardColor.red,
        ] : [PaxTheme.Color.cardBorder])
    donut.translatesAutoresizingMaskIntoConstraints = false
    donutHost.addSubview(donut)
    NSLayoutConstraint.activate([
      donut.leadingAnchor.constraint(equalTo: donutHost.leadingAnchor),
      donut.trailingAnchor.constraint(equalTo: donutHost.trailingAnchor),
      donut.topAnchor.constraint(equalTo: donutHost.topAnchor),
      donut.bottomAnchor.constraint(equalTo: donutHost.bottomAnchor),
    ])

    let extra1h =
      snap.claudeConfig.isMainOneHour && snap.savedOps > 0
      ? 1.18 * (snap.isToday ? 1.0 : snap.saveMultiplier * 0.5) : 0
    let totalSaved = snap.savedAlready + extra1h
    let hasSavings = totalSaved > 0.005
    doneTitle.stringValue = "\(snap.periodLabel)已节省"
    doneSub.stringValue = hasSavings ? "按来源拆分（悬停详情）" : "暂无记录"
    doneValue.stringValue = AISessionAdvisorFormat.money(totalSaved)
    doneValue.textColor =
      hasSavings ? PaxTheme.DashboardColor.greenLabel : PaxTheme.Color.text
    defaultDoneFoot =
      hasSavings ? "\(max(1, snap.savedOps)) 次压缩或换模型" : "暂无压缩或换模型记录"
    doneFoot.stringValue = defaultDoneFoot
    doneFoot.textColor = PaxTheme.Color.textSecondary
    let compactAmt = snap.savedBreakdown.compactAmount + extra1h
    let switchAmt = snap.savedBreakdown.switchAmount
    let sMax = max(compactAmt, switchAmt, 0.01)
    savedBreakdown.apply(
      rows: hasSavings
        ? [
          .init(
            title: "上下文压缩", amount: compactAmt, fraction: CGFloat(compactAmt / sMax),
            color: PaxTheme.DashboardColor.green,
            popTitle: "上下文压缩（含自动 / 手动）",
            popMetric:
              "累计 \(snap.savedBreakdown.compactOps) 次 · 净省 \(AISessionAdvisorFormat.money(compactAmt))",
            popNote: "按压缩前后真实单步成本差计算（已扣摘要费；不含新开会话）"
          ),
          .init(
            title: "换低价模型", amount: switchAmt, fraction: CGFloat(switchAmt / sMax),
            color: PaxTheme.DashboardColor.amber,
            popTitle: "切换低价模型",
            popMetric:
              "累计 \(snap.savedBreakdown.switchOps) 次 · 净省 \(AISessionAdvisorFormat.money(switchAmt))",
            popNote: "按切换前后缓存读取单价差计算（已扣重建费）"
          ),
        ] : [],
      emptyText: "压缩或换模型后\n自动计入")
  }

  private func makeSaveCard() -> NSView {
    let card = AISessionAdvisorSurfaceCard(radius: 24)
    let top = headerRow(saveTitle, saveSub)

    let mid = NSStackView(views: [saveValue, NSView(), forecastBreakdown])
    mid.orientation = .horizontal
    mid.alignment = .centerY

    return wrapCard(card, top: top, bottom: mid)
  }

  private func makeQueueCard() -> NSView {
    let card = AISessionAdvisorSurfaceCard(radius: 24)
    let top = headerRow(Self.caption("需要处理"), queueSub)

    let left = NSStackView(views: [queueValue, queueFoot])
    left.orientation = .vertical
    left.alignment = .leading
    left.spacing = 6

    donutHost.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
      donutHost.widthAnchor.constraint(equalToConstant: 46),
      donutHost.heightAnchor.constraint(equalToConstant: 46),
    ])

    let mid = NSStackView(views: [left, NSView(), donutHost])
    mid.orientation = .horizontal
    mid.alignment = .centerY

    return wrapCard(card, top: top, bottom: mid)
  }

  private func makeDoneCard() -> NSView {
    let card = AISessionAdvisorSurfaceCard(radius: 24)
    let top = headerRow(doneTitle, doneSub)

    let left = NSStackView(views: [doneValue, doneFoot])
    left.orientation = .vertical
    left.alignment = .leading
    left.spacing = 6

    let mid = NSStackView(views: [left, NSView(), savedBreakdown])
    mid.orientation = .horizontal
    mid.alignment = .centerY

    return wrapCard(card, top: top, bottom: mid)
  }

  private func wrapCard(_ card: AISessionAdvisorSurfaceCard, top: NSView, bottom: NSView) -> NSView
  {
    let stack = NSStackView(views: [top, bottom])
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.distribution = .equalSpacing
    stack.translatesAutoresizingMaskIntoConstraints = false
    card.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 18),
      stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -18),
      stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 14),
      stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -14),
      top.widthAnchor.constraint(equalTo: stack.widthAnchor),
      bottom.widthAnchor.constraint(equalTo: stack.widthAnchor),
    ])
    return card
  }

  private func headerRow(_ left: NSTextField, _ right: NSTextField) -> NSView {
    let row = NSStackView(views: [left, NSView(), right])
    row.orientation = .horizontal
    row.alignment = .centerY
    return row
  }

  private func appendDot(_ attr: NSMutableAttributedString, color: NSColor, text: String) {
    attr.append(
      NSAttributedString(
        string: "● ",
        attributes: [.font: NSFont.systemFont(ofSize: 8), .foregroundColor: color]))
    attr.append(
      NSAttributedString(
        string: text,
        attributes: [
          .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular),
          .foregroundColor: PaxTheme.Color.textSecondary,
        ]))
  }

  private static func caption(_ text: String = "") -> NSTextField {
    let f = NSTextField(labelWithString: text)
    f.font = PaxTheme.Typography.caption()
    f.textColor = PaxTheme.Color.textSecondary
    f.lineBreakMode = .byTruncatingTail
    f.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    return f
  }

  private static func bigMetric() -> NSTextField {
    let f = NSTextField(labelWithString: "")
    f.font = NSFont.monospacedDigitSystemFont(ofSize: 30, weight: .regular)
    return f
  }
}

private final class AIAdvisorThinBar: NSView {
  var fraction: CGFloat = 0 { didSet { needsDisplay = true } }
  private let color: NSColor

  init(color: NSColor) {
    self.color = color
    super.init(frame: .zero)
    heightAnchor.constraint(equalToConstant: 5).isActive = true
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  override func draw(_ dirtyRect: NSRect) {
    let r = bounds.height / 2
    PaxTheme.Color.cardBorder.withAlphaComponent(0.55).setFill()
    NSBezierPath(roundedRect: bounds, xRadius: r, yRadius: r).fill()
    let w = max(r * 2, bounds.width * min(1, max(0, fraction)))
    color.setFill()
    NSBezierPath(
      roundedRect: NSRect(x: 0, y: 0, width: w, height: bounds.height), xRadius: r, yRadius: r
    ).fill()
  }
}

/// Reusable Card 1 / Card 3 right-hand breakdown list with native floating hover popover.
@MainActor private final class AIAdvisorSourceBreakdownView: NSView {
  struct RowItem {
    let title: String
    let amount: Double
    let fraction: CGFloat
    let color: NSColor
    let popTitle: String
    let popMetric: String
    let popNote: String
  }

  private let stack = NSStackView()
  private var popover: AIAdvisorHoverPopover { .shared }

  override init(frame: NSRect) {
    super.init(frame: frame)
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 6
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    let breakdownW = widthAnchor.constraint(equalToConstant: 128)
    breakdownW.priority = .init(750)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor),
      stack.topAnchor.constraint(equalTo: topAnchor),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor),
      breakdownW,
    ])
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    super.viewWillMove(toWindow: newWindow)
    if newWindow == nil { popover.close() }
  }

  func apply(rows: [RowItem], emptyText: String?) {
    popover.close()
    for sub in stack.arrangedSubviews {
      stack.removeArrangedSubview(sub)
      sub.removeFromSuperview()
    }
    guard !rows.isEmpty else {
      if let emptyText {
        let empty = NSTextField(wrappingLabelWithString: emptyText)
        empty.font = PaxTheme.Typography.label(size: 11)
        empty.textColor = PaxTheme.Color.textSecondary.withAlphaComponent(0.75)
        empty.alignment = .right
        stack.alignment = .trailing
        stack.addArrangedSubview(empty)
        empty.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
      }
      return
    }
    stack.alignment = .leading
    for item in rows {
      let row = AIAdvisorSavedSourceRow(
        title: item.title, amount: item.amount, fraction: item.fraction, color: item.color
      ) { [weak self] sourceView, hovering in
        guard let self else { return }
        if hovering {
          self.popover.show(
            title: item.popTitle, metric: item.popMetric, note: item.popNote,
            accent: item.color, from: sourceView)
        } else {
          self.popover.close(from: sourceView)
        }
      }
      stack.addArrangedSubview(row)
      row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }
  }
}

@MainActor private final class AIAdvisorSavedSourceRow: NSView {
  private let onHover: (NSView, Bool) -> Void
  private var tracking: NSTrackingArea?
  private var hovered = false { didSet { refreshHighlight() } }

  init(
    title: String, amount: Double, fraction: CGFloat, color: NSColor,
    onHover: @escaping (NSView, Bool) -> Void
  ) {
    self.onHover = onHover
    super.init(frame: .zero)
    wantsLayer = true
    layer?.cornerRadius = 4

    let name = NSTextField(labelWithString: title)
    name.font = PaxTheme.Typography.label(size: 11)
    name.textColor = PaxTheme.Color.textSecondary
    name.lineBreakMode = .byTruncatingTail
    name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    let val = NSTextField(labelWithString: AISessionAdvisorFormat.money(amount))
    val.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
    val.textColor = PaxTheme.Color.text
    val.setContentHuggingPriority(.required, for: .horizontal)

    let bar = AIAdvisorThinBar(color: color)
    bar.fraction = amount > 0.005 ? max(0.12, fraction) : 0

    let head = NSStackView(views: [name, NSView(), val])
    head.orientation = .horizontal
    head.alignment = .centerY
    head.spacing = 4

    let vStack = NSStackView(views: [head, bar])
    vStack.orientation = .vertical
    vStack.spacing = 3
    vStack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(vStack)
    NSLayoutConstraint.activate([
      vStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 3),
      vStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -3),
      vStack.topAnchor.constraint(equalTo: topAnchor, constant: 1),
      vStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1),
      head.widthAnchor.constraint(equalTo: vStack.widthAnchor),
      bar.widthAnchor.constraint(equalTo: vStack.widthAnchor),
    ])
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    let area = NSTrackingArea(
      rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
      owner: self)
    addTrackingArea(area)
    tracking = area
  }

  override func mouseEntered(with event: NSEvent) {
    hovered = true
    onHover(self, true)
  }

  override func mouseExited(with event: NSEvent) {
    hovered = false
    onHover(self, false)
  }

  private func refreshHighlight() {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      layer?.backgroundColor =
        hovered ? PaxTheme.Color.sidebar.cgColor : NSColor.clear.cgColor
    }
  }
}

/// Shared Style-3 porcelain card container with adaptive PaxTheme surface & border.
final class AISessionAdvisorSurfaceCard: NSView {
  private let radius: CGFloat
  private let soft: Bool

  init(radius: CGFloat = 24, soft: Bool = false) {
    self.radius = radius
    self.soft = soft
    super.init(frame: .zero)
    wantsLayer = true
    refreshAppearance()
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    refreshAppearance()
  }

  private func refreshAppearance() {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      layer?.backgroundColor =
        (soft ? PaxTheme.Color.sidebar.withAlphaComponent(0.6) : PaxTheme.Color.card).cgColor
      layer?.borderColor = PaxTheme.Color.cardBorder.cgColor
      layer?.borderWidth = 1
      layer?.cornerRadius = radius
      layer?.shadowColor = NSColor.black.cgColor
      layer?.shadowOpacity = soft ? 0 : 0.035
      layer?.shadowRadius = soft ? 0 : 4
      layer?.shadowOffset = NSSize(width: 0, height: -1)
    }
  }
}
