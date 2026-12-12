import Foundation
import Observation
import PaxCore

/// One picker retains discovered IPs across networks; supports both physical edge & end-to-end route latency.
@MainActor @Observable final class CFWorkspaceStore {
  private(set) var workspace = CFWorkspace()
  private(set) var busy = false
  private(set) var loading = false
  private(set) var failure: ProductFailure?
  var search = "" { didSet { if search != oldValue { rebuildRows() } } }
  /// Default sort column 1 = Route Latency (with TCP RTT tie-breaker for unvalidated rows).
  private(set) var sortColumn = 1
  private(set) var sortAscending = true
  private(set) var visibleRows: [CFRecord] = []
  private(set) var rows: [CFRecord] = []
  private(set) var displayCount = 0
  private(set) var taskRunning = false
  private(set) var testingIPs: Set<String> = []
  var routeValidating = false
  var routeTestingIPs: Set<String> = []
  private var hasDisplayedSnapshot = false
  var selectedIPs: Set<String> = []
  var selected: String
  private var query: CFWorkspaceQuery
  private let command: @Sendable (MeasurementRequest) async throws -> MeasurementReply
  private let cancel: @Sendable (String) async throws -> Void
  private var generation: UInt64 = 0
  private var refreshSequence: UInt64 = 0
  private var ownedOperation = ""
  private var unconfirmedOperation = ""
  private var testingAction = ""
  private var testingStarted: Date?
  private let locationsEnabled: Bool
  private let pageRefresh: PaxRefresh?
  private var tickWaiter: CheckedContinuation<Void, Never>?
  init(
    query: CFWorkspaceQuery, selected: String, locationsEnabled: Bool = true,
    refresh: PaxRefresh? = nil,
    command: @escaping @Sendable (MeasurementRequest) async throws -> MeasurementReply,
    cancel: @escaping @Sendable (String) async throws -> Void
  ) {
    pageRefresh = refresh
    self.locationsEnabled = locationsEnabled
    self.query = query
    self.selected = selected
    selectedIPs = RouteWorkbenchStore.validIP(selected) ? [selected] : []
    self.command = command
    self.cancel = cancel
  }
  func setSort(column: Int, ascending: Bool) {
    guard (0...3).contains(column), column != sortColumn || ascending != sortAscending else {
      return
    }
    sortColumn = column
    sortAscending = ascending
    rebuildRows()
  }
  private func rebuildRows() {
    var values = matchingRecords()
    values.sort { left, right in
      if sortColumn == 0 {
        let comparison = left.ip.localizedStandardCompare(right.ip)
        return sortAscending ? comparison == .orderedAscending : comparison == .orderedDescending
      }
      let l = metric(left)
      let r = metric(right)
      if l == nil && r == nil {
        // Tie-break unvalidated rows by physical TCP RTT so fastest edge IPs stay near the top.
        let lt = tcpMetric(left)
        let rt = tcpMetric(right)
        if let lt, let rt, lt != rt { return lt < rt }
        if lt != nil && rt == nil { return true }
        if lt == nil && rt != nil { return false }
        return left.ip < right.ip
      }
      if l == nil || r == nil { return l != nil && r == nil }
      if let l, let r, l != r { return sortAscending ? l < r : l > r }
      return left.ip < right.ip
    }
    if rows != values { rows = values }
    rebuildPage()
  }
  private func matchingRecords() -> [CFRecord] {
    let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
    return workspace.records.filter {
      query.isEmpty || $0.ip.localizedCaseInsensitiveContains(query)
        || $0.prefix.localizedCaseInsensitiveContains(query)
        || ($0.location?.city.localizedCaseInsensitiveContains(query) ?? false)
        || ($0.location?.country.localizedCaseInsensitiveContains(query) ?? false)
    }
  }
  private var scanRunning: Bool {
    !workspace.operationID.isEmpty
      && ["scan", "discovery", "precision", "scan_saving"].contains(workspace.phase)
  }
  var hasStaleNetworkRecords: Bool {
    !workspace.currentNetwork.isEmpty && !visibleRows.isEmpty
      && visibleRows.allSatisfy { $0.network != workspace.currentNetwork }
  }
  /// Returns all visible candidates strictly ordered by ascending physical Edge RTT
  /// for A* Best-First Search (since Route RTT >= Edge RTT is an admissible lower bound).
  func edgeOrderedCandidates() -> [(ip: String, edgeMS: Double, colo: String)] {
    visibleRows.compactMap { row -> (String, Double, String)? in
      guard let edge = tcpMetric(row) else { return nil }
      let colo =
        (row.location?.source.isEmpty == false ? row.location!.source : nil)
        ?? (row.prefix.isEmpty ? "unknown" : row.prefix)
      return (row.ip, edge, colo)
    }.sorted { lhs, rhs in
      if lhs.1 != rhs.1 { return lhs.1 < rhs.1 }
      return lhs.0 < rhs.0
    }
  }
  func topDownloadIPs(limit: Int = 20) -> [String] {
    let sorted = visibleRows.sorted { lhs, rhs in
      let lr = routeMetric(lhs)
      let rr = routeMetric(rhs)
      if let lr, let rr, lr != rr { return lr < rr }
      if lr != nil && rr == nil { return true }
      if lr == nil && rr != nil { return false }
      let lt = tcpMetric(lhs) ?? .infinity
      let rt = tcpMetric(rhs) ?? .infinity
      if lt != rt { return lt < rt }
      return lhs.ip < rhs.ip
    }
    return Array(sorted.prefix(limit).map(\.ip))
  }
  func emptyMessage(context: PresentationContext) -> String {
    if !workspace.records.isEmpty && !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && matchingRecords().isEmpty
    {
      return context.text("cf.workspace.empty.no_match")
    }
    if scanRunning { return context.text("cf.workspace.empty.scanning") }
    if workspace.phase == "scan_incomplete" {
      return context.text("cf.workspace.empty.scan_incomplete")
    }
    if workspace.phase == "scan_complete" {
      return context.text("cf.workspace.empty.scan_complete")
    }
    return context.text("cf.workspace.empty.initial")
  }
  private func updateScanRows() {
    let values = matchingRecords()
    let updated = Dictionary(uniqueKeysWithValues: values.map { ($0.ip, $0) })
    let kept = rows.compactMap { updated[$0.ip] }
    let ids = Set(kept.map(\.ip))
    rows = kept + values.filter { !ids.contains($0.ip) }
    rebuildPage()
  }
  private func routeMetric(_ row: CFRecord) -> Double? {
    guard row.validationMatches, row.validation.errorCode.isEmpty else { return nil }
    let v = row.validation.value
    return v > 0 && v.isFinite ? v : nil
  }
  private func tcpMetric(_ row: CFRecord) -> Double? {
    guard row.tcp.errorCode.isEmpty else { return nil }
    let v = row.tcp.value
    return v > 0 && v.isFinite ? v : nil
  }
  private func metric(_ row: CFRecord) -> Double? {
    switch sortColumn {
    case 1: return routeMetric(row)
    case 2: return tcpMetric(row)
    case 3:
      guard row.download.errorCode.isEmpty else { return nil }
      let v = row.download.value
      return v > 0 && v.isFinite ? v : nil
    default: return nil
    }
  }
  private func rebuildPage() {
    let count = rows.count
    if displayCount != count { displayCount = count }
    if visibleRows != rows { visibleRows = rows }
    let validIDs = Set(rows.map(\.ip))
    let keptSelection = selectedIPs.intersection(validIDs)
    if keptSelection != selectedIPs { selectedIPs = keptSelection }
  }
  func open() async {
    await refresh()
    let token = generation
    while token == generation, taskRunning, !Task.isCancelled {
      await nextTick()
      guard !Task.isCancelled else { return }
      await refresh()
    }
  }
  private func nextTick() async {
    try? await Task.sleep(for: .milliseconds(150))
  }
  func releaseTick() {
    tickWaiter?.resume()
    tickWaiter = nil
  }
  func refresh() async {
    let token = generation
    refreshSequence &+= 1
    let requestSequence = refreshSequence
    loading = workspace.currentNetwork.isEmpty && workspace.records.isEmpty
    defer { if token == generation && requestSequence == refreshSequence { loading = false } }
    var request = query
    request.network = ""
    do {
      guard case .workspace(let value) = try await command(.cfWorkspace(request)),
        token == generation, requestSequence == refreshSequence,
        !Task.isCancelled
      else { return }
      let wasRunning = taskRunning
      let wasScanning = scanRunning
      let previousOperation = workspace.operationID
      let recordsChanged =
        workspace.records != value.records || workspace.network != value.network
        || workspace.currentNetwork != value.currentNetwork
      unconfirmedOperation = ""
      if workspace != value { workspace = value }
      let running = !value.operationID.isEmpty
      if taskRunning != running { taskRunning = running }
      if scanRunning {
        if !wasScanning || previousOperation != value.operationID {
          rows = []
          visibleRows = []
        }
        hasDisplayedSnapshot = true
        updateScanRows()
      } else if !hasDisplayedSnapshot
        || !running && (recordsChanged || wasRunning || !testingIPs.isEmpty || rows.isEmpty)
      {
        hasDisplayedSnapshot = true
        if wasScanning || testingAction == "scan" {
          sortColumn = 1
          sortAscending = true
        }
        rebuildRows()
      } else if running {
        if value.phase == "validate_all" {
          rebuildRows()
        } else {
          let updated = Dictionary(uniqueKeysWithValues: value.records.map { ($0.ip, $0) })
          rows = rows.map { updated[$0.ip] ?? $0 }
          visibleRows = visibleRows.map { updated[$0.ip] ?? $0 }
        }
      }
      if !ownedOperation.isEmpty && value.operationID != ownedOperation { testingIPs = [] }
      failure = value.error.flatMap { $0.code == "operation_cancelled" ? nil : .product($0) }
    } catch {
      guard token == generation, requestSequence == refreshSequence,
        !Task.isCancelled
      else { return }
      failure = ProductFailure(error)
      if !workspace.operationID.isEmpty {
        unconfirmedOperation = workspace.operationID
      } else if !ownedOperation.isEmpty {
        unconfirmedOperation = ownedOperation
      }
      workspace.operationID = ""
      taskRunning = false
      busy = false
      testingIPs = []
      testingAction = ""
      testingStarted = nil
    }
  }
  @discardableResult
  func run(_ action: String, ips: [String] = []) async -> Bool {
    guard !busy, !taskRunning else { return false }
    generation &+= 1
    let token = generation
    let ok = await execute(action, ips: ips)
    if ok, locationsEnabled, action != "locate", action != "validate_all", token == generation,
      !Task.isCancelled
    {
      let targets =
        action == "scan"
        ? Array(visibleRows.prefix(50))
        : visibleRows.filter { ips.contains($0.ip) }
      let locations = targets.filter { row in
        guard let location = row.location, let at = location.at else { return true }
        let age = Date().timeIntervalSince(at)
        return !location.errorCode.isEmpty || age < 0 || age >= 86400
      }.map(\.ip)
      if !locations.isEmpty { _ = await execute("locate", ips: locations) }
    }
    if ok, action == "scan", token == generation, !Task.isCancelled {
      let ordered = edgeOrderedCandidates().map(\.ip)
      if !ordered.isEmpty {
        _ = await execute("validate_all", ips: ordered)
      }
    }
    return ok
  }
  private func execute(_ action: String, ips: [String]) async -> Bool {
    busy = true
    testingIPs = Set(ips)
    testingAction = action
    testingStarted = Date()
    if action == "scan" {
      rows = []
      visibleRows = []
      displayCount = 0
      hasDisplayedSnapshot = false
    }
    failure = nil
    let token = generation
    defer {
      if token == generation {
        busy = false
        testingIPs = []
        testingAction = ""
        testingStarted = nil
      }
    }
    do {
      guard case .operation(let id) = try await command(.cfTask(action, ips)) else { return false }
      guard token == generation, !Task.isCancelled else {
        if !id.isEmpty { try? await cancel(id) }
        return false
      }
      ownedOperation = id
      await refresh()
      guard token == generation, !Task.isCancelled else { return false }
      busy = false
      while token == generation, workspace.operationID == id, !Task.isCancelled {
        await nextTick()
        guard !Task.isCancelled else { break }
        await refresh()
      }
      guard token == generation, !Task.isCancelled else { return false }
      if failure == nil { ownedOperation = "" }
      return workspace.error == nil && failure == nil
    } catch {
      if token == generation, !Task.isCancelled {
        failure = ProductFailure(error)
      }
      return false
    }
  }
  func pendingColumn(for row: CFRecord) -> Int? {
    if routeTestingIPs.contains(row.ip) { return 1 }
    guard testingIPs.contains(row.ip), let started = testingStarted else { return nil }
    let column: Int
    let attempted: Date?
    switch testingAction {
    case "validate_all":
      column = 1
      attempted = row.validation.attemptedAt
    case "check", "latency_one":
      column = 2
      attempted = row.tcp.attemptedAt
    case "download", "download_one":
      column = 3
      attempted = row.download.attemptedAt
    case "measure_one":
      column = workspace.phase == "single_download" ? 3 : 2
      attempted = column == 2 ? row.tcp.attemptedAt : row.download.attemptedAt
    case "locate":
      if let location = row.location, location.errorCode.isEmpty, let at = location.at {
        let age = Date().timeIntervalSince(at)
        if age >= 0 && age < 86400 { return nil }
      }
      column = 4
      attempted = row.location?.at
    default: return nil
    }
    if row.network == workspace.currentNetwork || column == 4,
      let attempted, attempted >= started
    {
      return nil
    }
    return column
  }
  var displayedIPs: [String] { visibleRows.map(\.ip) }
  var canStopTask: Bool { taskRunning || !unconfirmedOperation.isEmpty }
  func stop() async {
    let id = workspace.operationID.isEmpty ? unconfirmedOperation : workspace.operationID
    guard !id.isEmpty else { return }
    do {
      try await cancel(id)
      await refresh()
    } catch { failure = ProductFailure(error) }
  }
  func dismiss() {
    generation &+= 1
    releaseTick()
    loading = false
    let id = ownedOperation
    ownedOperation = ""
    if !id.isEmpty { Task { try? await cancel(id) } }
  }
}
