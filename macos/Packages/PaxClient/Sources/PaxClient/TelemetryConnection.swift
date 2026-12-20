import Foundation
import PaxProto

extension DaemonConnection {
  func historyRPC<T: Sendable>(
    _ body:
      @Sendable (PaxFrameService, FrameCallOptions) async throws ->
      T
  ) async throws -> T {
    do {
      return try await withAuthenticatedClient {
        client in
        var options = FrameCallOptions.defaults
        options.timeout = .seconds(5)
        return try await body(PaxFrameService(client), options)
      }
    } catch let error as PaxFrameError {
      let message = error.remoteMessage
      if message.hasPrefix("history_") || message.hasPrefix("icon_")
        || message.hasPrefix("routing_") || message.hasPrefix("fetch_")
        || message.hasPrefix("traffic_alerts_")
        || ["invalid_filter", "settings_conflict", "operation_expired"].contains(message)
      {
        throw ProductError(code: message)
      }
      throw ClientError.classify(error)
    } catch { throw ClientError.classify(error) }
  }
  public func logUpdates(_ q: LogUpdateRequest) async throws -> LogUpdatePage {
    try await historyRPC { service, options in
      LogUpdatePage(
        try await service.queryLogUpdates(
          .with {
            $0.filter = Self.logRequest(q.filter)
            $0.afterSequence = q.afterSequence
            $0.deletionGeneration = q.deletionGeneration
            $0.journalGeneration = q.journalGeneration
            $0.countOnly = q.countOnly
            $0.limit = q.limit
          }, options: options))
    }
  }
  public func recheckCurrentPath(_ requestID: String) async throws -> String {
    try await historyRPC { service, options in
      try await service.recheckCurrentPath(.with { $0.requestID = requestID }, options: options)
        .operationID
    }
  }
  public func queryLogs(_ q: LogFilter) async throws -> HistoryLogPage {
    try await historyRPC { service, options in
      HistoryLogPage(try await service.queryLogs(Self.logRequest(q), options: options))
    }
  }
  public func queryLogObjects(_ q: LogFilter) async throws -> HistoryObjectPage {
    try await historyRPC { service, options in
      HistoryObjectPage(try await service.queryLogObjects(Self.logRequest(q), options: options))
    }
  }
  public func logRecordDetail(_ q: LogDetailFilter) async throws -> HistoryLogDetail {
    try await historyRPC { service, options in
      HistoryLogDetail(
        try await service.getLogDetail(
          .with {
            $0.recordID = q.recordID
            $0.query = Self.logRequest(q.query)
          }, options: options))
    }
  }
  public func logDetail(_ id: String) async throws -> HistoryLogDetail {
    try await historyRPC { service, options in
      HistoryLogDetail(try await service.getLogDetail(.with { $0.eventID = id }, options: options))
    }
  }
  private static func trafficRequest(_ q: TrafficFilter) -> Pax_V1_TrafficQuery {
    .with {
      $0.dimension = q.dimension
      $0.direction = q.direction
      $0.window = q.window
      if let until = q.until {
        $0.until.seconds = Int64(until.timeIntervalSince1970)
        $0.until.nanos = Int32(
          (until.timeIntervalSince1970 - floor(until.timeIntervalSince1970)) * 1_000_000_000)
      }
      $0.search = q.search
      $0.readToken = q.readToken
      $0.cursor = q.cursor
      $0.limit = q.limit
      $0.groupApplications = q.groupApplications
    }
  }
  public func queryTraffic(_ q: TrafficFilter) async throws -> TrafficPage {
    try await historyRPC { service, options in
      TrafficPage(try await service.queryTraffic(Self.trafficRequest(q), options: options))
    }
  }
  public func trafficDetail(_ q: TrafficDetailQuery) async throws -> TrafficDetail {
    try await historyRPC { service, options in
      TrafficDetail(
        try await service.queryTrafficDetail(
          .with {
            $0.groupConnections = q.groupConnections
            $0.targetGroupID = q.targetGroupID
            $0.connectionSearch = q.connectionSearch
            $0.connectionExit = q.connectionExit
            $0.connectionRule = q.connectionRule
            $0.relatedID = q.relatedID
            $0.connectionSort = q.connectionSort
            $0.connectionAscending = q.connectionAscending
            $0.dnsGroupID = q.dnsGroupID
            $0.rowID = q.rowID
            $0.connectionKey = q.connectionKey
            $0.readToken = q.readToken
            $0.cursor = q.cursor
            $0.limit = q.limit
            if let fallback = q.fallbackQuery {
              $0.fallbackQuery = Self.trafficRequest(fallback)
            }
          }, options: options))
    }
  }
  public func clearLogs(_ id: String, at: Date) async throws -> String {
    try await historyRPC { service, options in
      try await service.clearLogs(
        .with {
          $0.operationID = id
          $0.requestedAt.seconds = Int64(at.timeIntervalSince1970)
        }, options: options
      ).operationID
    }
  }
  public func saveLogRetention(_ hours: UInt32, revision: UInt64, id: String, at: Date) async throws
    -> String
  {
    try await historyRPC { service, options in
      try await service.updateSettings(
        .with {
          $0.settings.logRetentionHours = hours
          $0.fieldMask = ["log_retention_hours"]
          $0.expectedRevision = revision
          $0.operationID = id
          $0.requestedAt.seconds = Int64(at.timeIntervalSince1970)
        }, options: options
      ).operationID
    }
  }
  private static func hasCriteria(_ c: LogCriteria) -> Bool {
    !c.kinds.isEmpty || !c.levels.isEmpty || !c.application.isEmpty || !c.domain.isEmpty
      || !c.targetIP.isEmpty || !c.transports.isEmpty || c.port != 0 || !c.directions.isEmpty
      || !c.route.isEmpty || !c.rulePackage.isEmpty || c.minLatencyMS != 0
      || !c.dnsAnswerIP.isEmpty
  }

  static func logRequest(_ q: LogFilter) -> Pax_V1_LogQuery {
    .with {
      $0.scope = q.scope
      $0.quick = q.quick
      if Self.hasCriteria(q.criteria) {
        $0.criteria = .with {
          $0.kinds = q.criteria.kinds
          $0.levels = q.criteria.levels
          $0.application = q.criteria.application
          $0.domain = q.criteria.domain
          $0.domainMode = q.criteria.domainMode
          $0.targetIp = q.criteria.targetIP
          $0.transports = q.criteria.transports
          $0.port = q.criteria.port
          $0.directions = q.criteria.directions
          $0.route = q.criteria.route
          $0.rulePackage = q.criteria.rulePackage
          $0.minLatencyMs = q.criteria.minLatencyMS
          $0.dnsAnswerIp = q.criteria.dnsAnswerIP
        }
      }
      $0.includeDns = q.includeDNS
      $0.view = q.view
      $0.problemID = q.problemID
      $0.connectionKey = q.connectionKey
      $0.dimension = q.dimension
      $0.objectID = q.objectID
      $0.search = q.search
      $0.level = q.level
      $0.routeID = q.routeID
      $0.readToken = q.readToken
      $0.cursor = q.cursor
      $0.limit = q.limit
      $0.applicationWorkbenchPage = q.applicationWorkbenchPage
      $0.recoveryOffset = q.recoveryOffset
      if let from = q.from {
        let secs = floor(from.timeIntervalSince1970)
        $0.from.seconds = Int64(secs)
        $0.from.nanos = Int32((from.timeIntervalSince1970 - secs) * 1_000_000_000)
      }
      if let until = q.until {
        let secs = floor(until.timeIntervalSince1970)
        $0.until.seconds = Int64(secs)
        $0.until.nanos = Int32((until.timeIntervalSince1970 - secs) * 1_000_000_000)
      }
    }
  }
}

extension DaemonConnection {
  public func objectIcon(host: String, fetch: Bool, generation: UInt64) async throws
    -> ObjectIconResult
  {
    try await historyRPC { service, options in
      let response = try await service.queryObjectIcon(
        .with {
          $0.host = host
          $0.fetch = fetch
          $0.logDeletionGeneration = generation
        }, options: options)
      var value = ObjectIconResult()
      value.host = response.host
      value.png = response.png
      value.state = response.state
      value.reason = response.reason
      value.expiresAt = response.hasExpiresAt ? response.expiresAt.date : nil
      value.logDeletionGeneration = response.logDeletionGeneration
      return value
    }
  }

  public func batchObjectIcons(hosts: [String], fetch: Bool, generation: UInt64) async throws
    -> [ObjectIconResult]
  {
    try await historyRPC { service, options in
      let response = try await service.batchQueryObjectIcons(
        .with {
          $0.hosts = hosts
          $0.fetch = fetch
          $0.logDeletionGeneration = generation
        }, options: options)
      return response.items.map { item in
        var value = ObjectIconResult()
        value.host = item.host
        value.png = item.png
        value.state = item.state
        value.reason = item.reason
        value.expiresAt = item.hasExpiresAt ? item.expiresAt.date : nil
        value.logDeletionGeneration = item.logDeletionGeneration
        return value
      }
    }
  }
}

extension DaemonConnection {
  public func routingRules() async throws -> RoutingRulesSnapshot {
    try await historyRPC { service, options in
      RoutingRulesSnapshot(try await service.queryRoutingRules(.init(), options: options))
    }
  }

  public func queryEngineMetrics() async throws -> EngineMetricsSample {
    try await historyRPC { service, options in
      var fast = options
      fast.timeout = .seconds(1)
      let m = try await service.queryEngineMetrics(.init(), options: fast)
      return EngineMetricsSample(
        pid: m.pid,
        privileged: m.privileged,
        physFootprintBytes: m.physFootprintBytes,
        cpuTimeNS: m.cpuTimeNs,
        goHeapInuseBytes: m.goHeapInuseBytes,
        goroutines: m.goroutines,
        uptimeSeconds: m.uptimeSeconds)
    }
  }
}

/// On-demand self-sampled pax-engine telemetry (phys_footprint, CPU time, zero-STW Go heap).
public struct EngineMetricsSample: Equatable, Sendable {
  public let pid: UInt32
  public let privileged: Bool
  public let physFootprintBytes: UInt64
  public let cpuTimeNS: UInt64
  public let goHeapInuseBytes: UInt64
  public let goroutines: UInt32
  public let uptimeSeconds: UInt64

  public init(
    pid: UInt32 = 0,
    privileged: Bool = false,
    physFootprintBytes: UInt64 = 0,
    cpuTimeNS: UInt64 = 0,
    goHeapInuseBytes: UInt64 = 0,
    goroutines: UInt32 = 0,
    uptimeSeconds: UInt64 = 0
  ) {
    self.pid = pid
    self.privileged = privileged
    self.physFootprintBytes = physFootprintBytes
    self.cpuTimeNS = cpuTimeNS
    self.goHeapInuseBytes = goHeapInuseBytes
    self.goroutines = goroutines
    self.uptimeSeconds = uptimeSeconds
  }
}
