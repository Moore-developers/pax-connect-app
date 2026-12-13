import AppKit
import PaxCore
import PaxUI

@MainActor
enum RoutingTrafficCellKey: Hashable {
  struct Exit: Hashable {
    let direction: String
    let name: String
    let id: String
  }
  struct Latency: Hashable {
    let samples: ArraySlice<TrafficResponsePoint>
    let state: String
    let dns: Bool
    let pinKey: String

    func title(presentation: PresentationContext) -> String {
      dns
        ? presentation.text("traffic_details.d824870c1d")
        : presentation.text("traffic_details.abe05d4485")
    }
    func context(presentation: PresentationContext) -> String {
      workbenchResponseContext(state: state, count: samples.count, dns: dns, context: presentation)
    }
    func series(in page: TrafficPage, presentation: PresentationContext) -> PaxTimeSeries {
      workbenchResponseSeries(
        samples, from: page.from, asOf: page.asOf, limit: samples.count, dns: dns,
        context: presentation)
    }
  }
  struct Count: Hashable {
    let connections: UInt64
    let failures: UInt64
    let blocked: Bool
    let ipv6Limited: Bool

    func result(presentation: PresentationContext) -> String {
      blocked
        ? presentation.text("traffic_details.6d363f5a1d")
        : presentation.text("traffic_details.28384d7afd")
    }
    func failureText(presentation: PresentationContext) -> String {
      presentation.text(
        "traffic_details.attempt_result",
        ["count": String(failures), "result": result(presentation: presentation)])
    }
    func evidence(presentation: PresentationContext) -> String? {
      guard failures > 0 else { return nil }
      let reason = ipv6Limited ? presentation.text("traffic_details.c7b7606b39") : ""
      return presentation.text(
        "traffic_details.e6323a4287",
        [
          "arg0": String(describing: connections), "arg1": result(presentation: presentation),
          "arg2": String(describing: failures),
        ]) + reason
    }
  }
  struct Transfer: Hashable {
    let upload: UInt64
    let download: UInt64
    let known: Bool

    var uploadText: String { known ? TrafficFormatting.bytes(upload) : "—" }
    var downloadText: String { known ? TrafficFormatting.bytes(download) : "—" }
    func readout(presentation: PresentationContext) -> String {
      presentation.text("traffic.transfer_readout", ["up": uploadText, "down": downloadText])
    }
    func note(presentation: PresentationContext) -> String? {
      known ? nil : presentation.text("traffic_details.fbe6468d7a")
    }
  }

  case identity(String, Int, String, String, String)
  case route([Exit], UInt64)
  case rule(TrafficRoutingMatch?, [Rule])

  struct Rule: Hashable {
    let rule: String
    let source: String
  }
  case latency(Latency)
  case count(Count)
  case transfer(Transfer)
}

@MainActor
func routingTrafficCellKey(
  _ fact: PaxCore.TrafficRow, column: Int, dimension: RoutingWorkbenchStore.Dimension,
  pinKey: @autoclosure () -> String
) -> RoutingTrafficCellKey? {
  switch column {
  case 0:
    return .identity(
      fact.id, dimension.rawValue, fact.objectID, fact.name,
      dimension == .system ? fact.sourceLabel : "")
  case 1:
    let exits =
      fact.exits.isEmpty
      ? [.init(direction: fact.direction, name: fact.routeName, id: fact.routeID)]
      : fact.exits.map {
        RoutingTrafficCellKey.Exit(direction: $0.direction, name: $0.routeName, id: $0.routeID)
      }
    return .route(exits, fact.blockedCount)
  case 2:
    let rules = dimension == .application ? recordedApplicationRules(fact) : []
    return .rule(fact.latestMatch, rules)
  case 3:
    // Compact response charts space points by sample order. Cutoff-only updates
    // do not change the curve, its readout or its interaction.
    return .latency(
      .init(
        samples: fact.recentResponses.suffix(20), state: fact.recentResponsesState,
        dns: fact.kind == "dns", pinKey: pinKey()))
  case 4:
    return .count(
      .init(
        connections: fact.connections,
        failures: fact.failedCount - min(fact.failedCount, fact.blockedCount),
        blocked: fact.failedCount > 0 && fact.direction == "blocked",
        ipv6Limited: fact.failedCount > 0 && TrafficFormatting.isIPv6LimitedPath(fact)))
  case 5:
    return .transfer(
      .init(
        upload: fact.bytesKnown ? fact.upload : 0, download: fact.bytesKnown ? fact.download : 0,
        known: fact.bytesKnown))
  default: return nil
  }
}

@MainActor
private func clearNativeToolTips(_ view: NSView) {
  view.toolTip = nil
  for child in view.subviews { clearNativeToolTips(child) }
}

@MainActor
private func wrapTrafficPopover(
  _ view: NSView, readout: PaxHoverReadout?, content: @escaping () -> NSView?
) -> NSView {
  guard let readout else { return view }
  clearNativeToolTips(view)
  return PaxHoverReadoutHost(view, readout: readout, content: content)
}

@MainActor
func updateRoutingTrafficCell(
  _ cell: NSView, key: RoutingTrafficCellKey, store: RoutingWorkbenchStore,
  icons: WorkbenchObjectIcons, tooltip: PaxChartTooltipCoordinator,
  context: PresentationContext = .chinese, rowActivationOnly: Bool = false
) -> Bool {
  let hasHoverHost = cell is PaxHoverReadoutHost
  let target = (cell as? PaxHoverReadoutHost)?.child ?? cell
  switch key {
  case .identity(_, let dimRaw, let objectID, let name, let sourceLabel):
    guard rowActivationOnly, dimRaw != RoutingWorkbenchStore.Dimension.domain.rawValue,
      sourceLabel.isEmpty, let view = target as? PaxObjectIdentityView
    else { return false }
    let image = icons.image(
      kind: .application, id: objectID.isEmpty ? name : objectID, name: name)
    view.update(image: image, iconSize: PaxTheme.Dashboard.nodeTitle, tint: nil, title: name)
    return true
  case .rule(let match, let rules):
    guard rules.isEmpty, let label = target as? NSTextField else { return false }
    let title = TrafficRuleFormatting.latestTitle(match, context: context)
    if label.stringValue != title {
      let paragraph = NSMutableParagraphStyle()
      paragraph.alignment = rowActivationOnly ? .left : .center
      paragraph.lineSpacing = PaxTheme.Spacing.xs
      label.attributedStringValue = NSAttributedString(
        string: title, attributes: [.paragraphStyle: paragraph])
    }
    if !hasHoverHost {
      let tip = TrafficRuleFormatting.latestEvidence(match, context: context)
      if label.toolTip != tip { label.toolTip = tip }
    }
    return true
  case .latency(let latency):
    guard let view = target as? PaxTimeLatencyView else { return false }
    let sameObject = view.chart.pinKey == latency.pinKey
    if !sameObject { view.chart.pinKey = latency.pinKey }
    if view.chart.style.title != latency.title(presentation: context) {
      var style = PaxTimeSeriesStyle.latency(title: latency.title(presentation: context))
      style.copy = timeSeriesCopy(context)
      view.chart.style = style
    }
    view.updateCompact(
      series: latency.series(in: store.livePage, presentation: context),
      context: latency.context(presentation: context),
      animate: sameObject)
  case .count(let count):
    guard let view = target as? RoutingTrafficCountCell else { return false }
    view.apply(count, context: context, animated: true)
  case .transfer(let transfer):
    if PaxTrafficCells.updateTransfer(
      target, uploadText: transfer.uploadText, downloadText: transfer.downloadText,
      upload: Double(transfer.upload), download: Double(transfer.download),
      tooltip: nil,
      note: transfer.note(presentation: context),
      accessibilityReadout: transfer.readout(presentation: context))
    {
      return true
    }
    guard let dashboardTransfer = target as? DashboardTransferCell else { return false }
    dashboardTransfer.apply(transfer, context: context, animated: true)
    return true
  default: return false
  }
  return true
}

@MainActor
func makeRoutingTrafficCell(
  _ id: String, column: Int, key: RoutingTrafficCellKey?,
  store: RoutingWorkbenchStore, icons: WorkbenchObjectIcons,
  tooltip: PaxChartTooltipCoordinator, hoverReadout: PaxHoverReadout? = nil,
  context: PresentationContext = .chinese,
  rowActivationOnly: Bool = false, onActivate: @escaping () -> Void
) -> NSView? {
  if id == RoutingTrafficList.loadMoreRowID || id == RoutingTrafficList.endOfListRowID {
    return NSView()
  }
  if case .count(let count) = key {
    let cell = RoutingTrafficCountCell(count, context: context)
    cell.usesNativeToolTip = false
    clearNativeToolTips(cell)
    return cell
  }
  guard
    let row = store.telemetry == nil
      ? store.visibleRows.first(where: { $0.id == id }) : store.liveRow(id: id)
  else { return nil }
  if column == 5, rowActivationOnly {
    let transfer: RoutingTrafficCellKey.Transfer
    if case .transfer(let value) = key {
      transfer = value
    } else {
      transfer = .init(upload: row.upload, download: row.download, known: true)
    }
    let cell = DashboardTransferCell(transfer, context: context)
    cell.usesNativeToolTip = false
    clearNativeToolTips(cell)
    return cell
  }
  if case .transfer(let transfer) = key {
    let cell = PaxTrafficCells.transfer(
      uploadText: transfer.uploadText, downloadText: transfer.downloadText,
      upload: Double(transfer.upload), download: Double(transfer.download),
      tooltip: nil,
      note: transfer.note(presentation: context),
      accessibilityReadout: transfer.readout(presentation: context))
    clearNativeToolTips(cell)
    return cell
  }
  let fact = store.liveFact(id: id)
  let dimension = store.dimension
  if column == 0 && rowActivationOnly {
    let label = PaxText.label(
      row.name, font: PaxTheme.Typography.label(size: PaxTheme.Dashboard.bodyFont))
    label.toolTip = row.name
    let view = icons.identityView(
      kind: dimension == .domain ? .domain : .application, id: fact?.objectID ?? row.name,
      name: row.name, content: label,
      size: PaxTheme.Dashboard.nodeTitle)
    return wrapTrafficPopover(view, readout: hoverReadout) { [weak store] in
      let live = store?.liveFact(id: id)
      return RoutingTrafficPopovers.object(
        name: live?.name ?? row.name,
        subtitle: dimension == .system ? (live?.sourceLabel ?? "") : "")
    }
  }
  if column == 0, dimension == .system {
    let name = PaxTrafficCells.objectButton(
      row.name, accessibilityTitle: context.text("traffic.open_connections_ax", ["name": row.name]),
      onActivate: onActivate)
    let view = icons.identityView(
      kind: .application, id: fact?.objectID ?? row.id, name: row.name,
      content: routingSourceContent(name, title: row.name, subtitle: fact?.sourceLabel ?? ""),
      size: PaxTheme.Logs.directoryCompactIconSize)
    return wrapTrafficPopover(view, readout: hoverReadout) { [weak store] in
      let live = store?.liveFact(id: id)
      return RoutingTrafficPopovers.object(
        name: live?.name ?? row.name, subtitle: live?.sourceLabel ?? "")
    }
  }
  if dimension == .application {
    if column == 1 {
      let view =
        fact.map { applicationExitCell($0, context: context, badges: true) }
        ?? applicationExitCell(row, context: context, badges: true)
      return wrapTrafficPopover(view, readout: hoverReadout) { [weak store] in
        if let live = store?.liveFact(id: id) {
          return RoutingTrafficPopovers.exit(for: live, context: context)
        }
        return RoutingTrafficPopovers.exit(for: row, context: context)
      }
    }
    if column == 2, let fact {
      let view = applicationRuleCell(fact, context: context, leading: rowActivationOnly)
      return wrapTrafficPopover(view, readout: hoverReadout) { [weak store] in
        guard let live = store?.liveFact(id: id) else { return nil }
        return RoutingTrafficPopovers.rule(for: live, context: context)
      }
    }
  }
  if column == 1 {
    let view: NSView
    if let fact {
      view = applicationExitCell(fact, context: context, badges: true)
    } else {
      let direction =
        row.direction == .direct ? "direct" : row.direction == .proxy ? "proxy" : "unknown"
      view = overviewExitBadge(row.route, direction: direction)
    }
    return wrapTrafficPopover(view, readout: hoverReadout) { [weak store] in
      if let live = store?.liveFact(id: id) {
        return RoutingTrafficPopovers.exit(for: live, context: context)
      }
      return RoutingTrafficPopovers.exit(for: row, context: context)
    }
  }
  if column == 2 {
    let title =
      fact.map { TrafficRuleFormatting.latestTitle($0.latestMatch, context: context) }
      ?? row.basisTitle
    let label = PaxText.label(title, font: PaxTheme.Typography.caption())
    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = rowActivationOnly ? .left : .center
    paragraph.lineSpacing = PaxTheme.Spacing.xs
    label.attributedStringValue = NSAttributedString(
      string: title, attributes: [.paragraphStyle: paragraph])
    label.alignment = rowActivationOnly ? .left : .center
    label.maximumNumberOfLines = 1
    label.lineBreakMode = .byTruncatingTail
    label.toolTip =
      fact.map { TrafficRuleFormatting.latestEvidence($0.latestMatch, context: context) } ?? title
    return wrapTrafficPopover(label, readout: hoverReadout) { [weak store] in
      guard let live = store?.liveFact(id: id) else { return nil }
      return RoutingTrafficPopovers.rule(for: live, context: context)
    }
  }
  let baseDisplay = PaxTrafficAnalysisRow(
    id: row.id, name: row.name, symbol: row.symbol,
    direction: row.direction.title(context: context),
    route: column == 1
      ? (fact.map { TrafficFormatting.actualConnections($0, context: context) }
        ?? row.route)
      : "",
    count: row.count,
    upload: column == 5 ? TrafficFormatting.bytes(row.upload) : "",
    download: column == 5 ? TrafficFormatting.bytes(row.download) : "",
    uploadValue: Double(row.upload),
    downloadValue: Double(row.download), requests: row.establishment,
    latencyText: column == 3
      ? TrafficFormatting.milliseconds(
        store.telemetry == nil
          ? row.establishment.last(where: { $0.value != nil })?.value : row.latestLatency) : "")
  var display = baseDisplay
  // Only the latency column consumes the time-series projection. Building it for
  // every cell multiplies first-visible row work by the number of columns.
  if case .latency(let latency) = key {
    display.latencyTitle = latency.title(presentation: context)
    display.latencyContext = latency.context(presentation: context)
    display.latencyPinKey = latency.pinKey
    display.latencySeries = latency.series(in: store.livePage, presentation: context)
  }
  if column == 3, store.telemetry == nil {
    let lower = store.now.addingTimeInterval(-store.period.seconds)
    let points = row.connections.filter {
      $0.started > lower && $0.started <= store.now && $0.establishmentMS != nil
    }
    .sorted { $0.started == $1.started ? $0.id < $1.id : $0.started < $1.started }.suffix(20).map {
      PaxTimeSeriesPoint(
        at: $0.started, value: $0.establishmentMS, sampleID: $0.id,
        note: context.text("traffic_details.e338cc5ec0"))
    }
    display.latencySeries = .init(
      domain: .init(start: lower, end: store.now), points: points, axis: .samples)
  }
  let kind: WorkbenchObjectIcons.Kind =
    store.dimension == .application ? .application : store.dimension == .domain ? .domain : .ip
  let identity = fact?.objectID ?? row.name
  let cell = PaxTrafficCells.make(
    display, column: column > 2 ? column - 1 : column, tooltip: tooltip,
    onActivate: onActivate,
    objectContent: { content in
      icons.identityView(
        kind: kind, id: identity, name: row.name,
        content: content,
        size: PaxTheme.Dashboard.nodeTitle, gap: PaxTheme.Dashboard.titleGap,
        tint: PaxTheme.Color.textSecondary)
    }, timeSeriesCopy: timeSeriesCopy(context),
    objectAccessibilityTitle: column == 0
      ? context.text("traffic.open_connections_ax", ["name": row.name]) : nil,
    transferReadout: column == 5
      ? context.text("traffic.transfer_readout", ["up": display.upload, "down": display.download])
      : nil)
  if column == 0 {
    return wrapTrafficPopover(cell, readout: hoverReadout) { [weak store] in
      let live = store?.liveFact(id: id)
      return RoutingTrafficPopovers.object(name: live?.name ?? row.name)
    }
  }
  return cell
}

/// 副标题为空或与名称相同时只显示一行，由身份视图垂直居中；否则保持双行。
@MainActor func routingSourceContent(_ name: NSView, title: String, subtitle: String) -> NSView {
  let trimmed = subtitle.trimmingCharacters(in: .whitespacesAndNewlines)
  return trimmed.isEmpty || trimmed == title.trimmingCharacters(in: .whitespacesAndNewlines)
    ? name : RoutingSourceIdentity(name: name, subtitle: subtitle)
}

@MainActor private final class RoutingSourceIdentity: NSView {
  private let name: NSView
  private let caption: NSTextField
  init(name: NSView, subtitle: String) {
    self.name = name
    caption = PaxText.label(subtitle, font: PaxTheme.Typography.caption(), secondary: true)
    super.init(frame: .zero)
    name.translatesAutoresizingMaskIntoConstraints = true
    caption.translatesAutoresizingMaskIntoConstraints = true
    addSubview(name)
    addSubview(caption)
  }
  required init?(coder: NSCoder) { fatalError("代码构建") }
  override var isFlipped: Bool { true }
  override var intrinsicContentSize: NSSize {
    NSSize(
      width: max(name.intrinsicContentSize.width, caption.intrinsicContentSize.width),
      height: PaxTheme.RTT.textLine + PaxTheme.RTT.badgeTextHeight + PaxTheme.Spacing.xs)
  }
  override func layout() {
    super.layout()
    name.frame = NSRect(x: 0, y: 0, width: bounds.width, height: PaxTheme.RTT.textLine)
    caption.frame = NSRect(
      x: 0, y: name.frame.maxY + PaxTheme.Spacing.xs, width: bounds.width,
      height: PaxTheme.RTT.badgeTextHeight)
  }
}
