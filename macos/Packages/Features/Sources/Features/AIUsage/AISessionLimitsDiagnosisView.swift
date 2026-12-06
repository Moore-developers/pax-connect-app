import AppKit
import PaxCore
import PaxUI

/// Presentation builders for `AISessionLimitsDiagnosis`: action-first Ribbon line,
/// two-line step Hover diagnosis, and three-part action prescription Popover.
extension AISessionLimitsDiagnosis {
  /// Action-first 1-line prescription for the right end of `AILimitMetricRibbon`.
  static func ribbonText(
    summary: Summary?, context: PresentationContext
  ) -> NSAttributedString {
    guard let summary, summary.totalSteps > 0 else { return NSAttributedString() }
    let mutedAttrs: [NSAttributedString.Key: Any] = [
      .font: PaxTheme.Typography.label(size: 11.5),
      .foregroundColor: PaxTheme.Color.textSecondary,
    ]
    let out = NSMutableAttributedString()

    guard let primary = summary.primary else {
      out.append(
        NSAttributedString(
          string: context.text(
            "session_limits.v6.ribbon.steps", ["count": String(summary.totalSteps)]),
          attributes: mutedAttrs))
      out.append(NSAttributedString(string: " · ", attributes: mutedAttrs))
      out.append(
        NSAttributedString(
          string: context.text("session_limits.v6.ribbon.all_normal"),
          attributes: [
            .font: PaxTheme.Typography.label(size: 11.5, weight: .medium),
            .foregroundColor: PaxTheme.DashboardColor.greenLabel,
          ]))
      return out
    }

    let actionAttrs: [NSAttributedString.Key: Any] = [
      .font: PaxTheme.Typography.label(size: 11.5, weight: .semibold),
      .foregroundColor: primary.kind.headlineColor(severity: primary.severity),
    ]
    let spendPart =
      primary.spend > 0.004
      ? ", " + AILimitStyle.money(primary.spend, precision: 2) : ""

    let command: String
    let evidence: String
    switch primary.kind {
    case .overLimit:
      if summary.overSteps <= 5, summary.overExcessUSD < 0.30 {
        command = context.text("session_limits.v6.cmd.over_short_tail")
      } else if summary.latestStillOver {
        command = context.text("session_limits.v6.cmd.over_now")
      } else if let limit = summary.firstOverLimit {
        command = context.text(
          summary.overCliffMultiplier > 1
            ? "session_limits.v6.cmd.over_cliff" : "session_limits.v6.cmd.over_limit",
          ["limit": AILimitStyle.k(limit), "mult": String(summary.overCliffMultiplier)])
      } else {
        command = context.text("session_limits.v6.cmd.over_now")
      }
      var evParts: [String] = []
      if let peak = summary.peakReadMultiple, peak >= 1.5 {
        evParts.append(
          context.text(
            "session_limits.v6.ev.read_multiple", ["ratio": String(format: "%.1f", peak)]))
      }
      if summary.overExcessUSD >= 0.05 {
        evParts.append(
          context.text(
            "session_limits.v6.ev.net_excess",
            ["cost": AILimitStyle.money(summary.overExcessUSD, precision: 2)]))
      }
      if evParts.isEmpty {
        evParts.append(
          context.text(
            "session_limits.6e7d5e2572", ["arg0": String((summary.firstOverIndex ?? 0) + 1)]))
      }
      evidence = evParts.joined(separator: context.language == .chinese ? "，" : ", ")

    case .repeatedCompression:
      command = context.text("session_limits.v6.cmd.repeated_compression")
      evidence =
        context.text("session_limits.v6.ev.repeated_compression", ["count": String(primary.count)])
        + spendPart

    case .channelInstability:
      command = context.text(
        primary.severity == .severe
          ? "session_limits.v6.cmd.channel_severe" : "session_limits.v6.cmd.channel_mild")
      evidence =
        context.text("session_limits.v6.ev.channel", ["count": String(primary.count)]) + spendPart

    case .ttlExpired:
      command = context.text(
        primary.severity == .severe
          ? "session_limits.v6.cmd.ttl_severe" : "session_limits.v6.cmd.ttl_mild")
      evidence =
        context.text("session_limits.v6.ev.ttl", ["count": String(primary.count)]) + spendPart

    case .modelSwitch:
      command = context.text(
        primary.severity == .severe
          ? "session_limits.v6.cmd.switch_severe" : "session_limits.v6.cmd.switch_mild")
      evidence =
        context.text("session_limits.v6.ev.switch", ["count": String(primary.count)]) + spendPart

    case .largeNewInput:
      command = context.text(
        primary.severity == .severe
          ? "session_limits.v6.cmd.large_severe" : "session_limits.v6.cmd.large_mild")
      evidence =
        context.text("session_limits.v6.ev.large", ["count": String(primary.count)]) + spendPart

    case .compression:
      command = context.text("session_limits.v6.cmd.compression_benign")
      evidence = context.text("session_limits.v6.ev.compression", ["count": String(primary.count)])
    }

    let prefix = context.text("session_limits.v6.diag.ribbon_prefix")
    out.append(NSAttributedString(string: prefix, attributes: mutedAttrs))
    out.append(NSAttributedString(string: command, attributes: actionAttrs))
    let parens = context.language == .chinese ? "（\(evidence)）" : " (\(evidence))"
    out.append(NSAttributedString(string: parens, attributes: mutedAttrs))
    return out
  }

  /// Two-line site diagnosis + concrete action inside `PaxContextTrendChart` step Hover card.
  static func stepHoverDetails(
    _ cause: StepCause, context: PresentationContext
  ) -> [(label: String, value: String)] {
    switch cause {
    case .overLimit(_, _, let cliff, let stepExcess):
      let label =
        cliff > 1
        ? context.text("session_limits.v6.hover.cliff_label", ["mult": String(cliff)])
        : context.text("session_limits.v6.hover.linear_label")
      let value =
        stepExcess >= 0.005
        ? context.text(
          "session_limits.v6.hover.step_extra", ["cost": AILimitStyle.compactMoney(stepExcess)])
        : "—"
      return [(label, value)]

    case .compression(let repeated):
      return [
        (context.text("session_limits.v6.step.why.compression"), ""),
        (
          context.text(
            repeated
              ? "session_limits.v6.step.do.compression_repeated"
              : "session_limits.v6.step.do.compression_benign"), ""
        ),
      ]

    case .modelSwitch(let kind, let ctx):
      let high = ctx >= highWaterlineTokens
      let whyKey: String
      switch kind {
      case .model:
        whyKey =
          high
          ? "session_limits.v6.step.why.switch_model_high"
          : "session_limits.v6.step.why.switch_model"
      case .effort:
        whyKey =
          high
          ? "session_limits.v6.step.why.switch_effort_high"
          : "session_limits.v6.step.why.switch_effort"
      }
      let why = context.text(whyKey, ["ctx": AILimitStyle.k(ctx)])
      let action = context.text(
        high ? "session_limits.v6.step.do.switch_high" : "session_limits.v6.step.do.switch_mild")
      return [(why, ""), (action, "")]

    case .ttlExpired(let gap, let ctx):
      let high = ctx >= highWaterlineTokens
      let why = context.text(
        high ? "session_limits.v6.step.why.ttl_high" : "session_limits.v6.step.why.ttl_mild",
        ["gap": formatGap(gap, context: context), "ctx": AILimitStyle.k(ctx)])
      let action = context.text(
        high ? "session_limits.v6.step.do.ttl_high" : "session_limits.v6.step.do.ttl_mild")
      return [(why, ""), (action, "")]

    case .largeNewInput(let delta):
      return [
        (context.text("session_limits.v6.step.why.large", ["delta": AILimitStyle.k(delta)]), ""),
        (context.text("session_limits.v6.step.do.large"), ""),
      ]

    case .channelInstability(let gap, let severe):
      let why = context.text(
        severe
          ? "session_limits.v6.step.why.channel_severe" : "session_limits.v6.step.why.channel_mild",
        ["gap": formatGap(gap, context: context)])
      let action = context.text(
        severe
          ? "session_limits.v6.step.do.channel_severe" : "session_limits.v6.step.do.channel_mild")
      return [(why, ""), (action, "")]
    }
  }

  /// Simplified 2-line-per-item prescription popover shown on hovering the Ribbon diagnosis line.
  static func breakdownPopover(
    summary: Summary, context: PresentationContext
  ) -> NSView? {
    guard !summary.buckets.isEmpty else { return nil }
    let heading = AIUsageLayout.heading(context.text("session_limits.v6.diag.popover.title"))
    let subtitle = PaxText.label(
      context.text("session_limits.v6.ribbon.steps", ["count": String(summary.totalSteps)]),
      font: PaxTheme.Typography.label(size: 11), secondary: true)
    let headerRow = AIUsageLayout.stack([heading, NSView(), subtitle], vertical: false)
    headerRow.spacing = 8

    var items: [NSView] = [headerRow, AIUsageLayout.separator()]
    let mutedAttrs: [NSAttributedString.Key: Any] = [
      .font: PaxTheme.Typography.label(size: 11),
      .foregroundColor: PaxTheme.Color.textSecondary,
    ]
    for bucket in summary.buckets {
      let dot = PaxText.label("●", font: PaxTheme.Typography.label(size: 8.5))
      dot.textColor = bucket.kind.dotColor
      let name = PaxText.label(
        causeTitle(bucket.kind, context: context),
        font: PaxTheme.Typography.label(size: 12, weight: .semibold))
      let badge = severityTag(bucket.severity, kind: bucket.kind, context: context)
      let metaText =
        bucket.spend > 0.004
        ? context.text(
          "session_limits.v6.diag.popover.meta_cost",
          [
            "count": String(bucket.count),
            "cost": AILimitStyle.money(bucket.spend, precision: 2),
          ])
        : context.text(
          "session_limits.v6.diag.popover.meta_count", ["count": String(bucket.count)])
      let meta = PaxText.label(metaText, font: PaxTheme.Typography.time, secondary: true)
      meta.alignment = .right
      meta.setContentCompressionResistancePriority(.required, for: .horizontal)
      let top = AIUsageLayout.stack([dot, name, badge, NSView(), meta], vertical: false)
      top.spacing = 6

      let detailLine = NSMutableAttributedString(
        string: causeJudgment(bucket, summary: summary, context: context),
        attributes: mutedAttrs)
      detailLine.append(NSAttributedString(string: " → ", attributes: mutedAttrs))
      detailLine.append(
        NSAttributedString(
          string: causeAction(bucket, summary: summary, context: context),
          attributes: [
            .font: PaxTheme.Typography.label(size: 11, weight: .medium),
            .foregroundColor: bucket.severity == .benign
              ? PaxTheme.Color.textSecondary : PaxTheme.Color.text,
          ]))
      let body = PaxText.label("", font: PaxTheme.Typography.label(size: 11), wrapping: true)
      body.attributedStringValue = detailLine

      let row = AIUsageLayout.stack([top, body])
      row.spacing = 3
      items.append(row)
    }
    let column = AIUsageLayout.stack(items)
    column.spacing = 9
    column.widthAnchor.constraint(equalToConstant: 332).isActive = true
    column.setAccessibilityIdentifier("ai-session-diagnosis-popover")
    return column
  }

  private static func severityTag(
    _ severity: Severity, kind: CauseKind, context: PresentationContext
  ) -> PaxFeatureTag {
    switch severity {
    case .severe:
      PaxFeatureTag(
        context.text("session_limits.v6.diag.sev.severe"),
        tone: kind == .overLimit ? .red : .amber)
    case .mild:
      PaxFeatureTag(context.text("session_limits.v6.diag.sev.mild"), tone: .neutral)
    case .benign:
      PaxFeatureTag(context.text("session_limits.v6.diag.sev.benign"), tone: .green)
    }
  }

  private static func causeTitle(_ kind: CauseKind, context: PresentationContext) -> String {
    switch kind {
    case .overLimit: context.text("session_limits.v6.diag.name.over")
    case .repeatedCompression: context.text("session_limits.v6.diag.name.repeated_compression")
    case .ttlExpired: context.text("session_limits.v6.diag.name.ttl")
    case .channelInstability: context.text("session_limits.v6.diag.name.channel")
    case .modelSwitch: context.text("session_limits.v6.diag.name.switch")
    case .largeNewInput: context.text("session_limits.v6.diag.name.large_input")
    case .compression: context.text("session_limits.v6.diag.name.compression")
    }
  }

  private static func causeJudgment(
    _ bucket: Bucket, summary: Summary, context: PresentationContext
  ) -> String {
    switch bucket.kind {
    case .overLimit:
      var parts: [String] = []
      if summary.overCliffMultiplier > 1 {
        parts.append(
          context.text(
            "session_limits.v6.judge.over_cliff",
            ["mult": String(summary.overCliffMultiplier), "count": String(bucket.count)]))
      } else if summary.latestStillOver {
        parts.append(context.text("session_limits.v6.judge.over_live"))
      } else {
        parts.append(
          context.text(
            "session_limits.v6.judge.over_past",
            ["step": String((summary.firstOverIndex ?? 0) + 1), "count": String(bucket.count)]))
      }
      if let peak = summary.peakReadMultiple, peak >= 1.5 {
        parts.append(
          context.text(
            "session_limits.v6.ev.read_multiple", ["ratio": String(format: "%.1f", peak)]))
      }
      if summary.overExcessUSD >= 0.05 {
        parts.append(
          context.text(
            "session_limits.v6.ev.net_excess",
            ["cost": AILimitStyle.money(summary.overExcessUSD, precision: 2)]))
      }
      return parts.joined(separator: " · ")

    case .repeatedCompression:
      return context.text(
        "session_limits.v6.judge.repeated_compression", ["count": String(bucket.count)])

    case .channelInstability:
      if bucket.severity == .severe {
        if bucket.maxStreak >= 2 {
          return context.text(
            "session_limits.v6.judge.channel_streak", ["streak": String(bucket.maxStreak)])
        }
        return context.text(
          "session_limits.v6.judge.channel_severe", ["count": String(bucket.count)])
      }
      return context.text("session_limits.v6.judge.channel_mild", ["count": String(bucket.count)])

    case .ttlExpired:
      if bucket.severity == .severe {
        return context.text(
          "session_limits.v6.judge.ttl_severe", ["high": String(bucket.highWaterlineCount)])
      }
      return context.text("session_limits.v6.judge.ttl_mild")

    case .modelSwitch:
      return context.text(
        bucket.severity == .severe
          ? "session_limits.v6.judge.switch_severe" : "session_limits.v6.judge.switch_mild")

    case .largeNewInput:
      return context.text(
        bucket.severity == .severe
          ? "session_limits.v6.judge.large_severe" : "session_limits.v6.judge.large_mild",
        ["count": String(bucket.count)])

    case .compression:
      return context.text("session_limits.v6.judge.compression", ["count": String(bucket.count)])
    }
  }

  private static func causeAction(
    _ bucket: Bucket, summary: Summary, context: PresentationContext
  ) -> String {
    switch bucket.kind {
    case .overLimit:
      if let limit = summary.firstOverLimit {
        return context.text(
          "session_limits.v6.rx.over_limit", ["limit": AILimitStyle.k(limit)])
      }
      return context.text("session_limits.v6.rx.over_nolimit")

    case .repeatedCompression:
      return context.text("session_limits.v6.rx.repeated_compression")

    case .channelInstability:
      return context.text(
        bucket.severity == .severe
          ? "session_limits.v6.rx.channel_severe" : "session_limits.v6.rx.channel_mild")

    case .ttlExpired:
      return context.text(
        bucket.severity == .severe
          ? "session_limits.v6.rx.ttl_severe" : "session_limits.v6.rx.ttl_mild")

    case .modelSwitch:
      return context.text(
        bucket.severity == .severe
          ? "session_limits.v6.rx.switch_severe" : "session_limits.v6.rx.switch_mild")

    case .largeNewInput:
      return context.text("session_limits.v6.rx.large")

    case .compression:
      return context.text("session_limits.v6.rx.compression")
    }
  }

  private static func formatGap(_ seconds: TimeInterval, context: PresentationContext) -> String {
    let s = Int(seconds.rounded())
    if s < 60 {
      return context.language == .chinese ? "\(max(1, s)) 秒" : "\(max(1, s))s"
    }
    let mins = s / 60
    if mins < 60 {
      return context.language == .chinese ? "\(mins) 分钟" : "\(mins)m"
    }
    let hours = mins / 60
    let rem = mins % 60
    if rem == 0 {
      return context.language == .chinese ? "\(hours) 小时" : "\(hours)h"
    }
    return context.language == .chinese ? "\(hours) 小时 \(rem) 分" : "\(hours)h \(rem)m"
  }
}
