import AppKit
import Foundation
import PaxCore
import PaxUI

/// Urgency level for Style-3 soft-porcelain session cards and semantic selection borders.
enum AISessionAdvisorUrgency {
  case critical
  case warn
  case info
  case ok
  case muted

  var barColor: NSColor {
    switch self {
    case .critical: PaxTheme.DashboardColor.red
    case .warn: PaxTheme.DashboardColor.amber
    case .info: Self.rgb(0x0ea5e9, dark: 0x38bdf8)
    case .ok: PaxTheme.DashboardColor.green
    case .muted: PaxTheme.Color.textSecondary
    }
  }

  var labelColor: NSColor {
    switch self {
    case .critical: PaxTheme.DashboardColor.redLabel
    case .warn: PaxTheme.Color.amberLabel
    case .info: Self.rgb(0x0369a1, dark: 0x38bdf8)
    case .ok: PaxTheme.DashboardColor.greenLabel
    case .muted: PaxTheme.Color.textSecondary
    }
  }

  var softTint: NSColor {
    switch self {
    case .critical: PaxTheme.DashboardColor.red.withAlphaComponent(0.09)
    case .warn: PaxTheme.DashboardColor.amber.withAlphaComponent(0.11)
    case .info: Self.rgb(0x0ea5e9, dark: 0x38bdf8).withAlphaComponent(0.09)
    case .ok: PaxTheme.DashboardColor.green.withAlphaComponent(0.09)
    case .muted: PaxTheme.Color.cardBorder.withAlphaComponent(0.35)
    }
  }

  var selectedBorder: NSColor {
    switch self {
    case .critical: PaxTheme.DashboardColor.red.withAlphaComponent(0.52)
    case .warn: PaxTheme.DashboardColor.amber.withAlphaComponent(0.60)
    case .info: Self.rgb(0x0ea5e9, dark: 0x38bdf8).withAlphaComponent(0.50)
    case .ok: PaxTheme.DashboardColor.green.withAlphaComponent(0.48)
    case .muted: PaxTheme.Color.textSecondary.withAlphaComponent(0.46)
    }
  }

  var selectedGlow: NSColor {
    switch self {
    case .critical: PaxTheme.DashboardColor.red.withAlphaComponent(0.15)
    case .warn: PaxTheme.DashboardColor.amber.withAlphaComponent(0.18)
    case .info: Self.rgb(0x0ea5e9, dark: 0x38bdf8).withAlphaComponent(0.15)
    case .ok: PaxTheme.DashboardColor.green.withAlphaComponent(0.15)
    case .muted: PaxTheme.Color.textSecondary.withAlphaComponent(0.12)
    }
  }

  var solidBadge: Bool { self == .critical }

  static func rgb(_ light: UInt32, dark: UInt32) -> NSColor {
    NSColor(name: nil) { appearance in
      let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
      return NSColor(
        srgbRed: CGFloat((hex >> 16) & 255) / 255,
        green: CGFloat((hex >> 8) & 255) / 255,
        blue: CGFloat(hex & 255) / 255, alpha: 1)
    }
  }
}

enum AISessionAdvisorFilter: String, CaseIterable {
  case all
  case compact
  case switchModel
  case claudeTTL
  case hold
  case ok

  func title(english: Bool) -> String {
    switch self {
    case .all: english ? "All" : "全部"
    case .compact: english ? "Compact" : "压缩 / 新开"
    case .switchModel: english ? "Switch Model" : "换低价模型"
    case .claudeTTL: english ? "Claude Cache" : "Claude 缓存过期"
    case .hold: english ? "Finish First" : "暂不压缩"
    case .ok: english ? "OK / Muted" : "正常 / 已忽略"
    }
  }
}

/// Automatically detected local Claude prompt-cache TTL setting (main session vs subagents).
struct AISessionClaudeConfig: Equatable {
  enum ReadStatus: Equatable {
    case loaded(path: String, explicit: Bool)
    case notFound
  }

  let mainTTLMinutes: Int
  let subagentTTLMinutes: Int
  let status: ReadStatus
  let checkedAt: Date

  var isMainOneHour: Bool { mainTTLMinutes >= 60 }

  var statusLabel: String { statusLabel(english: false) }

  func statusLabel(english: Bool) -> String {
    switch status {
    case .loaded:
      if english {
        return isMainOneHour ? "Claude · 1h / 5m" : "Claude · 5m / 5m"
      }
      return isMainOneHour
        ? "Claude 配置已读取 · 主 1h / 子 5m"
        : "Claude 配置已读取 · 主 5m / 子 5m"
    case .notFound:
      return english
        ? "Claude · Default 5m"
        : "未检测到 Claude 配置 · 按默认 5m"
    }
  }

  /// Reads `~/.claude/settings.local.json` and `~/.claude/settings.json` with mtime caching
  /// so repeated checks on page appear / foreground / snapshot refresh do only microsecond stat().
  @MainActor private static var cachedMtimes: [String: Date?] = [:]
  @MainActor private static var cachedConfig: AISessionClaudeConfig?

  @MainActor static func trimCache() {
    cachedMtimes.removeAll(keepingCapacity: false)
    cachedConfig = nil
  }

  @MainActor static func detectLocal() -> Self {
    let home = FileManager.default.homeDirectoryForCurrentUser
    let candidates = [
      ("~/.claude/settings.local.json", home.appendingPathComponent(".claude/settings.local.json")),
      ("~/.claude/settings.json", home.appendingPathComponent(".claude/settings.json")),
    ]
    var currentMtimes: [String: Date?] = [:]
    for (display, url) in candidates {
      let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
      currentMtimes[display] = attrs?[.modificationDate] as? Date
    }
    if let cachedConfig, cachedMtimes == currentMtimes {
      return cachedConfig
    }
    cachedMtimes = currentMtimes

    var foundPath: String?
    for (display, url) in candidates {
      guard FileManager.default.fileExists(atPath: url.path) else { continue }
      foundPath = foundPath ?? display
      guard
        let data = try? Data(contentsOf: url),
        let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
      else { continue }

      let env = (obj["env"] as? [String: Any]) ?? [:]
      let rawTTL =
        (env["ENABLE_PROMPT_CACHING_1H"] as? String)
        ?? (env["ANTHROPIC_PROMPT_CACHE_TTL"] as? String)
        ?? (obj["promptCacheTTL"] as? String)
        ?? (obj["cacheTTL"] as? String)
      if let rawTTL, !rawTTL.isEmpty {
        let lower = rawTTL.lowercased()
        let is1h = lower == "1" || lower == "true" || lower.contains("1h") || lower == "60m"
        let res = Self(
          mainTTLMinutes: is1h ? 60 : 5, subagentTTLMinutes: 5,
          status: .loaded(path: display, explicit: true), checkedAt: Date())
        cachedConfig = res
        return res
      }
    }
    let res: Self
    if let foundPath {
      res = Self(
        mainTTLMinutes: 5, subagentTTLMinutes: 5,
        status: .loaded(path: foundPath, explicit: false), checkedAt: Date())
    } else {
      res = Self(
        mainTTLMinutes: 5, subagentTTLMinutes: 5, status: .notFound, checkedAt: Date())
    }
    cachedConfig = res
    return res
  }
}

struct AISessionAdvisorOption {
  let key: String
  let label: String
  let shortLabel: String
  let recommended: Bool
  /// Cost for step `k` (1-based) when choosing this action (step 1 includes one-time ticket/rebuild).
  let stepCost: (Int) -> Double

  func cumulative(steps: Int) -> [Double] {
    var out = [0.0]
    for step in 1...max(1, steps) {
      out.append(out[step - 1] + stepCost(step))
    }
    return out
  }
}

struct AISessionAdvisorMilestone {
  let urgency: AISessionAdvisorUrgency
  let at: String
  let text: String
}

struct AISessionAdvisorFact {
  let label: String
  let text: String
  let emphasize: Bool
}

struct AISessionAdvisorItem {
  let id: String
  let live: Bool
  let lastSeen: String
  let cli: String
  let title: String
  let model: String
  let group: AISessionAdvisorFilter
  let badge: String
  let urgency: AISessionAdvisorUrgency
  let ctxK: Int
  let limitK: Int
  let hasDoubleTier: Bool
  let stepsSoFar: Int
  let spent: Double
  let defaultHorizon: Int
  let verdictBold: String
  let verdictSub: String
  let verdictFacts: [AISessionAdvisorFact]
  let keepStepCost: (Int) -> Double
  let options: [AISessionAdvisorOption]
  let milestones: [AISessionAdvisorMilestone]
  let isPositive: Bool
  let isMuted: Bool
  let claudePauseMinutes: Int?
  let baselineStepCost: Double
  let compactOps: Int
  let realizedSave: Double
  let estimatedSavings10: Double
  let estimatedSavings20: Double
  let compactSavings10: Double
  let compactSavings20: Double
  let restartSavings10: Double
  let restartSavings20: Double
  let hasBothCompactAndRestart: Bool

  init(
    id: String, live: Bool, lastSeen: String, cli: String, title: String, model: String,
    group: AISessionAdvisorFilter, badge: String, urgency: AISessionAdvisorUrgency,
    ctxK: Int, limitK: Int, hasDoubleTier: Bool, stepsSoFar: Int, spent: Double,
    defaultHorizon: Int, verdictBold: String, verdictSub: String,
    verdictFacts: [AISessionAdvisorFact] = [],
    keepStepCost: @escaping (Int) -> Double, options: [AISessionAdvisorOption],
    milestones: [AISessionAdvisorMilestone], isPositive: Bool, isMuted: Bool,
    claudePauseMinutes: Int?, baselineStepCost: Double? = nil,
    compactOps: Int = 0, realizedSave: Double = 0
  ) {
    self.id = id
    self.live = live
    self.lastSeen = lastSeen
    self.cli = cli
    self.title = title
    self.model = model
    self.group = group
    self.badge = badge
    self.urgency = urgency
    self.ctxK = ctxK
    self.limitK = limitK
    self.hasDoubleTier = hasDoubleTier
    self.stepsSoFar = stepsSoFar
    self.spent = spent
    self.defaultHorizon = defaultHorizon
    self.verdictBold = verdictBold
    self.verdictSub = verdictSub
    self.verdictFacts = verdictFacts
    self.keepStepCost = keepStepCost
    self.options = options
    self.milestones = milestones
    self.isPositive = isPositive
    self.isMuted = isMuted
    self.claudePauseMinutes = claudePauseMinutes
    self.compactOps = compactOps
    self.realizedSave = realizedSave
    let step1 = keepStepCost(1)
    let fallbackBase =
      ctxK > 0
      ? max(0.0005, step1 * min(1.0, Double(min(limitK, 80)) / Double(max(ctxK, 40))))
      : step1
    self.baselineStepCost = max(0.0005, baselineStepCost ?? fallbackBase)
    func netSavings(for opt: AISessionAdvisorOption, steps: Int) -> Double {
      var keepSum = 0.0
      var actSum = 0.0
      for step in 1...steps {
        keepSum += keepStepCost(step)
        actSum += opt.stepCost(step)
      }
      return max(0, keepSum - actSum)
    }
    let rec = options.first(where: \.recommended) ?? options[0]
    self.estimatedSavings10 = netSavings(for: rec, steps: 10)
    self.estimatedSavings20 = netSavings(for: rec, steps: 20)
    let compactOpt = options.first(where: { $0.key == "compact" })
    let restartOpt = options.first(where: { $0.key == "restart" })
    self.hasBothCompactAndRestart = compactOpt != nil && restartOpt != nil
    self.compactSavings10 = netSavings(for: compactOpt ?? rec, steps: 10)
    self.compactSavings20 = netSavings(for: compactOpt ?? rec, steps: 20)
    self.restartSavings10 = netSavings(for: restartOpt ?? rec, steps: 10)
    self.restartSavings20 = netSavings(for: restartOpt ?? rec, steps: 20)
  }

  func keepCumulative(steps: Int) -> [Double] {
    var out = [0.0]
    for step in 1...max(1, steps) {
      out.append(out[step - 1] + keepStepCost(step))
    }
    return out
  }

  var recommendedOption: AISessionAdvisorOption {
    options.first(where: \.recommended) ?? options[0]
  }

  func savings10() -> Double { estimatedSavings10 }
  func savings20() -> Double { estimatedSavings20 }
}

struct AISessionAdvisorSavedBreakdown {
  let compactAmount: Double
  let compactOps: Int
  let switchAmount: Double
  let switchOps: Int

  var totalAmount: Double { compactAmount + switchAmount }
  var totalOps: Int { compactOps + switchOps }

  static let zero = AISessionAdvisorSavedBreakdown(
    compactAmount: 0, compactOps: 0, switchAmount: 0, switchOps: 0)
}

struct AISessionAdvisorSnapshot {
  let periodLabel: String
  let isToday: Bool
  let liveAvailable: Bool
  let saveMultiplier: Double
  let savedAlready: Double
  let savedOps: Int
  let savedBreakdown: AISessionAdvisorSavedBreakdown
  let totalSessions: Int
  let claudeConfig: AISessionClaudeConfig
  let items: [AISessionAdvisorItem]
}

enum AISessionAdvisorFormat {
  static func money(_ value: Double) -> String {
    let v = abs(value)
    if v < 0.00005 { return "$0.00" }
    if v >= 0.05 { return String(format: "$%.2f", v) }
    if v >= 0.005 {
      var s = String(format: "%.3f", v)
      while s.hasSuffix("0") { s.removeLast() }
      return "$" + s
    }
    var s = String(format: "%.4f", v)
    while s.hasSuffix("0") { s.removeLast() }
    return "$" + s
  }

  static func clientColor(_ cli: String) -> NSColor {
    switch cli.lowercased() {
    case "codex": PaxTheme.Chart.clientSeries(for: "codex")
    case "claude": PaxTheme.Chart.clientSeries(for: "claude")
    case "dsh", "deepseek": PaxTheme.Chart.clientSeries(for: "deepseek")
    default: AISessionAdvisorUrgency.rgb(0x0ea5e9, dark: 0x38bdf8)
    }
  }
}
