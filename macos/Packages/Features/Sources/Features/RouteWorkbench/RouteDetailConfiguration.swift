import AppKit
import PaxCore
import PaxUI

extension RouteDetailController {
  func configuration() {
    guard let draft, let node = store.node(id) else { return }
    let connection = store.connection(draft)
    let routeInfo = store.info(id, context: self.interfaceCopy.context)
    if routeInfo.chain == nil, ["socks", "http"].contains(node.protocolName) {
      do {
        let form = RouteProxyForm(
          try ProxyRouteDraft(document: draft.json, name: draft.name), editing: true,
          context: self.interfaceCopy.context)
        form.onResize = { [weak self] in self?.pane.invalidateContentSize() }
        proxyForm = form
        section(
          self.interfaceCopy.text("interface_detail.48b970b568"), symbol: "slider.horizontal.3",
          views: [form])
      } catch { showError(error) }
      return
    }
    section(
      self.interfaceCopy.text("interface_detail.328fb2fbfd"), symbol: "info.circle",
      views: [
        configurationField(
          self.interfaceCopy.text("interface_detail.2035432e8a"), "name", draft.name)
      ])
    if let chain = routeInfo.chain {
      let isEN = interfaceCopy.context.language == .english
      let front = store.node(chain.front)
      let final = store.node(chain.final)
      let frontInfo = front.map { store.info($0.id, context: interfaceCopy.context) }
      let finalInfo = final.map { store.info($0.id, context: interfaceCopy.context) }
      let preflight = RouteChainPreflight.evaluate(
        front: front, frontInfo: frontInfo, final: final, finalInfo: finalInfo, isEnglish: isEN)
      let topology = RouteChainTopologyView()
      let frontMS = frontInfo?.latency.value.flatMap {
        frontInfo?.latency.historical == true ? nil : $0
      }
      let chainMS = routeInfo.latency.value.flatMap {
        routeInfo.latency.historical == true ? nil : $0
      }
      topology.apply(
        .init(
          localSubtitle: isEN ? "Local Entry" : "本机入口",
          localStatus: store.isRunning
            ? (isEN ? "Protected" : "已保护") : (isEN ? "Proxy Off" : "代理未开启"),
          frontTitle: front?.name ?? (isEN ? "Removed Relay" : "前置已移除"),
          frontBadge: frontInfo?.cfIP != nil
            ? "CF" : front.map { ProxyRoutePresentation.protocolLabel($0) } ?? "",
          frontBadgeSolid: false,
          frontProto: front.map { RouteChainPreflight.stackSummary(for: $0) } ?? "—",
          frontStatus: frontMS.map { "\(Int($0.rounded())) ms · " + (isEN ? "Direct" : "直连") }
            ?? (isEN ? "Untested" : "待测速"),
          frontChanged: false,
          frontMissing: preflight.missingFront,
          frontProbing: false,
          finalTitle: final?.name ?? (isEN ? "Final Exit" : "最终出口"),
          finalBadge: final.map { ProxyRoutePresentation.protocolLabel($0) } ?? "",
          finalBadgeSolid: false,
          finalMeta: final.flatMap { f in
            finalInfo.map {
              RouteChainPreflight.regionSummary(for: f, info: $0, context: interfaceCopy.context)
            }
          } ?? "—",
          finalStatus: chainMS.map { "\(Int($0.rounded())) ms · " + (isEN ? "Verified" : "已实测") }
            ?? (isEN ? "Untested" : "待链上实测"),
          finalStatusColor: chainMS != nil
            ? RouteChainPalette.green : RouteChainPalette.textTertiary,
          finalChanged: false,
          finalProbing: false,
          preflight: preflight,
          exitIPSuffix: routeInfo.exitIP.map { " · \($0)" } ?? "",
          probeButtonTitle: isEN ? "Probe Chain" : "检测连通性",
          probeButtonEnabled: !preflight.blocked && store.canTest(id)))
      topology.onProbe = { [weak self] in
        guard let self else { return }
        self.store.perform(.test(self.id, .latency))
      }
      let openEditor = PaxRouteButton(
        isEN ? "Edit Chained Proxy…" : "修改链式代理…",
        symbol: "point.3.connected.trianglepath.dotted",
        style: .primary, target: self, action: #selector(openChainEditor))
      section(
        self.interfaceCopy.text("action.traffic.connection_path"),
        symbol: "point.3.connected.trianglepath.dotted",
        views: [topology, openEditor])
      return
    }
    let server = field(
      self.interfaceCopy.text("action.routes.server_address"), value: draft.server,
      identifier: "server")
    inputs["server"] = server.1
    server.1.delegate = self
    var serverView: NSView = server.0
    if connection.supportsCF {
      let choose = button(self.interfaceCopy.text("action.cf.choose_ip"), #selector(chooseCF))
      choose.isEnabled = !store.isLive || store.hasCFCandidates
      choose.setAccessibilityIdentifier("choose-cf-ip")
      choose.image = PaxRouteIcon.image("cloud")
      choose.imagePosition = .imageLeading
      // Label above address row.
      let label = server.0.arrangedSubviews.first
      server.0.removeArrangedSubview(server.1)
      server.1.removeFromSuperview()
      let line = NSStackView(views: [server.1, choose])
      line.spacing = PaxTheme.Spacing.tight
      let vertical = NSStackView()
      vertical.orientation = .vertical
      vertical.alignment = .leading
      vertical.spacing = PaxTheme.Spacing.tight
      if let label {
        server.0.removeArrangedSubview(label)
        label.removeFromSuperview()
        vertical.addArrangedSubview(label)
      }
      vertical.addArrangedSubview(line)
      line.widthAnchor.constraint(equalTo: vertical.widthAnchor).isActive = true
      let enabled = NSButton(
        checkboxWithTitle: self.interfaceCopy.text("action.cf.use_entry"), target: self,
        action: #selector(cfEnabled(_:)))
      enabled.state = draft.cf ? .on : .off
      enabled.font = PaxTheme.Typography.caption()
      vertical.addArrangedSubview(enabled)
      serverView = vertical
    }
    let port = configurationField(self.interfaceCopy.text("log_detail.port"), "port", draft.port)
    var rows: [[NSView]] = [
      [serverView],
      [
        port,
        ["ws", "httpupgrade"].contains(connection.transport)
          ? configurationField(
            self.interfaceCopy.text("interface_detail.01d9ab0ecc"), "host", draft.host) : NSView(),
      ],
    ]
    var spanning: Set<Int> = [0]
    if connection.security != "none" {
      spanning.insert(rows.count)
      rows.append([
        configurationField(self.interfaceCopy.text("interface_detail.87280a55d5"), "sni", draft.sni)
      ])
    }
    if connection.security == "tls" {
      let fragment = NSButton(
        checkboxWithTitle: self.interfaceCopy.text("action.routes.tls_fragment"), target: self,
        action: #selector(recordFragmentChanged(_:)))
      fragment.state = draft.recordFragment ? .on : .off
      fragment.font = PaxTheme.Typography.caption()
      fragment.toolTip = self.interfaceCopy.text("interface_detail.43c3caed45")
      fragment.setAccessibilityIdentifier("route-tls-record-fragment")
      spanning.insert(rows.count)
      rows.append([fragment])
    }
    let labels = NSStackView(views: [
      PaxFeatureTag(node.protocolName.uppercased()),
      PaxFeatureTag(connection.transport.uppercased(), style: .protocolLabel),
      PaxFeatureTag(connection.security.uppercased(), style: .protocolLabel),
    ])
    section(
      self.interfaceCopy.text("interface_detail.8d07216266"), symbol: "slider.horizontal.3",
      views: [
        PaxFormGrid(rows: rows, spanning: spanning),
        self.interfaceCopy.routeLabel(
          "action.routes.server_note", font: PaxTheme.Typography.caption(),
          secondary: true, wrapping: true), labels,
      ])
  }
  private func configurationField(_ title: String, _ key: String, _ value: String) -> NSView {
    let pair = field(title, value: value, identifier: key)
    pair.1.delegate = self
    inputs[key] = pair.1
    return pair.0
  }
  @objc func openChainEditor() {
    let editController = RouteChainController(store: store, editingID: id) { [weak self] in
      guard let self else { return }
      self.draft = self.store.draft(self.id)
      self.original = self.draft
      self.render()
      self.store.perform(.test(self.id, .latency))
    }
    presentRouteModal(editController)
  }
}
