import AppKit
import PaxCore
import PaxUI

/// Compact 7-day spark-bars and per-client hover popover rendered on Card 3 of v6 Summary.
@MainActor enum AILimitActivityVisual {
  static func sparkBars(
    days: [AILimitDay], observed: Date?, context: PresentationContext = .chinese
  ) -> NSView {
    let cutoff = observed ?? .distantFuture
    let recent = Array(days.filter { $0.at < cutoff }.suffix(7))
    guard !recent.isEmpty else {
      let empty = PaxText.label(
        context.text("session_limits.26fdd367e9"), font: PaxTheme.Typography.label(size: 10),
        secondary: true)
      empty.alignment = .right
      return empty
    }
    let maximum = max(1, recent.filter(\.available).map { Double($0.sessions) }.max() ?? 1)
    let padCount = max(0, 7 - recent.count)
    var columns: [NSView] = (0..<padCount).map { _ in
      AILimitSparkBarColumn(day: nil, maximum: maximum, isLatest: false)
    }
    for (idx, day) in recent.enumerated() {
      let col = AILimitSparkBarColumn(day: day, maximum: maximum, isLatest: idx == recent.count - 1)
      let reqs = AIUsageFormatting.count(day.requests)
      col.toolTip = "\(dayTitle(day.at)): \(day.sessions) 会话 · \(reqs) 请求"
      columns.append(col)
    }
    let bars = AIUsageLayout.stack(columns, vertical: false, equal: true)
    bars.spacing = 4
    bars.heightAnchor.constraint(equalToConstant: 34).isActive = true

    let endText =
      Calendar.current.isDateInToday(recent.last!.at)
      ? context.text("ai_period.today") : dayTitle(recent.last!.at)
    let dates: NSView
    if recent.count == 1 {
      let single = PaxText.label(
        endText, font: PaxTheme.Typography.label(size: 9.5), secondary: true)
      single.alignment = .right
      dates = AIUsageLayout.stack([NSView(), single], vertical: false)
    } else {
      let start = PaxText.label(
        dayTitle(recent.first!.at), font: PaxTheme.Typography.label(size: 9.5), secondary: true)
      let end = PaxText.label(endText, font: PaxTheme.Typography.label(size: 9.5), secondary: true)
      end.alignment = .right
      let row = AIUsageLayout.stack([start, NSView(), end], vertical: false)
      row.spacing = PaxTheme.Spacing.xs
      dates = row
    }

    let container = AIUsageLayout.stack([bars, dates])
    container.spacing = 3
    container.setAccessibilityLabel(context.text("session_limits.5b55bb417e"))
    return container
  }

  static func clientsPopover(
    _ summary: AILimitSummary, allRows: [AILimitListRow], context: PresentationContext = .chinese
  ) -> NSView {
    let heading = AIUsageLayout.heading(context.text("session_limits.v6.popover.title"))
    let subtitle = PaxText.label(
      context.text("session_limits.v6.popover.subtitle"),
      font: PaxTheme.Typography.label(size: 11), secondary: true)
    let headerRow = AIUsageLayout.stack([heading, NSView(), subtitle], vertical: false)
    headerRow.spacing = 8

    var items: [NSView] = [headerRow]
    if summary.clients.isEmpty {
      items.append(
        PaxText.label(
          context.text("session_limits.v6.popover.empty"), font: PaxTheme.Typography.caption(),
          secondary: true))
    } else {
      items.append(AIUsageLayout.separator())
      for client in summary.clients {
        let pcts = client.percents
        let icon = AIClientMark.icon(client.cli, size: 15)
        let name = PaxText.label(
          AIClientMark.shortName(client.cli),
          font: PaxTheme.Typography.label(size: 12.5, weight: .semibold))
        name.setContentCompressionResistancePriority(.required, for: .horizontal)
        let meta = PaxText.label(
          context.text(
            "session_limits.v6.popover.row_meta",
            [
              "count": String(client.sessions),
              "cost": AILimitStyle.money(client.input.official, precision: 2),
            ]),
          font: PaxTheme.Typography.time, secondary: true)
        meta.alignment = .right
        meta.setContentCompressionResistancePriority(.required, for: .horizontal)
        let top = AIUsageLayout.stack([icon, name, NSView(), meta], vertical: false)
        top.spacing = 6

        let bar = PaxShareBar(
          segments: (0..<3).map {
            .init(
              AILimitStyle.bandNames(context: context)[$0],
              value: client.cacheBands[$0].money.official)
          },
          colors: AILimitStyle.bandColors, striped: [])
        bar.heightAnchor.constraint(equalToConstant: 6).isActive = true

        let shares = PaxSeriesLegend()
        shares.items = (0..<3).map { idx in
          .init(
            "\(AILimitStyle.bandShortNames(context: context)[idx]) \(pcts[idx])%",
            color: pcts[idx] > 0 ? AILimitStyle.bandColors[idx] : PaxTheme.Color.cardBorder)
        }

        let row = AIUsageLayout.stack([top, bar, shares])
        row.spacing = 4
        items.append(row)
      }
    }
    let _ = allRows
    let column = AIUsageLayout.stack(items)
    column.spacing = 10
    column.widthAnchor.constraint(equalToConstant: 368).isActive = true
    column.setAccessibilityIdentifier("ai-session-clients-popover")
    return column
  }

  private static func dayTitle(_ date: Date) -> String {
    AIUsageFormatting.monthDay(date).replacingOccurrences(of: "-", with: "/")
  }
}

@MainActor private final class AILimitSparkBarColumn: NSView {
  private let day: AILimitDay?
  private let maximum: Double
  private let isLatest: Bool
  override var isFlipped: Bool { true }

  init(day: AILimitDay?, maximum: Double, isLatest: Bool) {
    self.day = day
    self.maximum = maximum
    self.isLatest = isLatest
    super.init(frame: .zero)
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  override func draw(_ dirtyRect: NSRect) {
    guard bounds.intersects(visibleRect) else { return }
    let width = min(8.5, max(4, bounds.width - 2))
    guard let day, day.available else {
      PaxTheme.Color.cardBorder.withAlphaComponent(0.65).setFill()
      NSBezierPath(
        roundedRect: .init(
          x: (bounds.width - width) / 2, y: bounds.height - 3, width: width, height: 3),
        xRadius: 1.5, yRadius: 1.5
      ).fill()
      return
    }
    let ratio = Double(day.sessions) / maximum
    let height = max(day.sessions > 0 ? 5 : 3, CGFloat(ratio) * bounds.height)
    let color: NSColor =
      isLatest
      ? PaxTheme.Color.accent
      : PaxTheme.Color.accent.withAlphaComponent(day.sessions > 0 ? 0.24 : 0.10)
    color.setFill()
    NSBezierPath(
      roundedRect: .init(
        x: (bounds.width - width) / 2, y: bounds.height - height, width: width, height: height),
      xRadius: 3, yRadius: 3
    ).fill()
  }
  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    needsDisplay = true
  }
}
