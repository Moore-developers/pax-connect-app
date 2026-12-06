import Foundation
import PaxClient

/// Evaluates retained `AISessionLimitRow` records into active monitor items using the exact
/// same thresholds, pricing assumptions, and plain wording as the main session advisor page.
public enum AISessionMonitorEvaluator {
  public static let activeWindowSeconds: TimeInterval = 45 * 60
  private static let materialityUSD = 1.0
  private static let rewriteThresholdUSD = 0.30

  private struct ModelProfile {
    let limitK: Int
    let doubleTier: Bool
    let readBase100k: Double
    let altModel: String?
    let altReadBase100k: Double?
    let cheapModel: Bool
  }

  public static func snapshot(
    limits: AISessionLimits,
    claudeMainOneHour: Bool,
    mutedIDs: Set<String>,
    recentRecoveries: [String: AISessionMonitorRecovery] = [:],
    now: Date = Date()
  ) -> AISessionMonitorSnapshot {
    var rowsWithTime: [(AISessionLimitRow, Date, Bool)] = []
    for row in limits.primary {
      let lastAt = row.latestAt ?? .distantPast
      let active =
        row.latestAt.map { now.timeIntervalSince($0) <= activeWindowSeconds } ?? false
      rowsWithTime.append((row, lastAt, active))
    }
    let latestSessionID = rowsWithTime.max(by: { $0.1 < $1.1 })?.0.id

    var items: [AISessionMonitorItem] = []
    items.reserveCapacity(rowsWithTime.count)
    for (row, lastAt, active) in rowsWithTime {
      let key = AISessionKey(cli: row.cli, session: row.sessionID)
      let isMuted = mutedIDs.contains(key.id)
      let isLatest = row.id == latestSessionID
      items.append(
        evaluateRow(
          row, key: key, lastAt: lastAt, claudeMainOneHour: claudeMainOneHour,
          isMuted: isMuted, isLatest: isLatest, isActive: active,
          recentRecovery: recentRecoveries[key.id]))
    }

    items.sort { a, b in
      if a.isActive != b.isActive { return a.isActive }
      if a.isMuted != b.isMuted { return !a.isMuted }
      if a.severity != b.severity { return a.severity > b.severity }
      if abs(a.savings20USD - b.savings20USD) > 0.05 { return a.savings20USD > b.savings20USD }
      return a.lastActivity > b.lastActivity
    }

    let activeCount = items.filter(\.isActive).count
    let riskCount = items.filter {
      !$0.isMuted && ($0.severity == .critical || $0.severity == .warnNear)
    }.count
    let rewriteCount = items.filter { !$0.isMuted && $0.severity == .warnRewrite }.count
    let totalSave20 = items.filter { !$0.isMuted && $0.severity >= .hint && $0.savings20USD >= 1 }
      .reduce(0.0) { $0 + $1.savings20USD }
    let topRisk =
      items.first { $0.isActive && !$0.isMuted && $0.severity.needsAttention }
      ?? items.first { !$0.isMuted && $0.severity.needsAttention }
    let latest = items.first(where: \.isLatest) ?? items.first

    return AISessionMonitorSnapshot(
      items: items, totalActive: activeCount > 0 ? activeCount : items.count, riskCount: riskCount,
      rewriteCount: rewriteCount, totalSave20USD: totalSave20, topRiskItem: topRisk,
      latestItem: latest, claudeMainOneHour: claudeMainOneHour, evaluatedAt: now)
  }

  private static func evaluateRow(
    _ row: AISessionLimitRow, key: AISessionKey, lastAt: Date,
    claudeMainOneHour: Bool, isMuted: Bool, isLatest: Bool, isActive: Bool,
    recentRecovery: AISessionMonitorRecovery?
  ) -> AISessionMonitorItem {
    let profile = modelProfile(row.model, line: row.lines)
    let totalReqs = max(1, row.cacheBands.reduce(0) { $0 + $1.requests })
    let normalMoney = row.cacheBands.first?.money.official ?? 0
    let rewriteSpend = row.cacheBands.count > 1 ? row.cacheBands[1].money.official : 0
    let overReqs = row.cacheBands.count > 2 ? row.cacheBands[2].requests : 0
    let totalInputMoney = row.cacheBands.reduce(0.0) { $0 + $1.money.official }
    let cacheHitPct =
      totalInputMoney > 0
      ? max(0, min(100, Int(((normalMoney / totalInputMoney) * 100).rounded())))
      : 100

    let ctxK = resolveContextK(row: row, profile: profile, overReqs: overReqs)
    let curStep = resolveStepCost(row: row, ctxK: ctxK, profile: profile)
    let baseStep = resolveBaselineStepCost(row: row, profile: profile, curStepCost: curStep)
    let ratio = baseStep > 0 ? curStep / baseStep : 1.0
    let multStr = ratio >= 10 ? "\(Int(ratio.rounded()))" : String(format: "%.1f", ratio)

    let stepGrowthK = max(
      2.5, min(9.0, Double(max(40, ctxK)) / Double(max(12, totalReqs)) * 1.4))
    let compactStartK = min(Double(ctxK) * 0.45, 48.0)
    let restartStartK = min(Double(ctxK) * 0.35, 32.0)
    let compactTicket = max(0.01, curStep * 1.45 + profile.readBase100k * 1.1)
    let restartTicket = max(0.002, profile.readBase100k * 0.35)
    let switchTicket = max(0.01, (profile.altReadBase100k ?? 0.01) * 3.0)
    let perKRate: Double = {
      let denom = max(25.0, Double(ctxK))
      let tierDiv = (profile.doubleTier && ctxK > profile.limitK) ? 2.0 : 1.0
      return max(profile.readBase100k / 100.0, (curStep / tierDiv) / denom)
    }()
    func modeledStep(baseK: Double, step: Int) -> Double {
      let k = min(Double(max(ctxK, profile.limitK)), baseK + stepGrowthK * Double(max(0, step - 1)))
      let tier = (profile.doubleTier && k > Double(profile.limitK)) ? 2.0 : 1.0
      return max(0.0004, k * perKRate * tier)
    }
    let afterCompact: (Int) -> Double = { step in
      let b = modeledStep(baseK: compactStartK, step: step)
      return step == 1 ? compactTicket + b : b
    }
    let afterRestart: (Int) -> Double = { step in
      let b = modeledStep(baseK: restartStartK, step: step)
      return step == 1 ? restartTicket + b : b
    }
    let afterSwitchStep =
      profile.altReadBase100k.map { max(0.0005, (Double(ctxK) / 100.0) * $0 * 1.15) }

    let overLimit = ctxK > profile.limitK
    let nearDoubleLimit =
      profile.doubleTier && ctxK >= Int(Double(profile.limitK) * 0.86) && !overLimit
    let isClaude = row.cli.lowercased().contains("claude")
    let claude5mExpired =
      isClaude && !claudeMainOneHour && (row.claudePauseMinutes ?? 0) >= 6
      && rewriteSpend >= rewriteThresholdUSD
    let claudeOver1h =
      isClaude && claudeMainOneHour && (row.claudePauseMinutes ?? 0) >= 62
      && rewriteSpend >= rewriteThresholdUSD

    let keepFn: (Int) -> Double = { step in
      if claude5mExpired && step == 1 { return max(curStep * 8, rewriteSpend) }
      let k = Double(ctxK) + stepGrowthK * Double(max(0, step - 1))
      if nearDoubleLimit && (step > 2 || k > Double(profile.limitK)) {
        return max(curStep * 2.05, k * perKRate * 2.0)
      }
      let tier = (profile.doubleTier && k > Double(profile.limitK)) ? 2.0 : 1.0
      return max(curStep, k * perKRate * tier)
    }

    let keep20 = (1...20).reduce(0.0) { $0 + keepFn($1) }
    let compact20 = (1...20).reduce(0.0) { $0 + afterCompact($1) }
    let restart20 = (1...20).reduce(0.0) { $0 + afterRestart($1) }
    let bestSave20 = max(0, max(keep20 - compact20, keep20 - restart20))
    let switchSave20 =
      afterSwitchStep.map { max(0, curStep * 20 - (switchTicket + $0 * 20)) } ?? 0

    var paybackSteps = 99
    var kSum = 0.0
    var cSum = 0.0
    for step in 1...10 {
      kSum += keepFn(step)
      cSum += afterCompact(step)
      if cSum <= kSum {
        paybackSteps = step
        break
      }
    }

    let ticketStr = formatMoney(compactTicket)
    let stepStr = formatMoney(curStep)
    let pbStr = paybackSteps <= 10 ? " · \(paybackSteps) 次回本" : ""
    let title = cleanTitle(row)
    let compactCount = max(row.compactCount, row.savedCompactOps)
    let compactCostUSD = row.compactCostUSD ?? 0
    let savedCompactUSD = row.savedCompactUSD ?? 0
    let rewriteNote =
      rewriteSpend >= rewriteThresholdUSD ? "，且缓存重写多花 \(formatMoney(rewriteSpend))" : ""

    let severity: AISessionMonitorSeverity
    let badge: String
    let summary: String
    let action: AISessionMonitorAction

    if profile.cheapModel {
      severity = .ignored
      badge = "费用较低 · 已忽略"
      summary = "模型单价极低，预计再聊 20 次节省不足 $1，已忽略提醒。"
      action = compactAction(cli: row.cli, ticketStr: ticketStr, pbStr: "")
    } else if overLimit && profile.doubleTier {
      severity = .critical
      badge = "建议立即新开"
      summary =
        "上下文已超 \(profile.limitK)k 翻倍线 \(ctxK - profile.limitK)k\(rewriteNote)，建议立即新开或压缩。"
      action = restartAction(cli: row.cli, save20: bestSave20)
    } else if nearDoubleLimit && bestSave20 >= materialityUSD {
      severity = .warnNear
      badge = "建议压缩或新开"
      summary =
        "上下文已达 \(ctxK)k，即将超过 \(profile.limitK)k 翻倍线，超过后每次请求费用将翻倍。"
      action = compactAction(cli: row.cli, ticketStr: ticketStr, pbStr: pbStr)
    } else if claude5mExpired {
      severity = .warnRewrite
      badge = "5m 缓存已过期"
      let mins = row.claudePauseMinutes ?? 15
      summary =
        "停顿约 \(mins) 分钟触发缓存重写（多花约 \(formatMoney(rewriteSpend))），建议将 Claude 主会话改为 1h 缓存。"
      action = AISessionMonitorAction(
        kind: .claudeTTL1h, title: "查看 1h 缓存配置（只读）", shortTitle: "改 1h 缓存",
        copyText: "\"ANTHROPIC_PROMPT_CACHE_TTL\": \"1h\"")
    } else if claudeOver1h {
      severity = .warnRewrite
      badge = "超过 1h 缓存"
      let mins = row.claudePauseMinutes ?? 70
      summary = "停顿 \(mins) 分钟已超 1h 缓存，如非紧接同一任务建议直接新开会话。"
      action = restartAction(cli: row.cli, save20: bestSave20)
    } else if overLimit {
      let preferRestart = compactTicket >= 0.30 || ctxK >= 450 || compactCount >= 2
      let isCrit = ratio >= 6.0 && bestSave20 >= materialityUSD
      severity = isCrit ? .critical : (bestSave20 >= materialityUSD ? .warnNear : .hint)
      badge = isCrit ? (preferRestart ? "建议立即新开" : "建议立即压缩") : "超出建议上限"
      let tail = preferRestart ? "建议直接新开交接。" : "继续多轮建议压缩或新开。"
      summary =
        "上下文已超 \(profile.limitK)k 建议上限 \(ctxK - profile.limitK)k\(rewriteNote)，\(tail)"
      action =
        preferRestart
        ? restartAction(cli: row.cli, save20: bestSave20)
        : compactAction(cli: row.cli, ticketStr: ticketStr, pbStr: pbStr)
    } else if rewriteSpend >= rewriteThresholdUSD && cacheHitPct < 75
      && bestSave20 >= materialityUSD
    {
      severity = .warnRewrite
      badge = "缓存重写成本偏高"
      summary = "本会话缓存重写多花 \(formatMoney(rewriteSpend))，继续多轮建议压缩或新开。"
      action = compactAction(cli: row.cli, ticketStr: ticketStr, pbStr: pbStr)
    } else if let alt = profile.altModel, let swStep = afterSwitchStep,
      totalReqs >= 15, switchSave20 >= materialityUSD
    {
      severity = .hint
      let pct = max(10, Int(((1 - swStep / max(curStep, 0.0001)) * 100).rounded()))
      badge = "建议换 \(shortModelName(alt))"
      summary = "连续 \(totalReqs) 次请求使用高价模型，方案确定后切换 \(alt) 每次约省 \(pct)%。"
      action = AISessionMonitorAction(
        kind: .switchModel, title: "复制切换 \(shortModelName(alt))",
        shortTitle: "换低价模型", copyText: "/model \(alt)")
    } else if ctxK >= 200, ratio >= 3.0, bestSave20 >= 0.50, paybackSteps <= 4 {
      severity = .hint
      badge = "成本偏高 · 建议压缩"
      summary = "上下文 \(ctxK)k · 每次请求 \(stepStr)（起步 \(multStr) 倍），继续多轮建议压缩或新开。"
      action = compactAction(cli: row.cli, ticketStr: ticketStr, pbStr: pbStr)
    } else {
      severity = .ok
      badge = "状态正常"
      if let rec = recentRecovery {
        summary =
          "已从 \(rec.fromContextK)k 压缩至 \(rec.toContextK)k，每次请求费用 \(formatMoney(rec.fromStepCost)) → \(formatMoney(rec.toStepCost))（省 \(rec.dropPercent)%），继续使用即可。"
      } else if compactCount > 0 {
        summary = "本会话已压缩 \(compactCount) 次，当前上下文 \(ctxK)k 处于合理范围，继续使用即可。"
      } else {
        summary = "上下文 \(ctxK)k 处于合理范围，继续使用即可。"
      }
      action = compactAction(cli: row.cli, ticketStr: ticketStr, pbStr: "")
    }

    let effectiveCompactCount = max(compactCount, recentRecovery?.compactOps ?? 0)
    let effectiveCompactCost =
      compactCostUSD > 0 ? compactCostUSD : (recentRecovery?.compactCostUSD ?? 0)

    return AISessionMonitorItem(
      id: key.id, key: key, cli: row.cli, projectName: row.projectName, title: title,
      model: row.model, contextK: ctxK, limitK: profile.limitK, doubleTier: profile.doubleTier,
      stepCost: curStep, baseStepCost: baseStep, steps: totalReqs, cacheHitPct: cacheHitPct,
      rewriteSpend: rewriteSpend,
      savings20USD: severity == .hint && action.kind == .switchModel ? switchSave20 : bestSave20,
      compactTicketUSD: compactTicket, paybackSteps: paybackSteps, severity: severity,
      badge: badge, summary: summary, action: action, isMuted: isMuted, isLatest: isLatest,
      isActive: isActive, lastActivity: lastAt, claudePauseMinutes: row.claudePauseMinutes,
      compactCount: effectiveCompactCount, compactCostUSD: effectiveCompactCost,
      savedCompactUSD: savedCompactUSD, recentRecovery: severity == .ok ? recentRecovery : nil)
  }

  private static func compactAction(cli: String, ticketStr: String, pbStr: String)
    -> AISessionMonitorAction
  {
    let prompt = AISessionPromptTemplates.compactPrompt(for: cli)
    _ = (ticketStr, pbStr)
    return AISessionMonitorAction(
      kind: .compact, title: "压缩处理", shortTitle: "压缩处理", copyText: prompt.copyText)
  }

  private static func restartAction(cli: String, save20: Double) -> AISessionMonitorAction {
    let prompt = AISessionPromptTemplates.handoffPrompt(for: cli)
    _ = save20
    return AISessionMonitorAction(
      kind: .restart, title: "新开交接", shortTitle: "新开交接", copyText: prompt.copyText)
  }

  private static func modelProfile(_ model: String, line: AISessionModelLimit?) -> ModelProfile {
    let m = model.lowercased()
    let lineK = line.map { max(50, Int((Double($0.limit) / 1000).rounded())) }
    let lineBase = line?.readBaseline
    switch m {
    case "gpt-6.2-astra", "gpt-6-astra":
      return .init(
        limitK: lineK ?? 272, doubleTier: true, readBase100k: lineBase ?? 0.04,
        altModel: "gpt-6.2-sol", altReadBase100k: 0.01, cheapModel: false)
    case "gpt-6.2-sol", "gpt-6.1-sol":
      return .init(
        limitK: lineK ?? 272, doubleTier: true, readBase100k: lineBase ?? 0.01,
        altModel: nil, altReadBase100k: nil, cheapModel: false)
    case "gpt-6.1-terra":
      return .init(
        limitK: lineK ?? 272, doubleTier: true, readBase100k: lineBase ?? 0.005,
        altModel: nil, altReadBase100k: nil, cheapModel: false)
    case "claude-opus-5-5", "claude-fable-5-2":
      return .init(
        limitK: lineK ?? 200, doubleTier: false, readBase100k: lineBase ?? 0.02,
        altModel: "claude-sonnet-5-5", altReadBase100k: 0.01, cheapModel: false)
    case "claude-sonnet-5-5", "claude-sonnet-5":
      return .init(
        limitK: lineK ?? 250, doubleTier: false, readBase100k: lineBase ?? 0.01,
        altModel: nil, altReadBase100k: nil, cheapModel: false)
    case "gemini-4-neon", "gemini-4-carbon", "gemini-4-argon":
      return .init(
        limitK: lineK ?? 350, doubleTier: false, readBase100k: lineBase ?? 0.015,
        altModel: "gemini-4-hydrogen", altReadBase100k: 0.0075, cheapModel: false)
    case "gemini-4-hydrogen":
      return .init(
        limitK: lineK ?? 350, doubleTier: false, readBase100k: lineBase ?? 0.0075,
        altModel: nil, altReadBase100k: nil, cheapModel: false)
    default:
      if m.hasPrefix("deepseek") || m.contains("haiku") {
        return .init(
          limitK: lineK ?? (m.contains("haiku") ? 100 : 300), doubleTier: m.contains("haiku"),
          readBase100k: lineBase ?? 0.0003, altModel: nil, altReadBase100k: nil, cheapModel: true)
      }
      return .init(
        limitK: lineK ?? (m.hasPrefix("gpt-") ? 272 : 200), doubleTier: m.hasPrefix("gpt-"),
        readBase100k: lineBase ?? 0.015, altModel: nil, altReadBase100k: nil, cheapModel: false)
    }
  }

  private static func resolveContextK(
    row: AISessionLimitRow, profile: ModelProfile, overReqs: Int
  ) -> Int {
    if let latest = row.latestContext, latest > 0 {
      return max(1, Int((Double(latest) / 1000).rounded()))
    }
    if let rm = row.readMultiple, rm > 0 {
      let est =
        (profile.doubleTier && overReqs > 0)
        ? max(Double(profile.limitK) + 20, rm * 50)
        : rm * 100
      return max(10, Int(est.rounded()))
    }
    if overReqs > 0 { return Int(Double(profile.limitK) * 1.2) }
    return max(25, Int(Double(profile.limitK) * 0.48))
  }

  private static func resolveStepCost(
    row: AISessionLimitRow, ctxK: Int, profile: ModelProfile
  ) -> Double {
    if let latest = row.latestStepCost, latest > 0 { return max(0.0005, latest) }
    let tierMult = (profile.doubleTier && ctxK > profile.limitK) ? 2.0 : 1.0
    return max(0.0005, (Double(ctxK) / 100.0) * profile.readBase100k * tierMult * 1.15)
  }

  private static func resolveBaselineStepCost(
    row: AISessionLimitRow, profile: ModelProfile, curStepCost: Double
  ) -> Double {
    let normalFloor = max(0.001, (row.lines?.readBaseline ?? profile.readBase100k) * 0.6)
    if let base = row.baselineStepCost, base > 0 { return max(normalFloor, base) }
    if let rb = row.lines?.readBaseline, rb > 0 { return rb }
    if let rm = row.readMultiple, rm > 0.2 { return max(normalFloor, curStepCost / rm) }
    return max(0.0005, profile.readBase100k * 0.85)
  }

  private static func cleanTitle(_ row: AISessionLimitRow) -> String {
    let raw = [row.title, row.rawTitle]
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .first { !$0.isEmpty }
    guard let raw else { return "会话 \(row.sessionID.prefix(10))" }
    let single = raw.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
      .joined(separator: " ")
    return single.count > 36 ? String(single.prefix(35)) + "…" : single
  }

  private static func shortModelName(_ model: String) -> String {
    model.replacingOccurrences(of: "gemini-4-", with: "")
      .replacingOccurrences(of: "claude-", with: "")
  }

  public static func formatMoney(_ amount: Double) -> String {
    if amount >= 100 { return String(format: "$%.0f", amount) }
    if amount >= 10 { return String(format: "$%.1f", amount) }
    if amount >= 0.01 { return String(format: "$%.2f", amount) }
    return String(format: "$%.3f", amount)
  }
}
