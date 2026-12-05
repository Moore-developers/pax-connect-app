import Foundation

public struct ChainRoute: Sendable, Equatable {
  public let frontID: String
  public let finalID: String
  public init(frontID: String, finalID: String) {
    self.frontID = frontID
    self.finalID = finalID
  }
}
public struct ChainEdit: Sendable {
  public var id: String = ""
  public var name: String
  public var front: NodeProfile
  public var final: NodeProfile
  public var revision: UInt64 = 0
  public var requestID: String = UUID().uuidString
  public init(
    id: String = "", name: String, front: NodeProfile, final: NodeProfile, revision: UInt64 = 0
  ) {
    self.id = id
    self.name = name
    self.front = front
    self.final = final
    self.revision = revision
  }
}
public struct RouteHistorySample: Sendable, Equatable {
  public let exitLocation: ExitLocation?
  public let metric: String
  public let network: String
  public let at: Date
  public let configRevision: UInt64
  public let method: String
  public let value: Double
  public let success: Bool
  public let error: ProductError?
  public let exitIP: String
  public init(
    metric: String, network: String = "", at: Date, configRevision: UInt64, value: Double,
    success: Bool, error: ProductError? = nil, exitIP: String = "", method: String = "",
    exitLocation: ExitLocation? = nil
  ) {
    self.exitLocation = exitLocation
    self.method = method
    self.metric = metric
    self.network = network
    self.at = at
    self.configRevision = configRevision
    self.value = value
    self.success = success
    self.error = error
    self.exitIP = exitIP
  }
}
public struct RouteHistoryPage: Sendable {
  public let items: [RouteHistorySample]
  public let nextCursor: String
  public let partial: Bool
  public init(items: [RouteHistorySample], nextCursor: String = "", partial: Bool = false) {
    self.items = items
    self.nextCursor = nextCursor
    self.partial = partial
  }
}
public struct RouteUsageBucket: Sendable, Equatable {
  public var partial = false
  /// 该时段内新建的连接数。
  public var connections: UInt64 = 0
  public var seconds: UInt32 = 0
  public let at: Date
  public let upload: UInt64
  public let download: UInt64
  public let gap: Bool
  public init(at: Date, upload: UInt64, download: UInt64, gap: Bool = false) {
    self.at = at
    self.upload = upload
    self.download = download
    self.gap = gap
  }
}
public struct RouteUsageSummary: Sendable, Equatable {
  public var routeID: String
  public var todayUpload: UInt64
  public var todayDownload: UInt64
  public var hourUpload: UInt64
  public var hourDownload: UInt64
  public var peakFraction: Double
  public var peakWindowSeconds: UInt32
  public var peakOverBytes: UInt64
  public var peakDirection: String
  public init(
    routeID: String, todayUpload: UInt64 = 0, todayDownload: UInt64 = 0,
    hourUpload: UInt64 = 0, hourDownload: UInt64 = 0,
    peakFraction: Double = 0, peakWindowSeconds: UInt32 = 0,
    peakOverBytes: UInt64 = 0, peakDirection: String = ""
  ) {
    self.routeID = routeID
    self.todayUpload = todayUpload
    self.todayDownload = todayDownload
    self.hourUpload = hourUpload
    self.hourDownload = hourDownload
    self.peakFraction = peakFraction
    self.peakWindowSeconds = peakWindowSeconds
    self.peakOverBytes = peakOverBytes
    self.peakDirection = peakDirection
  }
}
public struct RouteUsageDomainRank: Sendable, Equatable {
  public var id: String
  public var name: String
  public var upload: UInt64
  public var download: UInt64
  public init(id: String, name: String, upload: UInt64, download: UInt64) {
    self.id = id
    self.name = name
    self.upload = upload
    self.download = download
  }
}
public struct RouteUsageRank: Sendable, Equatable {
  public var id: String
  public var name: String
  public var upload: UInt64
  public var download: UInt64
  public var domains: [RouteUsageDomainRank]
  public init(
    id: String, name: String, upload: UInt64, download: UInt64,
    domains: [RouteUsageDomainRank] = []
  ) {
    self.id = id
    self.name = name
    self.upload = upload
    self.download = download
    self.domains = domains
  }
}
public struct RouteAlertWindow: Sendable {
  public let seconds: UInt32
  public let upload: UInt64
  public let download: UInt64
  public let partial: Bool
  public let until: Date
}

public struct RouteAlertProgress: Sendable {
  public let monitorState: String
  public let settings: TrafficAlertSettings
  public let windows: [RouteAlertWindow]
  public let focusSeconds: UInt32
  public let focusDirection: String
  public let focusApplications: [RouteUsageRank]
  public init(
    monitorState: String, settings: TrafficAlertSettings, windows: [RouteAlertWindow],
    focusSeconds: UInt32 = 0, focusDirection: String = "",
    focusApplications: [RouteUsageRank] = []
  ) {
    self.monitorState = monitorState
    self.settings = settings
    self.windows = windows
    self.focusSeconds = focusSeconds
    self.focusDirection = focusDirection
    self.focusApplications = focusApplications
  }
}

public struct RouteUsagePage: Sendable {
  public var alertProgress: RouteAlertProgress? = nil
  public var routes: [RouteUsageSummary] = []
  public var hourFrom: Date? = nil
  public var applications: [RouteUsageRank] = []
  public var domains: [RouteUsageRank] = []
  public var ips: [RouteUsageRank] = []

  public var coverageStart: Date? = nil
  public var upload: UInt64 = 0
  public var download: UInt64 = 0
  public var from: Date? = nil
  public var until: Date? = nil
  public var basis = ""
  /// 所选时间窗内新建的连接总数（与「当前连接」不同）。
  public var windowConnections: UInt64 = 0
  public var items: [RouteUsageBucket]
  public var nextCursor: String
  public let partial: Bool
  public let todayUpload: UInt64
  public let todayDownload: UInt64
  public let connections: UInt64
  public let sampledAt: Date?
  public let error: ProductError?
  public init(
    items: [RouteUsageBucket], nextCursor: String = "", partial: Bool = false,
    todayUpload: UInt64 = 0, todayDownload: UInt64 = 0, connections: UInt64 = 0,
    sampledAt: Date? = nil, error: ProductError? = nil
  ) {
    self.items = items
    self.nextCursor = nextCursor
    self.partial = partial
    self.todayUpload = todayUpload
    self.todayDownload = todayDownload
    self.connections = connections
    self.sampledAt = sampledAt
    self.error = error
  }
}
