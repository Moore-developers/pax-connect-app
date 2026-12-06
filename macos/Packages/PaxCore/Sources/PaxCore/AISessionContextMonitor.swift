import Foundation
import PaxClient

/// Menu-bar presentation mode for the independent session-context status item.
public enum AISessionMonitorMenuBarMode: String, CaseIterable, Sendable {
  case onDemand
  case always
  case hidden
}

/// Evaluation severity aligned with the existing session advisor wording.
public enum AISessionMonitorSeverity: Int, Comparable, Sendable {
  case ignored = 0
  case ok = 1
  case hint = 2
  case warnRewrite = 3
  case warnNear = 4
  case critical = 5

  public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

  public var needsAttention: Bool { self >= .hint }
  public var autoPopupEligible: Bool { self >= .warnRewrite }
}

public enum AISessionMonitorActionKind: String, Sendable {
  case compact
  case restart
  case claudeTTL1h
  case switchModel
  case handoff
}

public struct AISessionMonitorAction: Equatable, Sendable {
  public let kind: AISessionMonitorActionKind
  public let title: String
  public let shortTitle: String
  public let copyText: String
  public init(kind: AISessionMonitorActionKind, title: String, shortTitle: String, copyText: String)
  {
    self.kind = kind
    self.title = title
    self.shortTitle = shortTitle
    self.copyText = copyText
  }
}

public struct AISessionMonitorPrompt: Equatable, Sendable {
  public let copyText: String
  public let copiedNotice: String
  public init(copyText: String, copiedNotice: String) {
    self.copyText = copyText
    self.copiedNotice = copiedNotice
  }
}

/// Structured context-engineering prompts for in-place compaction and clean new-session handoff.
public enum AISessionPromptTemplates {
  public static let cliCompactCommand =
    "/compact 保留以下高价值状态，丢弃已过时的试错过程与冗余日志：1) 当前最终目标与已确认的硬约束/红线；2) 已修改或关键涉及的精确文件路径、符号名与当前代码状态；3) 已验证通过的结论、命令及未解决的根因；4) 明确的下一步动作与待确认项。"

  public static let genericCompactPrompt = """
    请立即将本会话收敛为一份精简的「当前状态基准」，后续回复只以此为准，忽略此前已推翻的方案与过程日志：
    1. 最终目标与硬约束（明确不能碰、不能改的边界）
    2. 当前现状（精确文件路径、关键改动与最新运行/测试结果）
    3. 关键决策与已排除的错误方向
    4. 下一步唯一优先动作（含未决问题）
    要求：只写已核实的事实，每条一行，控制在 15 行以内。
    """

  public static let handoffPrompt = """
    我要新开一个会话继续当前任务，请输出一份可直接复制粘贴给新会话的「交接包」（用单个 Markdown 代码块包裹，便于我整段复制）：

    【任务与红线】一句话说明最终目标，列出已拍板的决策与绝对不能触碰的约束/边界
    【代码与环境现状】列出已修改/关键文件的精确路径、当前分支或构建状态、已通过与未通过的验证结果
    【已踩过的坑】列出已排除的错误方向或关键根因（避免新会话重复走弯路）
    【下一步指令】写明新会话接手后应立刻执行的第 1 步，以及仍需我确认的问题

    要求：去掉过时探索过程与客套话，只保留精确路径、命令与事实；开头加上「以下是上一会话交接上下文，请先确认现状并直接推进【下一步指令】：」，总长控制在 25 行以内。
    """

  public static func compactPrompt(for cli: String) -> AISessionMonitorPrompt {
    switch cli.lowercased() {
    case "claude", "codex":
      return AISessionMonitorPrompt(
        copyText: cliCompactCommand,
        copiedNotice: "已复制 /compact 压缩指令，粘贴到会话中即可")
    default:
      return AISessionMonitorPrompt(
        copyText: genericCompactPrompt,
        copiedNotice: "已复制压缩提示词，粘贴到会话中即可")
    }
  }

  public static func handoffPrompt(for _: String) -> AISessionMonitorPrompt {
    AISessionMonitorPrompt(
      copyText: handoffPrompt,
      copiedNotice: "已复制交接提示词，粘贴到会话中即可")
  }
}

public struct AISessionMonitorItem: Equatable, Identifiable, Sendable {
  public let id: String
  public let key: AISessionKey
  public let cli: String
  public let projectName: String
  public let title: String
  public let model: String
  public let contextK: Int
  public let limitK: Int
  public let doubleTier: Bool
  public let stepCost: Double
  public let baseStepCost: Double
  public let steps: Int
  public let cacheHitPct: Int
  public let rewriteSpend: Double
  public let savings20USD: Double
  public let compactTicketUSD: Double
  public let paybackSteps: Int
  public let severity: AISessionMonitorSeverity
  public let badge: String
  public let summary: String
  public let action: AISessionMonitorAction
  public let isMuted: Bool
  public let isLatest: Bool
  public let isActive: Bool
  public let lastActivity: Date
  public let claudePauseMinutes: Int?
  public let compactCount: Int
  public let compactCostUSD: Double
  public let savedCompactUSD: Double
  public let recentRecovery: AISessionMonitorRecovery?

  public init(
    id: String, key: AISessionKey, cli: String, projectName: String, title: String, model: String,
    contextK: Int, limitK: Int, doubleTier: Bool, stepCost: Double, baseStepCost: Double,
    steps: Int, cacheHitPct: Int, rewriteSpend: Double, savings20USD: Double,
    compactTicketUSD: Double, paybackSteps: Int, severity: AISessionMonitorSeverity, badge: String,
    summary: String, action: AISessionMonitorAction, isMuted: Bool, isLatest: Bool,
    isActive: Bool = true, lastActivity: Date, claudePauseMinutes: Int?,
    compactCount: Int = 0, compactCostUSD: Double = 0, savedCompactUSD: Double = 0,
    recentRecovery: AISessionMonitorRecovery? = nil
  ) {
    self.id = id
    self.key = key
    self.cli = cli
    self.projectName = projectName
    self.title = title
    self.model = model
    self.contextK = contextK
    self.limitK = limitK
    self.doubleTier = doubleTier
    self.stepCost = stepCost
    self.baseStepCost = baseStepCost
    self.steps = steps
    self.cacheHitPct = cacheHitPct
    self.rewriteSpend = rewriteSpend
    self.savings20USD = savings20USD
    self.compactTicketUSD = compactTicketUSD
    self.paybackSteps = paybackSteps
    self.severity = severity
    self.badge = badge
    self.summary = summary
    self.action = action
    self.isMuted = isMuted
    self.isLatest = isLatest
    self.isActive = isActive
    self.lastActivity = lastActivity
    self.claudePauseMinutes = claudePauseMinutes
    self.compactCount = compactCount
    self.compactCostUSD = compactCostUSD
    self.savedCompactUSD = savedCompactUSD
    self.recentRecovery = recentRecovery
  }

  public var compactPrompt: AISessionMonitorPrompt {
    AISessionPromptTemplates.compactPrompt(for: cli)
  }

  public var handoffPrompt: AISessionMonitorPrompt {
    AISessionPromptTemplates.handoffPrompt(for: cli)
  }

  public var prefersHandoff: Bool {
    action.kind == .restart || action.kind == .handoff
  }

  public var isClaudeFiveMinuteExpired: Bool {
    action.kind == .claudeTTL1h
  }

  public var displayProject: String {
    let trimmed = projectName.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? Self.cliDisplayName(cli) : trimmed
  }

  public var displayCLI: String { Self.cliDisplayName(cli) }

  public static func cliDisplayName(_ raw: String) -> String {
    switch raw.lowercased() {
    case "claude": "Claude Code"
    case "codex": "Codex"
    case "dsh": "DSH"
    case "antigravity": "Antigravity"
    default: raw
    }
  }
}

public struct AISessionMonitorSnapshot: Equatable, Sendable {
  public let items: [AISessionMonitorItem]
  public let totalActive: Int
  public let riskCount: Int
  public let rewriteCount: Int
  public let totalSave20USD: Double
  public let topRiskItem: AISessionMonitorItem?
  public let latestItem: AISessionMonitorItem?
  public let claudeMainOneHour: Bool
  public let evaluatedAt: Date

  public init(
    items: [AISessionMonitorItem], totalActive: Int, riskCount: Int, rewriteCount: Int,
    totalSave20USD: Double, topRiskItem: AISessionMonitorItem?, latestItem: AISessionMonitorItem?,
    claudeMainOneHour: Bool, evaluatedAt: Date
  ) {
    self.items = items
    self.totalActive = totalActive
    self.riskCount = riskCount
    self.rewriteCount = rewriteCount
    self.totalSave20USD = totalSave20USD
    self.topRiskItem = topRiskItem
    self.latestItem = latestItem
    self.claudeMainOneHour = claudeMainOneHour
    self.evaluatedAt = evaluatedAt
  }

  public static let empty = AISessionMonitorSnapshot(
    items: [], totalActive: 0, riskCount: 0, rewriteCount: 0, totalSave20USD: 0,
    topRiskItem: nil, latestItem: nil, claudeMainOneHour: false, evaluatedAt: .distantPast)
}

public struct AISessionMonitorTrigger: Equatable, Sendable {
  public let item: AISessionMonitorItem
  public let isUrgent: Bool
  public init(item: AISessionMonitorItem, isUrgent: Bool) {
    self.item = item
    self.isUrgent = isUrgent
  }
}

public struct AISessionMonitorRecovery: Equatable, Sendable {
  public let sessionID: String
  public let projectName: String
  public let cli: String
  public let title: String
  public let fromContextK: Int
  public let toContextK: Int
  public let limitK: Int
  public let fromStepCost: Double
  public let toStepCost: Double
  public let dropPercent: Int
  public let compactOps: Int
  public let compactCostUSD: Double
  public init(
    sessionID: String, projectName: String, cli: String = "", title: String, fromContextK: Int,
    toContextK: Int, limitK: Int = 272, fromStepCost: Double, toStepCost: Double, dropPercent: Int,
    compactOps: Int = 1, compactCostUSD: Double = 0
  ) {
    self.sessionID = sessionID
    self.projectName = projectName
    self.cli = cli
    self.title = title
    self.fromContextK = fromContextK
    self.toContextK = toContextK
    self.limitK = limitK
    self.fromStepCost = fromStepCost
    self.toStepCost = toStepCost
    self.dropPercent = dropPercent
    self.compactOps = compactOps
    self.compactCostUSD = compactCostUSD
  }
}

/// Per-session deduplication and hysteresis engine.
/// - Same severity stage fires at most once per session.
/// - Escalation (e.g. approaching double tier -> exceeded) fires again.
/// - Falling below 70% of the model limit resets the stage and emits a recovery notice.
public struct AISessionMonitorEngine: Sendable {
  public struct Outcome: Equatable, Sendable {
    public let trigger: AISessionMonitorTrigger?
    public let recovery: AISessionMonitorRecovery?
  }

  private struct Episode: Equatable, Sendable {
    var notifiedSeverity: AISessionMonitorSeverity
    var peakContextK: Int
    var peakStepCost: Double
    var lastRewriteSpend: Double
  }

  private var seeded = false
  private var episodes: [String: Episode] = [:]
  public private(set) var recentRecoveries: [String: AISessionMonitorRecovery] = [:]
  public private(set) var mutedSessionIDs: Set<String>

  public init(mutedSessionIDs: Set<String> = []) {
    self.mutedSessionIDs = mutedSessionIDs
  }

  public mutating func setMuted(_ id: String, muted: Bool) {
    if muted { mutedSessionIDs.insert(id) } else { mutedSessionIDs.remove(id) }
  }

  /// Processes a fresh snapshot and returns at most one new alert trigger and/or recovery notice.
  public mutating func process(_ snapshot: AISessionMonitorSnapshot, autoAlertEnabled: Bool)
    -> Outcome
  {
    let activeIDs = Set(snapshot.items.map(\.id))
    episodes = episodes.filter { activeIDs.contains($0.key) }
    recentRecoveries = recentRecoveries.filter { activeIDs.contains($0.key) }

    // Seed baseline on first snapshot after launch so existing sessions never spam popups on startup.
    if !seeded {
      seeded = true
      for item in snapshot.items {
        episodes[item.id] = Episode(
          notifiedSeverity: item.severity.autoPopupEligible ? item.severity : .ok,
          peakContextK: item.contextK, peakStepCost: item.stepCost,
          lastRewriteSpend: item.rewriteSpend)
      }
      return Outcome(trigger: nil, recovery: nil)
    }

    var bestTrigger: AISessionMonitorTrigger?
    var recovery: AISessionMonitorRecovery?

    for item in snapshot.items {
      var ep =
        episodes[item.id]
        ?? Episode(
          notifiedSeverity: .ok, peakContextK: item.contextK, peakStepCost: item.stepCost,
          lastRewriteSpend: item.rewriteSpend)
      let resetThresholdK = max(30, Int((Double(item.limitK) * 0.70).rounded()))

      if ep.notifiedSeverity >= .warnNear && item.contextK <= resetThresholdK
        && ep.peakContextK > resetThresholdK
      {
        let dropPct =
          ep.peakStepCost > 0
          ? max(0, min(99, Int(((1 - item.stepCost / ep.peakStepCost) * 100).rounded())))
          : 0
        let rec = AISessionMonitorRecovery(
          sessionID: item.id, projectName: item.displayProject, cli: item.displayCLI,
          title: item.title, fromContextK: ep.peakContextK, toContextK: item.contextK,
          limitK: item.limitK, fromStepCost: ep.peakStepCost, toStepCost: item.stepCost,
          dropPercent: dropPct, compactOps: max(1, item.compactCount),
          compactCostUSD: item.compactCostUSD > 0 ? item.compactCostUSD : item.compactTicketUSD)
        recovery = rec
        recentRecoveries[item.id] = rec
        ep = Episode(
          notifiedSeverity: .ok, peakContextK: item.contextK, peakStepCost: item.stepCost,
          lastRewriteSpend: item.rewriteSpend)
        mutedSessionIDs.remove(item.id)
        episodes[item.id] = ep
        continue
      }
      if item.contextK > resetThresholdK {
        recentRecoveries.removeValue(forKey: item.id)
      }

      ep.peakContextK = max(ep.peakContextK, item.contextK)
      ep.peakStepCost = max(ep.peakStepCost, item.stepCost)

      let rewriteIncreased =
        item.isActive && item.severity == .warnRewrite
        && item.rewriteSpend >= ep.lastRewriteSpend + 0.30
      let escalated =
        item.isActive && item.severity.autoPopupEligible && item.severity > ep.notifiedSeverity

      if autoAlertEnabled && !mutedSessionIDs.contains(item.id) && (escalated || rewriteIncreased) {
        ep.notifiedSeverity = max(ep.notifiedSeverity, item.severity)
        ep.lastRewriteSpend = item.rewriteSpend
        let candidate = AISessionMonitorTrigger(item: item, isUrgent: item.severity == .critical)
        if let cur = bestTrigger {
          if candidate.item.severity > cur.item.severity { bestTrigger = candidate }
        } else {
          bestTrigger = candidate
        }
      } else if item.severity.autoPopupEligible && mutedSessionIDs.contains(item.id) {
        ep.notifiedSeverity = max(ep.notifiedSeverity, item.severity)
        ep.lastRewriteSpend = item.rewriteSpend
      }

      episodes[item.id] = ep
    }

    return Outcome(trigger: bestTrigger, recovery: recovery)
  }
}
