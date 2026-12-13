import Darwin
import Foundation

/// Generates concise, human-readable default route names when the user leaves the name blank.
public enum RouteDefaultName {
  public static func proxy(kind: ProxyRouteDraft.Kind, host: String) -> String {
    let trimmed = normalizeHost(host)
    guard !trimmed.isEmpty else { return kind.rawValue }
    if isIPAddress(trimmed) {
      return "\(kind.rawValue) · \(trimmed)"
    }
    return "\(shortDomainLabel(trimmed)) · \(kind.rawValue)"
  }

  public static func chain(
    frontName: String,
    finalName: String,
    finalCountry: String? = nil,
    finalISP: String? = nil
  ) -> String {
    let front = frontName.trimmingCharacters(in: .whitespacesAndNewlines)
    let landing = compactLandingLabel(
      name: finalName, country: finalCountry, isp: finalISP)
    if front.isEmpty { return landing }
    if landing.isEmpty { return front }
    return "\(front) → \(landing)"
  }

  public static func compactLandingLabel(
    name: String,
    country: String? = nil,
    isp: String? = nil
  ) -> String {
    let cleanCountry = (country ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let cleanISP = compactISP(isp ?? "")
    if !cleanCountry.isEmpty && !cleanISP.isEmpty {
      return "\(cleanCountry) \(cleanISP)"
    }
    if !cleanCountry.isEmpty {
      return cleanCountry
    }
    return stripProtocolAndPort(name)
  }

  private static func normalizeHost(_ value: String) -> String {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.hasPrefix("["), trimmed.hasSuffix("]"), trimmed.count > 2 {
      return String(trimmed.dropFirst().dropLast())
    }
    return trimmed
  }

  private static func isIPAddress(_ value: String) -> Bool {
    var v4 = in_addr()
    var v6 = in6_addr()
    return value.withCString {
      inet_pton(AF_INET, $0, &v4) == 1 || inet_pton(AF_INET6, $0, &v6) == 1
    }
  }

  private static func shortDomainLabel(_ host: String) -> String {
    let parts = host.split(separator: ".").map(String.init)
    guard parts.count >= 2 else { return host }
    if parts[0].lowercased() == "www", parts.count >= 3 {
      return parts[1]
    }
    return parts[0]
  }

  private static func compactISP(_ raw: String) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return "" }
    let firstToken = trimmed.split(whereSeparator: { $0 == "," || $0 == " " }).first.map(String.init) ?? trimmed
    return firstToken.count <= 16 ? firstToken : String(firstToken.prefix(16))
  }

  private static func stripProtocolAndPort(_ raw: String) -> String {
    var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    for prefix in ["SOCKS5 · ", "HTTPS · ", "HTTP · ", "SOCKS5 ", "HTTPS ", "HTTP "] {
      if value.hasPrefix(prefix) {
        value = String(value.dropFirst(prefix.count))
        break
      }
    }
    for suffix in [" · SOCKS5", " · HTTPS", " · HTTP"] {
      if value.hasSuffix(suffix) {
        value = String(value.dropLast(suffix.count))
        break
      }
    }
    if let colon = value.lastIndex(of: ":"), !value.contains("]") {
      let portPart = value[value.index(after: colon)...]
      if !portPart.isEmpty && portPart.allSatisfy(\.isNumber) {
        value = String(value[..<colon])
      }
    }
    if !isIPAddress(value), value.contains(".") {
      return shortDomainLabel(value)
    }
    return value
  }
}
