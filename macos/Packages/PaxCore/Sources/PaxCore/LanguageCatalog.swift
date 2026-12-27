import Foundation

public struct LanguagePackCandidate: Sendable {
  public let pack: LanguagePack
  public let ignoredKeys: [String]
  public let inheritedCount: Int
}

public struct LanguageCatalog: Sendable {
  private final class Storage: @unchecked Sendable {
    private let lock = NSLock()
    private var loaded: [InterfaceLanguage: LanguagePack]
    private var tables: [InterfaceLanguage: LanguagePackMmapTable]
    private let loader: (@Sendable (InterfaceLanguage) throws -> LanguagePack)?
    private let tableLoader: (@Sendable (InterfaceLanguage) -> LanguagePackMmapTable?)?
    init(
      loaded: [InterfaceLanguage: LanguagePack],
      tables: [InterfaceLanguage: LanguagePackMmapTable] = [:],
      loader: (@Sendable (InterfaceLanguage) throws -> LanguagePack)? = nil,
      tableLoader: (@Sendable (InterfaceLanguage) -> LanguagePackMmapTable?)? = nil
    ) {
      self.loaded = loaded
      self.tables = tables
      self.loader = loader
      self.tableLoader = tableLoader
    }
    func all() -> [InterfaceLanguage: LanguagePack] {
      lock.lock()
      var result = loaded
      let existingTables = tables
      lock.unlock()
      for (locale, table) in existingTables where result[locale] == nil {
        result[locale] = LanguagePack(locale: locale, messages: table.toDictionary())
      }
      return result
    }
    func pack(for locale: InterfaceLanguage) -> LanguagePack? {
      lock.lock()
      if let existing = loaded[locale] {
        lock.unlock()
        return existing
      }
      if let table = tables[locale] {
        lock.unlock()
        return LanguagePack(locale: locale, messages: table.toDictionary())
      }
      let load = loader
      lock.unlock()
      guard let load, let fresh = try? load(locale) else { return nil }
      lock.lock()
      loaded[locale] = fresh
      lock.unlock()
      return fresh
    }
    func table(for locale: InterfaceLanguage) -> LanguagePackMmapTable? {
      lock.lock()
      if let existing = tables[locale] {
        lock.unlock()
        return existing
      }
      let load = tableLoader
      lock.unlock()
      guard let load, let fresh = load(locale) else { return nil }
      lock.lock()
      tables[locale] = fresh
      lock.unlock()
      return fresh
    }
  }

  private let storage: Storage
  public var packs: [InterfaceLanguage: LanguagePack] { storage.all() }

  public func pack(for locale: InterfaceLanguage) -> LanguagePack? {
    storage.pack(for: locale)
  }

  public func mmapTable(for locale: InterfaceLanguage) -> LanguagePackMmapTable? {
    storage.table(for: locale)
  }

  public init(packs: [InterfaceLanguage: LanguagePack]) throws {
    guard let chinese = packs[.chinese], let english = packs[.english],
      Set(chinese.messages.keys) == Set(english.messages.keys)
    else { throw LanguagePackFailure("builtin_keys_mismatch") }
    for language in InterfaceLanguage.allCases {
      guard let pack = packs[language] else { throw LanguagePackFailure("builtin_pack_missing") }
      for (key, entry) in pack.messages { try Self.validate(entry, key: key, locale: language) }
    }
    for key in chinese.messages.keys {
      guard let c = chinese.messages[key], let e = english.messages[key],
        try Self.signature(c) == Self.signature(e)
      else { throw LanguagePackFailure("builtin_parameters_mismatch", key: key) }
    }
    self.storage = Storage(loaded: packs)
  }
  private init(
    prevalidated packs: [InterfaceLanguage: LanguagePack],
    tables: [InterfaceLanguage: LanguagePackMmapTable] = [:],
    loader: (@Sendable (InterfaceLanguage) throws -> LanguagePack)? = nil,
    tableLoader: (@Sendable (InterfaceLanguage) -> LanguagePackMmapTable?)? = nil
  ) {
    self.storage = Storage(
      loaded: packs, tables: tables, loader: loader, tableLoader: tableLoader)
  }
  public static func bundled() throws -> Self {
    var packs: [InterfaceLanguage: LanguagePack] = [:]
    for locale in InterfaceLanguage.allCases {
      packs[locale] = try loadBundledLocale(locale, useCache: false)
    }
    return try Self(packs: packs)
  }
  private final class BundledFastCache: @unchecked Sendable {
    private let lock = NSLock()
    private var packs: [InterfaceLanguage: LanguagePack] = [:]
    private var tables: [InterfaceLanguage: LanguagePackMmapTable] = [:]

    func table(for locale: InterfaceLanguage) throws -> LanguagePackMmapTable? {
      lock.lock()
      if let cached = tables[locale] {
        lock.unlock()
        return cached
      }
      lock.unlock()
      let loaded = try LanguageCatalog.loadOrBuildMmapTable(locale)
      if let loaded {
        lock.lock()
        if let existing = tables[locale] {
          lock.unlock()
          return existing
        }
        tables[locale] = loaded
        lock.unlock()
      }
      return loaded
    }

    func pack(for locale: InterfaceLanguage) throws -> LanguagePack {
      if let table = try? table(for: locale) {
        return LanguagePack(locale: locale, messages: table.toDictionary())
      }
      lock.lock()
      if let cached = packs[locale] {
        lock.unlock()
        return cached
      }
      lock.unlock()
      let loaded = try LanguageCatalog.loadBundledLocale(locale, useCache: false)
      lock.lock()
      if let existing = packs[locale] {
        lock.unlock()
        return existing
      }
      packs[locale] = loaded
      lock.unlock()
      return loaded
    }
  }
  private static let bundledFastCache = BundledFastCache()

  /// Fast startup loader: maps ONLY the active locale via a build-keyed read-only `.paxbin`
  /// `mmap` table (0 KB dirty heap) and loads other locales lazily on demand.
  public static func bundledFast(initialLanguage: InterfaceLanguage = .chinese) throws -> Self {
    if let initialTable = try bundledFastCache.table(for: initialLanguage) {
      return Self(
        prevalidated: [:],
        tables: [initialLanguage: initialTable],
        loader: { locale in try bundledFastCache.pack(for: locale) },
        tableLoader: { locale in try? bundledFastCache.table(for: locale) })
    }
    let initial = try bundledFastCache.pack(for: initialLanguage)
    return Self(
      prevalidated: [initialLanguage: initial],
      loader: { locale in try bundledFastCache.pack(for: locale) },
      tableLoader: { locale in try? bundledFastCache.table(for: locale) })
  }
  private static func mmapCacheURL(locale: InterfaceLanguage) -> URL? {
    let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "dev"
    guard !build.isEmpty else { return nil }
    return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
      .appendingPathComponent("Pax Connect", isDirectory: true)
      .appendingPathComponent("lang-\(locale.rawValue)-\(build).paxbin", isDirectory: false)
  }
  private static func loadOrBuildMmapTable(_ locale: InterfaceLanguage) throws
    -> LanguagePackMmapTable?
  {
    guard let url = mmapCacheURL(locale: locale) else { return nil }
    if let existing = LanguagePackMmapTable.open(at: url) {
      return existing
    }
    // Build once inside a short autoreleasepool so JSON decode buffers reclaim immediately.
    let pack = try loadBundledLocale(locale, useCache: false)
    return LanguagePackMmapTable.writeAndOpen(messages: pack.messages, to: url)
  }
  private static func mergedCacheURL(locale: InterfaceLanguage) -> URL? {
    let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "dev"
    guard !build.isEmpty else { return nil }
    return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
      .appendingPathComponent("Pax Connect", isDirectory: true)
      .appendingPathComponent("lang-\(locale.rawValue)-\(build).json", isDirectory: false)
  }
  private static func loadBundledLocale(_ locale: InterfaceLanguage, useCache: Bool) throws
    -> LanguagePack
  {
    if useCache, let cacheURL = mergedCacheURL(locale: locale),
      let data = try? Data(contentsOf: cacheURL, options: .mappedIfSafe),
      let cached = try? JSONDecoder().decode(LanguagePack.self, from: data),
      cached.locale == locale, !cached.messages.isEmpty
    {
      return cached
    }
    guard let root = Bundle.module.url(forResource: "LanguagePacks", withExtension: nil) else {
      throw LanguagePackFailure("builtin_pack_missing")
    }
    let files = try FileManager.default.contentsOfDirectory(
      at: root.appendingPathComponent(locale.rawValue), includingPropertiesForKeys: nil
    )
    .filter { $0.pathExtension == "paxlang" }.sorted { $0.path < $1.path }
    var messages: [String: LanguageMessage] = [:]
    for file in files {
      let pack = try LanguagePack.decode(Data(contentsOf: file))
      guard pack.locale == locale else { throw LanguagePackFailure("builtin_locale_mismatch") }
      for (key, value) in pack.messages {
        guard messages.updateValue(value, forKey: key) == nil else {
          throw LanguagePackFailure("duplicate_builtin_key", key: key)
        }
      }
    }
    let merged = LanguagePack(locale: locale, messages: messages)
    if useCache, let cacheURL = mergedCacheURL(locale: locale) {
      Task.detached(priority: .utility) {
        let dir = cacheURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(
          at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if let data = try? JSONEncoder().encode(merged) {
          let tmp = dir.appendingPathComponent(".lang-\(UUID().uuidString).tmp")
          if FileManager.default.createFile(
            atPath: tmp.path, contents: data, attributes: [.posixPermissions: 0o600])
          {
            _ = try? FileManager.default.replaceItemAt(cacheURL, withItemAt: tmp)
          }
        }
      }
    }
    return merged
  }
  public func candidate(_ data: Data) throws -> LanguagePackCandidate {
    let pack = try LanguagePack.decode(data)
    return try candidate(pack, tolerateChangedEntries: false)
  }
  func candidate(_ pack: LanguagePack, tolerateChangedEntries: Bool) throws -> LanguagePackCandidate
  {
    guard let builtin = self.pack(for: pack.locale) else {
      throw LanguagePackFailure("unsupported_language")
    }
    var known: [String: LanguageMessage] = [:]
    var ignored: [String] = []
    for (key, entry) in pack.messages {
      guard let original = builtin.messages[key], !key.hasPrefix("fixed.") else {
        ignored.append(key)
        continue
      }
      do {
        try Self.validate(entry, key: key, locale: pack.locale)
        guard try Self.signature(entry) == Self.signature(original) else {
          throw LanguagePackFailure("parameters_mismatch", key: key)
        }
        switch (original, entry) {
        case (.text, .text), (.plural, .plural): break
        default: throw LanguagePackFailure("entry_type_mismatch", key: key)
        }
        known[key] = entry
      } catch {
        guard tolerateChangedEntries else { throw error }
        ignored.append(key)
      }
    }
    guard !known.isEmpty || tolerateChangedEntries else {
      throw LanguagePackFailure("no_usable_entries")
    }
    var clean = pack
    clean.messages = known
    return LanguagePackCandidate(
      pack: clean, ignoredKeys: ignored.sorted(),
      inheritedCount: builtin.messages.keys.filter { !($0.hasPrefix("fixed.")) }.count - known.count
    )
  }
  private static func validate(_ entry: LanguageMessage, key: String, locale: InterfaceLanguage)
    throws
  {
    guard !key.isEmpty, key.utf8.count <= 160 else {
      throw LanguagePackFailure("invalid_key", key: key)
    }
    for text in entry.forms {
      guard text.utf8.count <= (key.hasPrefix("browser.") ? 2048 : 8192),
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        !text.unicodeScalars.contains(where: {
          CharacterSet.controlCharacters.contains($0) && $0 != "\n" && $0 != "\t"
        })
      else { throw LanguagePackFailure("invalid_text", key: key) }
      _ = try LanguageTemplate.pieces(text)
    }
    if case .plural(let one, let other) = entry {
      let arguments = try LanguageTemplate.arguments(other)
      let sameArguments = try one.map { try LanguageTemplate.arguments($0) == arguments } ?? true
      guard (locale == .english) == (one != nil),
        arguments.contains("count"), sameArguments
      else { throw LanguagePackFailure("invalid_plural", key: key) }
    }
  }
  private static func signature(_ entry: LanguageMessage) throws -> Set<String> {
    try LanguageTemplate.arguments(entry.forms[0])
  }
}

/// A value snapshot: existing editors and report exports never observe a later replacement.
public struct PresentationContext: Sendable {
  /// The compatibility default for pure callers; backed by zero-dirty read-only mmap when available.
  public static let chinese: PresentationContext = {
    if let catalog = try? LanguageCatalog.bundledFast(initialLanguage: .chinese) {
      if let table = catalog.mmapTable(for: .chinese) {
        return PresentationContext(language: .chinese, table: table)
      }
      return PresentationContext(
        language: .chinese, messages: catalog.pack(for: .chinese)?.messages ?? [:])
    }
    return PresentationContext(language: .chinese, messages: [:])
  }()
  public let language: InterfaceLanguage
  public let revision: UInt64
  private let mmapTable: LanguagePackMmapTable?
  private let overrides: [String: LanguageMessage]
  public var messages: [String: LanguageMessage] {
    guard let mmapTable else { return overrides }
    var merged = mmapTable.toDictionary()
    if !overrides.isEmpty {
      merged.merge(overrides) { _, value in value }
    }
    return merged
  }
  public let customVersion: String?
  public init(
    language: InterfaceLanguage, revision: UInt64 = 0, messages: [String: LanguageMessage],
    customVersion: String? = nil
  ) {
    self.language = language
    self.revision = revision
    self.mmapTable = nil
    self.overrides = messages
    self.customVersion = customVersion
  }
  public init(
    language: InterfaceLanguage, revision: UInt64 = 0, table: LanguagePackMmapTable,
    overrides: [String: LanguageMessage] = [:], customVersion: String? = nil
  ) {
    self.language = language
    self.revision = revision
    self.mmapTable = table
    self.overrides = overrides
    self.customVersion = customVersion
  }
  public func text(_ key: String, _ parameters: [String: String] = [:], count: Int? = nil) -> String
  {
    guard let message = overrides[key] ?? mmapTable?.lookup(key) else { return "—" }
    var values = parameters
    if let count { values["count"] = count.formatted() }
    let template: String
    switch message {
    case .text(let value): template = value
    case .plural(let one, let other):
      template = language == .english && count == 1 ? one ?? other : other
    }
    return LanguageTemplate.render(template, parameters: values) ?? "—"
  }
  public func exportPack() -> LanguagePack {
    LanguagePack(
      locale: language, packVersion: customVersion,
      messages: messages.filter { !$0.key.hasPrefix("fixed.") })
  }
  public func browserPresentation() -> BrowserPresentation {
    var subset: [String: String] = mmapTable?.browserSubset() ?? [:]
    for (key, value) in overrides where key.hasPrefix("browser.") {
      if case .text(let template) = value { subset[key] = template }
    }
    return BrowserPresentation(locale: language.rawValue, messages: subset)
  }
}
