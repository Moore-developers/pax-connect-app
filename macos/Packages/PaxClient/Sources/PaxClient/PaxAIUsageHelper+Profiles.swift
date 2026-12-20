import Foundation
import PaxProto

/// Short-lived unprivileged `pax-ai-helper` subcommands for AI Profiles management.
/// Runs with `euid == owner` so native CLI files (`~/.claude`, `~/.codex`) and macOS Keychain
/// are owned solely by the desktop user without ever crossing into root `pax-engine`.
extension PaxAIUsageHelper {
  public func aiProfiles(dataDir: URL? = nil) async throws -> AIProfilesWorkspace {
    let output = try await run(
      flag: "--profiles-query", dataDir: dataDir, stdinData: nil, timeout: 15)
    return AIProfilesWorkspace(try Pax_V1_AIProfilesWorkspace(serializedBytes: output))
  }

  public func aiProfileHistory(
    _ client: AIClient, before: AIProfileHistoryPage.Cursor?, dataDir: URL? = nil
  ) async throws -> AIProfileHistoryPage {
    var req = Pax_V1_AIProfileHistoryQuery()
    req.cli = client.code
    if let before { req.before = before.value }
    let output = try await run(
      flag: "--profiles-history", dataDir: dataDir, stdinData: try req.serializedData(),
      timeout: 15)
    return AIProfileHistoryPage(try Pax_V1_AIProfileHistoryPage(serializedBytes: output))
  }

  public func refreshAIProfileModels(_ id: String, dataDir: URL? = nil) async throws
    -> AIProfilesWorkspace
  {
    var req = Pax_V1_AIProfileModelsRequest()
    req.profileID = id
    let output = try await run(
      flag: "--profiles-refresh-models", dataDir: dataDir, stdinData: try req.serializedData(),
      timeout: 30)
    return AIProfilesWorkspace(try Pax_V1_AIProfilesWorkspace(serializedBytes: output))
  }

  public func saveAIProfile(_ p: AIProfile, key: String, dataDir: URL? = nil) async throws
    -> AIProfilesWorkspace
  {
    var req = Pax_V1_AIProfileMutation()
    req.operationID = UUID().uuidString
    req.save = .with {
      $0.profile = p.proto
      $0.expectedRevision = p.revision
      $0.replaceKey = !key.isEmpty
      $0.apiKey = key
    }
    let output = try await run(
      flag: "--profiles-mutate", dataDir: dataDir, stdinData: try req.serializedData(),
      timeout: 30)
    return AIProfilesWorkspace(try Pax_V1_AIProfilesWorkspace(serializedBytes: output))
  }

  public func deleteAIProfile(_ p: AIProfile, dataDir: URL? = nil) async throws
    -> AIProfilesWorkspace
  {
    var req = Pax_V1_AIProfileMutation()
    req.operationID = UUID().uuidString
    req.delete = .with {
      $0.profileID = p.id
      $0.expectedRevision = p.revision
    }
    let output = try await run(
      flag: "--profiles-mutate", dataDir: dataDir, stdinData: try req.serializedData(),
      timeout: 15)
    return AIProfilesWorkspace(try Pax_V1_AIProfilesWorkspace(serializedBytes: output))
  }

  public func importAIProfile(
    _ cli: AIClient, inspection: String, name: String,
    initialize: Bool = false, multiplier: Double = 1, dataDir: URL? = nil
  ) async throws -> AIProfilesWorkspace {
    var req = Pax_V1_AIProfileMutation()
    req.operationID = UUID().uuidString
    if initialize {
      req.initializeTemplate = .with {
        $0.cli = cli.code
        $0.inspectionID = inspection
      }
    } else {
      req.importProfile = .with {
        $0.id = UUID().uuidString
        $0.cli = cli.code
        $0.inspectionID = inspection
        $0.name = name
        $0.multiplier = multiplier
      }
    }
    let output = try await run(
      flag: "--profiles-mutate", dataDir: dataDir, stdinData: try req.serializedData(),
      timeout: 30)
    return AIProfilesWorkspace(try Pax_V1_AIProfilesWorkspace(serializedBytes: output))
  }

  public func validateAIProfile(
    _ cli: AIClient, profileID: String = "", dataDir: URL? = nil
  ) async throws -> AIProfileValidationResult {
    var req = Pax_V1_AIProfileValidateRequest()
    req.cli = cli.code
    req.profileID = profileID
    let output = try await run(
      flag: "--profiles-validate", dataDir: dataDir, stdinData: try req.serializedData(),
      timeout: 25)
    return AIProfileValidationResult(try Pax_V1_AIProfileValidateResult(serializedBytes: output))
  }

  public func planAIProfile(
    _ cli: AIClient, profile: AIProfile?, binding: AIBinding,
    restore: Bool = false, clearLocal: Bool = false, wipeDirectory: Bool = false,
    backupDirectory: Bool = false, initialize: Bool = false, modelID: String = "",
    dataDir: URL? = nil
  ) async throws -> AIProfilePlan {
    var req = Pax_V1_AIProfilePlanRequest()
    req.cli = cli.code
    req.profileID = profile?.id ?? ""
    req.revision = profile?.revision ?? 0
    req.templateRevision = binding.templateRevision
    req.inspectionID = binding.inspectionID
    req.restore = restore
    req.clearLocal_p = clearLocal
    req.wipeDirectory = wipeDirectory
    req.backupDirectory = backupDirectory
    req.initialize = initialize
    req.modelID = modelID
    let output = try await run(
      flag: "--profiles-plan", dataDir: dataDir, stdinData: try req.serializedData(),
      timeout: 15)
    let proto = try Pax_V1_AIProfilePlan(serializedBytes: output)
    return try AIProfilePlan(proto, planRequest: req)
  }

  public func applyAIProfile(_ plan: AIProfilePlan, dataDir: URL? = nil) async throws
    -> AIProfilesWorkspace
  {
    guard let req = plan.planRequest else {
      throw ProductError(code: "ai_plan_expired")
    }
    let output = try await run(
      flag: "--profiles-apply", dataDir: dataDir, stdinData: try req.serializedData(),
      timeout: 30)
    return AIProfilesWorkspace(try Pax_V1_AIProfilesWorkspace(serializedBytes: output))
  }
}
