import Foundation
import Observation
import PaxClient

/// Shared presentation of daemon-owned profiles; native configuration and credentials remain in Go.
@MainActor @Observable
public final class AIProfilesStore {
  public private(set) var workspace = AIProfilesWorkspace()
  public private(set) var loading = false
  public private(set) var errorMeaning: ProductText?
  public var error: String? { error(context: .chinese) }
  public func error(context: PresentationContext) -> String? {
    errorMeaning.map { ProductTextPresentation.text($0, original: "—", context: context) }
  }
  public private(set) var historySupported = true
  public private(set) var available: Bool
  private let helper: PaxAIUsageHelper?
  private let dataDir: URL?
  private var generation: UInt64 = 0
  private var mutating = false
  private var refreshTask: Task<AIProfilesWorkspace, any Error>?
  private var hasBackend: Bool { helper != nil }
  public init(preview: AIProfilesWorkspace? = nil) {
    self.helper = nil
    self.dataDir = nil
    available = preview != nil
    if let preview { workspace = preview }
  }
  /// Standalone unprivileged mode backed directly by short-lived `pax-ai-helper`.
  /// Completely decoupled from `pax-engine` connection state.
  public init(helper: PaxAIUsageHelper, dataDir: URL? = nil) {
    self.helper = helper
    self.dataDir = dataDir
    available = true
  }
  public func clientHistory(_ client: AIClient, before: AIProfileHistoryPage.Cursor?)
    async throws -> AIProfileHistoryPage
  {
    guard historySupported, let helper else { throw ClientError.unavailable }
    let page = try await helper.aiProfileHistory(client, before: before, dataDir: dataDir)
    guard !Task.isCancelled else { throw CancellationError() }
    return page
  }
  public func refresh() async {
    guard let helper, !mutating else { return }
    let task: Task<AIProfilesWorkspace, any Error>
    if let current = refreshTask {
      task = current
    } else {
      generation += 1
      let dataDir = self.dataDir
      task = Task {
        try await helper.aiProfiles(dataDir: dataDir)
      }
      refreshTask = task
      loading = true
    }
    let token = generation
    defer {
      if token == generation {
        refreshTask = nil
        loading = false
      }
    }
    do {
      let result = try await task.value
      guard token == generation, !Task.isCancelled else { return }
      workspace = result
      errorMeaning = nil
      available = true
    } catch {
      guard token == generation, !Task.isCancelled else { return }
      self.errorMeaning = Self.failureMeaning(error)
      available = false
    }
  }
  public func cancelRefresh() {
    generation += 1
    refreshTask?.cancel()
    refreshTask = nil
    loading = mutating
  }
  private func commit(_ action: () async throws -> AIProfilesWorkspace) async -> Bool {
    guard helper != nil else {
      errorMeaning = ProductText(code: "profile_error.backend_disconnected")
      return false
    }
    guard !loading, !mutating else {
      errorMeaning = ProductText(code: "profile_error.updating")
      return false
    }
    generation += 1
    let token = generation
    mutating = true
    loading = true
    errorMeaning = nil
    defer {
      mutating = false
      loading = false
      if token != generation { Task { await self.refresh() } }
    }
    do {
      let result = try await action()
      guard token == generation else { return false }
      workspace = result
      return true
    } catch {
      guard token == generation else { return false }
      self.errorMeaning = Self.failureMeaning(error)
      return false
    }
  }
  public func save(_ p: AIProfile, key: String) async -> Bool {
    if let helper {
      return await commit { try await helper.saveAIProfile(p, key: key, dataDir: dataDir) }
    }
    return savePreview(p, key: key)
  }
  @discardableResult
  public func savePreview(_ p: AIProfile, key: String = "") -> Bool {
    guard !hasBackend, available else {
      errorMeaning = ProductText(code: "profile_error.service_disconnected")
      return false
    }
    guard !p.name.isEmpty, p.kind == "native" || URL(string: p.endpoint)?.host != nil,
      p.multiplier.isFinite,
      (0...100).contains(p.multiplier),
      !workspace.profiles.contains(where: { $0.id != p.id && $0.name == p.name })
    else {
      errorMeaning = ProductText(code: "profile_error.invalid_values")
      return false
    }
    if let existing = workspace.profiles.first(where: { $0.id == p.id }),
      existing.revision != p.revision
    {
      errorMeaning = ProductText(code: "profile_error.ai_profile_conflict")
      return false
    }
    var value = p
    value.hasKey = p.hasKey || !key.isEmpty
    value.revision += 1
    if let i = workspace.profiles.firstIndex(where: { $0.id == p.id }) {
      workspace.profiles[i] = value
    } else {
      workspace.profiles.append(value)
    }
    errorMeaning = nil
    return true
  }
  public func delete(_ p: AIProfile) async -> Bool {
    if let helper { return await commit { try await helper.deleteAIProfile(p, dataDir: dataDir) } }
    return deletePreview(p)
  }
  @discardableResult
  public func deletePreview(_ p: AIProfile) -> Bool {
    guard !hasBackend, available else { return false }
    guard !workspace.bindings.values.contains(where: { $0.profileID == p.id }) else {
      errorMeaning = ProductText(code: "profile_error.ai_profile_in_use")
      return false
    }
    workspace.profiles.removeAll { $0.id == p.id }
    errorMeaning = nil
    return true
  }
  public func importCurrent(
    _ cli: AIClient, name: String? = nil, multiplier: Double = 1, initialize: Bool = false
  ) async -> Bool {
    guard !cli.isUsageOnly, hasBackend, let binding = workspace.bindings[cli] else {
      return false
    }
    let resolvedName =
      name ?? cli.rawValue + " · " + Date().formatted(date: .omitted, time: .standard)
    return await commit {
      guard let helper else { throw ClientError.unavailable }
      return try await helper.importAIProfile(
        cli, inspection: binding.inspectionID, name: resolvedName,
        initialize: initialize, multiplier: multiplier, dataDir: dataDir)
    }
  }
  public func refreshMissingModels() async {
    guard hasBackend, !loading, !mutating else { return }
    let ids = workspace.profiles.filter { $0.kind != "native" && $0.modelsState.isEmpty }.map(\.id)
    for id in ids {
      guard !Task.isCancelled else { return }
      _ = await refreshModels(id)
    }
  }
  public func refreshModels(_ id: String) async -> Bool {
    guard let helper else { return false }
    return await commit { try await helper.refreshAIProfileModels(id, dataDir: dataDir) }
  }
  public func validate(_ cli: AIClient, profileID: String = "") async -> AIProfileValidationResult?
  {
    guard !cli.isUsageOnly, let helper else { return nil }
    return try? await helper.validateAIProfile(cli, profileID: profileID, dataDir: dataDir)
  }
  public func plan(
    _ cli: AIClient, profile: AIProfile?, restore: Bool = false, clearLocal: Bool = false,
    wipeDirectory: Bool = false, backupDirectory: Bool = false,
    initialize: Bool = false, modelID: String = ""
  ) async
    -> AIProfilePlan?
  {
    guard let helper else {
      errorMeaning = ProductText(code: "profile_error.backend_disconnected")
      return nil
    }
    guard !cli.isUsageOnly, let binding = workspace.bindings[cli] else {
      errorMeaning = ProductText(code: "profile_error.client_unavailable")
      return nil
    }
    guard !loading, !mutating else {
      errorMeaning = ProductText(code: "profile_error.updating")
      return nil
    }
    errorMeaning = nil
    do {
      return try await helper.planAIProfile(
        cli, profile: profile, binding: binding, restore: restore, clearLocal: clearLocal,
        wipeDirectory: wipeDirectory, backupDirectory: backupDirectory,
        initialize: initialize, modelID: modelID, dataDir: dataDir)
    } catch {
      self.errorMeaning = Self.failureMeaning(error)
      return nil
    }
  }
  public func apply(_ plan: AIProfilePlan) async -> Bool {
    guard !plan.cli.isUsageOnly, let helper else { return false }
    let success = await commit {
      try await helper.applyAIProfile(plan, dataDir: dataDir)
    }
    if !success {
      let meaning = errorMeaning
      await refresh()
      errorMeaning = meaning
    }
    return success
  }
  public func previewBind(_ cli: AIClient, profile: AIProfile) {
    guard !cli.isUsageOnly, !hasBackend, available else { return }
    workspace.bindings[cli] = .init(profileID: profile.id, state: "applied")
  }
  public func previewUnbind(_ cli: AIClient) {
    guard !cli.isUsageOnly, !hasBackend, available else { return }
    workspace.bindings[cli] = .init(profileID: "", state: "missing")
  }
}
