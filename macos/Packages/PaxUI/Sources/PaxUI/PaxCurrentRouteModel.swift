import AppKit

/// 概览「当前线路」卡：三列仪表带 + 平滑 RTT 趋势。
public struct PaxCurrentRouteModel: Equatable, Codable, Sendable {
  public var name: String
  public var badge: String
  public var tags: [String]
  public var exitIP: String?
  public var exitRegion: String?
  public var exitRegionTooltip: String?
  public var measurementTime: String?
  public var rtt: Double?
  /// 无延迟数字时显示在数字下方的原因。
  public var note: String
  /// 「较上次测量」的变化文本，如「↓ 4 ms」；nil 显示缺测。
  public var delta: String?
  public var series = PaxTimeSeries(
    domain: .init(start: .distantPast, end: .distantPast), points: [], axis: .samples)
  public var pinKey: String?
  public var axis: [String]
  public var trendEmpty: String
  public var firstMeasurement = false
  public var avgMs: Int? = nil
  public var jitterMs: Int? = nil
  public var activeConnections: UInt64? = nil
  public var activeConnectionsKnown = false
  public var liveMonitoring = false
  public var shieldLabel = ""
  public var shieldTone: PaxShieldStatusModel.Tone = .inactive
  public var shieldStatus = PaxShieldStatusModel()

  public init(
    name: String = "", badge: String = "当前线路", tags: [String] = [], rtt: Double? = nil,
    note: String = "", delta: String? = nil, axis: [String] = [],
    trendEmpty: String = ""
  ) {
    self.name = name
    self.badge = badge
    self.tags = tags
    self.rtt = rtt
    self.note = note
    self.delta = delta
    self.axis = axis
    self.trendEmpty = trendEmpty
  }
}
