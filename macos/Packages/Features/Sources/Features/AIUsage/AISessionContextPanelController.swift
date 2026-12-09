import AppKit
import Observation
import PaxCore
import PaxUI

/// Manages the light-porcelain non-activating session-context floating window across
/// 3 cards: full list (`.expanded`), 会话预警 single card (`.warningCard` / 12s `.alert`),
/// and standalone 4.5s recovery card (`.recovery`).
@MainActor
public final class AISessionContextPanelController: NSObject {
  public enum Mode {
    case hidden
    case alert(AISessionMonitorItem)
    case warningCard
    case recovery(AISessionMonitorRecovery)
    case expanded
  }

  public var onOpenSessionAnalysis: ((AISessionKey?) -> Void)?
  public var onVisibilityChange: ((Bool) -> Void)?
  public let isEnglish: Bool
  public var snapshotContentView: NSView { hoverHost }
  public private(set) var mode: Mode = .hidden {
    didSet { onVisibilityChange?(isVisible) }
  }
  public var isVisible: Bool {
    if case .hidden = mode { return false }
    return true
  }

  private let store: AISessionContextMonitorStore
  private let panel: AISessionFloatingPanel
  private let hoverHost = AISessionContextHoverHostView()
  private let surface = NSView()
  private let rootStack = NSStackView()
  private let timerTrack = NSView()
  private let timerFill = NSView()
  private var timerFillWidth: NSLayoutConstraint?

  let headerRow = NSView()
  let recoveryBanner = NSView()
  let recoveryTitle = NSTextField(labelWithString: "")
  let recoverySub = NSTextField(labelWithString: "")
  private let recoveryCard = AISessionContextRecoveryCardView()
  let focusCard = AISessionContextFocusCardView()
  let expandedContainer = NSStackView()
  let listHeaderLabel = NSTextField(labelWithString: "活跃会话（最近 45 分钟）")
  let listCountLabel = NSTextField(labelWithString: "0 个")
  let listScroll = NSScrollView()
  var listScrollHeight: NSLayoutConstraint?
  let listStack = NSStackView()
  let autoAlertCheckbox = NSButton(
    checkboxWithTitle: "需要处理时自动提醒", target: nil, action: nil)
  let emptyLabel = NSTextField(labelWithString: "最近 45 分钟内暂无活跃会话")

  var selectedSessionID: String?
  static let panelWidth: CGFloat = 368
  private var isHovering = false
  private var countdownTimer: Timer?
  private var countdownTotal: TimeInterval = 12
  private var countdownRemaining: TimeInterval = 12
  private var isPreviewMode = false
  private var lastAlertID: String?
  private var lastRecoverySig: String?
  private var observationActive = false

  public init(store: AISessionContextMonitorStore, english: Bool = false) {
    self.store = store
    self.isEnglish = english
    self.panel = AISessionFloatingPanel(
      contentRect: NSRect(x: 0, y: 0, width: Self.panelWidth, height: 240))
    super.init()
    focusCard.isEnglish = english
    recoveryCard.isEnglish = english
    listHeaderLabel.stringValue = english ? "Active Sessions (Last 45m)" : "活跃会话（最近 45 分钟）"
    listCountLabel.stringValue = english ? "0" : "0 个"
    autoAlertCheckbox.title = english ? "Auto-alert on risk" : "需要处理时自动提醒"
    emptyLabel.stringValue = english ? "No active sessions in last 45m" : "最近 45 分钟内暂无活跃会话"
    setupUI()
    wireCallbacks()
    startObserving()
  }

  public func toggleExpanded() {
    switch mode {
    case .expanded:
      hide()
    case .hidden, .alert, .warningCard, .recovery:
      showExpanded()
    }
  }

  public func showExpanded() {
    stopCountdown()
    isPreviewMode = false
    store.dismissAlert()
    store.refreshNow()
    mode = .expanded
    refreshUI()
    showPanelAtTopRight()
  }

  public func showWarningCard() {
    stopCountdown()
    isPreviewMode = false
    store.dismissAlert()
    mode = .warningCard
    refreshUI()
    showPanelAtTopRight()
  }

  public func previewAlert() {
    guard let target = resolveExpandedFocus(store.snapshot) else { return }
    isPreviewMode = true
    mode = .alert(target)
    startCountdown(duration: 12, color: AISessionContextStyle.barColor(target.severity))
    refreshUI()
    showPanelAtTopRight()
  }

  public func previewRecovery() {
    guard let target = resolveExpandedFocus(store.snapshot) else { return }
    let fromK = max(target.contextK, Int(Double(target.limitK) * 0.92))
    let toK = max(32, min(64, Int(Double(target.limitK) * 0.20)))
    let fromCost = max(target.stepCost, 0.08)
    let toCost = max(0.01, fromCost * Double(toK) / Double(max(1, fromK)))
    let dropPct = max(10, min(95, Int(((1 - toCost / fromCost) * 100).rounded())))
    let sample = AISessionMonitorRecovery(
      sessionID: target.id, projectName: target.displayProject, cli: target.displayCLI,
      title: target.title, fromContextK: fromK, toContextK: toK, limitK: target.limitK,
      fromStepCost: fromCost, toStepCost: toCost, dropPercent: dropPct,
      compactOps: max(1, target.compactCount),
      compactCostUSD: target.compactCostUSD > 0 ? target.compactCostUSD : target.compactTicketUSD)
    isPreviewMode = true
    mode = .recovery(sample)
    startCountdown(duration: 4.5, color: PaxTheme.DashboardColor.green)
    refreshUI()
    showPanelAtTopRight()
  }

  public func hide() {
    stopCountdown()
    isPreviewMode = false
    selectedSessionID = nil
    focusCard.clearCopyNotice()
    store.dismissAlert()
    mode = .hidden
    panel.orderOut(nil)
  }

  public func stop() {
    observationActive = false
    stopCountdown()
    panel.orderOut(nil)
  }

  private func setupUI() {
    hoverHost.translatesAutoresizingMaskIntoConstraints = false
    surface.wantsLayer = true
    surface.layer?.cornerRadius = 18
    surface.layer?.backgroundColor = AISessionContextStyle.panelSurface.cgColor
    surface.layer?.borderWidth = 1
    surface.layer?.borderColor = AISessionContextStyle.panelBorder.cgColor
    surface.layer?.masksToBounds = true
    surface.translatesAutoresizingMaskIntoConstraints = false
    hoverHost.addSubview(surface)

    timerTrack.wantsLayer = true
    timerTrack.translatesAutoresizingMaskIntoConstraints = false
    timerFill.wantsLayer = true
    timerFill.layer?.backgroundColor = PaxTheme.DashboardColor.amber.cgColor
    timerFill.translatesAutoresizingMaskIntoConstraints = false
    timerTrack.addSubview(timerFill)
    let widthConstraint = timerFill.widthAnchor.constraint(equalToConstant: Self.panelWidth)
    timerFillWidth = widthConstraint

    rootStack.orientation = .vertical
    rootStack.alignment = .leading
    rootStack.spacing = 0
    rootStack.translatesAutoresizingMaskIntoConstraints = false
    surface.addSubview(rootStack)

    buildHeader()
    buildRecoveryBanner()
    buildExpandedBody()

    rootStack.addArrangedSubview(timerTrack)
    rootStack.addArrangedSubview(headerRow)
    rootStack.addArrangedSubview(recoveryBanner)
    rootStack.addArrangedSubview(recoveryCard)
    rootStack.addArrangedSubview(focusCard)
    rootStack.addArrangedSubview(expandedContainer)

    panel.contentView = hoverHost

    NSLayoutConstraint.activate([
      surface.leadingAnchor.constraint(equalTo: hoverHost.leadingAnchor),
      surface.trailingAnchor.constraint(equalTo: hoverHost.trailingAnchor),
      surface.topAnchor.constraint(equalTo: hoverHost.topAnchor),
      surface.bottomAnchor.constraint(equalTo: hoverHost.bottomAnchor),
      rootStack.leadingAnchor.constraint(equalTo: surface.leadingAnchor),
      rootStack.trailingAnchor.constraint(equalTo: surface.trailingAnchor),
      rootStack.topAnchor.constraint(equalTo: surface.topAnchor),
      rootStack.bottomAnchor.constraint(equalTo: surface.bottomAnchor),
      timerTrack.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
      timerTrack.heightAnchor.constraint(equalToConstant: 2.5),
      timerFill.leadingAnchor.constraint(equalTo: timerTrack.leadingAnchor),
      timerFill.topAnchor.constraint(equalTo: timerTrack.topAnchor),
      timerFill.bottomAnchor.constraint(equalTo: timerTrack.bottomAnchor),
      widthConstraint,
      headerRow.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
      recoveryBanner.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
      recoveryCard.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
      focusCard.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
      expandedContainer.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
    ])
  }

  private func wireCallbacks() {
    hoverHost.onHoverChange = { [weak self] hovering in
      self?.isHovering = hovering
    }
    focusCard.onCopyPrompt = { [weak self] prompt in
      self?.handleCopiedPrompt(prompt)
    }
    focusCard.onToggleMute = { [weak self] id in
      self?.store.toggleMute(sessionID: id)
      if case .alert(let item) = self?.mode, item.id == id {
        self?.hide()
      }
    }
    focusCard.onExpandAll = { [weak self] in self?.showExpanded() }
    focusCard.onClose = { [weak self] in self?.hide() }
    focusCard.onRequestRelayout = { [weak self] in self?.layoutPanelSize() }
    recoveryCard.onExpandAll = { [weak self] in self?.showExpanded() }
    recoveryCard.onClose = { [weak self] in self?.hide() }
  }

  func handleCopiedPrompt(_ prompt: AISessionMonitorPrompt) {
    copyToPasteboard(prompt.copyText)
    focusCard.showCopyNotice(prompt.copiedNotice)
    if case .alert = mode {
      Task { @MainActor [weak self] in
        try? await Task.sleep(for: .milliseconds(1850))
        if case .alert = self?.mode { self?.hide() }
      }
    }
  }

  private func startObserving() {
    observationActive = true
    observeLoop()
  }

  private func observeLoop() {
    guard observationActive else { return }
    withObservationTracking {
      _ = store.snapshot
      _ = store.activeAlert
      _ = store.recoveryNotice
      _ = store.autoAlertEnabled
      _ = store.allowFloatingAutoPopup
      _ = store.menuBarMode
    } onChange: { [weak self] in
      Task { @MainActor [weak self] in
        guard let self, self.observationActive else { return }
        self.handleStoreChange()
        self.observeLoop()
      }
    }
    handleStoreChange()
  }

  private func handleStoreChange() {
    if let rec = store.recoveryNotice {
      let sig = "\(rec.sessionID):\(rec.fromContextK):\(rec.toContextK)"
      if sig != lastRecoverySig {
        lastRecoverySig = sig
        switch mode {
        case .expanded, .warningCard:
          break
        case .hidden, .alert, .recovery:
          isPreviewMode = false
          mode = .recovery(rec)
          startCountdown(duration: 4.5, color: PaxTheme.DashboardColor.green)
          refreshUI()
          showPanelAtTopRight()
          return
        }
      }
    } else if case .recovery = mode, !isPreviewMode {
      hide()
      return
    }

    if let alert = store.activeAlert {
      let sig = "\(alert.item.id):\(alert.item.severity.rawValue):\(alert.item.contextK)"
      if sig != lastAlertID {
        lastAlertID = sig
        switch mode {
        case .expanded, .warningCard:
          break
        case .hidden, .alert, .recovery:
          isPreviewMode = false
          mode = .alert(alert.item)
          startCountdown(duration: 12, color: AISessionContextStyle.barColor(alert.item.severity))
          showPanelAtTopRight()
        }
      }
    } else if case .alert = mode, !isPreviewMode {
      hide()
      return
    }

    if !isVisible {
      panel.orderOut(nil)
    } else {
      refreshUI()
    }
  }

  func refreshUI() {
    let snap = store.snapshot
    autoAlertCheckbox.state = store.autoAlertEnabled ? .on : .off

    let totalCount = snap.items.count
    switch mode {
    case .hidden:
      timerTrack.isHidden = true
      headerRow.isHidden = true
      recoveryBanner.isHidden = true
      recoveryCard.isHidden = true
      focusCard.isHidden = true
      expandedContainer.isHidden = true
    case .alert(let item):
      let latestVersion = snap.items.first(where: { $0.id == item.id }) ?? item
      timerTrack.isHidden = false
      headerRow.isHidden = true
      recoveryBanner.isHidden = true
      recoveryCard.isHidden = true
      focusCard.isHidden = false
      expandedContainer.isHidden = true
      focusCard.apply(
        item: latestVersion, presentation: .autoAlert, totalSessionCount: totalCount)
    case .warningCard:
      timerTrack.isHidden = true
      headerRow.isHidden = true
      recoveryBanner.isHidden = true
      recoveryCard.isHidden = true
      expandedContainer.isHidden = true
      if let chosen = resolveExpandedFocus(snap) {
        focusCard.isHidden = false
        focusCard.apply(
          item: chosen, presentation: .warningCard, totalSessionCount: totalCount)
      } else {
        mode = .expanded
        refreshUI()
        return
      }
    case .recovery(let rec):
      timerTrack.isHidden = false
      headerRow.isHidden = true
      recoveryBanner.isHidden = true
      recoveryCard.isHidden = false
      focusCard.isHidden = true
      expandedContainer.isHidden = true
      recoveryCard.apply(rec, totalSessionCount: totalCount)
    case .expanded:
      timerTrack.isHidden = true
      headerRow.isHidden = false
      recoveryCard.isHidden = true
      expandedContainer.isHidden = false
      if let rec = store.recoveryNotice {
        recoveryBanner.isHidden = false
        recoveryTitle.stringValue =
          isEnglish
          ? "\(rec.projectName) compacted: \(rec.fromContextK)k → \(rec.toContextK)k"
          : "「\(rec.projectName)」已压缩：\(rec.fromContextK)k → \(rec.toContextK)k"
        let costPart: String
        if rec.compactCostUSD > 0 {
          costPart =
            isEnglish
            ? "Compaction #\(max(1, rec.compactOps)) · ~\(AISessionMonitorEvaluator.formatMoney(rec.compactCostUSD)) · "
            : "第 \(max(1, rec.compactOps)) 次压缩 · 约花 \(AISessionMonitorEvaluator.formatMoney(rec.compactCostUSD)) · "
        } else {
          costPart = ""
        }
        recoverySub.stringValue =
          isEnglish
          ? "\(costPart)\(AISessionMonitorEvaluator.formatMoney(rec.fromStepCost)) → \(AISessionMonitorEvaluator.formatMoney(rec.toStepCost))/step (-\(rec.dropPercent)%)"
          : "\(costPart)每次请求 \(AISessionMonitorEvaluator.formatMoney(rec.fromStepCost)) → \(AISessionMonitorEvaluator.formatMoney(rec.toStepCost))（省 \(rec.dropPercent)%）"
      } else {
        recoveryBanner.isHidden = true
      }
      let chosen = resolveExpandedFocus(snap)
      if let chosen {
        focusCard.isHidden = false
        focusCard.apply(item: chosen, presentation: .expanded, totalSessionCount: totalCount)
      } else {
        focusCard.isHidden = true
      }
      renderSessionList(snap, selectedID: chosen?.id)
    }

    layoutPanelSize()
  }

  private func resolveExpandedFocus(_ snap: AISessionMonitorSnapshot) -> AISessionMonitorItem? {
    if let id = selectedSessionID, let hit = snap.items.first(where: { $0.id == id }) {
      return hit
    }
    return snap.topRiskItem ?? snap.latestItem ?? snap.items.first
  }

  private func startCountdown(duration: TimeInterval, color: NSColor) {
    stopCountdown()
    countdownTotal = duration
    countdownRemaining = duration
    timerFill.wantsLayer = true
    timerFill.layer?.backgroundColor = color.cgColor
    timerFill.layer?.anchorPoint = CGPoint(x: 0, y: 0.5)
    timerFill.layer?.transform = CATransform3DIdentity
    timerFillWidth?.constant = Self.panelWidth
    countdownTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
      Task { @MainActor [weak self] in
        guard let self else { return }
        switch self.mode {
        case .alert, .recovery: break
        case .hidden, .warningCard, .expanded: return
        }
        guard !self.isHovering else { return }
        self.countdownRemaining -= 0.1
        let fraction = max(0, CGFloat(self.countdownRemaining / self.countdownTotal))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        self.timerFill.layer?.transform = CATransform3DMakeScale(fraction, 1, 1)
        CATransaction.commit()
        if self.countdownRemaining <= 0 { self.hide() }
      }
    }
  }

  private func stopCountdown() {
    countdownTimer?.invalidate()
    countdownTimer = nil
  }

  private func layoutPanelSize() {
    hoverHost.layoutSubtreeIfNeeded()
    let fitting = rootStack.fittingSize
    let height = max(72, min(720, fitting.height))
    var frame = panel.frame
    let topY = frame.maxY
    frame.size = NSSize(width: Self.panelWidth, height: height)
    if panel.isVisible && topY > 120 {
      frame.origin.y = topY - height
    }
    panel.setFrame(frame, display: true)
  }

  private func showPanelAtTopRight() {
    layoutPanelSize()
    if !panel.isVisible, let screen = NSScreen.main ?? NSScreen.screens.first {
      let visible = screen.visibleFrame
      let size = panel.frame.size
      let origin = NSPoint(x: visible.maxX - size.width - 14, y: visible.maxY - size.height - 10)
      panel.setFrameOrigin(origin)
    }
    panel.orderFront(nil)
  }

  private func copyToPasteboard(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
  }

  func makeHeaderIconButton(symbol: String, tip: String, action: Selector) -> NSButton {
    let btn = NSButton(
      image: NSImage(systemSymbolName: symbol, accessibilityDescription: tip) ?? NSImage(),
      target: self, action: action)
    btn.isBordered = false
    btn.toolTip = tip
    btn.contentTintColor = AISessionContextStyle.secondaryInk
    return btn
  }

  var currentMenuBarMode: AISessionMonitorMenuBarMode { store.menuBarMode }
  var currentAllowAutoPopup: Bool { store.allowFloatingAutoPopup }
  var hasAnySession: Bool { !store.snapshot.items.isEmpty }

  @objc func handleClose() { hide() }
  @objc func handleSwitchToWarningCard() { showWarningCard() }
  @objc func handlePreviewAlert() { previewAlert() }
  @objc func handlePreviewRecovery() { previewRecovery() }
  @objc func handleAutoAlertToggle() {
    store.autoAlertEnabled = autoAlertCheckbox.state == .on
  }
  @objc func handleOpenMainWindow() {
    let key = resolveExpandedFocus(store.snapshot)?.key
    onOpenSessionAnalysis?(key)
  }

  @objc func showSettingsMenu(_ sender: NSButton) {
    let menu = buildSettingsMenu()
    menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
  }

  @objc func selectMenuBarMode(_ sender: NSMenuItem) {
    guard let raw = sender.representedObject as? String,
      let mode = AISessionMonitorMenuBarMode(rawValue: raw)
    else { return }
    store.menuBarMode = mode
  }

  @objc func toggleAllowPopup() {
    store.allowFloatingAutoPopup.toggle()
  }
}
