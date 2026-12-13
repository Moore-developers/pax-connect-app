import AppKit
import PaxCore
import PaxUI

@MainActor
final class RouteChainController: RouteModalController {
  override var localizedTitleKey: String? { "modal.route.chain" }
  override var localizedSubtitleKey: String? { "modal.route.chain_note" }

  private let store: RouteWorkbenchStore
  private let finalID: String
  private let completed: (String) -> Void
  private let fronts = PaxRoutePicker()
  private let name = PaxRouteField("")
  private let preview = NSStackView()
  private var proposedName = ""
  private var choices: [NodeProfile] = []
  private var frozenFinal: NodeProfile?
  private var saving = false
  init(store: RouteWorkbenchStore, finalID: String, completed: @escaping (String) -> Void) {
    self.store = store
    self.finalID = finalID
    self.completed = completed
    super.init(title: "创建链式代理", subtitle: "前置连接 → 最终出口", symbol: "network", tone: .purple)
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }
  override func loadView() {
    super.loadView()
    fronts.addItem(withTitle: self.interfaceCopy.text("interface_detail.6b8d3face3"))
    choices = store.eligibleFronts(final: finalID)
    frozenFinal = store.node(finalID)
    fronts.addItems(
      withTitles: choices.map { front in
        let metric = store.info(front.id, context: self.interfaceCopy.context).latency
        if let value = metric.value, !metric.historical {
          return "\(front.name) · \(Int(value.rounded()))ms"
        }
        return front.name
      })
    fronts.target = self
    fronts.action = #selector(changed)
    fronts.font = PaxTheme.Typography.label(size: PaxTheme.Routes.bodyFont)
    let final = NSStackView(views: [
      PaxRouteIcon.view("server.rack"),
      PaxRouteText.label(
        store.node(finalID)?.name ?? self.interfaceCopy.text("interface_detail.460b3574e4")),
      PaxFeatureTag(store.node(finalID)?.protocolName.uppercased() ?? "", style: .protocolLabel),
    ])
    pane.add(
      PaxFormGrid(
        rows: [
          [
            self.interfaceCopy.routeLabel(
              "action.routes.front_route", font: PaxTheme.Typography.caption(), secondary: true),
            fronts,
          ],
          [
            self.interfaceCopy.routeLabel(
              "action.routes.final_route", font: PaxTheme.Typography.caption(), secondary: true),
            final,
          ],
          [
            self.interfaceCopy.routeLabel(
              "action.routes.chain_name_ax", font: PaxTheme.Typography.caption(), secondary: true),
            name,
          ],
        ], style: .labelled))
    preview.orientation = .vertical
    preview.alignment = .leading
    pane.add(preview)
    pane.add(
      self.interfaceCopy.routeLabel(
        "action.routes.chain_note", font: PaxTheme.Typography.caption(), secondary: true,
        wrapping: true))
    pane.setActions([
      button(self.interfaceCopy.text("common.cancel"), #selector(close)),
      button(self.interfaceCopy.text("action.common.create"), #selector(create), primary: true),
    ])
    if let defaultIndex = preferredFrontIndex() {
      fronts.selectItem(at: defaultIndex + 1)
      changed()
    }
  }
  private func preferredFrontIndex() -> Int? {
    guard !choices.isEmpty else { return nil }
    if let currentID = store.currentRouteID,
      let index = choices.firstIndex(where: { $0.id == currentID })
    {
      return index
    }
    var bestIndex: Int?
    var bestLatency = Double.greatestFiniteMagnitude
    for (idx, choice) in choices.enumerated() {
      let metric = store.info(choice.id, context: self.interfaceCopy.context).latency
      if let value = metric.value, !metric.historical, value < bestLatency {
        bestLatency = value
        bestIndex = idx
      }
    }
    return bestIndex ?? 0
  }
  @objc private func changed() {
    let routes = choices
    let index = fronts.indexOfSelectedItem - 1
    guard routes.indices.contains(index), let final = store.node(finalID) else { return }
    let front = routes[index]
    let finalInfo = store.info(finalID, context: self.interfaceCopy.context)
    let suggested = RouteDefaultName.chain(
      frontName: front.name,
      finalName: final.name,
      finalCountry: finalInfo.exitLocation?.country,
      finalISP: finalInfo.exitLocation?.isp)
    if name.stringValue.isEmpty || name.stringValue == proposedName {
      name.stringValue = suggested
    }
    name.placeholderString = suggested
    proposedName = suggested
    for child in preview.arrangedSubviews {
      preview.removeArrangedSubview(child)
      child.removeFromSuperview()
    }
    let view = PaxConnectionPath(
      nodes: store.path(frontID: front.id, finalID: finalID, context: self.interfaceCopy.context))
    preview.addArrangedSubview(view)
    view.widthAnchor.constraint(equalTo: preview.widthAnchor).isActive = true
    pane.invalidateContentSize()
  }
  @objc private func create() {
    guard !saving else { return }
    let routes = choices
    let index = fronts.indexOfSelectedItem - 1
    guard routes.indices.contains(index) else {
      showError(
        RouteWorkbenchStore.EditError(self.interfaceCopy.text("interface_detail.be52e9d5f1")))
      return
    }
    let resolvedName =
      name.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      ? proposedName
      : name.stringValue
    if store.isLive {
      saving = true
      pane.status.stringValue = self.interfaceCopy.text("interface_detail.7c0305bc0c")
      Task { [weak self] in
        guard let self else { return }
        do {
          let id = try await self.store.createChainLive(
            front: routes[index].id, final: self.finalID, name: resolvedName,
            frozenFront: routes[index], frozenFinal: self.frozenFinal)
          self.close()
          self.completed(id)
        } catch {
          self.saving = false
          self.showError(error)
        }
      }
      return
    }
    do {
      let id = try store.createChain(
        front: routes[index].id, final: finalID, name: resolvedName)
      let completed = self.completed
      close()
      completed(id)
    } catch { showError(error) }
  }
}
