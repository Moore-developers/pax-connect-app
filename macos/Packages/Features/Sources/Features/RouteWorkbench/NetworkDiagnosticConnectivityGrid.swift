import AppKit
import PaxCore
import PaxUI

extension NetworkDiagnosticView {
  /// 6-target steady-state latency grid with smooth area sparklines.
  func connectivityGridCard(forSingleRoute: Bool) -> NSView? {
    let env = store.currentEnvironment
    let staleMismatch = !forSingleRoute && store.stale && env?.report != nil && env?.stale != true
    let model = NetworkDiagnosticConnectivityPresentation.model(
      routeReport: report,
      environmentReport: forSingleRoute ? nil : env?.report,
      includeDomesticReference: !forSingleRoute,
      routeReportStale: staleMismatch,
      context: context)
    guard !model.items.isEmpty else { return nil }

    let titleKey = forSingleRoute ? "diagnostic.conn.title_route" : "diagnostic.conn.title_env"
    let heading = cardHeading(titleKey, symbol: "waveform.path.ecg")

    let summaryText: String
    if let ms = model.overallMedianMS {
      summaryText = context.text(
        "diagnostic.conn.summary_median",
        ["ok": String(model.reachableCount), "total": String(model.totalCount), "ms": String(ms)])
    } else {
      summaryText = context.text(
        "diagnostic.conn.summary",
        ["ok": String(model.reachableCount), "total": String(model.totalCount)])
    }
    let summaryLabel = text(summaryText, secondary: true)
    summaryLabel.font = PaxTheme.Typography.time
    summaryLabel.setContentHuggingPriority(.required, for: .horizontal)

    let header = horizontal([heading, NSView(), summaryLabel], spacing: PaxTheme.Spacing.tight)

    let cards = model.items.map { connectivityItemCard($0) }
    var rows: [NSView] = [header]
    let chunkSize = 3
    for start in stride(from: 0, to: cards.count, by: chunkSize) {
      var slice = Array(cards[start..<min(start + chunkSize, cards.count)])
      while slice.count < chunkSize { slice.append(NSView()) }
      let row = NSStackView(views: slice)
      row.orientation = .horizontal
      row.distribution = .fillEqually
      row.alignment = .top
      row.spacing = PaxTheme.Spacing.tight
      rows.append(row)
    }

    let legend = text(context.text("diagnostic.conn.legend"), secondary: true)
    rows.append(legend)

    let result = card(vertical(rows, spacing: PaxTheme.Spacing.medium))
    result.setAccessibilityIdentifier("diagnostic-connectivity-grid")
    return result
  }

  private func connectivityItemCard(_ item: ConnectivityCardItem) -> NSView {
    let dot = NSView()
    dot.wantsLayer = true
    dot.layer?.cornerRadius = 3
    let dotColor: NSColor =
      !item.reachable
      ? PaxTheme.Color.error
      : (item.medianMS >= 800 ? PaxTheme.Color.amberLabel : PaxTheme.Color.healthy)
    dot.layer?.backgroundColor = dotColor.cgColor
    NSLayoutConstraint.activate([
      dot.widthAnchor.constraint(equalToConstant: 6),
      dot.heightAnchor.constraint(equalToConstant: 6),
    ])

    let nameField = text(item.name)
    nameField.font = PaxTheme.Typography.label(size: 12, weight: .medium)
    nameField.maximumNumberOfLines = 1
    nameField.lineBreakMode = .byTruncatingTail
    nameField.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

    var leftHeader: [NSView] = [dot, nameField]
    if !item.edgeLabel.isEmpty {
      let edge = PaxToneBadge(item.edgeLabel, tone: .neutral)
      edge.compact = true
      edge.toolTip = item.edgeTooltip
      edge.setContentHuggingPriority(.required, for: .horizontal)
      leftHeader.append(edge)
    }

    let primaryLabel = text(item.reachable ? "\(item.medianMS) ms" : item.errorText)
    primaryLabel.font = PaxTheme.Typography.metric(size: 12.5, weight: .semibold)
    primaryLabel.textColor = item.reachable ? PaxTheme.Color.text : PaxTheme.Color.error
    primaryLabel.alignment = .right
    primaryLabel.setContentHuggingPriority(.required, for: .horizontal)
    primaryLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

    let topRow = horizontal(leftHeader + [NSView(), primaryLabel], spacing: 6)
    topRow.heightAnchor.constraint(greaterThanOrEqualToConstant: 20).isActive = true

    let sparkline = PaxStabilityBars(
      samples: item.samples,
      medianMS: item.medianMS,
      reachable: item.reachable,
      firstTipPrefix: context.text("diagnostic.conn.tip_first"),
      reuseTipPrefix: context.text("diagnostic.conn.tip_reuse"),
      failedTipText: context.text("diagnostic.conn.tip_failed"))
    sparkline.heightAnchor.constraint(equalToConstant: 28).isActive = true

    let footerRow: NSView
    if !item.reachable {
      let failLabel = text(context.text("diagnostic.conn.tip_failed"), secondary: true)
      failLabel.font = PaxTheme.Typography.metric(size: 10.5, weight: .regular)
      footerRow = horizontal([failLabel, NSView()], spacing: 4)
    } else if item.samples.count <= 1 {
      let sampling = store.busy || store.currentEnvironment?.busy == true
      let singleLabel = text(
        context.text(sampling ? "diagnostic.conn.sub_sampling" : "diagnostic.conn.sub_single"),
        secondary: true)
      singleLabel.font = PaxTheme.Typography.metric(size: 10.5, weight: .regular)
      footerRow = horizontal([singleLabel, NSView()], spacing: 4)
    } else {
      let firstLabel = text(
        context.text("diagnostic.conn.meta_first", ["first": String(item.firstMS)]),
        secondary: true)
      firstLabel.font = PaxTheme.Typography.metric(size: 10.5, weight: .regular)
      firstLabel.setContentHuggingPriority(.required, for: .horizontal)
      let jitterLabel = text(
        context.text("diagnostic.conn.meta_jitter", ["jitter": String(item.jitterMS)]),
        secondary: true)
      jitterLabel.font = PaxTheme.Typography.metric(size: 10.5, weight: .regular)
      jitterLabel.alignment = .right
      jitterLabel.setContentHuggingPriority(.required, for: .horizontal)
      footerRow = horizontal([firstLabel, NSView(), jitterLabel], spacing: 4)
    }

    let stack = vertical([topRow, sparkline, footerRow], spacing: 6)
    let box = PaxCard(
      insets: NSEdgeInsets(top: 10, left: 10, bottom: 9, right: 10), style: .inset)
    box.contentView = stack
    box.heightAnchor.constraint(equalTo: stack.heightAnchor, constant: 19).isActive = true
    return box
  }
}
