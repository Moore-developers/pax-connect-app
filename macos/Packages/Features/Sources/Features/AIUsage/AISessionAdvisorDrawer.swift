import AppKit
import PaxCore
import PaxUI

/// Right-hand Style-3 detail card uniting Figure 1's 4-option comparison list,
/// read-only Claude config status banner, live-linked future fork chart, and key milestones.
@MainActor final class AISessionAdvisorDrawerView: NSView {
  private let container = AISessionAdvisorSurfaceCard(radius: 24)
  private let stack = NSStackView()

  private var currentItem: AISessionAdvisorItem?
  private var currentClaudeConfig = AISessionClaudeConfig.detectLocal()
  private var isEnglish = false
  private var horizon = 10
  private var plottedOptionKey: String?

  override init(frame: NSRect) {
    super.init(frame: frame)
    container.translatesAutoresizingMaskIntoConstraints = false
    addSubview(container)

    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 14
    stack.translatesAutoresizingMaskIntoConstraints = false
    container.addSubview(stack)

    NSLayoutConstraint.activate([
      container.leadingAnchor.constraint(equalTo: leadingAnchor),
      container.trailingAnchor.constraint(equalTo: trailingAnchor),
      container.topAnchor.constraint(equalTo: topAnchor),
      container.bottomAnchor.constraint(equalTo: bottomAnchor),
      stack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 18),
      stack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -18),
      stack.topAnchor.constraint(equalTo: container.topAnchor, constant: 18),
      stack.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -18),
    ])
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  func apply(
    item: AISessionAdvisorItem, claudeConfig: AISessionClaudeConfig, resetHorizon: Bool,
    english: Bool = false
  ) {
    currentItem = item
    currentClaudeConfig = claudeConfig
    isEnglish = english
    if resetHorizon {
      horizon = item.defaultHorizon
      plottedOptionKey = nil
    }
    rebuild()
  }

  private func t(_ zh: String, _ en: String) -> String { isEnglish ? en : zh }

  private func rebuild() {
    for sub in stack.arrangedSubviews {
      stack.removeArrangedSubview(sub)
      sub.removeFromSuperview()
    }
    guard let item = currentItem else { return }

    // 1. Header
    let header = makeHeader(item)
    addFullWidth(header)

    // 2. Verdict box
    let verdict = makeVerdictBox(item)
    addFullWidth(verdict)

    // 3. Read-only auto-detected Claude config banner (only on Claude TTL cases)
    if let pause = item.claudePauseMinutes {
      let banner = makeClaudeConfigBanner(pauseMinutes: pause, config: currentClaudeConfig)
      addFullWidth(banner)
    }

    // 4. Horizon switcher + 4-option comparison rows (live-linked!)
    let keepCum = item.keepCumulative(steps: horizon)
    let keepEnd = keepCum[horizon]
    let activeOpt =
      item.options.first(where: { $0.key == plottedOptionKey }) ?? item.recommendedOption

    let optBlock = makeOptionsSection(
      item: item, keepCum: keepCum, keepEnd: keepEnd, activeOpt: activeOpt)
    addFullWidth(optBlock)

    // 5. Live-linked Fork Chart card
    let forkBlock = makeForkSection(item: item, keepCum: keepCum, activeOpt: activeOpt)
    addFullWidth(forkBlock)

    // 6. Key Milestones
    let sep = NSBox()
    sep.boxType = .separator
    addFullWidth(sep)
    let milestones = makeMilestonesSection(item)
    addFullWidth(milestones)
  }

  private func addFullWidth(_ view: NSView) {
    stack.addArrangedSubview(view)
    view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
  }

  private func makeHeader(_ item: AISessionAdvisorItem) -> NSView {
    let dot = makeDot(AISessionAdvisorFormat.clientColor(item.cli), size: 7)
    let meta = NSTextField(
      labelWithString: isEnglish
        ? "\(item.cli) · \(item.model) · \(item.stepsSoFar) steps"
        : "\(item.cli) · \(item.model) · \(item.stepsSoFar) 步")
    meta.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
    meta.textColor = PaxTheme.Color.textSecondary
    meta.lineBreakMode = .byTruncatingTail
    meta.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    let metaRow = NSStackView(views: [dot, meta])
    metaRow.orientation = .horizontal
    metaRow.alignment = .centerY
    metaRow.spacing = 6

    let title = NSTextField(labelWithString: item.title)
    title.font = PaxTheme.Typography.label(size: 16, weight: .semibold)
    title.textColor = PaxTheme.Color.text
    title.lineBreakMode = .byTruncatingTail
    title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    let left = NSStackView(views: [metaRow, title])
    left.orientation = .vertical
    left.alignment = .leading
    left.spacing = 3

    let badge = AISessionAdvisorBadge(text: item.badge, urgency: item.urgency)
    let row = NSStackView(views: [left, NSView(), badge])
    row.orientation = .horizontal
    row.alignment = .top
    row.spacing = 8
    return row
  }

  private func makeVerdictBox(_ item: AISessionAdvisorItem) -> NSView {
    let box = AISessionAdvisorSurfaceCard(radius: 14, soft: true)
    let facts: [AISessionAdvisorFact] =
      item.verdictFacts.isEmpty
      ? [
        .init(label: t("当前", "Now"), text: item.verdictBold, emphasize: true),
        .init(label: t("建议", "Tip"), text: item.verdictSub, emphasize: false),
      ]
      : item.verdictFacts

    var rows: [NSView] = []
    for fact in facts {
      let tag = NSTextField(labelWithString: fact.label)
      tag.font = PaxTheme.Typography.label(size: 11.5, weight: .semibold)
      tag.textColor = PaxTheme.Color.textSecondary
      tag.setContentHuggingPriority(.required, for: .horizontal)
      tag.setContentCompressionResistancePriority(.required, for: .horizontal)
      tag.widthAnchor.constraint(equalToConstant: 32).isActive = true

      let val = NSTextField(wrappingLabelWithString: fact.text)
      val.font = NSFont.monospacedDigitSystemFont(
        ofSize: 12, weight: fact.emphasize ? .semibold : .regular)
      val.textColor = fact.emphasize ? PaxTheme.Color.text : PaxTheme.Color.textSecondary
      val.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

      let r = NSStackView(views: [tag, val])
      r.orientation = .horizontal
      r.alignment = .firstBaseline
      r.spacing = 8
      rows.append(r)
    }

    let s = NSStackView(views: rows)
    s.orientation = .vertical
    s.alignment = .leading
    s.spacing = 6
    s.translatesAutoresizingMaskIntoConstraints = false
    box.addSubview(s)
    NSLayoutConstraint.activate([
      s.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 14),
      s.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -14),
      s.topAnchor.constraint(equalTo: box.topAnchor, constant: 12),
      s.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -12),
    ])
    for r in rows {
      r.widthAnchor.constraint(equalTo: s.widthAnchor).isActive = true
    }
    return box
  }

  private func makeClaudeConfigBanner(pauseMinutes: Int, config: AISessionClaudeConfig) -> NSView {
    let is1h = config.isMainOneHour
    let urgency: AISessionAdvisorUrgency = is1h ? .ok : .warn
    let box = AIAdvisorTintedBanner(urgency: urgency)

    let titleStr: String
    switch config.status {
    case .loaded(let path, _):
      titleStr =
        is1h
        ? t("已读取 \(path)：主会话 1 小时 · 子代理 5 分钟", "Read \(path): Main 1h · Subagents 5m")
        : t("已读取 \(path)：主会话 5 分钟 · 子代理 5 分钟", "Read \(path): Main 5m · Subagents 5m")
    case .notFound:
      titleStr = t(
        "未检测到 Claude 配置文件，按默认 5 分钟缓存判断",
        "No Claude config found — assuming default 5m cache")
    }
    let subStr =
      is1h
      ? t(
        "当前按 1 小时主会话缓存口径判断（本次间隔 \(pauseMinutes) 分钟\(pauseMinutes > 60 ? "，已超过 1 小时" : "，未超过有效期")）。",
        "Evaluated under 1h main cache TTL (\(pauseMinutes)m pause — \(pauseMinutes > 60 ? "past 1h window" : "still cached"))."
      )
      : t(
        "建议在 Claude 配置中将主会话调整为 1 小时缓存（子代理保持 5 分钟），修改后下次切回前台会自动识别。",
        "Set Claude main session cache TTL to 1h (keep subagents at 5m); Pax detects updates automatically."
      )

    let t = NSTextField(wrappingLabelWithString: titleStr)
    t.font = PaxTheme.Typography.label(size: 11.5, weight: .semibold)
    t.textColor = urgency.labelColor
    let sub = NSTextField(wrappingLabelWithString: subStr)
    sub.font = PaxTheme.Typography.label(size: 11)
    sub.textColor = PaxTheme.Color.textSecondary

    let s = NSStackView(views: [t, sub])
    s.orientation = .vertical
    s.alignment = .leading
    s.spacing = 3
    s.translatesAutoresizingMaskIntoConstraints = false
    box.addSubview(s)
    NSLayoutConstraint.activate([
      s.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 13),
      s.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -13),
      s.topAnchor.constraint(equalTo: box.topAnchor, constant: 10),
      s.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -10),
      t.widthAnchor.constraint(equalTo: s.widthAnchor),
      sub.widthAnchor.constraint(equalTo: s.widthAnchor),
    ])
    return box
  }

  private func makeOptionsSection(
    item: AISessionAdvisorItem, keepCum: [Double], keepEnd: Double,
    activeOpt: AISessionAdvisorOption
  ) -> NSView {
    let title = NSTextField(
      labelWithString: isEnglish ? "Next \(horizon) steps" : "后续 \(horizon) 步费用对比")
    title.font = PaxTheme.Typography.label(size: 12, weight: .semibold)
    title.textColor = PaxTheme.Color.text
    title.lineBreakMode = .byTruncatingTail
    title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    let horizons = [3, 10, 20]
    let seg = PaxTabs(horizons.map { isEnglish ? "\($0)" : "\($0) 步" })
    seg.selectedIndex = horizons.firstIndex(of: horizon) ?? 1
    seg.onSelect = { [weak self] idx in
      guard let self else { return }
      self.horizon = horizons[idx]
      self.rebuild()
    }
    seg.heightAnchor.constraint(equalToConstant: 26).isActive = true

    let headRow = NSStackView(views: [title, NSView(), seg])
    headRow.orientation = .horizontal
    headRow.alignment = .centerY

    var rows: [NSView] = [headRow]

    // Keep row (baseline)
    let keepLabel =
      item.isPositive
      ? t("如果不做调整（保持原模型）", "Without changes (stay on original model)")
      : t("继续当前会话（不做调整）", "Keep current session (no change)")
    rows.append(
      AIAdvisorOptionRow(
        title: keepLabel, price: AISessionAdvisorFormat.money(keepEnd),
        deltaText: nil, deltaPositive: false, isKeep: true, isBest: false, isPlotted: false,
        onClick: nil))

    // Actionable rows
    for opt in item.options {
      let cum = opt.cumulative(steps: horizon)
      let end = cum[horizon]
      let diff = keepEnd - end
      let pct = keepEnd > 0 ? Int(((diff / keepEnd) * 100).rounded()) : 0
      let isBest = opt.recommended && !item.isMuted && item.urgency != .ok && diff > 0.02
      let isPlotted = opt.key == activeOpt.key && item.urgency != .ok
      let deltaText: String
      let positive: Bool
      if diff > 0.02 && !item.isMuted {
        deltaText = isEnglish ? "Save \(pct)%" : "省 \(pct)%"
        positive = true
      } else if diff < -0.005 {
        deltaText =
          isEnglish
          ? "+\(AISessionAdvisorFormat.money(-diff))"
          : "多花 \(AISessionAdvisorFormat.money(-diff))"
        positive = false
      } else {
        deltaText = t("持平", "Even")
        positive = false
      }
      rows.append(
        AIAdvisorOptionRow(
          title: opt.label, price: AISessionAdvisorFormat.money(end),
          deltaText: deltaText, deltaPositive: positive, isKeep: false,
          isBest: isBest, isPlotted: isPlotted
        ) { [weak self] in
          self?.plottedOptionKey = opt.key
          self?.rebuild()
        })
    }

    let block = NSStackView(views: rows)
    block.orientation = .vertical
    block.alignment = .leading
    block.spacing = 6
    for r in rows { r.widthAnchor.constraint(equalTo: block.widthAnchor).isActive = true }
    return block
  }

  private func makeForkSection(
    item: AISessionAdvisorItem, keepCum: [Double], activeOpt: AISessionAdvisorOption
  ) -> NSView {
    let actCum = activeOpt.cumulative(steps: horizon)
    let keepEnd = keepCum[horizon]
    let actEnd = actCum[horizon]
    let diff = keepEnd - actEnd
    let cross = (1...horizon).first { actCum[$0] < keepCum[$0] }

    let card = AISessionAdvisorSurfaceCard(radius: 14, soft: true)

    let left = NSTextField(
      labelWithString: isEnglish ? "Cumulative cost (+\(horizon) steps)" : "后续 \(horizon) 步累计费用对比")
    left.font = PaxTheme.Typography.label(size: 11.5, weight: .semibold)
    left.textColor = PaxTheme.Color.text

    let rightStr: String
    let rightCol: NSColor
    if item.isMuted {
      rightStr = t("低于 $1 已忽略", "<$1 ignored")
      rightCol = PaxTheme.Color.textSecondary
    } else if diff >= 0.02 {
      rightStr =
        isEnglish
        ? "Save \(AISessionAdvisorFormat.money(diff))"
          + (cross.map { " · Payback step \($0)" } ?? "")
        : "预计省 \(AISessionAdvisorFormat.money(diff))" + (cross.map { " · 第 \($0) 步回本" } ?? "")
      rightCol = PaxTheme.DashboardColor.greenLabel
    } else if diff < -0.005 {
      rightStr =
        isEnglish
        ? "+\(AISessionAdvisorFormat.money(-diff)) in first \(horizon) steps"
        : "前 \(horizon) 步多花 \(AISessionAdvisorFormat.money(-diff))"
      rightCol = PaxTheme.DashboardColor.redLabel
    } else {
      rightStr = t("费用基本持平", "About even")
      rightCol = PaxTheme.Color.textSecondary
    }
    let right = NSTextField(labelWithString: rightStr)
    right.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
    right.textColor = rightCol

    let head = NSStackView(views: [left, NSView(), right])
    head.orientation = .horizontal

    let chart = AISessionAdvisorForkChart()
    chart.apply(
      keepCum: keepCum, actCum: actCum, actionShortLabel: activeOpt.shortLabel,
      isPositive: item.isPositive, isMuted: item.isMuted, english: isEnglish)

    let leg = NSMutableAttributedString()
    leg.append(
      NSAttributedString(
        string: "━ ",
        attributes: [
          .font: NSFont.systemFont(ofSize: 10), .foregroundColor: PaxTheme.DashboardColor.red,
        ]))
    leg.append(
      NSAttributedString(
        string: "\(t("不做调整", "No change")) (\(AISessionAdvisorFormat.money(keepEnd)))   ",
        attributes: [
          .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular),
          .foregroundColor: PaxTheme.Color.textSecondary,
        ]))
    leg.append(
      NSAttributedString(
        string: "━ ",
        attributes: [
          .font: NSFont.systemFont(ofSize: 10), .foregroundColor: PaxTheme.DashboardColor.green,
        ]))
    leg.append(
      NSAttributedString(
        string: "\(activeOpt.shortLabel) (\(AISessionAdvisorFormat.money(actEnd)))",
        attributes: [
          .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular),
          .foregroundColor: PaxTheme.Color.textSecondary,
        ]))
    let legField = NSTextField(labelWithAttributedString: leg)
    let hint = NSTextField(labelWithString: t("点击上方选项切换曲线", "Click option to switch curve"))
    hint.font = PaxTheme.Typography.label(size: 10.5)
    hint.textColor = PaxTheme.Color.textSecondary
    let foot = NSStackView(views: [legField, NSView(), hint])
    foot.orientation = .horizontal

    let s = NSStackView(views: [head, chart, foot])
    s.orientation = .vertical
    s.alignment = .leading
    s.spacing = 7
    s.translatesAutoresizingMaskIntoConstraints = false
    card.addSubview(s)
    NSLayoutConstraint.activate([
      s.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
      s.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12),
      s.topAnchor.constraint(equalTo: card.topAnchor, constant: 10),
      s.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -10),
      head.widthAnchor.constraint(equalTo: s.widthAnchor),
      chart.widthAnchor.constraint(equalTo: s.widthAnchor),
      foot.widthAnchor.constraint(equalTo: s.widthAnchor),
    ])
    return card
  }

  private func makeMilestonesSection(_ item: AISessionAdvisorItem) -> NSView {
    let heading = NSTextField(labelWithString: t("关键节点", "Key Milestones"))
    heading.font = PaxTheme.Typography.label(size: 12, weight: .semibold)
    heading.textColor = PaxTheme.Color.text

    var views: [NSView] = [heading]
    for m in item.milestones {
      // Wrap the 7pt dot in a 16pt-tall box so it centers vertically with the first line of 12pt text.
      let dotBox = NSView()
      let dot = makeDot(m.urgency.barColor, size: 7)
      dot.translatesAutoresizingMaskIntoConstraints = false
      dotBox.addSubview(dot)
      NSLayoutConstraint.activate([
        dotBox.widthAnchor.constraint(equalToConstant: 8),
        dotBox.heightAnchor.constraint(equalToConstant: 16),
        dot.centerXAnchor.constraint(equalTo: dotBox.centerXAnchor),
        dot.centerYAnchor.constraint(equalTo: dotBox.centerYAnchor),
      ])

      let attr = NSMutableAttributedString(
        string: isEnglish ? "\(m.at): " : "\(m.at)：",
        attributes: [
          .font: PaxTheme.Typography.label(size: 12, weight: .medium),
          .foregroundColor: PaxTheme.Color.text,
        ])
      attr.append(
        NSAttributedString(
          string: m.text,
          attributes: [
            .font: PaxTheme.Typography.label(size: 12),
            .foregroundColor: PaxTheme.Color.textSecondary,
          ]))
      let text = NSTextField(wrappingLabelWithString: "")
      text.attributedStringValue = attr
      let row = NSStackView(views: [dotBox, text])
      row.orientation = .horizontal
      row.alignment = .top
      row.spacing = 8
      views.append(row)
    }

    let block = NSStackView(views: views)
    block.orientation = .vertical
    block.alignment = .leading
    block.spacing = 6
    for v in views { v.widthAnchor.constraint(equalTo: block.widthAnchor).isActive = true }
    return block
  }

  private func makeDot(_ color: NSColor, size: CGFloat) -> NSView {
    let v = NSView()
    v.wantsLayer = true
    v.layer?.backgroundColor = color.cgColor
    v.layer?.cornerRadius = size / 2
    NSLayoutConstraint.activate([
      v.widthAnchor.constraint(equalToConstant: size),
      v.heightAnchor.constraint(equalToConstant: size),
    ])
    return v
  }
}
