import Foundation

/// Single user-facing highlight item in formal, plain language.
public struct ReleaseHighlightItem: Codable, Equatable, Hashable, Sendable {
  public let title: String
  public let detail: String

  public init(title: String, detail: String) {
    self.title = title
    self.detail = detail
  }
}

/// Localized one-line benefit headline and highlight bullets for a release.
public struct ReleaseLocaleNotes: Codable, Equatable, Hashable, Sendable {
  public let headline: String
  public let highlights: [ReleaseHighlightItem]

  public init(headline: String, highlights: [ReleaseHighlightItem] = []) {
    self.headline = headline
    self.highlights = highlights
  }
}

/// One version entry in the bilingual release history ledger.
public struct ReleaseHistoryEntry: Codable, Equatable, Hashable, Sendable {
  public let version: String
  public let date: String
  public let zh: ReleaseLocaleNotes
  public let en: ReleaseLocaleNotes

  public init(
    version: String, date: String = "", zh: ReleaseLocaleNotes, en: ReleaseLocaleNotes
  ) {
    self.version = version
    self.date = date
    self.zh = zh
    self.en = en
  }

  public func localizedNotes(isEnglish: Bool) -> ReleaseLocaleNotes {
    if isEnglish {
      return en.headline.isEmpty && en.highlights.isEmpty ? zh : en
    }
    return zh.headline.isEmpty && zh.highlights.isEmpty ? en : zh
  }
}

/// Container for `docs/release/release-notes.json` / `Contents/Resources/release-highlights.json`.
public struct ReleaseNotesLedger: Codable, Equatable, Sendable {
  public let schemaVersion: Int
  public let releases: [ReleaseHistoryEntry]

  public init(schemaVersion: Int = 1, releases: [ReleaseHistoryEntry] = []) {
    self.schemaVersion = schemaVersion
    self.releases = releases
  }

  public static func loadBundled(bundle: Bundle = .main) -> [ReleaseHistoryEntry] {
    guard
      let url = bundle.url(forResource: "release-highlights", withExtension: "json"),
      let data = try? Data(contentsOf: url),
      let ledger = try? JSONDecoder().decode(ReleaseNotesLedger.self, from: data)
    else { return [] }
    return ledger.releases
  }

  /// Merges remote history (newest first) with bundled local history, deduplicating by version.
  public static func merge(
    remote: [ReleaseHistoryEntry], local: [ReleaseHistoryEntry]
  ) -> [ReleaseHistoryEntry] {
    var seen = Set<String>()
    var merged: [ReleaseHistoryEntry] = []
    for entry in remote + local where seen.insert(entry.version).inserted {
      merged.append(entry)
    }
    return merged
  }
}
