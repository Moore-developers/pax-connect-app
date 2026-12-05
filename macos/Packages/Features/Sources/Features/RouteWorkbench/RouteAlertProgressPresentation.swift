import PaxCore
import PaxUI

/// Maps a frozen route quota snapshot to Style A (Minimal Sentinel) presentation values.
@MainActor enum RouteAlertProgressPresentation {
  struct Outcome: Sendable {
    let tone: PaxRouteAlertReadout.Tone
    let focusSeconds: UInt32
    let focusDirection: String
    let focusUsedBytes: UInt64
    let isReference: Bool
    static let empty = Outcome(
      tone: .neutral, focusSeconds: 0, focusDirection: "", focusUsedBytes: 0, isReference: false)
  }

  private static func tone(for ratio: Double) -> PaxRouteAlertReadout.Tone {
    switch ratio {
    case ..<0.75: .healthy
    case ..<1.0: .warning
    default: .critical
    }
  }

  static func apply(
    _ progress: RouteAlertProgress?, to view: PaxRouteAlertReadout,
    context: PresentationContext, unavailable: String
  ) -> Outcome {
    guard let progress else {
      view.apply(focus: nil, pills: [], note: unavailable)
      return .empty
    }
    let settings = progress.settings
    let state = progress.monitorState
    let isReference = state == "disabled"
    if isReference && progress.windows.isEmpty {
      view.apply(focus: nil, pills: [], note: context.text("alerts.state.disabled"))
      return .empty
    }
    guard isReference || state == "collecting" || state == "partial" else {
      let knownStates = ["disabled", "checking", "failed", "proxy_off", "collection_interrupted"]
      let key = knownStates.contains(state) ? state : "checking"
      view.apply(focus: nil, pills: [], note: context.text("alerts.state." + key))
      return .empty
    }

    let medium = settings.mediumSeconds == 7200 ? settings.twoHours : settings.hour
    let rules: [(UInt32, TrafficAlertRule)] = [
      (300, settings.short), (settings.mediumSeconds, medium), (86400, settings.day),
    ]

    struct Candidate {
      let seconds: UInt32
      let isUpload: Bool
      let used: UInt64
      let limit: UInt64
      let ratio: Double
      let partial: Bool
      let help: String
    }

    var candidates: [Candidate] = []
    var incomplete = false
    for (seconds, rule) in rules {
      let sample = progress.windows.first { $0.seconds == seconds }
      let partial = sample?.partial == true
      incomplete = incomplete || partial
      let enabled = isReference ? (rule.upload > 0 && rule.download > 0) : rule.enabled
      guard enabled, let sample, rule.upload > 0, rule.download > 0 else { continue }
      let upRatio = Double(sample.upload) / Double(rule.upload)
      let downRatio = Double(sample.download) / Double(rule.download)
      let isUpload = upRatio >= downRatio
      let ratio = max(upRatio, downRatio)
      let used = isUpload ? sample.upload : sample.download
      let limit = isUpload ? rule.upload : rule.download
      let help = [
        context.text("route_progress.tip_header." + String(seconds)),
        "↑ " + TrafficFormatting.bytes(sample.upload) + " / "
          + TrafficFormatting.bytes(rule.upload),
        "↓ " + TrafficFormatting.bytes(sample.download) + " / "
          + TrafficFormatting.bytes(rule.download),
        context.text("route_progress.until", ["time": TrafficFormatting.time(sample.until)]),
      ].joined(separator: "\n")
      candidates.append(
        Candidate(
          seconds: seconds, isUpload: isUpload, used: used, limit: limit, ratio: ratio,
          partial: partial, help: help))
    }

    let chosen: Candidate? =
      candidates.first(where: {
        $0.seconds == progress.focusSeconds
          && ($0.isUpload ? "upload" : "download") == progress.focusDirection
      })
      ?? candidates.filter({ !$0.partial || $0.ratio >= 1 }).max(by: { $0.ratio < $1.ratio })
      ?? candidates.max(by: { $0.ratio < $1.ratio })

    let pills: [PaxRouteAlertReadout.WindowPill] = rules.map { seconds, rule in
      let title = context.text("route_progress.pill." + String(seconds))
      let enabled = isReference ? (rule.upload > 0 && rule.download > 0) : rule.enabled
      guard enabled else {
        return .init(
          title: title, value: context.text("alerts.state.disabled"), tone: .neutral, active: false,
          help: context.text("alerts.state.disabled"))
      }
      guard let cand = candidates.first(where: { $0.seconds == seconds }) else {
        return .init(
          title: title, value: "—", tone: .neutral, active: false,
          help: context.text("route_progress.unavailable"))
      }
      let isChosen = chosen?.seconds == seconds
      let pillTone: PaxRouteAlertReadout.Tone = isReference ? .neutral : tone(for: cand.ratio)
      return .init(
        title: title,
        value: cand.ratio.formatted(.percent.precision(.fractionLength(0))),
        tone: pillTone,
        active: isChosen,
        help: cand.help)
    }

    guard let chosen else {
      let note =
        incomplete
        ? context.text("route_progress.incomplete") : context.text("route_progress.no_rules")
      view.apply(focus: nil, pills: pills, note: note)
      return .empty
    }

    let focusTone: PaxRouteAlertReadout.Tone = isReference ? .neutral : tone(for: chosen.ratio)
    let badge: String
    if isReference {
      badge = context.text("route_progress.status.reference")
    } else if chosen.used == chosen.limit {
      badge = context.text("route_progress.reached")
    } else if chosen.used > chosen.limit {
      badge = context.text(
        "route_progress.status.over",
        ["amount": TrafficFormatting.bytes(chosen.used - chosen.limit)])
    } else if chosen.ratio >= 0.75 {
      badge = context.text(
        "route_progress.status.warning",
        ["amount": TrafficFormatting.bytes(chosen.limit - chosen.used)])
    } else {
      badge = context.text("route_progress.status.healthy")
    }

    let dirWord = context.text(chosen.isUpload ? "routes.usage_upload" : "routes.usage_download")
    let dirLabel = (chosen.isUpload ? "↑ " : "↓ ") + dirWord
    let windowRole = context.text("route_progress.window_role." + String(chosen.seconds))
    let headline = context.text(
      !isReference && chosen.used >= chosen.limit
        ? "route_progress.headline.over" : "route_progress.headline.normal",
      ["window": windowRole, "direction": dirLabel])
    let detail = context.text(
      "route_progress.limit_detail",
      [
        "used": TrafficFormatting.bytes(chosen.used),
        "limit": TrafficFormatting.bytes(chosen.limit),
      ])

    let focus = PaxRouteAlertReadout.Focus(
      percentage: chosen.ratio.formatted(.percent.precision(.fractionLength(0))),
      badge: badge,
      headline: headline,
      detail: detail,
      fraction: chosen.ratio,
      tone: focusTone,
      help: chosen.help)
    let note = (!isReference && incomplete) ? context.text("route_progress.incomplete") : ""
    view.apply(focus: focus, pills: pills, note: note)
    return Outcome(
      tone: focusTone,
      focusSeconds: chosen.seconds,
      focusDirection: chosen.isUpload ? "upload" : "download",
      focusUsedBytes: chosen.used,
      isReference: isReference)
  }
}
