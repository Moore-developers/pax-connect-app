import AppKit
import Observation
import PaxCore
import PaxUI

/// The diagnostic overview scrolls as one page in the presentation container.
@MainActor final class TrafficPathController: RouteModalController {
  override var localizedSubtitleKey: String? { "modal.network.environment_note" }
  override var localizedTitleKey: String? { "routes.diagnostics" }
  private let store: TrafficPathStore
  private let connection: ConnectionStore?
  private var workbench: NetworkDiagnosticView?
  private lazy var progressView = NetworkDiagnosticProgressView(context: interfaceCopy.context)
  private var refreshButton: PaxRouteButton?
  private var observedEnvironmentBoundary: String?
  private var observedBoundary: String?
  private var task: Task<Void, Never>?
  private var retainedOnClose = false
  private let autoStart: Bool
  private var didAutoStart = false
  private var wasBusy = false

  init(store: TrafficPathStore, connection: ConnectionStore? = nil, autoStart: Bool = false) {
    self.store = store
    self.connection = connection
    self.autoStart = autoStart
    super.init(
      title: "线路诊断", subtitle: "检测当前 Mac 与浏览器的网络环境",
      size: PaxTheme.Routes.diagnosticWorkspace, style: .overview, symbol: "network")
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  override func loadView() {
    super.loadView()
    let refresh = button(
      self.interfaceCopy.text("action.diagnostic.start"), #selector(recheck), primary: true)
    refresh.setAccessibilityIdentifier("network-diagnostic-run")
    refreshButton = refresh
    pane.identityActions.insertArrangedSubview(refresh, at: 0)
    pane.header.addArrangedSubview(progressView)
    progressView.widthAnchor.constraint(equalTo: pane.header.widthAnchor).isActive = true
    progressView.onResize = { [weak self] in self?.pane.invalidateContentSize() }
    if let network = store.network {
      network.topic = 0
      let content = NetworkDiagnosticView(
        store: network, context: interfaceCopy.context)
      content.onResize = { [weak self] in self?.pane.invalidateContentSize() }
      workbench = content
      pane.add(content)
    } else {
      pane.add(self.interfaceCopy.routeLabel("action.diagnostic.unavailable", wrapping: true))
    }
    pane.setActions([button(self.interfaceCopy.text("common.close"), #selector(close))])
    observe()
    task = Task { [weak self, store] in
      await store.refresh()
      guard let self else { return }
      self.task = nil
      if self.autoStart, !self.didAutoStart, let network = store.network,
        !network.busy, network.currentEnvironment?.busy != true
      {
        self.didAutoStart = true
        network.startAll()
      }
    }
  }

  private func targetRouteName() -> String {
    if let selectedID = connection?.routesStore?.selectedRouteID,
      let route = connection?.routesStore?.routes.first(where: { $0.id == selectedID }),
      !route.name.isEmpty
    {
      return route.name
    }
    if let current = connection?.currentRoute?.name, !current.isEmpty { return current }
    return store.network?.report?.targetRouteName ?? ""
  }

  private func observe() {
    withObservationTracking {
      render()
    } onChange: { [weak self] in
      Task { @MainActor in self?.observe() }
    }
  }
  private func render() {
    let network = store.network
    let environment = network?.currentEnvironment
    if let network { progressView.apply(network) }
    let environmentBoundary =
      "\(connection?.connectionGeneration ?? 0)|\(connection?.currentRoute?.id ?? "")|\(connection?.routesStore?.physicalEgress?.network ?? "")|\(connection?.connection == .connected)"
    if let old = observedEnvironmentBoundary, old != environmentBoundary {
      environment?.invalidate()
    }
    observedEnvironmentBoundary = environmentBoundary
    let selected = network?.report?.targetRouteID ?? store.report?.targetRouteID ?? ""
    let route = connection?.routesStore?.routes.first { $0.id == selected }
    let boundary =
      "\(connection?.connectionGeneration ?? 0)|\(connection?.currentRoute?.id ?? "")|\(connection?.routesStore?.physicalEgress?.network ?? "")|\(connection?.routesStore?.selectedRouteID ?? "")|\(route?.configRevision ?? 0)|\(connection?.connection == .connected)"
    if let old = observedBoundary, old != boundary { network?.invalidate() }
    observedBoundary = boundary
    let activeBusy = environment?.busy == true || network?.busy == true
    let hasRecord = environment?.report != nil || network?.report != nil
    let running = connection?.status == .protected || connection?.status == .degraded
    let currentSessionKey = DashboardShieldProjection.sessionKey(
      connectionGeneration: connection?.connectionGeneration ?? 0,
      routeID: connection?.currentRoute?.id,
      configRevision: connection?.currentRoute?.configRevision,
      physicalNetwork: connection?.routesStore?.physicalEgress?.network,
      running: running)
    if wasBusy && !activeBusy && hasRecord {
      network?.verifiedSessionKey = currentSessionKey
    }
    wasBusy = activeBusy
    refreshButton?.title =
      activeBusy
      ? self.interfaceCopy.text("interface_detail.605fca0de8")
      : !hasRecord
        ? self.interfaceCopy.text("action.diagnostic.start")
        : self.interfaceCopy.text("interface_detail.a13550662f")
    refreshButton?.isEnabled = network != nil
    refreshButton?.isLoading = activeBusy
    let messages = [
      network?.message(context: interfaceCopy.context),
      environment?.message(context: interfaceCopy.context),
    ].compactMap { $0 }
    let historical =
      (network?.isShowingHistoryMessage ?? true) && (environment?.isShowingHistoryMessage ?? true)
    pane.status.stringValue =
      network?.historyMessage(context: interfaceCopy.context)
      ?? (historical
        ? interfaceCopy.text("interface_detail.f4d97d29fd")
        : messages.joined(separator: interfaceCopy.context.language == .chinese ? "；" : "; "))
    pane.status.isHidden = false
    workbench?.fallbackProxyMode = connection?.connection == .connected ? "rule" : "direct"
    workbench?.activeRouteName = targetRouteName()
    workbench?.apply()
  }
  @objc private func recheck() {
    guard let network = store.network else { return }
    if network.busy || network.currentEnvironment?.busy == true {
      network.cancel()
      network.currentEnvironment?.cancel()
    } else {
      network.startAll()
    }
  }
  private func clear() {
    guard !retainedOnClose else { return }
    retainedOnClose = true
    progressView.invalidate()
    task?.cancel()
    task = nil
    store.network?.retainLastResult()
    store.clear()
  }
  override func close() {
    clear()
    super.close()
  }
  override func viewDidDisappear() {
    super.viewDidDisappear()
    clear()
  }
}
