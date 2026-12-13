import AppKit
import PaxCore
import PaxUI

/// Interactive 3-part row: semantic status pill + primary benefit headline (or 120fps PaxShareBar
/// horizontal progress bar during download/verify) + changelog hint.
@MainActor
final class AboutUpdateHeadlineRow: NSView {
  private let statusBadge = PaxToneBadge("", tone: .neutral)
  private let progressIcon = NSImageView()
  private let progressTitle = PaxText.label(
    "", font: PaxTheme.Typography.label(size: 12, weight: .medium))
  private let progressBar = PaxShareBar(
    segments: [PaxChartSegment("download", value: 0)],
    colors: [PaxTheme.Color.accent],
    gradient: true,
    total: 1)
  private let progressReadout = NSTextField(labelWithString: "")
  private let headlineLabel = PaxText.label("", font: PaxTheme.Typography.label(size: 12, weight: .regular))
  private let chevron = PaxText.label("", font: PaxTheme.Typography.caption(), secondary: true)
  private var trackingArea: NSTrackingArea?
  private var hovered = false { didSet { needsDisplay = true } }
  private let onClick: () -> Void

  var isInteractive = false {
    didSet {
      chevron.isHidden = !isInteractive
      if !isInteractive { hovered = false }
    }
  }

  init(onClick: @escaping () -> Void) {
    self.onClick = onClick
    super.init(frame: .zero)
    wantsLayer = true
    layer?.cornerRadius = 6
    layer?.masksToBounds = true

    statusBadge.compact = true
    statusBadge.setContentHuggingPriority(.required, for: .horizontal)
    statusBadge.setContentCompressionResistancePriority(.required, for: .horizontal)

    progressIcon.imageScaling = .scaleProportionallyDown
    progressIcon.translatesAutoresizingMaskIntoConstraints = false
    progressIcon.widthAnchor.constraint(equalToConstant: 14).isActive = true
    progressIcon.heightAnchor.constraint(equalToConstant: 14).isActive = true
    progressIcon.isHidden = true

    progressTitle.setContentHuggingPriority(.required, for: .horizontal)
    progressTitle.setContentCompressionResistancePriority(.required, for: .horizontal)
    progressTitle.isHidden = true

    progressBar.translatesAutoresizingMaskIntoConstraints = false
    progressBar.widthAnchor.constraint(equalToConstant: 156).isActive = true
    progressBar.heightAnchor.constraint(equalToConstant: 8).isActive = true
    progressBar.isHidden = true

    progressReadout.setContentHuggingPriority(.required, for: .horizontal)
    progressReadout.setContentCompressionResistancePriority(.required, for: .horizontal)
    progressReadout.isHidden = true

    headlineLabel.textColor = .labelColor
    headlineLabel.lineBreakMode = .byTruncatingTail
    headlineLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    chevron.textColor = .controlAccentColor
    chevron.setContentHuggingPriority(.required, for: .horizontal)
    chevron.setContentCompressionResistancePriority(.required, for: .horizontal)
    chevron.isHidden = true

    let row = NSStackView(views: [
      statusBadge, progressIcon, progressTitle, progressBar, progressReadout, headlineLabel, chevron,
    ])
    row.orientation = .horizontal
    row.alignment = .centerY
    row.spacing = 8
    row.setCustomSpacing(5, after: progressIcon)
    row.translatesAutoresizingMaskIntoConstraints = false
    addSubview(row)
    NSLayoutConstraint.activate([
      row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
      row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
      row.topAnchor.constraint(equalTo: topAnchor, constant: 2),
      row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func apply(
    badge: String, tone: PaxToneBadge.Tone, headline: String, hint: String, interactive: Bool,
    barFraction: Double? = nil, barColor: NSColor = PaxTheme.Color.accent,
    barSymbol: String? = nil, barTitle: String? = nil,
    barPercentText: String? = nil, barReadout: String? = nil
  ) {
    if let fraction = barFraction {
      statusBadge.isHidden = true
      let symbolName = barSymbol ?? "arrow.down.circle.fill"
      let cfg = NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
      progressIcon.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
        .withSymbolConfiguration(cfg)
      progressIcon.contentTintColor = barColor
      progressIcon.isHidden = false

      let title = barTitle ?? badge
      progressTitle.stringValue = title
      progressTitle.textColor = .labelColor
      progressTitle.isHidden = title.isEmpty

      let clamped = max(0.015, min(1.0, fraction))
      progressBar.isHidden = false
      progressBar.update(
        segments: [PaxChartSegment(title, value: clamped)],
        colors: [barColor],
        total: 1.0)

      let attr = NSMutableAttributedString()
      if let pct = barPercentText, !pct.isEmpty {
        attr.append(
          NSAttributedString(
            string: pct,
            attributes: [
              .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
              .foregroundColor: NSColor.labelColor,
            ]))
      }
      if let readout = barReadout, !readout.isEmpty {
        if attr.length > 0 {
          attr.append(
            NSAttributedString(
              string: " · ",
              attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .regular),
                .foregroundColor: NSColor.tertiaryLabelColor,
              ]))
        }
        attr.append(
          NSAttributedString(
            string: readout,
            attributes: [
              .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .regular),
              .foregroundColor: NSColor.secondaryLabelColor,
            ]))
      }
      progressReadout.attributedStringValue = attr
      progressReadout.isHidden = attr.length == 0
      headlineLabel.isHidden = true
    } else {
      statusBadge.isHidden = badge.isEmpty
      statusBadge.text = badge
      statusBadge.tone = tone
      progressIcon.isHidden = true
      progressTitle.isHidden = true
      progressBar.isHidden = true
      progressReadout.isHidden = true
      headlineLabel.isHidden = false
    }
    headlineLabel.stringValue = headline
    headlineLabel.textColor = tone == .error ? .systemRed : .labelColor
    chevron.stringValue = interactive ? "\(hint) ›" : ""
    isInteractive = interactive
    toolTip = interactive ? (headline.isEmpty ? badge : headline) : nil
  }

  static func formatDownloadReadout(
    telemetry: AppUpdateDownloadProgress, fallbackSize: Int64
  ) -> String {
    let total = telemetry.totalBytes > 0 ? telemetry.totalBytes : fallbackSize
    let mb: (Int64) -> String = { String(format: "%.1f", Double($0) / 1_048_576.0) }
    var parts: [String] = []
    if total > 0 {
      parts.append("\(mb(telemetry.bytesWritten)) / \(mb(total)) MB")
    }
    if telemetry.bytesPerSecond > 0 {
      let rateMB = telemetry.bytesPerSecond / 1_048_576.0
      if rateMB >= 1.0 {
        parts.append(String(format: "%.1f MB/s", rateMB))
      } else {
        parts.append(String(format: "%.0f KB/s", telemetry.bytesPerSecond / 1024.0))
      }
    }
    return parts.joined(separator: " · ")
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let trackingArea { removeTrackingArea(trackingArea) }
    let area = NSTrackingArea(
      rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
      owner: self, userInfo: nil)
    addTrackingArea(area)
    trackingArea = area
  }

  override func mouseEntered(with event: NSEvent) {
    guard isInteractive else { return }
    hovered = true
    NSCursor.pointingHand.set()
  }

  override func mouseExited(with event: NSEvent) {
    hovered = false
    NSCursor.arrow.set()
  }

  override func mouseUp(with event: NSEvent) {
    guard isInteractive, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
    onClick()
  }

  override func draw(_ dirtyRect: NSRect) {
    super.draw(dirtyRect)
    guard hovered, isInteractive else { return }
    NSColor.labelColor.withAlphaComponent(0.06).setFill()
    NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
  }
}

/// 120fps `PaxPopover`-backed release changelog viewer displaying full version history.
@MainActor
final class AboutChangelogPopover {
  private let popover = PaxPopover(behavior: .transient)
  private var lastStore: AppUpdateStore?
  private var onPrimaryAction: (() -> Void)?

  var isShown: Bool { popover.isShown }

  func close() { popover.close() }

  func toggle(
    relativeTo anchor: NSView, store: AppUpdateStore, context: PresentationContext,
    onPrimaryAction: @escaping () -> Void
  ) {
    if popover.isShown {
      popover.close()
      return
    }
    lastStore = store
    self.onPrimaryAction = onPrimaryAction
    present(relativeTo: anchor, store: store, context: context)
  }

  private func present(
    relativeTo anchor: NSView, store: AppUpdateStore, context: PresentationContext
  ) {
    let history = store.mergedHistory()
    guard !history.isEmpty else {
      store.openAllReleasesPage()
      return
    }
    let isEnglish = context.language == .english
    let fingerprint = [
      "changelog", store.currentVersion, store.activeFeed()?.version ?? "",
      isEnglish ? "en" : "zh", "\(history.count)",
    ].joined(separator: "|")

    popover.prepare(
      fingerprint: fingerprint, width: 400, maxHeight: 440,
      insets: NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
    ) { [weak self] in
      self?.buildContent(store: store, history: history, context: context, isEnglish: isEnglish)
        ?? NSView()
    }
    if !popover.isShown {
      popover.show(
        relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY,
        appearance: anchor.effectiveAppearance)
    }
  }

  private func buildContent(
    store: AppUpdateStore, history: [ReleaseHistoryEntry], context: PresentationContext,
    isEnglish: Bool
  ) -> NSView {
    let root = NSStackView()
    root.orientation = .vertical
    root.alignment = .leading
    root.spacing = 10

    let titleLabel = PaxText.label(
      context.text("about.update.changelog_title"), font: PaxTheme.Typography.label(weight: .semibold))
    let headerRow = NSStackView(views: [titleLabel, NSView()])
    headerRow.orientation = .horizontal
    headerRow.alignment = .centerY
    headerRow.spacing = 8
    let pending = store.pendingUpgradeEntries()
    if pending.count > 1 {
      let multi = PaxText.label(
        context.text("about.update.multi_version_badge", ["count": "\(pending.count)"]),
        font: PaxTheme.Typography.caption(), secondary: true)
      multi.textColor = .controlAccentColor
      headerRow.addArrangedSubview(multi)
    }
    root.addArrangedSubview(headerRow)
    headerRow.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true

    for (index, entry) in history.enumerated() {
      if index > 0 {
        let sep = NSBox()
        sep.boxType = .separator
        root.addArrangedSubview(sep)
        sep.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
      }
      let section = buildReleaseSection(
        entry: entry, isInstalled: entry.version == store.currentVersion,
        context: context, isEnglish: isEnglish)
      root.addArrangedSubview(section)
      section.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
    }

    let footerSep = NSBox()
    footerSep.boxType = .separator
    root.addArrangedSubview(footerSep)
    footerSep.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true

    let githubBtn = PaxRouteButton(
      context.text("about.update.view_github"), style: .quiet, target: self,
      action: #selector(openGitHub))
    let footerRow = NSStackView(views: [githubBtn, NSView()])
    footerRow.orientation = .horizontal
    footerRow.alignment = .centerY
    footerRow.spacing = 8

    if case .available = store.state {
      let btn = PaxRouteButton(
        context.text("about.update.download_action"), target: self,
        action: #selector(triggerPrimaryAction))
      footerRow.addArrangedSubview(btn)
    } else if case .readyToInstall = store.state {
      let btn = PaxRouteButton(
        context.text("about.update.install_action"), target: self,
        action: #selector(triggerPrimaryAction))
      footerRow.addArrangedSubview(btn)
    }
    root.addArrangedSubview(footerRow)
    footerRow.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
    return root
  }

  private func buildReleaseSection(
    entry: ReleaseHistoryEntry, isInstalled: Bool, context: PresentationContext, isEnglish: Bool
  ) -> NSView {
    let notes = entry.localizedNotes(isEnglish: isEnglish)
    let stack = NSStackView()
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 6

    let badge = PaxToneBadge("v\(entry.version)", tone: .neutral)
    badge.compact = true

    var metaViews: [NSView] = [badge]
    if isInstalled {
      let currentBadge = PaxToneBadge(context.text("about.update.current_badge"), tone: .success)
      currentBadge.compact = true
      metaViews.append(currentBadge)
    }
    if !entry.date.isEmpty {
      metaViews.append(PaxText.label(entry.date, font: PaxTheme.Typography.caption(), secondary: true))
    }
    metaViews.append(NSView())
    let metaRow = NSStackView(views: metaViews)
    metaRow.orientation = .horizontal
    metaRow.alignment = .centerY
    metaRow.spacing = 6
    stack.addArrangedSubview(metaRow)
    metaRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

    if !notes.headline.isEmpty {
      let headline = PaxText.label(
        notes.headline, font: .systemFont(ofSize: 12.5, weight: .semibold), wrapping: true)
      headline.preferredMaxLayoutWidth = 368
      stack.addArrangedSubview(headline)
    }

    for item in notes.highlights {
      let dot = PaxText.label("•", font: PaxTheme.Typography.caption())
      dot.textColor = .controlAccentColor
      dot.setContentHuggingPriority(.required, for: .horizontal)

      let body = NSMutableAttributedString(
        string: item.title,
        attributes: [
          .font: NSFont.systemFont(ofSize: 12, weight: .medium),
          .foregroundColor: NSColor.labelColor,
        ])
      let sepStr = isEnglish ? ": " : "："
      body.append(
        NSAttributedString(
          string: sepStr + item.detail,
          attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .regular),
            .foregroundColor: NSColor.secondaryLabelColor,
          ]))
      let textField = NSTextField(wrappingLabelWithString: "")
      textField.attributedStringValue = body
      textField.preferredMaxLayoutWidth = 350

      let row = NSStackView(views: [dot, textField])
      row.orientation = .horizontal
      row.alignment = .firstBaseline
      row.spacing = 6
      stack.addArrangedSubview(row)
      row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }
    return stack
  }

  @objc private func openGitHub() {
    popover.close()
    lastStore?.openAllReleasesPage()
  }

  @objc private func triggerPrimaryAction() {
    popover.close()
    onPrimaryAction?()
  }
}
