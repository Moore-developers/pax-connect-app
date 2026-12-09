import AppKit
import PaxCore
import PaxUI

extension AIUsageViewController {
  /// Pure read-only detection for unmanaged local CLI configs (never writes disk during render).
  func detectedLocalConfig(for client: AIClient) -> LocalConfigDetection? {
    guard !store.preview, store.configuration.available, !store.configuration.loading else {
      return nil
    }
    guard let binding = store.bindings[client], binding.profileID.isEmpty else { return nil }
    guard binding.state == "unimported" || binding.state == "ready" || !binding.endpoint.isEmpty
    else { return nil }
    let normalized = Self.normalizeEndpoint(binding.endpoint)
    if !normalized.isEmpty,
      let matched = store.profiles.first(where: {
        $0.kind != "native" && Self.normalizeEndpoint($0.endpoint) == normalized
      })
    {
      return .matched(matched)
    }
    if !binding.endpoint.isEmpty && (binding.state == "unimported" || binding.state == "ready") {
      return .unimported(endpoint: binding.endpoint)
    }
    return nil
  }

  /// Heuristic cross-client protocol guard: flags obvious OpenAI/Codex URLs on Claude and vice versa.
  static func isLikelyProtocolMismatch(endpoint: String, for client: AIClient) -> Bool {
    guard !endpoint.isEmpty, let url = URL(string: endpoint) else { return false }
    let path = url.path.lowercased()
    let host = (url.host ?? "").lowercased()
    switch client {
    case .claude:
      let looksAnthropic = path.contains("anthropic") || path.contains("claude")
      let looksOpenAI =
        path.contains("/codex") || path.contains("/openai")
        || path.contains("/chat/completions") || path.contains("/responses")
        || host == "api.openai.com"
      return looksOpenAI && !looksAnthropic
    case .codex:
      let looksOpenAI = path.contains("codex") || path.contains("openai")
      let looksAnthropic =
        path.contains("/anthropic") || path.contains("/claude") || path.contains("/messages")
        || host == "api.anthropic.com"
      return looksAnthropic && !looksOpenAI
    default:
      return false
    }
  }

  func presentProfileDrawer(
    _ profile: AIProfile?, openReprice: Bool = false, newNativeCLI: AIClient? = nil
  ) {
    dismissProfileDrawer()
    let overlay = NSView()
    overlay.wantsLayer = true
    overlay.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.16).cgColor
    overlay.translatesAutoresizingMaskIntoConstraints = false

    let backdrop = NSView()
    backdrop.translatesAutoresizingMaskIntoConstraints = false
    let click = NSClickGestureRecognizer(target: self, action: #selector(handleDrawerBackdropClick))
    backdrop.addGestureRecognizer(click)

    let drawer = AIProfileDrawerController(
      store: store, profile: profile, openReprice: openReprice, newNativeCLI: newNativeCLI)
    drawer.interfaceCopy.apply(interfaceCopy.context)
    drawer.onClose = { [weak self] in
      self?.dismissProfileDrawer()
      for refresh in self?.contentRefreshers ?? [] { refresh() }
    }
    drawer.onShowMenu = { [weak self] p, anchor in
      self?.showDrawerProfileMenu(p, anchor: anchor)
    }
    drawer.onRequestDelete = { [weak self] p in
      self?.requestDeleteProfile(p)
    }
    drawer.onQuickApply = { [weak self] p, cli in
      self?.switchProfileDirectly(p, to: cli)
    }
    drawer.onMultiplierSaved = { [weak self] saved in
      guard let self else { return }
      self.showProfileToast(
        self.interfaceCopy.text("profile_editor.multiplier_saved"),
        actionTitle: self.interfaceCopy.text("profile_editor.reprice"),
        action: { [weak self] in self?.presentProfileDrawer(saved, openReprice: true) })
    }
    addChild(drawer)
    drawer.view.translatesAutoresizingMaskIntoConstraints = false
    drawer.view.wantsLayer = true
    drawer.view.layer?.cornerCurve = .continuous
    drawer.view.layer?.cornerRadius = PaxTheme.Radius.card
    drawer.view.layer?.maskedCorners = [.layerMinXMinYCorner, .layerMinXMaxYCorner]
    drawer.view.layer?.shadowColor = NSColor.black.cgColor
    drawer.view.layer?.shadowOpacity = 0.14
    drawer.view.layer?.shadowRadius = 24
    drawer.view.layer?.shadowOffset = CGSize(width: -6, height: 0)

    overlay.addSubview(backdrop)
    overlay.addSubview(drawer.view)
    view.addSubview(overlay)

    let trailing = drawer.view.trailingAnchor.constraint(
      equalTo: overlay.trailingAnchor, constant: PaxMotion.reducesMotion ? -8 : 36)
    NSLayoutConstraint.activate([
      overlay.topAnchor.constraint(equalTo: view.topAnchor),
      overlay.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      overlay.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      overlay.bottomAnchor.constraint(equalTo: view.bottomAnchor),

      backdrop.topAnchor.constraint(equalTo: overlay.topAnchor),
      backdrop.leadingAnchor.constraint(equalTo: overlay.leadingAnchor),
      backdrop.trailingAnchor.constraint(equalTo: drawer.view.leadingAnchor),
      backdrop.bottomAnchor.constraint(equalTo: overlay.bottomAnchor),

      drawer.view.topAnchor.constraint(equalTo: overlay.topAnchor, constant: 8),
      trailing,
      drawer.view.bottomAnchor.constraint(equalTo: overlay.bottomAnchor, constant: -8),
      drawer.view.widthAnchor.constraint(equalToConstant: 480),
    ])

    if !PaxMotion.reducesMotion {
      overlay.alphaValue = 0
      view.layoutSubtreeIfNeeded()
      NSAnimationContext.runAnimationGroup { ctx in
        ctx.duration = 0.2
        ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
        ctx.allowsImplicitAnimation = true
        overlay.animator().alphaValue = 1
        trailing.animator().constant = -8
        view.layoutSubtreeIfNeeded()
      }
    }

    profileDrawerOverlay = overlay
    profileDrawerController = drawer
    view.window?.makeFirstResponder(drawer.view)
  }

  func dismissProfileDrawer() {
    profileDrawerController?.removeFromParent()
    profileDrawerController = nil
    profileDrawerOverlay?.removeFromSuperview()
    profileDrawerOverlay = nil
  }

  @objc private func handleDrawerBackdropClick() { profileDrawerController?.requestClose() }

  /// 1-click profile switching with in-flight guard, validation probe, protocol guard, and dirty-state safety.
  func switchProfileDirectly(
    _ profile: AIProfile, to client: AIClient, skipProtocolWarning: Bool = false,
    skipValidation: Bool = false
  ) {
    guard switchingProfileID == nil else { return }
    guard store.preview || store.configuration.available else { return }
    if profile.kind != "native" && !profile.hasKey {
      presentProfileDrawer(profile)
      showProfileToast(
        interfaceCopy.text("profile_wb.toast_missing_key", ["name": profile.name]))
      return
    }
    if !skipProtocolWarning && profile.kind != "native"
      && Self.isLikelyProtocolMismatch(endpoint: profile.endpoint, for: client),
      let window = view.window
    {
      let alert = NSAlert()
      alert.alertStyle = .warning
      alert.messageText = interfaceCopy.text(
        "profile_wb.protocol_mismatch_title", ["client": client.rawValue])
      alert.informativeText = interfaceCopy.text(
        "profile_wb.protocol_mismatch_body",
        ["name": profile.name, "url": profile.endpoint, "client": client.rawValue])
      alert.addButton(withTitle: interfaceCopy.text("ai_usage.cancel"))
      alert.addButton(withTitle: interfaceCopy.text("profile_wb.apply_anyway"))
      alert.beginSheetModal(for: window) { [weak self] resp in
        if resp == .alertSecondButtonReturn {
          self?.switchProfileDirectly(profile, to: client, skipProtocolWarning: true)
        }
      }
      return
    }
    let binding = store.bindings[client]
    if binding?.state == "changed" || binding?.state == "recovery_required"
      || binding?.requiresModel == true
    {
      presentWorkbenchModal(
        AIBindingController(store: store, client: client, targetProfile: profile.id))
      return
    }
    let previous = binding.flatMap { b in store.profiles.first { $0.id == b.profileID } }
    if store.preview {
      store.configuration.previewBind(client, profile: profile)
      for refresh in contentRefreshers { refresh() }
      showProfileToast(
        interfaceCopy.text(
          "profile_wb.toast_switched", ["client": client.rawValue, "name": profile.name]),
        actionTitle: previous != nil ? interfaceCopy.text("profile_wb.toast_undo") : nil,
        action: previous.map { prev in
          { [weak self] in
            self?.switchProfileDirectly(prev, to: client, skipProtocolWarning: true)
          }
        })
      return
    }
    switchingProfileID = profile.id
    for refresh in contentRefreshers { refresh() }
    Task { @MainActor [weak self] in
      guard let self else { return }
      defer {
        self.switchingProfileID = nil
        for refresh in self.contentRefreshers { refresh() }
      }
      // Refresh first so inspectionID and binding state are never stale (>60s TTL or disk edits).
      await self.store.configuration.refresh()
      if !skipValidation,
        let check = await self.store.configuration.validate(client, profileID: profile.id),
        check.state == "invalid" || check.state == "expired" || check.state == "warning",
        let window = self.view.window
      {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = self.interfaceCopy.text("profile_wb.validate_failed_title")
        let detail = check.detail.isEmpty ? check.reason : check.detail
        alert.informativeText = self.interfaceCopy.text(
          "profile_wb.validate_failed_body",
          ["name": profile.name, "detail": detail, "client": client.rawValue])
        alert.addButton(withTitle: self.interfaceCopy.text("profile_wb.validate_edit"))
        alert.addButton(withTitle: self.interfaceCopy.text("ai_usage.cancel"))
        alert.addButton(withTitle: self.interfaceCopy.text("profile_wb.validate_force_switch"))
        alert.beginSheetModal(for: window) { [weak self] resp in
          guard let self else { return }
          if resp == .alertFirstButtonReturn {
            self.presentProfileDrawer(profile)
          } else if resp == .alertThirdButtonReturn {
            self.switchProfileDirectly(
              profile, to: client, skipProtocolWarning: true, skipValidation: true)
          }
        }
        return
      }
      let fresh = self.store.bindings[client]
      if fresh?.state == "changed" || fresh?.state == "recovery_required"
        || fresh?.requiresModel == true
      {
        self.presentWorkbenchModal(
          AIBindingController(store: self.store, client: client, targetProfile: profile.id))
        return
      }
      let latestProfile = self.store.profiles.first { $0.id == profile.id } ?? profile
      let needsInit = fresh?.state == "missing" && latestProfile.kind != "native"
      guard
        let plan = await self.store.configuration.plan(
          client, profile: latestProfile, initialize: needsInit)
      else {
        let msg =
          self.store.configuration.error(context: self.interfaceCopy.context)
          ?? self.interfaceCopy.text("profile_wb.toast_plan_failed")
        self.showProfileToast(msg)
        return
      }
      let ok = await self.store.configuration.apply(plan)
      if ok {
        self.showProfileToast(
          self.interfaceCopy.text(
            "profile_wb.toast_switched", ["client": client.rawValue, "name": profile.name]),
          actionTitle: previous != nil ? self.interfaceCopy.text("profile_wb.toast_undo") : nil,
          action: previous.map { prev in
            { [weak self] in
              self?.switchProfileDirectly(prev, to: client, skipProtocolWarning: true)
            }
          })
      } else {
        let msg =
          self.store.configuration.error(context: self.interfaceCopy.context)
          ?? self.interfaceCopy.text("profile_wb.toast_switch_failed")
        self.showProfileToast(msg)
      }
    }
  }

  /// Switches a CLI back to its native local state (removes third-party API overrides).
  func restoreNativeProfile(for client: AIClient) {
    guard switchingProfileID == nil else { return }
    guard store.preview || store.configuration.available else { return }
    let previous = store.bindings[client].flatMap { b in
      store.profiles.first { $0.id == b.profileID }
    }
    if store.preview {
      store.configuration.previewUnbind(client)
      for refresh in contentRefreshers { refresh() }
      showProfileToast(
        interfaceCopy.text("profile_wb.toast_restored", ["client": client.rawValue]),
        actionTitle: previous != nil ? interfaceCopy.text("profile_wb.toast_undo") : nil,
        action: previous.map { prev in
          { [weak self] in
            self?.switchProfileDirectly(prev, to: client, skipProtocolWarning: true)
          }
        })
      return
    }
    switchingProfileID = "__native__"
    for refresh in contentRefreshers { refresh() }
    Task { @MainActor [weak self] in
      guard let self else { return }
      defer {
        self.switchingProfileID = nil
        for refresh in self.contentRefreshers { refresh() }
      }
      await self.store.configuration.refresh()
      guard let plan = await self.store.configuration.plan(client, profile: nil, restore: true)
      else {
        let msg =
          self.store.configuration.error(context: self.interfaceCopy.context)
          ?? self.interfaceCopy.text("profile_wb.toast_restore_failed")
        self.showProfileToast(msg)
        return
      }
      let ok = await self.store.configuration.apply(plan)
      if ok {
        self.showProfileToast(
          self.interfaceCopy.text("profile_wb.toast_restored", ["client": client.rawValue]),
          actionTitle: previous != nil ? self.interfaceCopy.text("profile_wb.toast_undo") : nil,
          action: previous.map { prev in
            { [weak self] in
              self?.switchProfileDirectly(prev, to: client, skipProtocolWarning: true)
            }
          })
      } else {
        let msg =
          self.store.configuration.error(context: self.interfaceCopy.context)
          ?? self.interfaceCopy.text("profile_wb.toast_restore_failed")
        self.showProfileToast(msg)
      }
    }
  }

  private static func normalizeEndpoint(_ raw: String) -> String {
    var s = raw.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")).lowercased()
    if s.hasSuffix("/v1") {
      s = String(s.dropLast(3)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }
    return s
  }

  func showProfileToast(
    _ message: String, actionTitle: String? = nil, action: (() -> Void)? = nil
  ) {
    profileToastTask?.cancel()
    profileToastView?.removeFromSuperview()
    let text = PaxText.label(message, font: PaxTheme.Typography.caption(), wrapping: false)
    var items: [NSView] = [text]
    if let actionTitle, let action {
      let btn = actions.button(actionTitle) { [weak self] in
        self?.profileToastView?.removeFromSuperview()
        self?.profileToastView = nil
        action()
      }
      btn.compactStyle = .text
      items.append(btn)
    }
    let bar = PaxFloatingActionBar(
      views: items, spacing: PaxTheme.Spacing.tight,
      insets: NSEdgeInsets(top: 8, left: 14, bottom: 8, right: 14))
    bar.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(bar)
    NSLayoutConstraint.activate([
      bar.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      bar.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -20),
    ])
    profileToastView = bar
    profileToastTask = Task { @MainActor [weak self, weak bar] in
      try? await Task.sleep(for: .seconds(3.5))
      guard !Task.isCancelled, let self, self.profileToastView === bar else { return }
      bar?.removeFromSuperview()
      self.profileToastView = nil
    }
  }
}
