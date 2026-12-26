import AppKit
import PaxCore
import PaxUI

/// Persistent L2 editorial update popover view.
/// Header & expandable highlights stay mounted while download/verify/ready progress updates
/// strictly in place (zero view teardown, zero scroll jump, true 120fps `PaxShareBar`).
@MainActor
final class MenuBarUpdatePopoverView: NSView {
  static let contentWidth: CGFloat = 340
  static let popoverWidth: CGFloat = 376
  private static let maxNotesHeight: CGFloat = 264

  private let rootStack = NSStackView()
  let titleLabel = PaxText.label(
    "", font: PaxTheme.Typography.label(size: 14, weight: .semibold))
  let subtitleLabel = PaxText.label(
    "", font: .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular), secondary: true)
  let notesLinkBtn = NSButton(title: "", target: nil, action: nil)

  private let notesSlot = NSView()
  private let notesStack = NSStackView()
  private var notesScrollView: NSScrollView?
  private var notesHeightConstraint: NSLayoutConstraint?

  let noticeBox = UpdateSemanticStrip()

  let progressContainer = NSStackView()
  let progressLeadingLabel = PaxText.label(
    "", font: .monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold))
  let progressTrailingLabel = PaxText.label(
    "", font: .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular), secondary: true)
  let progressBar = PaxShareBar(
    segments: [PaxChartSegment("download", value: 0.015)],
    colors: [PaxTheme.Color.accent],
    gradient: true,
    total: 1.0)
  let cancelDownloadBtn = NSButton(title: "", target: nil, action: nil)

  let footerSep = UpdateHairlineView()
  let secondaryBtn = UpdateOverlayButton(.secondary, title: "")
  let primaryBtn = UpdateOverlayButton(.primaryBlue, title: "")

  var renderedNotesKey: String = ""
  private var highlightRows: [UpdateHighlightRowView] = []
  weak var boundStore: AppUpdateStore?
  var currentContext: PresentationContext = .chinese
  private let onDismissPopover: () -> Void
  private let onRequestResize: () -> Void

  init(
    onDismissPopover: @escaping () -> Void,
    onRequestResize: @escaping () -> Void
  ) {
    self.onDismissPopover = onDismissPopover
    self.onRequestResize = onRequestResize
    super.init(frame: .zero)
    appearance = UpdateLightPalette.appearance
    translatesAutoresizingMaskIntoConstraints = false
    widthAnchor.constraint(equalToConstant: Self.contentWidth).isActive = true
    buildSkeleton()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("代码构建") }

  private func buildSkeleton() {
    rootStack.orientation = .vertical
    rootStack.alignment = .leading
    rootStack.spacing = 12
    rootStack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(rootStack)
    NSLayoutConstraint.activate([
      rootStack.leadingAnchor.constraint(equalTo: leadingAnchor),
      rootStack.trailingAnchor.constraint(equalTo: trailingAnchor),
      rootStack.topAnchor.constraint(equalTo: topAnchor),
      rootStack.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])

    // Zone 1: Identity header
    let appIcon = NSImageView(image: NSApp.applicationIconImage)
    appIcon.imageScaling = .scaleProportionallyUpOrDown
    appIcon.translatesAutoresizingMaskIntoConstraints = false
    appIcon.widthAnchor.constraint(equalToConstant: 34).isActive = true
    appIcon.heightAnchor.constraint(equalToConstant: 34).isActive = true

    titleLabel.textColor = UpdateLightPalette.inkPrimary
    titleLabel.lineBreakMode = .byTruncatingTail
    titleLabel.setContentHuggingPriority(.required, for: .horizontal)
    titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

    notesLinkBtn.isBordered = false
    notesLinkBtn.font = PaxTheme.Typography.label(size: 11.5, weight: .medium)
    notesLinkBtn.contentTintColor = UpdateLightPalette.accentBlue
    notesLinkBtn.setContentHuggingPriority(.required, for: .horizontal)
    notesLinkBtn.setContentCompressionResistancePriority(.required, for: .horizontal)
    notesLinkBtn.target = self
    notesLinkBtn.action = #selector(openFullReleaseNotes)

    let topSpacer = NSView()
    topSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
    topSpacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    topSpacer.widthAnchor.constraint(greaterThanOrEqualToConstant: 8).isActive = true

    let topLine = NSStackView(views: [titleLabel, topSpacer, notesLinkBtn])
    topLine.orientation = .horizontal
    topLine.alignment = .firstBaseline
    topLine.spacing = 6

    subtitleLabel.textColor = UpdateLightPalette.inkSecondary
    subtitleLabel.lineBreakMode = .byTruncatingTail
    subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    let titleCol = NSStackView(views: [topLine, subtitleLabel])
    titleCol.orientation = .vertical
    titleCol.alignment = .leading
    titleCol.spacing = 3
    topLine.widthAnchor.constraint(equalTo: titleCol.widthAnchor).isActive = true
    subtitleLabel.widthAnchor.constraint(equalTo: titleCol.widthAnchor).isActive = true

    let headerRow = NSStackView(views: [appIcon, titleCol])
    headerRow.orientation = .horizontal
    headerRow.alignment = .centerY
    headerRow.spacing = 12
    rootStack.addArrangedSubview(headerRow)
    headerRow.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true
    rootStack.setCustomSpacing(14, after: headerRow)

    let headSep = UpdateHairlineView()
    rootStack.addArrangedSubview(headSep)
    headSep.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true
    rootStack.setCustomSpacing(10, after: headSep)

    // Zone 2: Editorial scannable highlights container
    notesSlot.translatesAutoresizingMaskIntoConstraints = false
    notesStack.orientation = .vertical
    notesStack.alignment = .leading
    notesStack.spacing = 6
    notesStack.translatesAutoresizingMaskIntoConstraints = false
    rootStack.addArrangedSubview(notesSlot)
    notesSlot.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true
    rootStack.setCustomSpacing(12, after: notesSlot)

    // Zone 3a: Pre-flight / Verified / Error semantic notice strip
    noticeBox.translatesAutoresizingMaskIntoConstraints = false
    noticeBox.isHidden = true
    rootStack.addArrangedSubview(noticeBox)
    noticeBox.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true

    // Zone 3b: In-place 120fps download / verify progress strip
    progressContainer.orientation = .vertical
    progressContainer.alignment = .leading
    progressContainer.spacing = 8
    progressContainer.isHidden = true

    let progressTopSep = UpdateHairlineView()
    progressContainer.addArrangedSubview(progressTopSep)
    progressTopSep.widthAnchor.constraint(equalTo: progressContainer.widthAnchor).isActive = true
    progressContainer.setCustomSpacing(12, after: progressTopSep)

    progressLeadingLabel.textColor = UpdateLightPalette.inkPrimary
    progressTrailingLabel.textColor = UpdateLightPalette.inkSecondary
    let progressSpacer = NSView()
    progressSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
    progressSpacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    let progressMetaRow = NSStackView(views: [
      progressLeadingLabel, progressSpacer, progressTrailingLabel,
    ])
    progressMetaRow.orientation = .horizontal
    progressMetaRow.alignment = .firstBaseline
    progressMetaRow.spacing = 8

    progressBar.translatesAutoresizingMaskIntoConstraints = false
    progressBar.heightAnchor.constraint(equalToConstant: 6).isActive = true

    cancelDownloadBtn.isBordered = false
    cancelDownloadBtn.image = NSImage(
      systemSymbolName: "xmark.circle.fill", accessibilityDescription: nil)
    cancelDownloadBtn.symbolConfiguration = .init(pointSize: 13.5, weight: .regular)
    cancelDownloadBtn.contentTintColor = UpdateLightPalette.inkTertiary
    cancelDownloadBtn.translatesAutoresizingMaskIntoConstraints = false
    cancelDownloadBtn.widthAnchor.constraint(equalToConstant: 18).isActive = true
    cancelDownloadBtn.heightAnchor.constraint(equalToConstant: 18).isActive = true
    cancelDownloadBtn.target = self
    cancelDownloadBtn.action = #selector(handleCancelDownload)

    let barRow = NSStackView(views: [progressBar, cancelDownloadBtn])
    barRow.orientation = .horizontal
    barRow.alignment = .centerY
    barRow.spacing = 8

    progressContainer.addArrangedSubview(progressMetaRow)
    progressContainer.addArrangedSubview(barRow)
    progressMetaRow.widthAnchor.constraint(equalTo: progressContainer.widthAnchor).isActive = true
    barRow.widthAnchor.constraint(equalTo: progressContainer.widthAnchor).isActive = true

    rootStack.addArrangedSubview(progressContainer)
    progressContainer.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true

    // Zone 4: Stable action footer
    rootStack.addArrangedSubview(footerSep)
    footerSep.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true
    rootStack.setCustomSpacing(12, after: footerSep)

    secondaryBtn.target = self
    secondaryBtn.action = #selector(handleSecondaryAction(_:))

    primaryBtn.keyEquivalent = "\r"
    primaryBtn.target = self
    primaryBtn.action = #selector(handlePrimaryAction)

    let footerRow = NSStackView(views: [secondaryBtn, NSView(), primaryBtn])
    footerRow.orientation = .horizontal
    footerRow.alignment = .centerY
    footerRow.spacing = 8
    rootStack.addArrangedSubview(footerRow)
    footerRow.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true
  }

  func measuredPopoverSize(insets: NSEdgeInsets) -> NSSize {
    layoutSubtreeIfNeeded()
    let fitHeight = ceil(fittingSize.height + insets.top + insets.bottom)
    return NSSize(width: Self.popoverWidth, height: min(540, max(220, fitHeight)))
  }

  func rebuildNotes(
    store: AppUpdateStore, feed: AppUpdateFeed?, pending: [ReleaseHistoryEntry],
    context: PresentationContext, isEnglish: Bool
  ) {
    highlightRows.removeAll()
    for view in notesStack.arrangedSubviews {
      notesStack.removeArrangedSubview(view)
      view.removeFromSuperview()
    }

    let entries: [ReleaseHistoryEntry]
    if !pending.isEmpty {
      entries = pending
    } else if let entry = feed?.asHistoryEntry() {
      entries = [entry]
    } else {
      entries = Array(store.mergedHistory().prefix(1))
    }

    let expandCopy = context.text("about.update.prompt_expand")
    let collapseCopy = context.text("about.update.prompt_collapse")
    let targetVer = feed?.version ?? store.currentVersion

    if entries.count > 1 {
      let multiLabel = PaxText.label(
        context.text("about.update.multi_version_badge", ["count": "\(entries.count)"]),
        font: PaxTheme.Typography.label(size: 11, weight: .medium), secondary: true)
      notesStack.addArrangedSubview(multiLabel)
    }

    for (entryIdx, entry) in entries.enumerated() {
      if entryIdx > 0 {
        let sep = UpdateHairlineView()
        notesStack.addArrangedSubview(sep)
        sep.widthAnchor.constraint(equalTo: notesStack.widthAnchor).isActive = true
      }
      if entries.count > 1 && (entryIdx > 0 || entry.version != targetVer) {
        let verLabel = PaxText.label(
          "v\(entry.version)" + (entry.date.isEmpty ? "" : " · \(entry.date)"),
          font: .monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold), secondary: true)
        notesStack.addArrangedSubview(verLabel)
      }
      let notes = entry.localizedNotes(isEnglish: isEnglish)
      if notes.highlights.isEmpty && !notes.headline.isEmpty {
        let summary = PaxText.label(
          notes.headline, font: PaxTheme.Typography.label(size: 12, weight: .regular),
          secondary: true, wrapping: true)
        summary.preferredMaxLayoutWidth = Self.contentWidth - 8
        notesStack.addArrangedSubview(summary)
      } else {
        for (itemIdx, item) in notes.highlights.enumerated() {
          let row = UpdateHighlightRowView(
            title: item.title,
            detail: item.detail,
            accentDot: entryIdx == 0 && itemIdx == 0,
            expandLabel: expandCopy,
            collapseLabel: collapseCopy
          ) { [weak self] in
            self?.relayoutNotesContainer()
            self?.onRequestResize()
          }
          highlightRows.append(row)
          notesStack.addArrangedSubview(row)
          row.widthAnchor.constraint(equalTo: notesStack.widthAnchor).isActive = true
        }
      }
    }
    relayoutNotesContainer()
  }

  private func relayoutNotesContainer() {
    let previousScrollY = notesScrollView?.contentView.bounds.origin.y ?? 0
    for row in highlightRows { row.resetHover() }
    notesScrollView?.removeFromSuperview()
    notesScrollView = nil
    notesStack.removeFromSuperview()
    notesHeightConstraint?.isActive = false
    notesHeightConstraint = nil

    for row in highlightRows { row.updateWrapWidth(Self.contentWidth) }
    let measureDoc = UpdateFlippedView()
    measureDoc.addSubview(notesStack)
    NSLayoutConstraint.activate([
      notesStack.leadingAnchor.constraint(equalTo: measureDoc.leadingAnchor),
      notesStack.trailingAnchor.constraint(equalTo: measureDoc.trailingAnchor),
      notesStack.topAnchor.constraint(equalTo: measureDoc.topAnchor),
      notesStack.bottomAnchor.constraint(equalTo: measureDoc.bottomAnchor),
      notesStack.widthAnchor.constraint(equalToConstant: Self.contentWidth),
    ])
    measureDoc.layoutSubtreeIfNeeded()
    let naturalHeight = ceil(notesStack.fittingSize.height)

    if naturalHeight <= Self.maxNotesHeight + 1 {
      notesStack.removeFromSuperview()
      notesSlot.addSubview(notesStack)
      NSLayoutConstraint.activate([
        notesStack.leadingAnchor.constraint(equalTo: notesSlot.leadingAnchor),
        notesStack.trailingAnchor.constraint(equalTo: notesSlot.trailingAnchor),
        notesStack.topAnchor.constraint(equalTo: notesSlot.topAnchor),
        notesStack.bottomAnchor.constraint(equalTo: notesSlot.bottomAnchor),
      ])
      return
    }

    notesStack.removeFromSuperview()
    let innerWidth = Self.contentWidth - 10
    for row in highlightRows { row.updateWrapWidth(innerWidth) }
    let doc = UpdateFlippedView()
    doc.addSubview(notesStack)
    NSLayoutConstraint.activate([
      notesStack.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
      notesStack.trailingAnchor.constraint(equalTo: doc.trailingAnchor, constant: -10),
      notesStack.topAnchor.constraint(equalTo: doc.topAnchor, constant: 4),
      notesStack.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -4),
      notesStack.widthAnchor.constraint(equalToConstant: innerWidth),
    ])
    doc.layoutSubtreeIfNeeded()
    let docHeight = ceil(notesStack.fittingSize.height) + 8
    doc.frame = NSRect(x: 0, y: 0, width: Self.contentWidth, height: docHeight)

    let scroll = NSScrollView(
      frame: NSRect(x: 0, y: 0, width: Self.contentWidth, height: Self.maxNotesHeight))
    scroll.translatesAutoresizingMaskIntoConstraints = false
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.scrollerStyle = .overlay
    scroll.documentView = doc
    let maxY = max(0, docHeight - Self.maxNotesHeight)
    doc.scroll(NSPoint(x: 0, y: min(previousScrollY, maxY)))

    notesSlot.addSubview(scroll)
    let heightConstraint = scroll.heightAnchor.constraint(equalToConstant: Self.maxNotesHeight)
    notesHeightConstraint = heightConstraint
    NSLayoutConstraint.activate([
      scroll.leadingAnchor.constraint(equalTo: notesSlot.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: notesSlot.trailingAnchor),
      scroll.topAnchor.constraint(equalTo: notesSlot.topAnchor),
      scroll.bottomAnchor.constraint(equalTo: notesSlot.bottomAnchor),
      heightConstraint,
    ])
    notesScrollView = scroll
  }

  @objc private func openFullReleaseNotes() {
    boundStore?.openAllReleasesPage()
  }

  @objc private func handleCancelDownload() {
    boundStore?.cancelDownload()
  }

  @objc private func handlePrimaryAction() {
    guard let store = boundStore else { return }
    switch store.state {
    case .available, .failed:
      store.downloadAvailableUpdate()
    case .readyToInstall:
      store.installReadyUpdate()
    default:
      store.checkNow()
    }
  }

  @objc private func handleSecondaryAction(_ sender: NSButton) {
    guard let store = boundStore else {
      onDismissPopover()
      return
    }
    switch store.state {
    case .downloading, .verifying, .installing:
      onDismissPopover()
    case .readyToInstall(let feed, _, _):
      store.dismissReadyPrompt(for: feed.version)
      onDismissPopover()
    default:
      guard let version = store.activeFeed()?.version else {
        onDismissPopover()
        return
      }
      let menu = NSMenu()
      menu.appearance = UpdateLightPalette.appearance
      let snoozeItem = NSMenuItem(
        title: currentContext.text("about.update.prompt_snooze_24h"),
        action: #selector(handleSnooze24h), keyEquivalent: "")
      snoozeItem.target = self
      snoozeItem.representedObject = version
      menu.addItem(snoozeItem)

      let skipItem = NSMenuItem(
        title: currentContext.text("about.update.prompt_skip_version", ["version": version]),
        action: #selector(handleSkipVersion), keyEquivalent: "")
      skipItem.target = self
      skipItem.representedObject = version
      menu.addItem(skipItem)

      menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }
  }

  @objc private func handleSnooze24h(_ sender: NSMenuItem) {
    if let version = sender.representedObject as? String {
      boundStore?.snoozePrompt(for: version)
    }
    onDismissPopover()
  }

  @objc private func handleSkipVersion(_ sender: NSMenuItem) {
    if let version = sender.representedObject as? String {
      boundStore?.skipVersion(version)
    }
    onDismissPopover()
  }
}
