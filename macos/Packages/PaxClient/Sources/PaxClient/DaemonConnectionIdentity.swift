import PaxProto

// Hello identity is checked before reading a snapshot or confirming a Watch.
extension DaemonConnection {
  /// 握手：协议版本不一致时抛 `ClientError.protocolMismatch`，不静默降级。
  public func handshake() async throws -> DaemonHandshake {
    let client = try PaxFrameClient(socketPath: PaxFrameClient.frameSocketPath(from: socketPath))
    do {
      var options = FrameCallOptions.defaults
      options.timeout = .seconds(5)
      let response = try await PaxFrameService(client).hello(
        .with {
          $0.clientVersion = self.clientVersion
          $0.protocolVersion = Self.protocolVersion
        }, options: options
      )
      try self.validateIdentity(response)
      await client.close()
      return DaemonHandshake(
        daemonVersion: response.daemonVersion,
        protocolVersion: response.protocolVersion,
        snapshotSeq: response.snapshotSeq, serviceFingerprint: response.serviceFingerprint,
        capabilities: Set(response.capabilities), initialInstall: response.initialInstall,
        ownerAppPID: response.ownerAppPid, daemonInstance: response.daemonInstance,
        timezone: response.timezone
      )
    } catch {
      await client.close()
      throw error
    }
  }

  /// Every short-lived RPC channel verifies the owner before sending product data.
  /// This also protects shutdown after an initial launch/identity failure.
  func withAuthenticatedClient<Result: Sendable>(
    _ body: (PaxFrameClient) async throws -> Result
  ) async throws -> Result {
    // Fast path: multiplex directly over the already-authenticated Watch frame connection
    // (0 Unix socket dial, 0 Hello RTT).
    if let live = liveClient {
      return try await body(live)
    }
    let client = try PaxFrameClient(socketPath: PaxFrameClient.frameSocketPath(from: socketPath))
    do {
      if expectedOwnerPID != nil {
        var options = FrameCallOptions.defaults
        options.timeout = .seconds(5)
        let hello = try await PaxFrameService(client).hello(
          .with {
            $0.clientVersion = self.clientVersion
            $0.protocolVersion = Self.protocolVersion
          }, options: options)
        try self.validateIdentity(hello)
      }
      let result = try await body(client)
      await client.close()
      return result
    } catch {
      await client.close()
      throw error
    }
  }

  func validateIdentity(_ hello: Pax_V1_HelloResponse) throws {
    try validate(protocolVersion: hello.protocolVersion)
    if let expectedOwnerPID {
      guard hello.ownerAppPid == expectedOwnerPID,
        hello.capabilities.contains("paxd.user"),
        let expectedFingerprint, !expectedFingerprint.isEmpty,
        hello.serviceFingerprint == expectedFingerprint
      else { throw ClientError.serviceIdentityUnknown }
    }
  }

  func validate(protocolVersion: UInt32) throws {
    guard protocolVersion == Self.protocolVersion else {
      throw ClientError.protocolMismatch(daemon: protocolVersion, client: Self.protocolVersion)
    }
  }
}
