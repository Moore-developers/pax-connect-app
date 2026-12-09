import AppKit
import PaxCore
import PaxUI

extension AIProfileDrawerController {
  func buildOfficialAccountGuide(cli: AIClient?) -> NSView {
    let targetCLI = cli ?? .codex
    let loginCmd = targetCLI == .codex ? "codex login" : "claude auth login"
    let binding = store.bindings[targetCLI]
    let hasLogin =
      binding?.state == "account" || binding?.serviceSource == .officialAccount
    let pathText =
      binding?.targetPath.isEmpty == false
      ? binding!.targetPath : (targetCLI == .codex ? "~/.codex" : "~/.claude")

    let headTitle = PaxText.label(
      interfaceCopy.text(
        current == nil
          ? "profile_wb.official_snap_new_title" : "profile_wb.official_snap_saved_title"),
      font: PaxTheme.Typography.label(size: 13, weight: .semibold), wrapping: false)
    let stateBadge = PaxToneBadge(
      interfaceCopy.text(
        hasLogin ? "profile_wb.local_login_detected" : "profile_wb.local_login_missing"),
      tone: hasLogin ? .success : .warning)
    stateBadge.compact = true
    let headRow = AIUsageLayout.stack([headTitle, spacer(), stateBadge], vertical: false)

    let statusText: String
    if targetCLI == .claude {
      statusText = interfaceCopy.text("profile_wb.official_snap_claude_note")
    } else if current == nil {
      statusText = interfaceCopy.text("profile_wb.official_snap_codex_new", ["path": pathText])
    } else {
      statusText = interfaceCopy.text("profile_wb.official_snap_codex_saved")
    }
    let statusLabel = PaxText.label(
      statusText, font: PaxTheme.Typography.caption(), secondary: true, wrapping: true)

    let launchBtn = PaxButton(
      hasLogin ? .secondary : .prominent,
      title: interfaceCopy.text("profile_wb.official_open_terminal", ["cmd": loginCmd]),
      target: self, action: #selector(handleLaunchTerminalLogin))
    let copyBtn = PaxButton(
      .secondary,
      title: interfaceCopy.text("profile_wb.official_copy_short"),
      target: self, action: #selector(handleCopyLoginCommand))
    let btnRow = AIUsageLayout.stack([launchBtn, copyBtn, spacer()], vertical: false)
    btnRow.spacing = PaxTheme.Spacing.tight

    let stack = AIUsageLayout.stack([headRow, statusLabel, btnRow])
    stack.spacing = PaxTheme.Spacing.tight
    let card = PaxCard(
      insets: NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14), style: .inset)
    card.contentView = stack
    card.heightAnchor.constraint(equalTo: stack.heightAnchor, constant: 24).isActive = true
    return card
  }

  @objc private func handleLaunchTerminalLogin() {
    let cli = current?.nativeCLI ?? newNativeCLI ?? .codex
    let cmd = cli == .codex ? "codex login" : "claude auth login"
    let scriptURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("pax-\(cli.code)-login-\(UUID().uuidString.prefix(8)).command")
    let scriptBody = """
      #!/bin/zsh -il
      export PATH="$HOME/.local/bin:$HOME/.claude/local:/opt/homebrew/bin:/usr/local/bin:$PATH"
      clear
      echo "=== Pax Connect: \(cmd) ==="
      echo ""
      if ! command -v \(cli == .codex ? "codex" : "claude") >/dev/null 2>&1; then
        echo "未找到 \(cli == .codex ? "codex" : "claude") 命令，请先确认已安装并加入 PATH。"
      else
        \(cmd)
      fi
      echo ""
      echo "完成后请切回 Pax Connect，系统将自动刷新登录态。"
      """
    do {
      try scriptBody.write(to: scriptURL, atomically: true, encoding: .utf8)
      try FileManager.default.setAttributes(
        [.posixPermissions: NSNumber(value: 0o700)], ofItemAtPath: scriptURL.path)
      let terminalURL = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
      let config = NSWorkspace.OpenConfiguration()
      config.activates = true
      if FileManager.default.fileExists(atPath: terminalURL.path) {
        NSWorkspace.shared.open(
          [scriptURL], withApplicationAt: terminalURL, configuration: config
        ) { [weak self] _, error in
          Task { @MainActor [weak self] in
            guard let self else { return }
            if error != nil {
              self.fallbackCopyLoginCommand(cmd)
            } else {
              self.showFeedback(
                self.interfaceCopy.text("profile_wb.official_terminal_opened", ["cmd": cmd]),
                isError: false)
            }
          }
        }
      } else if NSWorkspace.shared.open(scriptURL) {
        showFeedback(
          interfaceCopy.text("profile_wb.official_terminal_opened", ["cmd": cmd]), isError: false)
      } else {
        fallbackCopyLoginCommand(cmd)
      }
      Task {
        try? await Task.sleep(for: .seconds(15))
        try? FileManager.default.removeItem(at: scriptURL)
      }
    } catch {
      fallbackCopyLoginCommand(cmd)
    }
  }

  private func fallbackCopyLoginCommand(_ cmd: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(cmd, forType: .string)
    showFeedback(interfaceCopy.text("profile_wb.official_copied", ["cmd": cmd]), isError: false)
  }

  @objc private func handleCopyLoginCommand() {
    let cli = current?.nativeCLI ?? newNativeCLI ?? .codex
    let cmd = cli == .codex ? "codex login" : "claude auth login"
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(cmd, forType: .string)
    showFeedback(interfaceCopy.text("profile_wb.official_copied", ["cmd": cmd]), isError: false)
  }

  func buildModelsAndBillingTab() -> [NSView] {
    guard let p = current else { return [] }
    var views: [NSView] = []

    let allIDs = Array(Set(p.catalog.map(\.id) + Array(draft.modelMultipliers.keys)))
    let usedIDs = allIDs.filter {
      store.usageSummary(model: $0, profile: p.id, lifetime: true).count > 0
    }.sorted {
      let a = store.usageSummary(model: $0, profile: p.id, lifetime: true).cost
      let b = store.usageSummary(model: $1, profile: p.id, lifetime: true).cost
      return a != b ? a > b : $0 < $1
    }
    let unusedIDs = allIDs.filter {
      store.usageSummary(model: $0, profile: p.id, lifetime: true).count == 0
    }.sorted()

    let titleLabel = PaxText.label(
      interfaceCopy.text("profile_wb.billing_title"),
      font: PaxTheme.Typography.label(size: 13, weight: .semibold), wrapping: false)
    let countSub = PaxText.label(
      interfaceCopy.text(
        "profile_wb.billing_subtitle",
        [
          "count": String(usedIDs.count),
          "rate": AIUsageFormatting.multiplier(p.multiplier),
        ]),
      font: PaxTheme.Typography.caption(), secondary: true, wrapping: false)
    let refreshBtn = actions.button(
      store.configuration.loading
        ? interfaceCopy.text("profile_section.loading")
        : interfaceCopy.text("profile_section.refresh_models"),
      enabled: !store.preview && !store.configuration.loading && store.configuration.available
    ) { [weak self] in
      guard let self else { return }
      Task { [weak self] in
        guard let self else { return }
        _ = await self.store.configuration.refreshModels(p.id)
        self.rebuildBody(resetScroll: false)
      }
    }
    refreshBtn.capsule = false
    refreshBtn.image = PaxIcon.image("arrow.clockwise", size: 11.5, weight: .medium)
    refreshBtn.setContentCompressionResistancePriority(.required, for: .horizontal)
    let cardHead = AIUsageLayout.stack(
      [titleLabel, countSub, spacer(), refreshBtn], vertical: false)
    cardHead.spacing = 6

    var tableRows: [NSView] = [cardHead, modelColumnHeaderBar()]

    if usedIDs.isEmpty && unusedIDs.isEmpty {
      tableRows.append(
        PaxText.label(
          interfaceCopy.text("profile_wb.billing_empty"),
          font: PaxTheme.Typography.caption(), secondary: true))
    } else {
      for (idx, modelID) in usedIDs.enumerated() {
        if idx > 0 { tableRows.append(thinDivider()) }
        tableRows.append(modelTableRow(modelID, profile: p))
      }
      if !unusedIDs.isEmpty {
        if !usedIDs.isEmpty { tableRows.append(thinDivider()) }
        let toggleTitle: String
        if showUnusedModels {
          toggleTitle = interfaceCopy.text(
            "profile_wb.billing_collapse_unused", ["count": String(unusedIDs.count)])
        } else if usedIDs.isEmpty {
          toggleTitle = interfaceCopy.text(
            "profile_wb.billing_expand_available", ["count": String(unusedIDs.count)])
        } else {
          toggleTitle = interfaceCopy.text(
            "profile_wb.billing_expand_unused", ["count": String(unusedIDs.count)])
        }
        let toggleBtn = actions.button(toggleTitle) { [weak self] in
          guard let self else { return }
          self.showUnusedModels.toggle()
          self.rebuildBody(resetScroll: false)
        }
        toggleBtn.compactStyle = .text
        toggleBtn.trailingImage = PaxIcon.image(
          showUnusedModels ? "chevron.up" : "chevron.right", size: 10, weight: .semibold)
        tableRows.append(AIUsageLayout.wrap(toggleBtn))
        if showUnusedModels {
          for (idx, modelID) in unusedIDs.enumerated() {
            if idx > 0 { tableRows.append(thinDivider()) }
            tableRows.append(modelTableRow(modelID, profile: p))
          }
        }
      }
    }

    let modelCard = PaxCard(
      insets: NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14), style: .routesSection)
    let modelStack = AIUsageLayout.stack(tableRows)
    modelStack.spacing = 8
    modelCard.contentView = modelStack
    modelCard.heightAnchor.constraint(equalTo: modelStack.heightAnchor, constant: 24).isActive =
      true
    views.append(modelCard)

    let repriceTitle = PaxText.label(
      interfaceCopy.text("profile_wb.billing_reprice_title"),
      font: PaxTheme.Typography.label(size: 13, weight: .semibold), wrapping: false)
    let toggleBtn = actions.button(
      interfaceCopy.text(
        repriceExpanded ? "profile_wb.billing_collapse" : "profile_wb.billing_expand")
    ) { [weak self] in
      guard let self else { return }
      self.repriceExpanded.toggle()
      self.rebuildBody(resetScroll: false)
    }
    toggleBtn.compactStyle = .text
    toggleBtn.trailingImage = PaxIcon.image(
      repriceExpanded ? "chevron.up" : "chevron.down", size: 10, weight: .semibold)
    let discHead = AIUsageLayout.stack([repriceTitle, spacer(), toggleBtn], vertical: false)

    var discItems: [NSView] = [discHead]
    if repriceExpanded {
      discItems.append(thinDivider())
      let control: AIRepriceControl
      if let existing = repriceControl {
        control = existing
        control.view.removeFromSuperview()
      } else {
        let created = AIRepriceControl(
          profileID: p.id, flow: AIRepriceFlow(data: store.data), todayOnly: false,
          compactLayout: true,
          now: { [store] in store.now }, calendar: store.calendar, context: interfaceCopy.context)
        created.blockReason = { [weak self] in
          self?.isDirty == true
            ? self?.interfaceCopy.text("profile_editor.save_multiplier_first") : nil
        }
        repriceControl = created
        control = created
      }
      control.setModels(allIDs.sorted())
      discItems.append(control.view)
    }
    let discCard = PaxCard(
      insets: NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14), style: .inset)
    let discStack = AIUsageLayout.stack(discItems)
    discStack.spacing = 10
    discCard.contentView = discStack
    discCard.heightAnchor.constraint(equalTo: discStack.heightAnchor, constant: 24).isActive = true
    views.append(discCard)

    return views
  }

  private func thinDivider() -> NSView {
    let sep = AIUsageLayout.separator()
    sep.heightAnchor.constraint(equalToConstant: 1).isActive = true
    return sep
  }

  private func modelColumnHeaderBar() -> NSView {
    let c1 = PaxText.label(
      interfaceCopy.text("profile_section.model_id"), font: PaxTheme.Typography.caption(),
      secondary: true)
    let c2 = PaxText.label(
      interfaceCopy.text("ai_usage.column.tokens"), font: PaxTheme.Typography.caption(),
      secondary: true)
    c2.widthAnchor.constraint(equalToConstant: 52).isActive = true
    let c3 = PaxText.label(
      interfaceCopy.text("profile_section.official_channel_cost"),
      font: PaxTheme.Typography.caption(),
      secondary: true)
    c3.widthAnchor.constraint(equalToConstant: 124).isActive = true
    let c4 = PaxText.label(
      interfaceCopy.text("profile_wb.billing_col_rate"), font: PaxTheme.Typography.caption(),
      secondary: true)
    c4.alignment = .right
    c4.widthAnchor.constraint(equalToConstant: 74).isActive = true
    let row = AIUsageLayout.stack([c1, spacer(), c2, c3, c4], vertical: false)
    row.spacing = 8

    let bg = PaxCard(
      insets: NSEdgeInsets(top: 6, left: 8, bottom: 6, right: 8), style: .inset)
    bg.contentView = row
    bg.heightAnchor.constraint(equalTo: row.heightAnchor, constant: 12).isActive = true
    return bg
  }

  private func modelTableRow(_ modelID: String, profile p: AIProfile) -> NSView {
    let usage = store.usageSummary(model: modelID, profile: p.id, lifetime: true)
    let idLabel = PaxText.label(
      modelID, font: PaxTheme.Typography.label(size: 12.5, weight: .medium), wrapping: false)
    idLabel.lineBreakMode = .byTruncatingTail
    idLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    let tokLabel = PaxText.label(
      usage.count > 0 ? AIUsageFormatting.tokens(usage.tokens) : "—",
      font: PaxTheme.Typography.time, wrapping: false)
    tokLabel.widthAnchor.constraint(equalToConstant: 52).isActive = true

    let feeLabel = NSTextField(labelWithString: "")
    feeLabel.isEditable = false
    feeLabel.isBordered = false
    feeLabel.drawsBackground = false
    if usage.count > 0 {
      let attr = NSMutableAttributedString(
        string: usage.officialCostLabel,
        attributes: [
          .font: PaxTheme.Typography.time,
          .foregroundColor: AIUsageCostDisplay.officialColor,
        ])
      attr.append(
        NSAttributedString(
          string: " / ",
          attributes: [
            .font: PaxTheme.Typography.time,
            .foregroundColor: PaxTheme.Color.textSecondary,
          ]))
      attr.append(
        NSAttributedString(
          string: usage.costLabel,
          attributes: [
            .font: PaxTheme.Typography.time,
            .foregroundColor: AIUsageCostDisplay.channelColor,
          ]))
      feeLabel.attributedStringValue = attr
    } else {
      feeLabel.stringValue = "—"
      feeLabel.font = PaxTheme.Typography.time
      feeLabel.textColor = PaxTheme.Color.textSecondary
    }
    feeLabel.widthAnchor.constraint(equalToConstant: 124).isActive = true

    let rateField = CompactRateField(
      value: draft.modelMultipliers[modelID] ?? "",
      placeholder: AIUsageFormatting.multiplierInput(p.multiplier))
    rateField.identifier = NSUserInterfaceItemIdentifier("model-rate:" + modelID)
    rateField.delegate = self
    let xMark = PaxText.label("×", font: PaxTheme.Typography.caption(), secondary: true)
    let rateWrap = AIUsageLayout.stack([rateField, xMark], vertical: false)
    rateWrap.spacing = 4
    rateWrap.widthAnchor.constraint(equalToConstant: 74).isActive = true

    let row = AIUsageLayout.stack(
      [idLabel, spacer(), tokLabel, feeLabel, rateWrap], vertical: false)
    row.spacing = 8
    row.edgeInsets = NSEdgeInsets(top: 2, left: 8, bottom: 2, right: 8)
    return row
  }
}

/// Compact 26pt vertically centered rounded monospaced text field with keyboard focus ring feedback.
@MainActor
private final class CompactRateField: NSTextField {
  init(value: String, placeholder: String) {
    super.init(frame: .zero)
    cell = CompactRateFieldCell(textCell: value)
    isEditable = true
    isSelectable = true
    stringValue = value
    placeholderString = placeholder
    alignment = .right
    font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    textColor = PaxTheme.Routes.text
    isBordered = false
    isBezeled = false
    drawsBackground = false
    focusRingType = .exterior
    NSLayoutConstraint.activate([
      widthAnchor.constraint(equalToConstant: 58),
      heightAnchor.constraint(equalToConstant: 26),
    ])
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }
  override func draw(_ dirtyRect: NSRect) {
    let focused = currentEditor() != nil
    effectiveAppearance.performAsCurrentDrawingAppearance {
      let shape = NSBezierPath(
        roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
      PaxTheme.Routes.canvas.setFill()
      shape.fill()
      (focused ? PaxTheme.Color.accent : PaxTheme.Routes.edge).setStroke()
      shape.lineWidth = focused ? 1.5 : PaxTheme.Layout.cardBorder
      shape.stroke()
    }
    super.draw(dirtyRect)
  }
}

private final class CompactRateFieldCell: NSTextFieldCell {
  override func drawingRect(forBounds rect: NSRect) -> NSRect {
    let base = super.drawingRect(forBounds: rect)
    let h = cellSize.height
    return NSRect(
      x: rect.minX + 6, y: rect.midY - h / 2,
      width: max(0, base.width - 12), height: h)
  }
  override func edit(
    withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?,
    event: NSEvent?
  ) {
    super.edit(
      withFrame: drawingRect(forBounds: rect), in: controlView, editor: textObj, delegate: delegate,
      event: event)
  }
  override func select(
    withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?,
    start selStart: Int, length selLength: Int
  ) {
    super.select(
      withFrame: drawingRect(forBounds: rect), in: controlView, editor: textObj, delegate: delegate,
      start: selStart, length: selLength)
  }
}
