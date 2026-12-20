/// 连接层可解释错误；UI 不接触传输层或系统 Error。
public enum ClientError: Error, Sendable, Equatable {
  case proxyMustBeOff
  case installationRequired
  case installationInvalid
  case registrationFailed
  case serviceIdentityUnknown
  case updateFailed
  case unavailable
  case timeout
  case permissionDenied
  case protocolMismatch(daemon: UInt32?, client: UInt32)
  case invalidEvent
  case eventGap
  case unknown

  public var isRetryable: Bool {
    switch self {
    case .unavailable, .timeout, .eventGap: true
    case .permissionDenied, .protocolMismatch, .invalidEvent, .unknown, .installationRequired,
      .installationInvalid, .registrationFailed, .updateFailed, .serviceIdentityUnknown,
      .proxyMustBeOff:
      false
    }
  }

  static func classify(_ error: any Error) -> ClientError {
    if let error = error as? ClientError { return error }
    if error is CancellationError { return .unavailable }
    if let error = error as? PaxFrameError {
      switch error {
      case .connectFailed, .closed, .writeFailed:
        return .unavailable
      case .timedOut:
        return .timeout
      case .oversizedPayload:
        return .invalidEvent
      case .remote:
        switch error.remoteCode {
        case "unavailable", "canceled": return .unavailable
        case "deadline_exceeded": return .timeout
        case "permission_denied", "unauthenticated": return .permissionDenied
        case "failed_precondition":
          return .protocolMismatch(daemon: nil, client: DaemonConnection.protocolVersion)
        case "resource_exhausted": return .eventGap
        default: return .unknown
        }
      }
    }
    return .unknown
  }
}
