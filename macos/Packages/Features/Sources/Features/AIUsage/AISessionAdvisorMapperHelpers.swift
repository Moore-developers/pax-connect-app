import Foundation
import PaxClient
import PaxCore

extension AISessionAdvisorMapper {
  static func buildMilestones(
    row: AISessionLimitRow, detail: AISessionLimits?, ctxK: Int, limitK: Int,
    curStepCost: Double, baseStepCost: Double, claudePause: Int?,
    compressEvents: [CompressionEvent], context: PresentationContext
  ) -> [AISessionAdvisorMilestone] {
    var out: [AISessionAdvisorMilestone] = []
    if let reqs = detail?.trend?.requests, !reqs.isEmpty {
      let firstK = max(1, Int((Double(reqs[0].request.totals.input) / 1000).rounded()))
      let c = reqs[0].request.totals.costs
      out.append(
        .init(
          urgency: .muted, at: context.text("adv_map.step1"),
          text: context.text(
            "adv_map.ctx_step_cost",
            ["ctxK": String(firstK), "cost": AISessionAdvisorFormat.money(c[0] + c[1] + c[2])])))
      if let overIdx = detail?.trend?.overStart, overIdx >= 0, overIdx < reqs.count {
        out.append(
          .init(
            urgency: .critical,
            at: context.text("adv_map.step_n", ["step": String(overIdx + 1)]),
            text: context.text("adv_map.over_limit", ["limitK": String(limitK)])))
      }
      for ev in compressEvents.suffix(3) {
        out.append(
          .init(
            urgency: .ok, at: context.text("adv_map.step_n", ["step": String(ev.step)]),
            text: context.text(
              "adv_map.compressed", ["fromK": String(ev.fromK), "toK": String(ev.toK)])))
      }
      if let sw = detail?.trend?.switches.last(where: { $0.kind != "compress" }) {
        let txt = context.text(
          sw.kind == "effort" ? "adv_map.switch_effort" : "adv_map.switch_model", ["to": sw.to])
        out.append(
          .init(
            urgency: .ok, at: context.text("adv_map.step_n", ["step": String(sw.index + 1)]),
            text: txt))
      }
      if let mins = claudePause, mins >= 5 {
        out.append(
          .init(
            urgency: mins > 60 ? .warn : .info,
            at: context.text("adv_map.pause_at", ["mins": String(mins)]),
            text: context.text("adv_map.cache_rewrite")))
      }
      let ratio = baseStepCost > 0 ? curStepCost / baseStepCost : 1.0
      let multNote =
        ratio >= 1.35
        ? context.text("adv_map.mult_note", ["mult": String(format: "%.1f", ratio)]) : ""
      out.append(
        .init(
          urgency: ctxK > limitK ? .critical : (ratio >= 3.0 ? .warn : .ok),
          at: context.text("adv_map.current_step", ["step": String(reqs.count)]),
          text: context.text(
            "adv_map.ctx_step_cost_mult",
            [
              "ctxK": String(ctxK), "cost": AISessionAdvisorFormat.money(curStepCost),
              "multNote": multNote,
            ])))
      return Array(out.prefix(6))
    }

    let totalReqs = max(1, row.cacheBands.reduce(0) { $0 + $1.requests })
    let spent = row.totalSpend ?? row.cacheBands.reduce(0.0) { $0 + $1.money.official }
    let overReqs = row.cacheBands.count > 2 ? row.cacheBands[2].requests : 0
    out.append(
      .init(
        urgency: .muted, at: context.text("adv_map.total_steps", ["steps": String(totalReqs)]),
        text: context.text("adv_map.total_spend", ["spend": AISessionAdvisorFormat.money(spent)])))
    if row.savedCompactOps > 0 {
      out.append(
        .init(
          urgency: .ok,
          at: context.text("adv_map.compacted_ops", ["ops": String(row.savedCompactOps)]),
          text: context.text("adv_map.click_load_compact")))
    }
    if overReqs > 0 {
      out.append(
        .init(
          urgency: .critical,
          at: context.text("adv_map.over_steps", ["steps": String(overReqs)]),
          text: context.text("adv_map.was_over_limit", ["limitK": String(limitK)])))
    }
    return out
  }

  static func cleanTitle(
    row: AISessionLimitRow, entry: AISessionCatalogEntry?, context: PresentationContext
  ) -> String {
    let raw = [entry?.title, row.title, row.rawTitle]
      .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
      .first { !$0.isEmpty }
    guard let raw else {
      return context.text("adv_map.session_fallback", ["id": String(row.sessionID.prefix(10))])
    }
    let single = raw.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
      .joined(separator: " ")
    return single.count > 36 ? String(single.prefix(35)) + "…" : single
  }

  static func label(for period: AIUsagePeriod, context: PresentationContext) -> String {
    switch period {
    case .today: context.text("adv_map.period_today")
    case .sevenDays: context.text("ai_period.seven_days")
    case .yesterday: context.text("adv_map.period_yesterday")
    case .week: context.text("adv_map.period_week")
    case .month: context.text("adv_map.period_month")
    case .year: context.text("adv_map.period_year")
    case .custom: context.text("adv_map.period_custom")
    }
  }
}
