import AppKit
import PaxCore
import PaxUI

/// Colours, formats and labels shared by the limits cards. Colours reuse existing tokens; the
/// three bands are safe (green) / warning (orange) / over the limit (Coral).
enum AILimitStyle {
  static func multipleExplanation(context: PresentationContext = .chinese) -> String {
    context.text("session_limits.bfd0d27ed2")
  }
  static func spendExplanation(context: PresentationContext = .chinese) -> String {
    context.text("session_limits.cea6e9728e")
  }
  static let neutral = PaxTheme.Routes.muted
  /// Limit line and over-limit tint; the flat-case limit uses a darker Coral.
  static let warnLine = PaxTheme.Chart.inputSeries
  static let limitLine = PaxTheme.DashboardColor.red
  static let flatLine = PaxTheme.DashboardColor.redLabel
  private static func soft(_ color: NSColor, _ fraction: CGFloat) -> NSColor {
    color.blended(withFraction: fraction, of: .white) ?? color
  }
  /// Light solid fills of the annotated bar; the over-limit segment is Coral with stripes.
  static let bandFills: [NSColor] = [
    soft(PaxTheme.DashboardColor.green, 0.6), soft(PaxTheme.Chart.inputSeries, 0.55),
    PaxTheme.DashboardColor.red,
  ]
  static let neutralFill = soft(PaxTheme.Routes.muted, 0.6)
  static let bandLabels: [NSColor] = [
    PaxTheme.DashboardColor.greenLabel, PaxTheme.Color.amberLabel,
    PaxTheme.DashboardColor.redLabel,
  ]
  static func bandNames(context: PresentationContext = .chinese) -> [String] {
    [
      context.text("session_limits.v6.cache_band.0"),
      context.text("session_limits.v6.cache_band.1"),
      context.text("session_limits.v6.cache_band.2"),
    ]
  }
  static func bandShortNames(context: PresentationContext = .chinese) -> [String] {
    [
      context.text("session_limits.v6.status.normal"),
      context.text("session_limits.v6.status.rewrite"),
      context.text("session_limits.v6.status.over"),
    ]
  }
  /// Cost sticks of the trend by cache band: green / amber / Coral.
  static let bandColors: [NSColor] = [
    PaxTheme.DashboardColor.green, PaxTheme.DashboardColor.amber, PaxTheme.DashboardColor.red,
  ]
  /// Stacked context layers of the trend (spec §4.3); none uses the band colours.
  static let cacheRead = rgb(0x0ea5e9)
  static let cacheWrite = rgb(0xec4899)
  static let fresh = rgb(0x6366f1)
  private static func rgb(_ hex: UInt32) -> NSColor {
    NSColor(
      srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
      blue: CGFloat(hex & 255) / 255, alpha: 1)
  }
  /// Muted dash for values that do not apply.
  static let dim = PaxTheme.Color.textSecondary.withAlphaComponent(0.55)

  static func effortTone(_ value: String) -> PaxFeatureTag.Tone {
    switch value.lowercased() {
    case "light", "low": .green
    case "medium": .blue
    case "high": .yellow
    case "xhigh": .amber
    case "max": .red
    default: .neutral
    }
  }
  static func k(_ tokens: Int) -> String { "\(Int((Double(tokens) / 1000).rounded()))k" }
  /// Axis tick "100k" / "0"; a step below 1k keeps its remainder.
  static func axisTokens(_ value: Double) -> String {
    guard value >= 1 else { return "0" }
    guard value >= 1000 else { return String(Int(value.rounded())) }
    return trimmed(value / 1000, digits: 1) + "k"
  }
  /// Axis tick "$0.03": two decimals, more only when the step needs them.
  static func axisCost(_ value: Double) -> String {
    guard value > 0 else { return "$0" }
    return "$" + trimmed(value, digits: 4, minimum: 2)
  }
  private static func trimmed(_ value: Double, digits: Int, minimum: Int = 0) -> String {
    var text = String(format: "%.\(digits)f", locale: Locale(identifier: "en_US_POSIX"), value)
    while text.contains("."), text.hasSuffix("0"),
      text.count
        - (text.firstIndex(of: ".").map { text.distance(from: text.startIndex, to: $0) + 1 } ?? 0)
        > minimum
    { text.removeLast() }
    if text.hasSuffix(".") { text.removeLast() }
    return text
  }
  static func times(_ value: Double) -> String { String(format: "×%.1f", value) }
  static func money(_ value: Double?, precision: Int = 4) -> String {
    value.map { AIUsageFormatting.cost($0, precision: precision) } ?? "—"
  }
  /// Compact currency for pills and 2-column hover values: "$0.55", "$0.015", "$0.004".
  static func compactMoney(_ value: Double) -> String {
    guard value > 0 else { return "$0" }
    if value >= 1 { return String(format: "$%.2f", value) }
    if value >= 0.05 { return String(format: "$%.2f", value) }
    if value >= 0.005 { return "$" + trimmed(value, digits: 3, minimum: 3) }
    return "$" + trimmed(value, digits: 4, minimum: 3)
  }
  static func plus(_ value: Double?, precision: Int = 2) -> String {
    value.map { ($0 < 0 ? "−" : "+") + money(abs($0), precision: precision) } ?? "—"
  }
  /// "官方 $1.20 · 渠道 $0.42".
  static func both(
    _ value: AILimitMoney, precision: Int = 2, plus: Bool = false,
    context: PresentationContext = .chinese
  ) -> String {
    let sign = plus ? "+" : ""
    if value.channelUnknown {
      return context.text("session_limits.83b6c5ab43") + sign
        + money(value.official, precision: precision)
    }
    return context.text("session_limits.5aee18ffc3") + sign
      + money(value.official, precision: precision) + context.text("session_limits.ff5c6db295")
      + sign
      + money(value.channelUnknown ? nil : value.channel, precision: precision)
  }
  /// Band edge labels of one model, e.g. "≤150k", "150k–200k", ">200k".
  static func edges(_ lines: AIModelLimit?, context: PresentationContext = .chinese) -> [String] {
    guard let lines else { return [context.text("session_limits.0c2315db3a")] }
    return [
      "≤" + k(lines.warn), k(lines.warn) + "–" + k(lines.limit), ">" + k(lines.limit),
    ]
  }
  static func multipleText(_ multiple: AILimitMultiple) -> String {
    switch multiple {
    case .value(let value): times(value)
    case .dash: "—"
    }
  }
}
