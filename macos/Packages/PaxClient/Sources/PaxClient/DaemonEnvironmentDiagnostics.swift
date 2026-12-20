import Foundation
import PaxProto

extension DaemonConnection {
  public func inspectEnvironment(
    action: String, sessionID: String, presentation: BrowserPresentation? = nil
  ) async throws
    -> EnvironmentDiagnosticReport
  {
    try await withAuthenticatedClient { client in
      var options = FrameCallOptions.defaults
      options.timeout = .seconds(action == "sources" ? 23 : 5)
      do {
        let value = try await PaxFrameService(client).inspectEnvironment(
          .with {
            $0.action = action
            $0.sessionID = sessionID
            if action == "start", let presentation { $0.presentation = presentation.proto }
          }, options: options)
        return EnvironmentDiagnosticReport(value)
      } catch { throw ClientError.classify(error) }
    }
  }
}
