import Foundation
import PaxCore
import PaxUI

/// Lightweight render-ready cache of the Dashboard's live cards for instant (<80ms)
/// first-frame display with data already present (Scheme B). Never stores secrets or
/// claims an active proxy connection before live Watch confirms.
public struct DashboardWarmSnapshot: Equatable, Codable, Sendable {
  public static let currentVersion = 1
  public var version: Int = Self.currentVersion
  public var capturedAt: Date = Date()
  public var locale: String = "zh-Hans"
  public var route: PaxCurrentRouteModel?
  public var traffic: PaxTodayTrafficModel?
  public var usageTrend: PaxModelTrendModel?
  public var usageRank: PaxModelRankModel?
  public var activity: PaxInsightModel?

  public var hasDisplayableData: Bool {
    route != nil || traffic != nil || usageTrend != nil
  }
}

@MainActor
final class DashboardWarmCache {
  static let shared = DashboardWarmCache()

  private var pending = DashboardWarmSnapshot()
  private var dirty = false
  private var saveTask: Task<Void, Never>?
  private var loadedSnapshot: DashboardWarmSnapshot?
  private var loaded = false

  private static var cacheURL: URL? {
    FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
      .appendingPathComponent("Pax Connect", isDirectory: true)
      .appendingPathComponent("dashboard-warm-v1.json", isDirectory: false)
  }

  /// Synchronously loads today's warm snapshot (<1ms) if it matches the active locale.
  func loadIfToday(context: PresentationContext) -> DashboardWarmSnapshot? {
    if !loaded {
      loaded = true
      guard ProcessInfo.processInfo.environment["PAX_SOCKET"]?.isEmpty != false,
        ProcessInfo.processInfo.environment["PAX_MODE"] != "demo",
        let url = Self.cacheURL,
        let data = try? Data(contentsOf: url, options: .mappedIfSafe),
        let decoded = try? JSONDecoder().decode(DashboardWarmSnapshot.self, from: data),
        decoded.version == DashboardWarmSnapshot.currentVersion,
        Calendar.current.isDateInToday(decoded.capturedAt),
        decoded.hasDisplayableData
      else {
        return nil
      }
      loadedSnapshot = decoded
      pending = decoded
    }
    guard var snapshot = loadedSnapshot, snapshot.locale == context.language.rawValue else {
      return nil
    }
    if var route = snapshot.route {
      // Never claim an active proxy connection before live Watch confirms.
      route.badge = context.text("dashboard.selected_route")
      snapshot.route = route
    }
    return snapshot
  }

  func recordRoute(_ model: PaxCurrentRouteModel, context: PresentationContext) {
    guard !model.name.isEmpty else { return }
    var sanitized = model
    sanitized.badge = context.text("dashboard.selected_route")
    update(locale: context.language.rawValue) { $0.route = sanitized }
  }

  func recordTraffic(_ model: PaxTodayTrafficModel, context: PresentationContext) {
    guard model.upload != "—" || model.download != "—" else { return }
    update(locale: context.language.rawValue) { $0.traffic = model }
  }

  func recordUsage(
    trend: PaxModelTrendModel, rank: PaxModelRankModel, context: PresentationContext
  ) {
    guard trend.empty == nil else { return }
    update(locale: context.language.rawValue) {
      $0.usageTrend = trend
      $0.usageRank = rank
    }
  }

  func recordActivity(_ model: PaxInsightModel, context: PresentationContext) {
    guard !model.updateFailed else { return }
    update(locale: context.language.rawValue) { $0.activity = model }
  }

  private func update(locale: String, _ mutate: (inout DashboardWarmSnapshot) -> Void) {
    guard ProcessInfo.processInfo.environment["PAX_SOCKET"]?.isEmpty != false,
      ProcessInfo.processInfo.environment["PAX_MODE"] != "demo"
    else { return }
    pending.version = DashboardWarmSnapshot.currentVersion
    pending.capturedAt = Date()
    pending.locale = locale
    mutate(&pending)
    dirty = true
    saveTask?.cancel()
    saveTask = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(1500))
      guard !Task.isCancelled else { return }
      self?.flush()
    }
  }

  func flush() {
    guard dirty, let url = Self.cacheURL else { return }
    dirty = false
    saveTask?.cancel()
    saveTask = nil
    let snapshot = pending
    Task.detached(priority: .utility) {
      Self.write(snapshot, to: url)
    }
  }

  func flushSync() {
    guard dirty, let url = Self.cacheURL else { return }
    dirty = false
    saveTask?.cancel()
    saveTask = nil
    Self.write(pending, to: url)
  }

  nonisolated private static func write(_ snapshot: DashboardWarmSnapshot, to url: URL) {
    let dir = url.deletingLastPathComponent()
    try? FileManager.default.createDirectory(
      at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    guard let data = try? JSONEncoder().encode(snapshot) else { return }
    let tmp = dir.appendingPathComponent(".dashboard-warm-\(UUID().uuidString).tmp")
    guard
      FileManager.default.createFile(
        atPath: tmp.path, contents: data, attributes: [.posixPermissions: 0o600])
    else { return }
    _ = try? FileManager.default.replaceItemAt(url, withItemAt: tmp)
  }
}
