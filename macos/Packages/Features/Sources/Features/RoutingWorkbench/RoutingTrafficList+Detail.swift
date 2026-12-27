import PaxCore

extension RoutingTrafficList {
  /// 读取并展示一行的实时详情，含 系统 行。两页共用读取、过期判断与维度映射；
  /// 返回的任务由调用方持有，离开页面时取消。
  func loadDetail(
    _ id: String, visibleOn page: TelemetryPage,
    present: @escaping @MainActor (WorkbenchTrafficDetailController) -> Void,
    fail: @escaping @MainActor (String) -> Void
  ) -> Task<Void, Never>? {
    guard let telemetry = store.telemetry else { return nil }
    let capturedDimension = store.dimension
    let fact = factForRow(id)
    let resolvedDimension: RoutingWorkbenchStore.Dimension = {
      guard capturedDimension == .anomaly else { return capturedDimension }
      switch fact?.sourceKind {
      case "domain": return .domain
      case "system": return .system
      default: return .application
      }
    }()
    var fallback = TrafficFilter()
    fallback.limit = UInt32(max(store.livePageLimit, 200))
    fallback.dimension = resolvedDimension.wireName
    fallback.direction =
      capturedDimension == .anomaly
      ? "all" : ["all", "proxy", "direct"][min(2, store.direction.rawValue)]
    fallback.window = store.period == .day ? "today" : store.period.window
    fallback.search = store.search
    fallback.groupApplications = resolvedDimension == .application
    var query = TrafficDetailQuery()
    query.limit = 20
    query.groupConnections = true
    query.rowID = id
    query.readToken = store.livePage.readToken
    query.fallbackQuery = fallback
    let dimension: TrafficDimension =
      resolvedDimension == .system
      ? .system : resolvedDimension == .domain ? .domain : .application
    return Task { [weak self] in
      do {
        // 优先直读 traffic.db + logs.db（零 RPC）；DNS/minute 等特例自动回退 daemon。
        let detail: TrafficDetail
        if let direct = await PaxTrafficReadStore.shared.queryTrafficDetail(
          query: query, history: telemetry.history)
        {
          detail = direct
        } else {
          detail = try await telemetry.trafficDetail(query)
        }
        guard let self, !Task.isCancelled, telemetry.isShown(page, focus: false),
          self.store.dimension == capturedDimension
        else { return }
        present(
          WorkbenchTrafficDetailController(
            detail: detail, dimension: dimension, telemetry: telemetry, tooltip: self.tooltip,
            icons: self.icons, ruleStore: self.store, sourceQuery: query, context: self.context))
      } catch {
        if !Task.isCancelled, self?.store.dimension == capturedDimension {
          fail(ProductErrorPresentation.display(error))
        }
      }
    }
  }
}
