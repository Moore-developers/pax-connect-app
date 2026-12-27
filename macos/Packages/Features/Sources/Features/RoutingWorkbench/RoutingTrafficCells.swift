import AppKit
import PaxCore
import PaxUI

@MainActor
enum RoutingTrafficCellKey: Hashable {
  struct Identity: Hashable {
    let id: String
    let dimRaw: Int
    let objectID: String
    let name: String
    let subtitle: String
    let isActive: Bool
    let iconStyle: TelemetryIdentityCell.IconStyle
  }

  case identity(Identity)
  case route(TelemetryRouteCell.Model)
  case latency(TelemetryLatencyCell.Model)
  case volume(TelemetryVolumeCell.Mode)
}

@MainActor
func routingTrafficCellKey(
  _ fact: PaxCore.TrafficRow, column: Int, dimension: RoutingWorkbenchStore.Dimension,
  isActive: Bool, referenceNow: Date,
  store: RoutingWorkbenchStore, context: PresentationContext
) -> RoutingTrafficCellKey? {
  switch column {
  case 0:
    let sub = TelemetryCellProjection.identitySubtitle(
      fact: fact, fallbackConns: Int(fact.connections), dimension: dimension,
      referenceNow: referenceNow, context: context)
    let style = TelemetryIdentityCell.inferredIconStyle(
      dimension: dimension, fact: fact, name: fact.name)
    return .identity(
      .init(
        id: fact.id, dimRaw: dimension.rawValue, objectID: fact.objectID,
        name: fact.name, subtitle: sub, isActive: isActive, iconStyle: style))
  case 1:
    return .route(
      TelemetryCellProjection.routeModel(
        fact: fact, fallbackRow: nil, dimension: dimension, store: store, context: context))
  case 3:
    return .latency(
      TelemetryCellProjection.latencyModel(
        fact: fact, fallbackRow: nil, showSparkline: dimension == .domain, context: context))
  case 5:
    return .volume(
      TelemetryCellProjection.volumeModel(
        fact: fact, fallbackRow: nil, context: context))
  default:
    return nil
  }
}

@MainActor
private func wrapTrafficPopover(
  _ view: NSView, readout: PaxHoverReadout?, content: @escaping () -> NSView?
) -> NSView {
  guard let readout else { return view }
  view.toolTip = nil
  return PaxHoverReadoutHost(view, readout: readout, content: content)
}

@MainActor
func updateRoutingTrafficCell(
  _ cell: NSView, id: String, key: RoutingTrafficCellKey, store: RoutingWorkbenchStore,
  icons: WorkbenchObjectIcons, context: PresentationContext = .chinese,
  renderedFact: @escaping (String) -> PaxCore.TrafficRow?
) -> Bool {
  let hoverHost = cell as? PaxHoverReadoutHost
  let target = hoverHost?.child ?? cell

  switch key {
  case .identity(let ident):
    guard let view = target as? TelemetryIdentityCell else { return false }
    let kind: WorkbenchObjectIcons.Kind =
      ident.iconStyle == .domain ? .domain : .application
    let objID = ident.objectID.isEmpty ? ident.name : ident.objectID
    let img = icons.image(kind: kind, id: objID, name: ident.name)
    view.update(
      image: img, iconStyle: ident.iconStyle, title: ident.name, subtitle: ident.subtitle,
      isLive: ident.isActive)
    icons.resolveAsyncIfNeeded(kind: kind, id: objID, name: ident.name) { [weak view] loaded in
      view?.setResolvedImage(loaded)
    }
    hoverHost?.content = { [weak store] in
      let live = store?.liveFact(id: id) ?? renderedFact(id)
      return RoutingTrafficPopovers.object(
        name: live?.name ?? ident.name,
        subtitle: ident.dimRaw == RoutingWorkbenchStore.Dimension.system.rawValue
          ? (live?.sourceLabel ?? "") : "")
    }
    return true

  case .route(let model):
    guard let view = target as? TelemetryRouteCell else { return false }
    view.apply(model, rowID: id, animated: true)
    hoverHost?.content = { [weak store] in
      if let live = store?.liveFact(id: id) ?? renderedFact(id) {
        return RoutingTrafficPopovers.exit(for: live, context: context)
          ?? RoutingTrafficPopovers.rule(for: live, context: context)
      }
      return nil
    }
    return true

  case .latency(let model):
    guard let view = target as? TelemetryLatencyCell else { return false }
    view.apply(model, rowID: id, animated: true)
    hoverHost?.content = { [weak store] in
      guard let live = store?.liveFact(id: id) ?? renderedFact(id) else { return nil }
      return RoutingTrafficPopovers.latency(for: live, context: context)
    }
    return true

  case .volume(let mode):
    guard let view = target as? TelemetryVolumeCell else { return false }
    view.apply(mode, rowID: id, isEN: context.language == .english, animated: true)
    return true
  }
}

@MainActor
func makeRoutingTrafficCell(
  _ id: String, column: Int, key: RoutingTrafficCellKey?,
  fact: PaxCore.TrafficRow?, fallbackRow: RoutingWorkbenchStore.TrafficRow?,
  isActive: Bool, referenceNow: Date,
  store: RoutingWorkbenchStore, icons: WorkbenchObjectIcons,
  hoverReadout: PaxHoverReadout? = nil, context: PresentationContext = .chinese,
  renderedFact: @escaping (String) -> PaxCore.TrafficRow?,
  onInlineQuickRoute: ((Bool) -> Void)? = nil
) -> NSView? {
  guard fact != nil || fallbackRow != nil else { return nil }
  let dimension = store.dimension

  switch column {
  case 0:
    let ident: RoutingTrafficCellKey.Identity
    if case .identity(let value) = key {
      ident = value
    } else {
      let name = fact?.name ?? fallbackRow?.name ?? id
      let objID = fact?.objectID ?? name
      let sub = TelemetryCellProjection.identitySubtitle(
        fact: fact, fallbackConns: fallbackRow?.count ?? 0, dimension: dimension,
        referenceNow: referenceNow, context: context)
      let style = TelemetryIdentityCell.inferredIconStyle(
        dimension: dimension, fact: fact, name: name)
      ident = .init(
        id: id, dimRaw: dimension.rawValue, objectID: objID, name: name,
        subtitle: sub, isActive: isActive, iconStyle: style)
    }
    let kind: WorkbenchObjectIcons.Kind = ident.iconStyle == .domain ? .domain : .application
    let objID = ident.objectID.isEmpty ? ident.name : ident.objectID
    let img = icons.image(kind: kind, id: objID, name: ident.name)
    let view = TelemetryIdentityCell(
      image: img, iconStyle: ident.iconStyle, title: ident.name,
      subtitle: ident.subtitle, isLive: ident.isActive)
    icons.resolveAsyncIfNeeded(kind: kind, id: objID, name: ident.name) { [weak view] loaded in
      view?.setResolvedImage(loaded)
    }
    return wrapTrafficPopover(view, readout: hoverReadout) { [weak store] in
      let live = store?.liveFact(id: id) ?? renderedFact(id)
      return RoutingTrafficPopovers.object(
        name: live?.name ?? ident.name,
        subtitle: dimension == .system ? (live?.sourceLabel ?? "") : "")
    }

  case 1:
    let model: TelemetryRouteCell.Model
    if case .route(let value) = key {
      model = value
    } else {
      model = TelemetryCellProjection.routeModel(
        fact: fact, fallbackRow: fallbackRow, dimension: dimension, store: store, context: context)
    }
    let view = TelemetryRouteCell(model, rowID: id)
    return wrapTrafficPopover(view, readout: hoverReadout) { [weak store] in
      if let live = store?.liveFact(id: id) ?? renderedFact(id) {
        return RoutingTrafficPopovers.exit(for: live, context: context)
          ?? RoutingTrafficPopovers.rule(for: live, context: context)
      }
      if let fallbackRow {
        return RoutingTrafficPopovers.exit(for: fallbackRow, context: context)
      }
      return nil
    }

  case 3:
    let model: TelemetryLatencyCell.Model
    if case .latency(let value) = key {
      model = value
    } else {
      model = TelemetryCellProjection.latencyModel(
        fact: fact, fallbackRow: fallbackRow, showSparkline: dimension == .domain, context: context)
    }
    let view = TelemetryLatencyCell(model, rowID: id)
    return wrapTrafficPopover(view, readout: hoverReadout) { [weak store] in
      guard let live = store?.liveFact(id: id) ?? renderedFact(id) else { return nil }
      return RoutingTrafficPopovers.latency(for: live, context: context)
    }

  case 5:
    let mode: TelemetryVolumeCell.Mode
    if case .volume(let value) = key {
      mode = value
    } else {
      mode = TelemetryCellProjection.volumeModel(
        fact: fact, fallbackRow: fallbackRow, context: context)
    }
    let cell = TelemetryVolumeCell(mode, rowID: id, isEN: context.language == .english)
    cell.onQuickRoute = onInlineQuickRoute
    return cell

  default:
    return nil
  }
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
