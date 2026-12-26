import AppKit
import PaxCore
import PaxUI

extension MenuBarUpdatePopoverView {
  /// Incrementally updates the persistent view. Rebuilds release notes only when the target
  /// version or language changes; download ticks mutate `PaxShareBar` & labels in place.
  @discardableResult
  func apply(store: AppUpdateStore, context: PresentationContext) -> Bool {
    boundStore = store
    currentContext = context
    let isEnglish = context.language == .english
    let feed = store.activeFeed()
    let targetVer = feed?.version ?? store.currentVersion
    let pending = store.pendingUpgradeEntries()

    titleLabel.stringValue = "Pax Connect \(targetVer)"
    notesLinkBtn.attributedTitle = NSAttributedString(
      string: context.text("about.update.prompt_full_notes"),
      attributes: [
        .font: PaxTheme.Typography.label(size: 11.5, weight: .medium),
        .foregroundColor: UpdateLightPalette.accentBlue,
      ])

    var metaParts: [String] = ["\(store.currentVersion) → \(targetVer)"]
    if let bytes = feed?.size, bytes > 0 {
      metaParts.append(String(format: "%.1f MB", Double(bytes) / 1_048_576.0))
    }
    if let dateStr = feed?.publishedAt.prefix(10), !dateStr.isEmpty {
      metaParts.append(Self.formatShortDate(String(dateStr), isEnglish: isEnglish))
    }
    subtitleLabel.stringValue = metaParts.joined(separator: " · ")

    let notesKey =
      "\(targetVer)|\(store.currentVersion)|\(pending.count)|\(isEnglish ? "en" : "zh")"
    var layoutChanged = false
    if notesKey != renderedNotesKey {
      renderedNotesKey = notesKey
      rebuildNotes(
        store: store, feed: feed, pending: pending, context: context, isEnglish: isEnglish)
      layoutChanged = true
    }

    let prevNoticeHidden = noticeBox.isHidden
    let prevProgressHidden = progressContainer.isHidden
    let prevPrimaryHidden = primaryBtn.isHidden

    updateStatusAndFooter(store: store, feed: feed, context: context)

    if prevNoticeHidden != noticeBox.isHidden
      || prevProgressHidden != progressContainer.isHidden
      || prevPrimaryHidden != primaryBtn.isHidden
    {
      layoutChanged = true
    }
    return layoutChanged
  }

  private func updateStatusAndFooter(
    store: AppUpdateStore, feed: AppUpdateFeed?, context: PresentationContext
  ) {
    let preview = feed.flatMap { store.engineUpgradePreview(for: $0) }
    cancelDownloadBtn.toolTip = context.text("about.update.prompt_cancel_download")

    switch store.state {
    case .downloading(let activeFeed, let progress, let telemetry):
      noticeBox.isHidden = true
      progressContainer.isHidden = false
      footerSep.isHidden = true
      cancelDownloadBtn.isHidden = false

      let pct = Int((progress * 100).rounded())
      let titlePrefix = context.text(
        "about.update.prompt_downloading_title", ["version": activeFeed.version])
      let attr = NSMutableAttributedString(
        string: "\(titlePrefix) · ",
        attributes: [
          .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
          .foregroundColor: UpdateLightPalette.inkPrimary,
        ])
      attr.append(
        NSAttributedString(
          string: "\(pct)%",
          attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: UpdateLightPalette.accentBlue,
          ]))
      progressLeadingLabel.attributedStringValue = attr
      progressTrailingLabel.stringValue = AboutUpdateHeadlineRow.formatDownloadReadout(
        telemetry: telemetry, fallbackSize: activeFeed.size)
      progressBar.update(
        segments: [PaxChartSegment("download", value: max(0.015, progress))],
        colors: [UpdateLightPalette.accentBlue],
        total: 1.0)

      secondaryBtn.title = context.text("about.update.prompt_hide_background")
      primaryBtn.isHidden = true

    case .verifying(let activeFeed):
      noticeBox.isHidden = true
      progressContainer.isHidden = false
      footerSep.isHidden = true
      cancelDownloadBtn.isHidden = true

      progressLeadingLabel.attributedStringValue = NSAttributedString(
        string: context.text("about.update.verifying"),
        attributes: [
          .font: NSFont.systemFont(ofSize: 12, weight: .medium),
          .foregroundColor: UpdateLightPalette.inkPrimary,
        ])
      progressTrailingLabel.stringValue = "v\(activeFeed.version)"
      progressBar.update(
        segments: [PaxChartSegment("verify", value: 1.0)],
        colors: [UpdateLightPalette.installGreen],
        total: 1.0)

      secondaryBtn.title = context.text("about.update.prompt_hide_background")
      primaryBtn.isHidden = true

    case .readyToInstall:
      progressContainer.isHidden = true
      footerSep.isHidden = false
      noticeBox.isHidden = false
      noticeBox.configure(
        tone: .healthy,
        symbol: "checkmark.circle.fill",
        text: context.text("about.update.prompt_verified_hint"))

      secondaryBtn.title = context.text("about.update.prompt_later_restart")
      primaryBtn.isHidden = false
      primaryBtn.isEnabled = true
      primaryBtn.tone = .primaryGreen
      primaryBtn.title = context.text("about.update.install_action")

    case .installing:
      progressContainer.isHidden = true
      footerSep.isHidden = false
      noticeBox.isHidden = false
      noticeBox.configure(
        tone: .accent,
        symbol: "arrow.triangle.2.circlepath",
        text: context.text("about.update.installing"))

      secondaryBtn.title = context.text("about.update.prompt_later_restart")
      primaryBtn.isHidden = false
      primaryBtn.isEnabled = false
      primaryBtn.tone = .primaryGreen
      primaryBtn.title = context.text("about.update.install_action")

    case .failed(let key, _):
      progressContainer.isHidden = true
      footerSep.isHidden = false
      noticeBox.isHidden = false
      noticeBox.configure(
        tone: .error,
        symbol: "exclamationmark.triangle.fill",
        text: context.text(key))

      secondaryBtn.title = context.text("about.update.prompt_later") + " ▾"
      primaryBtn.isHidden = false
      primaryBtn.isEnabled = true
      primaryBtn.tone = .primaryBlue
      primaryBtn.title = context.text("about.update.prompt_retry")

    default:
      progressContainer.isHidden = true
      footerSep.isHidden = false
      if let preview {
        noticeBox.isHidden = false
        switch preview {
        case .upToDate:
          noticeBox.configure(
            tone: .healthy, symbol: nil,
            text: context.text("about.update.prompt_preflight_hot"))
        case .compatibleUpdate:
          noticeBox.configure(
            tone: .accent, symbol: nil,
            text: context.text("about.update.prompt_preflight_compat"))
        case .requiredUpgrade:
          noticeBox.configure(
            tone: .warning, symbol: nil,
            text: context.text("about.update.prompt_preflight_required"))
        }
      } else {
        noticeBox.isHidden = true
      }

      secondaryBtn.title = context.text("about.update.prompt_later") + " ▾"
      primaryBtn.isHidden = false
      primaryBtn.isEnabled = true
      primaryBtn.tone = .primaryBlue
      primaryBtn.title = context.text("about.update.prompt_update_now")
    }
  }

  private static func formatShortDate(_ isoDate: String, isEnglish: Bool) -> String {
    let parts = isoDate.split(separator: "-")
    guard parts.count == 3, let month = Int(parts[1]), let day = Int(parts[2]) else {
      return isoDate
    }
    if isEnglish {
      let months = [
        "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
      ]
      let m = (1...12).contains(month) ? months[month - 1] : "\(month)"
      return "\(m) \(day)"
    }
    return "\(month)月\(day)日"
  }
}
