import AppKit
import Observation
import PaxCore
import PaxUI

@MainActor
final class RouteImportController: RouteModalController, NSTextViewDelegate {
  override var localizedTitleKey: String? { "routes.import" }
  override var localizedSubtitleKey: String? { "modal.route.import_note" }

  private let store: RouteWorkbenchStore
  private let session: RouteImportSession
  private let bodyStack = NSStackView()
  private let input = NSTextView()
  private let inputScroll = NSScrollView()
  private let pasteRow = NSStackView()
  private let spinner = NSProgressIndicator()
  private let statusLabel = PaxRouteText.label("", font: PaxTheme.Typography.caption())
  private let errorList = NSStackView()
  private let summaryRow = NSStackView()
  private let resultCard = PaxCard(insets: NSEdgeInsets(), style: .routesSection)
  private let resultTable = RouteImportResultTable()
  private lazy var pasteButton = button(interfaceCopy.text("app.paste"), #selector(pasteLink))
  private lazy var inputGroupButton: PaxRouteButton = {
    let b = PaxRouteButton("分组：默认", symbol: "folder", style: .quiet)
    b.showsDisclosure = true
    b.target = self
    b.action = #selector(chooseInputGroup)
    b.setAccessibilityIdentifier("import-target-group")
    return b
  }()
  private var targetGroup: RouteGroupTarget = .defaultGroup
  private var assignedBatchID: UUID?
  private var assignedGroupName: String?
  private var lastObservedCount = 0
  private var lastRenderedMode: Bool?
  private var lastResultHeaderKey = ""
  private let initialInput: String?
  private let onSwitchToManual: (() -> Void)?

  init(
    store: RouteWorkbenchStore, initialInput: String? = nil,
    onSwitchToManual: (() -> Void)? = nil
  ) {
    self.store = store
    self.initialInput = initialInput
    self.onSwitchToManual = onSwitchToManual
    self.session = store.makeImportSession()
    self.targetGroup = RouteGroupPicker.defaultTarget(for: store)
    super.init(
      title: "导入线路", subtitle: "分享链接、HTTPS 订阅地址、Clash YAML 或 sing-box JSON",
      symbol: "square.and.arrow.down")
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  override func loadView() {
    super.loadView()
    if let onSwitchToManual {
      RouteAddModeTabs.install(
        in: pane.header,
        selected: "import",
        canImport: store.canImport,
        canManual: store.canCreateProxy,
        context: interfaceCopy.context
      ) { [weak self] in
        guard let self else { return }
        self.presentingViewController?.dismiss(self)
        DispatchQueue.main.async { onSwitchToManual() }
      }
    }
    input.isRichText = false
    input.font = PaxTheme.Typography.label()
    input.setAccessibilityLabel(self.interfaceCopy.text("action.routes.import_input_ax"))
    input.setAccessibilityIdentifier("import-input")
    input.isAutomaticQuoteSubstitutionEnabled = false
    input.isAutomaticDashSubstitutionEnabled = false
    input.delegate = self

    inputScroll.hasVerticalScroller = true
    inputScroll.borderType = .bezelBorder
    inputScroll.documentView = input
    input.frame = NSRect(
      origin: .zero,
      size: NSSize(
        width: preferredContentSize.width - PaxTheme.Spacing.page * 2,
        height: PaxTheme.Layout.galleryTable))
    input.textContainer?.widthTracksTextView = true
    inputScroll.heightAnchor.constraint(equalToConstant: PaxTheme.Layout.galleryTable).isActive =
      true

    spinner.style = .spinning
    spinner.controlSize = .small
    spinner.isDisplayedWhenStopped = false
    spinner.isHidden = true
    statusLabel.lineBreakMode = .byTruncatingTail
    statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    pasteRow.orientation = .horizontal
    pasteRow.alignment = .centerY
    pasteRow.spacing = PaxTheme.Spacing.tight
    pasteRow.detachesHiddenViews = true
    pasteRow.addArrangedSubview(pasteButton)
    pasteRow.addArrangedSubview(spinner)
    pasteRow.addArrangedSubview(statusLabel)
    pasteRow.addArrangedSubview(NSView())
    pasteRow.addArrangedSubview(inputGroupButton)
    updateInputGroupTitle()

    errorList.orientation = .vertical
    errorList.alignment = .leading
    errorList.spacing = 4

    summaryRow.orientation = .horizontal
    summaryRow.alignment = .centerY
    summaryRow.spacing = PaxTheme.Spacing.tight

    resultTable.onDelete = { [weak self] id in
      Task { @MainActor [weak self] in _ = try? await self?.store.routes?.deleteRoutes([id]) }
    }
    resultCard.contentView = resultTable

    // Single compact body stack eliminates hidden-view dead whitespace above and below.
    bodyStack.orientation = .vertical
    bodyStack.alignment = .leading
    bodyStack.spacing = 10
    bodyStack.detachesHiddenViews = true
    for child in [inputScroll, pasteRow, errorList, summaryRow, resultCard] {
      bodyStack.addArrangedSubview(child)
      child.widthAnchor.constraint(equalTo: bodyStack.widthAnchor).isActive = true
    }
    pane.add(bodyStack)
    observe()
    if let initialInput, !initialInput.isEmpty {
      input.string = initialInput
      lastObservedCount = initialInput.utf8.count
      DispatchQueue.main.async { [weak self] in
        guard let self, !self.session.committing else { return }
        self.session.recognize(initialInput, immediate: true)
      }
    }
  }

  private var isResultMode: Bool {
    session.finished && (session.phase == .completed || session.phase == .partial)
  }

  private func observe() {
    withObservationTracking {
      let inResult = isResultMode
      let batch = store.routes?.recentImport
      let routes = store.routes?.routes ?? []
      let currentRouteID = store.currentRouteID ?? ""

      input.isEditable = !session.committing
      pane.status.stringValue = ""
      pane.status.isHidden = true
      pasteButton.isEnabled = !session.committing
      inputGroupButton.isEnabled = !session.committing && store.canManageGroups
      inputGroupButton.isHidden = !store.canManageGroups

      var layoutChanged = lastRenderedMode != inResult
      lastRenderedMode = inResult

      inputScroll.isHidden = inResult
      pasteRow.isHidden = inResult
      summaryRow.isHidden = !inResult

      if inResult {
        errorList.isHidden = true
        if renderResultState(batch: batch, routes: routes, currentRouteID: currentRouteID) {
          layoutChanged = true
        }
      } else {
        resultCard.isHidden = true
        lastResultHeaderKey = ""
        renderInputState()
        layoutChanged = true
      }
      if layoutChanged {
        pane.invalidateContentSize()
      }
    } onChange: { [weak self] in
      Task { @MainActor [weak self] in self?.observe() }
    }
  }

  private func renderInputState() {
    let isLoading =
      session.phase == .reading || session.phase == .downloading || session.phase == .importing
    spinner.isHidden = !isLoading
    if isLoading {
      spinner.startAnimation(nil)
    } else {
      spinner.stopAnimation(nil)
    }

    let errors = (session.preview?.items ?? []).filter { !$0.errorCode.isEmpty }
    let inlineText: String
    let showDetailRows: Bool
    if session.phase == .failed && errors.count == 1 {
      let item = errors[0]
      if item.errorCode == "route_link_invalid" || item.errorCode == "subscription_format_unsupported" {
        inlineText = "未识别到有效线路，请粘贴分享链接、订阅地址或配置文件"
      } else {
        inlineText =
          "无法导入："
          + ProductErrorPresentation.message(
            ProductError(code: item.errorCode), context: interfaceCopy.context)
      }
      showDetailRows = false
    } else if session.phase == .failed && errors.count > 1 {
      inlineText = "有 \(errors.count) 条内容无法识别，请检查以下条目"
      showDetailRows = true
    } else {
      inlineText = session.message(context: interfaceCopy.context)
      showDetailRows = !errors.isEmpty
    }

    statusLabel.stringValue = inlineText
    statusLabel.isHidden = inlineText.isEmpty
    statusLabel.textColor =
      session.phase == .failed ? PaxTheme.Color.error : .secondaryLabelColor

    let close = button(
      session.busy
        ? self.interfaceCopy.text("common.cancel")
        : self.interfaceCopy.text("profile_editor.close"), #selector(close))
    close.isEnabled = !session.committing
    let retry = button(self.interfaceCopy.text("ai_usage.retry"), #selector(retryImport))
    retry.isEnabled = !session.busy && session.phase == .failed
    pane.setActions(session.phase == .failed ? [close, retry] : [close])

    clearStack(errorList)
    if showDetailRows {
      for item in errors.prefix(8) {
        errorList.addArrangedSubview(makeErrorLabel(item))
      }
      if errors.count > 8 {
        let more = PaxRouteText.label(
          "另有 \(errors.count - 8) 条无效项未展开", font: PaxTheme.Typography.caption(),
          secondary: true)
        errorList.addArrangedSubview(more)
      }
    }
    errorList.isHidden = errorList.arrangedSubviews.isEmpty
  }

  /// Returns true only when visible row count or summary header changed (prevents rebuilds during background tests).
  private func renderResultState(
    batch: RecentImportBatch?, routes: [NodeProfile], currentRouteID: String
  ) -> Bool {
    let nodesByID = Dictionary(uniqueKeysWithValues: routes.map { ($0.id, $0) })
    let importedNodes = (batch?.routeIDs ?? []).compactMap { nodesByID[$0] }
    let errors = (session.preview?.items ?? []).filter { !$0.errorCode.isEmpty }

    var tableRows: [RouteImportResultTable.Row] = importedNodes.map { node in
      let (flag, cleanName) = RouteRegionFlag.extract(from: node.name)
      return .init(
        id: node.id,
        title: flag.map { "\($0) \(cleanName)" } ?? cleanName,
        subtitle: "\(node.server):\(node.port)",
        protocolLabel: RouteRegionFlag.protocolLabel(for: node.protocolName),
        deletable: node.id != currentRouteID,
        isError: false)
    }
    for item in errors {
      tableRows.append(
        .init(
          id: "err:" + item.id, title: errorText(item), subtitle: "", protocolLabel: "",
          deletable: false, isError: true))
    }

    let tableChanged = resultTable.apply(tableRows)
    resultCard.isHidden = tableRows.isEmpty

    // Automatically assign newly imported local routes to the pre-selected group once.
    if let batch, batch.sourceName.isEmpty, !importedNodes.isEmpty,
      targetGroup != .defaultGroup, assignedBatchID != batch.id
    {
      assignedBatchID = batch.id
      let ids = importedNodes.map(\.id)
      let chosen = targetGroup
      Task { @MainActor [weak self] in
        guard let self else { return }
        if let name = try? await RouteGroupPicker.assign(
          routeIDs: ids, target: chosen, store: self.store)
        {
          self.assignedGroupName = name
          self.lastResultHeaderKey = ""
          self.observe()
        }
      }
    }

    let protoCount = Set(importedNodes.map { $0.protocolName.lowercased() }).count
    let groupTag = assignedGroupName ?? ""
    let headerKey =
      "\(importedNodes.count)|\(protoCount)|\(batch?.skippedDuplicates ?? 0)|\(batch?.failedCount ?? 0)|\(groupTag)"
    guard headerKey != lastResultHeaderKey else { return tableChanged }
    lastResultHeaderKey = headerKey

    clearStack(summaryRow)
    let check = NSImageView()
    check.image = PaxRouteIcon.image("checkmark.circle.fill")
    check.contentTintColor = .systemGreen
    let headline = NSTextField(
      labelWithString: importedNodes.isEmpty
        ? "线路均已存在，未新增重复项"
        : "已导入 \(importedNodes.count) 条线路")
    headline.font = PaxTheme.Typography.label(size: 13.5, weight: .semibold)

    var metaParts: [String] = []
    if protoCount > 1 { metaParts.append("\(protoCount) 种协议") }
    if let dup = batch?.skippedDuplicates, dup > 0 { metaParts.append("跳过 \(dup) 条重复") }
    if let failed = batch?.failedCount, failed > 0 { metaParts.append("\(failed) 条无效") }
    let meta = PaxRouteText.label(
      metaParts.joined(separator: " · "), font: PaxTheme.Typography.caption(), secondary: true)

    summaryRow.addArrangedSubview(check)
    summaryRow.addArrangedSubview(headline)
    summaryRow.addArrangedSubview(NSView())
    if !metaParts.isEmpty { summaryRow.addArrangedSubview(meta) }
    if !importedNodes.isEmpty && store.canManageGroups && (batch?.sourceName.isEmpty ?? true) {
      let assignBtn = PaxRouteButton(
        assignedGroupName.map { "已归入：\($0)" } ?? "归入分组", symbol: "folder", style: .quiet)
      assignBtn.showsDisclosure = true
      assignBtn.target = self
      assignBtn.action = #selector(chooseResultGroup(_:))
      summaryRow.addArrangedSubview(assignBtn)
    }

    var actions: [NSButton] = []
    if !importedNodes.isEmpty {
      actions.append(button("撤销导入", #selector(undoImportedBatch)))
    }
    actions.append(button("继续导入", #selector(continueImporting)))
    actions.append(button("完成", #selector(close), primary: true))
    pane.setActions(actions)
    return true
  }

  private func errorText(_ item: RoutePreviewItem) -> String {
    let details: [String?] = [
      item.line > 0
        ? self.interfaceCopy.text(
          "interface_detail.50cf3a22f9", ["arg0": String(describing: item.line)]) : nil,
      item.displayName.isEmpty ? nil : item.displayName,
      item.protocolName.isEmpty ? nil : item.protocolName.uppercased(),
      ProductErrorPresentation.message(
        ProductError(code: item.errorCode), context: self.interfaceCopy.context),
    ]
    return details.compactMap { $0 }.joined(separator: " · ")
  }

  private func makeErrorLabel(_ item: RoutePreviewItem) -> NSTextField {
    let label = NSTextField(wrappingLabelWithString: errorText(item))
    label.font = PaxTheme.Typography.caption()
    label.textColor = PaxTheme.Color.error
    return label
  }

  private func clearStack(_ stack: NSStackView) {
    for child in stack.arrangedSubviews {
      stack.removeArrangedSubview(child)
      child.removeFromSuperview()
    }
  }

  func textDidChange(_ notification: Notification) {
    let current = input.string
    let delta = abs(current.utf8.count - lastObservedCount)
    lastObservedCount = current.utf8.count
    let bulkPaste = delta >= 32 && (current.contains("\n") || current.contains("://"))
    session.recognize(current, immediate: bulkPaste)
  }

  @objc private func pasteLink() {
    guard !session.committing else { return }
    input.string = NSPasteboard.general.string(forType: .string) ?? ""
    lastObservedCount = input.string.utf8.count
    session.recognize(input.string, immediate: true)
  }
  @objc private func retryImport() { session.recognize(input.string, immediate: true) }
  @objc private func undoImportedBatch() {
    guard let ids = store.routes?.recentImport?.routeIDs, !ids.isEmpty else { return }
    Task { @MainActor [weak self] in
      _ = try? await self?.store.routes?.deleteRoutes(ids)
      self?.continueImporting()
    }
  }
  @objc private func continueImporting() {
    input.string = ""
    lastObservedCount = 0
    lastResultHeaderKey = ""
    assignedBatchID = nil
    assignedGroupName = nil
    session.resetForNextImport()
  }
  private func updateInputGroupTitle() {
    inputGroupButton.title = "分组：\(targetGroup.displayName)"
  }
  @objc private func chooseInputGroup() {
    RouteGroupPicker.presentMenu(
      from: inputGroupButton, store: store, selected: targetGroup, includeDefault: true,
      onSelect: { [weak self] target in
        self?.targetGroup = target
        self?.updateInputGroupTitle()
      },
      onNewGroup: { [weak self] in
        guard let self else { return }
        RouteGroupPicker.presentNewGroupPopover(
          from: self.inputGroupButton, store: self.store, context: self.interfaceCopy.context
        ) { [weak self] name in
          self?.targetGroup = .new(name: name)
          self?.updateInputGroupTitle()
        }
      })
  }
  @objc private func chooseResultGroup(_ sender: NSButton) {
    guard let ids = store.routes?.recentImport?.routeIDs, !ids.isEmpty else { return }
    let assignTarget: (RouteGroupTarget) -> Void = { [weak self] target in
      guard let self else { return }
      Task { @MainActor in
        if let name = try? await RouteGroupPicker.assign(
          routeIDs: ids, target: target, store: self.store)
        {
          self.assignedGroupName = name
          self.lastResultHeaderKey = ""
          self.observe()
        }
      }
    }
    RouteGroupPicker.presentMenu(
      from: sender, store: store, selected: nil, includeDefault: false,
      onSelect: assignTarget,
      onNewGroup: { [weak self] in
        guard let self else { return }
        RouteGroupPicker.presentNewGroupPopover(
          from: sender, store: self.store, context: self.interfaceCopy.context
        ) { name in
          assignTarget(.new(name: name))
        }
      })
  }
  override func close() {
    guard !session.committing else { return }
    session.cancelImmediately()
    if let batchID = store.routes?.recentImport?.id {
      let routes = store.routes
      Task { @MainActor in
        try? await Task.sleep(for: .seconds(15))
        if routes?.recentImport?.id == batchID {
          routes?.clearRecentImport()
        }
      }
    }
    super.close()
  }
}
