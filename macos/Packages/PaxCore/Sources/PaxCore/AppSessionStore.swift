import Observation

public enum AppSessionFailure: Error, Equatable, Sendable {
  case passwordRequired, authenticationFailed, notAdministrator, invalidBundle, legacyService
  case anotherSession, launchFailed, shutdownFailed, residueUnknown, cleanupFailed
  case recoveryStorageUnavailable
  public var message: String { message(context: .chinese) }
  public func message(context: PresentationContext) -> String {
    switch self {
    case .passwordRequired: context.text("app_session.failure.password_required")
    case .authenticationFailed: context.text("app_session.failure.authentication_failed")
    case .notAdministrator: context.text("app_session.failure.not_administrator")
    case .invalidBundle: context.text("app_session.failure.invalid_bundle")
    case .legacyService: context.text("app_session.failure.legacy_service")
    case .anotherSession: context.text("app_session.failure.another_session")
    case .residueUnknown: context.text("app_session.failure.residue_unknown")
    case .cleanupFailed: context.text("app_session.failure.cleanup_failed")
    case .recoveryStorageUnavailable:
      context.text("app_session.failure.recovery_storage_unavailable")
    case .launchFailed: context.text("app_session.failure.launch_failed")
    case .shutdownFailed: context.text("app_session.failure.shutdown_failed")
    }
  }

  /// True when the error cannot be resolved by entering a password in the authorization sheet.
  public var blocksPasswordInput: Bool {
    self == .invalidBundle || self == .recoveryStorageUnavailable
  }
}

/// Structured launch error carrying an optional sanitized diagnostic summary (never passwords).
public struct AppSessionLaunchError: Error, Equatable, Sendable {
  public let failure: AppSessionFailure
  public let detail: String?

  public init(_ failure: AppSessionFailure, detail: String? = nil) {
    self.failure = failure
    self.detail = detail
  }
}

/// Owns authorization and shutdown state without retaining credentials or touching the system.
@MainActor @Observable
public final class AppSessionStore {
  public enum State: Equatable { case stopped, starting, needsPassword, running, stopping }
  public private(set) var state: State = .stopped
  public private(set) var failure: AppSessionFailure?
  public private(set) var diagnosticDetail: String?
  public let isPersistentInstall: Bool
  private let launch: @MainActor (String?) async throws -> Void
  private let shutdown: @MainActor () async throws -> Void
  public init(
    isPersistentInstall: Bool = true,
    start: @escaping @MainActor (String?) async throws -> Void,
    stop: @escaping @MainActor () async throws -> Void
  ) {
    self.isPersistentInstall = isPersistentInstall
    launch = start
    shutdown = stop
  }
  public func start(password: String? = nil) async {
    guard state != .starting && state != .stopping && state != .running else { return }
    state = .starting
    failure = nil
    diagnosticDetail = nil
    do {
      try await launch(password)
      state = .running
    } catch let detailed as AppSessionLaunchError {
      failure = detailed.failure
      diagnosticDetail = detailed.detail
      state =
        detailed.failure == .passwordRequired || detailed.failure == .authenticationFailed
        ? .needsPassword : .stopped
    } catch {
      failure = error as? AppSessionFailure ?? .launchFailed
      diagnosticDetail = nil
      state =
        failure == .passwordRequired || failure == .authenticationFailed ? .needsPassword : .stopped
    }
  }
  public func markUnavailable() {
    guard state == .running else { return }
    state = .stopped
    failure = .launchFailed
    diagnosticDetail = nil
  }
  public func stop() async {
    guard state != .starting && state != .stopping else { return }
    state = .stopping
    failure = nil
    diagnosticDetail = nil
    do {
      try await shutdown()
      state = .stopped
    } catch {
      failure = .shutdownFailed
      state = .running
    }
  }
}
