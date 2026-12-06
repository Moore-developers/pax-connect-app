import AppKit
import PaxCore
import PaxUI

/// Header, metric + chart visual body, and footer sharing uniform baselines across all 3 KPI cards.
@MainActor final class AILimitKpiCard: NSView {
  static let height: CGFloat = 124
  static let verticalInset: CGFloat = 12
  let title = PaxText.label("", font: PaxTheme.Typography.caption(), secondary: true)
  private let rightBadgeHost = NSView()
  private let value = PaxText.label(
    "", font: PaxTheme.Typography.metric(size: 26, weight: .regular))
  private let sub = PaxText.label("", font: PaxTheme.Typography.label(size: 11.5), secondary: true)
  private let evidenceHost = NSView()
  private let footerHost = NSView()

  init(evidenceWidth: CGFloat? = nil) {
    super.init(frame: .zero)
    let rule = AIUsageLayout.separator()
    for view in [title, rightBadgeHost, value, sub, evidenceHost, rule, footerHost] {
      view.translatesAutoresizingMaskIntoConstraints = false
      addSubview(view)
    }
    sub.lineBreakMode = .byTruncatingTail
    sub.maximumNumberOfLines = 1
    NSLayoutConstraint.activate([
      heightAnchor.constraint(equalToConstant: Self.height - Self.verticalInset * 2),
      title.topAnchor.constraint(equalTo: topAnchor),
      title.leadingAnchor.constraint(equalTo: leadingAnchor),
      rightBadgeHost.trailingAnchor.constraint(equalTo: trailingAnchor),
      rightBadgeHost.centerYAnchor.constraint(equalTo: title.centerYAnchor),
      value.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 5),
      value.leadingAnchor.constraint(equalTo: leadingAnchor),
      value.trailingAnchor.constraint(lessThanOrEqualTo: evidenceHost.leadingAnchor, constant: -8),
      sub.topAnchor.constraint(equalTo: value.bottomAnchor, constant: 3),
      sub.leadingAnchor.constraint(equalTo: leadingAnchor),
      sub.trailingAnchor.constraint(lessThanOrEqualTo: evidenceHost.leadingAnchor, constant: -8),
      evidenceHost.trailingAnchor.constraint(equalTo: trailingAnchor),
      evidenceHost.centerYAnchor.constraint(equalTo: value.bottomAnchor, constant: -2),
      evidenceHost.topAnchor.constraint(greaterThanOrEqualTo: title.bottomAnchor, constant: 3),
      evidenceHost.bottomAnchor.constraint(lessThanOrEqualTo: rule.topAnchor, constant: -3),
      rule.leadingAnchor.constraint(equalTo: leadingAnchor),
      rule.trailingAnchor.constraint(equalTo: trailingAnchor),
      rule.bottomAnchor.constraint(equalTo: footerHost.topAnchor, constant: -5),
      footerHost.heightAnchor.constraint(equalToConstant: 16),
      footerHost.leadingAnchor.constraint(equalTo: leadingAnchor),
      footerHost.trailingAnchor.constraint(equalTo: trailingAnchor),
      footerHost.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
    if let evidenceWidth {
      evidenceHost.widthAnchor.constraint(equalToConstant: evidenceWidth).isActive = true
    } else {
      evidenceHost.widthAnchor.constraint(equalToConstant: 112).isActive = true
    }
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  func apply(
    title: String, badge: NSView? = nil, value: String, unit: String = "", sub: String,
    attributedSub: NSAttributedString? = nil,
    color: NSColor? = nil, subColor: NSColor? = nil, evidence: NSView, footer: NSView
  ) {
    self.title.stringValue = title
    place(badge ?? NSView(), in: rightBadgeHost)
    let text = NSMutableAttributedString(
      string: value,
      attributes: [
        .font: PaxTheme.Typography.metric(size: 26, weight: .regular),
        .foregroundColor: color ?? PaxTheme.Color.text,
      ])
    if !unit.isEmpty {
      text.append(
        NSAttributedString(
          string: unit,
          attributes: [
            .font: PaxTheme.Typography.metric(size: 14, weight: .light),
            .foregroundColor: PaxTheme.Color.textSecondary,
          ]))
    }
    self.value.attributedStringValue = text
    self.value.toolTip = value + unit
    if let attributedSub {
      self.sub.attributedStringValue = attributedSub
    } else {
      self.sub.stringValue = sub
      self.sub.textColor = subColor ?? PaxTheme.Color.textSecondary
    }
    place(evidence, in: evidenceHost)
    place(footer, in: footerHost)
    setAccessibilityLabel(title)
  }

  private func place(_ content: NSView, in host: NSView) {
    for child in host.subviews { child.removeFromSuperview() }
    host.addSubview(content)
    content.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
      content.leadingAnchor.constraint(equalTo: host.leadingAnchor),
      content.trailingAnchor.constraint(equalTo: host.trailingAnchor),
      content.centerYAnchor.constraint(equalTo: host.centerYAnchor),
      content.topAnchor.constraint(greaterThanOrEqualTo: host.topAnchor),
      content.bottomAnchor.constraint(lessThanOrEqualTo: host.bottomAnchor),
    ])
  }
}

/// Top 3 equal-height KPI cards of v6: Normal Cache Share, Over/Rewrite Spend, Sessions (+ hover clients).
@MainActor final class AILimitSummaryStrip {
  let interfaceCopy: InterfaceCopyBindings
  var context: PresentationContext { interfaceCopy.context }

  let view: NSView
  let readout: AILimitReadout
  private let cards = [
    AILimitKpiCard(evidenceWidth: 64),
    AILimitKpiCard(evidenceWidth: 118),
    AILimitKpiCard(evidenceWidth: 114),
  ]
  private var latestSummary: AILimitSummary?
  private var latestRows: [AILimitListRow] = []

  init(interfaceCopy: InterfaceCopyBindings = InterfaceCopyBindings()) {
    self.interfaceCopy = interfaceCopy
    readout = AILimitReadout(interfaceCopy: interfaceCopy)

    let card0Surface = AIUsageLayout.card(
      cards[0], height: AILimitKpiCard.height, verticalInset: AILimitKpiCard.verticalInset)
    let card1Surface = AIUsageLayout.card(
      cards[1], height: AILimitKpiCard.height, verticalInset: AILimitKpiCard.verticalInset)
    var clientsProvider: (() -> NSView?)?
    let card2Surface = PaxHoverReadoutHost(
      AIUsageLayout.card(
        cards[2], height: AILimitKpiCard.height, verticalInset: AILimitKpiCard.verticalInset),
      readout: readout.hover
    ) {
      clientsProvider?()
    }

    for index in 0..<2 {
      let help = readout.help { context in
        (
          context.text(
            index == 0 ? "session_limits.v6.card1.title" : "session_limits.v6.card2.title"),
          context.text(
            index == 0 ? "session_limits.v6.card1.help" : "session_limits.v6.card2.help")
        )
      }
      cards[index].addSubview(help)
      help.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        help.leadingAnchor.constraint(
          equalTo: cards[index].title.trailingAnchor, constant: 6),
        help.centerYAnchor.constraint(equalTo: cards[index].title.centerYAnchor),
      ])
    }

    let row = NSStackView(views: [card0Surface, card1Surface, card2Surface])
    row.orientation = .horizontal
    row.distribution = .fillEqually
    row.spacing = PaxTheme.Spacing.regular
    row.setAccessibilityIdentifier("ai-session-limits-summary")
    view = row
    clientsProvider = { [weak self] in
      guard let self, let summary = self.latestSummary else { return nil }
      return AILimitActivityVisual.clientsPopover(
        summary, allRows: self.latestRows, context: self.context)
    }
  }

  func apply(all summary: AILimitSummary, allRows: [AILimitListRow], current: AILimitCurrent?) {
    latestSummary = summary
    latestRows = allRows
    applyCard1(summary)
    applyCard2(summary, allRows: allRows)
    applyCard3(summary, current: current)
  }

  private func applyCard1(_ summary: AILimitSummary) {
    let cb = summary.cacheBands
    let normal = cb[0].money.official
    let rewrite = cb[1].money.official
    let over = cb[2].money.official
    let total = normal + rewrite + over
    let pcts = AISessionLimitsMath.percents([normal, rewrite, over])
    let normalShare = total > 0 ? normal / total : nil
    let valueText =
      normalShare.map { String(format: "%.1f", $0 * 100) } ?? "—"
    let ring = PaxDonutChart(
      segments: [
        .init(context.text("session_limits.v6.status.normal"), value: normal),
        .init(context.text("session_limits.v6.status.rewrite"), value: rewrite),
        .init(context.text("session_limits.v6.status.over"), value: over),
      ],
      center: "",
      compact: true,
      colors: AILimitStyle.bandColors)
    ring.heightAnchor.constraint(equalToConstant: 46).isActive = true

    let legend = PaxSeriesLegend()
    legend.items = (0..<3).map {
      .init(
        "\(AILimitStyle.bandShortNames(context: context)[$0]) \(pcts[$0])%",
        color: AILimitStyle.bandColors[$0])
    }
    let reqBadge = PaxFeatureTag(
      context.text(
        "session_limits.8a9318fa01", ["arg0": AIUsageFormatting.count(summary.requests)]),
      tone: .neutral)
    if summary.unpriced > 0 {
      reqBadge.toolTip = context.text(
        "session_limits.50b58e4cfa", ["arg0": String(summary.unpriced)])
    }
    let costDelta =
      summary.days.count == 1
      ? Self.change(
        summary.input.official, from: summary.comparison?.input.official, context: context)
      : nil
    let rightFoot = PaxText.label(
      costDelta ?? "", font: PaxTheme.Typography.label(size: 11), secondary: true)
    let foot = AIUsageLayout.stack([legend, NSView(), rightFoot], vertical: false)
    foot.spacing = 4

    let color =
      normalShare.map {
        $0 >= 0.80
          ? PaxTheme.DashboardColor.greenLabel
          : $0 >= 0.50 ? PaxTheme.Color.amberLabel : PaxTheme.DashboardColor.redLabel
      }
    cards[0].apply(
      title: context.text("session_limits.v6.card1.title"),
      badge: reqBadge,
      value: valueText,
      unit: normalShare == nil ? "" : "%",
      sub: context.text(
        "session_limits.v6.card1.sub",
        [
          "normal": AILimitStyle.money(normal, precision: 2),
          "total": AILimitStyle.money(summary.input.official, precision: 2),
        ]),
      color: color,
      evidence: ring,
      footer: foot)
  }

  private func applyCard2(_ summary: AILimitSummary, allRows: [AILimitListRow]) {
    let cb = summary.cacheBands
    let rewrite = cb[1].money.official
    let over = cb[2].money.official
    let waste = over + rewrite
    let total = summary.input.official
    let shareText =
      total > 0 ? AIUsageFormatting.percent(waste / total) : "0%"
    let badge = PaxFeatureTag(
      context.text("session_limits.v6.card2.share", ["pct": shareText]),
      tone: .neutral)
    let ceiling = max(0.0001, max(over, rewrite))

    func compareRow(_ name: String, amount: Double, color: NSColor) -> NSView {
      let lbl = PaxText.label(name, font: PaxTheme.Typography.label(size: 11), secondary: true)
      let val = PaxText.label(
        AILimitStyle.money(amount, precision: 2), font: PaxTheme.Typography.label(size: 11))
      let head = AIUsageLayout.stack([lbl, NSView(), val], vertical: false)
      head.spacing = 4
      let bar = PaxShareBar(
        segments: [.init(name, value: amount)], colors: [color], total: ceiling)
      bar.heightAnchor.constraint(equalToConstant: 6).isActive = true
      let col = AIUsageLayout.stack([head, bar])
      col.spacing = 3
      return col
    }

    let bars = AIUsageLayout.stack([
      compareRow(
        context.text("session_limits.v6.status.over"), amount: over,
        color: AILimitStyle.bandColors[2]),
      compareRow(
        context.text("session_limits.v6.status.rewrite"), amount: rewrite,
        color: AILimitStyle.bandColors[1]),
    ])
    bars.spacing = 8

    let flagged = allRows.filter { $0.status == .over || $0.status == .rewrite }.count
    let footerText: String
    if waste > 0 {
      let sorted = allRows.map(\.problemCostOfficial).filter { $0 > 0 }.sorted(by: >)
      var acc = 0.0
      var top = 0
      for cost in sorted {
        acc += cost
        top += 1
        if acc >= waste * 0.80 { break }
      }
      footerText = context.text(
        "session_limits.v6.card2.top80",
        ["top": String(max(1, top)), "total": String(max(flagged, sorted.count))])
    } else {
      footerText = context.text("session_limits.v6.card2.clean_waste")
    }
    let foot = PaxText.label(footerText, font: PaxTheme.Typography.label(size: 11), secondary: true)

    cards[1].apply(
      title: context.text("session_limits.v6.card2.title"),
      badge: badge,
      value: AILimitStyle.money(waste, precision: 2),
      sub: context.text("session_limits.v6.card2.sub"),
      color: waste > 0 ? PaxTheme.DashboardColor.redLabel : PaxTheme.Color.textSecondary,
      evidence: bars,
      footer: foot)
  }

  private func applyCard3(_ summary: AILimitSummary, current: AILimitCurrent?) {
    let clientsBadge = PaxFeatureTag(
      context.text(
        "session_limits.v6.card3.clients_badge", ["count": String(summary.clients.count)]),
      tone: .neutral)
    let subText: String
    var attributedSub: NSAttributedString?
    if let current {
      let ctx = AILimitStyle.k(current.context)
      let text: String
      if let limit = current.limit {
        text = context.text(
          "session_limits.v6.card3.waterline", ["ctx": ctx, "limit": AILimitStyle.k(limit)])
      } else {
        text = context.text("session_limits.v6.card3.waterline_nolimit", ["ctx": ctx])
      }
      subText = text
      let dotColor = AILimitStyle.bandColors[min(2, max(0, current.band))]
      let composed = NSMutableAttributedString(
        string: "● ",
        attributes: [
          .font: PaxTheme.Typography.label(size: 8.5),
          .foregroundColor: dotColor,
          .baselineOffset: 1.0,
        ])
      composed.append(
        NSAttributedString(
          string: text,
          attributes: [
            .font: PaxTheme.Typography.label(size: 11.5),
            .foregroundColor: PaxTheme.Color.textSecondary,
          ]))
      attributedSub = composed
    } else {
      subText = context.text(
        "session_limits.8a9318fa01", ["arg0": AIUsageFormatting.count(summary.requests)])
    }

    let footLeft = PaxText.label("", font: PaxTheme.Typography.label(size: 11), secondary: true)
    if summary.problemSessions > 0 {
      let countStr = String(summary.problemSessions)
      let raw = context.text("session_limits.v6.card3.problems", ["count": countStr])
      let composed = NSMutableAttributedString(
        string: raw,
        attributes: [
          .font: PaxTheme.Typography.label(size: 11),
          .foregroundColor: PaxTheme.Color.textSecondary,
        ])
      let range = (raw as NSString).range(of: countStr)
      if range.location != NSNotFound {
        composed.addAttributes(
          [
            .font: PaxTheme.Typography.label(size: 11, weight: .semibold),
            .foregroundColor: PaxTheme.DashboardColor.redLabel,
          ], range: range)
      }
      footLeft.attributedStringValue = composed
    } else {
      footLeft.stringValue = context.text("session_limits.v6.card3.no_problems")
    }
    let foot = AIUsageLayout.stack([footLeft, NSView()], vertical: false)
    foot.spacing = 4

    cards[2].apply(
      title: context.text("session_limits.v6.card3.title"),
      badge: clientsBadge,
      value: String(summary.sessions),
      unit: context.language == .chinese ? " 个" : "",
      sub: subText,
      attributedSub: attributedSub,
      evidence: AILimitActivityVisual.sparkBars(
        days: summary.days, observed: summary.observedThrough, context: context),
      footer: foot)
  }

  static func change(_ value: Double, from base: Double?, context: PresentationContext = .chinese)
    -> String?
  {
    guard let base, base > 0 else { return nil }
    let delta = (value / base - 1) * 100
    if abs(delta) < 0.05 { return context.text("session_limits.557a26fc6a") }
    let number =
      abs(delta) < 1 ? String(format: "%.1f", abs(delta)) : String(format: "%.0f", abs(delta))
    return context.text("session_limits.61e91c81b3") + (delta > 0 ? "↑" : "↓") + number + "%"
  }
}
