import AppKit
import PaxCore
import PaxUI

extension AIUsageViewController {
  func renderProfiles() {
    let addProfile = actions.button(
      "", primary: true, enabled: store.configuration.available, id: "ai-add-profile"
    ) { [weak self] in
      guard let self else { return }
      self.presentWorkbenchModal(AIProfileEditor(store: self.store))
    }
    interfaceCopy.button(addProfile, key: "ai_usage.add_profile")
    let tools = AIUsageLayout.stack([addProfile], vertical: false)
    let count = AIUsageLayout.label("", secondary: true)
    let profilesTitle = AIUsageLayout.heading("API Profile")
    let header = AIUsageLayout.stack(
      [
        profilesTitle, count,
        NSView(), tools,
      ], vertical: false)
    let update: () -> Void = { [weak self, weak count] in
      guard let self else { return }
      count?.stringValue =
        self.interfaceCopy.text(
          "interface_detail.e06e69085b",
          [
            "arg0": String(describing: self.store.profiles.count),
            "arg1": String(describing: self.store.configurableClients.count),
          ])
    }
    contentRefreshers.append(update)
    update()
    let clientsTitle = AIUsageLayout.heading(interfaceCopy.text("ai_usage.client_usage"))
    interfaceCopy.bind(clientsTitle, key: "ai_usage.client_usage") { $0.stringValue = $1 }
    let scope = PaxText.label(
      interfaceCopy.text("ai_workbench.local_scope"), font: PaxTheme.Typography.caption(),
      secondary: true, wrapping: true)
    interfaceCopy.bind(scope, key: "ai_workbench.local_scope") { $0.stringValue = $1 }
    let clientsHeading = AIUsageLayout.stack([clientsTitle, NSView()], vertical: false)
    clientsHeading.heightAnchor.constraint(equalToConstant: PaxTheme.Table.header).isActive = true
    let clients = AIUsageLayout.stack([clientsHeading, bindingStrip()])
    clients.spacing = 0
    let notices = content.arrangedSubviews
    let alignHeading = { [weak self] in
      guard let self else { return }
      let lastVisible = notices.last { !$0.isHidden }
      for notice in notices {
        self.content.setCustomSpacing(
          notice === lastVisible ? 0 : PaxTheme.Spacing.roomy, after: notice)
      }
    }
    contentRefreshers.append(alignHeading)
    alignHeading()
    add(clients)
    content.setCustomSpacing(PaxTheme.Spacing.regular, after: clients)
    let profiles = AIUsageLayout.stack([header, recordList(), scope])
    profiles.spacing = PaxTheme.Spacing.tight
    add(profiles)
  }
  var profilePeriodUsageTitle: String {
    let context = interfaceCopy.context
    let period = store.period
    if period == .custom {
      return context.text(store.isSingleDay ? "ai_workbench.day_usage" : "ai_workbench.range_usage")
    }
    return context.text("ai_workbench.period_usage", ["period": period.label(context: context)])
  }

  func showProfileMenu(_ p: AIProfile) {
    let menu = profileMenu(p)
    if let window = view.window {
      let windowPoint = window.convertPoint(fromScreen: NSEvent.mouseLocation)
      let localPoint = view.convert(windowPoint, from: nil)
      menu.popUp(positioning: nil, at: localPoint, in: view)
    } else {
      menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }
  }
  func profileMenu(_ p: AIProfile) -> NSMenu {
    let menu = NSMenu()
    menu.appearance = NSAppearance(named: .aqua)
    menu.autoenablesItems = false
    func makeItem(_ key: String, symbol: String, action: Selector) -> NSMenuItem {
      let item = NSMenuItem(
        title: self.interfaceCopy.text(key), action: action, keyEquivalent: "")
      item.target = self
      item.representedObject = p.id
      item.image = PaxRouteIcon.image(symbol) ?? PaxIcon.image(symbol)
      item.preferVisibleImage()
      return item
    }
    menu.addItem(makeItem("ai_usage.edit", symbol: "pencil", action: #selector(editProfileMenu(_:))))
    menu.addItem(
      makeItem(
        "ai_workbench.profile_logs", symbol: "arrow.up.arrow.down",
        action: #selector(openProfileLogs(_:))))
    menu.addItem(
      makeItem(
        "ai_usage.reprice", symbol: "dollarsign.arrow.circlepath",
        action: #selector(repriceProfileMenu(_:))))
    let folder = makeItem(
      "ai_usage.open_profile_folder", symbol: "folder", action: #selector(openProfileFolder(_:)))
    folder.isEnabled = !store.preview
    menu.addItem(folder)
    menu.addItem(.separator())
    let remove = makeItem(
      "ai_usage.delete_profile", symbol: "trash", action: #selector(deleteProfileMenu(_:)))
    if store.isBound(p.id) {
      remove.isEnabled = false
      remove.toolTip = self.interfaceCopy.text("ai_usage.switch_bound_cli")
      remove.subtitle = self.interfaceCopy.text("ai_usage.switch_bound_cli")
    } else {
      remove.attributedTitle = NSAttributedString(
        string: remove.title,
        attributes: [
          .foregroundColor: PaxTheme.DashboardColor.redLabel, .font: NSFont.menuFont(ofSize: 0),
        ])
      remove.image =
        (PaxRouteIcon.image("trash") ?? PaxIcon.image("trash"))?.withSymbolConfiguration(
          .init(hierarchicalColor: PaxTheme.DashboardColor.redLabel))
    }
    menu.addItem(remove)
    return menu
  }
  @objc private func editProfileMenu(_ sender: NSMenuItem) { openEditor(sender, scrollTo: nil) }
  @objc private func openProfileLogs(_ sender: NSMenuItem) {
    guard let id = sender.representedObject as? String else { return }
    store.perform(.openLogs(model: nil, profile: id))
  }
  @objc private func repriceProfileMenu(_ sender: NSMenuItem) {
    openEditor(sender, scrollTo: .reprice)
  }
  private func openEditor(_ sender: NSMenuItem, scrollTo: AIProfileEditor.Section?) {
    guard let id = sender.representedObject as? String,
      let profile = store.profiles.first(where: { $0.id == id })
    else { return }
    presentWorkbenchModal(AIProfileEditor(store: store, profile: profile, scrollTo: scrollTo))
  }
  @objc private func openProfileFolder(_ sender: NSMenuItem) {
    guard let id = sender.representedObject as? String,
      store.profiles.contains(where: { $0.id == id })
    else { return }
    let folder = FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent(
        "Library/Application Support/Pax Connect/AIProfiles/profiles", isDirectory: true
      )
      .appendingPathComponent(id, isDirectory: true)
    NSWorkspace.shared.open(folder)
  }
  @objc private func deleteProfileMenu(_ sender: NSMenuItem) {
    guard let id = sender.representedObject as? String,
      let profile = store.profiles.first(where: { $0.id == id })
    else { return }
    guard !store.isBound(profile.id) else { return }
    confirmDelete(profile)
  }
  private func confirmDelete(_ p: AIProfile) {
    guard let window = view.window else { return }
    let context = interfaceCopy.context
    let alert = NSAlert()
    alert.messageText = self.interfaceCopy.text(
      "interface_detail.24cbabea63", ["arg0": String(describing: p.name)])
    alert.informativeText = self.interfaceCopy.text("ai_usage.preserve_profile_history")
    alert.addButton(withTitle: self.interfaceCopy.text("ai_usage.cancel"))
    alert.addButton(withTitle: self.interfaceCopy.text("ai_usage.delete"))
    alert.beginSheetModal(for: window) { [weak self] response in
      guard response == .alertSecondButtonReturn, let self else { return }
      self.store.perform(.remove(p.id))
      if let text = self.store.error {
        let error = NSAlert()
        error.messageText =
          self.store.isBound(p.id)
          ? context.text("profile_error.ai_profile_in_use")
          : self.store.configuration.error(context: context) ?? text
        error.addButton(withTitle: context.text("common.ok"))
        error.beginSheetModal(for: window)
      }
    }
  }
}
