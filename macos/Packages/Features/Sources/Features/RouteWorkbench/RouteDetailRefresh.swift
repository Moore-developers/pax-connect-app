import Foundation
import PaxCore

extension RouteDetailController {
  /// 并发拉取历史与用量，物理出口探测 60s TTL 异步不阻塞首屏。
  func loadInitialLiveData() {
    guard store.isLive else { return }
    initialUsageRequested = true
    let period = ["today", "week", "month"][usageRange]
    dataTask = Task { [weak self] in
      guard let self else { return }
      async let historyLoad: Void = self.store.loadMeasurementHistory(self.id)
      async let usageLoad: Void = self.store.setUsagePeriod(self.id, period: period)
      _ = await (historyLoad, usageLoad)
    }
    let egressStale =
      store.routes?.physicalEgress?.at.map { Date().timeIntervalSince($0) > 60 } ?? true
    if egressStale {
      physicalTask = Task { [weak self] in await self?.store.refreshPhysical() }
    }
  }

  func cancelLiveTasks(saving: Bool) {
    store.refresh?.pageDidDisappear(.routeDetail)
    dataTask?.cancel()
    dataTask = nil
    physicalTask?.cancel()
    physicalTask = nil
    usageRefreshTask?.cancel()
    usageRefreshTask = nil
    if !saving { cancelPendingEdit() }
  }

  /// 随流量信号（最小 60s）重读使用记录；首次开页已由 loadView 并发加载，避免 viewWillAppear 重复发请求。
  func startUsageRefresh() {
    guard store.isLive, let refresh = store.refresh else { return }
    refresh.bind(.routeDetail) { [weak self] in
      guard let self else { return }
      if self.initialUsageRequested {
        self.initialUsageRequested = false
        return
      }
      self.usageRefreshTask?.cancel()
      self.usageRefreshTask = Task { await self.store.refreshRouteUsage(self.id) }
    }
    refresh.pageDidAppear(.routeDetail)
  }
  @objc func reloadHistory() {
    Task { [store, id] in await store.loadMeasurementHistory(id) }
  }
  @objc func moreUsage() {
    Task { [store, id] in await store.refreshRouteUsage(id, more: true) }
  }
  @objc func moreHistory() {
    Task { [store, id] in await store.loadMeasurementHistory(id, more: true) }
  }
}
