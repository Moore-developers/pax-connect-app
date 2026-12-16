import Foundation
import Observation
import PaxClient

/// One batch read for the route catalog; independent of the visible page.
@MainActor @Observable
public final class RouteUsageMonitor {
  public private(set) var overview: RouteUsagePage?
  public private(set) var error: String?
  public private(set) var connected = false
  @ObservationIgnored private var summaryByID: [String: RouteUsageSummary] = [:]
  @ObservationIgnored private var pageVisible = true
  @ObservationIgnored private var lastRefreshAt: Date?
  private let query: (@Sendable (String, String) async throws -> RouteUsagePage)?
  private var task: Task<Void, Never>?
  private var generation: UInt64 = 0
  private var reading = false

  public init(
    query: (@Sendable (String, String) async throws -> RouteUsagePage)?
  ) {
    self.query = query
  }
  isolated deinit { task?.cancel() }

  public func setConnected(_ value: Bool) {
    guard connected != value else { return }
    connected = value
    generation &+= 1
    task?.cancel()
    task = nil
    reading = false
    if !value {
      summaryByID.removeAll(keepingCapacity: false)
      lastRefreshAt = nil
      return
    }
    startPollingIfNeeded()
  }

  /// 控制线路页可见性：离页暂停 30s 后台轮询，回页时若数据已过期（≥30s）立即刷新。
  public func setPageVisible(_ visible: Bool) {
    guard pageVisible != visible else { return }
    pageVisible = visible
    if !visible {
      task?.cancel()
      task = nil
      return
    }
    startPollingIfNeeded()
  }

  private func startPollingIfNeeded() {
    guard connected, pageVisible, query != nil, task == nil else { return }
    let needsImmediate = lastRefreshAt.map { Date().timeIntervalSince($0) >= 30 } ?? true
    task = Task { [weak self] in
      if !needsImmediate {
        do { try await Task.sleep(for: .seconds(30)) } catch { return }
      }
      while !Task.isCancelled {
        await self?.refresh()
        do { try await Task.sleep(for: .seconds(30)) } catch { return }
      }
    }
  }

  public func refresh() async {
    guard connected, !reading, let query else { return }
    let current = generation
    reading = true
    defer { if current == generation { reading = false } }
    do {
      let value = try await query("", "today")
      guard !Task.isCancelled, connected, current == generation else { return }
      if let failure = value.error { throw RoutesStore.DocumentSaveError.rejected(failure) }
      summaryByID = Dictionary(
        value.routes.map { ($0.routeID, $0) }, uniquingKeysWith: { _, latest in latest })
      overview = value
      lastRefreshAt = Date()
      error = nil

    } catch {
      guard !Task.isCancelled, connected, current == generation else { return }
      self.error = ProductErrorPresentation.display(error)
    }
  }

  public func summary(_ id: String) -> RouteUsageSummary? {
    guard overview != nil, connected, error == nil else { return nil }
    return summaryByID[id] ?? .init(routeID: id)
  }
  public func breakdown(_ id: String) async throws -> RouteUsagePage {
    guard connected, let query else { throw RoutesStore.DocumentSaveError.unavailable }
    let current = generation
    let value = try await query(id, "today")
    guard !Task.isCancelled, connected, current == generation else { throw CancellationError() }
    if let failure = value.error { throw RoutesStore.DocumentSaveError.rejected(failure) }
    return value
  }
}
