import Foundation

/// MECE saving advice classifier used by `AISessionAdvisorMapper` to generate plain verdicts,
/// badges, urgencies, and action comparison options for live sessions.
enum AISessionAdvisorRules {
  struct ModelProfile {
    let limitK: Int
    let doubleTier: Bool
    let readBase100k: Double
    let altModel: String?
    let altReadBase100k: Double?
    let cheapModel: Bool
  }

  struct Input {
    let profile: ModelProfile
    let ctxK: Int
    let totalReqs: Int
    let totalSpend: Double
    let rewriteSpend: Double
    let curStepCost: Double
    let baseStepCost: Double
    let claudePause: Int?
    let claude5mExpired: Bool
    let claudeOver1h: Bool
    let compactOps: Int
    let compressPeaksK: [Int]
    let realizedSave: Double
  }

  struct Advice {
    let group: AISessionAdvisorFilter
    let urgency: AISessionAdvisorUrgency
    let badge: String
    let verdictBold: String
    let verdictSub: String
    let verdictFacts: [AISessionAdvisorFact]
    let defaultHorizon: Int
    let keepFn: (Int) -> Double
    let options: [AISessionAdvisorOption]
    let isPositive: Bool
    let isMuted: Bool
  }

  private static let materialityUSD = 1.0

  static func evaluate(_ input: Input) -> Advice {
    let p = input.profile
    let stepGrowthK = max(
      2.5, min(9.0, Double(max(40, input.ctxK)) / Double(max(12, input.totalReqs)) * 1.4))
    let compactStartK = min(Double(input.ctxK) * 0.45, 48.0)
    let restartStartK = min(Double(input.ctxK) * 0.35, 32.0)
    let compactTicket = max(0.01, input.curStepCost * 1.45 + p.readBase100k * 1.1)
    let restartTicket = max(0.002, p.readBase100k * 0.35)
    let switchTicket = max(0.01, (p.altReadBase100k ?? 0.01) * 3.0)
    let perKRate: Double = {
      let denom = max(25.0, Double(input.ctxK))
      let tierDiv = (p.doubleTier && input.ctxK > p.limitK) ? 2.0 : 1.0
      return max(p.readBase100k / 100.0, (input.curStepCost / tierDiv) / denom)
    }()
    func modeledStep(baseK: Double, step: Int, ratePerK: Double) -> Double {
      let k = min(Double(max(input.ctxK, p.limitK)), baseK + stepGrowthK * Double(max(0, step - 1)))
      let tier = (p.doubleTier && k > Double(p.limitK)) ? 2.0 : 1.0
      return max(0.0004, k * ratePerK * tier)
    }
    let afterCompactStepFn: (Int) -> Double = { step in
      let base = modeledStep(baseK: compactStartK, step: step, ratePerK: perKRate)
      return step == 1 ? compactTicket + base : base
    }
    let afterRestartStepFn: (Int) -> Double = { step in
      let base = modeledStep(baseK: restartStartK, step: step, ratePerK: perKRate)
      return step == 1 ? restartTicket + base : base
    }
    let afterSwitchStep =
      p.altReadBase100k.map { max(0.0005, (Double(input.ctxK) / 100.0) * $0 * 1.15) }

    let overLimit = input.ctxK > p.limitK
    let nearDoubleLimit = p.doubleTier && input.ctxK >= Int(Double(p.limitK) * 0.86) && !overLimit
    let keepFn: (Int) -> Double = { step in
      if input.claude5mExpired && step == 1 {
        return max(input.curStepCost * 8, input.rewriteSpend)
      }
      let k = Double(input.ctxK) + stepGrowthK * Double(max(0, step - 1))
      if nearDoubleLimit && (step > 2 || k > Double(p.limitK)) {
        return max(input.curStepCost * 2.05, k * perKRate * 2.0)
      }
      let tier = (p.doubleTier && k > Double(p.limitK)) ? 2.0 : 1.0
      return max(input.curStepCost, k * perKRate * tier)
    }

    let keep20 = (1...20).reduce(0.0) { $0 + keepFn($1) }
    let compact20 = (1...20).reduce(0.0) { $0 + afterCompactStepFn($1) }
    let restart20 = (1...20).reduce(0.0) { $0 + afterRestartStepFn($1) }
    let est20CompactSave = max(0, keep20 - compact20)
    let est20RestartSave = max(0, keep20 - restart20)
    let est20BestSave = max(est20CompactSave, est20RestartSave)
    let est20SwitchSave =
      afterSwitchStep.map { max(0, input.curStepCost * 20 - (switchTicket + $0 * 20)) } ?? 0
    let ratio = input.baseStepCost > 0 ? input.curStepCost / input.baseStepCost : 1.0
    let multStr = ratio >= 10 ? "\(Int(ratio.rounded()))" : String(format: "%.1f", ratio)
    var paybackSteps = 99
    var kSum = 0.0
    var cSum = 0.0
    for step in 1...10 {
      kSum += keepFn(step)
      cSum += afterCompactStepFn(step)
      if cSum <= kSum {
        paybackSteps = step
        break
      }
    }

    let compactOpt = AISessionAdvisorOption(
      key: "compact",
      label: "压缩上下文（保留记忆 · 摘要费约 \(AISessionAdvisorFormat.money(compactTicket))）",
      shortLabel: "压缩上下文", recommended: true,
      stepCost: afterCompactStepFn)
    let compactAltOpt = AISessionAdvisorOption(
      key: "compact",
      label: "压缩上下文（保留记忆 · 摘要费约 \(AISessionAdvisorFormat.money(compactTicket))）",
      shortLabel: "压缩上下文", recommended: false,
      stepCost: afterCompactStepFn)
    let restartOpt = AISessionAdvisorOption(
      key: "restart", label: "新开会话（换话题最省 · 无摘要费）", shortLabel: "新开会话",
      recommended: true,
      stepCost: afterRestartStepFn)
    let restartAltOpt = AISessionAdvisorOption(
      key: "restart", label: "新开会话（换话题最省 · 无摘要费）", shortLabel: "新开会话",
      recommended: false,
      stepCost: afterRestartStepFn)

    func switchOption(recommended: Bool) -> AISessionAdvisorOption? {
      guard let alt = p.altModel, let swStep = afterSwitchStep else { return nil }
      return AISessionAdvisorOption(
        key: "switch",
        label: "切换 \(alt)（重建费约 \(AISessionAdvisorFormat.money(switchTicket))）",
        shortLabel: "切换 \(shortName(alt))", recommended: recommended,
        stepCost: { $0 == 1 ? switchTicket + swStep : swStep })
    }

    let stepStr = AISessionAdvisorFormat.money(input.curStepCost)
    let ticketStr = AISessionAdvisorFormat.money(compactTicket)
    let multTag = ratio >= 1.35 ? " · \(multStr) 倍" : ""
    let pbTag = paybackSteps <= 10 ? " · \(paybackSteps) 步回本" : ""
    let historyFact: AISessionAdvisorFact? = {
      guard input.compactOps > 0 else { return nil }
      let peakDesc =
        input.compressPeaksK.isEmpty
        ? ""
        : "于 \(input.compressPeaksK.prefix(3).map { "\($0)k" }.joined(separator: "、")) "
      let saveDesc =
        input.realizedSave >= 0.05
        ? " · 约省 \(AISessionAdvisorFormat.money(input.realizedSave))" : ""
      return .init(
        label: "压缩", text: "曾\(peakDesc)压缩 \(input.compactOps) 次\(saveDesc)",
        emphasize: false)
    }()
    func makeFacts(_ cur: String, _ rec: String) -> [AISessionAdvisorFact] {
      var list: [AISessionAdvisorFact] = [
        .init(label: "当前", text: cur, emphasize: true),
        .init(label: "建议", text: rec, emphasize: false),
      ]
      if let historyFact { list.append(historyFact) }
      return list
    }

    if p.cheapModel {
      return Advice(
        group: .ok, urgency: .muted, badge: "费用较低 · 已忽略",
        verdictBold:
          "模型单价极低，\(input.totalReqs) 步共 \(AISessionAdvisorFormat.money(input.totalSpend))",
        verdictSub: "预计可节省不足 $1，已忽略提醒。",
        verdictFacts: makeFacts(
          "\(input.totalReqs) 步共 \(AISessionAdvisorFormat.money(input.totalSpend)) · 单价极低",
          "预计省额不足 $1，无需优化"),
        defaultHorizon: 10, keepFn: keepFn,
        options: [
          .init(
            key: "compact", label: "压缩上下文（20 步节省不足 $1）", shortLabel: "压缩上下文",
            recommended: true, stepCost: afterCompactStepFn)
        ],
        isPositive: false, isMuted: true)
    }

    if overLimit && p.doubleTier {
      var opts = [restartOpt, compactAltOpt]
      if let sw = switchOption(recommended: false) { opts.append(sw) }
      return Advice(
        group: .compact, urgency: .critical, badge: "建议立即新开",
        verdictBold: "上下文已超 \(p.limitK)k 翻倍线 \(input.ctxK - p.limitK)k",
        verdictSub: "建议立即新开或压缩。",
        verdictFacts: makeFacts(
          "\(input.ctxK)k（超 \(p.limitK)k 翻倍线 \(input.ctxK - p.limitK)k）· \(stepStr)/步\(multTag)",
          "立即新开（最省）或压缩（约 \(ticketStr)\(pbTag)）"),
        defaultHorizon: 10, keepFn: keepFn, options: opts, isPositive: false, isMuted: false)
    }

    if nearDoubleLimit {
      var opts = [compactOpt, restartAltOpt]
      if let sw = switchOption(recommended: false) { opts.append(sw) }
      return Advice(
        group: .compact, urgency: .critical, badge: "建议压缩或新开",
        verdictBold: "上下文已达 \(input.ctxK)k，即将超过 \(p.limitK)k 翻倍线",
        verdictSub: "超过后单步费用将翻倍。",
        verdictFacts: makeFacts(
          "\(input.ctxK)k（临近 \(p.limitK)k 翻倍线）· \(stepStr)/步\(multTag)",
          "继续用先压缩（约 \(ticketStr)\(pbTag)）；告一段落直接新开"),
        defaultHorizon: 10, keepFn: keepFn, options: opts, isPositive: false, isMuted: false)
    }

    if input.claude5mExpired {
      let mins = input.claudePause ?? 15
      let extra = max(input.rewriteSpend, input.curStepCost * 6)
      return Advice(
        group: .claudeTTL, urgency: .warn, badge: "5m 缓存已过期",
        verdictBold: "停顿约 \(mins) 分钟触发缓存重写",
        verdictSub: "建议将 Claude 主会话改为 1h 缓存。",
        verdictFacts: makeFacts(
          "停顿约 \(mins) 分钟触发缓存重写 · 多花约 \(AISessionAdvisorFormat.money(extra))",
          "将 Claude 主会话改为 1h 缓存（子代理保持 5m）"),
        defaultHorizon: 10, keepFn: keepFn,
        options: [
          .init(
            key: "ttl1h", label: "将 Claude 主会话改为 1h（子代理保持 5m）",
            shortLabel: "主会话改 1h", recommended: true,
            stepCost: { $0 == 1 ? input.curStepCost * 1.4 : input.curStepCost }),
          restartAltOpt,
        ],
        isPositive: false, isMuted: false)
    }

    if input.claudeOver1h {
      let mins = input.claudePause ?? 70
      return Advice(
        group: .compact, urgency: .warn, badge: "超过 1h 缓存",
        verdictBold: "停顿 \(mins) 分钟已超 1h 缓存",
        verdictSub: "非紧接同一任务建议直接新开。",
        verdictFacts: makeFacts(
          "停顿 \(mins) 分钟 · 已超 1h 缓存有效期",
          "如非紧接同一任务，建议直接新开会话"),
        defaultHorizon: 10, keepFn: keepFn, options: [restartOpt],
        isPositive: false, isMuted: false)
    }

    if let sw = switchOption(recommended: true),
      let alt = p.altModel, let swStep = afterSwitchStep,
      input.totalReqs >= 15, est20SwitchSave >= materialityUSD
    {
      let pct = max(10, Int(((1 - swStep / max(input.curStepCost, 0.0001)) * 100).rounded()))
      return Advice(
        group: .switchModel, urgency: .warn, badge: "建议换 \(shortName(alt))",
        verdictBold: "连续 \(input.totalReqs) 步使用高价模型",
        verdictSub: "建议切换 \(alt)，每步约省 \(pct)%。",
        verdictFacts: makeFacts(
          "\(input.ctxK)k · 连续 \(input.totalReqs) 步高价模型 · \(stepStr)/步",
          "方案确定后切换 \(alt)，每步约省 \(pct)%"),
        defaultHorizon: 10, keepFn: keepFn, options: [sw, compactAltOpt],
        isPositive: false, isMuted: false)
    }

    if overLimit {
      let preferRestart = compactTicket >= 0.30 || input.ctxK >= 450
      var opts = preferRestart ? [restartOpt, compactAltOpt] : [compactOpt, restartAltOpt]
      if let sw = switchOption(recommended: false) { opts.append(sw) }
      let isCritical = ratio >= 6.0 && est20BestSave >= materialityUSD
      let badgeText =
        isCritical ? (preferRestart ? "建议立即新开" : "建议立即压缩") : "超出建议上限"
      let recText =
        preferRestart
        ? "建议优先新开（省摘要费）；需保留记忆再压缩（约 \(ticketStr)\(pbTag)）"
        : "继续用建议压缩（约 \(ticketStr)\(pbTag)）或新开；收尾可先完成"
      return Advice(
        group: .compact, urgency: isCritical ? .critical : .warn,
        badge: badgeText,
        verdictBold: "上下文 \(input.ctxK)k（超限 \(input.ctxK - p.limitK)k）",
        verdictSub: recText,
        verdictFacts: makeFacts(
          "\(input.ctxK)k（超限 \(input.ctxK - p.limitK)k）· \(stepStr)/步\(multTag)", recText),
        defaultHorizon: 10, keepFn: keepFn, options: opts, isPositive: false, isMuted: false)
    }

    if input.ctxK >= 200, ratio >= 3.0, est20BestSave >= 0.50, paybackSteps <= 4 {
      var opts = [compactOpt, restartAltOpt]
      if let sw = switchOption(recommended: false) { opts.append(sw) }
      return Advice(
        group: .compact, urgency: .warn, badge: "成本偏高 · 建议压缩",
        verdictBold: "上下文 \(input.ctxK)k · \(stepStr)/步（\(multStr) 倍）",
        verdictSub: "继续多步建议主动压缩或新开。",
        verdictFacts: makeFacts(
          "\(input.ctxK)k · \(stepStr)/步 · 起步 \(multStr) 倍",
          "继续多步建议压缩（约 \(ticketStr)\(pbTag)）或新开"),
        defaultHorizon: 10, keepFn: keepFn, options: opts, isPositive: false, isMuted: false)
    }

    if input.ctxK >= Int(Double(p.limitK) * 0.75), est20CompactSave >= materialityUSD {
      return Advice(
        group: .hold, urgency: .info, badge: "暂不建议压缩",
        verdictBold: "只剩 1–4 步建议直接完成",
        verdictSub: "步数较少时压缩不划算。",
        verdictFacts: makeFacts(
          "\(input.ctxK)k（未超 \(p.limitK)k 上限）· \(stepStr)/步\(multTag)",
          "只剩 1–4 步直接完成；继续多步再压缩（约 \(ticketStr)）"),
        defaultHorizon: 3, keepFn: keepFn, options: [compactOpt, restartAltOpt],
        isPositive: false, isMuted: false)
    }

    let okRec =
      est20CompactSave >= 0.05
      ? "继续使用即可（20 步压缩最多省 \(AISessionAdvisorFormat.money(est20CompactSave))）"
      : "状态正常，继续使用即可"
    return Advice(
      group: .ok, urgency: .ok, badge: "状态正常",
      verdictBold: "上下文 \(input.ctxK)k 处于合理范围",
      verdictSub: okRec,
      verdictFacts: makeFacts("\(input.ctxK)k · \(stepStr)/步\(multTag)", okRec),
      defaultHorizon: 10, keepFn: keepFn,
      options: [
        .init(
          key: "compact",
          label: "压缩上下文（保留记忆 · 摘要费约 \(ticketStr)）",
          shortLabel: "压缩上下文",
          recommended: false, stepCost: afterCompactStepFn),
        restartAltOpt,
      ],
      isPositive: false, isMuted: false)
  }

  private static func shortName(_ model: String) -> String {
    model.replacingOccurrences(of: "gemini-4-", with: "")
      .replacingOccurrences(of: "claude-", with: "")
  }
}
