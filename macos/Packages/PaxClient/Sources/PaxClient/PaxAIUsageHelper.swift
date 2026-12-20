import Foundation
import PaxProto

/// Runs short-lived, unprivileged user-mode `pax-ai-helper` subcommands for AI usage ingest,
/// session limits analysis, reprice, model catalogs, and AI profile management.
/// Zero resident memory, zero root privileges, zero `pax-engine` RPC.
public final class PaxAIUsageHelper: Sendable {
  public static let shared = PaxAIUsageHelper()

  private let explicitBinaryURL: URL?

  public init(binaryURL: URL? = nil) {
    self.explicitBinaryURL = binaryURL
  }

  public func resolveBinaryURL() -> URL? {
    if let explicitBinaryURL, FileManager.default.isExecutableFile(atPath: explicitBinaryURL.path) {
      return explicitBinaryURL
    }
    if let env = ProcessInfo.processInfo.environment["PAX_AI_HELPER_BIN"], !env.isEmpty,
      FileManager.default.isExecutableFile(atPath: env)
    {
      return URL(fileURLWithPath: env)
    }
    let bundleURL = Bundle.main.bundleURL
    let candidates: [URL] = [
      bundleURL.appendingPathComponent("Contents/MacOS/pax-ai-helper"),
      URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
        .appendingPathComponent("pax-ai-helper"),
    ]
    for url in candidates where FileManager.default.isExecutableFile(atPath: url.path) {
      return url
    }
    return nil
  }

  public func querySessionAnalysis(
    from: Date,
    to: Date,
    sessions: [AISessionKey] = [],
    limitsOnly: Bool = false,
    comparison: Range<Date>? = nil,
    dataDir: URL? = nil
  ) async throws -> AISessionAnalysis {
    var req = Pax_V1_AIUsageAnalysisQuery()
    req.fromMs = Int64(from.timeIntervalSince1970 * 1000)
    req.toMs = Int64(to.timeIntervalSince1970 * 1000)
    req.limitsOnly = limitsOnly
    if let comparison {
      req.comparisonFromMs = Int64(comparison.lowerBound.timeIntervalSince1970 * 1000)
      req.comparisonToMs = Int64(comparison.upperBound.timeIntervalSince1970 * 1000)
    }
    req.sessions = sessions.map { key in
      .with {
        $0.cli = key.cli
        $0.sessionID = key.session
      }
    }
    let input = try req.serializedData()
    let output = try await run(flag: "--query-ai-analysis", dataDir: dataDir, stdinData: input, timeout: 10)
    let proto = try Pax_V1_AIUsageAnalysis(serializedBytes: output)
    return AISessionAnalysis(proto)
  }

  public func reprice(
    profileID: String,
    model: String?,
    range: AIRepriceRange,
    dryRun: Bool,
    dataDir: URL? = nil
  ) async throws -> AIRepriceResult {
    var req = Pax_V1_RepriceAIUsageRequest()
    req.profileID = profileID
    if let model { req.modelID = model }
    switch range {
    case .all:
      req.all = true
    case .days(let from, let to):
      req.fromDay = from
      req.toDay = to
    }
    req.dryRun = dryRun
    let input = try req.serializedData()
    let output = try await run(flag: "--reprice-ai-usage", dataDir: dataDir, stdinData: input, timeout: 30)
    let proto = try Pax_V1_RepriceAIUsageResult(serializedBytes: output)
    return AIRepriceResult(proto)
  }

  public func antigravityModels() async throws -> AntigravityModels {
    let output = try await run(flag: "--antigravity-models", dataDir: nil, stdinData: nil, timeout: 5)
    let proto = try Pax_V1_AntigravityModels(serializedBytes: output)
    return AntigravityModels(proto)
  }

  /// Short-lived single-writer ingest (~50ms exit). Safe to call from `PaxMenuAgent` FSEvents watcher.
  @discardableResult
  public func ingest(dataDir: URL? = nil) async throws -> Bool {
    _ = try await run(flag: "--ingest-ai-usage", dataDir: dataDir, stdinData: nil, timeout: 30)
    return true
  }

  internal func run(
    flag: String,
    dataDir: URL?,
    stdinData: Data?,
    timeout: TimeInterval
  ) async throws -> Data {
    guard let binary = resolveBinaryURL() else {
      throw ProductError(code: "ai_usage_unavailable")
    }
    var args = [flag]
    if let dataDir {
      args.append(contentsOf: ["--data-dir", dataDir.path])
    } else if let envDir = ProcessInfo.processInfo.environment["PAX_DATA_DIR"], !envDir.isEmpty {
      args.append(contentsOf: ["--data-dir", envDir])
    }
    let finalArgs = args
    return try await withCheckedThrowingContinuation { continuation in
      DispatchQueue.global(qos: .userInitiated).async {
        let process = Process()
        process.executableURL = binary
        process.arguments = finalArgs
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        var stdinPipe: Pipe?
        if stdinData != nil {
          let pipe = Pipe()
          process.standardInput = pipe
          stdinPipe = pipe
        }

        let finishLock = NSLock()
        var finished = false
        func complete(_ result: Result<Data, Error>) {
          finishLock.lock()
          defer { finishLock.unlock() }
          guard !finished else { return }
          finished = true
          continuation.resume(with: result)
        }

        do {
          try process.run()
        } catch {
          complete(.failure(ProductError(code: "ai_usage_unavailable")))
          return
        }

        if let stdinData, let stdinPipe {
          stdinPipe.fileHandleForWriting.write(stdinData)
          try? stdinPipe.fileHandleForWriting.close()
        }

        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now() + timeout)
        timer.setEventHandler {
          if process.isRunning { process.terminate() }
          complete(.failure(ProductError(code: "ai_usage_unavailable")))
        }
        timer.resume()

        let outData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        timer.cancel()

        if process.terminationStatus == 0 {
          complete(.success(outData))
        } else {
          let code = String(data: errData, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
          if [
            "ai_usage_range_invalid", "ai_usage_unavailable", "ai_usage_busy",
            "ai_profile_not_found", "ai_usage_rebuild_required",
            "ai_profile_invalid", "ai_profile_conflict", "ai_profile_in_use",
            "ai_template_unsupported", "ai_target_changed", "ai_target_unsafe",
            "ai_plan_expired", "ai_store_invalid", "ai_commit_uncertain",
            "ai_recovery_required", "ai_official_login_missing", "ai_keychain_denied",
          ].contains(code) {
            complete(.failure(ProductError(code: code)))
          } else {
            complete(.failure(ProductError(code: "ai_usage_unavailable")))
          }
        }
      }
    }
  }
}
