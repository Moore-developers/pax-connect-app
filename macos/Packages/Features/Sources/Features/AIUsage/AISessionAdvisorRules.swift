import Foundation
import PaxCore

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

  static func evaluate(_ input: Input, context: PresentationContext = .chinese) -> Advice {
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

    let ticketStr = AISessionAdvisorFormat.money(compactTicket)
    let compactOpt = AISessionAdvisorOption(
      key: "compact",
      label: context.text("adv_rule.opt_compact", ["ticket": ticketStr]),
      shortLabel: context.text("adv_rule.opt_compact_short"), recommended: true,
      stepCost: afterCompactStepFn)
    let compactAltOpt = AISessionAdvisorOption(
      key: "compact",
      label: context.text("adv_rule.opt_compact", ["ticket": ticketStr]),
      shortLabel: context.text("adv_rule.opt_compact_short"), recommended: false,
      stepCost: afterCompactStepFn)
    let restartOpt = AISessionAdvisorOption(
      key: "restart", label: context.text("adv_rule.opt_restart"),
      shortLabel: context.text("adv_rule.opt_restart_short"),
      recommended: true,
      stepCost: afterRestartStepFn)
    let restartAltOpt = AISessionAdvisorOption(
      key: "restart", label: context.text("adv_rule.opt_restart"),
      shortLabel: context.text("adv_rule.opt_restart_short"),
      recommended: false,
      stepCost: afterRestartStepFn)

    func switchOption(recommended: Bool) -> AISessionAdvisorOption? {
      guard let alt = p.altModel, let swStep = afterSwitchStep else { return nil }
      return AISessionAdvisorOption(
        key: "switch",
        label: context.text(
          "adv_rule.opt_switch",
          ["alt": alt, "ticket": AISessionAdvisorFormat.money(switchTicket)]),
        shortLabel: context.text("adv_rule.opt_switch_short", ["alt": shortName(alt)]),
        recommended: recommended,
        stepCost: { $0 == 1 ? switchTicket + swStep : swStep })
    }

    let stepStr = AISessionAdvisorFormat.money(input.curStepCost)
    let multTag = ratio >= 1.35 ? context.text("adv_rule.mult_tag", ["mult": multStr]) : ""
    let pbTag =
      paybackSteps <= 10
      ? context.text("adv_rule.payback_tag", ["steps": String(paybackSteps)]) : ""
    let historyFact: AISessionAdvisorFact? = {
      guard input.compactOps > 0 else { return nil }
      let sep = context.language == .english ? ", " : "、"
      let peakDesc =
        input.compressPeaksK.isEmpty
        ? ""
        : context.text(
          "adv_rule.history_peaks",
          ["peaks": input.compressPeaksK.prefix(3).map { "\($0)k" }.joined(separator: sep)])
      let saveDesc =
        input.realizedSave >= 0.05
        ? context.text(
          "adv_rule.history_save", ["save": AISessionAdvisorFormat.money(input.realizedSave)]) : ""
      return .init(
        label: context.text("adv_rule.fact_compact"),
        text: context.text(
          "adv_rule.history_text",
          ["peaks": peakDesc, "ops": String(input.compactOps), "save": saveDesc]),
        emphasize: false)
    }()
    func makeFacts(_ cur: String, _ rec: String) -> [AISessionAdvisorFact] {
      var list: [AISessionAdvisorFact] = [
        .init(label: context.text("adv_rule.fact_current"), text: cur, emphasize: true),
        .init(label: context.text("adv_rule.fact_recommend"), text: rec, emphasize: false),
      ]
      if let historyFact { list.append(historyFact) }
      return list
    }

    let spendStr = AISessionAdvisorFormat.money(input.totalSpend)
    let reqsStr = String(input.totalReqs)
    let ctxStr = String(input.ctxK)
    let limitStr = String(p.limitK)
    let overStr = String(input.ctxK - p.limitK)

    if p.cheapModel {
      return Advice(
        group: .ok, urgency: .muted, badge: context.text("adv_rule.cheap_badge"),
        verdictBold: context.text("adv_rule.cheap_bold", ["reqs": reqsStr, "spend": spendStr]),
        verdictSub: context.text("adv_rule.cheap_sub"),
        verdictFacts: makeFacts(
          context.text("adv_rule.cheap_cur", ["reqs": reqsStr, "spend": spendStr]),
          context.text("adv_rule.cheap_rec")),
        defaultHorizon: 10, keepFn: keepFn,
        options: [
          .init(
            key: "compact", label: context.text("adv_rule.opt_compact_low"),
            shortLabel: context.text("adv_rule.opt_compact_short"),
            recommended: true, stepCost: afterCompactStepFn)
        ],
        isPositive: false, isMuted: true)
    }

    if overLimit && p.doubleTier {
      var opts = [restartOpt, compactAltOpt]
      if let sw = switchOption(recommended: false) { opts.append(sw) }
      return Advice(
        group: .compact, urgency: .critical, badge: context.text("adv_rule.over_double_badge"),
        verdictBold: context.text(
          "adv_rule.over_double_bold", ["limitK": limitStr, "overK": overStr]),
        verdictSub: context.text("adv_rule.over_double_sub"),
        verdictFacts: makeFacts(
          context.text(
            "adv_rule.over_double_cur",
            [
              "ctxK": ctxStr, "limitK": limitStr, "overK": overStr,
              "step": stepStr, "multTag": multTag,
            ]),
          context.text("adv_rule.over_double_rec", ["ticket": ticketStr, "pbTag": pbTag])),
        defaultHorizon: 10, keepFn: keepFn, options: opts, isPositive: false, isMuted: false)
    }

    if nearDoubleLimit {
      var opts = [compactOpt, restartAltOpt]
      if let sw = switchOption(recommended: false) { opts.append(sw) }
      return Advice(
        group: .compact, urgency: .critical, badge: context.text("adv_rule.near_double_badge"),
        verdictBold: context.text(
          "adv_rule.near_double_bold", ["ctxK": ctxStr, "limitK": limitStr]),
        verdictSub: context.text("adv_rule.near_double_sub"),
        verdictFacts: makeFacts(
          context.text(
            "adv_rule.near_double_cur",
            ["ctxK": ctxStr, "limitK": limitStr, "step": stepStr, "multTag": multTag]),
          context.text("adv_rule.near_double_rec", ["ticket": ticketStr, "pbTag": pbTag])),
        defaultHorizon: 10, keepFn: keepFn, options: opts, isPositive: false, isMuted: false)
    }

    if input.claude5mExpired {
      let mins = String(input.claudePause ?? 15)
      let extra = AISessionAdvisorFormat.money(max(input.rewriteSpend, input.curStepCost * 6))
      return Advice(
        group: .claudeTTL, urgency: .warn, badge: context.text("adv_rule.claude5m_badge"),
        verdictBold: context.text("adv_rule.claude5m_bold", ["mins": mins]),
        verdictSub: context.text("adv_rule.claude5m_sub"),
        verdictFacts: makeFacts(
          context.text("adv_rule.claude5m_cur", ["mins": mins, "extra": extra]),
          context.text("adv_rule.claude5m_rec")),
        defaultHorizon: 10, keepFn: keepFn,
        options: [
          .init(
            key: "ttl1h", label: context.text("adv_rule.opt_ttl1h"),
            shortLabel: context.text("adv_rule.opt_ttl1h_short"), recommended: true,
            stepCost: { $0 == 1 ? input.curStepCost * 1.4 : input.curStepCost }),
          restartAltOpt,
        ],
        isPositive: false, isMuted: false)
    }

    if input.claudeOver1h {
      let mins = String(input.claudePause ?? 70)
      return Advice(
        group: .compact, urgency: .warn, badge: context.text("adv_rule.claude1h_badge"),
        verdictBold: context.text("adv_rule.claude1h_bold", ["mins": mins]),
        verdictSub: context.text("adv_rule.claude1h_sub"),
        verdictFacts: makeFacts(
          context.text("adv_rule.claude1h_cur", ["mins": mins]),
          context.text("adv_rule.claude1h_rec")),
        defaultHorizon: 10, keepFn: keepFn, options: [restartOpt],
        isPositive: false, isMuted: false)
    }

    if let sw = switchOption(recommended: true),
      let alt = p.altModel, let swStep = afterSwitchStep,
      input.totalReqs >= 15, est20SwitchSave >= materialityUSD
    {
      let pct = String(max(10, Int(((1 - swStep / max(input.curStepCost, 0.0001)) * 100).rounded())))
      return Advice(
        group: .switchModel, urgency: .warn,
        badge: context.text("adv_rule.switch_badge", ["alt": shortName(alt)]),
        verdictBold: context.text("adv_rule.switch_bold", ["reqs": reqsStr]),
        verdictSub: context.text("adv_rule.switch_sub", ["alt": alt, "pct": pct]),
        verdictFacts: makeFacts(
          context.text("adv_rule.switch_cur", ["ctxK": ctxStr, "reqs": reqsStr, "step": stepStr]),
          context.text("adv_rule.switch_rec", ["alt": alt, "pct": pct])),
        defaultHorizon: 10, keepFn: keepFn, options: [sw, compactAltOpt],
        isPositive: false, isMuted: false)
    }

    if overLimit {
      let preferRestart = compactTicket >= 0.30 || input.ctxK >= 450
      var opts = preferRestart ? [restartOpt, compactAltOpt] : [compactOpt, restartAltOpt]
      if let sw = switchOption(recommended: false) { opts.append(sw) }
      let isCritical = ratio >= 6.0 && est20BestSave >= materialityUSD
      let badgeText =
        isCritical
        ? context.text(preferRestart ? "adv_rule.over_double_badge" : "adv_rule.over_crit_compact_badge")
        : context.text("adv_rule.over_warn_badge")
      let recText = context.text(
        preferRestart ? "adv_rule.over_prefer_restart" : "adv_rule.over_prefer_compact",
        ["ticket": ticketStr, "pbTag": pbTag])
      return Advice(
        group: .compact, urgency: isCritical ? .critical : .warn,
        badge: badgeText,
        verdictBold: context.text("adv_rule.over_bold", ["ctxK": ctxStr, "overK": overStr]),
        verdictSub: recText,
        verdictFacts: makeFacts(
          context.text(
            "adv_rule.over_cur",
            ["ctxK": ctxStr, "overK": overStr, "step": stepStr, "multTag": multTag]), recText),
        defaultHorizon: 10, keepFn: keepFn, options: opts, isPositive: false, isMuted: false)
    }

    if input.ctxK >= 200, ratio >= 3.0, est20BestSave >= 0.50, paybackSteps <= 4 {
      var opts = [compactOpt, restartAltOpt]
      if let sw = switchOption(recommended: false) { opts.append(sw) }
      return Advice(
        group: .compact, urgency: .warn, badge: context.text("adv_rule.high_cost_badge"),
        verdictBold: context.text(
          "adv_rule.high_cost_bold", ["ctxK": ctxStr, "step": stepStr, "mult": multStr]),
        verdictSub: context.text("adv_rule.high_cost_sub"),
        verdictFacts: makeFacts(
          context.text(
            "adv_rule.high_cost_cur", ["ctxK": ctxStr, "step": stepStr, "mult": multStr]),
          context.text("adv_rule.high_cost_rec", ["ticket": ticketStr, "pbTag": pbTag])),
        defaultHorizon: 10, keepFn: keepFn, options: opts, isPositive: false, isMuted: false)
    }

    if input.ctxK >= Int(Double(p.limitK) * 0.75), est20CompactSave >= materialityUSD {
      return Advice(
        group: .hold, urgency: .info, badge: context.text("adv_rule.hold_badge"),
        verdictBold: context.text("adv_rule.hold_bold"),
        verdictSub: context.text("adv_rule.hold_sub"),
        verdictFacts: makeFacts(
          context.text(
            "adv_rule.hold_cur",
            ["ctxK": ctxStr, "limitK": limitStr, "step": stepStr, "multTag": multTag]),
          context.text("adv_rule.hold_rec", ["ticket": ticketStr])),
        defaultHorizon: 3, keepFn: keepFn, options: [compactOpt, restartAltOpt],
        isPositive: false, isMuted: false)
    }

    let okRec =
      est20CompactSave >= 0.05
      ? context.text(
        "adv_rule.ok_rec_save", ["save": AISessionAdvisorFormat.money(est20CompactSave)])
      : context.text("adv_rule.ok_rec_plain")
    return Advice(
      group: .ok, urgency: .ok, badge: context.text("adv_rule.ok_badge"),
      verdictBold: context.text("adv_rule.ok_bold", ["ctxK": ctxStr]),
      verdictSub: okRec,
      verdictFacts: makeFacts(
        context.text("adv_rule.ok_cur", ["ctxK": ctxStr, "step": stepStr, "multTag": multTag]),
        okRec),
      defaultHorizon: 10, keepFn: keepFn,
      options: [compactAltOpt, restartAltOpt],
      isPositive: false, isMuted: false)
  }

  private static func shortName(_ model: String) -> String {
    model.replacingOccurrences(of: "gemini-4-", with: "")
      .replacingOccurrences(of: "claude-", with: "")
  }
}
