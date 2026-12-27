import AppKit
import Observation
import PaxCore
import PaxUI

/// Unified Create & Edit Chained Proxy sheet matching the light-mode interactive prototype 1:1.
@MainActor
final class RouteChainController: RouteModalController, NSTextFieldDelegate, NSPopoverDelegate {
  enum Mode {
    case create(initialFinalID: String, onCreated: (String, Bool) -> Void)
    case edit(routeID: String, onSaved: () -> Void)
  }

  override var maximumPresentationWidth: CGFloat? { 584 }

  let store: RouteWorkbenchStore
  let mode: Mode

  var frontID: String?
  var finalID: String?
  var frozenFront: NodeProfile?
  var frozenFinal: NodeProfile?
  var nameValue = ""
  var userEditedNameInCreate = false
  var activateImmediately = true
  var saving = false
  private var observing = false

  var origFrontID: String?
  var origFinalID: String?
  var origName = ""
  var origRevision: UInt64 = 0
  var isCurrentRoute = false

  let statusPillsRow = NSStackView()
  let brokenBanner = BrokenFrontBanner()
  let frontDiffPill = RouteChainPill(hPad: 5, vPad: 1, cornerRadius: 5)
  let finalDiffPill = RouteChainPill(hPad: 5, vPad: 1, cornerRadius: 5)
  let frontButton = RouteChainSelectorButton()
  let finalButton = RouteChainSelectorButton()
  var swapButton: RouteChainSwapButton!
  let topologyView = RouteChainTopologyView()
  let nameField = InlineChainNameField()
  let syncNameButton = RouteChainPillButton()
  let resetNameButton = RouteChainPillButton()
  let inlineErrorLabel = NSTextField(wrappingLabelWithString: "")

  let footerDivider = NSView()
  let activateCheckbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
  let createSubNote = NSTextField(labelWithString: "")
  let createLeftStack = NSStackView()
  let editStatusDot = NSView()
  let editStatusLabel = NSTextField(wrappingLabelWithString: "")
  let editLeftStack = NSStackView()
  let revertButton = AmberRevertButton()
  var cancelButton: PaxRouteButton!
  var primaryButton: PaxRouteButton!

  var activePopover: NSPopover?
  var activePopoverSlot: String?

  convenience init(
    store: RouteWorkbenchStore, finalID: String, completed: @escaping (String) -> Void
  ) {
    self.init(store: store, finalID: finalID) { id, _ in completed(id) }
  }

  init(
    store: RouteWorkbenchStore, finalID: String, completed: @escaping (String, Bool) -> Void
  ) {
    self.store = store
    self.mode = .create(initialFinalID: finalID, onCreated: completed)
    self.finalID = finalID
    self.frozenFinal = store.node(finalID)
    super.init(
      title: "创建链式代理",
      subtitle: "可视化串联中转与固定落地，告别手写 detour",
      size: NSSize(width: 584, height: 486),
      style: .auxiliary,
      symbol: "point.3.connected.trianglepath.dotted",
      tone: .purple)
  }

  init(store: RouteWorkbenchStore, editingID: String, completed: @escaping () -> Void = {}) {
    self.store = store
    self.mode = .edit(routeID: editingID, onSaved: completed)
    super.init(
      title: "修改链式代理",
      subtitle: "可同时调整前置中转、最终出口与名称，原节点凭据保持独立",
      size: NSSize(width: 584, height: 500),
      style: .auxiliary,
      symbol: "point.3.connected.trianglepath.dotted",
      tone: .purple)
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  var isEnglish: Bool { interfaceCopy.context.language == .english }
  var isEditMode: Bool {
    if case .edit = mode { return true }
    return false
  }
  var editingRouteID: String? {
    if case .edit(let id, _) = mode { return id }
    return nil
  }

  override func loadView() {
    super.loadView()
    initializeState()
    configureHeader()
    buildBody()
    pane.setActions([])
    render()
  }

  override func viewWillAppear() {
    super.viewWillAppear()
    startObserving()
  }

  override func viewDidDisappear() {
    super.viewDidDisappear()
    observing = false
    activePopover?.performClose(nil)
  }

  private func initializeState() {
    switch mode {
    case .create(let initialFinalID, _):
      finalID = initialFinalID
      frozenFinal = store.node(initialFinalID)
      activateImmediately = store.canSelectRoute
      let candidates = allNormalNodes().filter { $0.id != initialFinalID }
      if let preferred = preferredFront(from: candidates, final: frozenFinal) {
        frontID = preferred.id
        frozenFront = preferred
      }
      nameValue = suggestedName()
    case .edit(let routeID, _):
      let node = store.node(routeID)
      let chain = store.info(routeID, context: interfaceCopy.context).chain
      origFrontID = chain?.front
      origFinalID = chain?.final
      origName = node?.name ?? ""
      origRevision = node?.revision ?? 0
      isCurrentRoute = store.isCurrent(routeID)
      frontID = origFrontID
      finalID = origFinalID
      frozenFront = origFrontID.flatMap { store.node($0) }
      frozenFinal = origFinalID.flatMap { store.node($0) }
      nameValue = origName
    }
  }

  private func configureHeader() {
    if isEditMode {
      pane.applyTitle(isEnglish ? "Edit Chained Proxy" : "修改链式代理")
      pane.applySubtitle(
        isEnglish
          ? "Update relay, final exit, or name; credentials remain on source routes"
          : "可同时调整前置中转、最终出口与名称，原节点凭据保持独立")
    } else {
      pane.applyTitle(isEnglish ? "Create Chained Proxy" : "创建链式代理")
      pane.applySubtitle(
        isEnglish
          ? "Chain a relay and fixed landing exit visually without hand-writing detour"
          : "可视化串联中转与固定落地，告别手写 detour")
    }
    statusPillsRow.orientation = .horizontal
    statusPillsRow.alignment = .centerY
    statusPillsRow.spacing = 6
    pane.identityActions.insertArrangedSubview(statusPillsRow, at: 0)
  }

  private func buildBody() {
    pane.content.spacing = 14

    brokenBanner.onQuickPick = { [weak self] in self?.openPicker(for: "front") }
    brokenBanner.isHidden = true
    pane.add(brokenBanner)

    let pickerContainer = NSView()
    pickerContainer.translatesAutoresizingMaskIntoConstraints = false

    let frontRow = makeSelectorRow(
      title: isEnglish ? "Front Relay" : "前置中转", diffPill: frontDiffPill, button: frontButton)
    let finalRow = makeSelectorRow(
      title: isEnglish ? "Final Exit" : "最终出口", diffPill: finalDiffPill, button: finalButton)

    frontButton.onTap = { [weak self] in self?.openPicker(for: "front") }
    finalButton.onTap = { [weak self] in self?.openPicker(for: "final") }

    let rowsStack = NSStackView(views: [frontRow, finalRow])
    rowsStack.orientation = .vertical
    rowsStack.alignment = .leading
    rowsStack.spacing = 10
    rowsStack.translatesAutoresizingMaskIntoConstraints = false

    swapButton = RouteChainSwapButton(target: self, action: #selector(swapHops))
    swapButton.toolTip =
      isEnglish ? "Swap front relay and final exit" : "互换前置中转与最终出口"

    pickerContainer.addSubview(rowsStack)
    pickerContainer.addSubview(swapButton)
    NSLayoutConstraint.activate([
      rowsStack.leadingAnchor.constraint(equalTo: pickerContainer.leadingAnchor),
      rowsStack.topAnchor.constraint(equalTo: pickerContainer.topAnchor),
      rowsStack.bottomAnchor.constraint(equalTo: pickerContainer.bottomAnchor),
      frontRow.widthAnchor.constraint(equalTo: rowsStack.widthAnchor),
      finalRow.widthAnchor.constraint(equalTo: rowsStack.widthAnchor),
      swapButton.leadingAnchor.constraint(equalTo: rowsStack.trailingAnchor, constant: 10),
      swapButton.trailingAnchor.constraint(equalTo: pickerContainer.trailingAnchor),
      swapButton.centerYAnchor.constraint(equalTo: rowsStack.centerYAnchor),
    ])
    pane.add(pickerContainer)

    topologyView.onProbe = { [weak self] in self?.probeLatency() }
    pane.add(topologyView)

    let nameLabel = NSTextField(labelWithString: isEnglish ? "Route Name" : "线路名称")
    nameLabel.font = PaxTheme.Typography.caption()
    nameLabel.textColor = RouteChainPalette.textTertiary
    nameLabel.setContentHuggingPriority(.required, for: .horizontal)

    nameField.delegate = self
    nameField.setAccessibilityLabel(isEnglish ? "Chain route name" : "组合线路名称")

    syncNameButton.configure(
      title: isEnglish ? "Sync Name" : "按新链路命名",
      fg: RouteChainPalette.blue, bg: RouteChainPalette.blueSoft,
      target: self, action: #selector(syncSuggestedName))
    resetNameButton.configure(
      title: isEnglish ? "Reset" : "重置",
      fg: RouteChainPalette.textTertiary, bg: RouteChainPalette.chipBg,
      target: self, action: #selector(resetAutoName))

    let dohIcon = NSImageView(image: PaxRouteIcon.image("lock", size: 11) ?? NSImage())
    dohIcon.contentTintColor = RouteChainPalette.textTertiary
    let dohLabel = NSTextField(labelWithString: isEnglish ? "DNS via Front DoH" : "DNS 经前置 DoH")
    dohLabel.font = PaxTheme.Typography.label(size: 11.5, weight: .regular)
    dohLabel.textColor = RouteChainPalette.textTertiary
    dohLabel.setContentHuggingPriority(.required, for: .horizontal)

    let dohStack = NSStackView(views: [dohIcon, dohLabel])
    dohStack.orientation = .horizontal
    dohStack.alignment = .centerY
    dohStack.spacing = 4
    dohStack.setContentHuggingPriority(.required, for: .horizontal)

    let nameRow = NSStackView(views: [
      nameLabel, nameField, syncNameButton, resetNameButton, dohStack,
    ])
    nameRow.orientation = .horizontal
    nameRow.alignment = .centerY
    nameRow.spacing = 8
    pane.add(nameRow)

    inlineErrorLabel.font = PaxTheme.Typography.caption()
    inlineErrorLabel.textColor = RouteChainPalette.red
    inlineErrorLabel.isHidden = true
    pane.add(inlineErrorLabel)

    footerDivider.wantsLayer = true
    footerDivider.translatesAutoresizingMaskIntoConstraints = false
    footerDivider.heightAnchor.constraint(equalToConstant: 1).isActive = true
    pane.add(footerDivider)

    pane.add(buildFooterBar())
  }

  private func makeSelectorRow(
    title: String, diffPill: RouteChainPill, button: RouteChainSelectorButton
  ) -> NSView {
    let label = NSTextField(labelWithString: title)
    label.font = PaxTheme.Typography.label(size: 12, weight: .medium)
    label.textColor = RouteChainPalette.textSecondary
    label.setContentHuggingPriority(.required, for: .horizontal)

    diffPill.isHidden = true
    let labelStack = NSStackView(views: [label, diffPill])
    labelStack.orientation = .horizontal
    labelStack.alignment = .centerY
    labelStack.spacing = 5
    labelStack.translatesAutoresizingMaskIntoConstraints = false
    labelStack.widthAnchor.constraint(equalToConstant: isEditMode ? 88 : 68).isActive = true

    let row = NSStackView(views: [labelStack, button])
    row.orientation = .horizontal
    row.alignment = .centerY
    row.spacing = 8
    return row
  }

  private func buildFooterBar() -> NSView {
    activateCheckbox.title = isEnglish ? "Switch to this route after creating" : "创建后立即切换使用"
    activateCheckbox.font = PaxTheme.Typography.label(size: 12, weight: .medium)
    activateCheckbox.state = activateImmediately ? .on : .off
    activateCheckbox.isEnabled = store.canSelectRoute
    activateCheckbox.target = self
    activateCheckbox.action = #selector(toggleActivate)

    createSubNote.stringValue =
      isEnglish ? "Original routes are kept; credentials stay separate" : "保留原线路，凭据不复制"
    createSubNote.font = PaxTheme.Typography.label(size: 11.5, weight: .regular)
    createSubNote.textColor = RouteChainPalette.textTertiary

    let subNoteWrap = NSStackView(views: [createSubNote])
    subNoteWrap.edgeInsets = NSEdgeInsets(top: 0, left: 20, bottom: 0, right: 0)

    createLeftStack.orientation = .vertical
    createLeftStack.alignment = .leading
    createLeftStack.spacing = 3
    createLeftStack.addArrangedSubview(activateCheckbox)
    createLeftStack.addArrangedSubview(subNoteWrap)

    editStatusDot.wantsLayer = true
    editStatusDot.translatesAutoresizingMaskIntoConstraints = false
    editStatusDot.layer?.cornerRadius = 4
    editStatusDot.layer?.backgroundColor = RouteChainPalette.blue.cgColor
    NSLayoutConstraint.activate([
      editStatusDot.widthAnchor.constraint(equalToConstant: 8),
      editStatusDot.heightAnchor.constraint(equalToConstant: 8),
    ])

    editStatusLabel.font = PaxTheme.Typography.label(size: 12, weight: .regular)
    editStatusLabel.maximumNumberOfLines = 2
    editStatusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    editLeftStack.orientation = .horizontal
    editLeftStack.alignment = .centerY
    editLeftStack.spacing = 6
    editLeftStack.addArrangedSubview(editStatusDot)
    editLeftStack.addArrangedSubview(editStatusLabel)

    createLeftStack.isHidden = isEditMode
    editLeftStack.isHidden = !isEditMode

    revertButton.title = isEnglish ? "Revert" : "恢复原配置"
    revertButton.target = self
    revertButton.action = #selector(revertChanges)
    revertButton.isHidden = true

    cancelButton = button(interfaceCopy.text("common.cancel"), #selector(close))
    primaryButton = button(
      interfaceCopy.text("action.common.create"), #selector(submit), primary: true)

    let rightStack = NSStackView(views: [revertButton, cancelButton, primaryButton])
    rightStack.orientation = .horizontal
    rightStack.alignment = .centerY
    rightStack.spacing = 8
    rightStack.setContentHuggingPriority(.required, for: .horizontal)

    let spacer = NSView()
    spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

    let leftHolder = NSStackView(views: [createLeftStack, editLeftStack])
    leftHolder.orientation = .horizontal
    leftHolder.alignment = .centerY

    let row = NSStackView(views: [leftHolder, spacer, rightStack])
    row.orientation = .horizontal
    row.alignment = .centerY
    row.spacing = 12
    row.edgeInsets = NSEdgeInsets(top: 2, left: 0, bottom: 2, right: 0)
    return row
  }

  func allNormalNodes() -> [NodeProfile] {
    store.nodes.filter { !$0.hidden && !$0.sourceRemoved && store.info($0.id).chain == nil }
  }

  private func preferredFront(from candidates: [NodeProfile], final: NodeProfile?) -> NodeProfile? {
    let eligible = candidates.filter {
      final?.transport != "quic" || RouteChainPreflight.canCarryQUIC($0)
    }
    let pool = eligible.isEmpty ? candidates : eligible
    guard !pool.isEmpty else { return nil }
    if let cur = store.currentRouteID, let match = pool.first(where: { $0.id == cur }) {
      return match
    }
    var best: NodeProfile?
    var bestRTT = Double.greatestFiniteMagnitude
    for item in pool {
      let m = store.info(item.id, context: interfaceCopy.context).latency
      if let v = m.value, !m.historical, v < bestRTT {
        bestRTT = v
        best = item
      }
    }
    return best ?? pool.first
  }

  func resolvedFront() -> NodeProfile? { frontID.flatMap { store.node($0) } }
  func resolvedFinal() -> NodeProfile? { finalID.flatMap { store.node($0) } }

  func isDirty() -> Bool {
    guard isEditMode else { return true }
    return frontID != origFrontID || finalID != origFinalID
      || nameValue.trimmingCharacters(in: .whitespacesAndNewlines)
        != origName.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  func suggestedName() -> String {
    guard let front = resolvedFront(), let final = resolvedFinal() else {
      return isEditMode ? origName : ""
    }
    let finalInfo = store.info(final.id, context: interfaceCopy.context)
    return RouteDefaultName.chain(
      frontName: front.name, finalName: final.name,
      finalCountry: finalInfo.exitLocation?.country, finalISP: finalInfo.exitLocation?.isp)
  }

  func popoverDidClose(_ notification: Notification) {
    activePopover = nil
    activePopoverSlot = nil
    render()
  }

  private func startObserving() {
    guard !observing else { return }
    observing = true
    observeTick()
  }

  private func observeTick() {
    guard observing else { return }
    withObservationTracking {
      if let f = frontID { _ = store.info(f, context: interfaceCopy.context) }
      if let l = finalID { _ = store.info(l, context: interfaceCopy.context) }
      if let id = editingRouteID { _ = store.info(id, context: interfaceCopy.context) }
      _ = store.isRunning
    } onChange: { [weak self] in
      Task { @MainActor [weak self] in
        guard let self, self.observing else { return }
        self.render()
        self.observeTick()
      }
    }
  }

  func controlTextDidChange(_ obj: Notification) {
    nameValue = nameField.stringValue
    if !isEditMode {
      let suggested = suggestedName()
      userEditedNameInCreate =
        !nameValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && nameValue != suggested
    }
    inlineErrorLabel.isHidden = true
    render()
  }

  @objc private func swapHops() {
    guard let f = frontID, let l = finalID else { return }
    let oldFront = frozenFront
    frontID = l
    finalID = f
    frozenFront = frozenFinal
    frozenFinal = oldFront
    inlineErrorLabel.isHidden = true
    render()
  }

  @objc private func toggleActivate() {
    activateImmediately = activateCheckbox.state == .on
    render()
  }

  @objc private func syncSuggestedName() {
    nameValue = suggestedName()
    render()
  }

  @objc private func resetAutoName() {
    userEditedNameInCreate = false
    nameValue = suggestedName()
    render()
  }

  @objc private func revertChanges() {
    frontID = origFrontID
    finalID = origFinalID
    frozenFront = origFrontID.flatMap { store.node($0) }
    frozenFinal = origFinalID.flatMap { store.node($0) }
    nameValue = origName
    inlineErrorLabel.isHidden = true
    render()
  }

  private func probeLatency() {
    let hopsChanged = isEditMode && (frontID != origFrontID || finalID != origFinalID)
    if let editID = editingRouteID, !hopsChanged, store.canTest(editID) {
      store.perform(.test(editID, .latency))
    } else if let f = frontID, store.canTest(f) {
      store.perform(.test(f, .latency))
    }
    render()
  }

  override func showError(_ error: Error) {
    let text =
      (error as? ProxyRouteDraft.Validation)?.message(context: interfaceCopy.context)
      ?? (error as? RouteWorkbenchStore.EditError)?.message(context: interfaceCopy.context)
      ?? ProductErrorPresentation.display(error, context: interfaceCopy.context)
    inlineErrorLabel.stringValue = text
    inlineErrorLabel.isHidden = false
    pane.invalidateContentSize()
  }

  @objc func submit() { submitChain() }
}
