import AppKit
import PaxCore
import PaxUI

enum DashboardColumnFormatting {
  static func relativeTime(_ date: Date?, now: Date = Date(), context: PresentationContext) -> String {
    guard let date, date.timeIntervalSince1970 > 0 else { return "" }
    let delta = max(0, Int(now.timeIntervalSince(date)))
    let isEN = context.language == .english
    if delta < 15 { return isEN ? "Just now" : "刚刚" }
    if delta < 60 { return isEN ? "\(delta)s ago" : "\(delta)秒前" }
    let mins = delta / 60
    if mins < 60 { return isEN ? "\(mins)m ago" : "\(mins)分钟前" }
    let hours = mins / 60
    if hours < 24 { return isEN ? "\(hours)h ago" : "\(hours)小时前" }
    return isEN ? "Earlier" : "较早"
  }

  static func shortRule(_ match: TrafficRoutingMatch?, fallback: String = "", context: PresentationContext)
    -> String
  {
    let raw = match.map { TrafficRuleFormatting.latestTitle($0, context: context) } ?? fallback
    let firstLine = raw.split(whereSeparator: \.isNewline).first.map(String.init) ?? raw
    let trimmed = firstLine.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty { return "—" }
    let isEN = context.language == .english
    if trimmed == "默认线路" || trimmed == "Default Route" || trimmed == "Default" {
      return isEN ? "Default" : "默认线路"
    }
    if trimmed.hasPrefix("优先规则：") || trimmed.hasPrefix("优先规则:") {
      let rest = trimmed.dropFirst(5).trimmingCharacters(in: .whitespaces)
      return rest.isEmpty ? "优先规则" : "优先 · \(rest)"
    }
    if trimmed.hasPrefix("Geo 分流：") || trimmed.hasPrefix("Geo 分流:") {
      let rest = trimmed.dropFirst(7).trimmingCharacters(in: .whitespaces)
      return rest.isEmpty ? "Geo 规则" : "Geo · \(rest)"
    }
    return trimmed
  }

  static func latencyText(_ ms: UInt64?) -> String {
    guard let ms, ms > 0 else { return "—" }
    if ms >= 1000 {
      return String(format: "%.1f s", Double(ms) / 1000.0)
    }
    return "\(ms) ms"
  }
}

/// Col 0 (Dashboard): App/Domain/System name with subtle recency subtitle ("刚刚" / "2分钟前").
@MainActor
final class DashboardObjectTextView: NSView {
  private let titleLabel = PaxText.label(
    "", font: PaxTheme.Typography.label(size: PaxTheme.Dashboard.bodyFont))
  private let subLabel = PaxText.label(
    "", font: PaxTheme.Typography.label(size: 10.5, weight: .regular), secondary: true)

  init(title: String, subtitle: String) {
    super.init(frame: .zero)
    titleLabel.lineBreakMode = .byTruncatingTail
    subLabel.lineBreakMode = .byTruncatingTail
    addSubview(titleLabel)
    addSubview(subLabel)
    update(title: title, subtitle: subtitle)
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }
  override var isFlipped: Bool { true }

  func update(title: String, subtitle: String) {
    if titleLabel.stringValue != title {
      titleLabel.stringValue = title
      needsLayout = true
    }
    if subLabel.stringValue != subtitle {
      subLabel.stringValue = subtitle
      subLabel.isHidden = subtitle.isEmpty
      needsLayout = true
    }
  }

  override var intrinsicContentSize: NSSize {
    let w = max(titleLabel.intrinsicContentSize.width, subLabel.isHidden ? 0 : subLabel.intrinsicContentSize.width)
    return NSSize(width: ceil(w), height: PaxTheme.Table.memberRow)
  }

  override func layout() {
    super.layout()
    let titleH: CGFloat = 17
    if subLabel.isHidden {
      titleLabel.frame = NSRect(x: 0, y: (bounds.height - titleH) / 2, width: bounds.width, height: titleH)
    } else {
      let subH: CGFloat = 13
      let gap: CGFloat = 1
      let top = (bounds.height - (titleH + gap + subH)) / 2
      titleLabel.frame = NSRect(x: 0, y: top, width: bounds.width, height: titleH)
      subLabel.frame = NSRect(x: 0, y: top + titleH + gap, width: bounds.width, height: subH)
    }
  }
}

/// Col 3 (Dashboard): Compact left-aligned "● 182 ms" single-line latency readout.
@MainActor
final class DashboardLatencyCell: NSView {
  private let dot = NSView()
  private let label = PaxText.label("", font: PaxTheme.Typography.metric(size: PaxTheme.Dashboard.bodyFont))

  init(ms: UInt64?, context: PresentationContext) {
    super.init(frame: .zero)
    dot.wantsLayer = true
    dot.layer?.cornerRadius = 3
    label.lineBreakMode = .byTruncatingTail
    addSubview(dot)
    addSubview(label)
    update(ms: ms, context: context)
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }
  override var isFlipped: Bool { true }

  func update(ms: UInt64?, context: PresentationContext) {
    let measured = (ms ?? 0) > 0
    dot.isHidden = !measured
    if let ms, ms > 0 {
      dot.layer?.backgroundColor = PaxRTTColor.solid(Double(ms)).cgColor
    }
    let bodyFont = NSFont.monospacedDigitSystemFont(ofSize: PaxTheme.Dashboard.bodyFont, weight: .regular)
    let attr = NSAttributedString(
      string: DashboardColumnFormatting.latencyText(ms),
      attributes: [
        .font: bodyFont,
        .foregroundColor: measured ? NSColor.labelColor : PaxTheme.Color.textSecondary,
      ])
    if label.attributedStringValue != attr {
      label.attributedStringValue = attr
      needsLayout = true
    }
  }

  override var intrinsicContentSize: NSSize {
    let dotW: CGFloat = dot.isHidden ? 0 : 12
    return NSSize(width: dotW + ceil(label.intrinsicContentSize.width) + 4, height: PaxTheme.Table.memberRow)
  }

  override func layout() {
    super.layout()
    let lineH: CGFloat = 17
    let y = (bounds.height - lineH) / 2
    var x: CGFloat = 0
    if !dot.isHidden {
      dot.frame = NSRect(x: 0, y: (bounds.height - 6) / 2, width: 6, height: 6)
      x = 12
    }
    label.frame = NSRect(x: x, y: y, width: max(1, bounds.width - x), height: lineH)
  }
}

/// Col 4 (Dashboard): Left-aligned vertically centered connection count.
@MainActor
final class DashboardCountCell: NSView {
  private let label = PaxText.label(
    "—", font: NSFont.monospacedDigitSystemFont(ofSize: PaxTheme.Dashboard.bodyFont, weight: .regular))

  init(connections: UInt64) {
    super.init(frame: .zero)
    label.alignment = .left
    label.lineBreakMode = .byTruncatingTail
    addSubview(label)
    update(connections: connections)
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }
  override var isFlipped: Bool { true }

  func update(connections: UInt64) {
    let text = connections > 0 ? "\(connections)" : "—"
    if label.stringValue != text {
      label.stringValue = text
      label.textColor = connections > 0 ? NSColor.labelColor : PaxTheme.Color.textSecondary
      needsLayout = true
    }
  }

  override var intrinsicContentSize: NSSize {
    NSSize(width: ceil(label.intrinsicContentSize.width) + 4, height: PaxTheme.Table.memberRow)
  }

  override func layout() {
    super.layout()
    let lineH: CGFloat = 17
    label.frame = NSRect(x: 0, y: (bounds.height - lineH) / 2, width: bounds.width, height: lineH)
  }
}

/// Col 2 (Dashboard): Single-line vertically centered rule label.
@MainActor
final class DashboardRuleCell: NSView {
  private let label = PaxText.label(
    "", font: PaxTheme.Typography.label(size: PaxTheme.Dashboard.bodyFont))

  init(title: String) {
    super.init(frame: .zero)
    label.alignment = .left
    label.maximumNumberOfLines = 1
    label.lineBreakMode = .byTruncatingTail
    addSubview(label)
    update(title: title)
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }
  override var isFlipped: Bool { true }

  func update(title: String) {
    if label.stringValue != title {
      label.stringValue = title
      needsLayout = true
    }
  }

  override var intrinsicContentSize: NSSize {
    NSSize(width: ceil(label.intrinsicContentSize.width) + 4, height: PaxTheme.Table.memberRow)
  }

  override func layout() {
    super.layout()
    let lineH: CGFloat = 17
    label.frame = NSRect(x: 0, y: (bounds.height - lineH) / 2, width: bounds.width, height: lineH)
  }
}

extension RoutingTrafficList {
  func syncDashboardHeaders() {
    let isEN = context.language == .english
    let first: String
    switch store.dimension {
    case .application: first = isEN ? "App" : "应用"
    case .domain: first = isEN ? "Domain" : "域名"
    case .system: first = isEN ? "System" : "系统服务"
    }
    activeTable.setColumnTitle(first, at: 0)
    if let exit = activeColumns.firstIndex(of: 1) {
      activeTable.setColumnTitle(isEN ? "Route" : "去向", at: exit)
    }
    if let rule = activeColumns.firstIndex(of: 2) {
      activeTable.setColumnTitle(isEN ? "Rule" : "命中规则", at: rule)
    }
    if let latency = activeColumns.firstIndex(of: 3) {
      activeTable.setColumnTitle(isEN ? "Latency" : "延迟", at: latency)
    }
    if let count = activeColumns.firstIndex(of: 4) {
      activeTable.setColumnTitle(isEN ? "Conns" : "连接数", at: count)
    }
    if let transfer = activeColumns.firstIndex(of: 5) {
      activeTable.setColumnTitle(isEN ? "Upload / Download" : "上传 / 下载", at: transfer)
    }
  }
}

@MainActor
func makeDashboardTrafficCell(
  _ id: String, column: Int, key: RoutingTrafficCellKey?,
  row: RoutingWorkbenchStore.TrafficRow, fact: PaxCore.TrafficRow?,
  dimension: RoutingWorkbenchStore.Dimension, store: RoutingWorkbenchStore,
  icons: WorkbenchObjectIcons, hoverReadout: PaxHoverReadout?,
  context: PresentationContext
) -> NSView? {
  switch column {
  case 0:
    let recency = DashboardColumnFormatting.relativeTime(fact?.lastActiveAt, context: context)
    let text = DashboardObjectTextView(title: row.name, subtitle: recency)
    let view = icons.identityView(
      kind: dimension == .domain ? .domain : .application, id: fact?.objectID ?? row.name,
      name: row.name, content: text, size: PaxTheme.Dashboard.nodeTitle)
    guard let hoverReadout else { return view }
    return PaxHoverReadoutHost(view, readout: hoverReadout) { [weak store] in
      let live = store?.liveFact(id: id)
      return RoutingTrafficPopovers.object(
        name: live?.name ?? row.name,
        subtitle: dimension == .system ? (live?.sourceLabel ?? "") : "")
    }
  case 2:
    let title = DashboardColumnFormatting.shortRule(
      fact?.latestMatch, fallback: row.basisTitle, context: context)
    let ruleCell = DashboardRuleCell(title: title)
    guard let hoverReadout else {
      ruleCell.toolTip =
        fact.map { TrafficRuleFormatting.latestEvidence($0.latestMatch, context: context) } ?? title
      return ruleCell
    }
    ruleCell.toolTip = nil
    return PaxHoverReadoutHost(ruleCell, readout: hoverReadout) { [weak store] in
      guard let live = store?.liveFact(id: id) else { return nil }
      return RoutingTrafficPopovers.rule(for: live, context: context)
    }
  case 3:
    let ms: UInt64?
    if case .latency(let latency) = key {
      ms = latency.latestMS > 0 ? latency.latestMS : nil
    } else {
      let raw = store.telemetry == nil
        ? row.establishment.last(where: { $0.value != nil })?.value
        : row.latestLatency
      ms = raw.map { UInt64(max(0, $0.rounded())) }
    }
    return DashboardLatencyCell(ms: ms, context: context)
  case 4:
    let conns: UInt64
    if case .count(let c) = key {
      conns = c.connections
    } else {
      conns = fact?.connections ?? UInt64(row.count)
    }
    return DashboardCountCell(connections: conns)
  case 5:
    let transfer: RoutingTrafficCellKey.Transfer
    if case .transfer(let value) = key {
      transfer = value
    } else {
      transfer = .init(upload: row.upload, download: row.download, known: true)
    }
    let cell = DashboardTransferCell(transfer, context: context)
    cell.usesNativeToolTip = false
    return cell
  default:
    return nil
  }
}

@MainActor
func rebindDashboardObjectHover(
  _ host: PaxHoverReadoutHost?, id: String, dimRaw: Int, name: String,
  store: RoutingWorkbenchStore
) {
  host?.content = { [weak store] in
    let live = store?.liveFact(id: id)
    return RoutingTrafficPopovers.object(
      name: live?.name ?? name,
      subtitle: dimRaw == RoutingWorkbenchStore.Dimension.system.rawValue
        ? (live?.sourceLabel ?? "") : "")
  }
}

@MainActor
func rebindTrafficRuleHover(
  _ host: PaxHoverReadoutHost?, id: String, store: RoutingWorkbenchStore,
  context: PresentationContext
) {
  host?.content = { [weak store] in
    guard let live = store?.liveFact(id: id) else { return nil }
    return RoutingTrafficPopovers.rule(for: live, context: context)
  }
}
