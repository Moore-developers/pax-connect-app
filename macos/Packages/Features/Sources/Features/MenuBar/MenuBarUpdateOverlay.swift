import AppKit
import PaxCore
import PaxUI
import QuartzCore

/// Two-stage 120fps update prompt anchored beneath the macOS menu bar status item:
/// 1. Non-activating 120fps spring banner toast (`NSPanel`, `.aqua`) with Pax cloud icon.
/// 2. Content-adaptive 120fps `PaxPopover` (`.aqua`) with tinted headline strip, icon-badged
///    highlights, native accent primary button, and in-place `PaxShareBar` progress.
@MainActor
public final class MenuBarUpdateOverlay {
  private let popover = PaxPopover(behavior: .transient)
  private var bannerPanel: NSPanel?
  private var shownBannerVersion: String?
  private weak var lastStatusButton: NSStatusBarButton?
  private weak var lastStore: AppUpdateStore?
  private var lastContext: PresentationContext = .chinese

  private static let lightAppearance = NSAppearance(named: .aqua)
  /// Pure achromatic white glass tint (NSGlassEffectView amplifies any RGB chroma) so the
  /// popover stays crisp frosted white even over a pitch-black desktop on macOS 26/27.
  private static let lightGlassTint = NSColor(white: 1.0, alpha: 0.78)
  private static let highlightSymbols = [
    "sparkles", "bolt.fill", "chart.bar.fill", "checkmark.shield.fill",
  ]

  public init() {}

  public var isPopoverShown: Bool { popover.isShown }

  public func closeAll() {
    dismissBanner(animated: false)
    popover.close()
  }

  /// Syncs banner & popover visibility whenever `AppUpdateStore.state` changes.
  public func sync(
    store: AppUpdateStore, statusButton: NSStatusBarButton?, context: PresentationContext
  ) {
    lastStore = store
    lastStatusButton = statusButton
    lastContext = context

    if popover.isShown, let button = statusButton {
      renderPopover(store: store, anchor: button, context: context, openIfClosed: false)
      return
    }

    if let feed = store.shouldPromptForAvailableUpdate(), let button = statusButton {
      if shownBannerVersion != feed.version || bannerPanel == nil {
        showBanner(feed: feed, store: store, anchor: button, context: context)
      }
    } else if bannerPanel != nil {
      dismissBanner(animated: true)
    }
  }

  /// Opens the 120fps content-adaptive update confirmation popover anchored under the menu bar icon.
  public func openConfirmationPopover(
    store: AppUpdateStore, statusButton: NSStatusBarButton, context: PresentationContext
  ) {
    lastStore = store
    lastStatusButton = statusButton
    lastContext = context
    dismissBanner(animated: false)
    renderPopover(store: store, anchor: statusButton, context: context, openIfClosed: true)
  }

  // MARK: - Stage 1: Non-activating 120fps Menu Bar Banner

  private func showBanner(
    feed: AppUpdateFeed, store: AppUpdateStore, anchor: NSStatusBarButton,
    context: PresentationContext
  ) {
    dismissBanner(animated: false)
    guard let anchorWindow = anchor.window else { return }
    shownBannerVersion = feed.version

    let isEnglish = context.language == .english
    let headline =
      feed.asHistoryEntry()?.localizedNotes(isEnglish: isEnglish).headline
      ?? (isEnglish ? "A new version is ready to install" : "有新版本可立即更新")

    let content = MenuBarUpdateViews.makeBanner(
      version: feed.version, headline: headline,
      viewHint: context.text("about.update.prompt_view"),
      onOpen: { [weak self, weak store, weak anchor] in
        guard let self, let store, let anchor else { return }
        self.openConfirmationPopover(store: store, statusButton: anchor, context: self.lastContext)
      },
      onDismiss: { [weak self, weak store] in
        store?.dismissPrompt(for: feed.version)
        self?.dismissBanner(animated: true)
      })

    content.appearance = Self.lightAppearance
    content.layoutSubtreeIfNeeded()
    let fit = content.fittingSize
    let width = min(450, max(300, ceil(fit.width)))
    let height = max(42, ceil(fit.height))

    let buttonFrame = anchorWindow.convertToScreen(anchor.convert(anchor.bounds, to: nil))
    let screenFrame =
      anchorWindow.screen?.visibleFrame ?? NSScreen.main?.visibleFrame
      ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
    let x = min(
      max(screenFrame.minX + 10, buttonFrame.midX - width / 2),
      screenFrame.maxX - width - 10)
    let y = buttonFrame.minY - height - 6

    let panel = NSPanel(
      contentRect: NSRect(x: x, y: y, width: width, height: height),
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered, defer: false)
    panel.appearance = Self.lightAppearance
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    panel.level = .statusBar
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
    panel.contentView = content
    panel.alphaValue = 0
    panel.orderFrontRegardless()
    bannerPanel = panel

    if !PaxMotion.reducesMotion {
      panel.setFrameOrigin(NSPoint(x: x, y: y + 8))
      NSAnimationContext.runAnimationGroup { ctx in
        ctx.duration = 0.24
        ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
        panel.animator().alphaValue = 1
        panel.animator().setFrameOrigin(NSPoint(x: x, y: y))
      }
    } else {
      panel.alphaValue = 1
    }
  }

  private func dismissBanner(animated: Bool) {
    guard let panel = bannerPanel else { return }
    bannerPanel = nil
    if animated && !PaxMotion.reducesMotion {
      NSAnimationContext.runAnimationGroup(
        { ctx in
          ctx.duration = 0.14
          panel.animator().alphaValue = 0
        },
        completionHandler: {
          Task { @MainActor in panel.orderOut(nil) }
        })
    } else {
      panel.orderOut(nil)
    }
  }

  // MARK: - Stage 2: 120fps Content-Adaptive Confirmation & In-Place Progress Popover

  private func renderPopover(
    store: AppUpdateStore, anchor: NSStatusBarButton, context: PresentationContext,
    openIfClosed: Bool
  ) {
    let isEnglish = context.language == .english
    let stateKey: String
    switch store.state {
    case .available(let f): stateKey = "avail:\(f.version)"
    case .downloading(let f, let p, let t):
      stateKey = "dl:\(f.version):\(Int((p * 100).rounded())):\(t.bytesWritten / 65536)"
    case .verifying(let f): stateKey = "ver:\(f.version)"
    case .readyToInstall(let f, _, _): stateKey = "ready:\(f.version)"
    case .installing(let f): stateKey = "inst:\(f.version)"
    case .failed(let k, _): stateKey = "fail:\(k)"
    default: stateKey = "other"
    }
    let fingerprint = "menubar-update-v4|\(stateKey)|\(isEnglish ? "en" : "zh")"

    let isBusy: Bool
    switch store.state {
    case .downloading, .verifying, .installing: isBusy = true
    default: isBusy = false
    }
    popover.popover.behavior = isBusy ? .applicationDefined : .transient

    popover.prepare(
      fingerprint: fingerprint, width: 392, maxHeight: 520,
      insets: NSEdgeInsets(top: 16, left: 18, bottom: 16, right: 18)
    ) { [weak self] in
      self?.buildPopoverContent(store: store, context: context, isEnglish: isEnglish) ?? NSView()
    }
    if openIfClosed && !popover.isShown {
      popover.show(
        relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY,
        appearance: Self.lightAppearance, glassTintColor: Self.lightGlassTint,
        activateForKeyPresentation: true)
    }
  }

  private func buildPopoverContent(
    store: AppUpdateStore, context: PresentationContext, isEnglish: Bool
  ) -> NSView {
    let root = NSStackView()
    root.orientation = .vertical
    root.alignment = .leading
    root.spacing = 12

    // 1. Brand header: 28x28 Pax cloud icon + title/size + crisp version transition badge
    let feed = store.activeFeed()
    let targetVer = feed?.version ?? store.currentVersion
    let appIcon = NSImageView(image: NSApp.applicationIconImage)
    appIcon.imageScaling = .scaleProportionallyUpOrDown
    appIcon.translatesAutoresizingMaskIntoConstraints = false
    appIcon.widthAnchor.constraint(equalToConstant: 28).isActive = true
    appIcon.heightAnchor.constraint(equalToConstant: 28).isActive = true

    let title = PaxText.label(
      "Pax Connect \(targetVer)", font: PaxTheme.Typography.label(size: 14, weight: .semibold))
    let sizeText: String = {
      guard let bytes = feed?.size, bytes > 0 else {
        return isEnglish ? "New release ready" : "发现新版本"
      }
      let mb = String(format: "%.1f MB", Double(bytes) / 1_048_576.0)
      return isEnglish ? "New release · \(mb)" : "发现新版本 · 约 \(mb)"
    }()
    let subtitle = PaxText.label(sizeText, font: PaxTheme.Typography.caption())
    subtitle.textColor = MenuBarUpdateViews.crispSecondaryTextColor
    let titleCol = NSStackView(views: [title, subtitle])
    titleCol.orientation = .vertical
    titleCol.alignment = .leading
    titleCol.spacing = 1

    let verBadge = PaxToneBadge("v\(store.currentVersion) → v\(targetVer)", tone: .success)
    verBadge.compact = true

    let head = NSStackView(views: [appIcon, titleCol, NSView(), verBadge])
    head.orientation = .horizontal
    head.alignment = .centerY
    head.spacing = 10
    root.addArrangedSubview(head)
    head.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true

    // 2. Scrollable release notes body: header stays pinned at top, footer stays pinned at bottom.
    let pending = store.pendingUpgradeEntries()
    let entries: [ReleaseHistoryEntry]
    if !pending.isEmpty {
      entries = pending
    } else if let entry = feed?.asHistoryEntry() {
      entries = [entry]
    } else {
      entries = Array(store.mergedHistory().prefix(1))
    }

    let notesStack = NSStackView()
    notesStack.orientation = .vertical
    notesStack.alignment = .leading
    notesStack.spacing = 12

    for (idx, entry) in entries.enumerated() {
      if idx > 0 {
        let sep = NSBox()
        sep.boxType = .separator
        notesStack.addArrangedSubview(sep)
        sep.widthAnchor.constraint(equalTo: notesStack.widthAnchor).isActive = true
      }
      let notes = entry.localizedNotes(isEnglish: isEnglish)
      // Avoid duplicating the headline target version right under "Pax Connect X.Y.Z".
      // Only label older rolled-up versions when scrolling past the latest release.
      if entries.count > 1 && (idx > 0 || entry.version != targetVer) {
        let subBadge = PaxToneBadge("v\(entry.version)", tone: .neutral)
        subBadge.compact = true
        notesStack.addArrangedSubview(subBadge)
      }
      if !notes.headline.isEmpty {
        let strip = MenuBarUpdateViews.makeHeadlineStrip(notes.headline)
        notesStack.addArrangedSubview(strip)
        strip.widthAnchor.constraint(equalTo: notesStack.widthAnchor).isActive = true
      }
      for (itemIdx, item) in notes.highlights.enumerated() {
        let sym = Self.highlightSymbols[itemIdx % Self.highlightSymbols.count]
        let itemRow = MenuBarUpdateViews.makeHighlightRow(
          symbol: sym, title: item.title, detail: item.detail)
        notesStack.addArrangedSubview(itemRow)
        itemRow.widthAnchor.constraint(equalTo: notesStack.widthAnchor).isActive = true
      }
    }

    let notesArea = MenuBarUpdateViews.makeScrollableNotes(
      notesStack, width: 356, maxHeight: 296)
    root.addArrangedSubview(notesArea)
    notesArea.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true

    // 3. In-place 120fps PaxShareBar progress section during download / verify
    if case .downloading(let activeFeed, let progress, let telemetry) = store.state {
      let sep = NSBox()
      sep.boxType = .separator
      root.addArrangedSubview(sep)
      sep.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true

      let pct = Int((progress * 100).rounded())
      let bar = PaxShareBar(
        segments: [PaxChartSegment("download", value: max(0.015, progress))],
        colors: [PaxTheme.Color.accent], gradient: true, total: 1.0)
      bar.translatesAutoresizingMaskIntoConstraints = false
      bar.heightAnchor.constraint(equalToConstant: 8).isActive = true
      root.addArrangedSubview(bar)
      bar.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true

      let readout = AboutUpdateHeadlineRow.formatDownloadReadout(
        telemetry: telemetry, fallbackSize: activeFeed.size)
      let statusLine = PaxText.label(
        "\(pct)% · \(readout)",
        font: .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium), secondary: true)
      root.addArrangedSubview(statusLine)
    } else if case .verifying = store.state {
      let sep = NSBox()
      sep.boxType = .separator
      root.addArrangedSubview(sep)
      sep.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true

      let bar = PaxShareBar(
        segments: [PaxChartSegment("verify", value: 1.0)],
        colors: [PaxTheme.Color.healthy], gradient: true, total: 1.0)
      bar.translatesAutoresizingMaskIntoConstraints = false
      bar.heightAnchor.constraint(equalToConstant: 8).isActive = true
      root.addArrangedSubview(bar)
      bar.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true

      let statusLine = PaxText.label(
        context.text("about.update.verifying"), font: PaxTheme.Typography.caption(), secondary: true
      )
      root.addArrangedSubview(statusLine)
    } else if case .failed(let key, _) = store.state {
      let err = PaxText.label(context.text(key), font: PaxTheme.Typography.caption())
      err.textColor = .systemRed
      root.addArrangedSubview(err)
    }

    // 4. Footer: quiet secondary "Later" + native blue accent primary button
    let footSep = NSBox()
    footSep.boxType = .separator
    root.addArrangedSubview(footSep)
    footSep.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true

    let laterBtn = NSButton(
      title: context.text("about.update.prompt_later"), target: nil, action: nil)
    laterBtn.bezelStyle = .push
    laterBtn.controlSize = .regular
    MenuBarUpdateViews.attachAction(to: laterBtn, key: "paxLaterRelay") { [weak self, weak store] in
      if let v = store?.activeFeed()?.version { store?.dismissPrompt(for: v) }
      self?.popover.close()
    }

    let primaryTitle: String
    let primaryEnabled: Bool
    switch store.state {
    case .readyToInstall:
      primaryTitle = context.text("about.update.install_action")
      primaryEnabled = true
    case .downloading, .verifying, .installing:
      primaryTitle = context.text("about.update.download_action")
      primaryEnabled = false
    default:
      primaryTitle = context.text("about.update.prompt_update_now")
      primaryEnabled = true
    }

    let primaryBtn = NSButton(title: primaryTitle, target: nil, action: nil)
    primaryBtn.bezelStyle = .push
    primaryBtn.controlSize = .regular
    primaryBtn.bezelColor = .controlAccentColor
    primaryBtn.keyEquivalent = "\r"
    primaryBtn.isEnabled = primaryEnabled
    MenuBarUpdateViews.attachAction(to: primaryBtn, key: "paxPrimaryRelay") { [weak store] in
      guard let store else { return }
      switch store.state {
      case .available: store.downloadAvailableUpdate()
      case .readyToInstall: store.installReadyUpdate()
      default: store.checkNow()
      }
    }

    let footer = NSStackView(views: [laterBtn, NSView(), primaryBtn])
    footer.orientation = .horizontal
    footer.alignment = .centerY
    footer.spacing = 8
    root.addArrangedSubview(footer)
    footer.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
    return root
  }
}
