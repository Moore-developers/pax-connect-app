import Foundation

/// In-memory sessions for the demo entry only. Per-request rows are generated deterministically
/// from the plans below so every diagnosis scenario (over-limit, channel rotation, TTL wake-up,
/// repeated compaction, high-waterline model switch, bulk input, benign compaction, healthy)
/// can be inspected interactively.
enum AISessionLimitsFixture {
  private struct Price {
    var fresh: Double
    var read: Double
    var write: Double = 0
    /// Official rule: above this context the whole input class doubles.
    var doubleAbove: Int?
  }
  private static let prices: [String: Price] = [
    "gpt-6.1-sol": .init(fresh: 1.25, read: 0.125, doubleAbove: 272_000),
    "gpt-6.1-terra": .init(fresh: 0.5, read: 0.05, doubleAbove: 272_000),
    "gpt-6-astra": .init(fresh: 14, read: 1.4),
    "gpt-6.2-nova": .init(fresh: 1.5, read: 0.15, doubleAbove: 272_000),
    "claude-opus-5-5": .init(fresh: 5, read: 0.5, write: 6.25),
    "claude-opus-5-6": .init(fresh: 5, read: 0.5, write: 6.25),
    "claude-fable-5-2": .init(fresh: 8, read: 0.8, write: 10),
    "claude-sonnet-5-5": .init(fresh: 3, read: 0.3, write: 3.75),
    "claude-haiku-5-5": .init(fresh: 0.1, read: 0.01, write: 0.125),
    "deepseek-v4": .init(fresh: 0.3, read: 0.03),
  ]
  /// Channel amounts are the official ones times the recorded rate.
  private static let channelRate = 0.35

  private struct Phase {
    var from: Int
    var model: String
    var effort: String
  }
  private struct Plan {
    var id: String
    var cli: String
    var title: String
    var count: Int
    var start: Int
    var end: Int
    var phases: [Phase]
    var writes = false
    /// Explicit step indices with long idle TTL gaps (seconds) and cache misses.
    var ttlGaps: [Int: TimeInterval] = [:]
    /// Explicit step indices with short-gap (12-25s) unexpected cache misses.
    var channelMisses: Set<Int> = []
    /// Explicit step indices with `compressed = true` (context drops cleanly + 1x rebuild).
    var compressAt: Set<Int> = []
    /// Explicit step indices injecting large fresh token deltas (+delta uncached).
    var largeInputs: [Int: Int] = [:]
    /// Explicit step indices that drop context to a fixed level (e.g. historical over-limit recovery).
    var contextDrops: [Int: Int] = [:]
    /// Explicit step indices where model/effort switches also break cache prefix.
    var switchMisses: Set<Int> = []
    var subagentEvery: Int?
    var unpriced: Range<Int> = 0..<0
    var parent: String?
    var agent: String?
    var unknownTurns = 0
  }

  private struct Generator {
    var state: UInt64
    mutating func next() -> Double {
      state &+= 0x9E37_79B9_7F4A_7C15
      var z = state
      z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
      z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
      return Double(z ^ (z >> 31)) / Double(UInt64.max)
    }
  }

  private static let plans: [Plan] = [
    // 1. Live over-limit (still over 272k at latest step)
    .init(
      id: "demo-over-live", cli: "codex", title: "重构路由热切状态机（当前超限）", count: 84,
      start: 35_000, end: 325_000,
      phases: [.init(from: 0, model: "gpt-6.1-sol", effort: "high")],
      subagentEvery: 18),
    // 2. Past over-limit + frequent short-gap channel misses (multi-prescription showcase)
    .init(
      id: "demo-over-past", cli: "claude", title: "全量账单核对（历史超限 + 渠道轮询）", count: 96,
      start: 45_000, end: 238_000,
      phases: [.init(from: 0, model: "claude-opus-5-5", effort: "high")],
      writes: true,
      channelMisses: [18, 32, 33, 34, 48, 82],
      compressAt: [72],
      contextDrops: [72: 118_000],
      subagentEvery: 15),
    // 3. Channel rotation severe (consecutive short-gap misses)
    .init(
      id: "demo-channel-rot", cli: "codex", title: "中转多号轮询失缓存排查", count: 68,
      start: 40_000, end: 165_000,
      phases: [.init(from: 0, model: "gpt-6-astra", effort: "high")],
      channelMisses: [22, 23, 24, 25, 44, 56]),
    // 4. High-waterline TTL expired wake-ups (>5m idle above 80k)
    .init(
      id: "demo-ttl-wake", cli: "claude", title: "长会话久停唤醒重构测试", count: 72,
      start: 55_000, end: 172_000,
      phases: [.init(from: 0, model: "claude-opus-5-5", effort: "medium")],
      writes: true,
      ttlGaps: [26: 1_080, 41: 1_920, 55: 2_700, 64: 900]),
    // 5. Repeated compaction (>= 3 compactions -> upgraded to severe)
    .init(
      id: "demo-rep-compact", cli: "claude", title: "跨阶段需求开发（反复压缩）", count: 92,
      start: 40_000, end: 188_000,
      phases: [.init(from: 0, model: "claude-fable-5-2", effort: "high")],
      writes: true,
      compressAt: [24, 46, 66, 82],
      contextDrops: [24: 75_000, 46: 82_000, 66: 88_000, 82: 90_000]),
    // 6. High-waterline model switch (>= 80k switch Sonnet -> Opus)
    .init(
      id: "demo-high-switch", cli: "claude", title: "高水位原地切 Opus 深度审查", count: 64,
      start: 45_000, end: 168_000,
      phases: [
        .init(from: 0, model: "claude-sonnet-5-5", effort: "medium"),
        .init(from: 34, model: "claude-opus-5-5", effort: "high"),
        .init(from: 50, model: "claude-sonnet-5-5", effort: "high"),
      ],
      writes: true,
      switchMisses: [34, 50]),
    // 7. Bulk single-step fresh log input (>= 2 times +55k uncached)
    .init(
      id: "demo-bulk-log", cli: "codex", title: "贴入全量构建日志定位报错", count: 52,
      start: 28_000, end: 178_000,
      phases: [.init(from: 0, model: "gpt-6.1-sol", effort: "medium")],
      largeInputs: [16: 54_000, 34: 62_000]),
    // 8. Mild sporadic short-gap miss (2 isolated misses -> check MCP / history)
    .init(
      id: "demo-channel-mild", cli: "dsh", title: "DeepSeek 调试（偶发失缓存）", count: 54,
      start: 30_000, end: 112_000,
      phases: [.init(from: 0, model: "deepseek-v4", effort: "")],
      channelMisses: [19, 38],
      unknownTurns: 6),
    // 9. Benign single compaction (1x compaction -> healthy, no alarm)
    .init(
      id: "demo-benign-compact", cli: "claude", title: "单次压缩正常减压示例", count: 58,
      start: 32_000, end: 148_000,
      phases: [.init(from: 0, model: "claude-sonnet-5-5", effort: "medium")],
      writes: true,
      compressAt: [36],
      contextDrops: [36: 74_000]),
    // 10. Completely healthy session (0 rewrites, 0 over-limit -> green all normal)
    .init(
      id: "demo-healthy", cli: "claude", title: "健康会话基准（全部正常）", count: 46,
      start: 20_000, end: 88_000,
      phases: [.init(from: 0, model: "claude-sonnet-5-5", effort: "medium")],
      writes: true),
    // Child subagent session for codex over-live
    .init(
      id: "demo-over-live-worker", cli: "codex", title: "worker", count: 22,
      start: 18_000, end: 76_000,
      phases: [.init(from: 0, model: "gpt-6.1-terra", effort: "medium")],
      parent: "demo-over-live", agent: "worker"),
  ]

  private static let englishTitles: [String: String] = [
    "demo-over-live": "Refactor route state machine (live over-limit)",
    "demo-over-past": "Billing reconciliation (over-limit + rotation)",
    "demo-channel-rot": "Diagnose relay multi-account cache misses",
    "demo-ttl-wake": "Long-session idle TTL wake-up refactor",
    "demo-rep-compact": "Multi-phase feature work (repeated compaction)",
    "demo-high-switch": "Mid-session switch to Opus at high context",
    "demo-bulk-log": "Paste full build logs to trace failure",
    "demo-channel-mild": "DeepSeek debug (isolated cache misses)",
    "demo-benign-compact": "Single compaction healthy recovery",
    "demo-healthy": "Healthy session baseline (all normal)",
  ]

  static func sessions(english: Bool = false) -> [AILimitSessionInput] {
    plans.enumerated().map { offset, plan in
      let slot = plan.parent.flatMap { id in plans.firstIndex { $0.id == id } } ?? offset
      let title = english ? (englishTitles[plan.id] ?? plan.title) : plan.title
      return .init(
        id: plan.id, cli: plan.cli, title: title, parent: plan.parent, agentName: plan.agent,
        requests: requests(plan, seed: offset, slot: slot))
    }
  }
  static let sessions: [AILimitSessionInput] = sessions(english: false)
  static let model = AISessionLimitsMath.model(sessions)
  static let englishModel = AISessionLimitsMath.model(sessions(english: true))
  static func model(english: Bool) -> AISessionLimitsModel {
    english ? englishModel : model
  }

  private static func cost(_ price: Price, request: AILimitRequest) -> AILimitCosts {
    let doubled = request.doubled ? 2.0 : 1
    return .init(
      fresh: Double(request.fresh) / 1e6 * price.fresh * doubled,
      read: Double(request.read) / 1e6 * price.read * doubled,
      write: Double(request.write) / 1e6 * price.write * doubled)
  }

  private static func request(
    plan: Plan, at: Date, turn: Int?, phase: Phase, agent: String? = nil, fresh: Int, read: Int,
    write: Int, priced: Bool = true
  ) -> AILimitRequest {
    var result = AILimitRequest(
      at: at, turn: turn, model: phase.model, effort: phase.effort, agent: agent, fresh: fresh,
      read: read, write: write)
    result.lines = AIModelLimit.preset(for: phase.model)
    guard priced, let price = prices[phase.model] else { return result }
    if let threshold = price.doubleAbove, result.context > threshold { result.doubled = true }
    let official = cost(price, request: result)
    result.official = official
    result.channel = .init(
      fresh: official.fresh * channelRate, read: official.read * channelRate,
      write: official.write * channelRate)
    return result
  }

  private static let dayOffsets = [0, 0, 0, 1, 1, 2, 2, 3, 4, 5]

  private static func requests(_ plan: Plan, seed: Int, slot: Int) -> [AILimitRequest] {
    var random = Generator(state: UInt64(seed + 1) * 7919)
    let dayBack = dayOffsets[slot % dayOffsets.count]
    let finish = Date(
      timeIntervalSince1970: 1_794_200_000 - Double(dayBack) * 86_400 - Double(slot % 3) * 5_400)
    var cursor = finish.addingTimeInterval(-Double(plan.count) * 45)
    var previous = plan.start
    var result: [AILimitRequest] = []
    let baseStep = Double(max(1_000, plan.end - plan.start)) / Double(max(1, plan.count - 1))

    for index in 0..<plan.count {
      if let ttlGap = plan.ttlGaps[index] {
        cursor.addTimeInterval(ttlGap)
      } else if plan.channelMisses.contains(index) {
        cursor.addTimeInterval(12 + random.next() * 14)
      } else {
        cursor.addTimeInterval(18 + random.next() * 32)
      }

      var context: Int
      if index == 0 {
        context = plan.start
      } else if let dropped = plan.contextDrops[index] {
        context = dropped
      } else if let delta = plan.largeInputs[index] {
        context = previous + delta
      } else {
        let jitter = Int(baseStep * (0.75 + random.next() * 0.5))
        context = previous + max(600, jitter)
      }

      let phase = plan.phases.last { $0.from <= index } ?? plan.phases[0]
      let increment = max(400, context - previous)
      var fresh = plan.writes ? 300 + Int(random.next() * 1_100) : min(context, increment)
      let writeShare = 0.08 + random.next() * 0.05
      var write = plan.writes ? min(context - fresh, Int(Double(context) * writeShare)) : 0
      var read = max(0, context - fresh - write)

      let isFullMiss =
        index == 0 || plan.ttlGaps[index] != nil || plan.channelMisses.contains(index)
        || plan.compressAt.contains(index) || plan.switchMisses.contains(index)
      if isFullMiss {
        fresh = plan.writes ? min(context, 1_800) : context
        write = plan.writes ? max(0, context - fresh) : 0
        read = 0
      } else if let delta = plan.largeInputs[index] {
        fresh = plan.writes ? min(delta, 2_000) : delta
        write = plan.writes ? max(0, delta - fresh) : 0
        read = max(0, context - fresh - write)
      }

      let turn: Int? = index < plan.unknownTurns ? nil : index / 5
      var item = request(
        plan: plan, at: cursor, turn: turn, phase: phase, fresh: fresh, read: read,
        write: write, priced: !plan.unpriced.contains(index))
      if plan.compressAt.contains(index) { item.compressed = true }
      result.append(item)

      if let every = plan.subagentEvery, index % every == 3 {
        let size = 18_000 + Int(random.next() * 22_000)
        result.append(
          request(
            plan: plan, at: cursor.addingTimeInterval(1), turn: turn,
            phase: .init(from: 0, model: "claude-haiku-5-5", effort: ""),
            agent: ["Explore", "code-reviewer", "general-purpose"][index / every % 3], fresh: 900,
            read: size - 4_000, write: 3_100))
      }
      previous = context
    }
    return result
  }
}
