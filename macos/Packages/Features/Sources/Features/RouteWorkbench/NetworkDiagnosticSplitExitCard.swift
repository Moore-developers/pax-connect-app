import AppKit
import PaxCore
import PaxUI

extension NetworkDiagnosticView {
  /// Expectation-aware three-way exit comparison: overseas browser, domestic browser, Mac terminal.
  func splitExitCard() -> NSView {
    let report = store.currentEnvironment?.report
    let verdict = E.splitExitVerdict(
      report, fallbackProxyMode: fallbackProxyMode, context: context)
    let title = cardHeading("diagnostic.split.title", symbol: "arrow.triangle.branch")
    let modeBadge = PaxToneBadge(verdict.modeLabel, tone: .neutral)
    modeBadge.setContentHuggingPriority(.required, for: .horizontal)
    let verdictBadge = PaxToneBadge(verdict.badge, tone: toneBadge(verdict.tone))
    verdictBadge.setContentHuggingPriority(.required, for: .horizontal)
    let header = horizontal([title, modeBadge, NSView(), verdictBadge], spacing: PaxTheme.Spacing.tight)

    let cols = verdict.columns.map { splitExitColumnView($0) }
    let grid = NSStackView(views: cols)
    grid.orientation = .horizontal
    grid.distribution = .fillEqually
    grid.alignment = .top
    grid.spacing = PaxTheme.Spacing.tight

    var rows: [NSView] = [header, grid]
    if !verdict.notice.isEmpty {
      let notice = text(verdict.notice, secondary: false)
      notice.font = PaxTheme.Typography.caption()
      notice.textColor = assessmentColor(verdict.tone)
      rows.append(notice)
    }
    let result = card(vertical(rows, spacing: PaxTheme.Spacing.medium))
    result.setAccessibilityIdentifier("diagnostic-split-exit-card")
    return result
  }

  private func splitExitColumnView(_ col: E.SplitExitColumn) -> NSView {
    let titleLabel = text(col.title, secondary: true)
    titleLabel.maximumNumberOfLines = 1
    titleLabel.lineBreakMode = .byTruncatingTail
    let dot = NSView()
    dot.wantsLayer = true
    dot.layer?.cornerRadius = 3
    dot.layer?.backgroundColor = splitDotColor(col.tone).cgColor
    NSLayoutConstraint.activate([
      dot.widthAnchor.constraint(equalToConstant: 6),
      dot.heightAnchor.constraint(equalToConstant: 6),
    ])
    let topRow = horizontal([titleLabel, NSView(), dot], spacing: PaxTheme.Spacing.xs)

    let ipField = text(col.ip)
    ipField.font = PaxTheme.Typography.metric(size: 15, weight: .semibold)
    ipField.isSelectable = true
    ipField.maximumNumberOfLines = 1
    ipField.lineBreakMode = .byTruncatingTail
    ipField.toolTip = col.ip

    let locText = col.location.isEmpty ? "—" : col.location
    let locField = text(locText)
    locField.font = PaxTheme.Typography.caption()
    locField.maximumNumberOfLines = 1
    locField.lineBreakMode = .byTruncatingTail
    locField.toolTip = locText

    let noteField = text(col.note, secondary: true)
    noteField.maximumNumberOfLines = 2
    noteField.lineBreakMode = .byTruncatingTail
    noteField.toolTip = col.note

    let content = vertical([topRow, ipField, locField, noteField], spacing: PaxTheme.Spacing.xs)
    let inset = PaxTheme.Spacing.medium
    let box = PaxCard(
      insets: NSEdgeInsets(top: inset, left: inset, bottom: inset, right: inset), style: .inset)
    box.contentView = content
    box.heightAnchor.constraint(equalTo: content.heightAnchor, constant: inset * 2).isActive = true
    box.setAccessibilityIdentifier("diagnostic-split-col-" + col.kind)
    return box
  }

  func toneBadge(_ tone: E.Tone) -> PaxToneBadge.Tone {
    switch tone {
    case .matching: .success
    case .difference: .warning
    case .failure: .error
    case .information, .pending: .neutral
    }
  }

  private func splitDotColor(_ tone: E.Tone) -> NSColor {
    switch tone {
    case .matching: PaxTheme.Color.healthy
    case .difference: PaxTheme.Color.amberLabel
    case .failure: PaxTheme.Color.error
    case .information, .pending: PaxTheme.Color.textSecondary
    }
  }
}
