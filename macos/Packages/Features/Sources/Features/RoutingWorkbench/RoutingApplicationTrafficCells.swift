import AppKit
import PaxCore
import PaxUI

@MainActor func applicationExitCell(
  _ row: PaxCore.TrafficRow, context: PresentationContext, badges: Bool = false
)
  -> NSView
{
  let summary = TrafficExitSummary.summarize(row, context: context)
  return applicationExitCell(summary, context: context, badges: badges)
}

@MainActor func applicationExitCell(
  _ row: RoutingWorkbenchStore.TrafficRow, context: PresentationContext, badges: Bool = false
) -> NSView {
  let names = row.route.split(separator: "\n").map(String.init)
  let summary = TrafficExitSummary.summarize(names: names, context: context)
  return applicationExitCell(summary, context: context, badges: badges)
}

@MainActor private func applicationExitCell(
  _ summary: TrafficExitSummary, context: PresentationContext, badges: Bool
) -> NSView {
  var lines: [NSView] = []
  let font = PaxTheme.Typography.label(size: PaxTheme.Dashboard.bodyFont)
  let dotIndent: CGFloat = badges ? (PaxTheme.Chart.proportionDot + 6) : 0
  if let primary = summary.primary {
    let line = NSStackView()
    line.orientation = .horizontal
    line.alignment = .centerY
    line.spacing = badges ? 6 : 0
    if badges {
      let dot = PaxLegendDot(color: exitDirectionColor(primary.direction))
      dot.setContentHuggingPriority(.required, for: .horizontal)
      dot.setContentCompressionResistancePriority(.required, for: .horizontal)
      line.addArrangedSubview(dot)

      let label = PaxText.label(primary.name, font: font)
      label.lineBreakMode = .byTruncatingTail
      label.setContentCompressionResistancePriority(
        primary.direction == "direct" ? .required : .defaultLow, for: .horizontal)
      line.addArrangedSubview(label)

      if let overflow = summary.overflow {
        line.addArrangedSubview(exitOverflowLabel(overflow))
      }
    } else {
      let label = PaxText.label(primary.name, font: font)
      label.lineBreakMode = .byTruncatingTail
      label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      line.addArrangedSubview(label)
      if let overflow = summary.overflow {
        let suffix: String =
          switch overflow {
          case .direct(let text): " " + text
          case .count(let n): " +\(n)"
          }
        let extraLabel = PaxText.label(suffix, font: font, secondary: true)
        extraLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        line.addArrangedSubview(extraLabel)
      }
    }
    lines.append(line)
  } else {
    let fallback = PaxText.label(
      context.text("traffic.direction_missing"), font: font, secondary: true)
    fallback.lineBreakMode = .byTruncatingTail
    lines.append(fallback)
  }

  if summary.blockedCount > 0 {
    let count = String(summary.blockedCount.formatted())
    let text = context.text("traffic_details.application_blocked_count", ["count": count])
    let captionFont = PaxTheme.Typography.caption()
    let metricFont = PaxTheme.Typography.metric(size: captionFont.pointSize, weight: .medium)
    let formatted = NSMutableAttributedString(
      string: text,
      attributes: [.font: captionFont, .foregroundColor: PaxTheme.Color.textSecondary])
    let range = (text as NSString).range(of: count)
    if range.location != NSNotFound {
      formatted.addAttributes(
        [.foregroundColor: PaxTheme.Color.error, .font: metricFont], range: range)
    }
    let label = NSTextField(labelWithAttributedString: formatted)
    label.lineBreakMode = .byTruncatingTail
    if dotIndent > 0 {
      let row = NSStackView(views: [label])
      row.orientation = .horizontal
      row.alignment = .centerY
      row.edgeInsets = NSEdgeInsets(top: 0, left: dotIndent, bottom: 0, right: 0)
      lines.append(row)
    } else {
      lines.append(label)
    }
  }
  return trafficSummaryCell(lines, tooltip: summary.tooltipLines.joined(separator: "\n"))
}

@MainActor private func exitDirectionColor(_ direction: String) -> NSColor {
  switch direction {
  case "proxy": return PaxTheme.DashboardColor.green
  case "direct": return PaxTheme.DashboardColor.amber
  case "blocked": return PaxTheme.DashboardColor.red
  default: return .tertiaryLabelColor
  }
}

@MainActor private func exitOverflowLabel(_ overflow: TrafficExitSummary.Overflow) -> NSView {
  let label: NSTextField
  switch overflow {
  case .direct(let text):
    label = PaxText.label("· " + text, font: PaxTheme.Typography.caption(), secondary: true)
    label.textColor = PaxTheme.DashboardColor.amber
  case .count(let n):
    label = PaxText.label(
      "+\(n)", font: PaxTheme.Typography.metric(size: 11, weight: .medium), secondary: true)
  }
  label.setContentHuggingPriority(.required, for: .horizontal)
  label.setContentCompressionResistancePriority(.required, for: .horizontal)
  return label
}

@MainActor func recordedApplicationRules(_ row: PaxCore.TrafficRow) -> [RoutingTrafficCellKey.Rule]
{
  var seen = Set<RoutingTrafficCellKey.Rule>()
  return row.bases.compactMap { basis in
    guard !basis.rule.isEmpty, basis.rule != "未记录" else { return nil }
    let rule = RoutingTrafficCellKey.Rule(rule: basis.rule, source: basis.source)
    return seen.insert(rule).inserted ? rule : nil
  }
}

@MainActor func applicationRuleCell(
  _ row: PaxCore.TrafficRow, context: PresentationContext, leading: Bool = false
)
  -> NSView
{
  let rules = recordedApplicationRules(row)
  let match = row.latestMatch
  let title: String
  if match == nil, rules.count == 1, let rule = rules.first {
    title =
      TrafficRuleFormatting.package(rule: rule.rule, source: rule.source, context: context)
      + " · "
      + TrafficRuleFormatting.condition(rule: rule.rule, source: rule.source, context: context)
  } else {
    title = TrafficRuleFormatting.latestTitle(match, context: context)
  }
  let label = PaxText.label(title, font: PaxTheme.Typography.caption())
  label.lineBreakMode = .byTruncatingTail
  label.maximumNumberOfLines = 1
  label.alignment = leading ? .left : .center
  if leading { label.textColor = PaxTheme.Color.textSecondary }
  let evidence = rules.map {
    TrafficRuleFormatting.package(rule: $0.rule, source: $0.source, context: context)
      + " · " + TrafficRuleFormatting.condition(rule: $0.rule, source: $0.source, context: context)
  }
  let tooltip = [TrafficRuleFormatting.latestEvidence(match, context: context)] + evidence
  label.toolTip = tooltip.joined(separator: "\n")
  return label
}

@MainActor private func trafficSummaryCell(_ lines: [NSView], tooltip: String)
  -> NSView
{
  let stack = NSStackView(views: lines)
  stack.orientation = .vertical
  stack.alignment = .leading
  stack.spacing = 3
  stack.toolTip = tooltip
  for line in lines {
    stack.setVisibilityPriority(.mustHold, for: line)
    line.toolTip = tooltip
    line.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor).isActive = true
    for child in line.subviews { child.toolTip = tooltip }
  }
  let verticalPad: CGFloat = lines.count > 1 ? 4 : 0
  let height =
    CGFloat(lines.count) * PaxTheme.RTT.textLine
    + CGFloat(max(0, lines.count - 1)) * stack.spacing
    + verticalPad * 2
  let view = ApplicationTrafficSummaryView(height: height)
  view.toolTip = tooltip
  stack.translatesAutoresizingMaskIntoConstraints = false
  view.addSubview(stack)
  NSLayoutConstraint.activate([
    stack.leadingAnchor.constraint(equalTo: view.leadingAnchor),
    stack.trailingAnchor.constraint(equalTo: view.trailingAnchor),
    stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
    stack.topAnchor.constraint(greaterThanOrEqualTo: view.topAnchor, constant: verticalPad),
    stack.bottomAnchor.constraint(lessThanOrEqualTo: view.bottomAnchor, constant: -verticalPad),
  ])
  return view
}

@MainActor private final class ApplicationTrafficSummaryView: NSView {
  private let height: CGFloat

  init(height: CGFloat) {
    self.height = height
    super.init(frame: .zero)
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  override var intrinsicContentSize: NSSize {
    NSSize(width: NSView.noIntrinsicMetric, height: height)
  }
}

@MainActor func overviewExitBadge(
  _ name: String, direction: String, fillsCell: Bool = true
)
  -> NSView
{
  let known = ["proxy", "direct", "blocked"].contains(direction)
  guard known else { return PaxText.label(name, secondary: true) }
  let dot = PaxLegendDot(color: exitDirectionColor(direction))
  dot.setContentHuggingPriority(.required, for: .horizontal)
  dot.setContentCompressionResistancePriority(.required, for: .horizontal)
  let label = PaxText.label(name, font: PaxTheme.Typography.label(size: PaxTheme.Dashboard.bodyFont))
  label.lineBreakMode = .byTruncatingTail
  label.setContentCompressionResistancePriority(
    direction == "direct" ? .required : .defaultLow, for: .horizontal)
  let views: [NSView] = fillsCell ? [dot, label, NSView()] : [dot, label]
  let row = NSStackView(views: views)
  row.orientation = .horizontal
  row.alignment = .centerY
  row.spacing = 6
  row.toolTip = name
  return row
}
