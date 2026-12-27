import AppKit
import PaxCore
import PaxUI

/// 概览「流量分析」的接线：列表与流量页共用 `RoutingTrafficList`，窗口固定今日，最多十行。
extension WorkbenchDashboardViewController {
  static func makeAnalysisCard() -> PaxTrafficAnalysisCard {
    PaxTrafficAnalysisCard(
      periodTitle: RoutingWorkbenchStore.Period.day.title,
      dimensions: ["应用", "域名", "系统与 DNS", "异常"])
  }
  func installAnalysis() {
    analysisList.onOpen = { [weak self] id in self?.showRequest(id) }
    analysisList.availableRoutes = { [weak self] in self?.liveRoutes?.routes ?? [] }
    analysisList.onQuickRouteFeedback = { [weak self] message in
      guard let self else { return }
      self.notice.stringValue = message
      self.notice.isHidden = false
      self.noticeHost.isHidden = false
      self.document.needsLayout = true
      Task { @MainActor [weak self] in
        try? await Task.sleep(for: .seconds(4))
        guard let self, self.notice.stringValue == message else { return }
        self.notice.stringValue = ""
        self.notice.isHidden = true
        self.noticeHost.isHidden = true
        self.document.needsLayout = true
      }
    }
    if telemetry != nil {
      Task { @MainActor [weak self] in
        try? await Task.sleep(for: .milliseconds(800))
        self?.analysisStore.reloadLibrary()
      }
    }
    analysis.onDimension = { [weak self] index in
      guard let self else { return }
      self.detailTask?.cancel()
      guard let dimension = RoutingWorkbenchStore.Dimension(rawValue: index) else { return }
      self.changeAnalysis(.dimension(dimension))
    }
    analysis.onFilter = { [weak self] index in
      if let value = RoutingWorkbenchStore.Direction(rawValue: index) {
        self?.changeAnalysis(.direction(value))
        self?.syncTotalFilterFromAnalysis(value)
      }
    }
  }
  /// 真实数据由 PaxTrafficReadStore 同步首帧 + PaxLiveHub 1Hz 热增量驱动，零闪白。
  func changeAnalysis(_ intent: RoutingWorkbenchStore.Intent) {
    analysisStore.perform(intent)
    if telemetry != nil, !analysisStore.tabCacheState.lastSwitchFreshHit {
      var filter = TrafficFilter()
      filter.window = "today"
      filter.dimension = analysisStore.dimension.wireName
      filter.direction = ["all", "proxy", "direct"][min(2, analysisStore.direction.rawValue)]
      filter.search = analysisStore.search
      filter.limit = UInt32(max(analysisStore.livePageLimit, 15))
      if let page = PaxTrafficReadStore.shared.queryTrafficPageSync(
        filter: filter, history: telemetry?.history ?? HistoryState())
      {
        analysisStore.livePage = page
        analysisStore.liveLoading = false
        syncAnalysisDirectionLabels()
        presentAnalysis()
        return
      }
      syncAnalysisDirectionLabels()
      restartTelemetry()
    }
    syncAnalysisDirectionLabels()
  }
  func syncAnalysisDirectionLabels() {
    let isEN = interfaceCopy.context.language == .english
    let labels: [String] =
      analysisStore.dimension == .anomaly
      ? (isEN ? ["All", "Timeouts", "Blocked"] : ["全部", "超时失败", "已阻断"])
      : (isEN ? ["All", "Proxy", "Direct"] : ["全部", "代理", "直连"])
    analysis.applyFilterLabels(labels)
  }
  func renderAnalysis() {
    analysisList.render(
      in: analysis,
      enabled: liveRoutes == nil || telemetry?.trafficAvailable == true
        || !PaxDataDirectory.directSQLiteDisabled)
  }
  public func focusSearch() {
    tooltip.close()
    let sheet = WorkbenchSheet(
      title: self.interfaceCopy.text("interface_detail.0647744dca"),
      explanation: self.interfaceCopy.text("interface_detail.134f8227ab"))
    let input = NSSearchField()
    input.stringValue = analysisStore.search
    sheet.addView(input)
    sheet.addAction(self.interfaceCopy.text("interface_detail.dd0a97ab36")) {
      [weak self, weak sheet] in
      self?.changeAnalysis(.search(input.stringValue))
      sheet?.dismissSheet()
    }
    presentAsSheet(sheet)
  }
  func showRequest(_ id: String) {
    if telemetry != nil {
      analysisStore.liveFrozen = true
      detailTask?.cancel()
      detailTask = analysisList.loadDetail(
        id, visibleOn: .dashboard,
        present: { [weak self] controller in
          guard let self else { return }
          self.notice.stringValue = ""
          self.notice.isHidden = true
          self.noticeHost.isHidden = true
          let prevDismiss = controller.onDismissed
          controller.onDismissed = { [weak self] in
            self?.analysisStore.liveFrozen = false
            prevDismiss?()
          }
          self.presentWorkbenchModal(controller)
        },
        fail: { [weak self] message in
          guard let self else { return }
          self.analysisStore.liveFrozen = false
          self.notice.isHidden = false
          self.noticeHost.isHidden = false
          self.notice.stringValue = message
          self.document.needsLayout = true
        })
      return
    }
    guard presentedViewControllers?.isEmpty != false,
      let row = analysisStore.visibleRows.first(where: { $0.id == id })
    else { return }
    tooltip.close()
    presentWorkbenchModal(
      WorkbenchTrafficDetailController(
        snapshot: analysisStore.trafficDetail(for: row), tooltip: tooltip,
        icons: analysisList.icons, ruleStore: analysisStore))
  }
}

extension RoutingTrafficList {
  /// 把当前数据填入概览卡片：最多十行，不足五行用占位行补齐固定高度。
  func render(in card: PaxTrafficAnalysisCard, enabled: Bool = true) {
    let limit = store.livePageLimit
    let count = min(
      limit,
      store.telemetry == nil ? store.visibleRows.count : store.livePage.items.count)
    let message =
      store.liveLoading && count == 0
      ? context.text("traffic_details.b8735f7ddc") : emptyMessage(unknownSourceBelow: false)
    card.show(activeTable)
    let changed = render(
      emptyMessage: "", limit: limit,
      minimumRows: 0)
    card.apply(
      dimensionIndex: store.dimension.rawValue,
      filterIndex: min(2, store.direction.rawValue),
      accessibilityTitle: context.text("dashboard.analysis_rows", ["count": String(count)]),
      emptyMessage: count == 0 ? message : nil, controlsEnabled: enabled)
    if changed { activeTable.preparePageRows() }
  }
}
