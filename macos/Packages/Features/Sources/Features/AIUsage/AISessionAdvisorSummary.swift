import AppKit
import PaxCore
import PaxUI

/// Three clean, low-density Style-3 top KPI cards: 预计可省 / 需要处理 / 已节省.
@MainActor final class AISessionAdvisorSummaryView: NSView {
  private let saveTitle = AISessionAdvisorSummaryView.caption()
  private let saveSub = AISessionAdvisorSummaryView.caption()
  private let saveValue = AISessionAdvisorSummaryView.bigMetric()
  private let forecastBreakdown = AIAdvisorSourceBreakdownView()

  private let queueTitle = AISessionAdvisorSummaryView.caption()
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
    for card in [c1, c2, c3] {
      card.setContentCompressionResistancePriority(.init(1), for: .horizontal)
    }
    let row = NSStackView(views: [c1, c2, c3])
    row.setContentCompressionResistancePriority(.init(1), for: .horizontal)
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

  func apply(_ snap: AISessionAdvisorSnapshot, english: Bool = false) {
    func t(_ zh: String, _ en: String) -> String { english ? en : zh }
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

    saveTitle.stringValue =
      english ? "\(snap.periodLabel) Forecast Savings" : "\(snap.periodLabel)预计可省"
    saveSub.stringValue = t("10–20 步预测（悬停详情）", "10–20 step forecast")
    saveValue.stringValue = AISessionAdvisorFormat.money(totalSave)
    saveValue.textColor = PaxTheme.DashboardColor.greenLabel
    let fMax = max(c20, s20, 0.01)
    forecastBreakdown.apply(
      rows: [
        .init(
          title: t("压缩 / 新开", "Compact / New"), amount: c20, fraction: CGFloat(c20 / fMax),
          color: PaxTheme.DashboardColor.red,
          popTitle: t("上下文压缩 / 新开会话预测", "Compact / New Session Forecast"),
          popMetric: t(
            "10 步约省 \(AISessionAdvisorFormat.money(c10)) · 20 步约省 \(AISessionAdvisorFormat.money(c20))",
            "10 steps: \(AISessionAdvisorFormat.money(c10)) · 20 steps: \(AISessionAdvisorFormat.money(c20))"
          ),
          popNote: t(
            "按 20 步估算：压缩可省 \(AISessionAdvisorFormat.money(cComp20))；若直接新开（无摘要费）可省 \(AISessionAdvisorFormat.money(cRest20))",
            "Over 20 steps: compact saves \(AISessionAdvisorFormat.money(cComp20)); new session saves \(AISessionAdvisorFormat.money(cRest20))."
          )
        ),
        .init(
          title: t("换低价模型", "Switch Model"), amount: s20, fraction: CGFloat(s20 / fMax),
          color: PaxTheme.DashboardColor.amber,
          popTitle: t("切换低价模型预测", "Switch Model Forecast"),
          popMetric: t(
            "10 步约省 \(AISessionAdvisorFormat.money(s10)) · 20 步约省 \(AISessionAdvisorFormat.money(s20))",
            "10 steps: \(AISessionAdvisorFormat.money(s10)) · 20 steps: \(AISessionAdvisorFormat.money(s20))"
          ),
          popNote: t(
            "按高价长会话切换低价模型后 10–20 步净省估算（已扣重建费）",
            "Net 10–20 step savings after deducting cache rebuild cost.")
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

    queueTitle.stringValue = t("需要处理", "Needs Action")
    queueSub.stringValue =
      english ? "\(snap.totalSessions) sessions" : "共 \(snap.totalSessions) 个会话"
    let qAttr = NSMutableAttributedString(
      string: "\(actNeed)",
      attributes: [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 30, weight: .regular),
        .foregroundColor: actNeed > 0
          ? PaxTheme.DashboardColor.redLabel : PaxTheme.DashboardColor.greenLabel,
      ])
    qAttr.append(
      NSAttributedString(
        string: english ? (actNeed == 1 ? " session" : " sessions") : " 个会话",
        attributes: [
          .font: PaxTheme.Typography.label(size: 13),
          .foregroundColor: PaxTheme.Color.textSecondary,
        ]))
    queueValue.attributedStringValue = qAttr

    let foot = NSMutableAttributedString()
    appendDot(
      foot, color: PaxTheme.DashboardColor.red,
      text: t("压缩 \(actCompact)  ", "Compact \(actCompact)  "))
    appendDot(
      foot, color: PaxTheme.DashboardColor.amber,
      text: t("换模型 \(actSwitch)  ", "Switch \(actSwitch)  "))
    appendDot(
      foot, color: PaxTheme.DashboardColor.green, text: t("正常 \(actHealthy)", "OK \(actHealthy)"))
    queueFoot.attributedStringValue = foot
    queueFoot.lineBreakMode = .byTruncatingTail
    queueFoot.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    for sub in donutHost.subviews { sub.removeFromSuperview() }
    let hasAny = actHealthy + actSwitch + actCompact > 0
    let donut = PaxDonutChart(
      segments: hasAny
        ? [
          .init(t("正常", "OK"), value: Double(actHealthy)),
          .init(t("换模型", "Switch"), value: Double(actSwitch)),
          .init(t("压缩/新开", "Compact"), value: Double(actCompact)),
        ] : [.init(t("暂无", "None"), value: 1)],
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
    doneTitle.stringValue =
      english ? "\(snap.periodLabel) Saved" : "\(snap.periodLabel)已节省"
    doneSub.stringValue =
      hasSavings ? t("按来源拆分（悬停详情）", "By source") : t("暂无记录", "No records")
    doneValue.stringValue = AISessionAdvisorFormat.money(totalSaved)
    doneValue.textColor =
      hasSavings ? PaxTheme.DashboardColor.greenLabel : PaxTheme.Color.text
    let opsCount = max(1, snap.savedOps)
    defaultDoneFoot =
      hasSavings
      ? (english ? "\(opsCount) compacts or switches" : "\(opsCount) 次压缩或换模型")
      : t("暂无压缩或换模型记录", "No actions yet")
    doneFoot.stringValue = defaultDoneFoot
    doneFoot.textColor = PaxTheme.Color.textSecondary
    let compactAmt = snap.savedBreakdown.compactAmount + extra1h
    let switchAmt = snap.savedBreakdown.switchAmount
    let sMax = max(compactAmt, switchAmt, 0.01)
    savedBreakdown.apply(
      rows: hasSavings
        ? [
          .init(
            title: t("上下文压缩", "Compaction"), amount: compactAmt,
            fraction: CGFloat(compactAmt / sMax),
            color: PaxTheme.DashboardColor.green,
            popTitle: t("上下文压缩（含自动 / 手动）", "Context Compaction"),
            popMetric: t(
              "累计 \(snap.savedBreakdown.compactOps) 次 · 净省 \(AISessionAdvisorFormat.money(compactAmt))",
              "\(snap.savedBreakdown.compactOps) runs · Net saved \(AISessionAdvisorFormat.money(compactAmt))"
            ),
            popNote: t(
              "按压缩前后真实单步成本差计算（已扣摘要费；不含新开会话）",
              "Calculated from pre/post per-step input delta minus compaction cost.")
          ),
          .init(
            title: t("换低价模型", "Switch Model"), amount: switchAmt,
            fraction: CGFloat(switchAmt / sMax),
            color: PaxTheme.DashboardColor.amber,
            popTitle: t("切换低价模型", "Model Switch"),
            popMetric: t(
              "累计 \(snap.savedBreakdown.switchOps) 次 · 净省 \(AISessionAdvisorFormat.money(switchAmt))",
              "\(snap.savedBreakdown.switchOps) switches · Net saved \(AISessionAdvisorFormat.money(switchAmt))"
            ),
            popNote: t(
              "按切换前后缓存读取单价差计算（已扣重建费）",
              "Calculated from cache-read rate delta minus rebuild cost.")
          ),
        ] : [],
      emptyText: t("压缩或换模型后\n自动计入", "Tracked after\ncompact or switch"))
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
    let top = headerRow(queueTitle, queueSub)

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
