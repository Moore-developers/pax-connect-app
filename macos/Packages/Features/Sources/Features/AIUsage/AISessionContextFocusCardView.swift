import AppKit
import PaxCore
import PaxUI

/// Shared focus card used in expanded list view, manual 会话预警 card, and 12s auto-alert card.
@MainActor
final class AISessionContextFocusCardView: NSView {
  enum Presentation {
    case expanded
    case warningCard
    case autoAlert
  }

  var onCopyPrompt: ((AISessionMonitorPrompt) -> Void)?
  var onToggleMute: ((String) -> Void)?
  var onExpandAll: (() -> Void)?
  var onClose: (() -> Void)?
  var onRequestRelayout: (() -> Void)?
  var isEnglish = false

  private let cardBox = NSView()
  private let stack = NSStackView()
  private var cardLeading: NSLayoutConstraint?
  private var cardTrailing: NSLayoutConstraint?
  private var cardTop: NSLayoutConstraint?
  private var cardBottom: NSLayoutConstraint?

  private var currentItem: AISessionMonitorItem?
  private var currentPresentation: Presentation = .expanded
  private var currentTotalCount = 0
  var showClaudeConfig = false
  private var activeCopyNotice: String?
  private var copyNoticeTask: Task<Void, Never>?

  override init(frame: NSRect) {
    super.init(frame: frame)
    translatesAutoresizingMaskIntoConstraints = false
    cardBox.wantsLayer = true
    cardBox.layer?.cornerRadius = 14
    cardBox.translatesAutoresizingMaskIntoConstraints = false
    addSubview(cardBox)

    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 9
    stack.translatesAutoresizingMaskIntoConstraints = false
    cardBox.addSubview(stack)

    let l = cardBox.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10)
    let r = cardBox.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10)
    let t = cardBox.topAnchor.constraint(equalTo: topAnchor, constant: 10)
    let b = cardBox.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4)
    cardLeading = l
    cardTrailing = r
    cardTop = t
    cardBottom = b

    NSLayoutConstraint.activate([
      l, r, t, b,
      stack.leadingAnchor.constraint(equalTo: cardBox.leadingAnchor, constant: 14),
      stack.trailingAnchor.constraint(equalTo: cardBox.trailingAnchor, constant: -14),
      stack.topAnchor.constraint(equalTo: cardBox.topAnchor, constant: 13),
      stack.bottomAnchor.constraint(equalTo: cardBox.bottomAnchor, constant: -12),
    ])
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  func apply(item: AISessionMonitorItem, presentation: Presentation, totalSessionCount: Int) {
    if currentItem?.id != item.id {
      showClaudeConfig = false
    }
    currentItem = item
    currentPresentation = presentation
    currentTotalCount = totalSessionCount

    if presentation == .expanded {
      cardLeading?.constant = 10
      cardTrailing?.constant = -10
      cardTop?.constant = 10
      cardBottom?.constant = -4
      cardBox.layer?.cornerRadius = 14
      cardBox.layer?.backgroundColor = AISessionContextStyle.cardSurface.cgColor
      cardBox.layer?.borderColor = AISessionContextStyle.cardBorder.cgColor
      cardBox.layer?.borderWidth = 1
    } else {
      cardLeading?.constant = 0
      cardTrailing?.constant = 0
      cardTop?.constant = 0
      cardBottom?.constant = 0
      cardBox.layer?.cornerRadius = 0
      cardBox.layer?.backgroundColor = NSColor.white.cgColor
      cardBox.layer?.borderWidth = 0
    }

    rebuild(item: item, presentation: presentation, totalSessionCount: totalSessionCount)
  }

  func showCopyNotice(_ text: String, durationMs: Int = 2200) {
    copyNoticeTask?.cancel()
    activeCopyNotice = text
    if let item = currentItem {
      rebuild(
        item: item, presentation: currentPresentation, totalSessionCount: currentTotalCount)
      onRequestRelayout?()
    }
    copyNoticeTask = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(durationMs))
      guard !Task.isCancelled, let self else { return }
      self.activeCopyNotice = nil
      if let item = self.currentItem {
        self.rebuild(
          item: item, presentation: self.currentPresentation,
          totalSessionCount: self.currentTotalCount)
        self.onRequestRelayout?()
      }
    }
  }

  func clearCopyNotice() {
    copyNoticeTask?.cancel()
    activeCopyNotice = nil
  }

  private func rebuild(
    item: AISessionMonitorItem, presentation: Presentation, totalSessionCount: Int
  ) {
    for sub in stack.arrangedSubviews {
      stack.removeArrangedSubview(sub)
      sub.removeFromSuperview()
    }

    addFullWidth(makeTopRow(item: item))
    addFullWidth(makeTitleRow(item: item))

    let bar = AISessionContextMiniBarView(height: 15, showLabels: true)
    let ghostK = item.severity == .ok ? item.recentRecovery?.fromContextK : nil
    bar.apply(
      ctxK: item.contextK, limitK: item.limitK, doubleTier: item.doubleTier,
      severity: item.severity, ghostFromK: ghostK)
    addFullWidth(bar)
    addFullWidth(makeScaleRow(item: item))
    addFullWidth(makeVerdictBox(item: item))
    addFullWidth(makeDualActionRow(item: item))

    if let notice = activeCopyNotice {
      addFullWidth(makeCopyNoticeBanner(notice))
    }

    if item.isClaudeFiveMinuteExpired {
      addFullWidth(makeClaudeTTLRow())
      if showClaudeConfig {
        addFullWidth(makeClaudeConfigBox())
      }
    }

    if presentation != .expanded {
      let sep = NSBox()
      sep.boxType = .separator
      addFullWidth(sep)
      addFullWidth(
        makeSingleCardFooter(presentation: presentation, totalSessionCount: totalSessionCount))
    }
  }

  private func addFullWidth(_ view: NSView) {
    stack.addArrangedSubview(view)
    view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
  }

  private func makeTopRow(item: AISessionMonitorItem) -> NSView {
    let dot = AISessionContextStyle.makeDot(color: AISessionContextStyle.barColor(item.severity))
    let projColors = AISessionContextStyle.projectBadgeColors(for: item.displayProject)
    let projPill = makePill(text: item.displayProject, bg: projColors.bg, fg: projColors.fg)
    let hasDistinctProject =
      !item.projectName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && item.displayProject.caseInsensitiveCompare(item.displayCLI) != .orderedSame

    let statusBg =
      item.severity == .critical
      ? PaxTheme.DashboardColor.red : AISessionContextStyle.softTint(item.severity)
    let statusFg =
      item.severity == .critical ? NSColor.white : AISessionContextStyle.labelColor(item.severity)
    let statusPill = makePill(text: item.badge, bg: statusBg, fg: statusFg)

    let compPill: NSView? =
      item.compactCount > 0
      ? makePill(
        text: isEnglish ? "Compacted \(item.compactCount)×" : "已压缩 \(item.compactCount) 次",
        bg: item.severity == .ok
          ? AISessionContextStyle.compactOkBg : AISessionContextStyle.compactWarnBg,
        fg: item.severity == .ok
          ? AISessionContextStyle.compactOkFg : AISessionContextStyle.compactWarnFg)
      : nil

    var row1Views: [NSView] = [dot, projPill]
    var row2Views: [NSView] = []
    if hasDistinctProject {
      let cliPill = makePill(
        text: item.displayCLI, bg: AISessionContextStyle.subtleFill,
        fg: AISessionContextStyle.secondaryInk)
      row1Views.append(cliPill)
      row2Views.append(statusPill)
      if let compPill { row2Views.append(compPill) }
    } else {
      row1Views.append(statusPill)
      if let compPill { row2Views.append(compPill) }
    }

    let row1 = NSStackView(views: row1Views)
    row1.orientation = .horizontal
    row1.alignment = .centerY
    row1.spacing = 5

    let leftCol = NSStackView(
      views: row2Views.isEmpty
        ? [row1]
        : [
          row1,
          {
            let r = NSStackView(views: row2Views)
            r.orientation = .horizontal
            r.alignment = .centerY
            r.spacing = 5
            return r
          }(),
        ])
    leftCol.orientation = .vertical
    leftCol.alignment = .leading
    leftCol.spacing = 5

    let bigAttr = NSMutableAttributedString(
      string: "\(item.contextK)k",
      attributes: [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 20, weight: .bold),
        .foregroundColor: AISessionContextStyle.labelColor(item.severity),
      ])
    bigAttr.append(
      NSAttributedString(
        string: " / \(item.limitK)k",
        attributes: [
          .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
          .foregroundColor: AISessionContextStyle.mutedInk,
        ]))
    let rightLabel = NSTextField(labelWithAttributedString: bigAttr)
    rightLabel.setContentHuggingPriority(.required, for: .horizontal)
    rightLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

    let row = NSStackView(views: [leftCol, NSView(), rightLabel])
    row.orientation = .horizontal
    row.alignment = .centerY
    row.spacing = 8
    return row
  }

  private func makeTitleRow(item: AISessionMonitorItem) -> NSView {
    let titleLabel = NSTextField(labelWithString: item.title)
    titleLabel.font = PaxTheme.Typography.label(size: 13.5, weight: .semibold)
    titleLabel.textColor = AISessionContextStyle.primaryInk
    titleLabel.lineBreakMode = .byTruncatingTail
    titleLabel.toolTip = item.title
    titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    var views: [NSView] = [titleLabel, NSView()]
    if item.severity != .ignored {
      let muteBtn = makeLinkButton(
        item.isMuted
          ? (isEnglish ? "Muted" : "已忽略")
          : (isEnglish ? "Mute" : "忽略"),
        size: 11, weight: .medium,
        color: AISessionContextStyle.mutedInk, action: #selector(handleMute))
      muteBtn.toolTip =
        isEnglish
        ? "Pause alerts for this session until context drops"
        : "上下文压缩回落前不再提醒此会话"
      muteBtn.setContentHuggingPriority(.required, for: .horizontal)
      muteBtn.setContentCompressionResistancePriority(.required, for: .horizontal)
      views.append(muteBtn)
    }

    let row = NSStackView(views: views)
    row.orientation = .horizontal
    row.alignment = .centerY
    row.spacing = 8
    return row
  }

  private func makeScaleRow(item: AISessionMonitorItem) -> NSView {
    let left = NSTextField(labelWithString: "0 · \(item.model)")
    left.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
    left.textColor = AISessionContextStyle.mutedInk
    left.lineBreakMode = .byTruncatingTail

    let isOver = item.contextK > item.limitK
    let tierText =
      item.doubleTier
      ? (isOver
        ? (isEnglish ? "Past \(item.limitK)k 2× tier" : "已超 \(item.limitK)k 翻倍线")
        : (isEnglish ? "\(item.limitK)k 2× tier" : "\(item.limitK)k 翻倍线"))
      : (isEnglish ? "\(item.limitK)k target" : "\(item.limitK)k 建议上限")
    let right = NSTextField(labelWithString: tierText)
    right.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
    right.textColor =
      isOver
      ? AISessionContextStyle.labelColor(.critical) : AISessionContextStyle.labelColor(.warnNear)
    right.setContentHuggingPriority(.required, for: .horizontal)

    let row = NSStackView(views: [left, NSView(), right])
    row.orientation = .horizontal
    row.alignment = .centerY
    return row
  }

  private func makeVerdictBox(item: AISessionMonitorItem) -> NSView {
    let box = NSView()
    box.wantsLayer = true
    box.layer?.cornerRadius = 10
    if item.severity >= .warnRewrite {
      box.layer?.backgroundColor = AISessionContextStyle.softTint(item.severity).cgColor
    } else if item.severity == .ok && item.compactCount > 0 {
      box.layer?.backgroundColor = AISessionContextStyle.softTint(.ok).cgColor
      box.layer?.borderColor = PaxTheme.DashboardColor.green.withAlphaComponent(0.24).cgColor
      box.layer?.borderWidth = 1
    } else {
      box.layer?.backgroundColor = AISessionContextStyle.subtleFill.cgColor
    }

    let main = NSTextField(wrappingLabelWithString: item.summary)
    main.font = PaxTheme.Typography.label(size: 12, weight: .medium)
    main.textColor = AISessionContextStyle.primaryInk

    var innerViews: [NSView] = [main]
    var compactRowRef: NSView?
    if item.compactCount > 0 {
      let sep = NSBox()
      sep.boxType = .separator
      let compRow = makeCompactionHistoryRow(item)
      innerViews.append(sep)
      innerViews.append(compRow)
      compactRowRef = compRow
    }

    let ratio = item.baseStepCost > 0 ? item.stepCost / item.baseStepCost : 1.0
    let multHint =
      ratio >= 1.5
      ? String(format: isEnglish ? " (%.1f×)" : "（约 %.1f 倍）", ratio) : ""
    let costText =
      isEnglish
      ? "\(AISessionMonitorEvaluator.formatMoney(item.stepCost))/step\(multHint) · \(item.steps) steps"
      : "每次请求 \(AISessionMonitorEvaluator.formatMoney(item.stepCost))\(multHint) · 已请求 \(item.steps) 次"
    let leftMeta = NSTextField(labelWithString: costText)
    leftMeta.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
    leftMeta.textColor = AISessionContextStyle.secondaryInk
    leftMeta.toolTip =
      isEnglish ? "Estimated per-step input cost at current context" : "当前上下文下，AI 每次模型调用的输入费用"

    let rightMeta = NSTextField(
      labelWithString: isEnglish ? "Cache \(item.cacheHitPct)%" : "缓存命中 \(item.cacheHitPct)%")
    rightMeta.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
    rightMeta.textColor =
      item.cacheHitPct < 60
      ? AISessionContextStyle.labelColor(.warnRewrite) : AISessionContextStyle.secondaryInk

    let metaRow = NSStackView(views: [leftMeta, NSView(), rightMeta])
    metaRow.orientation = .horizontal
    metaRow.alignment = .centerY
    innerViews.append(metaRow)

    let inner = NSStackView(views: innerViews)
    inner.orientation = .vertical
    inner.alignment = .leading
    inner.spacing = 5
    inner.translatesAutoresizingMaskIntoConstraints = false
    box.addSubview(inner)
    var constraints = [
      inner.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 10),
      inner.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -10),
      inner.topAnchor.constraint(equalTo: box.topAnchor, constant: 8.5),
      inner.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -8.5),
      metaRow.widthAnchor.constraint(equalTo: inner.widthAnchor),
    ]
    if let compactRowRef {
      constraints.append(compactRowRef.widthAnchor.constraint(equalTo: inner.widthAnchor))
    }
    for sub in innerViews where sub is NSBox {
      constraints.append(sub.widthAnchor.constraint(equalTo: inner.widthAnchor))
    }
    NSLayoutConstraint.activate(constraints)
    return box
  }

  private func makeCompactionHistoryRow(_ item: AISessionMonitorItem) -> NSView {
    let ink =
      item.severity == .ok
      ? AISessionContextStyle.labelColor(.ok) : AISessionContextStyle.primaryInk
    let costPart =
      item.compactCostUSD > 0
      ? (isEnglish
        ? " · Spent \(AISessionMonitorEvaluator.formatMoney(item.compactCostUSD))"
        : " · 压缩约花 \(AISessionMonitorEvaluator.formatMoney(item.compactCostUSD))")
      : ""
    let left = NSTextField(
      labelWithString: isEnglish
        ? "Compacted \(item.compactCount)×\(costPart)"
        : "已压缩 \(item.compactCount) 次\(costPart)")
    left.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
    left.textColor = ink

    let rightStr: String
    if item.severity == .ok && item.savedCompactUSD >= 0.05 {
      rightStr =
        isEnglish
        ? "Saved \(AISessionMonitorEvaluator.formatMoney(item.savedCompactUSD))"
        : "已省 \(AISessionMonitorEvaluator.formatMoney(item.savedCompactUSD))"
    } else if item.severity != .ok && item.compactCount >= 2 {
      rightStr = isEnglish ? "Start fresh next" : "多次压缩后优先新开"
    } else if item.savedCompactUSD >= 0.05 {
      rightStr =
        isEnglish
        ? "Last saved \(AISessionMonitorEvaluator.formatMoney(item.savedCompactUSD))"
        : "上次省 \(AISessionMonitorEvaluator.formatMoney(item.savedCompactUSD))"
    } else {
      rightStr = ""
    }
    let right = NSTextField(labelWithString: rightStr)
    right.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
    right.textColor =
      item.severity == .ok
      ? AISessionContextStyle.labelColor(.ok) : AISessionContextStyle.secondaryInk
    right.setContentHuggingPriority(.required, for: .horizontal)

    let row = NSStackView(views: [left, NSView(), right])
    row.orientation = .horizontal
    row.alignment = .centerY
    return row
  }

  private func makeDualActionRow(item: AISessionMonitorItem) -> NSView {
    let handoffPrimary = item.prefersHandoff
    let compactBtn = AISessionPaddedButton(
      title: isEnglish ? "Compact" : "压缩处理", fontSize: 12.5, weight: .semibold, padH: 10,
      height: 34,
      bg: handoffPrimary ? AISessionContextStyle.cardSurface : AISessionContextStyle.primaryInk,
      fg: handoffPrimary ? AISessionContextStyle.primaryInk : .white,
      border: handoffPrimary ? AISessionContextStyle.cardBorder : nil,
      radius: 9, target: self, action: #selector(handleCompactAction))
    compactBtn.toolTip = item.compactPrompt.copiedNotice

    let handoffBtn = AISessionPaddedButton(
      title: isEnglish ? "New Handoff" : "新开交接", fontSize: 12.5, weight: .semibold, padH: 10,
      height: 34,
      bg: handoffPrimary ? AISessionContextStyle.primaryInk : AISessionContextStyle.cardSurface,
      fg: handoffPrimary ? .white : AISessionContextStyle.primaryInk,
      border: handoffPrimary ? nil : AISessionContextStyle.cardBorder,
      radius: 9, target: self, action: #selector(handleHandoffAction))
    handoffBtn.toolTip = item.handoffPrompt.copiedNotice

    let row = NSStackView(views: [compactBtn, handoffBtn])
    row.orientation = .horizontal
    row.alignment = .centerY
    row.distribution = .fillEqually
    row.spacing = 8
    return row
  }

  @objc func handleCompactAction() {
    guard let item = currentItem else { return }
    onCopyPrompt?(item.compactPrompt)
  }

  @objc func handleHandoffAction() {
    guard let item = currentItem else { return }
    onCopyPrompt?(item.handoffPrompt)
  }

  @objc func handleToggleClaudeConfig() {
    guard let item = currentItem else { return }
    showClaudeConfig.toggle()
    rebuild(
      item: item, presentation: currentPresentation, totalSessionCount: currentTotalCount)
    onRequestRelayout?()
  }

  @objc func handleCopyClaudeSnippet() {
    onCopyPrompt?(
      AISessionMonitorPrompt(
        copyText: "\"ANTHROPIC_PROMPT_CACHE_TTL\": \"1h\"",
        copiedNotice: isEnglish
          ? "Copied 1h cache config snippet — paste into ~/.claude/settings.json"
          : "已复制 1h 缓存配置片段，粘贴到 ~/.claude/settings.json 即可"))
  }

  @objc func handleMute() {
    guard let id = currentItem?.id else { return }
    onToggleMute?(id)
  }

  @objc func handleExpandAll() { onExpandAll?() }
  @objc func handleClose() { onClose?() }
}
