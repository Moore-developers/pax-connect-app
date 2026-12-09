import AppKit
import Observation
import PaxCore
import PaxUI

/// Value-type editing draft so switching tabs never loses form input and discarding is exact.
struct AIProfileDraft: Equatable {
  var name: String
  var multiplier: String
  var endpoint: String
  var apiKey: String
  var modelMultipliers: [String: String]

  static func from(_ profile: AIProfile?) -> AIProfileDraft {
    guard let p = profile else {
      return AIProfileDraft(
        name: "", multiplier: "1", endpoint: "", apiKey: "", modelMultipliers: [:])
    }
    var rates: [String: String] = [:]
    for (k, v) in p.modelMultipliers {
      rates[k] = AIUsageFormatting.multiplierInput(v)
    }
    return AIProfileDraft(
      name: p.name,
      multiplier: AIUsageFormatting.multiplierInput(p.multiplier),
      endpoint: p.endpoint,
      apiKey: "",
      modelMultipliers: rates)
  }
}

/// Style 3: Right slide-over drawer built on PaxCard (.standard) with single-source draft state,
/// docked action footer, quick-apply client strip, and circular native macOS header controls.
@MainActor
final class AIProfileDrawerController: NSViewController, NSTextFieldDelegate {
  let store: AIUsageStore
  let profile: AIProfile?
  let newNativeCLI: AIClient?
  let interfaceCopy = InterfaceCopyBindings()
  let actions = AIUsageActions()
  var onClose: (() -> Void)?
  var onShowMenu: ((AIProfile, NSView) -> Void)?
  var onRequestDelete: ((AIProfile) -> Void)?
  var onQuickApply: ((AIProfile, AIClient) -> Void)?
  var onMultiplierSaved: ((AIProfile) -> Void)?

  var selectedTab = 0
  var repriceExpanded: Bool
  var showUnusedModels = false
  var baseline: AIProfileDraft
  var draft: AIProfileDraft
  var isDirty: Bool { draft != baseline }
  var saving = false
  private var observing = false
  private var lastObservedSignature = ""
  private var activeAppObserver: NSObjectProtocol?

  private let headerHost = NSStackView()
  private let tabs = PaxTabs(["", ""])
  let bodyStack = NSStackView()
  let scrollView = NSScrollView()
  let feedbackBanner = NSView()
  let feedbackLabel = PaxText.label("", font: PaxTheme.Typography.caption(), wrapping: true)
  private let footerHost = NSView()
  private let footerDot = PaxLegendDot(color: PaxTheme.Color.warning)
  private let footerHint = PaxText.label(
    "", font: PaxTheme.Typography.caption(), secondary: true, wrapping: false)
  private let footerButtons = NSStackView()
  private var saveBtn: PaxButton?
  private var discardBtn: PaxButton?
  private var closeBtn: PaxButton?
  private var deleteBtn: PaxButton?
  var repriceControl: AIRepriceControl?

  var current: AIProfile? { store.profiles.first { $0.id == profile?.id } ?? profile }

  init(
    store: AIUsageStore, profile: AIProfile?, openReprice: Bool = false,
    newNativeCLI: AIClient? = nil
  ) {
    self.store = store
    self.profile = profile
    self.newNativeCLI = newNativeCLI
    self.repriceExpanded = openReprice
    var initial = AIProfileDraft.from(profile)
    if profile == nil, let cli = newNativeCLI {
      let base = cli == .codex ? "Codex 官方" : "Claude 官方"
      let existing = Set(store.profiles.map(\.name))
      var candidate = base
      var idx = 2
      while existing.contains(candidate) {
        candidate = "\(base) \(idx)"
        idx += 1
      }
      initial.name = candidate
    }
    self.baseline = initial
    self.draft = initial
    if openReprice, let p = profile, p.kind != "native" { self.selectedTab = 1 }
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  override func loadView() {
    let root = DrawerKeyView()
    root.onEscape = { [weak self] in self?.requestClose() }
    root.onSaveShortcut = { [weak self] in
      guard let self, self.isDirty || self.current == nil else { return false }
      self.commitSave()
      return true
    }
    view = root

    let surface = PaxCard(insets: NSEdgeInsets(), style: .standard)
    surface.clipsContent = true
    surface.translatesAutoresizingMaskIntoConstraints = false
    root.addSubview(surface)

    headerHost.orientation = .vertical
    headerHost.alignment = .leading
    headerHost.spacing = 4
    headerHost.translatesAutoresizingMaskIntoConstraints = false

    tabs.distributesEqually = true
    tabs.apply(labels: [
      interfaceCopy.text("profile_wb.drawer_tab_config"),
      interfaceCopy.text("profile_wb.drawer_tab_billing"),
    ])
    tabs.selectedIndex = selectedTab
    tabs.isHidden = current == nil || current?.kind == "native"
    tabs.onSelect = { [weak self] idx in
      guard let self, idx != self.selectedTab else { return }
      self.selectedTab = idx
      self.rebuildBody(resetScroll: true)
    }

    let chrome = NSStackView(views: [headerHost, tabs])
    chrome.orientation = .vertical
    chrome.alignment = .leading
    chrome.spacing = PaxTheme.Spacing.medium
    chrome.translatesAutoresizingMaskIntoConstraints = false

    let headerSep = AIUsageLayout.separator()
    headerSep.translatesAutoresizingMaskIntoConstraints = false

    bodyStack.orientation = .vertical
    bodyStack.alignment = .leading
    bodyStack.spacing = PaxTheme.Spacing.medium
    bodyStack.translatesAutoresizingMaskIntoConstraints = false
    bodyStack.edgeInsets = NSEdgeInsets(top: 16, left: 20, bottom: 20, right: 20)

    let document = WorkbenchDocument()
    document.translatesAutoresizingMaskIntoConstraints = false
    document.addSubview(bodyStack)

    scrollView.drawsBackground = false
    scrollView.hasVerticalScroller = true
    scrollView.autohidesScrollers = true
    scrollView.automaticallyAdjustsContentInsets = false
    scrollView.documentView = document
    scrollView.translatesAutoresizingMaskIntoConstraints = false

    setupFeedbackBanner()
    setupFooterBar()

    let bottomStack = NSStackView(views: [feedbackBanner, footerHost])
    bottomStack.orientation = .vertical
    bottomStack.alignment = .leading
    bottomStack.spacing = 0
    bottomStack.translatesAutoresizingMaskIntoConstraints = false

    surface.addSubview(chrome)
    surface.addSubview(headerSep)
    surface.addSubview(scrollView)
    surface.addSubview(bottomStack)

    NSLayoutConstraint.activate([
      surface.topAnchor.constraint(equalTo: root.topAnchor),
      surface.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      surface.trailingAnchor.constraint(equalTo: root.trailingAnchor),
      surface.bottomAnchor.constraint(equalTo: root.bottomAnchor),

      chrome.topAnchor.constraint(equalTo: surface.topAnchor, constant: 18),
      chrome.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 20),
      chrome.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -20),
      headerHost.widthAnchor.constraint(equalTo: chrome.widthAnchor),
      tabs.widthAnchor.constraint(equalTo: chrome.widthAnchor),

      headerSep.topAnchor.constraint(equalTo: chrome.bottomAnchor, constant: 12),
      headerSep.leadingAnchor.constraint(equalTo: surface.leadingAnchor),
      headerSep.trailingAnchor.constraint(equalTo: surface.trailingAnchor),
      headerSep.heightAnchor.constraint(equalToConstant: 1),

      scrollView.topAnchor.constraint(equalTo: headerSep.bottomAnchor),
      scrollView.leadingAnchor.constraint(equalTo: surface.leadingAnchor),
      scrollView.trailingAnchor.constraint(equalTo: surface.trailingAnchor),
      scrollView.bottomAnchor.constraint(equalTo: bottomStack.topAnchor),
      document.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),
      bodyStack.topAnchor.constraint(equalTo: document.topAnchor),
      bodyStack.leadingAnchor.constraint(equalTo: document.leadingAnchor),
      bodyStack.trailingAnchor.constraint(equalTo: document.trailingAnchor),
      bodyStack.bottomAnchor.constraint(equalTo: document.bottomAnchor),

      bottomStack.leadingAnchor.constraint(equalTo: surface.leadingAnchor),
      bottomStack.trailingAnchor.constraint(equalTo: surface.trailingAnchor),
      bottomStack.bottomAnchor.constraint(equalTo: surface.bottomAnchor),
      feedbackBanner.widthAnchor.constraint(equalTo: bottomStack.widthAnchor),
      footerHost.widthAnchor.constraint(equalTo: bottomStack.widthAnchor),
    ])

    rebuildHeader()
    rebuildBody(resetScroll: true)
    updateFooterState()
    observing = true
    observeStore()
    if newNativeCLI != nil {
      activeAppObserver = NotificationCenter.default.addObserver(
        forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
      ) { [weak self] _ in
        Task { @MainActor [weak self] in
          guard let self else { return }
          await self.store.configuration.refresh()
          self.rebuildBody(resetScroll: false)
        }
      }
    }
  }

  override func viewDidDisappear() {
    super.viewDidDisappear()
    observing = false
    if let activeAppObserver {
      NotificationCenter.default.removeObserver(activeAppObserver)
      self.activeAppObserver = nil
    }
  }

  private func observeStore() {
    guard observing else { return }
    withObservationTracking {
      let p = current
      let loading = store.configuration.loading
      let lifetimeCount = store.data?.lifetime.count ?? 0
      let bindSig = store.configurableClients.map {
        let b = store.bindings[$0]
        return "\($0.code):\(b?.profileID ?? ""):\(b?.state ?? "")"
      }.joined(separator: ",")
      let sig =
        "\(p?.revision ?? 0)|\(p?.catalog.count ?? 0)|\(p?.modelsState ?? "")|\(loading)|\(lifetimeCount)|\(bindSig)"
      if !lastObservedSignature.isEmpty, sig != lastObservedSignature {
        if !isDirty, let p {
          let synced = AIProfileDraft.from(p)
          baseline = synced
          draft = synced
        }
        rebuildHeader()
        if !isDirty || selectedTab == 1 {
          rebuildBody(resetScroll: false)
        }
        updateFooterState()
      }
      lastObservedSignature = sig
    } onChange: { [weak self] in
      Task { @MainActor [weak self] in self?.observeStore() }
    }
  }

  func spacer() -> NSView {
    let s = NSView()
    s.setContentHuggingPriority(.defaultLow, for: .horizontal)
    s.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    return s
  }

  private func rebuildHeader() {
    for v in headerHost.arrangedSubviews {
      headerHost.removeArrangedSubview(v)
      v.removeFromSuperview()
    }
    let titleText: String
    if let p = current {
      titleText = p.name
    } else if let cli = newNativeCLI {
      titleText = interfaceCopy.text(
        "profile_wb.drawer_add_official_title", ["client": cli.rawValue])
    } else {
      titleText = interfaceCopy.text("profile_editor.add")
    }
    let title = PaxText.label(
      titleText, font: PaxTheme.Typography.label(size: 16, weight: .bold), wrapping: false)
    title.lineBreakMode = .byTruncatingTail
    title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    var topItems: [NSView] = [title]
    if let p = current {
      let badgeText =
        p.kind == "native"
        ? interfaceCopy.text("profile_wb.official_badge")
        : AIUsageFormatting.multiplier(p.multiplier)
      let badge = PaxToneBadge(badgeText, tone: p.kind == "native" ? .success : .neutral)
      badge.compact = true
      topItems.append(badge)
    }
    topItems.append(spacer())
    if current != nil {
      let moreBtn = AIProfileCircleIconButton(
        symbol: "ellipsis",
        tooltip: interfaceCopy.text("profile_wb.more_actions"), size: 26
      ) { [weak self] anchor in
        if let self, let p = self.current { self.onShowMenu?(p, anchor) }
      }
      topItems.append(moreBtn)
    }
    let closeIcon = AIProfileCircleIconButton(
      symbol: "xmark",
      tooltip: interfaceCopy.text("profile_editor.close"), size: 26
    ) { [weak self] _ in
      self?.requestClose()
    }
    topItems.append(closeIcon)
    let topRow = AIUsageLayout.stack(topItems, vertical: false)
    topRow.spacing = PaxTheme.Spacing.xs

    let sub = PaxText.label(headerSubtitle(), font: PaxTheme.Typography.caption(), secondary: true)
    sub.lineBreakMode = .byTruncatingTail

    headerHost.addArrangedSubview(topRow)
    headerHost.addArrangedSubview(sub)
    topRow.widthAnchor.constraint(equalTo: headerHost.widthAnchor).isActive = true
    sub.widthAnchor.constraint(equalTo: headerHost.widthAnchor).isActive = true
  }

  private func headerSubtitle() -> String {
    guard let p = current else {
      return newNativeCLI != nil
        ? interfaceCopy.text("profile_wb.drawer_sub_new_official")
        : interfaceCopy.text("profile_wb.drawer_sub_new_api")
    }
    let boundClients = store.configurableClients
      .filter { store.bindings[$0]?.profileID == p.id }
      .map(\.rawValue)
    if p.kind == "native" {
      return boundClients.isEmpty
        ? interfaceCopy.text("profile_wb.drawer_sub_official_unbound")
        : interfaceCopy.text(
          "profile_wb.drawer_sub_official_bound",
          ["clients": boundClients.joined(separator: " / ")])
    }
    let host = AIUsageStore.host(p.endpoint)
    let hostLabel = host.isEmpty ? interfaceCopy.text("profile_wb.third_party_api") : host
    return boundClients.isEmpty
      ? interfaceCopy.text("profile_wb.drawer_sub_unbound", ["host": hostLabel])
      : interfaceCopy.text(
        "profile_wb.drawer_sub_bound",
        ["host": hostLabel, "clients": boundClients.joined(separator: " / ")])
  }

  @objc private func handleCloseButton() { requestClose() }

  private func setupFeedbackBanner() {
    feedbackBanner.wantsLayer = true
    feedbackBanner.isHidden = true
    feedbackBanner.translatesAutoresizingMaskIntoConstraints = false
    let sep = AIUsageLayout.separator()
    sep.translatesAutoresizingMaskIntoConstraints = false
    feedbackLabel.translatesAutoresizingMaskIntoConstraints = false
    feedbackBanner.addSubview(sep)
    feedbackBanner.addSubview(feedbackLabel)
    NSLayoutConstraint.activate([
      sep.topAnchor.constraint(equalTo: feedbackBanner.topAnchor),
      sep.leadingAnchor.constraint(equalTo: feedbackBanner.leadingAnchor),
      sep.trailingAnchor.constraint(equalTo: feedbackBanner.trailingAnchor),
      sep.heightAnchor.constraint(equalToConstant: 1),
      feedbackLabel.topAnchor.constraint(equalTo: sep.bottomAnchor, constant: 8),
      feedbackLabel.leadingAnchor.constraint(equalTo: feedbackBanner.leadingAnchor, constant: 20),
      feedbackLabel.trailingAnchor.constraint(
        equalTo: feedbackBanner.trailingAnchor, constant: -20),
      feedbackLabel.bottomAnchor.constraint(equalTo: feedbackBanner.bottomAnchor, constant: -8),
    ])
  }

  private func setupFooterBar() {
    footerHost.wantsLayer = true
    footerHost.translatesAutoresizingMaskIntoConstraints = false
    let sep = AIUsageLayout.separator()
    sep.translatesAutoresizingMaskIntoConstraints = false

    let discard = PaxButton(
      .secondary,
      title: current == nil
        ? interfaceCopy.text("ai_usage.cancel")
        : interfaceCopy.text("profile_wb.drawer_discard_short"),
      target: self, action: #selector(handleDiscard))
    let save = PaxButton(
      .prominent,
      title: current == nil
        ? interfaceCopy.text("profile_editor.save")
        : interfaceCopy.text("profile_wb.drawer_save_changes"),
      target: self, action: #selector(handleSaveButton))
    let close = PaxButton(
      .secondary,
      title: interfaceCopy.text("profile_editor.close"),
      target: self, action: #selector(handleCloseButton))
    let del = PaxButton(
      .secondary,
      title: interfaceCopy.text("profile_wb.delete_profile"),
      target: self, action: #selector(handleDeleteButton))
    del.contentTintColor = PaxTheme.Color.error
    del.isHidden = current == nil
    discardBtn = discard
    saveBtn = save
    closeBtn = close
    deleteBtn = del

    footerButtons.orientation = .horizontal
    footerButtons.alignment = .centerY
    footerButtons.spacing = PaxTheme.Spacing.tight
    footerButtons.addArrangedSubview(close)
    footerButtons.addArrangedSubview(discard)
    footerButtons.addArrangedSubview(save)

    let hintGroup = AIUsageLayout.stack([del, footerDot, footerHint], vertical: false)
    hintGroup.spacing = 8
    let row = AIUsageLayout.stack([hintGroup, spacer(), footerButtons], vertical: false)
    row.spacing = PaxTheme.Spacing.tight
    row.translatesAutoresizingMaskIntoConstraints = false

    footerHost.addSubview(sep)
    footerHost.addSubview(row)
    NSLayoutConstraint.activate([
      sep.topAnchor.constraint(equalTo: footerHost.topAnchor),
      sep.leadingAnchor.constraint(equalTo: footerHost.leadingAnchor),
      sep.trailingAnchor.constraint(equalTo: footerHost.trailingAnchor),
      sep.heightAnchor.constraint(equalToConstant: 1),
      row.topAnchor.constraint(equalTo: sep.bottomAnchor, constant: 12),
      row.leadingAnchor.constraint(equalTo: footerHost.leadingAnchor, constant: 20),
      row.trailingAnchor.constraint(equalTo: footerHost.trailingAnchor, constant: -20),
      row.bottomAnchor.constraint(equalTo: footerHost.bottomAnchor, constant: -14),
    ])
  }

  func updateFooterState() {
    let isNew = current == nil
    let writable = store.preview || store.configuration.available
    deleteBtn?.isHidden = isNew
    deleteBtn?.isEnabled = !saving && writable
    footerDot.isHidden = !(isDirty && !isNew)
    if isNew {
      footerHint.stringValue = interfaceCopy.text("profile_wb.drawer_footer_new_hint")
    } else if isDirty {
      footerHint.stringValue = interfaceCopy.text("profile_wb.drawer_footer_dirty_hint")
    } else {
      footerHint.stringValue = interfaceCopy.text("profile_wb.drawer_footer_clean_hint")
    }
    // Save button stays permanently visible across both Config and Models & Billing tabs.
    closeBtn?.isHidden = isNew || isDirty
    discardBtn?.isHidden = !(isNew || isDirty)
    saveBtn?.isHidden = false
    discardBtn?.isEnabled = !saving
    saveBtn?.isEnabled = !saving && writable && (isNew || isDirty)
  }

  @objc private func handleDeleteButton() {
    guard let p = current else { return }
    onRequestDelete?(p)
  }

  @objc private func handleDiscard() {
    clearFeedback()
    if current == nil {
      draft = baseline
      onClose?()
      return
    }
    draft = baseline
    rebuildBody(resetScroll: false)
    updateFooterState()
  }

  @objc func handleSaveButton() { commitSave() }

  func rebuildBody(resetScroll: Bool = false) {
    let savedPoint = scrollView.contentView.bounds.origin
    for v in bodyStack.arrangedSubviews {
      bodyStack.removeArrangedSubview(v)
      v.removeFromSuperview()
    }
    let views = selectedTab == 0 ? buildConfigTab() : buildModelsAndBillingTab()
    for v in views {
      bodyStack.addArrangedSubview(v)
      v.widthAnchor.constraint(equalTo: bodyStack.widthAnchor, constant: -40).isActive = true
    }
    scrollView.contentView.scroll(to: resetScroll ? .zero : savedPoint)
    scrollView.reflectScrolledClipView(scrollView.contentView)
  }
}

/// Captures Esc and Cmd+S inside the slide-over drawer.
@MainActor
private final class DrawerKeyView: NSView {
  var onEscape: (() -> Void)?
  var onSaveShortcut: (() -> Bool)?
  override func cancelOperation(_ sender: Any?) { onEscape?() }
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
    if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "s" {
      if onSaveShortcut?() == true { return true }
    }
    if event.keyCode == 53 {
      onEscape?()
      return true
    }
    return super.performKeyEquivalent(with: event)
  }
}
