import AppKit
import PaxCore
import PaxUI

/// Hover and switch-comparison builders for `AILimitTrendCard`.
@MainActor enum AILimitTrendHoverBuilder {
  static func comparisons(
    _ marker: AILimitSwitch, compact: Bool = false, context: PresentationContext = .chinese
  ) -> [PaxContextTrendChart.Marker.Detail] {
    [
      change(
        compact
          ? context.text("session_limits.ee9c090242") : context.text("session_limits.c12ee2cd8c"),
        ratio: marker.turnMultiple, compact: compact, context: context),
      change(
        compact
          ? context.text("session_limits.e0b6229b64") : context.text("session_limits.6ea649f731"),
        ratio: marker.afterReadMultiple, compact: compact, context: context),
    ]
  }

  private static func change(
    _ name: String, ratio: Double?, compact: Bool, context: PresentationContext = .chinese
  ) -> PaxContextTrendChart.Marker.Detail {
    guard let ratio else {
      return .init(name + (compact ? " —" : context.text("session_limits.8c7e743590")))
    }
    guard ratio != 1 else {
      return .init(
        name
          + (compact
            ? context.text("session_limits.91eccfe04c") : context.text("session_limits.494bdd740c"))
      )
    }
    let increase = ratio > 1
    let difference = abs(ratio - 1)
    let percentage = AIUsageFormatting.percent(difference)
    let value =
      percentage == "0.0%" ? "<0.1%" : percentage.replacingOccurrences(of: ".0%", with: "%")
    let direction = increase ? "↑" : "↓"
    return .init(
      name
        + (compact
          ? " "
          : (increase
            ? context.text("session_limits.86f79ba47b") : context.text("session_limits.108946e20c"))),
      value: (compact ? direction : "") + value,
      color: increase ? PaxTheme.DashboardColor.redLabel : PaxTheme.DashboardColor.greenLabel)
  }

  static func hover(
    _ row: AILimitRequest, origIndex: Int, marker: AILimitSwitch?,
    cause: AISessionLimitsDiagnosis.StepCause? = nil,
    readStats: AISessionLimitsDiagnosis.TurnReadStats? = nil, write: Bool, channel: Bool,
    context: PresentationContext
  ) -> PaxAnalysisChart.Hover {
    let costs = row.costs(channel: channel)
    let other = row.costs(channel: !channel)
    var breakdown: [PaxAnalysisChart.Hover.Breakdown] = []
    if let costs, costs.total > 0 {
      var parts: [(NSColor, String, Double)] = [
        (AILimitStyle.cacheRead, context.text("session_limits.1ded6559f6"), costs.read)
      ]
      if write {
        parts.append(
          (AILimitStyle.cacheWrite, context.text("session_limits.6078a681a3"), costs.write))
      }
      parts.append((AILimitStyle.fresh, context.text("session_limits.faa58c14d8"), costs.fresh))
      breakdown = parts.map { color, name, amount in
        .init(
          color: color, name: name, amount: AILimitStyle.money(amount),
          share: AIUsageFormatting.percent(amount / costs.total), weight: amount)
      }
    }
    let cb = min(2, max(0, row.cacheBand))
    let tag = PaxAnalysisChart.Hover.Tag(
      AILimitStyle.bandNames(context: context)[cb], color: AILimitStyle.bandLabels[cb])
    var gauge: PaxAnalysisChart.Hover.Gauge?
    if let limit = row.lines {
      var ticks: [PaxAnalysisChart.Hover.Gauge.Tick] = [
        .init(Double(limit.warn), color: AILimitStyle.warnLine),
        .init(Double(limit.limit), color: AILimitStyle.limitLine),
      ]
      if limit.hasSecondLimit {
        ticks.append(.init(Double(limit.flatLimit), color: AILimitStyle.flatLine))
      }
      let total = Double(limit.hasSecondLimit ? limit.flatLimit : limit.limit) * 1.2
      gauge = .init(
        value: Double(row.context), total: max(total, Double(row.context)), ticks: ticks,
        color: AILimitStyle.bandColors[cb],
        label: context.text("session_limits.47f7f8fd52") + AILimitStyle.k(row.context) + " / "
          + AILimitStyle.k(limit.limit))
    }
    var footer: [String] = []
    if let rs = readStats {
      footer.append(
        context.text(
          "session_limits.v6.hover.anchor_short", ["anchor": AILimitStyle.compactMoney(rs.anchor)]))
    }
    if let other {
      footer.append(
        (channel
          ? context.text("session_limits.5aee18ffc3") : context.text("session_limits.06b07fb548"))
          + AILimitStyle.compactMoney(other.total))
    }
    if row.context > 0 {
      let hitKey =
        readStats != nil ? "session_limits.v6.hover.hit_short" : "session_limits.62efe36d50"
      footer.append(
        context.text(hitKey) + AIUsageFormatting.percent(Double(row.read) / Double(row.context)))
    }
    var details: [(label: String, value: String)] = []
    if let rs = readStats {
      let labelKey =
        rs.isTurn && rs.count >= 3
        ? "session_limits.v6.hover.turn_read_label"
        : "session_limits.v6.hover.step_read_label"
      let arrow = rs.ratio < 0.85 ? "↓" : ""
      let val =
        "\(AILimitStyle.compactMoney(rs.trimmedMean)) · \(arrow)\(String(format: "%.1f×", rs.ratio))"
      details.append((context.text(labelKey), val))
    }
    if let cause {
      details.append(contentsOf: AISessionLimitsDiagnosis.stepHoverDetails(cause, context: context))
    } else if row.cacheBand == 1 {
      details.append((context.text("session_limits.v6.hover.rewrite_note"), ""))
    }
    if row.compressed, cause?.rawKind != .compression, cause?.rawKind != .repeatedCompression {
      details.append((context.text("session_limits.v6.hover.compressed_note"), ""))
    }
    if let marker {
      switch marker.kind {
      case .model(let from, let to):
        details.append(
          (
            context.text(
              "session_limits.25e0b56eef",
              ["arg0": String(from), "arg1": String(to)]), ""
          ))
        details += comparisons(marker, context: context).map {
          (label: $0.text, value: $0.value)
        }
      case .effort(let from, let to):
        details.append(
          (
            context.text(
              "session_limits.8508a18362",
              ["arg0": String(from), "arg1": String(to)]), ""
          ))
      }
    }
    return .init(
      title: context.text("session_limits.v6.hover.step", ["arg0": String(origIndex + 1)])
        + (row.turn.map {
          context.text("session_limits.d4e2849875", ["arg0": String($0 + 1)])
        } ?? ""),
      subtitle: AIUsageFormatting.date(row.at, time: true),
      summary: [
        (
          costs == nil
            ? context.text("session_limits.d8d0854706")
            : context.text("session_limits.6953d04809")
              + (channel
                ? context.text("session_limits.4d14ea51f5")
                : context.text("session_limits.c0b69a3163")),
          costs.map { AILimitStyle.money($0.total) } ?? context.text("session_limits.b769180d02")
        )
      ],
      proportion: nil, proportionLabel: "", proportionValue: "", details: details,
      context: footer.joined(separator: " · "),
      badges: [
        .init(row.model, color: PaxFeatureTag.Tone.purple.color),
        .init(
          row.effort.isEmpty ? context.text("session_limits.7450cc5b16") : row.effort,
          color: AILimitStyle.effortTone(row.effort).color),
      ], tag: tag, gauge: gauge, breakdown: breakdown)
  }
}
