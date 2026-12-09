import AppKit
import PaxCore
import PaxUI

final class AISessionContextFlippedContainerView: NSView {
  override var isFlipped: Bool { true }
  init(child: NSView, width: CGFloat) {
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    addSubview(child)
    NSLayoutConstraint.activate([
      child.leadingAnchor.constraint(equalTo: leadingAnchor),
      child.trailingAnchor.constraint(equalTo: trailingAnchor),
      child.topAnchor.constraint(equalTo: topAnchor),
      child.bottomAnchor.constraint(equalTo: bottomAnchor),
      child.widthAnchor.constraint(equalToConstant: width),
    ])
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }
}

@MainActor
final class AISessionContextListRowView: NSView {
  private let onSelect: () -> Void
  private let onCopy: (AISessionMonitorPrompt) -> Void
  private let actionPrompt: AISessionMonitorPrompt
  private var copyBtn: AISessionPaddedButton?

  init(
    item: AISessionMonitorItem, selected: Bool, english: Bool = false,
    onSelect: @escaping () -> Void, onCopy: @escaping (AISessionMonitorPrompt) -> Void
  ) {
    self.onSelect = onSelect
    self.onCopy = onCopy
    self.actionPrompt = item.prefersHandoff ? item.handoffPrompt : item.compactPrompt
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    wantsLayer = true
    layer?.cornerRadius = 12
    layer?.backgroundColor =
      selected
      ? AISessionContextStyle.selectedFill.cgColor : AISessionContextStyle.cardSurface.cgColor
    layer?.borderWidth = selected ? 1.5 : 1
    layer?.borderColor =
      selected
      ? AISessionContextStyle.selectedStroke.cgColor : AISessionContextStyle.cardBorder.cgColor
    alphaValue = (item.isMuted || item.severity == .ignored) ? 0.72 : 1.0

    let dot = AISessionContextStyle.makeDot(color: AISessionContextStyle.barColor(item.severity))
    let projColors = AISessionContextStyle.projectBadgeColors(for: item.displayProject)
    let projLbl = NSTextField(labelWithString: item.displayProject)
    projLbl.font = PaxTheme.Typography.label(size: 10, weight: .semibold)
    projLbl.textColor = projColors.fg
    let projBox = NSView()
    projBox.wantsLayer = true
    projBox.layer?.cornerRadius = 5
    projBox.layer?.backgroundColor = projColors.bg.cgColor
    projLbl.translatesAutoresizingMaskIntoConstraints = false
    projBox.addSubview(projLbl)
    NSLayoutConstraint.activate([
      projLbl.leadingAnchor.constraint(equalTo: projBox.leadingAnchor, constant: 6),
      projLbl.trailingAnchor.constraint(equalTo: projBox.trailingAnchor, constant: -6),
      projLbl.topAnchor.constraint(equalTo: projBox.topAnchor, constant: 2),
      projLbl.bottomAnchor.constraint(equalTo: projBox.bottomAnchor, constant: -2),
      projLbl.widthAnchor.constraint(lessThanOrEqualToConstant: 88),
    ])

    let title = NSTextField(labelWithString: item.title)
    title.font = PaxTheme.Typography.label(size: 12, weight: .semibold)
    title.textColor = AISessionContextStyle.primaryInk
    title.lineBreakMode = .byTruncatingTail
    title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    let ctx = NSTextField(labelWithString: "\(item.contextK)k")
    ctx.font = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .bold)
    ctx.textColor = AISessionContextStyle.labelColor(item.severity)
    ctx.setContentHuggingPriority(.required, for: .horizontal)

    let top = NSStackView(views: [dot, projBox, title, NSView(), ctx])
    top.orientation = .horizontal
    top.alignment = .centerY
    top.spacing = 6

    let bar = AISessionContextMiniBarView(height: 6, showLabels: false)
    let ghostK = item.severity == .ok ? item.recentRecovery?.fromContextK : nil
    bar.apply(
      ctxK: item.contextK, limitK: item.limitK, doubleTier: item.doubleTier,
      severity: item.severity, ghostFromK: ghostK)

    let mutedNote = item.isMuted ? (english ? " · Muted" : " · 已忽略") : ""
    let meta = NSTextField(
      labelWithAttributedString: Self.makeMetaAttributed(item, mutedNote, english: english))
    meta.lineBreakMode = .byTruncatingTail

    let btnTitle =
      item.prefersHandoff
      ? (english ? "Handoff" : "新开交接")
      : (english ? "Compact" : "压缩处理")
    let copy = AISessionPaddedButton(
      title: btnTitle, fontSize: 10.5, weight: .semibold, padH: 8, height: 22,
      bg: AISessionContextStyle.subtleFill, fg: AISessionContextStyle.primaryInk,
      border: AISessionContextStyle.cardBorder, radius: 6,
      target: self, action: #selector(handleCopy))
    copy.setContentHuggingPriority(.required, for: .horizontal)
    copy.setContentCompressionResistancePriority(.required, for: .horizontal)
    copyBtn = copy

    let bottom = NSStackView(views: [meta, NSView(), copy])
    bottom.orientation = .horizontal
    bottom.alignment = .centerY
    bottom.spacing = 6

    let stack = NSStackView(views: [top, bar, bottom])
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 6
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 11),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -11),
      stack.topAnchor.constraint(equalTo: topAnchor, constant: 9),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -9),
      top.widthAnchor.constraint(equalTo: stack.widthAnchor),
      bar.widthAnchor.constraint(equalTo: stack.widthAnchor),
      bottom.widthAnchor.constraint(equalTo: stack.widthAnchor),
    ])
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  override func mouseUp(with event: NSEvent) {
    let pt = convert(event.locationInWindow, from: nil)
    if let copyBtn, copyBtn.frame.contains(convert(pt, to: copyBtn.superview)) { return }
    onSelect()
  }

  @objc private func handleCopy() {
    onCopy(actionPrompt)
  }

  private static func makeMetaAttributed(
    _ item: AISessionMonitorItem, _ mutedNote: String, english: Bool = false
  ) -> NSAttributedString {
    let baseAttrs: [NSAttributedString.Key: Any] = [
      .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular),
      .foregroundColor: AISessionContextStyle.secondaryInk,
    ]
    let stepStr = AISessionMonitorEvaluator.formatMoney(item.stepCost)
    guard item.compactCount > 0 else {
      return NSAttributedString(
        string: english
          ? "\(item.model) · Cache \(item.cacheHitPct)% · \(stepStr)/step\(mutedNote)"
          : "\(item.model) · 缓存命中 \(item.cacheHitPct)% · 每次 \(stepStr)\(mutedNote)",
        attributes: baseAttrs)
    }
    let out = NSMutableAttributedString(string: "\(item.model) · ", attributes: baseAttrs)
    let costTag: String
    if item.compactCostUSD > 0 {
      costTag =
        english
        ? " (\(AISessionMonitorEvaluator.formatMoney(item.compactCostUSD)))"
        : "(花\(AISessionMonitorEvaluator.formatMoney(item.compactCostUSD)))"
    } else {
      costTag = ""
    }
    let compColor =
      item.severity == .ok
      ? AISessionContextStyle.labelColor(.ok) : AISessionContextStyle.compactWarnFg
    out.append(
      NSAttributedString(
        string: english
          ? "Compacted \(item.compactCount)×\(costTag)"
          : "已压缩\(item.compactCount)次\(costTag)",
        attributes: [
          .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold),
          .foregroundColor: compColor,
        ]))
    out.append(
      NSAttributedString(
        string: english ? " · \(stepStr)/step\(mutedNote)" : " · 每次 \(stepStr)\(mutedNote)",
        attributes: baseAttrs))
    return out
  }
}

extension AISessionContextPanelController {
  func buildExpandedBody() {
    expandedContainer.orientation = .vertical
    expandedContainer.alignment = .leading
    expandedContainer.spacing = 8
    expandedContainer.edgeInsets = NSEdgeInsets(top: 2, left: 10, bottom: 10, right: 10)
    expandedContainer.translatesAutoresizingMaskIntoConstraints = false

    listHeaderLabel.font = PaxTheme.Typography.label(size: 11, weight: .semibold)
    listHeaderLabel.textColor = AISessionContextStyle.secondaryInk
    listCountLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
    listCountLabel.textColor = AISessionContextStyle.secondaryInk
    let listHead = NSStackView(views: [listHeaderLabel, NSView(), listCountLabel])
    listHead.orientation = .horizontal
    listHead.alignment = .centerY
    listHead.edgeInsets = NSEdgeInsets(top: 2, left: 4, bottom: 0, right: 4)

    listStack.orientation = .vertical
    listStack.alignment = .leading
    listStack.spacing = 7
    listStack.translatesAutoresizingMaskIntoConstraints = false

    let docWidth = Self.panelWidth - 20
    let docView = AISessionContextFlippedContainerView(child: listStack, width: docWidth)
    listScroll.documentView = docView
    listScroll.drawsBackground = false
    listScroll.hasVerticalScroller = true
    listScroll.autohidesScrollers = true
    listScroll.translatesAutoresizingMaskIntoConstraints = false
    let scrollH = listScroll.heightAnchor.constraint(equalToConstant: 260)
    listScrollHeight = scrollH

    emptyLabel.font = PaxTheme.Typography.label(size: 12, weight: .regular)
    emptyLabel.textColor = AISessionContextStyle.secondaryInk
    emptyLabel.alignment = .center

    autoAlertCheckbox.target = self
    autoAlertCheckbox.action = #selector(handleAutoAlertToggle)
    autoAlertCheckbox.font = PaxTheme.Typography.label(size: 11.5, weight: .medium)

    let openMain = NSButton(
      title: isEnglish ? "Session Analysis ↗" : "会话分析 ↗", target: self,
      action: #selector(handleOpenMainWindow))
    openMain.isBordered = false
    openMain.font = PaxTheme.Typography.label(size: 11.5, weight: .medium)
    openMain.contentTintColor = AISessionContextStyle.secondaryInk

    let hideBtn = NSButton(
      title: isEnglish ? "Hide" : "隐藏", target: self, action: #selector(handleClose))
    hideBtn.isBordered = false
    hideBtn.font = PaxTheme.Typography.label(size: 11.5, weight: .medium)
    hideBtn.contentTintColor = AISessionContextStyle.secondaryInk

    let footerSep = NSBox()
    footerSep.boxType = .separator
    let footer = NSStackView(views: [autoAlertCheckbox, NSView(), openMain, hideBtn])
    footer.orientation = .horizontal
    footer.alignment = .centerY
    footer.spacing = 8
    footer.edgeInsets = NSEdgeInsets(top: 2, left: 4, bottom: 0, right: 4)

    expandedContainer.addArrangedSubview(listHead)
    expandedContainer.addArrangedSubview(emptyLabel)
    expandedContainer.addArrangedSubview(listScroll)
    expandedContainer.addArrangedSubview(footerSep)
    expandedContainer.addArrangedSubview(footer)

    NSLayoutConstraint.activate([
      scrollH,
      listHead.widthAnchor.constraint(equalTo: expandedContainer.widthAnchor, constant: -20),
      emptyLabel.widthAnchor.constraint(equalTo: expandedContainer.widthAnchor, constant: -20),
      listScroll.widthAnchor.constraint(equalTo: expandedContainer.widthAnchor, constant: -20),
      footerSep.widthAnchor.constraint(equalTo: expandedContainer.widthAnchor, constant: -20),
      footer.widthAnchor.constraint(equalTo: expandedContainer.widthAnchor, constant: -20),
    ])
  }

  func renderSessionList(_ snap: AISessionMonitorSnapshot, selectedID: String?) {
    let activeCount = snap.items.filter(\.isActive).count
    if activeCount > 0 && activeCount < snap.items.count {
      listHeaderLabel.stringValue =
        isEnglish ? "Active \(activeCount) · Today" : "活跃 \(activeCount) · 今日全部"
    } else if activeCount > 0 {
      listHeaderLabel.stringValue =
        isEnglish ? "Active Sessions (last 45m)" : "活跃会话（最近 45 分钟）"
    } else {
      listHeaderLabel.stringValue =
        isEnglish ? "Today's Sessions (Risk First)" : "今日会话（按需处理优先）"
    }
    listCountLabel.stringValue = isEnglish ? "\(snap.items.count) total" : "\(snap.items.count) 个"
    emptyLabel.isHidden = !snap.items.isEmpty
    listScroll.isHidden = snap.items.isEmpty

    for sub in listStack.arrangedSubviews {
      listStack.removeArrangedSubview(sub)
      sub.removeFromSuperview()
    }
    let visibleItems = Array(snap.items.prefix(15))
    for item in visibleItems {
      let row = AISessionContextListRowView(
        item: item, selected: item.id == selectedID, english: isEnglish,
        onSelect: { [weak self] in
          self?.selectedSessionID = item.id
          self?.focusCard.clearCopyNotice()
          self?.refreshUI()
        },
        onCopy: { [weak self] prompt in
          self?.selectedSessionID = item.id
          self?.refreshUI()
          self?.handleCopiedPrompt(prompt)
        })
      listStack.addArrangedSubview(row)
      row.widthAnchor.constraint(equalTo: listStack.widthAnchor).isActive = true
    }

    listStack.layoutSubtreeIfNeeded()
    let naturalH = listStack.fittingSize.height
    let fallbackH = CGFloat(visibleItems.count) * 78
    let desired = max(naturalH, fallbackH)
    listScrollHeight?.constant = visibleItems.isEmpty ? 0 : min(296, max(82, desired + 4))
  }

  func buildHeader() {
    headerRow.wantsLayer = true
    headerRow.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.75).cgColor
    headerRow.translatesAutoresizingMaskIntoConstraints = false

    let title = NSTextField(labelWithString: isEnglish ? "Session Context" : "会话上下文")
    title.font = PaxTheme.Typography.label(size: 13.5, weight: .semibold)
    title.textColor = AISessionContextStyle.primaryInk

    let cadencePill = NSView()
    cadencePill.wantsLayer = true
    cadencePill.layer?.cornerRadius = 5
    cadencePill.layer?.backgroundColor = AISessionContextStyle.subtleFill.cgColor
    let cadenceLbl = NSTextField(labelWithString: isEnglish ? "5s refresh" : "每 5 秒刷新")
    cadenceLbl.font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium)
    cadenceLbl.textColor = AISessionContextStyle.secondaryInk
    cadenceLbl.translatesAutoresizingMaskIntoConstraints = false
    cadencePill.addSubview(cadenceLbl)
    NSLayoutConstraint.activate([
      cadenceLbl.leadingAnchor.constraint(equalTo: cadencePill.leadingAnchor, constant: 6),
      cadenceLbl.trailingAnchor.constraint(equalTo: cadencePill.trailingAnchor, constant: -6),
      cadenceLbl.topAnchor.constraint(equalTo: cadencePill.topAnchor, constant: 2),
      cadenceLbl.bottomAnchor.constraint(equalTo: cadencePill.bottomAnchor, constant: -2),
    ])

    let warningBtn = AISessionPaddedButton(
      title: isEnglish ? "Alert Card" : "会话预警", fontSize: 11, weight: .medium, padH: 8, height: 22,
      bg: .white, fg: AISessionContextStyle.secondaryInk,
      border: AISessionContextStyle.cardBorder, radius: 6,
      target: self, action: #selector(handleSwitchToWarningCard))
    warningBtn.toolTip = isEnglish ? "Switch to single alert card view" : "切回会话预警单卡视图"

    let prefsBtn = makeHeaderIconButton(
      symbol: "ellipsis.circle", tip: isEnglish ? "More actions & alert settings" : "更多操作与提醒设置",
      action: #selector(showSettingsMenu(_:)))
    let closeBtn = makeHeaderIconButton(
      symbol: "xmark", tip: isEnglish ? "Collapse" : "收起", action: #selector(handleClose))

    let stack = NSStackView(views: [title, cadencePill, NSView(), warningBtn, prefsBtn, closeBtn])
    stack.orientation = .horizontal
    stack.alignment = .centerY
    stack.spacing = 6
    stack.translatesAutoresizingMaskIntoConstraints = false
    headerRow.addSubview(stack)

    let sep = NSBox()
    sep.boxType = .separator
    sep.translatesAutoresizingMaskIntoConstraints = false
    headerRow.addSubview(sep)

    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: headerRow.leadingAnchor, constant: 14),
      stack.trailingAnchor.constraint(equalTo: headerRow.trailingAnchor, constant: -10),
      stack.topAnchor.constraint(equalTo: headerRow.topAnchor, constant: 10),
      stack.bottomAnchor.constraint(equalTo: headerRow.bottomAnchor, constant: -9),
      sep.leadingAnchor.constraint(equalTo: headerRow.leadingAnchor),
      sep.trailingAnchor.constraint(equalTo: headerRow.trailingAnchor),
      sep.bottomAnchor.constraint(equalTo: headerRow.bottomAnchor),
    ])
  }

  func buildRecoveryBanner() {
    recoveryBanner.wantsLayer = true
    recoveryBanner.layer?.backgroundColor = AISessionContextStyle.softTint(.ok).cgColor
    recoveryBanner.translatesAutoresizingMaskIntoConstraints = false
    recoveryTitle.font = PaxTheme.Typography.label(size: 12.5, weight: .semibold)
    recoveryTitle.textColor = AISessionContextStyle.labelColor(.ok)
    recoverySub.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
    recoverySub.textColor = AISessionContextStyle.secondaryInk
    let col = NSStackView(views: [recoveryTitle, recoverySub])
    col.orientation = .vertical
    col.alignment = .leading
    col.spacing = 2
    col.translatesAutoresizingMaskIntoConstraints = false
    recoveryBanner.addSubview(col)
    NSLayoutConstraint.activate([
      col.leadingAnchor.constraint(equalTo: recoveryBanner.leadingAnchor, constant: 14),
      col.trailingAnchor.constraint(equalTo: recoveryBanner.trailingAnchor, constant: -14),
      col.topAnchor.constraint(equalTo: recoveryBanner.topAnchor, constant: 10),
      col.bottomAnchor.constraint(equalTo: recoveryBanner.bottomAnchor, constant: -10),
    ])
  }

  func buildSettingsMenu() -> NSMenu {
    let menu = NSMenu()
    let previewItem = NSMenuItem(
      title: "预览触发提醒效果 (12秒)", action: #selector(handlePreviewAlert), keyEquivalent: "")
    previewItem.target = self
    previewItem.isEnabled = hasAnySession
    menu.addItem(previewItem)

    let previewRec = NSMenuItem(
      title: "预览压缩完成提示 (4.5秒)", action: #selector(handlePreviewRecovery),
      keyEquivalent: "")
    previewRec.target = self
    previewRec.isEnabled = hasAnySession
    menu.addItem(previewRec)
    menu.addItem(.separator())

    let modeTitle = NSMenuItem(
      title: isEnglish ? "Status Bar Context Readout" : "状态栏水位显示", action: nil,
      keyEquivalent: "")
    modeTitle.isEnabled = false
    menu.addItem(modeTitle)

    let modes: [(AISessionMonitorMenuBarMode, String)] = [
      (
        .onDemand,
        isEnglish ? "Show on alerts (Default)" : "仅预警时在状态栏显示（默认）"
      ),
      (
        .always,
        isEnglish ? "Always show current context" : "始终在状态栏显示当前水位"
      ),
      (
        .hidden,
        isEnglish ? "Hide from status bar" : "不在状态栏显示水位"
      ),
    ]
    for (m, label) in modes {
      let item = NSMenuItem(
        title: label, action: #selector(selectMenuBarMode(_:)), keyEquivalent: "")
      item.target = self
      item.representedObject = m.rawValue
      item.state = currentMenuBarMode == m ? .on : .off
      menu.addItem(item)
    }
    menu.addItem(.separator())
    let popupItem = NSMenuItem(
      title: "允许浮窗自动弹出（关闭时改发系统通知）", action: #selector(toggleAllowPopup),
      keyEquivalent: "")
    popupItem.target = self
    popupItem.state = currentAllowAutoPopup ? .on : .off
    menu.addItem(popupItem)
    return menu
  }
}
