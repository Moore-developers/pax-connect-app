import AppKit
import PaxCore
import PaxUI

/// 流量页与概览「流量分析」共用的 Style B 浅色旗舰列表（4 列黄金信息流）：
/// 活跃优先 + 按体量降序，左光条活跃态、凸起 3D 路由胶囊、内凹 P50 延迟槽、归一化 3D 体量微条。
@MainActor
final class RoutingTrafficList: NSObject {
  struct Style {
    var scrollMode: PaxDataTable.ScrollMode = .fixedHeader
    var selection: PaxDataTable.Selection = .single
    var identifiers = (application: "routing-traffic", system: "routing-system-services")
    /// 流量页的滚动与选中会冻结实时刷新；概览按固定周期刷新，不冻结。
    var freezesLive = true
    /// 流量页分页追加；概览固定只看前几行，不出现“加载更多”。
    var paging = true
    /// 隐藏的逻辑列（逻辑下标：0 对象、1 路由决策、3 P50 延迟、5 流量体量）。
    var hiddenColumns: Set<Int> = []
    /// 概览「流量分析」：随页面滚动、不选中、不冻结、不分页，4 列黄金信息流。
    static var dashboard: Style {
      Style(
        scrollMode: .page, selection: .none,
        identifiers: (application: "workbench-traffic", system: "workbench-traffic-system"),
        freezesLive: false, paging: false)
    }
  }

  /// 活跃判定窗口：距离参考时间 ≤ 120 秒视为正在活跃。
  static let activeWindowSeconds: TimeInterval = 120

  private static let goldenOrder = [0, 1, 3, 5]
  private static let goldenGrowth: [Int: CGFloat] = [0: 0.34, 1: 0.20, 3: 0.08, 5: 0.38]
  private static let goldenBaseWidth: [Int: CGFloat] = [0: 195, 1: 190, 3: 120, 5: 225]

  private let applicationLogical: [Int]
  private let systemLogical: [Int]
  private(set) var context = PresentationContext.chinese

  private struct DisplayKey: Hashable {
    let revision: UInt64
    let fact: RoutingTrafficCellKey
  }

  let store: RoutingWorkbenchStore
  let table: PaxDataTable
  private var _systemTable: PaxDataTable?
  var systemTable: PaxDataTable {
    if let existing = _systemTable { return existing }
    let created = Self.makeTelemetryTable(style, logical: systemLogical, rounded: true)
    created.setTableIdentifier(style.identifiers.system)
    wire(created, logical: { [systemLogical] in systemLogical[$0] })
    created.setTableAccessibilityLabel(context.text("traffic.table_ax"))
    _systemTable = created
    return created
  }
  var onOpen: ((String) -> Void)?
  var availableRoutes: (() -> [NodeProfile])?
  var onQuickRouteFeedback: ((String) -> Void)?
  let style: Style
  let icons: WorkbenchObjectIcons
  let tooltip: PaxChartTooltipCoordinator
  private let hoverReadout = PaxHoverReadout(
    interactive: false, cardStyle: .standard,
    hoverDelay: 0.14, warmSwitchDelay: 0.05, animatePresentation: true)

  var renderedRows: [PaxCore.TrafficRow] = []
  var renderedRowsByID: [String: PaxCore.TrafficRow] = [:]
  var activeRowIDs: Set<String> = []
  var renderedIdleCount = 0
  var lastCellKeys: [String: [Int: RoutingTrafficCellKey]] = [:]
  var referenceNow: Date = Date()

  private var renderedScope: String?
  private var renderedHasMore = false
  private var renderedHasUnknownFooter = false
  private var renderedLoadingMore = false
  private var renderedMinimumRows = 0
  private var renderedEmptyMessage = ""
  private var renderedSlotIDs: [String] = []

  weak var loadMoreButton: NSButton?
  weak var endOfListLabel: NSTextField?
  weak var idleSectionBandView: TelemetrySectionBandView?
  weak var unknownFooterView: TelemetryUnknownFooterView?

  private var atTop = true
  private var selectedID: String?
  let reorderGuard = TrafficReorderGuard()
  var quickRouteTask: Task<Void, Never>?
  var quickRouteToken: UInt64 = 0

  var activeTable: PaxDataTable { store.dimension == .system ? systemTable : table }
  var activeColumns: [Int] {
    store.dimension == .system ? systemLogical : applicationLogical
  }

  private var scope: String {
    let tableID =
      store.dimension == .system ? style.identifiers.system : style.identifiers.application
    return
      "\(tableID)-\(store.dimension.rawValue)-\(store.period.rawValue)-\(store.direction.rawValue)-\(store.search)"
  }

  init(
    store: RoutingWorkbenchStore, icons: WorkbenchObjectIcons, tooltip: PaxChartTooltipCoordinator,
    style: Style = Style()
  ) {
    self.store = store
    self.icons = icons
    self.tooltip = tooltip
    self.style = style
    let visible = Self.goldenOrder.filter { !style.hiddenColumns.contains($0) }
    applicationLogical = visible
    systemLogical = visible
    table = Self.makeTelemetryTable(style, logical: visible, rounded: style.scrollMode != .page)
    super.init()
    table.setTableIdentifier(style.identifiers.application)
    wire(table, logical: { [applicationLogical] in applicationLogical[$0] })
    syncTelemetryHeaders()
  }

  private static func makeTelemetryTable(
    _ style: Style, logical: [Int], rounded: Bool
  ) -> PaxDataTable {
    PaxDataTable(
      columns: logical.map { index in
        let inset: CGFloat = (index == 0 || index == 5) ? PaxTheme.Telemetry.cellInset : 10
        return .init(
          "", width: goldenBaseWidth[index] ?? 140,
          growth: goldenGrowth[index] ?? 0.25,
          alignment: .left,
          symbol: nil,
          inset: inset,
          sortable: false,
          contentLayout: .fill)
      },
      metrics: .telemetry(rounded: rounded),
      selection: style.selection, scrollMode: style.scrollMode)
  }

  func applyLanguage(_ context: PresentationContext) {
    self.context = context
    syncTelemetryHeaders()
    let label = context.text("traffic.table_ax")
    table.setTableAccessibilityLabel(label)
    table.refreshVisibleCopy()
    if let systemTable = _systemTable {
      systemTable.setTableAccessibilityLabel(label)
      systemTable.refreshVisibleCopy()
    }
  }

  func syncHeaders() {
    syncTelemetryHeaders()
  }

  var collecting: (() -> Bool)?
  func emptyMessage(unknownSourceBelow: Bool) -> String {
    if let message = store.dataMessage(context: context) { return message }
    if store.telemetry == nil {
      return store.search.isEmpty
        ? context.text("traffic_details.6bb8763839") : context.text("traffic_details.38ada0128c")
    }
    if !store.search.isEmpty || store.direction != .all {
      return context.text("traffic_details.d219ed51b5")
    }
    if store.liveLoading && store.livePage.items.isEmpty {
      return ""
    }
    if collecting?() == false { return context.text("traffic_details.796e394e76") }
    if collecting?() == true && store.livePage.items.isEmpty {
      return context.text("traffic_details.00a9c305c7")
    }
    if store.dimension == .system { return context.text("traffic_details.ae4865a8fb") }
    if store.dimension == .application, unknownSourceBelow, store.livePage.unknownSource != nil {
      return context.text("traffic_details.7b7794e932")
    }
    return context.text("traffic_details.6bb8763839")
  }

  func isRowActive(_ row: PaxCore.TrafficRow, refNow: Date) -> Bool {
    guard let last = row.lastActiveAt, last.timeIntervalSince1970 > 0 else { return false }
    return refNow.timeIntervalSince(last) <= Self.activeWindowSeconds
  }

  /// 活跃优先 + 按体量降序（总流量 → 连接数 → 最近活动 → id）。
  private func ranked(_ items: [PaxCore.TrafficRow], refNow: Date) -> [PaxCore.TrafficRow] {
    items.sorted { a, b in
      let aLive = isRowActive(a, refNow: refNow)
      let bLive = isRowActive(b, refNow: refNow)
      if aLive != bLive { return aLive }
      let lTotal = a.upload &+ a.download
      let rTotal = b.upload &+ b.download
      if lTotal != rTotal { return lTotal > rTotal }
      if a.connections != b.connections { return a.connections > b.connections }
      let lAt = a.lastActiveAt ?? .distantPast
      let rAt = b.lastActiveAt ?? .distantPast
      if lAt != rAt { return lAt > rAt }
      return a.id < b.id
    }
  }

  /// 提交 Store 的当前结果；返回是否需要准备表格结构。
  @discardableResult
  func render(emptyMessage: String, limit: Int = .max, minimumRows: Int = 0) -> Bool {
    syncTelemetryHeaders()
    guard store.telemetry != nil else {
      let demoRows = Array(store.visibleRows.prefix(limit)).sorted { a, b in
        (a.upload &+ a.download) > (b.upload &+ b.download)
      }
      activeRowIDs = Set(demoRows.prefix(max(1, demoRows.count / 2)).map(\.id))
      let actIDs = demoRows.filter { activeRowIDs.contains($0.id) }.map(\.id)
      let idlIDs = demoRows.filter { !activeRowIDs.contains($0.id) }.map(\.id)
      renderedIdleCount = idlIDs.count
      activeTable.apply(
        rows: slots(
          activeIDs: actIDs, idleIDs: idlIDs,
          hasMore: style.paging && !store.livePage.nextCursor.isEmpty,
          unknownSource: nil, minimum: minimumRows),
        emptyMessage: emptyMessage)
      activeTable.refreshRowAppearances()
      syncFooterRowViews(loadingMore: false, rowCount: demoRows.count, idleCount: idlIDs.count)
      return true
    }

    let page = store.livePage
    let refNow: Date = page.asOf.timeIntervalSince1970 > 0 ? page.asOf : Date()
    let filtered =
      store.dimension == .domain
      ? page.items.filter {
        $0.objectID != "target:ip-only" && DomainIconCanonicalizer.canonicalDomain(for: $0.name) != nil
      }
      : page.items
    var sorted =
      store.dimension == .anomaly ? filtered : ranked(filtered, refNow: refNow)
    if store.dimension == .system, let dns = page.dnsSummary, dns.connections > 0,
      !sorted.contains(where: { $0.id == dns.id })
    {
      sorted.insert(dns, at: 0)
    }
    let rawRows = Array(sorted.prefix(limit))
    let hasMore = style.paging && !page.nextCursor.isEmpty
    let loadingMore = hasMore && store.liveLoading
    let scope = self.scope
    let scopeChanged = scope != renderedScope

    let prevActiveIDs = activeRowIDs

    let rows = reorderGuard.stabilize(
      incoming: rawRows, previous: renderedRows, scopeChanged: scopeChanged)

    var nextActiveIDs = Set(rows.filter { isRowActive($0, refNow: refNow) }.map(\.id))
    if store.dimension == .system, let dns = page.dnsSummary, rows.contains(where: { $0.id == dns.id }) {
      nextActiveIDs.insert(dns.id)
    }

    let actIDs = rows.filter { nextActiveIDs.contains($0.id) }.map(\.id)
    let idlIDs = rows.filter { !nextActiveIDs.contains($0.id) }.map(\.id)
    let unknownFooter: PaxCore.TrafficRow? =
      (store.dimension == .application || store.dimension == .anomaly) ? page.unknownSource : nil
    let hasUnknownFooter =
      unknownFooter.map { $0.connections > 0 || ($0.upload &+ $0.download) > 0 } ?? false

    let nextSlots = slots(
      activeIDs: actIDs, idleIDs: idlIDs, hasMore: hasMore,
      unknownSource: hasUnknownFooter ? unknownFooter : nil, minimum: minimumRows)
    let nextSlotIDs = nextSlots.map(\.id)

    let rowsChanged = rows != renderedRows || nextActiveIDs != prevActiveIDs
    let structureChanged =
      scopeChanged || hasMore != renderedHasMore || hasUnknownFooter != renderedHasUnknownFooter
      || minimumRows != renderedMinimumRows || nextSlotIDs != renderedSlotIDs
    let emptyChanged =
      rows.isEmpty && !hasMore && minimumRows == 0 && emptyMessage != renderedEmptyMessage
    let loadingChanged = loadingMore != renderedLoadingMore

    referenceNow = refNow
    activeRowIDs = nextActiveIDs
    renderedIdleCount = idlIDs.count
    renderedRowsByID = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })

    if loadingChanged || rowsChanged || scopeChanged {
      syncFooterRowViews(loadingMore: loadingMore, rowCount: rows.count, idleCount: idlIDs.count)
    }
    guard structureChanged || rowsChanged || emptyChanged || loadingChanged else { return false }

    let table = activeTable
    let hasPlaceholder =
      nextSlotIDs.contains(where: { $0.hasPrefix("placeholder-") })
      || renderedSlotIDs.contains(where: { $0.hasPrefix("placeholder-") })
    let useIdentityMoves =
      structureChanged && !scopeChanged && !renderedRows.isEmpty && !rows.isEmpty && !hasPlaceholder
    let shouldAnimateScope = scopeChanged && renderedScope != nil

    if scopeChanged {
      lastCellKeys.removeAll(keepingCapacity: true)
    }
    if structureChanged || emptyChanged {
      table.apply(
        rows: nextSlots, emptyMessage: emptyMessage, reloading: [],
        reusingVisibleCells: true, animateMoves: useIdentityMoves)
      if shouldAnimateScope {
        table.animateScopeTransition()
      }
    }
    if renderedScope != nil && (!structureChanged || useIdentityMoves) && (scopeChanged || rowsChanged) {
      let columns = activeColumns
      let changes = changedCells(
        in: rows, columns: columns, scopeChanged: scopeChanged,
        previousActiveIDs: prevActiveIDs)
      table.updateCells(changes)
    }
    if nextActiveIDs != prevActiveIDs || structureChanged {
      table.refreshRowAppearances()
    }

    renderedRows = rows
    renderedSlotIDs = nextSlotIDs
    renderedScope = scope
    renderedHasMore = hasMore
    renderedHasUnknownFooter = hasUnknownFooter
    renderedLoadingMore = loadingMore
    renderedMinimumRows = minimumRows
    renderedEmptyMessage = emptyMessage
    syncFooterRowViews(loadingMore: loadingMore, rowCount: rows.count, idleCount: idlIDs.count)
    return structureChanged
  }

  func factForRow(_ id: String) -> PaxCore.TrafficRow? {
    store.liveFact(id: id) ?? renderedRowsByID[id]
  }

  private func cellKey(_ id: String, column: Int) -> RoutingTrafficCellKey? {
    if let cached = lastCellKeys[id]?[column] { return cached }
    guard let fact = factForRow(id) else { return nil }
    let computed = routingTrafficCellKey(
      fact, column: column, dimension: store.dimension,
      isActive: activeRowIDs.contains(id),
      referenceNow: referenceNow, store: store, context: context)
    if let computed {
      lastCellKeys[id, default: [:]][column] = computed
    }
    return computed
  }

  func cell(_ id: String, column: Int, key: RoutingTrafficCellKey? = nil) -> NSView? {
    if isSpecialRow(id) { return NSView() }
    let fact = factForRow(id)
    let fallback: RoutingWorkbenchStore.TrafficRow? =
      fact == nil
      ? (store.telemetry == nil
        ? store.visibleRows.first(where: { $0.id == id }) : store.liveRow(id: id))
      : nil
    return makeRoutingTrafficCell(
      id, column: column, key: key ?? cellKey(id, column: column),
      fact: fact, fallbackRow: fallback,
      isActive: activeRowIDs.contains(id),
      referenceNow: referenceNow, store: store, icons: icons,
      hoverReadout: hoverReadout, context: context,
      renderedFact: { [weak self] rowID in self?.renderedRowsByID[rowID] },
      onInlineQuickRoute: store.dimension == .domain
        ? { [weak self] isDirect in
          self?.applyInlineQuickRoute(rowID: id, destination: isDirect ? .direct : .global)
        } : nil)
  }

  private func wire(_ table: PaxDataTable, logical: @escaping (Int) -> Int) {
    table.cellProvider = { [weak self] id, column in
      guard let self else { return nil }
      let column = logical(column)
      let key = self.cellKey(id, column: column)
      guard let content = self.cell(id, column: column, key: key) else { return nil }
      guard let key else { return content }
      return PaxDataTable.reusableContent(
        content, reuseKey: DisplayKey(revision: self.context.revision, fact: key))
    }
    table.cellUpdater = { [weak self] existing, id, column in
      guard let self else { return false }
      let column = logical(column)
      guard let key = self.cellKey(id, column: column) else { return false }
      let rowsByID = self.renderedRowsByID
      return PaxDataTable.updateContent(
        existing, reusing: DisplayKey(revision: self.context.revision, fact: key),
        updating: {
          updateRoutingTrafficCell(
            $0, id: id, key: key, store: self.store, icons: self.icons, context: self.context,
            renderedFact: { rowID in rowsByID[rowID] })
        },
        makeContent: { self.cell(id, column: column, key: key) ?? NSView() })
    }
    table.rowAppearance = { [weak self] id in
      guard let self else { return .normal }
      if id == Self.idleSectionRowID || id == Self.unknownFooterRowID
        || id == Self.loadMoreRowID || id == Self.endOfListRowID
      {
        return .telemetryBand
      }
      if id.hasPrefix("placeholder-") { return .telemetryIdle }
      return self.activeRowIDs.contains(id) ? .telemetryActive : .telemetryIdle
    }
    table.onHoverChange = { [weak self] hovered in
      guard let self else { return }
      if self.reorderGuard.setPointerHovered(hovered) {
        self.render(emptyMessage: self.renderedEmptyMessage)
      }
    }
    if style.freezesLive {
      table.onScrollPosition = { [weak self] atTop in
        guard let self, self.store.telemetry != nil else { return }
        self.atTop = atTop
        self.updateReading()
      }
      table.onSelect = { [weak self] id in
        guard let self, self.store.telemetry != nil else { return }
        self.selectedID = id
        self.updateReading()
      }
    }
    wireFooterRows(on: table)
    table.menuForRow = { [weak self] id in
      guard let self, !self.isSpecialRow(id) else { return nil }
      let detailTitle = context.text("traffic_details.a748cc074f")
      let item = NSMenuItem(
        title: detailTitle,
        action: #selector(RoutingTrafficList.openContextDetail(_:)),
        keyEquivalent: "")
      item.attributedTitle = Self.menuTitleWithIcon(detailTitle, symbol: "info.circle")
      item.target = self
      item.representedObject = id
      let menu = NSMenu()
      menu.addItem(item)
      self.appendQuickRouteItems(to: menu, rowID: id)
      return menu
    }
    table.heightForRow = { id in
      if id == Self.idleSectionRowID { return PaxTheme.Telemetry.sectionBandHeight }
      if id == Self.unknownFooterRowID || id == Self.loadMoreRowID || id == Self.endOfListRowID {
        return PaxTheme.Telemetry.footerBandHeight
      }
      return PaxTheme.Telemetry.rowHeight
    }
    table.onActivate = { [weak self] id in
      guard let self else { return }
      if id == Self.loadMoreRowID {
        self.store.loadMoreLive()
        return
      }
      if id == Self.unknownFooterRowID, let unknownID = self.store.livePage.unknownSource?.id {
        self.onOpen?(unknownID)
        return
      }
      guard !self.isSpecialRow(id) else { return }
      self.onOpen?(id)
    }
  }

  private func updateReading() {
    if atTop && selectedID == nil { store.resumeLiveStructure() } else { store.liveFrozen = true }
  }

  func closePopovers() {
    hoverReadout.close()
  }

  /// Releases heavy table cell view trees and row caches while the parent page is offscreen.
  /// Lightweight `store.livePage` stays warm so returning repopulates rows synchronously with zero flash.
  func releaseOffscreenRows() {
    hoverReadout.close()
    quickRouteTask?.cancel()
    quickRouteTask = nil
    renderedScope = nil
    renderedHasMore = false
    renderedHasUnknownFooter = false
    renderedLoadingMore = false
    renderedMinimumRows = 0
    renderedEmptyMessage = ""
    renderedSlotIDs.removeAll(keepingCapacity: false)
    renderedRows.removeAll(keepingCapacity: false)
    renderedRowsByID.removeAll(keepingCapacity: false)
    activeRowIDs.removeAll(keepingCapacity: false)
    lastCellKeys.removeAll(keepingCapacity: false)
    table.apply(rows: [], emptyMessage: "")
    _systemTable?.apply(rows: [], emptyMessage: "")
  }

  @objc private func openContextDetail(_ item: NSMenuItem) {
    if let id = item.representedObject as? String { onOpen?(id) }
  }
}
