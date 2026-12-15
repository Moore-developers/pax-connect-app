import Foundation
import PaxClient

@MainActor public enum ExitLocationPresentation {
  /// Converts a 2-letter ISO 3166-1 alpha-2 country code (e.g. "US", "JP", "HK") into its flag emoji.
  public static func flag(for countryCode: String) -> String? {
    let code = countryCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    guard code.count == 2 else { return nil }
    var scalars = String.UnicodeScalarView()
    for ch in code.unicodeScalars {
      guard ch.value >= 65 && ch.value <= 90,
        let indicator = UnicodeScalar(0x1F1E6 + (ch.value - 65))
      else { return nil }
      scalars.append(indicator)
    }
    return String(scalars)
  }
  public static func region(_ value: ExitLocation, context: PresentationContext = .chinese)
    -> String
  {
    let country =
      value.countryCode.isEmpty
      ? value.country
      : Locale(identifier: context.language == .chinese ? "zh_Hans" : "en").localizedString(
        forRegionCode: value.countryCode)
        ?? value.country
    var seen = Set<String>()
    let parts = [country, value.region, value.city].filter {
      !$0.isEmpty && seen.insert($0.lowercased()).inserted
    }
    guard !parts.isEmpty else { return context.text("exit.region_missing") }
    let text = parts.joined(separator: " · ")
    if let flag = flag(for: value.countryCode) {
      return "\(flag) \(text)"
    }
    return text
  }

  /// 概览紧凑地名：仅保留「国旗 + 城市（无城市则国家）」，避免超长三级地名挤掉出口 IP。
  public static func compactRegion(_ value: ExitLocation, context: PresentationContext = .chinese)
    -> String
  {
    let country =
      value.countryCode.isEmpty
      ? value.country
      : Locale(identifier: context.language == .chinese ? "zh_Hans" : "en").localizedString(
        forRegionCode: value.countryCode)
        ?? value.country
    let shortName = !value.city.isEmpty ? value.city : (!country.isEmpty ? country : value.region)
    guard !shortName.isEmpty else { return context.text("exit.region_missing") }
    if let flag = flag(for: value.countryCode) {
      return "\(flag) \(shortName)"
    }
    return shortName
  }
  public static func details(_ value: ExitLocation, context: PresentationContext = .chinese)
    -> String
  {
    var parts = [region(value, context: context)]
    let owner = [value.isp, value.asn].filter { !$0.isEmpty }.joined(separator: " · ")
    if !owner.isEmpty { parts.append(owner) }
    parts.append(
      context.text("exit.query") + value.source + " · " + MeasurementTimestamp.text(value.at))
    if !value.geoSource.isEmpty {
      parts.append(
        context.text("exit.source") + value.geoSource + " · "
          + MeasurementTimestamp.text(value.geoAt))
    }
    if !value.geoError.isEmpty { parts.append(context.text("exit.incomplete")) }
    parts.append(context.text("exit.estimate"))
    return parts.joined(separator: "\n")
  }
}
