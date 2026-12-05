import AppKit
import PaxCore
import PaxUI

/// Reads while the popover is visible. Leaving cancels the refresh and any in-flight request.
@MainActor final class RouteUsageReadoutView: NSView, PaxResizableReadout {
  var onReadoutResize: (() -> Void)?
  private let progress: PaxRouteAlertReadout
  private let monitor: RouteUsageMonitor
  private let id: String
  private let context: PresentationContext
  private let content: PaxUsageReadout
  private var task: Task<Void, Never>?
  private var page: RouteUsagePage?
  private var outcome: RouteAlertProgressPresentation.Outcome = .empty
  private var selectedScope = 0
  private var loadStatus: String

  init(monitor: RouteUsageMonitor, id: String, name: String, context: PresentationContext) {
    self.monitor = monitor
    self.id = id
    self.context = context
    loadStatus = context.text("routes.usage_loading")
    progress = PaxRouteAlertReadout()
    content = PaxUsageReadout(title: name, progress: progress)
    super.init(frame: .zero)
    content.translatesAutoresizingMaskIntoConstraints = false
    addSubview(content)
    NSLayoutConstraint.activate([
      content.leadingAnchor.constraint(equalTo: leadingAnchor),
      content.trailingAnchor.constraint(equalTo: trailingAnchor),
      content.topAnchor.constraint(equalTo: topAnchor),
      content.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
    content.onSelectScope = { [weak self] index in
      self?.selectedScope = index
      self?.render()
    }
    progress.onResize = { [weak self] in self?.onReadoutResize?() }
    progress.apply(focus: nil, pills: [], note: loadStatus)
    render()
  }
  isolated deinit { task?.cancel() }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    task?.cancel()
    task = nil
    guard window != nil else { return }
    task = Task { [weak self] in
      while !Task.isCancelled {
        await self?.refresh()
        do { try await Task.sleep(for: .seconds(5)) } catch { return }
        guard self?.window?.isVisible == true else { return }
      }
    }
  }

  private func refresh() async {
    do {
      let page = try await monitor.breakdown(id)
      guard !Task.isCancelled else { return }
      self.page = page
      let from = page.from.map(TrafficFormatting.time) ?? "—"
      let until = page.sampledAt.map(TrafficFormatting.time) ?? "—"
      loadStatus =
        context.text("routes.usage_range", ["from": from, "until": until])
        + (page.partial ? " · " + context.text("routes.usage_partial") : "")
    } catch {
      guard !Task.isCancelled else { return }
      page = nil
      loadStatus = context.text(
        "routes.usage_failed", ["error": ProductErrorPresentation.display(error)])
    }
    outcome = RouteAlertProgressPresentation.apply(
      page?.alertProgress, to: progress, context: context,
      unavailable: context.text("route_progress.unavailable"))
    render()
  }

  private func render() {
    let hasFocusScope = outcome.focusSeconds > 0
    let useFocus = hasFocusScope && selectedScope == 0
    let rows: [RouteUsageRank]
    let totalBytes: UInt64
    let direction: String
    let rankingTitle: String
    let scopes: [String]

    if useFocus, let page {
      rows = page.alertProgress?.focusApplications ?? []
      direction = outcome.focusDirection
      totalBytes = max(
        outcome.focusUsedBytes, rows.reduce(0) { $0 + bytes(for: $1, direction: direction) })
      let windowName = context.text("alerts.window." + String(outcome.focusSeconds))
      rankingTitle = context.text("routes.usage_drivers_window", ["window": windowName])
      scopes = [
        context.text("routes.usage_scope_short." + String(outcome.focusSeconds)),
        context.text("routes.usage_scope_today"),
      ]
    } else {
      rows = page?.applications ?? []
      direction = ""
      totalBytes = page.map { $0.upload + $0.download } ?? 0
      rankingTitle = context.text("routes.usage_drivers_today")
      scopes =
        hasFocusScope
        ? [
          context.text("routes.usage_scope_short." + String(outcome.focusSeconds)),
          context.text("routes.usage_scope_today"),
        ] : []
    }

    let mapped: [PaxUsageReadout.Rank] = rows.map { row in
      let value = bytes(for: row, direction: direction)
      let shareFraction = totalBytes == 0 ? 0 : Double(value) / Double(totalBytes)
      let shareText = shareFraction.formatted(.percent.precision(.fractionLength(1)))
      let domainParts = row.domains.map { dom in
        let domName =
          dom.id == "target:unknown" ? context.text("routes.usage_target_unknown") : dom.name
        let domBytes = bytes(upload: dom.upload, download: dom.download, direction: direction)
        return domName + " " + TrafficFormatting.bytes(domBytes)
      }
      let domainsText = domainParts.joined(separator: " · ")
      let domainsTooltip = row.domains.map { dom in
        let domName =
          dom.id == "target:unknown" ? context.text("routes.usage_target_unknown") : dom.name
        return
          "\(domName)  ↑ \(TrafficFormatting.bytes(dom.upload))  ↓ \(TrafficFormatting.bytes(dom.download))"
      }.joined(separator: "\n")
      return PaxUsageReadout.Rank(
        id: row.id,
        name: row.name,
        bytes: TrafficFormatting.bytes(value),
        share: shareText,
        shareFraction: shareFraction,
        domainsText: domainsText,
        domainsTooltip: domainsTooltip,
        accentTone: outcome.tone)
    }

    let updated =
      page?.sampledAt.map {
        context.text("routes.usage_updated", ["time": TrafficFormatting.time($0)])
      } ?? ""
    let footer =
      page == nil ? loadStatus : loadStatus + " · " + context.text("route_progress.ruler_note")
    content.apply(
      updated: updated,
      rankingTitle: rankingTitle,
      scopes: scopes,
      selectedScope: selectedScope,
      rows: mapped,
      emptyText: page == nil ? loadStatus : context.text("routes.usage_empty"),
      status: footer)
    onReadoutResize?()
  }

  private func bytes(for rank: RouteUsageRank, direction: String) -> UInt64 {
    bytes(upload: rank.upload, download: rank.download, direction: direction)
  }

  private func bytes(upload: UInt64, download: UInt64, direction: String) -> UInt64 {
    switch direction {
    case "upload": upload
    case "download": download
    default: upload + download
    }
  }
}
