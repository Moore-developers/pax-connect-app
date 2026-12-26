import AppKit
import PaxCore
import PaxUI

/// Saved network intent is distinct from the running instance's frozen policy.
@MainActor
final class NetworkPrivacySettingsController: NSViewController, InterfaceLanguageConsumer {
  let interfaceCopy = InterfaceCopyBindings()
  private var statusMessage: (String, [String: String])? = ("settings.loading", [:])
  private let routes: RoutesStore
  private let mode = PaxRoutePicker(style: .toolbar)
  private lazy var webRTC = PaxToggle(
    label: "WebRTC 公网出口限制", showsLabel: false, target: self, action: #selector(changed))
  private lazy var bypassGuard = PaxToggle(
    label: "物理网卡防绕过", showsLabel: false, target: self, action: #selector(changed))
  private var group: PaxPreferenceGroup?
  private var saved: NetworkPrivacy?
  private var task: Task<Void, Never>?
  private lazy var retry = PaxRouteButton(
    "", style: .quiet, target: self, action: #selector(read))

  init(routes: RoutesStore) {
    self.routes = routes
    super.init(nibName: nil, bundle: nil)
  }
  required init?(coder: NSCoder) { fatalError("代码构建") }

  override func loadView() {
    interfaceCopy.picker(mode, keys: ["settings.privacy.balanced", "settings.privacy.strict"])
    mode.widthAnchor.constraint(equalToConstant: PaxTheme.Settings.pickerWidth).isActive = true
    mode.setAccessibilityIdentifier("privacy-dns-mode")
    interfaceCopy.bind(mode, key: "settings.privacy.dns") { $0.setAccessibilityLabel($1) }
    interfaceCopy.bind(webRTC, key: "settings.privacy.webrtc") { $0.apply(label: $1) }
    interfaceCopy.bind(bypassGuard, key: "settings.privacy.bypass_guard") { $0.apply(label: $1) }
    interfaceCopy.button(retry, key: "settings.reload")
    interfaceCopy.onChange = { [weak self] in self?.renderStatus() }
    webRTC.setAccessibilityIdentifier("privacy-webrtc")
    bypassGuard.setAccessibilityIdentifier("privacy-bypass-guard")
    retry.setAccessibilityIdentifier("privacy-retry")
    mode.target = self
    mode.action = #selector(changed)
    let group = PaxPreferenceGroup(
      title: "", symbol: "lock.shield",
      rows: [
        interfaceCopy.preference(
          title: "settings.privacy.dns", detail: "settings.privacy.dns_detail", control: mode),
        interfaceCopy.preference(
          title: "settings.privacy.webrtc", detail: "settings.privacy.webrtc_detail",
          control: webRTC),
        interfaceCopy.preference(
          title: "settings.privacy.bypass_guard", detail: "settings.privacy.bypass_guard_detail",
          control: bypassGuard),
      ], style: .compact, headingAccessory: retry)
    self.group = group
    view = interfaceCopy.group(group, key: "settings.privacy.title")
    read()
  }

  private func showStatus(_ key: String, parameters: [String: String] = [:]) {
    statusMessage = key.isEmpty ? nil : (key, parameters)
    renderStatus()
  }
  private func renderStatus() {
    let note = interfaceCopy.text("settings.privacy.note")
    let current = statusMessage.map { interfaceCopy.text($0.0, $0.1) }
    group?.apply(summary: [current, note].compactMap { $0 }.joined(separator: " · "))
  }

  @objc private func read() {
    guard task == nil else { return }
    saved = nil
    mode.isEnabled = false
    webRTC.isEnabled = false
    bypassGuard.isEnabled = false
    retry.isHidden = true
    showStatus("settings.loading")
    task = Task { [weak self] in
      guard let self else { return }
      defer { task = nil }
      do {
        guard case .networkPrivacy(let value) = try await routes.measurement(.networkPrivacy) else {
          return
        }
        saved = value
        render(value)
        mode.isEnabled = true
        webRTC.isEnabled = true
        bypassGuard.isEnabled = true
        showStatus("")
      } catch {
        showStatus(
          "settings.read_failed",
          parameters: [
            "detail": ProductErrorPresentation.display(error, context: interfaceCopy.context)
          ])
        retry.isHidden = false
      }
    }
  }

  private func render(_ value: NetworkPrivacy) {
    mode.selectItem(at: value.dnsMode == "strict" ? 1 : 0)
    webRTC.isChecked = value.webRTC
    bypassGuard.isChecked = value.bypassGuard
  }

  @objc private func changed() {
    guard task == nil, var draft = saved else { return }
    draft.dnsMode = mode.indexOfSelectedItem == 1 ? "strict" : "balanced"
    draft.webRTC = webRTC.isChecked
    draft.bypassGuard = bypassGuard.isChecked
    guard draft != saved else { return }
    retry.isHidden = true
    mode.isEnabled = false
    webRTC.isEnabled = false
    bypassGuard.isEnabled = false
    showStatus("settings.saving")
    task = Task { [weak self] in
      guard let self else { return }
      defer {
        task = nil
        mode.isEnabled = saved != nil
        webRTC.isEnabled = saved != nil
        bypassGuard.isEnabled = saved != nil
      }
      do {
        guard
          case .networkPrivacy(let value) = try await routes.measurement(.saveNetworkPrivacy(draft))
        else { return }
        saved = value
        render(value)
        showStatus("settings.privacy.saved")
      } catch {
        let detail = ProductErrorPresentation.display(error, context: interfaceCopy.context)
        let conflict = (error as? ProductError)?.code == "network_privacy_conflict"
        var refreshed = false
        // A transport or durability failure can follow a committed save. Read the
        // authoritative value before restoring controls; never claim an edit persisted.
        do {
          if case .networkPrivacy(let current) = try await routes.measurement(.networkPrivacy) {
            saved = current
            render(current)
            refreshed = true
          }
        } catch {
          saved = nil
          retry.isHidden = false
        }
        if conflict && refreshed {
          showStatus("settings.privacy.refreshed")
        } else {
          showStatus("settings.privacy.auto_save_failed", parameters: ["detail": detail])
        }
      }
    }
  }
}
