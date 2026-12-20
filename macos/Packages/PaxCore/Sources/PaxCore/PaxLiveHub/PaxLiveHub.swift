import Foundation
import Observation
import PaxClient

/// Monotonic 1Hz-to-SQLite bridge anchor preventing 5-second `byteBucket` flush lag from
/// swallowing live `pax-core` byte deltas on unrelated WAL commits (zero freeze, zero snap-back,
/// zero double-count).
public struct PaxLiveCounterAnchor: Equatable, Sendable {
  public private(set) var session: String
  public private(set) var anchorDBUp: UInt64
  public private(set) var anchorDBDown: UInt64
  public private(set) var anchorHubUp: UInt64
  public private(set) var anchorHubDown: UInt64
  public private(set) var lastProjectedUp: UInt64
  public private(set) var lastProjectedDown: UInt64

  public init(
    session: String = "", dbUp: UInt64, dbDown: UInt64, hubUp: UInt64, hubDown: UInt64
  ) {
    self.session = session
    self.anchorDBUp = dbUp
    self.anchorDBDown = dbDown
    self.anchorHubUp = hubUp
    self.anchorHubDown = hubDown
    self.lastProjectedUp = dbUp
    self.lastProjectedDown = dbDown
  }

  /// Projects real-time cumulative bytes from `db` + current `pax-core` monotonic counter.
  public mutating func project(
    session nextSession: String = "",
    dbUp: UInt64, dbDown: UInt64, hubUp: UInt64, hubDown: UInt64
  ) -> (up: UInt64, down: UInt64) {
    if !nextSession.isEmpty && !session.isEmpty && nextSession != session {
      session = nextSession
      anchorDBUp = max(dbUp, lastProjectedUp)
      anchorDBDown = max(dbDown, lastProjectedDown)
      anchorHubUp = hubUp
      anchorHubDown = hubDown
    } else {
      if session.isEmpty && !nextSession.isEmpty {
        session = nextSession
      }
      if hubUp < anchorHubUp {
        anchorDBUp = max(dbUp, lastProjectedUp)
        anchorHubUp = 0
      }
      if hubDown < anchorHubDown {
        anchorDBDown = max(dbDown, lastProjectedDown)
        anchorHubDown = 0
      }
    }
    let projUp = anchorDBUp &+ (hubUp - anchorHubUp)
    let projDown = anchorDBDown &+ (hubDown - anchorHubDown)
    if dbUp > projUp {
      anchorDBUp = dbUp
      anchorHubUp = hubUp
    }
    if dbDown > projDown {
      anchorDBDown = dbDown
      anchorHubDown = hubDown
    }
    lastProjectedUp = max(lastProjectedUp, max(dbUp, projUp))
    lastProjectedDown = max(lastProjectedDown, max(dbDown, projDown))
    return (lastProjectedUp, lastProjectedDown)
  }
}

/// Process-scoped, zero-flash real-time telemetry hub fed by `4KB live.shm` (preferred)
/// and fallback raw UDS frames from unified `pax-engine`.
///
/// Survives tab switches and transient proxy toggles so Dashboard, Traffic, and Logs
/// receive 1Hz speed/connections and 250ms coalesced connection/log events with 0 relay hops.
@MainActor @Observable
public final class PaxLiveHub {
  public static let shared = PaxLiveHub()
  public static let defaultSocketPath = "/private/var/run/pax-core/core-frame.sock"

  private enum MsgType {
    static let subscribeLive: UInt16 = 12
    static let liveTick: UInt16 = 101
    static let liveObservations: UInt16 = 102
  }

  public struct RouteCounterPayload: Decodable, Sendable, Equatable {
    public let up: UInt64
    public let down: UInt64
    public init(up: UInt64, down: UInt64) {
      self.up = up
      self.down = down
    }
  }

  public struct LiveTickPayload: Decodable, Sendable {
    public let at_ms: Int64
    public let session: String?
    public let status: String
    public let selected_tag: String?
    public let up_total: UInt64
    public let down_total: UInt64
    public let proxy_up: UInt64?
    public let proxy_down: UInt64?
    public let direct_up: UInt64?
    public let direct_down: UInt64?
    public let up_bps: UInt64
    public let down_bps: UInt64
    public let active_conns: UInt64
    public let conns_known: Bool
    public let routes: [String: RouteCounterPayload]?

    public init(
      at_ms: Int64, session: String? = nil, status: String, selected_tag: String?,
      up_total: UInt64, down_total: UInt64,
      proxy_up: UInt64? = nil, proxy_down: UInt64? = nil,
      direct_up: UInt64? = nil, direct_down: UInt64? = nil,
      up_bps: UInt64, down_bps: UInt64, active_conns: UInt64, conns_known: Bool,
      routes: [String: RouteCounterPayload]? = nil
    ) {
      self.at_ms = at_ms
      self.session = session
      self.status = status
      self.selected_tag = selected_tag
      self.up_total = up_total
      self.down_total = down_total
      self.proxy_up = proxy_up
      self.proxy_down = proxy_down
      self.direct_up = direct_up
      self.direct_down = direct_down
      self.up_bps = up_bps
      self.down_bps = down_bps
      self.active_conns = active_conns
      self.conns_known = conns_known
      self.routes = routes
    }
  }

  public struct LiveObservationPayload: Decodable, Sendable {
    public let session: String?
    public let seq: UInt64
    public let at_ns: Int64
    public let kind: String
    public let level: String?
    public let code: String?
    public let flow_key: String?
    public let app_id: String?
    public let app: String?
    public let process: String?
    public let domain: String?
    public let ip: String?
    public let port: UInt32?
    public let transport: String?
    public let route_id: String?
    public let route_name: String?
    public let direction: String?
    public let rule: String?
    public let rule_source: String?
    public let purpose: String?
    public let up: UInt64?
    public let down: UInt64?
    public let lat_ms: UInt64?
    public let lat_known: Bool?
    public let failure: String?
    public let raw: String?
  }

  public struct LiveObservationBatchPayload: Decodable, Sendable {
    public let session: String?
    public let high_water: UInt64
    public let items: [LiveObservationPayload]
  }

  public private(set) var connected = false
  public private(set) var session = ""
  public private(set) var serviceStatus = ""
  public private(set) var selectedTag = ""
  public private(set) var currentUploadBps: Double = 0
  public private(set) var currentDownloadBps: Double = 0
  public private(set) var peakUploadBps: Double = 0
  public private(set) var peakDownloadBps: Double = 0
  public private(set) var uploadSpeedHistory: [Double] = []
  public private(set) var downloadSpeedHistory: [Double] = []
  public private(set) var activeConnections: UInt64 = 0
  public private(set) var connectionsKnown = false
  public private(set) var cumulativeUpload: UInt64 = 0
  public private(set) var cumulativeDownload: UInt64 = 0
  public private(set) var cumulativeProxyUpload: UInt64 = 0
  public private(set) var cumulativeProxyDownload: UInt64 = 0
  public private(set) var cumulativeDirectUpload: UInt64 = 0
  public private(set) var cumulativeDirectDownload: UInt64 = 0
  public private(set) var hasSplitCounters = false
  /// Per-outbound-tag cumulative bytes pushed at 1Hz from `pax-core` (primary + rule-matched routes).
  @ObservationIgnored public private(set) var routeCountersByTag: [String: (up: UInt64, down: UInt64)] = [:]
  public private(set) var tickRevision: UInt64 = 0
  public private(set) var liveLogRevision: UInt64 = 0

  /// Newest-first ring of up to 500 live `LogRecord`s pushed directly from `pax-core`.
  @ObservationIgnored public private(set) var liveLogRing: [LogRecord] = []

  /// Direct fan-out callback for `LogsWorkbenchStore` to merge 250ms live batches in O(1).
  @ObservationIgnored public var onLiveLogRecords: (@MainActor ([LogRecord]) -> Void)?

  @ObservationIgnored private let socketPath: String
  @ObservationIgnored internal let liveShmPath: String?
  @ObservationIgnored internal var liveShmReader: PaxLiveShmReader?
  @ObservationIgnored internal var shmLoopTask: Task<Void, Never>?
  @ObservationIgnored internal var shmActive = false
  @ObservationIgnored private var client: PaxFrameClient?
  @ObservationIgnored private var reconnectTask: Task<Void, Never>?
  @ObservationIgnored internal var started = false
  @ObservationIgnored private var seenFlowKeys: [String: Int] = [:]

  public init(
    socketPath: String = PaxLiveHub.defaultSocketPath,
    liveShmPath: String? = PaxDataDirectory.rootURL()?.appendingPathComponent("run/live.shm").path
  ) {
    self.socketPath = socketPath
    self.liveShmPath = liveShmPath
  }

  /// Starts live scalar telemetry: prefers 4 KiB Seqlock `live.shm` (~15 ns zero-syscall read)
  /// and transparently falls back to `core-frame.sock` when `live.shm` is absent.
  public func start() {
    guard !started else { return }
    started = true
    if startLiveShmLoopIfAvailable() {
      return
    }
    scheduleConnect(immediate: true)
  }

  public func stop() {
    started = false
    stopLiveShmLoop()
    reconnectTask?.cancel()
    reconnectTask = nil
    let active = client
    client = nil
    connected = false
    if let active {
      Task { await active.close() }
    }
  }

  internal func markShmConnected(_ value: Bool) {
    connected = value
  }

  internal func fallbackToSocketFromShm() {
    guard started, client == nil else { return }
    connected = false
    scheduleConnect(immediate: true)
  }

  private func scheduleConnect(immediate: Bool) {
    reconnectTask?.cancel()
    reconnectTask = Task { [weak self] in
      if !immediate {
        try? await Task.sleep(for: .seconds(2))
      }
      guard let self, !Task.isCancelled, self.started else { return }
      await self.connectOnce()
    }
  }

  /// Attempts an immediate attach to `4KB live.shm` (e.g. right after unprivileged→root handover).
  public func ensureLiveShmAttached() {
    guard started, !shmActive else { return }
    if startLiveShmLoopIfAvailable() {
      reconnectTask?.cancel()
      reconnectTask = nil
    }
  }

  private func connectOnce() async {
    guard started, client == nil else { return }
    if startLiveShmLoopIfAvailable() {
      return
    }
    do {
      let frameClient = try PaxFrameClient(
        socketPath: socketPath,
        onPush: { [weak self] msgType, data in
          Task { @MainActor [weak self] in
            self?.handlePush(msgType: msgType, data: data)
          }
        },
        onDisconnect: { [weak self] in
          Task { @MainActor [weak self] in
            self?.handleDisconnect()
          }
        }
      )
      self.client = frameClient
      // Subscribe strictly to Channel A 1Hz LiveTick scalar frames (bit 0 = 0x01).
      // Grouped business views (Logs / Traffic) read single-source SQLite WAL via PaxStorageWatcher.
      _ = try await frameClient.call(
        msgType: MsgType.subscribeLive, payload: Data([0x01]), timeout: .seconds(2))
      self.connected = true
    } catch {
      if let c = self.client {
        self.client = nil
        await c.close()
      }
      self.connected = false
      if started { scheduleConnect(immediate: false) }
    }
  }

  private func handleDisconnect() {
    // Preserve last-known-good speed, history, and liveLogRing across transient core restarts.
    client = nil
    connected = false
    if started { scheduleConnect(immediate: false) }
  }

  private func handlePush(msgType: UInt16, data: Data) {
    let decoder = JSONDecoder()
    switch msgType {
    case MsgType.liveTick:
      guard let tick = try? decoder.decode(LiveTickPayload.self, from: data) else { return }
      applyLiveTick(tick)
    case MsgType.liveObservations:
      guard let batch = try? decoder.decode(LiveObservationBatchPayload.self, from: data),
        !batch.items.isEmpty
      else { return }
      applyLiveObservations(batch)
    default:
      break
    }
  }

  /// Applies a 1Hz LiveTick frame without flashing to zero during transient proxy switches.
  public func applyLiveTick(_ tick: LiveTickPayload) {
    if let s = tick.session, !s.isEmpty { session = s }
    serviceStatus = tick.status
    if let tag = tick.selected_tag, !tag.isEmpty { selectedTag = tag }
    cumulativeUpload = tick.up_total
    cumulativeDownload = tick.down_total
    if tick.proxy_up != nil || tick.proxy_down != nil || tick.direct_up != nil || tick.direct_down != nil {
      hasSplitCounters = true
      cumulativeProxyUpload = tick.proxy_up ?? 0
      cumulativeProxyDownload = tick.proxy_down ?? 0
      cumulativeDirectUpload = tick.direct_up ?? 0
      cumulativeDirectDownload = tick.direct_down ?? 0
    } else if tick.status == "STOPPED" || tick.status == "IDLE" {
      cumulativeProxyUpload = 0
      cumulativeProxyDownload = 0
      cumulativeDirectUpload = 0
      cumulativeDirectDownload = 0
    }
    activeConnections = tick.active_conns
    connectionsKnown = tick.conns_known
    if let routes = tick.routes {
      var next: [String: (up: UInt64, down: UInt64)] = Dictionary(minimumCapacity: routes.count)
      for (tag, counter) in routes {
        next[tag] = (counter.up, counter.down)
      }
      routeCountersByTag = next
    } else if tick.status == "STOPPED" || tick.status == "IDLE" {
      routeCountersByTag.removeAll(keepingCapacity: true)
    }

    let running = tick.status == "STARTED"
    if running {
      let rawUp = Double(tick.up_bps)
      let rawDn = Double(tick.down_bps)
      let smoothUp = currentUploadBps > 0 ? (rawUp * 0.65 + currentUploadBps * 0.35) : rawUp
      let smoothDn = currentDownloadBps > 0 ? (rawDn * 0.65 + currentDownloadBps * 0.35) : rawDn
      // Preserve any real non-zero byte activity so low-bandwidth heartbeats stay visible.
      currentUploadBps = (rawUp == 0 && smoothUp < 10) ? 0 : max(rawUp, smoothUp)
      currentDownloadBps = (rawDn == 0 && smoothDn < 10) ? 0 : max(rawDn, smoothDn)
      peakUploadBps = max(peakUploadBps, currentUploadBps)
      peakDownloadBps = max(peakDownloadBps, currentDownloadBps)
    } else if tick.status == "STOPPED" || tick.status == "IDLE" {
      currentUploadBps = 0
      currentDownloadBps = 0
    }
    uploadSpeedHistory.append(currentUploadBps)
    if uploadSpeedHistory.count > 60 { uploadSpeedHistory.removeFirst() }
    downloadSpeedHistory.append(currentDownloadBps)
    if downloadSpeedHistory.count > 60 { downloadSpeedHistory.removeFirst() }
    tickRevision &+= 1
  }

  /// Converts a 250ms observation batch from `pax-core` into classified live `LogRecord`s.
  /// Business traffic aggregation stays strictly in Go's single-writer SQLite WAL (`traffic.db`).
  public func applyLiveObservations(_ batch: LiveObservationBatchPayload) {
    var deltaRecords: [LogRecord] = []
    deltaRecords.reserveCapacity(batch.items.count)

    for item in batch.items {
      let at = Date(timeIntervalSince1970: Double(item.at_ns) / 1_000_000_000)
      let rec = Self.makeLogRecord(from: item, at: at)
      deltaRecords.append(rec)

      // Upsert into liveLogRing (dedup by recordID).
      if let existingIdx = seenFlowKeys[rec.recordID], existingIdx < liveLogRing.count,
        liveLogRing[existingIdx].recordID == rec.recordID
      {
        liveLogRing[existingIdx] = rec
      } else {
        liveLogRing.insert(rec, at: 0)
        if liveLogRing.count > 500 {
          liveLogRing.removeSubrange(500...)
        }
        rebuildRingIndex()
      }
    }

    if !deltaRecords.isEmpty {
      liveLogRevision &+= 1
      onLiveLogRecords?(deltaRecords)
    }
  }

  private func rebuildRingIndex() {
    seenFlowKeys.removeAll(keepingCapacity: true)
    for (idx, r) in liveLogRing.enumerated() {
      seenFlowKeys[r.recordID] = idx
    }
  }

  public static func makeLogRecord(from item: LiveObservationPayload, at: Date) -> LogRecord {
    var rec = LogRecord()
    let flowKey = item.flow_key ?? ""
    rec.recordID = flowKey.isEmpty ? "live:\(item.seq)" : "access:\(flowKey)"
    rec.eventID = "live:\(item.session ?? ""):\(item.seq)"
    rec.kind = flowKey.isEmpty ? "diagnostic" : "connection"
    rec.firstAt = at
    rec.lastAt = at
    rec.asOf = at
    rec.eventCount = 1
    rec.source = "pax-core"

    switch (item.level ?? "").lowercased() {
    case "error": rec.level = .error
    case "warning", "warn": rec.level = .warning
    default:
      rec.level = (item.failure?.isEmpty == false) ? .error : .info
    }

    switch item.kind {
    case "started": rec.title = "建立连接"
    case "closed":
      rec.title = (item.failure?.isEmpty == false) ? "连接失败" : "连接结束"
    case "failed", "error": rec.title = "连接异常"
    case "dns": rec.title = "域名解析"
    default: rec.title = item.kind.isEmpty ? "实时连接" : item.kind
    }

    if !flowKey.isEmpty || !(item.domain ?? "").isEmpty || !(item.ip ?? "").isEmpty {
      var flow = FlowFact()
      flow.key = flowKey
      flow.applicationID = item.app_id ?? ""
      flow.application = item.app ?? ""
      flow.process = item.process ?? ""
      flow.domain = item.domain ?? ""
      flow.primaryDomain = item.domain ?? ""
      flow.ip = item.ip ?? ""
      flow.port = item.port ?? 0
      flow.transport = item.transport ?? ""
      flow.routeID = item.route_id ?? ""
      flow.routeName = item.route_name ?? ""
      flow.direction = (item.direction?.isEmpty == false) ? item.direction! : "unknown"
      flow.rule = item.rule ?? ""
      flow.ruleSource = item.rule_source ?? ""
      flow.purpose = item.purpose ?? ""
      flow.startedAt = at
      flow.responseKnown = item.lat_known ?? false
      flow.responseMS = item.lat_ms ?? 0
      flow.failure = item.failure ?? ""
      flow.upload = item.up ?? 0
      flow.download = item.down ?? 0
      flow.sourceKind = flow.purpose == "dns" ? "dns" : "app"
      rec.flow = flow

      var metrics = ConnectionMetrics()
      metrics.upload = flow.upload
      metrics.download = flow.download
      metrics.bytesState = (flow.upload > 0 || flow.download > 0) ? "measured" : "unknown"
      metrics.asOf = at
      rec.metrics = metrics

      let effID =
        !flow.applicationID.isEmpty
        ? flow.applicationID
        : (!flow.process.isEmpty ? "process:" + flow.process : flow.application)
      let cls = PaxProcessClassifier.classify(
        objectID: effID, processPath: flow.process, displayName: flow.application)
      if cls.category == .application {
        rec.categoryName = cls.name
        rec.categorySymbol = cls.kind == .app ? "app" : "terminal"
      } else {
        rec.categoryName = flow.purpose == "dns" ? "域名解析" : cls.name
        rec.categorySymbol = "gearshape"
      }
    }
    return rec
  }
}
