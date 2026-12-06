import Foundation
import PaxClient
import PaxCore

/// Maps live daemon `AISessionLimits` + `AISessionCatalogEntry` + detail `AISessionLimitTrend`
/// into the Style-3 `AISessionAdvisorSnapshot` with zero mock values.
@MainActor enum AISessionAdvisorMapper {
  private static let activeWindowSeconds: TimeInterval = 45 * 60
  private static let materialityUSD = 1.0
  private static let sameDayFormatter: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "HH:mm"
    return f
  }()
  private static let multiDayFormatter: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "MM-dd HH:mm"
    return f
  }()

  /// O(1) patch: updates ONLY the single selected item with freshly loaded detail trend,
  /// avoiding O(N) re-mapping across hundreds of sessions when clicking cards!
  static func patchSelected(
    in snapshot: AISessionAdvisorSnapshot,
    all: AISessionLimits,
    fullRetained: AISessionLimits? = nil,
    selectedKey: AISessionKey,
    detail: AISessionLimits?,
    catalogByKey: [AISessionKey: AISessionCatalogEntry],
    now: Date = Date()
  ) -> AISessionAdvisorSnapshot {
    guard
      let idx = snapshot.items.firstIndex(where: { $0.id == selectedKey.id }),
      let row =
        fullRetained?.primary.first(where: {
          $0.cli == selectedKey.cli && $0.sessionID == selectedKey.session
        })
        ?? all.primary.first(where: {
          $0.cli == selectedKey.cli && $0.sessionID == selectedKey.session
        })
    else { return snapshot }
    let mapped = mapRow(
      row, entry: catalogByKey[selectedKey], detail: detail,
      claudeConfig: snapshot.claudeConfig, now: now)
    var items = snapshot.items
    items[idx] = mapped.item
    return AISessionAdvisorSnapshot(
      periodLabel: snapshot.periodLabel,
      isToday: snapshot.isToday,
      liveAvailable: snapshot.liveAvailable,
      saveMultiplier: snapshot.saveMultiplier,
      savedAlready: snapshot.savedAlready,
      savedOps: snapshot.savedOps,
      savedBreakdown: snapshot.savedBreakdown,
      totalSessions: snapshot.totalSessions,
      claudeConfig: snapshot.claudeConfig,
      items: items)
  }

  static func snapshot(
    all: AISessionLimits,
    fullRetained: AISessionLimits? = nil,
    selectedKey: AISessionKey?,
    detail: AISessionLimits?,
    catalog: [AISessionCatalogEntry],
    period: AIUsagePeriod,
    claudeConfig: AISessionClaudeConfig,
    now: Date = Date()
  ) -> AISessionAdvisorSnapshot {
    let catalogByKey = Dictionary(uniqueKeysWithValues: catalog.map { ($0.key, $0) })
    let fullByKey: [AISessionKey: AISessionLimitRow] =
      fullRetained.map {
        Dictionary(
          $0.primary.map { (AISessionKey(cli: $0.cli, session: $0.sessionID), $0) },
          uniquingKeysWith: { first, _ in first })
      } ?? [:]
    var items: [AISessionAdvisorItem] = []
    var compactSaved = 0.0
    var compactOps = 0
    var switchSaved = 0.0
    var switchOps = 0

    for periodRow in all.primary {
      let key = AISessionKey(cli: periodRow.cli, session: periodRow.sessionID)
      let row = fullByKey[key] ?? periodRow
      let detailForRow = key == selectedKey ? detail : nil
      let mapped = mapRow(
        row, entry: catalogByKey[key], detail: detailForRow,
        claudeConfig: claudeConfig, now: now)
      items.append(mapped.item)
      compactSaved += mapped.compactSave
      compactOps += mapped.compactOps
      switchSaved += mapped.switchSave
      switchOps += mapped.switchOps
    }

    items.sort { a, b in
      if a.live != b.live { return a.live }
      let ra = priorityRank(a)
      let rb = priorityRank(b)
      if ra != rb { return ra < rb }
      if abs(a.savings20() - b.savings20()) > 0.05 { return a.savings20() > b.savings20() }
      return a.spent > b.spent
    }

    let breakdown = AISessionAdvisorSavedBreakdown(
      compactAmount: compactSaved, compactOps: compactOps,
      switchAmount: switchSaved, switchOps: switchOps)
    return AISessionAdvisorSnapshot(
      periodLabel: label(for: period),
      isToday: period == .today,
      liveAvailable: items.contains(where: \.live),
      saveMultiplier: 1.0,
      savedAlready: breakdown.totalAmount,
      savedOps: breakdown.totalOps,
      savedBreakdown: breakdown,
      totalSessions: max(all.summary.sessions, items.count),
      claudeConfig: claudeConfig,
      items: items)
  }

  private static func mapRow(
    _ row: AISessionLimitRow,
    entry: AISessionCatalogEntry?,
    detail: AISessionLimits?,
    claudeConfig: AISessionClaudeConfig,
    now: Date
  ) -> (
    item: AISessionAdvisorItem,
    compactSave: Double, compactOps: Int,
    switchSave: Double, switchOps: Int
  ) {
    let profile = modelProfile(row.model, line: row.lines)
    let trendReqs = detail?.trend?.requests ?? []
    let lastAt = row.latestAt ?? trendReqs.last?.request.at ?? entry?.lastActivity
    let live = lastAt.map { now.timeIntervalSince($0) <= activeWindowSeconds } ?? false

    let bandReqs = max(1, row.cacheBands.reduce(0) { $0 + $1.requests })
    let totalReqs = max(bandReqs, trendReqs.count)
    let bandSpend = row.cacheBands.reduce(0.0) { $0 + $1.money.official }
    let trendSpend = trendReqs.reduce(0.0) {
      let c = $1.request.totals.costs
      return $0 + c[0] + c[1] + c[2] + c[3]
    }
    let totalSpend = row.totalSpend ?? max(bandSpend, trendSpend)
    let rewriteSpend = row.cacheBands.count > 1 ? row.cacheBands[1].money.official : 0
    let overSpendBand = row.cacheBands.count > 2 ? row.cacheBands[2].money.official : 0
    let overReqs = row.cacheBands.count > 2 ? row.cacheBands[2].requests : 0

    let ctxK = resolveContextK(
      row: row, detail: detail, profile: profile, overReqs: overReqs, trendReqs: trendReqs)
    let curStepCost = resolveStepCost(
      row: row, ctxK: ctxK, profile: profile, trendReqs: trendReqs)
    let baseStepCost = resolveBaselineStepCost(
      row: row, profile: profile, curStepCost: curStepCost, trendReqs: trendReqs)

    let claudePause = row.claudePauseMinutes ?? detectClaudePause(cli: row.cli, requests: trendReqs)
    let isClaude = row.cli.lowercased().contains("claude")
    let claude5mExpired =
      isClaude && !claudeConfig.isMainOneHour
      && ((claudePause ?? 0) >= 5 && (claudePause ?? 0) <= 60
        || (claudePause == nil && rewriteSpend >= materialityUSD && overSpendBand < materialityUSD))
    let claudeOver1h = isClaude && (claudePause ?? 0) > 60

    let compactSave = row.savedCompactUSD ?? 0
    let compactOps = row.savedCompactOps
    let switchSave = row.savedSwitchUSD ?? 0
    let switchOps = row.savedSwitchOps
    let realizedSave = compactSave + switchSave
    let compressEvents = detectCompressions(requests: trendReqs)
    let displayCompactOps = max(compactOps, compressEvents.count)

    let advice = AISessionAdvisorRules.evaluate(
      .init(
        profile: profile, ctxK: ctxK, totalReqs: totalReqs, totalSpend: totalSpend,
        rewriteSpend: rewriteSpend, curStepCost: curStepCost, baseStepCost: baseStepCost,
        claudePause: claudePause, claude5mExpired: claude5mExpired, claudeOver1h: claudeOver1h,
        compactOps: displayCompactOps, compressPeaksK: compressEvents.map(\.fromK),
        realizedSave: realizedSave))

    let milestones = buildMilestones(
      row: row, detail: detail, ctxK: ctxK, limitK: profile.limitK,
      curStepCost: curStepCost, baseStepCost: baseStepCost, claudePause: claudePause,
      compressEvents: compressEvents)

    let item = AISessionAdvisorItem(
      id: AISessionKey(cli: row.cli, session: row.sessionID).id,
      live: live,
      lastSeen: formatLastSeen(lastAt, now: now),
      cli: AIClientMark.shortName(row.cli),
      title: cleanTitle(row: row, entry: entry),
      model: row.model.isEmpty ? "—" : row.model,
      group: advice.group,
      badge: advice.badge,
      urgency: advice.urgency,
      ctxK: ctxK,
      limitK: profile.limitK,
      hasDoubleTier: profile.doubleTier,
      stepsSoFar: totalReqs,
      spent: totalSpend,
      defaultHorizon: advice.defaultHorizon,
      verdictBold: advice.verdictBold,
      verdictSub: advice.verdictSub,
      verdictFacts: advice.verdictFacts,
      keepStepCost: advice.keepFn,
      options: advice.options,
      milestones: milestones,
      isPositive: advice.isPositive,
      isMuted: advice.isMuted,
      claudePauseMinutes: isClaude ? claudePause : nil,
      baselineStepCost: baseStepCost,
      compactOps: displayCompactOps,
      realizedSave: realizedSave)

    return (item, compactSave, compactOps, switchSave, switchOps)
  }

  private static func resolveContextK(
    row: AISessionLimitRow, detail: AISessionLimits?,
    profile: AISessionAdvisorRules.ModelProfile, overReqs: Int,
    trendReqs: [AISessionLimitRequest]
  ) -> Int {
    if let latest = row.latestContext, latest > 0 {
      return max(1, Int((Double(latest) / 1000).rounded()))
    }
    if let cur = detail?.summary.current, cur.context > 0 {
      return max(1, Int((Double(cur.context) / 1000).rounded()))
    }
    if let lastIn = trendReqs.last?.request.totals.input, lastIn > 0 {
      return max(1, Int((Double(lastIn) / 1000).rounded()))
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
    row: AISessionLimitRow, ctxK: Int, profile: AISessionAdvisorRules.ModelProfile,
    trendReqs: [AISessionLimitRequest]
  ) -> Double {
    if let latest = row.latestStepCost, latest > 0 {
      return max(0.0005, latest)
    }
    if let warm = trendReqs.reversed().first(where: {
      $0.cacheBand != 1 && $0.request.totals.costs[1] > 0
    }) {
      let c = warm.request.totals.costs
      return max(0.0005, c[0] + c[1] + c[2])
    }
    let tierMult = (profile.doubleTier && ctxK > profile.limitK) ? 2.0 : 1.0
    return max(0.0005, (Double(ctxK) / 100.0) * profile.readBase100k * tierMult * 1.15)
  }

  private static func resolveBaselineStepCost(
    row: AISessionLimitRow, profile: AISessionAdvisorRules.ModelProfile,
    curStepCost: Double, trendReqs: [AISessionLimitRequest]
  ) -> Double {
    let normalFloor = max(0.001, (row.lines?.readBaseline ?? profile.readBase100k) * 0.6)
    if let base = row.baselineStepCost, base > 0 {
      return max(normalFloor, base)
    }
    if let earlyWarm = trendReqs.prefix(8).first(where: {
      $0.cacheBand != 1 && $0.request.totals.costs[1] > 0 && $0.request.totals.input >= 15_000
    }) {
      let c = earlyWarm.request.totals.costs
      return max(normalFloor, c[0] + c[1] + c[2])
    }
    if let rb = row.lines?.readBaseline, rb > 0 {
      return rb
    }
    if let rm = row.readMultiple, rm > 0.2 {
      return max(normalFloor, curStepCost / rm)
    }
    return max(0.0005, profile.readBase100k * 0.85)
  }

  private struct CompressionEvent {
    let step: Int
    let fromK: Int
    let toK: Int
  }

  private static func detectCompressions(requests: [AISessionLimitRequest]) -> [CompressionEvent] {
    guard requests.count >= 2 else { return [] }
    var out: [CompressionEvent] = []
    for i in 1..<requests.count {
      let prev = requests[i - 1]
      let cur = requests[i]
      let sameModel = cur.request.model == prev.request.model && cur.request.model != "unknown"
      let newTurn = prev.turnNumber == nil || cur.turnNumber != prev.turnNumber
      let flagDrop = cur.compressed && (!prev.compressed || newTurn)
      let prevIn = prev.request.totals.input
      let curIn = cur.request.totals.input
      let sharpDrop = sameModel && prevIn >= 120_000 && curIn > 0 && curIn <= prevIn * 55 / 100
      if flagDrop || sharpDrop {
        let fromK = max(1, Int((Double(prevIn) / 1000).rounded()))
        let toK = max(1, Int((Double(curIn) / 1000).rounded()))
        out.append(.init(step: i + 1, fromK: fromK, toK: toK))
      }
    }
    return out
  }

  private static func buildMilestones(
    row: AISessionLimitRow, detail: AISessionLimits?, ctxK: Int, limitK: Int,
    curStepCost: Double, baseStepCost: Double, claudePause: Int?,
    compressEvents: [CompressionEvent]
  ) -> [AISessionAdvisorMilestone] {
    var out: [AISessionAdvisorMilestone] = []
    if let reqs = detail?.trend?.requests, !reqs.isEmpty {
      let firstK = max(1, Int((Double(reqs[0].request.totals.input) / 1000).rounded()))
      let c = reqs[0].request.totals.costs
      out.append(
        .init(
          urgency: .muted, at: "第 1 步",
          text: "上下文 \(firstK)k，每步约 \(AISessionAdvisorFormat.money(c[0] + c[1] + c[2]))"))
      if let overIdx = detail?.trend?.overStart, overIdx >= 0, overIdx < reqs.count {
        out.append(
          .init(urgency: .critical, at: "第 \(overIdx + 1) 步", text: "上下文超过 \(limitK)k 上限"))
      }
      for ev in compressEvents.suffix(3) {
        out.append(
          .init(
            urgency: .ok, at: "第 \(ev.step) 步",
            text: "触发上下文压缩（\(ev.fromK)k → \(ev.toK)k）"))
      }
      if let sw = detail?.trend?.switches.last(where: { $0.kind != "compress" }) {
        let txt =
          sw.kind == "effort" ? "调整推理强度至 \(sw.to)" : "切换模型至 \(sw.to)"
        out.append(.init(urgency: .ok, at: "第 \(sw.index + 1) 步", text: txt))
      }
      if let mins = claudePause, mins >= 5 {
        out.append(
          .init(
            urgency: mins > 60 ? .warn : .info, at: "停顿间隔 \(mins) 分钟",
            text: "期间发生缓存重新写入"))
      }
      let ratio = baseStepCost > 0 ? curStepCost / baseStepCost : 1.0
      let multNote = ratio >= 1.35 ? "（起步 \(String(format: "%.1f", ratio)) 倍）" : ""
      out.append(
        .init(
          urgency: ctxK > limitK ? .critical : (ratio >= 3.0 ? .warn : .ok),
          at: "当前第 \(reqs.count) 步",
          text: "上下文 \(ctxK)k，每步约 \(AISessionAdvisorFormat.money(curStepCost))\(multNote)"))
      return Array(out.prefix(6))
    }

    let totalReqs = max(1, row.cacheBands.reduce(0) { $0 + $1.requests })
    let spent = row.totalSpend ?? row.cacheBands.reduce(0.0) { $0 + $1.money.official }
    let overReqs = row.cacheBands.count > 2 ? row.cacheBands[2].requests : 0
    out.append(
      .init(
        urgency: .muted, at: "累计 \(totalReqs) 步",
        text: "总花费 \(AISessionAdvisorFormat.money(spent))"))
    if row.savedCompactOps > 0 {
      out.append(
        .init(urgency: .ok, at: "曾压缩 \(row.savedCompactOps) 次", text: "点击加载后查看每次压缩水位"))
    }
    if overReqs > 0 {
      out.append(
        .init(urgency: .critical, at: "超限 \(overReqs) 步", text: "上下文曾超过 \(limitK)k 上限"))
    }
    return out
  }

  private static func detectClaudePause(cli: String, requests: [AISessionLimitRequest]) -> Int? {
    guard cli.lowercased().contains("claude"), requests.count >= 2 else { return nil }
    var maxPauseMin: Int?
    for i in 1..<requests.count where requests[i].cacheBand == 1 {
      let gap = Int(
        (requests[i].request.at.timeIntervalSince(requests[i - 1].request.at) / 60).rounded())
      if gap >= 5 { maxPauseMin = max(maxPauseMin ?? 0, gap) }
    }
    return maxPauseMin
  }

  private static func modelProfile(_ model: String, line: AISessionModelLimit?)
    -> AISessionAdvisorRules.ModelProfile
  {
    let m = model.lowercased()
    let lineK = line.map { max(50, Int((Double($0.limit) / 1000).rounded())) }
    let lineBase = line?.readBaseline
    switch m {
    case "gpt-6-astra":
      return .init(
        limitK: lineK ?? 272, doubleTier: true, readBase100k: lineBase ?? 0.10,
        altModel: "gpt-6.1-sol", altReadBase100k: 0.01, cheapModel: false)
    case "gpt-6.2-astra":
      return .init(
        limitK: lineK ?? 272, doubleTier: true, readBase100k: lineBase ?? 0.04,
        altModel: "gpt-6.1-sol", altReadBase100k: 0.01, cheapModel: false)
    case "gpt-6.1-sol", "gpt-6.2-sol":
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

  private static func cleanTitle(row: AISessionLimitRow, entry: AISessionCatalogEntry?) -> String {
    let raw = [entry?.title, row.title, row.rawTitle]
      .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
      .first { !$0.isEmpty }
    guard let raw else { return "会话 \(row.sessionID.prefix(10))" }
    let single = raw.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
      .joined(separator: " ")
    return single.count > 36 ? String(single.prefix(35)) + "…" : single
  }

  private static func formatLastSeen(_ date: Date?, now: Date) -> String {
    guard let date, date > .distantPast else { return "" }
    let diff = Int(now.timeIntervalSince(date))
    if diff < 90 { return "刚刚" }
    if diff < 3600 { return "\(max(1, diff / 60)) 分钟前" }
    let fmt = Calendar.current.isDate(date, inSameDayAs: now) ? sameDayFormatter : multiDayFormatter
    return fmt.string(from: date)
  }

  private static func priorityRank(_ item: AISessionAdvisorItem) -> Int {
    switch item.urgency {
    case .critical: 0
    case .warn: 1
    case .info: 2
    case .ok: 3
    case .muted: 4
    }
  }

  private static func label(for period: AIUsagePeriod) -> String {
    switch period {
    case .today: "今日"
    case .yesterday: "昨日"
    case .week: "本周"
    case .month: "本月"
    case .year: "本年"
    case .custom: "所选时段"
    }
  }
}
