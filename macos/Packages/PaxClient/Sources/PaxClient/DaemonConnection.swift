import Foundation
import PaxProto

/// 与 `pax-engine` 的唯一连接通道（actor：不碰主线程）。
///
/// 传输方式：Unix domain socket + 12 字节定长二进制帧（Pax Connect 2.0 M3，零 gRPC / 零 SwiftNIO）。
/// 本类只做连接与映射；重连退避、事件聚合（250ms 批次）与断线保留快照由 ConnectionSession 管理。
public actor DaemonConnection {
  /// 产品协议版本；与 api/pax.proto 的语义一起演进，握手不一致时 UI 提示升级。
  public static let protocolVersion: UInt32 = 54
  /// 生产环境的 socket 路径（daemon 以 root 运行，目录 root:admin 0750、socket 0660）。
  public static let defaultSocketPath = "/var/run/pax-connect/pax.sock"

  let clientID = UUID().uuidString
  var socketPath: String
  let expectedOwnerPID: UInt32?
  let expectedFingerprint: String?
  let clientVersion: String
  var liveClient: PaxFrameClient?
  var storeCommittedHandler: (@Sendable (UInt32, UInt64) -> Void)?
  var userAlertHandler: (@Sendable (Data) -> Void)?
  var liveTrafficWakeHandler: (@Sendable () -> Void)?

  public func setStoreCommittedHandler(_ handler: (@Sendable (UInt32, UInt64) -> Void)?) {
    storeCommittedHandler = handler
  }

  public init(
    socketPath: String, clientVersion: String? = nil,
    expectedOwnerPID: UInt32? = nil, expectedFingerprint: String? = nil,
    onStoreCommitted: (@Sendable (UInt32, UInt64) -> Void)? = nil,
    onUserAlert: (@Sendable (Data) -> Void)? = nil,
    onLiveTrafficWake: (@Sendable () -> Void)? = nil
  ) {
    self.expectedOwnerPID = expectedOwnerPID
    self.expectedFingerprint = expectedFingerprint
    self.socketPath = socketPath
    self.clientVersion = clientVersion ?? Self.bundleVersion
    self.storeCommittedHandler = onStoreCommitted
    self.userAlertHandler = onUserAlert
    self.liveTrafficWakeHandler = onLiveTrafficWake
  }

  /// App resolves the canonical socket before starting/recovering the single session.
  public func useSocket(_ path: String) { socketPath = path }

  /// 一次连接：首帧同步快照确认后才 ready；会话负责退避和排序。
  public func run(
    onReady: @escaping @Sendable (DaemonHandshake, DaemonSnapshot) async throws -> Void = { _, _ in
    },
    onEvent: @escaping @Sendable (DaemonEventEnvelope) async throws -> Void
  ) async throws {
    let (stream, continuation) = AsyncThrowingStream<Pax_V1_WatchEvent, Error>.makeStream()
    let committedHandler = storeCommittedHandler
    let alertHandler = userAlertHandler
    let trafficWakeHandler = liveTrafficWakeHandler
    let client = try PaxFrameClient(
      socketPath: PaxFrameClient.frameSocketPath(from: socketPath),
      onPush: { msgType, data in
        if msgType == DaemonFrameMsg.watchEvent {
          do {
            let ev = try Pax_V1_WatchEvent(serializedBytes: data)
            continuation.yield(ev)
          } catch {
            continuation.finish(throwing: ClientError.invalidEvent)
          }
        } else if msgType == DaemonFrameMsg.storeCommitted {
          if let decoded = PaxStoreDomainMask.decode(data) {
            committedHandler?(decoded.mask, decoded.revision)
          }
        } else if msgType == DaemonFrameMsg.userAlert {
          alertHandler?(data)
        } else if msgType == DaemonFrameMsg.liveTrafficWake {
          trafficWakeHandler?()
        } else if msgType == DaemonFrameMsg.watchEnd {
          if !data.isEmpty, let raw = String(data: data, encoding: .utf8) {
            continuation.finish(throwing: ClientError.classify(PaxFrameError.remote(raw)))
          } else {
            continuation.finish(throwing: ClientError.unavailable)
          }
        }
      },
      onDisconnect: {
        continuation.finish(throwing: ClientError.unavailable)
      }
    )
    let cleanup: () async -> Void = {
      self.liveClient = nil
      continuation.finish()
      await client.close()
    }
    do {
      let service = PaxFrameService(client)
      var options = FrameCallOptions.defaults
      options.timeout = .seconds(5)
      let hello = try await service.hello(
        .with {
          $0.clientVersion = self.clientVersion
          $0.protocolVersion = Self.protocolVersion
        },
        options: options)
      try self.validateIdentity(hello)
      self.liveClient = client
      let handshake = DaemonHandshake(
        daemonVersion: hello.daemonVersion,
        protocolVersion: hello.protocolVersion, snapshotSeq: hello.snapshotSeq,
        serviceFingerprint: hello.serviceFingerprint, capabilities: Set(hello.capabilities),
        initialInstall: hello.initialInstall, ownerAppPID: hello.ownerAppPid,
        daemonInstance: hello.daemonInstance, timezone: hello.timezone)
      try await service.startWatch(.with { $0.fromSeq = hello.snapshotSeq }, options: options)
      let boundary = SubscriptionBoundary()
      try await withThrowingTaskGroup(of: Void.self) { group in
        group.addTask {
          var first = true
          for try await proto in stream {
            try Task.checkCancellation()
            guard let event = DaemonEvent(proto: proto) else { throw ClientError.invalidEvent }
            if first {
              guard case .snapshot(let full) = event,
                proto.seq == full.snapshotVersion, proto.snapshotVersion == full.snapshotVersion
              else { throw ClientError.invalidEvent }
              await boundary.confirm()
              try await onReady(handshake, full)
              first = false
            } else {
              try await onEvent(
                DaemonEventEnvelope(
                  seq: proto.seq,
                  snapshotVersion: proto.snapshotVersion, event: event))
            }
          }
          throw ClientError.unavailable
        }
        group.addTask {
          try await Task.sleep(for: .seconds(5))
          if await !boundary.confirmed { throw ClientError.timeout }
        }
        defer { group.cancelAll() }
        while try await group.next() != nil {}
      }
      await cleanup()
    } catch {
      await cleanup()
      throw error
    }
  }

  /// Fresh authoritative snapshot before a destructive service update.
  public func getSnapshot() async throws -> DaemonSnapshot {
    try await withAuthenticatedClient { client in
      var options = FrameCallOptions.defaults
      options.timeout = .seconds(5)
      return DaemonSnapshot(
        proto: try await PaxFrameService(client).getSnapshot(
          .init(), options: options))
    }
  }

  public func updateRouteTLS(_ intent: RouteTLSIntent) async throws -> String {
    guard intent.mode != .unknown else { throw ClientError.invalidEvent }
    return try await withAuthenticatedClient {
      client in
      var options = FrameCallOptions.defaults
      options.timeout = .seconds(5)
      do {
        let ack = try await PaxFrameService(client).updateRouteTLS(
          .with {
            $0.routeID = intent.routeID
            $0.identityToken = intent.identityToken
            $0.expectedRevision = intent.expectedRevision
            $0.confirmSkip = intent.confirmSkip
            $0.mode = intent.mode == .skipVerify ? .skipVerify : .strict
          }, options: options)
        return ack.operationID
      } catch { throw ClientError.classify(error) }
    }
  }

  /// ACK confirms only admission of the operation; state comes from Watch.
  public func setProxyEnabled(_ enabled: Bool) async throws -> String {
    try await withAuthenticatedClient { client in
      var options = FrameCallOptions.defaults
      options.timeout = .seconds(5)
      do {
        let ack = try await PaxFrameService(client).setProxyEnabled(
          .with { $0.enabled = enabled }, options: options)
        return ack.operationID
      } catch { throw ClientError.classify(error) }
    }
  }

  /// Forwards App lifetime power events without expressing an ON intent.
  public func notifyPowerEvent(sleeping: Bool, sequence: UInt64) async throws {
    try await withAuthenticatedClient { client in
      var options = FrameCallOptions.defaults
      options.timeout = .seconds(3)
      _ = try await PaxFrameService(client).notifyPowerEvent(
        .with {
          $0.sleeping = sleeping
          $0.sequence = sequence
        }, options: options)
    }
  }

  /// Reports the pages currently visible to the user (whole-set replace). The daemon treats
  /// every page as hidden once no Watch subscription is open.
  public func setViewVisibility(_ views: [String]) async throws {
    try await withAuthenticatedClient { client in
      var options = FrameCallOptions.defaults
      options.timeout = .seconds(3)
      _ = try await PaxFrameService(client).setViewVisibility(
        .with { $0.views = views }, options: options)
    }
  }

  public func saveChainRoute(_ edit: ChainEdit) async throws -> String {
    try await withAuthenticatedClient { client in
      let service = PaxFrameService(client)
      var options = FrameCallOptions.defaults
      options.timeout = .seconds(5)
      let response = try await service.saveChainRoute(
        .with {
          $0.id = edit.id
          $0.name = edit.name
          $0.frontID = edit.front.id
          $0.finalID = edit.final.id
          $0.expectedRevision = edit.revision
          $0.frontRevision = edit.front.revision
          $0.finalRevision = edit.final.revision
          $0.clientID = self.clientID
          $0.requestID = edit.requestID
        }, options: options)
      return response.operationID
    }
  }
  public func routeHistory(_ id: String, metric: String = "", cursor: String = "") async throws
    -> RouteHistoryPage
  {
    try await withAuthenticatedClient { client in
      let service = PaxFrameService(client)
      var options = FrameCallOptions.defaults
      options.timeout = .seconds(5)
      let v = try await service.queryRouteHistory(
        .with {
          $0.routeID = id
          $0.metric = metric
          $0.cursor = cursor
          $0.limit = 100
        }, options: options)
      return RouteHistoryPage(
        items: v.items.map {
          RouteHistorySample(
            metric: $0.metric, network: $0.network, at: $0.at.date,
            configRevision: $0.configRevision,
            value: $0.value, success: $0.success,
            error: $0.hasError ? ProductError(proto: $0.error) : nil,
            exitIP: $0.exitIp, method: $0.method,
            exitLocation: $0.hasExitLocation ? ExitLocation(proto: $0.exitLocation) : nil)
        }, nextCursor: v.nextCursor, partial: v.partial)
    }
  }

  public func reconnectProxy() async throws -> String {
    try await withAuthenticatedClient { client in
      var options = FrameCallOptions.defaults
      options.timeout = .seconds(5)
      do {
        let ack = try await PaxFrameService(client).reconnectProxy(
          .init(), options: options)
        return ack.operationID
      } catch { throw ClientError.classify(error) }
    }
  }

  public func previewRoutes(
    _ source: String, subscription: Bool = false, sourceName: String = ""
  ) async throws -> RoutesPreview {
    do {
      return try await withAuthenticatedClient {
        client in
        var options = FrameCallOptions.defaults
        options.timeout = .seconds(30)
        return RoutesPreview(
          proto: try await PaxFrameService(client).previewRoutes(
            .with {
              $0.source = source
              $0.isSubscription = subscription
              $0.sourceName = sourceName
              $0.clientID = self.clientID
            }, options: options))
      }
    } catch let error as PaxFrameError {
      let known: Set<String> = [
        "subscription_format_unsupported", "subscription_provider_unsupported", "invalid_base64",
        "empty_import", "import_too_large",
        "preview_limit", "catalog_invalid",
        "fetch_forbidden", "fetch_dns_failed", "fetch_dns_poisoned", "fetch_tls_failed",
        "fetch_timeout",
        "fetch_http_failed",
        "fetch_connection_failed",
        "subscription_stale", "subscription_unavailable", "fetch_failed",
        "fetch_scheme_unsupported",
        "fetch_target_disallowed", "fetch_redirect_limit", "fetch_too_large", "fetch_url_invalid",
      ]
      if known.contains(error.remoteMessage) { throw ProductError(code: error.remoteMessage) }
      throw ClientError.classify(error)
    } catch { throw ClientError.classify(error) }
  }
  public func cancelPreview(_ token: String) async throws {
    try await withAuthenticatedClient { client in
      _ = try await PaxFrameService(client).cancelRoutesPreview(
        .with {
          $0.token = token
          $0.clientID = self.clientID
        })
    }
  }
  public func confirmPreview(_ preview: RoutesPreview, items: [String], automatic: Bool = false)
    async throws -> String
  {
    try await withAuthenticatedClient { client in
      let ack = try await PaxFrameService(client).confirmImportRoutes(
        .with {
          $0.token = preview.token
          $0.automatic = automatic
          $0.requestID = preview.token
          $0.expectedCatalogRevision = preview.revision
          $0.itemIds = items
          $0.clientID = self.clientID
        })
      return ack.operationID
    }
  }
  public func shutdownAppSession() async throws {
    try await withAuthenticatedClient { client in
      var options = FrameCallOptions.defaults
      options.timeout = .seconds(5)
      _ = try await PaxFrameService(client).shutdownAppSession(
        .init(), options: options)
    }
  }
  public func routeEditor(_ id: String) async throws -> RouteEdit {
    try await withAuthenticatedClient { client in
      RouteEdit(
        proto: try await PaxFrameService(client).getRouteEditor(
          .with { $0.routeID = id }))
    }
  }
  public func confirmTLSBatch(_ routes: [NodeProfile]) async throws -> String {
    try await withAuthenticatedClient { client in
      let ack = try await PaxFrameService(client).confirmRouteTLSBatch(
        .with {
          $0.clientID = self.clientID
          $0.requestID = UUID().uuidString
          $0.routes = routes.map { route in
            .with {
              $0.routeID = route.id
              $0.identityToken = route.tlsPolicy?.identityToken ?? ""
              $0.expectedRevision = route.tlsPolicy?.revision ?? 0
              $0.mode = .skipVerify
              $0.confirmSkip = true
            }
          }
        })
      return ack.operationID
    }
  }
  public func saveRoute(_ edit: RouteEdit) async throws -> String {
    try await withAuthenticatedClient { client in
      let service = PaxFrameService(client)
      var request = edit.proto
      request.clientID = self.clientID
      let ack =
        edit.routeID.isEmpty
        ? try await service.addRoute(request) : try await service.updateRoute(request)
      return ack.operationID
    }
  }
  public func saveRouteGroups(_ edit: RouteGroupsEdit) async throws -> String {
    try await withAuthenticatedClient { client in
      let ack = try await PaxFrameService(client).saveRouteGroups(
        .with {
          $0.groups = edit.groups.map { group in
            .with {
              $0.id = group.id
              $0.name = group.name
              $0.memberIds = group.memberIDs
            }
          }
          $0.expectedCatalogRevision = edit.expectedRevision
          $0.requestID = edit.requestID
          $0.clientID = self.clientID
        })
      return ack.operationID
    }
  }
  public func deleteRoute(_ route: NodeProfile) async throws -> String {
    try await withAuthenticatedClient { client in
      let ack = try await PaxFrameService(client).deleteRoute(
        .with {
          $0.routeID = route.id
          $0.expectedRevision = route.revision
        })
      return ack.operationID
    }
  }
  public func deleteRoutes(_ ids: [String], catalogRevision: UInt64) async throws -> String {
    try await withAuthenticatedClient { client in
      let ack = try await PaxFrameService(client).deleteRoutes(
        .with {
          $0.routeIds = ids
          $0.expectedCatalogRevision = catalogRevision
          $0.clientID = self.clientID
          $0.requestID = UUID().uuidString
        })
      return ack.operationID
    }
  }
  public func selectRoute(_ route: NodeProfile) async throws -> String {
    try await withAuthenticatedClient { client in
      let ack = try await PaxFrameService(client).selectRoute(
        .with {
          $0.routeID = route.id
          $0.expectedRouteRevision = route.revision
        })
      return ack.operationID
    }
  }

  /// 手动刷新一个订阅来源；返回的 operation id 只代表受理，结果经 Watch 送达。
  public func refreshSubscription(
    _ source: SubscriptionSummary, via route: NodeProfile? = nil, replacementURL: String = "",
    userAgent: String? = nil, useLastChannel: Bool = false
  )
    async throws -> String
  {
    try await withAuthenticatedClient { client in
      var options = FrameCallOptions.defaults
      options.timeout = .seconds(5)
      do {
        let ack = try await PaxFrameService(client).refreshSubscription(
          .with {
            $0.subscriptionID = source.id
            $0.expectedSourceRevision = source.revision
            $0.replacementURL = replacementURL
            if let userAgent { $0.userAgent = userAgent }
            $0.useLastChannel = useLastChannel
            if let route {
              $0.routeID = route.id
              $0.expectedRouteRevision = route.revision
              $0.expectedConfigRevision = route.configRevision
            }
          }, options: options)
        return ack.operationID
      } catch { throw ClientError.classify(error) }
    }
  }

  /// 恢复一条被隐藏的订阅线路；恢复不隐式选择或连接。
  public func deleteSubscription(_ source: SubscriptionSummary, catalogRevision: UInt64)
    async throws -> String
  {
    try await withAuthenticatedClient { client in
      let ack = try await PaxFrameService(client).deleteSubscription(
        .with {
          $0.subscriptionID = source.id
          $0.expectedSourceRevision = source.revision
          $0.expectedCatalogRevision = catalogRevision
          $0.clientID = self.clientID
          $0.requestID = UUID().uuidString
        })
      return ack.operationID
    }
  }
  public func restoreRoute(_ route: NodeProfile) async throws -> String {
    try await withAuthenticatedClient { client in
      let ack = try await PaxFrameService(client).restoreSubscriptionRoute(
        .with {
          $0.routeID = route.id
          $0.expectedRevision = route.revision
        })
      return ack.operationID
    }
  }

  /// 取消仍在进行的后台操作（订阅刷新或线路测试）。
  public func cancelOperation(_ operationID: String) async throws {
    try await withAuthenticatedClient { client in
      _ = try await PaxFrameService(client).cancelOperation(
        .with { $0.operationID = operationID })
    }
  }

  private static var bundleVersion: String {
    Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
  }
}

// The deadline observes only establishment, never the lifetime of a healthy stream.
private actor SubscriptionBoundary {
  private(set) var confirmed = false
  func confirm() { confirmed = true }
}

extension DaemonConnection: DaemonTransport {}
