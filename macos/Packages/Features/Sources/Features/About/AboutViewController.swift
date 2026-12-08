import AppKit
import Observation
import PaxCore
import PaxUI

/// 复用系统设置的分组卡片，版本与许可说明始终可见。
@MainActor
final class AboutViewController: NSViewController, InterfaceLanguageConsumer {
  let interfaceCopy = InterfaceCopyBindings()
  private let version = PaxText.label("", font: PaxTheme.Typography.time, secondary: true)
  private let store: AboutStore
  private let content = NSStackView()
  private let scroll = NSScrollView()
  private let daemon = PaxText.label("", font: PaxTheme.Typography.time)
  private var updateRow: PaxPreferenceRow?
  private var updateActionButton: PaxRouteButton?
  private var updateNotesButton: PaxRouteButton?
  private var updateControlsWidth: NSLayoutConstraint?
  private var autoCheckSwitch: NSSwitch?
  init(store: AboutStore) {
    self.store = store
    super.init(nibName: nil, bundle: nil)
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }
  override func loadView() {
    view = WorkbenchSurface()
    view.setAccessibilityIdentifier("about-page")
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    let document = WorkbenchDocument()
    document.translatesAutoresizingMaskIntoConstraints = false
    scroll.documentView = document
    content.orientation = .vertical
    content.alignment = .leading
    content.spacing = PaxTheme.Spacing.roomy
    content.translatesAutoresizingMaskIntoConstraints = false
    document.addSubview(content)
    scroll.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(scroll)
    NSLayoutConstraint.activate([
      scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
      content.centerXAnchor.constraint(equalTo: document.centerXAnchor),
      content.widthAnchor.constraint(lessThanOrEqualToConstant: PaxTheme.About.contentWidth),
      content.leadingAnchor.constraint(
        greaterThanOrEqualTo: document.leadingAnchor, constant: PaxTheme.Spacing.page),
      content.topAnchor.constraint(equalTo: document.topAnchor, constant: PaxTheme.About.topInset),
      content.bottomAnchor.constraint(
        equalTo: document.bottomAnchor, constant: -PaxTheme.Spacing.roomy),
    ])
    let width = content.widthAnchor.constraint(equalToConstant: PaxTheme.About.contentWidth)
    width.priority = .defaultHigh
    width.isActive = true
    let icon = NSImageView(image: NSApp.applicationIconImage)
    icon.imageScaling = .scaleProportionallyUpOrDown
    icon.widthAnchor.constraint(equalToConstant: PaxTheme.About.iconSize).isActive = true
    icon.heightAnchor.constraint(equalTo: icon.widthAnchor).isActive = true
    interfaceCopy.onChange = { [weak self] in self?.renderIdentity() }
    let identity = NSStackView(views: [
      PaxText.label("Pax Connect", font: PaxTheme.Typography.title()),
      version,
    ])
    identity.orientation = .vertical
    identity.alignment = .leading
    identity.spacing = PaxTheme.Spacing.xs
    let intro = NSStackView(views: [icon, identity, NSView()])
    intro.spacing = PaxTheme.Spacing.regular
    add(intro)
    if let update = store.update {
      add(makeUpdateGroup(update))
    }
    add(
      interfaceCopy.group(
        PaxPreferenceGroup(
          title: "", symbol: "info.circle",
          rows: [
            row("about.bundled_kernel", detail: "about.kernel", value: label(store.kernel)),
            row(
              "about.bundled_daemon", detail: "about.bundled_daemon_detail",
              value: label(store.bundledDaemon)),
            row("about.running_daemon", detail: "about.running_daemon_detail", value: daemon),
            row("about.system", detail: "about.system_detail", value: label(store.system)),
            row(
              "about.architecture", detail: "about.architecture_detail",
              value: label(store.architecture)),
          ], style: .compact), key: "about.versions"))
    add(
      interfaceCopy.group(
        PaxPreferenceGroup(
          title: "", symbol: "doc.text",
          rows: [geolocationCredit()]
            + AboutStore.licenses.map { entry in
              licenseRow(
                entry.name, detail: entry.detail,
                value: entry.license.hasPrefix("about.")
                  ? interfaceCopy.label(entry.license, font: PaxTheme.Typography.time)
                  : label(entry.license))
            }, style: .compact), key: "about.licenses"))
    observe()
  }
  private func add(_ item: NSView) {
    content.addArrangedSubview(item)
    item.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
  }
  private func label(_ value: String) -> NSTextField {
    value.isEmpty
      ? interfaceCopy.label("about.version_unavailable", font: PaxTheme.Typography.time)
      : PaxText.label(value, font: PaxTheme.Typography.time)
  }
  private func row(_ title: String, detail: String, value: NSTextField) -> NSView {
    interfaceCopy.preference(title: title, detail: detail, control: value)
  }
  private func licenseRow(_ title: String, detail: String, value: NSView) -> NSView {
    let row = PaxPreferenceRow(title: title, detail: "", control: value, style: .compact)
    return interfaceCopy.bind(row, key: detail) { row, detail in
      row.apply(title: title, detail: detail)
    }
  }
  private func geolocationCredit() -> NSView {
    let link = PaxRouteButton(
      "IP2Location.io", symbol: "arrow.up.right", style: .quiet, target: self,
      action: #selector(openGeolocationProvider))
    link.imagePosition = .imageOnly
    link.setAccessibilityIdentifier("about-ip2location-link")
    return licenseRow(
      "IP2Location.io", detail: "diagnostic.source.ip2location_attribution", value: link)
  }
  @objc private func openGeolocationProvider() {
    if let url = URL(string: "https://www.ip2location.io") { NSWorkspace.shared.open(url) }
  }
  private func makeUpdateGroup(_ update: AppUpdateStore) -> NSView {
    let notes = PaxRouteButton(
      interfaceCopy.text("about.update.notes_action"), style: .quiet, target: self,
      action: #selector(openUpdateNotes))
    notes.setAccessibilityIdentifier("about-update-notes")
    notes.isHidden = true
    updateNotesButton = notes
    let action = PaxRouteButton(
      interfaceCopy.text("about.update.check_action"), target: self,
      action: #selector(performUpdateAction))
    action.setAccessibilityIdentifier("about-update-action")
    updateActionButton = action
    let controls = NSStackView(views: [notes, action])
    controls.orientation = .horizontal
    controls.alignment = .centerY
    controls.spacing = PaxTheme.Spacing.tight
    let width = controls.widthAnchor.constraint(equalToConstant: 0)
    width.isActive = true
    updateControlsWidth = width
    let statusRow = PaxPreferenceRow(
      title: interfaceCopy.text("about.update.status_title"), detail: "", control: controls,
      style: .compact)
    updateRow = statusRow
    let toggle = NSSwitch()
    toggle.state = update.autoCheckEnabled ? .on : .off
    toggle.target = self
    toggle.action = #selector(toggleAutoCheck(_:))
    toggle.setAccessibilityIdentifier("about-update-auto-check")
    autoCheckSwitch = toggle
    let autoRow = interfaceCopy.preference(
      title: "about.update.auto_check", detail: "about.update.auto_check_detail", control: toggle)
    return interfaceCopy.group(
      PaxPreferenceGroup(
        title: "", symbol: "arrow.down.circle", rows: [statusRow, autoRow], style: .compact),
      key: "about.update.group")
  }
  @objc private func performUpdateAction() {
    guard let update = store.update else { return }
    switch update.state {
    case .available: update.downloadAvailableUpdate()
    case .readyToInstall: update.installReadyUpdate()
    default: update.checkNow()
    }
  }
  @objc private func openUpdateNotes() {
    store.update?.openCurrentReleaseNotes()
  }
  @objc private func toggleAutoCheck(_ sender: NSSwitch) {
    store.update?.autoCheckEnabled = sender.state == .on
  }
  private func renderUpdate() {
    guard let update = store.update, let updateRow, let action = updateActionButton else { return }
    autoCheckSwitch?.state = update.autoCheckEnabled ? .on : .off
    let title = interfaceCopy.text("about.update.status_title")
    var detail = interfaceCopy.text("about.update.idle")
    var buttonKey = "about.update.check_action"
    var enabled = true
    var showNotes = false
    switch update.state {
    case .idle:
      break
    case .checking:
      detail = interfaceCopy.text("about.update.checking")
      enabled = false
    case .upToDate:
      detail = interfaceCopy.text("about.update.up_to_date")
    case .available(let feed):
      detail =
        feed.singboxVersion.isEmpty
        ? interfaceCopy.text(
          "about.update.available", ["version": feed.version, "build": feed.build])
        : interfaceCopy.text(
          "about.update.available_kernel",
          ["version": feed.version, "build": feed.build, "kernel": feed.singboxVersion])
      buttonKey = "about.update.download_action"
      showNotes = !feed.releaseNotesURL.isEmpty
    case .downloading(let feed, let progress):
      let pct = String(Int((progress * 100).rounded()))
      detail = interfaceCopy.text(
        "about.update.downloading", ["version": feed.version, "percent": pct])
      buttonKey = "about.update.download_action"
      enabled = false
    case .verifying:
      detail = interfaceCopy.text("about.update.verifying")
      buttonKey = "about.update.download_action"
      enabled = false
    case .readyToInstall(let feed, _, _):
      detail = interfaceCopy.text("about.update.ready", ["version": feed.version])
      buttonKey = "about.update.install_action"
      showNotes = !feed.releaseNotesURL.isEmpty
    case .installing:
      detail = interfaceCopy.text("about.update.installing")
      buttonKey = "about.update.install_action"
      enabled = false
    case .failed(let key):
      detail = interfaceCopy.text(key)
    }
    updateRow.apply(title: title, detail: detail)
    action.title = interfaceCopy.text(buttonKey)
    action.isEnabled = enabled
    updateNotesButton?.title = interfaceCopy.text("about.update.notes_action")
    updateNotesButton?.isHidden = !showNotes
    let notesWidth =
      showNotes
      ? (updateNotesButton?.intrinsicContentSize.width ?? 0) + PaxTheme.Spacing.tight : 0
    updateControlsWidth?.constant = notesWidth + action.intrinsicContentSize.width
  }
  private func renderIdentity() {
    version.stringValue = interfaceCopy.text(
      "about.version",
      [
        "version": store.version.isEmpty ? interfaceCopy.text("common.unknown") : store.version,
        "build": store.build.isEmpty ? interfaceCopy.text("common.unknown") : store.build,
      ])
    daemon.stringValue = store.runningDaemon(context: interfaceCopy.context)
    renderUpdate()
  }
  private func observe() {
    withObservationTracking {
      renderIdentity()
    } onChange: { [weak self] in
      Task { @MainActor [weak self] in self?.observe() }
    }
  }
}
