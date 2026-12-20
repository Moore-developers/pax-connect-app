import AppKit
import Observation
import PaxCore
import PaxUI

/// 关于与系统健康页：紧凑身份更新头 + 2×2 实时零开销性能图表 + 磁盘清理 + 折叠版本许可。
@MainActor
final class AboutViewController: NSViewController, InterfaceLanguageConsumer {
  let interfaceCopy = InterfaceCopyBindings()
  private let store: AboutStore
  private let content = NSStackView()
  private let scroll = NSScrollView()

  private let versionBadge = PaxToneBadge("", tone: .neutral)
  private let envLine = PaxText.label("", font: PaxTheme.Typography.caption(), secondary: true)
  private let daemonStatus = PaxText.label("", font: PaxTheme.Typography.time)
  private lazy var updateHeadlineRow = AboutUpdateHeadlineRow { [weak self] in
    self?.toggleChangelogPopover()
  }
  private let changelogPopover = AboutChangelogPopover()
  private var updateActionButton: PaxRouteButton?
  private var updateNotesButton: PaxRouteButton?
  private var autoCheckSwitch: NSSwitch?
  private var autoCheckLabel: NSTextField?

  private let performanceGrid = AboutPerformanceGridView()
  private let storageCard = AboutStorageCardView()

  private var detailsExpanded = false
  private let detailsToggle = PaxRouteButton("", symbol: "chevron.right", style: .quiet)
  private let detailsSummary = PaxText.label("", font: PaxTheme.Typography.caption(), secondary: true)
  private var detailsBody: NSView?

  private var isViewVisible = false
  nonisolated(unsafe) private var windowObservers: [NSObjectProtocol] = []

  init(store: AboutStore) {
    self.store = store
    super.init(nibName: nil, bundle: nil)
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  deinit {
    for obs in windowObservers { NotificationCenter.default.removeObserver(obs) }
  }

  override func loadView() {
    view = WorkbenchSurface()
    view.setAccessibilityIdentifier("about-page")
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    let document = WorkbenchDocument()
    document.translatesAutoresizingMaskIntoConstraints = false
    scroll.documentView = document
    content.orientation = .vertical
    content.alignment = .leading
    content.spacing = 16
    content.translatesAutoresizingMaskIntoConstraints = false
    document.addSubview(content)
    scroll.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(scroll)
    NSLayoutConstraint.activate([
      scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
      content.leadingAnchor.constraint(
        equalTo: document.leadingAnchor, constant: PaxTheme.Spacing.page),
      content.trailingAnchor.constraint(
        equalTo: document.trailingAnchor, constant: -PaxTheme.Spacing.page),
      content.topAnchor.constraint(equalTo: document.topAnchor, constant: PaxTheme.About.topInset),
      content.bottomAnchor.constraint(
        equalTo: document.bottomAnchor, constant: -PaxTheme.Spacing.roomy),
    ])

    interfaceCopy.onChange = { [weak self] in self?.renderAll() }

    add(makeHeroCard())
    add(performanceGrid)
    storageCard.onCleanIconCache = { [weak self] in self?.store.cleanIconCache() }
    storageCard.onCleanLangCache = { [weak self] in self?.store.cleanLanguageCache() }
    storageCard.onCleanURLCache = { [weak self] in self?.store.cleanURLCache() }
    storageCard.onClearLogs = { [weak self] in self?.confirmClearLogs() }
    storageCard.onRevealData = { [weak self] in self?.store.revealDataDirectory() }
    add(storageCard)
    add(makeDetailsDisclosureCard())

    observe()
  }

  override func viewDidAppear() {
    super.viewDidAppear()
    isViewVisible = true
    installWindowObservers()
    syncMonitoringState()
  }

  override func viewWillDisappear() {
    super.viewWillDisappear()
    isViewVisible = false
    removeWindowObservers()
    store.stopMonitoring()
  }

  private func installWindowObservers() {
    removeWindowObservers()
    guard let win = view.window else { return }
    let nc = NotificationCenter.default
    let handler: @Sendable (Notification) -> Void = { [weak self] _ in
      Task { @MainActor [weak self] in self?.syncMonitoringState() }
    }
    windowObservers = [
      nc.addObserver(
        forName: NSWindow.didChangeOcclusionStateNotification, object: win, queue: .main,
        using: handler),
      nc.addObserver(
        forName: NSWindow.willCloseNotification, object: win, queue: .main, using: handler),
      nc.addObserver(
        forName: NSWindow.didMiniaturizeNotification, object: win, queue: .main, using: handler),
      nc.addObserver(
        forName: NSWindow.didDeminiaturizeNotification, object: win, queue: .main, using: handler),
    ]
  }

  private func removeWindowObservers() {
    for obs in windowObservers { NotificationCenter.default.removeObserver(obs) }
    windowObservers.removeAll()
  }

  private func syncMonitoringState() {
    let windowVisible =
      view.window.map { !$0.isMiniaturized && $0.occlusionState.contains(.visible) } ?? false
    if isViewVisible && windowVisible {
      store.startMonitoring()
    } else {
      store.stopMonitoring()
    }
  }

  private func makeHeroCard() -> NSView {
    let icon = NSImageView(image: NSApp.applicationIconImage)
    icon.imageScaling = .scaleProportionallyUpOrDown
    icon.widthAnchor.constraint(equalToConstant: PaxTheme.About.iconSize).isActive = true
    icon.heightAnchor.constraint(equalTo: icon.widthAnchor).isActive = true

    versionBadge.compact = true
    let titleRow = NSStackView(views: [
      PaxText.label("Pax Connect", font: PaxTheme.Typography.title()),
      versionBadge,
    ])
    titleRow.orientation = .horizontal
    titleRow.alignment = .centerY
    titleRow.spacing = 8

    envLine.lineBreakMode = .byTruncatingTail
    let infoCol = NSStackView(views: [titleRow, envLine])
    infoCol.orientation = .vertical
    infoCol.alignment = .leading
    infoCol.spacing = 4

    var rightViews: [NSView] = []
    if let update = store.update {
      let notes = PaxRouteButton(
        interfaceCopy.text("about.update.notes_action"), style: .quiet, target: self,
        action: #selector(openUpdateNotes))
      notes.setAccessibilityIdentifier("about-update-notes")
      notes.isHidden = true
      updateNotesButton = notes

      let action = PaxRouteButton(
        interfaceCopy.text("about.update.check_action"), target: self,
        action: #selector(performUpdateAction))
      action.setAccessibilityIdentifier("about-update-action")
      updateActionButton = action
      rightViews = [notes, action]

      let toggle = NSSwitch()
      toggle.controlSize = .small
      toggle.state = update.autoCheckEnabled ? .on : .off
      toggle.target = self
      toggle.action = #selector(toggleAutoCheck(_:))
      toggle.setAccessibilityIdentifier("about-update-auto-check")
      autoCheckSwitch = toggle
      autoCheckLabel = PaxText.label("", font: PaxTheme.Typography.caption(), secondary: true)
    }

    let topRow = NSStackView(views: [icon, infoCol, NSView()] + rightViews)
    topRow.orientation = .horizontal
    topRow.alignment = .centerY
    topRow.spacing = PaxTheme.Spacing.medium

    var cardRows: [NSView] = [topRow]
    if let toggle = autoCheckSwitch, let autoLabel = autoCheckLabel {
      let sep = NSBox()
      sep.boxType = .separator
      let bottomRow = NSStackView(views: [updateHeadlineRow, NSView(), autoLabel, toggle])
      bottomRow.orientation = .horizontal
      bottomRow.alignment = .centerY
      bottomRow.spacing = 8
      cardRows.append(contentsOf: [sep, bottomRow])
    }

    let stack = NSStackView(views: cardRows)
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = PaxTheme.Spacing.tight
    for v in cardRows { v.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }

    let card = PaxCard(insets: NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16))
    card.contentView = stack
    return card
  }

  private func makeDetailsDisclosureCard() -> NSView {
    detailsToggle.target = self
    detailsToggle.action = #selector(toggleDetails)
    detailsToggle.setAccessibilityIdentifier("about-details-toggle")
    detailsSummary.lineBreakMode = .byTruncatingTail

    let header = NSStackView(views: [detailsToggle, NSView(), detailsSummary])
    header.orientation = .horizontal
    header.alignment = .centerY
    header.spacing = 8

    let versionsGroup = interfaceCopy.group(
      PaxPreferenceGroup(
        title: "", symbol: "info.circle",
        rows: [
          row("about.bundled_kernel", detail: "about.kernel", value: label(store.kernel)),
          row(
            "about.bundled_daemon", detail: "about.bundled_daemon_detail",
            value: label(store.bundledDaemon)),
          row("about.running_daemon", detail: "about.running_daemon_detail", value: daemonStatus),
          row("about.system", detail: "about.system_detail", value: label(store.system)),
          row(
            "about.architecture", detail: "about.architecture_detail",
            value: label(store.architecture)),
        ], style: .compact), key: "about.versions")

    let licensesGroup = interfaceCopy.group(
      PaxPreferenceGroup(
        title: "", symbol: "doc.text",
        rows: [geolocationCredit()]
          + AboutStore.licenses.map { entry in
            licenseRow(
              entry.name, detail: entry.detail,
              value: entry.license.hasPrefix("about.")
                ? interfaceCopy.label(entry.license, font: PaxTheme.Typography.time)
                : label(entry.license))
          }, style: .compact), key: "about.licenses")

    let body = NSStackView(views: [versionsGroup, licensesGroup])
    body.orientation = .vertical
    body.alignment = .leading
    body.spacing = PaxTheme.Spacing.medium
    body.isHidden = true
    versionsGroup.widthAnchor.constraint(equalTo: body.widthAnchor).isActive = true
    licensesGroup.widthAnchor.constraint(equalTo: body.widthAnchor).isActive = true
    detailsBody = body

    let container = NSStackView(views: [header, body])
    container.orientation = .vertical
    container.alignment = .leading
    container.spacing = PaxTheme.Spacing.tight
    header.widthAnchor.constraint(equalTo: container.widthAnchor).isActive = true
    body.widthAnchor.constraint(equalTo: container.widthAnchor).isActive = true

    let card = PaxCard(insets: NSEdgeInsets(top: 10, left: 14, bottom: 10, right: 14))
    card.contentView = container
    return card
  }

  @objc private func toggleDetails() {
    detailsExpanded.toggle()
    detailsBody?.isHidden = !detailsExpanded
    detailsToggle.image = NSImage(
      systemSymbolName: detailsExpanded ? "chevron.down" : "chevron.right",
      accessibilityDescription: nil)
  }

  private func confirmClearLogs() {
    let ctx = interfaceCopy.context
    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = ctx.text("about.disk.clear_logs_confirm_title")
    alert.informativeText = ctx.text("about.disk.clear_logs_confirm_body")
    alert.addButton(withTitle: ctx.text("about.disk.clear_logs"))
    alert.addButton(withTitle: ctx.text("common.cancel"))
    let runModal: (NSApplication.ModalResponse) -> Void = { [weak self] resp in
      if resp == .alertFirstButtonReturn {
        self?.store.clearHistoryLogs()
      }
    }
    if let win = view.window {
      alert.beginSheetModal(for: win, completionHandler: runModal)
    } else {
      runModal(alert.runModal())
    }
  }

  private func add(_ item: NSView) {
    content.addArrangedSubview(item)
    item.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
  }

  private func label(_ value: String) -> NSTextField {
    value.isEmpty
      ? interfaceCopy.label("about.version_unavailable", font: PaxTheme.Typography.time)
      : PaxText.label(value, font: PaxTheme.Typography.time)
  }

  private func row(_ title: String, detail: String, value: NSTextField) -> NSView {
    interfaceCopy.preference(title: title, detail: detail, control: value)
  }

  private func licenseRow(_ title: String, detail: String, value: NSView) -> NSView {
    let row = PaxPreferenceRow(title: title, detail: "", control: value, style: .compact)
    return interfaceCopy.bind(row, key: detail) { row, detail in
      row.apply(title: title, detail: detail)
    }
  }

  private func geolocationCredit() -> NSView {
    let link = PaxRouteButton(
      "IP2Location.io", symbol: "arrow.up.right", style: .quiet, target: self,
      action: #selector(openGeolocationProvider))
    link.imagePosition = .imageOnly
    link.setAccessibilityIdentifier("about-ip2location-link")
    return licenseRow(
      "IP2Location.io", detail: "diagnostic.source.ip2location_attribution", value: link)
  }

  @objc private func openGeolocationProvider() {
    if let url = URL(string: "https://www.ip2location.io") { NSWorkspace.shared.open(url) }
  }

  @objc private func performUpdateAction() {
    guard let update = store.update else { return }
    switch update.state {
    case .available: update.downloadAvailableUpdate()
    case .readyToInstall: update.installReadyUpdate()
    default: update.checkNow()
    }
  }

  @objc private func openUpdateNotes() {
    toggleChangelogPopover()
  }

  private func toggleChangelogPopover() {
    guard let update = store.update else { return }
    changelogPopover.toggle(
      relativeTo: updateHeadlineRow, store: update, context: interfaceCopy.context
    ) { [weak self] in
      self?.performUpdateAction()
    }
  }

  @objc private func toggleAutoCheck(_ sender: NSSwitch) {
    store.update?.autoCheckEnabled = sender.state == .on
  }

  private func renderUpdate() {
    guard let update = store.update, let action = updateActionButton else { return }
    autoCheckSwitch?.state = update.autoCheckEnabled ? .on : .off
    autoCheckLabel?.stringValue = interfaceCopy.text("about.update.auto_check")
    let isEnglish = interfaceCopy.context.language == .english
    let history = update.mergedHistory()
    let hasChangelog = !history.isEmpty
    let currentHeadline =
      (history.first(where: { $0.version == update.currentVersion }) ?? history.first)?
      .localizedNotes(isEnglish: isEnglish).headline ?? ""
    var badgeText = interfaceCopy.text("about.update.badge_up_to_date")
    var badgeTone: PaxToneBadge.Tone = .success
    var headline = currentHeadline.isEmpty ? interfaceCopy.text("about.update.idle") : currentHeadline
    var barFraction: Double?
    var barColor = PaxTheme.Color.accent
    var barSymbol: String?
    var barTitle: String?
    var barPercentText: String?
    var barReadout: String?
    var buttonKey = "about.update.check_action"
    var enabled = true
    var showNotes = false
    switch update.state {
    case .idle, .upToDate:
      break
    case .checking:
      badgeText = interfaceCopy.text("about.update.badge_checking")
      badgeTone = .neutral
      headline = interfaceCopy.text("about.update.checking")
      enabled = false
    case .available(let feed):
      badgeText = interfaceCopy.text("about.update.badge_available", ["version": feed.version])
      badgeTone = .warning
      let feedHeadline =
        feed.asHistoryEntry()?.localizedNotes(isEnglish: isEnglish).headline ?? ""
      headline =
        feedHeadline.isEmpty
        ? interfaceCopy.text("about.update.available", ["version": feed.version, "build": feed.build])
        : feedHeadline
      buttonKey = "about.update.download_action"
      showNotes = hasChangelog || !feed.releaseNotesURL.isEmpty
    case .downloading(let feed, let progress, let telemetry):
      let pct = Int((progress * 100).rounded())
      badgeText = ""
      badgeTone = .neutral
      barFraction = progress
      barColor = PaxTheme.Color.accent
      barSymbol = "arrow.down.circle.fill"
      barTitle = isEnglish ? "Downloading" : "正在下载"
      barPercentText = "\(pct)%"
      barReadout = AboutUpdateHeadlineRow.formatDownloadReadout(
        telemetry: telemetry, fallbackSize: feed.size)
      headline = ""
      buttonKey = "about.update.download_action"
      enabled = false
    case .verifying:
      badgeText = ""
      badgeTone = .success
      barFraction = 1.0
      barColor = PaxTheme.Color.healthy
      barSymbol = "checkmark.shield.fill"
      barTitle = isEnglish ? "Verifying" : "正在校验"
      barPercentText = "100%"
      barReadout = interfaceCopy.text("about.update.verifying")
      headline = ""
      buttonKey = "about.update.download_action"
      enabled = false
    case .readyToInstall(let feed, _, _):
      badgeText = interfaceCopy.text("about.update.badge_ready", ["version": feed.version])
      badgeTone = .success
      let feedHeadline =
        feed.asHistoryEntry()?.localizedNotes(isEnglish: isEnglish).headline ?? ""
      headline =
        feedHeadline.isEmpty
        ? interfaceCopy.text("about.update.ready", ["version": feed.version])
        : feedHeadline
      buttonKey = "about.update.install_action"
      showNotes = hasChangelog || !feed.releaseNotesURL.isEmpty
    case .installing:
      badgeText = interfaceCopy.text("about.update.badge_installing")
      badgeTone = .neutral
      headline = interfaceCopy.text("about.update.installing")
      buttonKey = "about.update.install_action"
      enabled = false
    case .failed(let key, let feed):
      badgeText = interfaceCopy.text("about.update.badge_failed")
      badgeTone = .error
      headline = interfaceCopy.text(key)
      showNotes = feed != nil && (hasChangelog || !(feed?.releaseNotesURL.isEmpty ?? true))
    }
    updateHeadlineRow.apply(
      badge: badgeText, tone: badgeTone, headline: headline,
      hint: interfaceCopy.text("about.update.changelog_hint"),
      interactive: hasChangelog && barFraction == nil,
      barFraction: barFraction, barColor: barColor,
      barSymbol: barSymbol, barTitle: barTitle,
      barPercentText: barPercentText, barReadout: barReadout)
    action.title = interfaceCopy.text(buttonKey)
    action.isEnabled = enabled
    updateNotesButton?.title = interfaceCopy.text("about.update.notes_action")
    updateNotesButton?.isHidden = !showNotes
  }

  private func renderAll() {
    let ctx = interfaceCopy.context
    let ver = store.version.isEmpty ? ctx.text("common.unknown") : store.version
    let bld = store.build.isEmpty ? ctx.text("common.unknown") : store.build
    versionBadge.text = "v\(ver) (\(bld))"
    let running = store.runningDaemon(context: ctx)
    daemonStatus.stringValue = running
    let kernelStr = store.kernel.isEmpty ? ctx.text("about.version_unavailable") : store.kernel
    envLine.stringValue = "\(store.system) · \(store.architecture) · sing-box \(kernelStr) · \(running)"
    detailsToggle.title = ctx.text("about.details_title")
    detailsSummary.stringValue = ctx.text(
      "about.details_summary", ["count": "\(AboutStore.licenses.count + 1)"])

    renderUpdate()
    performanceGrid.apply(store.performance, context: ctx)
    storageCard.apply(
      storage: store.sqliteStorage,
      iconCacheBytes: store.iconCacheBytes,
      langCacheBytes: store.langCacheBytes,
      urlCacheBytes: store.urlCacheBytes,
      cleaningKind: store.cleaningKind,
      lastFreedBytes: store.lastFreedBytes,
      lastCleanupKind: store.lastCleanupKind,
      canClearLogs: store.connected && store.telemetry != nil,
      context: ctx)
  }

  private func observe() {
    withObservationTracking {
      renderAll()
    } onChange: { [weak self] in
      Task { @MainActor [weak self] in self?.observe() }
    }
  }
}
