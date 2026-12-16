import Foundation
import Observation
import PaxClient

/// Owns the date-window summary and one retained cache trajectory.
/// Watch supplies invalidation; PaxRefresh supplies scheduling.
@MainActor @Observable public final class AISessionStore {
  public typealias Query =
    @Sendable (Date, Date, [AISessionKey], Range<Date>?) async throws -> AISessionAnalysis
  public private(set) var current: AISessionAnalysis?
  public private(set) var detail: AISessionAnalysis?
  public private(set) var fullRetained: AISessionAnalysis?
  public private(set) var selected: [AISessionKey] = []
  public private(set) var loading = false
  public private(set) var error: String?
  public private(set) var supported = true
  public private(set) var limitsSupported = true
  public private(set) var cacheBandsSupported = true
  public private(set) var contextSupported = true
  public private(set) var catalogSupported = true
  public let catalog: AISessionCatalogStore
  private let usesCatalog: Bool
  private let query: Query
  private var active = false
  private var connected = true
  private var range: Range<Date>?
  private var comparisonRange: Range<Date>?
  private var task: Task<Void, Never>?
  private var detailTask: Task<Void, Never>?
  private var retainedTask: Task<Void, Never>?
  private var token = 0
  private var detailToken = 0
  private var retainedToken = 0
  private var retainedRevision: (UInt64, UInt64)?
  private struct RangeCacheKey: Hashable {
    let from: Date
    let to: Date
    let compFrom: Date?
    let compTo: Date?
  }
  private var rangeCache: [RangeCacheKey: AISessionAnalysis] = [:]
  private var observed = AIUsageCollectionState()
  public init(query: @escaping Query, catalog: AISessionCatalogStore, usesCatalog: Bool = true) {
    self.query = query
    self.catalog = catalog
    self.usesCatalog = usesCatalog
  }
  public func select(range: Range<Date>, comparison: Range<Date>? = nil) {
    guard self.range != range || comparisonRange != comparison else { return }
    self.range = range
    comparisonRange = comparison
    if usesCatalog { catalog.select(range: range) }
    detail = nil
    let key = RangeCacheKey(
      from: range.lowerBound, to: range.upperBound,
      compFrom: comparison?.lowerBound, compTo: comparison?.upperBound)
    if observed.revision > 0, let cached = rangeCache[key],
      cached.state.revision == observed.revision,
      cached.state.generation == observed.generation
    {
      token += 1
      task?.cancel()
      current = cached
      error = nil
      loading = false
      if active, !selected.isEmpty { refreshDetail() }
      return
    }
    current = nil
    if active { refresh() }
  }
  public func choose(_ keys: [AISessionKey]) {
    guard keys != selected, keys.count <= 1 else { return }
    selected = keys
    if usesCatalog { catalog.select(keys.first) }
    detail = nil
    detailToken += 1
    detailTask?.cancel()
    guard active else { return }
    if current == nil {
      refresh()
    } else if !keys.isEmpty {
      refreshDetail()
    }
  }
  public func setActive(_ value: Bool, fetchNow: Bool = true) {
    guard active != value else { return }
    active = value
    if usesCatalog { catalog.setActive(value && connected && catalogSupported) }
    if value && fetchNow { refresh() }
    if !value {
      token += 1
      detailToken += 1
      retainedToken += 1
      task?.cancel()
      detailTask?.cancel()
      retainedTask?.cancel()
      loading = false
    }
  }
  public func consume(_ update: ConnectionUpdate) {
    switch update {
    case .ready(let hello, let snapshot):
      connected = true
      limitsSupported =
        hello.capabilities.contains("ai.usage.limits.v1")
        && hello.capabilities.contains("ai.usage.limits.summary.v1")
      cacheBandsSupported = hello.capabilities.contains("ai.usage.limits.cache_bands.v1")
      supported = hello.capabilities.contains("ai.usage.sessions.v1")
      contextSupported =
        hello.capabilities.contains("ai.usage.context.v1")
        && hello.capabilities.contains("ai.usage.session_agents.v1")
      catalogSupported =
        hello.capabilities.contains("ai.sessions.catalog.v1")
        && hello.capabilities.contains("ai.sessions.catalog.range.v1")
        && hello.capabilities.contains("ai.sessions.catalog.activity.v1")
      clear()
      observed = snapshot.aiUsage ?? .init()
      if usesCatalog {
        catalog.observe(
          revision: observed.catalogRevision, usageRevision: observed.revision,
          error: observed.catalogError, reset: true)
        catalog.setActive(active && catalogSupported)
      }
    case .events(let events):
      for event in events {
        switch event {
        case .aiUsage(let state): accept(state)
        case .snapshot(let snapshot): if let state = snapshot.aiUsage { accept(state) }
        default: break
        }
      }
    case .connecting, .retrying, .failed, .disconnected:
      connected = false
      if usesCatalog { catalog.setActive(false) }
      token += 1
      detailToken += 1
      retainedToken += 1
      task?.cancel()
      detailTask?.cancel()
      retainedTask?.cancel()
      loading = false
    }
  }
  private func accept(_ state: AIUsageCollectionState) {
    guard state.generation >= observed.generation, state.revision >= observed.revision else {
      return
    }
    if state.generation != observed.generation { clear() }
    if state.revision != observed.revision || state.generation != observed.generation {
      rangeCache.removeAll(keepingCapacity: true)
    }
    observed = state
    if usesCatalog {
      catalog.observe(
        revision: state.catalogRevision, usageRevision: state.revision, error: state.catalogError)
    }
  }
  private func clear() {
    token += 1
    detailToken += 1
    retainedToken += 1
    task?.cancel()
    detailTask?.cancel()
    retainedTask?.cancel()
    current = nil
    detail = nil
    fullRetained = nil
    retainedRevision = nil
    rangeCache.removeAll(keepingCapacity: true)
    loading = false
  }
  /// Fetches (and caches per revision) the full 93-day retained session summary so sessions
  /// spanning multiple days display complete totals regardless of the active date filter.
  public func ensureFullRetained(now: Date) {
    guard active, connected, limitsSupported, supported else { return }
    let state = current?.state ?? observed
    let target = (state.generation, state.revision)
    if fullRetained != nil, let rev = retainedRevision, rev == target { return }
    if retainedTask != nil, let rev = retainedRevision, rev == target { return }
    retainedToken += 1
    retainedTask?.cancel()
    retainedRevision = target
    let ticket = retainedToken
    let cal = Calendar.current
    let tomorrow = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: now)) ?? now
    let from =
      cal.date(byAdding: .day, value: -93, to: tomorrow) ?? now.addingTimeInterval(-93 * 86_400)
    let to = tomorrow
    retainedTask = Task { [weak self] in
      guard let self else { return }
      defer { if self.retainedToken == ticket { self.retainedTask = nil } }
      do {
        let full = try await self.query(from, to, [], nil)
        guard !Task.isCancelled, self.active, self.retainedToken == ticket else { return }
        guard full.state.generation >= self.observed.generation else { return }
        self.fullRetained = full
        self.retainedRevision = (full.state.generation, full.state.revision)
      } catch {
        if self.retainedToken == ticket { self.retainedRevision = nil }
      }
    }
  }
  public func refresh() {
    guard active, connected, let range else { return }
    guard limitsSupported else {
      error = "后台不支持会话上限分析，请更新后台"
      return
    }
    guard supported else {
      error = "后台不支持会话分析，请更新后台"
      return
    }
    if usesCatalog && catalogSupported { catalog.refresh() }
    guard catalogSupported else {
      error = "后台不支持原生会话目录，请更新后台"
      return
    }
    token += 1
    detailToken += 1
    task?.cancel()
    detailTask?.cancel()
    let ticket = token
    loading = current == nil
    error = nil
    let selected = self.selected
    let comparison = comparisonRange
    task = Task { [weak self] in
      guard let self else { return }
      defer { if self.token == ticket { self.loading = false } }
      do {
        let now: AISessionAnalysis
        let full: AISessionAnalysis?
        if selected.isEmpty {
          now = try await self.query(range.lowerBound, range.upperBound, [], comparison)
          full = nil
        } else {
          async let summaryRead = self.query(range.lowerBound, range.upperBound, [], comparison)
          async let detailRead = self.query(
            range.lowerBound, range.upperBound, selected, comparison)
          now = try await summaryRead
          full = try await detailRead
        }
        guard !Task.isCancelled, self.active, self.token == ticket else { return }
        // Watch invalidates for the next scheduled read; it may lead this consistent
        // snapshot. Only a generation change makes the returned data unsafe to retain.
        guard full.map({ $0.state.generation == now.state.generation }) ?? true,
          now.state.generation >= self.observed.generation
        else {
          throw ClientError.unavailable
        }
        self.current = now
        self.detail = full
        self.selected = selected
        if now.state.revision > 0, now.state.errorCode.isEmpty {
          let cacheKey = RangeCacheKey(
            from: range.lowerBound, to: range.upperBound,
            compFrom: comparison?.lowerBound, compTo: comparison?.upperBound)
          if self.rangeCache[cacheKey] == nil && self.rangeCache.count >= 6 {
            self.rangeCache.removeAll(keepingCapacity: true)
          }
          self.rangeCache[cacheKey] = now
        }
        self.error = now.state.errorCode.isEmpty ? nil : "本地用量采集不可用"
      } catch {
        guard self.token == ticket, !Task.isCancelled else { return }
        self.error = "会话分析读取失败，请重试"
      }
    }
  }
  private func refreshDetail() {
    guard active, connected, let range, limitsSupported, supported, catalogSupported else { return }
    let keys = self.selected
    guard !keys.isEmpty else { return }
    detailToken += 1
    detailTask?.cancel()
    let ticket = detailToken
    let comparison = comparisonRange
    detailTask = Task { [weak self] in
      guard let self else { return }
      do {
        let full = try await self.query(range.lowerBound, range.upperBound, keys, comparison)
        guard !Task.isCancelled, self.active, self.detailToken == ticket, self.selected == keys
        else { return }
        if let cur = self.current, full.state.generation != cur.state.generation {
          self.refresh()
          return
        }
        guard full.state.generation >= self.observed.generation else {
          throw ClientError.unavailable
        }
        self.detail = full
        self.error = full.state.errorCode.isEmpty ? nil : "本地用量采集不可用"
      } catch {
        guard self.detailToken == ticket, !Task.isCancelled else { return }
        self.error = "会话分析读取失败，请重试"
      }
    }
  }
  public var rounds: [AISessionRound] {
    guard let primary = selected.first else { return [] }
    return AISessionRound.group(detail?.rows.filter { $0.key == primary } ?? [])
  }
}

/// One user turn can have several model/effort contributions. Unknown turns are excluded
/// from round curves and denominators, while their amounts remain in session summaries.
public struct AISessionRound: Equatable, Sendable {
  public let id: String
  public let rows: [AISessionRow]
  public var totals: AIUsageTotals { rows.reduce(into: AIUsageTotals()) { $0.add($1.totals) } }
  public var at: Date { rows.map(\.at).min() ?? .distantPast }
  public var complete: Bool { rows.allSatisfy(\.complete) }
  public var compressed: Bool { rows.contains(where: \.compressed) }
  public static func group(_ rows: [AISessionRow]) -> [Self] {
    Dictionary(grouping: rows.filter { !$0.turn.isEmpty }, by: \.turn).map {
      Self(id: $0.key, rows: $0.value)
    }
    .sorted { $0.at == $1.at ? $0.id < $1.id : $0.at < $1.at }
  }
}
