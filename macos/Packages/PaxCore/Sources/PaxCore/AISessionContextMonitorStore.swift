import Foundation
import Observation
import PaxClient

/// Reads local `~/.claude/settings*.json` mtime-cached to determine whether main Claude sessions
/// use 1h prompt-cache TTL. Read-only; never writes user CLI configuration.
@MainActor
public enum AISessionClaudeTTLReader {
  private static var cachedMtimes: [String: Date?] = [:]
  private static var cachedMainOneHour = false

  public static func isMainOneHour() -> Bool {
    let home = FileManager.default.homeDirectoryForCurrentUser
    let candidates = [
      home.appendingPathComponent(".claude/settings.local.json"),
      home.appendingPathComponent(".claude/settings.json"),
    ]
    var mtimes: [String: Date?] = [:]
    for url in candidates {
      let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
      mtimes[url.path] = attrs?[.modificationDate] as? Date
    }
    if mtimes == cachedMtimes { return cachedMainOneHour }
    cachedMtimes = mtimes

    var mainOneHour = false
    for url in candidates {
      guard
        let data = try? Data(contentsOf: url),
        let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
      else { continue }
      if let env = obj["env"] as? [String: Any],
        let raw = (env["ANTHROPIC_PROMPT_CACHE_TTL"] ?? env["CLAUDE_CODE_PROMPT_CACHE_TTL"])
          as? String
      {
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if normalized == "1h" || normalized == "60m" || normalized == "3600"
          || normalized == "3600s"
        {
          mainOneHour = true
          break
        }
        if normalized == "5m" || normalized == "300" || normalized == "300s" {
          mainOneHour = false
          break
        }
      }
    }
    cachedMainOneHour = mainOneHour
    return mainOneHour
  }
}

/// Live `@MainActor @Observable` coordinator for session-context monitoring, floating alerts,
/// and independent menu-bar readout. Runs independently of whether the main window is open.
@MainActor @Observable
public final class AISessionContextMonitorStore {
  public typealias Query = @Sendable (Date, Date) async throws -> AISessionAnalysis

  public private(set) var snapshot: AISessionMonitorSnapshot = .empty
  public private(set) var activeAlert: AISessionMonitorTrigger?
  public private(set) var recoveryNotice: AISessionMonitorRecovery?
  public private(set) var connected = false
  public private(set) var supported = false

  public var autoAlertEnabled: Bool {
    didSet {
      guard autoAlertEnabled != oldValue else { return }
      persistBool(autoAlertEnabled, key: Self.autoAlertKey)
      syncMonitorVisibility()
    }
  }
  public var allowFloatingAutoPopup: Bool {
    didSet {
      guard allowFloatingAutoPopup != oldValue else { return }
      persistBool(allowFloatingAutoPopup, key: Self.allowPopupKey)
    }
  }
  public var menuBarMode: AISessionMonitorMenuBarMode {
    didSet {
      guard menuBarMode != oldValue else { return }
      UserDefaults.standard.set(menuBarMode.rawValue, forKey: Self.menuBarModeKey)
    }
  }
  public var showEdgeCapsule: Bool {
    didSet {
      guard showEdgeCapsule != oldValue else { return }
      persistBool(showEdgeCapsule, key: Self.edgeCapsuleKey)
    }
  }

  /// Fired when `autoAlertEnabled` is true and `allowFloatingAutoPopup` is false (Decision 2A).
  public var onDeliverSystemNotification: ((AISessionMonitorTrigger) -> Void)?
  /// Fired when the monitor wants daemon visibility toggled (`ai_context_monitor`).
  public var onMonitorActiveChanged: ((Bool) -> Void)?

  private static let autoAlertKey = "pax.ai.context_monitor.auto_alert"
  private static let allowPopupKey = "pax.ai.context_monitor.allow_popup"
  private static let menuBarModeKey = "pax.ai.context_monitor.menubar_mode"
  private static let edgeCapsuleKey = "pax.ai.context_monitor.edge_capsule"
  private static let mutedKey = "pax.ai.context_monitor.muted_sessions"

  private struct FetchWatermark: Equatable {
    let revision: UInt64
    let generation: UInt64
    let catalogRevision: UInt64
  }

  private let query: Query
  private var engine: AISessionMonitorEngine
  private var observed = AIUsageCollectionState()
  private var lastFetched: FetchWatermark?
  private var fetchTask: Task<Void, Never>?
  private var debounceTask: Task<Void, Never>?
  private var recoveryClearTask: Task<Void, Never>?
  private var token = 0
  private var monitorActive = false

  public init(query: @escaping Query) {
    self.query = query
    let defaults = UserDefaults.standard
    self.autoAlertEnabled =
      defaults.object(forKey: Self.autoAlertKey) == nil
      ? true : defaults.bool(forKey: Self.autoAlertKey)
    self.allowFloatingAutoPopup =
      defaults.object(forKey: Self.allowPopupKey) == nil
      ? true : defaults.bool(forKey: Self.allowPopupKey)
    self.menuBarMode =
      defaults.string(forKey: Self.menuBarModeKey)
      .flatMap(AISessionMonitorMenuBarMode.init(rawValue:)) ?? .onDemand
    self.showEdgeCapsule = defaults.bool(forKey: Self.edgeCapsuleKey)
    let muted = Set(defaults.stringArray(forKey: Self.mutedKey) ?? [])
    self.engine = AISessionMonitorEngine(mutedSessionIDs: muted)
  }

  public convenience init(connection: DaemonConnection) {
    self.init { from, to in
      try await connection.aiSessionAnalysis(from: from, to: to, limitsOnly: true)
    }
  }

  public var shouldMonitorDaemon: Bool {
    connected && supported && (autoAlertEnabled || menuBarMode != .hidden || showEdgeCapsule)
  }

  public func consume(_ update: ConnectionUpdate) {
    switch update {
    case .ready(let hello, let snap):
      connected = true
      supported =
        hello.capabilities.contains("ai.usage.limits.v1")
        && hello.capabilities.contains("ai.usage.limits.summary.v1")
      observed = snap.aiUsage ?? .init()
      lastFetched = nil
      syncMonitorVisibility()
      if supported { refreshNow() }
    case .events(let events):
      for event in events {
        switch event {
        case .aiUsage(let state): accept(state)
        case .snapshot(let snap): if let state = snap.aiUsage { accept(state) }
        default: break
        }
      }
    case .connecting, .retrying, .failed, .disconnected:
      connected = false
      fetchTask?.cancel()
      debounceTask?.cancel()
      syncMonitorVisibility()
    }
  }

  public func refreshNow() {
    guard connected, supported else { return }
    token += 1
    let currentToken = token
    let rev = FetchWatermark(
      revision: observed.revision, generation: observed.generation,
      catalogRevision: observed.catalogRevision)
    fetchTask?.cancel()
    fetchTask = Task { [weak self] in
      guard let self else { return }
      let now = Date()
      let from = Calendar.current.startOfDay(for: now.addingTimeInterval(-6 * 3600))
      let to = now.addingTimeInterval(60)
      do {
        let analysis = try await self.query(from, to)
        guard !Task.isCancelled, self.token == currentToken else { return }
        self.lastFetched = rev
        self.applyAnalysis(analysis, now: Date())
      } catch {
        // Keep last valid snapshot on transient fetch error.
      }
    }
  }

  public func dismissAlert() {
    debounceTask?.cancel()
    activeAlert = nil
  }

  /// Injects isolated demo data for `PAX_MODE=demo` UI review without touching live daemon state.
  public func applyDemoState(
    snapshot: AISessionMonitorSnapshot,
    trigger: AISessionMonitorTrigger? = nil,
    recovery: AISessionMonitorRecovery? = nil
  ) {
    debounceTask?.cancel()
    recoveryClearTask?.cancel()
    self.snapshot = snapshot
    self.activeAlert = trigger
    self.recoveryNotice = recovery
    if recovery != nil {
      recoveryClearTask = Task { [weak self] in
        try? await Task.sleep(for: .seconds(4.5))
        guard !Task.isCancelled else { return }
        self?.recoveryNotice = nil
      }
    }
  }

  public func toggleMute(sessionID: String) {
    let next = !engine.mutedSessionIDs.contains(sessionID)
    engine.setMuted(sessionID, muted: next)
    UserDefaults.standard.set(Array(engine.mutedSessionIDs), forKey: Self.mutedKey)
    if next && activeAlert?.item.id == sessionID {
      activeAlert = nil
    }
    if !snapshot.items.isEmpty {
      let updated = snapshot.items.map { item -> AISessionMonitorItem in
        guard item.id == sessionID else { return item }
        return AISessionMonitorItem(
          id: item.id, key: item.key, cli: item.cli, projectName: item.projectName,
          title: item.title, model: item.model, contextK: item.contextK, limitK: item.limitK,
          doubleTier: item.doubleTier, stepCost: item.stepCost, baseStepCost: item.baseStepCost,
          steps: item.steps, cacheHitPct: item.cacheHitPct, rewriteSpend: item.rewriteSpend,
          savings20USD: item.savings20USD, compactTicketUSD: item.compactTicketUSD,
          paybackSteps: item.paybackSteps, severity: item.severity, badge: item.badge,
          summary: item.summary, action: item.action, isMuted: next, isLatest: item.isLatest,
          isActive: item.isActive, lastActivity: item.lastActivity,
          claudePauseMinutes: item.claudePauseMinutes, compactCount: item.compactCount,
          compactCostUSD: item.compactCostUSD, savedCompactUSD: item.savedCompactUSD,
          recentRecovery: item.recentRecovery)
      }
      rebuildSnapshot(items: updated)
    }
  }

  private func accept(_ state: AIUsageCollectionState) {
    observed = state
    let key = FetchWatermark(
      revision: state.revision, generation: state.generation,
      catalogRevision: state.catalogRevision)
    guard supported, lastFetched != key else { return }
    refreshNow()
  }

  private func applyAnalysis(_ analysis: AISessionAnalysis, now: Date) {
    guard let limits = analysis.limits else { return }
    let claude1h = AISessionClaudeTTLReader.isMainOneHour()
    let snap = AISessionMonitorEvaluator.snapshot(
      limits: limits, claudeMainOneHour: claude1h, mutedIDs: engine.mutedSessionIDs,
      recentRecoveries: engine.recentRecoveries, now: now)
    let prevMuted = engine.mutedSessionIDs
    let outcome = engine.process(snap, autoAlertEnabled: autoAlertEnabled)
    if engine.mutedSessionIDs != prevMuted {
      UserDefaults.standard.set(Array(engine.mutedSessionIDs), forKey: Self.mutedKey)
    }

    if outcome.recovery != nil {
      snapshot = AISessionMonitorEvaluator.snapshot(
        limits: limits, claudeMainOneHour: claude1h, mutedIDs: engine.mutedSessionIDs,
        recentRecoveries: engine.recentRecoveries, now: now)
    } else {
      snapshot = snap
    }

    if let rec = outcome.recovery {
      recoveryNotice = rec
      recoveryClearTask?.cancel()
      recoveryClearTask = Task { [weak self] in
        try? await Task.sleep(for: .seconds(4.5))
        guard !Task.isCancelled else { return }
        self?.recoveryNotice = nil
      }
    }

    if let trigger = outcome.trigger {
      scheduleTrigger(trigger)
    } else if let current = activeAlert,
      let updated = snap.items.first(where: { $0.id == current.item.id })
    {
      if !updated.severity.autoPopupEligible || updated.isMuted {
        activeAlert = nil
      } else {
        activeAlert = AISessionMonitorTrigger(item: updated, isUrgent: current.isUrgent)
      }
    }
  }

  private func scheduleTrigger(_ trigger: AISessionMonitorTrigger) {
    debounceTask?.cancel()
    if trigger.isUrgent {
      deliverTrigger(trigger)
      return
    }
    // Wait 2.5s quiet gap between turns for non-critical approaching alerts.
    debounceTask = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(2500))
      guard !Task.isCancelled, let self else { return }
      self.deliverTrigger(trigger)
    }
  }

  private func deliverTrigger(_ trigger: AISessionMonitorTrigger) {
    guard autoAlertEnabled else { return }
    if allowFloatingAutoPopup {
      activeAlert = trigger
    } else {
      onDeliverSystemNotification?(trigger)
    }
  }

  private func rebuildSnapshot(items: [AISessionMonitorItem]) {
    let riskCount = items.filter {
      !$0.isMuted && ($0.severity == .critical || $0.severity == .warnNear)
    }.count
    let rewriteCount = items.filter { !$0.isMuted && $0.severity == .warnRewrite }.count
    let totalSave20 = items.filter { !$0.isMuted && $0.severity >= .hint && $0.savings20USD >= 1 }
      .reduce(0.0) { $0 + $1.savings20USD }
    let topRisk = items.first { !$0.isMuted && $0.severity.needsAttention }
    let latest = items.first(where: \.isLatest) ?? items.first
    snapshot = AISessionMonitorSnapshot(
      items: items, totalActive: items.count, riskCount: riskCount, rewriteCount: rewriteCount,
      totalSave20USD: totalSave20, topRiskItem: topRisk, latestItem: latest,
      claudeMainOneHour: snapshot.claudeMainOneHour, evaluatedAt: snapshot.evaluatedAt)
  }

  private func syncMonitorVisibility() {
    let next = shouldMonitorDaemon
    guard next != monitorActive else { return }
    monitorActive = next
    onMonitorActiveChanged?(next)
  }

  private func persistBool(_ value: Bool, key: String) {
    UserDefaults.standard.set(value, forKey: key)
  }
}
