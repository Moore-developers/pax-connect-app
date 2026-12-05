import AppKit
import PaxCore
import PaxUI

/// Deterministic attribution with two-tier severity grading built solely from existing
/// `AILimitTrend` facts (timestamps, switches, compactions, and token deltas).
@MainActor enum AISessionLimitsDiagnosis {
  static let ttlThresholdSeconds: TimeInterval = 300
  static let highWaterlineTokens = 80_000
  static let largeDeltaMinTokens = 30_000
  static let largeDeltaMinShare = 0.30
  static let repeatedCompressionThreshold = 3
  static let channelSevereCount = 4
  static let channelSevereStreak = 3
  static let largeInputSevereCount = 2

  enum Severity: Int, Comparable {
    case benign = 0
    case mild = 1
    case severe = 2

    static func < (lhs: Severity, rhs: Severity) -> Bool { lhs.rawValue < rhs.rawValue }
  }

  enum CauseKind: Int, Hashable {
    case overLimit
    case repeatedCompression
    case channelInstability
    case ttlExpired
    case modelSwitch
    case largeNewInput
    case compression

    var dotColor: NSColor {
      switch self {
      case .overLimit: AILimitStyle.bandColors[2]
      case .compression: PaxTheme.Color.textSecondary
      default: AILimitStyle.bandColors[1]
      }
    }

    func headlineColor(severity: Severity) -> NSColor {
      switch self {
      case .overLimit: PaxTheme.DashboardColor.redLabel
      case .compression: PaxTheme.Color.textSecondary
      default:
        severity == .severe ? PaxTheme.Color.amberLabel : PaxTheme.Color.textSecondary
      }
    }
  }

  enum StepCause {
    case overLimit(context: Int, limit: Int?)
    case compression(repeated: Bool)
    case modelSwitch(AILimitSwitch.Kind, context: Int)
    case ttlExpired(gapSeconds: TimeInterval, context: Int)
    case largeNewInput(deltaTokens: Int)
    case channelInstability(gapSeconds: TimeInterval, severe: Bool)

    var rawKind: CauseKind {
      switch self {
      case .overLimit: .overLimit
      case .compression(let repeated): repeated ? .repeatedCompression : .compression
      case .modelSwitch: .modelSwitch
      case .ttlExpired: .ttlExpired
      case .largeNewInput: .largeNewInput
      case .channelInstability: .channelInstability
      }
    }
  }

  struct Bucket {
    let kind: CauseKind
    var severity: Severity = .mild
    var count: Int = 0
    var highWaterlineCount: Int = 0
    var maxStreak: Int = 0
    var spend: Double = 0
  }

  struct Summary {
    let totalSteps: Int
    let firstOverIndex: Int?
    let firstOverLimit: Int?
    let latestStillOver: Bool
    let compressionCount: Int
    let channelSevere: Bool
    let buckets: [Bucket]
    let primary: Bucket?
  }

  static func classifyStep(
    rows: [AILimitRequest], index: Int, switchByIdx: [Int: AILimitSwitch],
    summary: Summary? = nil
  ) -> StepCause? {
    guard rows.indices.contains(index) else { return nil }
    let pt = rows[index]
    if pt.cacheBand == 2 {
      return .overLimit(context: pt.context, limit: pt.lines?.limit)
    }
    guard pt.cacheBand == 1 else { return nil }
    if pt.compressed {
      let repeated = (summary?.compressionCount ?? 0) >= repeatedCompressionThreshold
      return .compression(repeated: repeated)
    }
    if let marker = switchByIdx[index] {
      return .modelSwitch(marker.kind, context: pt.context)
    }
    guard index > 0 else { return nil }
    let prev = rows[index - 1]
    let gap = max(0, pt.at.timeIntervalSince(prev.at))
    if gap >= ttlThresholdSeconds {
      return .ttlExpired(gapSeconds: gap, context: pt.context)
    }
    let delta = pt.context - prev.context
    if delta >= largeDeltaMinTokens, pt.context > 0,
      Double(delta) / Double(pt.context) >= largeDeltaMinShare
    {
      return .largeNewInput(deltaTokens: delta)
    }
    return .channelInstability(gapSeconds: gap, severe: summary?.channelSevere == true)
  }

  static func analyze(trend: AILimitTrend, switchByIdx: [Int: AILimitSwitch]) -> Summary {
    let rows = trend.requests
    var map: [CauseKind: Bucket] = [:]
    var firstOverIndex: Int?
    var firstOverLimit: Int?
    var channelStreak = 0
    var maxChannelStreak = 0

    for idx in rows.indices {
      let pt = rows[idx]
      if firstOverIndex == nil, pt.cacheBand == 2 {
        firstOverIndex = idx
        firstOverLimit = pt.lines?.limit
      }
      guard let cause = classifyStep(rows: rows, index: idx, switchByIdx: switchByIdx) else {
        channelStreak = 0
        continue
      }
      let kind = cause.rawKind
      if kind == .channelInstability {
        channelStreak += 1
        maxChannelStreak = max(maxChannelStreak, channelStreak)
      } else {
        channelStreak = 0
      }
      var bucket = map[kind] ?? Bucket(kind: kind)
      bucket.count += 1
      bucket.spend += pt.costs(channel: false)?.total ?? 0
      if pt.context >= highWaterlineTokens {
        bucket.highWaterlineCount += 1
      }
      map[kind] = bucket
    }

    let compressionCount = map[.compression]?.count ?? 0
    if compressionCount >= repeatedCompressionThreshold,
      var comp = map.removeValue(forKey: .compression)
    {
      comp = Bucket(
        kind: .repeatedCompression, severity: .severe, count: comp.count,
        highWaterlineCount: comp.highWaterlineCount, maxStreak: 0, spend: comp.spend)
      map[.repeatedCompression] = comp
    }

    let channelCount = map[.channelInstability]?.count ?? 0
    let channelSevere =
      channelCount >= channelSevereCount || maxChannelStreak >= channelSevereStreak

    var graded: [Bucket] = []
    for var b in map.values {
      switch b.kind {
      case .overLimit, .repeatedCompression:
        b.severity = .severe
      case .compression:
        b.severity = .benign
      case .channelInstability:
        b.maxStreak = maxChannelStreak
        b.severity = channelSevere ? .severe : .mild
      case .ttlExpired, .modelSwitch:
        b.severity = b.highWaterlineCount > 0 ? .severe : .mild
      case .largeNewInput:
        b.severity = b.count >= largeInputSevereCount ? .severe : .mild
      }
      graded.append(b)
    }

    let ordered = graded.sorted { a, b in
      if a.severity != b.severity { return a.severity > b.severity }
      if abs(a.spend - b.spend) > 0.0001 { return a.spend > b.spend }
      if a.count != b.count { return a.count > b.count }
      return a.kind.rawValue < b.kind.rawValue
    }
    return Summary(
      totalSteps: rows.count, firstOverIndex: firstOverIndex, firstOverLimit: firstOverLimit,
      latestStillOver: rows.last?.cacheBand == 2, compressionCount: compressionCount,
      channelSevere: channelSevere, buckets: ordered, primary: ordered.first)
  }
}
