import AppKit
import PaxCore
import PaxUI

/// Disk usage visualization with independent per-item cleanup controls (never forces bulk cache wipe).
@MainActor
final class AboutStorageCardView: NSView {
  var onCleanIconCache: (() -> Void)?
  var onCleanLangCache: (() -> Void)?
  var onCleanURLCache: (() -> Void)?
  var onClearLogs: (() -> Void)?
  var onRevealData: (() -> Void)?

  private let titleLabel = PaxText.label("", font: PaxTheme.Typography.label(size: 13, weight: .semibold))
  private let totalLabel = PaxText.label("—", font: PaxTheme.Typography.metric(size: 20, weight: .light))
  private let feedbackBadge = PaxToneBadge("", tone: .success)

  private let shareBar = PaxShareBar(
    segments: [.init("Disk", value: 1)], colors: [PaxTheme.Color.accent])

  private let netTitle = PaxText.label("", font: PaxTheme.Typography.label(size: 12, weight: .medium))
  private let netDetail = PaxText.label("", font: PaxTheme.Typography.caption(), secondary: true)
  private let netBytes = PaxText.label("—", font: PaxTheme.Typography.time)
  private lazy var clearLogsButton = PaxRouteButton(
    "", style: .quiet, target: self, action: #selector(handleClearLogs))

  private let trafficTitle = PaxText.label("", font: PaxTheme.Typography.label(size: 12, weight: .medium))
  private let trafficDetail = PaxText.label("", font: PaxTheme.Typography.caption(), secondary: true)
  private let trafficBytes = PaxText.label("—", font: PaxTheme.Typography.time)

  private let aiTitle = PaxText.label("", font: PaxTheme.Typography.label(size: 12, weight: .medium))
  private let aiDetail = PaxText.label("", font: PaxTheme.Typography.caption(), secondary: true)
  private let aiBytes = PaxText.label("—", font: PaxTheme.Typography.time)

  private let iconTitle = PaxText.label("", font: PaxTheme.Typography.label(size: 12, weight: .medium))
  private let iconDetail = PaxText.label("", font: PaxTheme.Typography.caption(), secondary: true)
  private let iconBytes = PaxText.label("—", font: PaxTheme.Typography.time)
  private lazy var cleanIconButton = PaxRouteButton(
    "", style: .quiet, target: self, action: #selector(handleCleanIcon))

  private let langTitle = PaxText.label("", font: PaxTheme.Typography.label(size: 12, weight: .medium))
  private let langDetail = PaxText.label("", font: PaxTheme.Typography.caption(), secondary: true)
  private let langBytes = PaxText.label("—", font: PaxTheme.Typography.time)
  private lazy var cleanLangButton = PaxRouteButton(
    "", style: .quiet, target: self, action: #selector(handleCleanLang))

  private let urlTitle = PaxText.label("", font: PaxTheme.Typography.label(size: 12, weight: .medium))
  private let urlDetail = PaxText.label("", font: PaxTheme.Typography.caption(), secondary: true)
  private let urlBytes = PaxText.label("—", font: PaxTheme.Typography.time)
  private lazy var cleanURLButton = PaxRouteButton(
    "", style: .quiet, target: self, action: #selector(handleCleanURL))

  private lazy var revealButton = PaxRouteButton(
    "", symbol: "folder", style: .quiet, target: self, action: #selector(handleReveal))

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    feedbackBadge.compact = true
    feedbackBadge.isHidden = true

    shareBar.translatesAutoresizingMaskIntoConstraints = false
    shareBar.heightAnchor.constraint(equalToConstant: PaxTheme.Chart.trafficShareBar).isActive = true

    let icon = NSImageView()
    if let img = NSImage(systemSymbolName: "internaldrive", accessibilityDescription: nil) {
      let cfg = NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
      icon.image = img.withSymbolConfiguration(cfg)
      icon.contentTintColor = PaxTheme.Color.accent
    }
    let header = NSStackView(views: [icon, titleLabel, feedbackBadge, NSView(), totalLabel])
    header.orientation = .horizontal
    header.alignment = .centerY
    header.spacing = 8

    clearLogsButton.setAccessibilityIdentifier("about-clear-logs")
    cleanIconButton.setAccessibilityIdentifier("about-clean-icon-cache")
    cleanLangButton.setAccessibilityIdentifier("about-clean-lang-cache")
    cleanURLButton.setAccessibilityIdentifier("about-clean-url-cache")
    revealButton.setAccessibilityIdentifier("about-reveal-data")

    let netRow = makeRow(
      color: PaxTheme.Color.accent, title: netTitle, detail: netDetail, bytes: netBytes,
      action: clearLogsButton)
    let trafficRow = makeRow(
      color: PaxTheme.Color.accent.withAlphaComponent(0.55), title: trafficTitle,
      detail: trafficDetail, bytes: trafficBytes, action: nil)
    let aiRow = makeRow(
      color: PaxTheme.DashboardColor.green, title: aiTitle, detail: aiDetail, bytes: aiBytes,
      action: nil)
    let sep1 = NSBox()
    sep1.boxType = .separator
    let iconRow = makeRow(
      color: PaxTheme.DashboardColor.amber, title: iconTitle, detail: iconDetail, bytes: iconBytes,
      action: cleanIconButton)
    let langRow = makeRow(
      color: PaxTheme.DashboardColor.amber, title: langTitle, detail: langDetail, bytes: langBytes,
      action: cleanLangButton)
    let urlRow = makeRow(
      color: PaxTheme.DashboardColor.amber, title: urlTitle, detail: urlDetail, bytes: urlBytes,
      action: cleanURLButton)
    let sep2 = NSBox()
    sep2.boxType = .separator
    let footer = NSStackView(views: [NSView(), revealButton])
    footer.orientation = .horizontal
    footer.alignment = .centerY

    let allRows: [NSView] = [
      header, shareBar, netRow, trafficRow, aiRow, sep1, iconRow, langRow, urlRow, sep2, footer,
    ]
    let body = NSStackView(views: allRows)
    body.orientation = .vertical
    body.alignment = .leading
    body.spacing = 10
    body.setCustomSpacing(12, after: header)
    body.setCustomSpacing(14, after: shareBar)
    body.setCustomSpacing(12, after: aiRow)
    body.setCustomSpacing(12, after: sep1)
    body.setCustomSpacing(12, after: urlRow)
    body.setCustomSpacing(10, after: sep2)
    for v in allRows { v.widthAnchor.constraint(equalTo: body.widthAnchor).isActive = true }

    let card = PaxCard(insets: NSEdgeInsets(top: 16, left: 18, bottom: 14, right: 18))
    card.contentView = body
    card.translatesAutoresizingMaskIntoConstraints = false
    addSubview(card)
    NSLayoutConstraint.activate([
      card.leadingAnchor.constraint(equalTo: leadingAnchor),
      card.trailingAnchor.constraint(equalTo: trailingAnchor),
      card.topAnchor.constraint(equalTo: topAnchor),
      card.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  func apply(
    storage: SQLiteStorageUsage?,
    iconCacheBytes: UInt64,
    langCacheBytes: UInt64,
    urlCacheBytes: UInt64,
    cleaningKind: AboutStore.CleanupKind?,
    lastFreedBytes: UInt64?,
    lastCleanupKind: AboutStore.CleanupKind?,
    canClearLogs: Bool,
    context: PresentationContext
  ) {
    titleLabel.stringValue = context.text("about.disk.title")
    netTitle.stringValue = context.text("about.disk.logs_title")
    trafficTitle.stringValue = context.text("about.disk.traffic_title")
    aiTitle.stringValue = context.text("settings.logs.storage_ai")
    iconTitle.stringValue = context.text("about.disk.icon_cache")
    iconDetail.stringValue = context.text("about.disk.icon_cache_detail")
    langTitle.stringValue = context.text("about.disk.lang_cache")
    langDetail.stringValue = context.text("about.disk.lang_cache_detail")
    urlTitle.stringValue = context.text("about.disk.url_cache")
    urlDetail.stringValue = context.text("about.disk.url_cache_detail")

    let logsTotal = storage?.logsBytes ?? 0
    let trafficTotal = (storage?.trafficBytes ?? 0) &+ (storage?.journalBytes ?? 0)
    let netTotal = logsTotal &+ trafficTotal
    let aiTotal = (storage?.aiUsageBytes ?? 0) &+ (storage?.profileEventsBytes ?? 0)
    let cacheTotal = iconCacheBytes &+ langCacheBytes &+ urlCacheBytes
    let grandTotal = netTotal &+ aiTotal &+ cacheTotal

    totalLabel.stringValue =
      storage == nil && cacheTotal == 0 ? "—" : TrafficFormatting.bytes(grandTotal)
    netBytes.stringValue = storage == nil ? "—" : TrafficFormatting.bytes(logsTotal)
    trafficBytes.stringValue = storage == nil ? "—" : TrafficFormatting.bytes(trafficTotal)
    aiBytes.stringValue = storage == nil ? "—" : TrafficFormatting.bytes(aiTotal)
    iconBytes.stringValue = TrafficFormatting.bytes(iconCacheBytes)
    langBytes.stringValue = TrafficFormatting.bytes(langCacheBytes)
    urlBytes.stringValue = TrafficFormatting.bytes(urlCacheBytes)

    if let s = storage {
      netDetail.stringValue = context.text("about.disk.logs_detail")
      trafficDetail.stringValue = context.text(
        "about.disk.traffic_detail",
        [
          "traffic": TrafficFormatting.bytes(s.trafficBytes),
          "journal": TrafficFormatting.bytes(s.journalBytes),
        ])
      aiDetail.stringValue = context.text(
        "about.disk.ai_detail",
        [
          "usage": TrafficFormatting.bytes(s.aiUsageBytes),
          "profile": TrafficFormatting.bytes(s.profileEventsBytes),
        ])
    } else {
      netDetail.stringValue = context.text("about.disconnected")
      trafficDetail.stringValue = context.text("about.disconnected")
      aiDetail.stringValue = context.text("about.disconnected")
    }

    shareBar.update(
      segments: [
        .init(context.text("settings.logs.storage_network"), value: Double(netTotal)),
        .init(aiTitle.stringValue, value: Double(aiTotal)),
        .init(context.text("about.disk.temp_cache"), value: Double(cacheTotal)),
      ],
      colors: [
        PaxTheme.Color.accent,
        PaxTheme.DashboardColor.green,
        PaxTheme.DashboardColor.amber,
      ])

    let cleanText = context.text("about.disk.clean_one")
    let cleaningText = context.text("about.disk.cleaning")
    clearLogsButton.title =
      cleaningKind == .historyLogs ? cleaningText : context.text("about.disk.clear_logs_short")
    clearLogsButton.isEnabled = canClearLogs && cleaningKind == nil && logsTotal > 0

    cleanIconButton.title = cleaningKind == .iconCache ? cleaningText : cleanText
    cleanIconButton.isEnabled = cleaningKind == nil && iconCacheBytes > 0

    cleanLangButton.title = cleaningKind == .langCache ? cleaningText : cleanText
    cleanLangButton.isEnabled = cleaningKind == nil && langCacheBytes > 0

    cleanURLButton.title = cleaningKind == .urlCache ? cleaningText : cleanText
    cleanURLButton.isEnabled = cleaningKind == nil && urlCacheBytes > 0

    revealButton.title = context.text("about.disk.reveal_dir")

    if let freed = lastFreedBytes, lastCleanupKind != nil {
      feedbackBadge.text = context.text(
        "about.disk.freed", ["size": TrafficFormatting.bytes(freed)])
      feedbackBadge.tone = .success
      feedbackBadge.isHidden = false
    } else {
      feedbackBadge.isHidden = true
    }
  }

  private func makeRow(
    color: NSColor, title: NSTextField, detail: NSTextField, bytes: NSTextField,
    action: PaxRouteButton?
  ) -> NSView {
    let dot = PaxLegendDot(color: color)
    bytes.alignment = .right
    bytes.setContentCompressionResistancePriority(.required, for: .horizontal)
    detail.lineBreakMode = .byTruncatingTail
    let textCol = NSStackView(views: [title, detail])
    textCol.orientation = .vertical
    textCol.alignment = .leading
    textCol.spacing = 3

    let actionSlot = NSView()
    actionSlot.translatesAutoresizingMaskIntoConstraints = false
    actionSlot.widthAnchor.constraint(greaterThanOrEqualToConstant: 64).isActive = true
    if let action {
      action.setContentCompressionResistancePriority(.required, for: .horizontal)
      action.translatesAutoresizingMaskIntoConstraints = false
      actionSlot.addSubview(action)
      NSLayoutConstraint.activate([
        action.trailingAnchor.constraint(equalTo: actionSlot.trailingAnchor),
        action.leadingAnchor.constraint(greaterThanOrEqualTo: actionSlot.leadingAnchor),
        action.topAnchor.constraint(equalTo: actionSlot.topAnchor),
        action.bottomAnchor.constraint(equalTo: actionSlot.bottomAnchor),
      ])
    }

    let row = NSStackView(views: [dot, textCol, NSView(), bytes, actionSlot])
    row.orientation = .horizontal
    row.alignment = .centerY
    row.spacing = 12
    row.edgeInsets = NSEdgeInsets(top: 3, left: 0, bottom: 3, right: 0)
    return row
  }

  @objc private func handleCleanIcon() { onCleanIconCache?() }
  @objc private func handleCleanLang() { onCleanLangCache?() }
  @objc private func handleCleanURL() { onCleanURLCache?() }
  @objc private func handleClearLogs() { onClearLogs?() }
  @objc private func handleReveal() { onRevealData?() }
}
