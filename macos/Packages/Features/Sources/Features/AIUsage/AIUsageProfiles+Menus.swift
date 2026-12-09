import AppKit
import PaxCore
import PaxUI

extension AIUsageViewController {
  /// Focused client menu containing only Profile inspection & recovery actions.
  func clientContextMenu(_ client: AIClient) -> NSMenu {
    let menu = NSMenu()
    menu.autoenablesItems = false
    let recheck = NSMenuItem(
      title: interfaceCopy.text("action.profile.recheck"),
      action: #selector(recheckClientConfigMenu(_:)), keyEquivalent: "")
    recheck.target = self
    recheck.representedObject = client.code
    recheck.image = PaxIcon.image("arrow.clockwise", size: 13)
    recheck.isEnabled = store.preview || store.configuration.available
    menu.addItem(recheck)

    let hasBinding = !(store.bindings[client]?.profileID ?? "").isEmpty
    let restore = NSMenuItem(
      title: interfaceCopy.text("profile_wb.restore_baseline"),
      action: #selector(restoreClientBaselineMenu(_:)), keyEquivalent: "")
    restore.target = self
    restore.representedObject = client.code
    restore.image = PaxIcon.image("arrow.uturn.backward", size: 13)
    restore.isEnabled = hasBinding && (store.preview || store.configuration.available)
    menu.addItem(restore)

    menu.addItem(.separator())
    let clear = NSMenuItem(
      title: interfaceCopy.text("profile_wb.clear_local_menu"),
      action: #selector(clearLocalConfigMenu(_:)), keyEquivalent: "")
    clear.target = self
    clear.representedObject = client.code
    clear.isEnabled = store.preview || store.configuration.available
    clear.attributedTitle = NSAttributedString(
      string: clear.title,
      attributes: [
        .foregroundColor: PaxTheme.DashboardColor.redLabel, .font: NSFont.menuFont(ofSize: 0),
      ])
    clear.image = PaxIcon.image("trash", size: 13)?.withSymbolConfiguration(
      .init(hierarchicalColor: PaxTheme.DashboardColor.redLabel))
    menu.addItem(clear)
    return menu
  }

  @objc func recheckClientConfigMenu(_ sender: NSMenuItem) {
    refreshConfiguration()
  }

  @objc func restoreClientBaselineMenu(_ sender: NSMenuItem) {
    guard let code = sender.representedObject as? String,
      let client = AIClient.allCases.first(where: { $0.code == code })
    else { return }
    restoreNativeProfile(for: client)
  }

  @objc func clearLocalConfigMenu(_ sender: NSMenuItem) {
    guard let code = sender.representedObject as? String,
      let client = AIClient.allCases.first(where: { $0.code == code })
    else { return }
    confirmAndClearLocalConfig(for: client)
  }

  func popMenu(_ menu: NSMenu?, anchoredTo anchor: NSView?) {
    guard let menu else { return }
    if let anchor {
      let origin = NSPoint(x: 0, y: anchor.bounds.height + 4)
      menu.popUp(positioning: nil, at: origin, in: anchor)
    } else if let window = view.window {
      let windowPoint = window.convertPoint(fromScreen: NSEvent.mouseLocation)
      let localPoint = view.convert(windowPoint, from: nil)
      menu.popUp(positioning: nil, at: localPoint, in: view)
    } else {
      menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }
  }

  func showDrawerProfileMenu(_ p: AIProfile, anchor: NSView? = nil) {
    popMenu(profileMenu(p, inDrawer: true), anchoredTo: anchor)
  }

  func showProfileMenu(_ p: AIProfile, anchor: NSView? = nil) {
    popMenu(profileMenu(p), anchoredTo: anchor)
  }

  /// Focused profile menu: edit, reprice (for API), and safe delete (no internal folder exposure).
  func profileMenu(_ p: AIProfile, inDrawer: Bool = false) -> NSMenu {
    let menu = NSMenu()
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
    if !inDrawer {
      menu.addItem(
        makeItem("ai_usage.edit", symbol: "pencil", action: #selector(editProfileMenu(_:))))
      if p.kind != "native" {
        menu.addItem(
          makeItem(
            "ai_usage.reprice", symbol: "dollarsign.arrow.circlepath",
            action: #selector(repriceProfileMenu(_:))))
      }
      menu.addItem(.separator())
    }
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

  @objc private func editProfileMenu(_ sender: NSMenuItem) {
    openProfileDrawer(sender, openReprice: false)
  }

  @objc private func repriceProfileMenu(_ sender: NSMenuItem) {
    openProfileDrawer(sender, openReprice: true)
  }

  private func openProfileDrawer(_ sender: NSMenuItem, openReprice: Bool) {
    guard let id = sender.representedObject as? String,
      let profile = store.profiles.first(where: { $0.id == id })
    else { return }
    presentProfileDrawer(profile, openReprice: openReprice)
  }

  @objc private func deleteProfileMenu(_ sender: NSMenuItem) {
    guard let id = sender.representedObject as? String,
      let profile = store.profiles.first(where: { $0.id == id })
    else { return }
    requestDeleteProfile(profile)
  }

  func requestDeleteProfile(_ p: AIProfile) {
    guard let window = view.window else { return }
    if store.isBound(p.id) {
      let alert = NSAlert()
      alert.alertStyle = .informational
      alert.messageText = interfaceCopy.text("profile_wb.delete_in_use_title")
      alert.informativeText = interfaceCopy.text("ai_usage.switch_bound_cli")
      alert.addButton(withTitle: interfaceCopy.text("common.ok"))
      alert.beginSheetModal(for: window)
      return
    }
    confirmDelete(p)
  }

  private func confirmDelete(_ p: AIProfile) {
    guard let window = view.window else { return }
    let context = interfaceCopy.context
    let alert = NSAlert()
    alert.alertStyle = .critical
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
      } else if self.profileDrawerController?.profile?.id == p.id {
        self.dismissProfileDrawer()
      }
    }
  }

  /// Confirms and performs a Clean Reset of local CLI credentials & API overrides,
  /// with optional full-directory wipe (~/.claude or ~/.codex) and pre-delete backup.
  func confirmAndClearLocalConfig(for client: AIClient) {
    guard switchingProfileID == nil else { return }
    guard store.preview || store.configuration.available else { return }
    guard let window = view.window else { return }
    let alert = NSAlert()
    alert.alertStyle = .critical
    alert.messageText = interfaceCopy.text(
      "profile_wb.clear_local_title", ["client": client.rawValue])
    let detailKey =
      client == .claude ? "profile_wb.clear_local_body_claude" : "profile_wb.clear_local_body_codex"
    alert.informativeText = interfaceCopy.text(detailKey)

    let dirLabel = client == .claude ? "~/.claude" : "~/.codex"
    let wipeCheck = NSButton(
      checkboxWithTitle: interfaceCopy.text("profile_wb.wipe_dir_checkbox", ["dir": dirLabel]),
      target: nil, action: nil)
    wipeCheck.state = .off
    let backupCheck = NSButton(
      checkboxWithTitle: interfaceCopy.text("profile_wb.wipe_backup_checkbox"),
      target: nil, action: nil)
    backupCheck.state = .on
    backupCheck.isEnabled = false
    let backupNoteKey =
      client == .claude
      ? "profile_wb.wipe_backup_note_claude" : "profile_wb.wipe_backup_note_codex"
    let backupNote = PaxText.label(
      interfaceCopy.text(backupNoteKey),
      font: PaxTheme.Typography.caption(), secondary: true, wrapping: true)
    backupNote.preferredMaxLayoutWidth = 264
    backupNote.alphaValue = 0.65

    let toggleTarget = WipeCheckboxTarget(
      wipe: wipeCheck, backup: backupCheck, note: backupNote)
    wipeCheck.target = toggleTarget
    wipeCheck.action = #selector(WipeCheckboxTarget.changed)
    objc_setAssociatedObject(
      alert, &WipeCheckboxTarget.assocKey, toggleTarget, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)

    let acc = NSStackView(views: [wipeCheck, backupCheck, backupNote])
    acc.orientation = .vertical
    acc.alignment = .leading
    acc.spacing = 6
    acc.setCustomSpacing(4, after: backupCheck)
    acc.frame = NSRect(x: 0, y: 0, width: 276, height: 86)
    alert.accessoryView = acc

    alert.addButton(withTitle: interfaceCopy.text("ai_usage.cancel"))
    alert.addButton(withTitle: interfaceCopy.text("profile_wb.clear_local_confirm"))
    alert.beginSheetModal(for: window) { [weak self] resp in
      guard resp == .alertSecondButtonReturn, let self else { return }
      let wipe = wipeCheck.state == .on
      let backup = wipe && backupCheck.state == .on
      self.performClearLocalConfig(for: client, wipeDirectory: wipe, backupDirectory: backup)
    }
  }

  private func performClearLocalConfig(
    for client: AIClient, wipeDirectory: Bool, backupDirectory: Bool
  ) {
    if store.preview {
      store.configuration.previewUnbind(client)
      for refresh in contentRefreshers { refresh() }
      showProfileToast(
        interfaceCopy.text("profile_wb.toast_cleared", ["client": client.rawValue]))
      return
    }
    switchingProfileID = "__clear__"
    for refresh in contentRefreshers { refresh() }
    Task { @MainActor [weak self] in
      guard let self else { return }
      defer {
        self.switchingProfileID = nil
        for refresh in self.contentRefreshers { refresh() }
      }
      await self.store.configuration.refresh()
      guard
        let plan = await self.store.configuration.plan(
          client, profile: nil, restore: false, clearLocal: true,
          wipeDirectory: wipeDirectory, backupDirectory: backupDirectory)
      else {
        let msg =
          self.store.configuration.error(context: self.interfaceCopy.context)
          ?? self.interfaceCopy.text("profile_wb.toast_clear_failed")
        self.showProfileToast(msg)
        return
      }
      let ok = await self.store.configuration.apply(plan)
      if ok {
        if !plan.backupPath.isEmpty {
          let backupURL = URL(fileURLWithPath: plan.backupPath)
          self.showProfileToast(
            self.interfaceCopy.text(
              "profile_wb.toast_cleared_with_backup", ["client": client.rawValue]),
            actionTitle: self.interfaceCopy.text("profile_wb.reveal_backup"),
            action: { NSWorkspace.shared.activateFileViewerSelecting([backupURL]) })
        } else {
          self.showProfileToast(
            self.interfaceCopy.text("profile_wb.toast_cleared", ["client": client.rawValue]))
        }
      } else {
        let msg =
          self.store.configuration.error(context: self.interfaceCopy.context)
          ?? self.interfaceCopy.text("profile_wb.toast_clear_failed")
        self.showProfileToast(msg)
      }
    }
  }
}

@MainActor
private final class WipeCheckboxTarget: NSObject {
  nonisolated(unsafe) static var assocKey: UInt8 = 0
  private weak var wipe: NSButton?
  private weak var backup: NSButton?
  private weak var note: NSTextField?

  init(wipe: NSButton, backup: NSButton, note: NSTextField) {
    self.wipe = wipe
    self.backup = backup
    self.note = note
  }

  @objc func changed() {
    let on = wipe?.state == .on
    backup?.isEnabled = on
    note?.alphaValue = on ? 1.0 : 0.65
    if on { backup?.state = .on }
  }
}
