import Foundation

/// 防漏与防护状态浮层的数据模型（四态：防护生效 / 直连或确认中 / 部分防护或检出风险 / 防护受损）。
public struct PaxShieldStatusModel: Equatable, Codable, Sendable {
  public enum Tone: String, Equatable, Codable, Sendable {
    case protected
    case inactive
    case degraded
    case critical
  }

  public enum PrimaryAction: String, Equatable, Codable, Sendable {
    case enableProxy
    case reconnectProxy
    case startDiagnostics
    case openDiagnostics
  }

  public struct Row: Equatable, Codable, Sendable {
    public var label: String
    public var value: String
    public var tone: Tone
    public init(label: String, value: String, tone: Tone = .protected) {
      self.label = label
      self.value = value
      self.tone = tone
    }
  }

  public struct DiagnosticSummary: Equatable, Codable, Sendable {
    public var header: String
    public var timestamp: String
    public var body: String
    public var tone: Tone
    public init(header: String, timestamp: String, body: String, tone: Tone = .inactive) {
      self.header = header
      self.timestamp = timestamp
      self.body = body
      self.tone = tone
    }
  }

  public var title: String
  public var subtitle: String
  public var sectionTitle: String
  public var rows: [Row]
  public var diagnostic: DiagnosticSummary?
  public var primaryAction: PrimaryAction
  public var auditTitle: String
  public var settingsTitle: String

  public init(
    title: String = "隐私与防漏保护已开启",
    subtitle: String = "",
    sectionTitle: String = "",
    rows: [Row] = [],
    diagnostic: DiagnosticSummary? = nil,
    primaryAction: PrimaryAction = .startDiagnostics,
    auditTitle: String = "检查出口与防漏",
    settingsTitle: String = "保护设置 ›"
  ) {
    self.title = title
    self.subtitle = subtitle
    self.sectionTitle = sectionTitle
    self.rows = rows
    self.diagnostic = diagnostic
    self.primaryAction = primaryAction
    self.auditTitle = auditTitle
    self.settingsTitle = settingsTitle
  }
}
