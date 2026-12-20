import AppKit
import PaxCore
import PaxUI

/// Snapshot of system `/Library/LaunchDaemons` `pax-engine` installation state.
public struct EngineServiceStatus: Equatable, Sendable {
  public let installed: Bool
  public let current: Bool
  public let socketAvailable: Bool
  public let plistPath: String

  public init(installed: Bool, current: Bool, socketAvailable: Bool, plistPath: String) {
    self.installed = installed
    self.current = current
    self.socketAvailable = socketAvailable
    self.plistPath = plistPath
  }
}

/// Host-supplied callbacks for inspecting, installing/upgrading, and uninstalling `pax-engine`.
public struct EngineServiceActions: Sendable {
  public let status: @MainActor @Sendable () -> EngineServiceStatus
  public let installOrUpgrade: @MainActor @Sendable (_ password: String?) async throws -> Void
  public let uninstall: @MainActor @Sendable (_ password: String?) async throws -> Void

  public init(
    status: @escaping @MainActor @Sendable () -> EngineServiceStatus,
    installOrUpgrade: @escaping @MainActor @Sendable (_ password: String?) async throws -> Void,
    uninstall: @escaping @MainActor @Sendable (_ password: String?) async throws -> Void
  ) {
    self.status = status
    self.installOrUpgrade = installOrUpgrade
    self.uninstall = uninstall
  }
}

/// Native Settings section for managing the zero-cert `/Library/LaunchDaemons` `pax-engine` service.
@MainActor
final class EngineServiceSettingsController: NSViewController, InterfaceLanguageConsumer {
  let interfaceCopy = InterfaceCopyBindings()
  private let actions: EngineServiceActions
  private var group: PaxPreferenceGroup?
  private var serviceRow: PaxPreferenceRow?
  private var feedback = ""
  private var busy = false
  private var currentStatus: EngineServiceStatus

  private lazy var actionButton = PaxRouteButton(
    "", style: .quiet, target: self, action: #selector(handlePrimaryAction))

  init(actions: EngineServiceActions) {
    self.actions = actions
    self.currentStatus = actions.status()
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  override func loadView() {
    actionButton.setAccessibilityIdentifier("settings-engine-service-action")
    let row = PaxPreferenceRow(title: "", detail: "", control: actionButton, style: .compact)
    serviceRow = row
    let group = PaxPreferenceGroup(
      title: "", symbol: "gearshape.2", rows: [row], style: .compact)
    self.group = group
    view = group
    interfaceCopy.onChange = { [weak self] in self?.render() }
    render()
  }

  override func viewWillAppear() {
    super.viewWillAppear()
    refreshStatus()
  }

  func refreshStatus() {
    currentStatus = actions.status()
    render()
  }

  private var isEnglish: Bool {
    interfaceCopy.context.language == .english
  }

  private func render() {
    let en = isEnglish
    group?.apply(title: en ? "Background Engine Service" : "后台引擎服务")
    let title = en ? "System LaunchDaemon (pax-engine)" : "系统常驻引擎（LaunchDaemon）"
    let detail: String
    let buttonTitle: String
    if currentStatus.installed {
      if currentStatus.current && currentStatus.socketAvailable {
        detail =
          en
          ? "Installed & active (on-demand Socket Activation, zero resident window)."
          : "已安装并就绪（开机按需唤醒，关闭主窗口零内存常驻）。"
        buttonTitle = en ? "Uninstall Service" : "卸载后台服务"
      } else if !currentStatus.current {
        detail =
          en
          ? "Installed version differs from current app bundle."
          : "已安装版本与当前应用不一致，可卸载或重新安装。"
        buttonTitle = en ? "Uninstall Service" : "卸载后台服务"
      } else {
        detail =
          en
          ? "Installed in /Library/LaunchDaemons (idle until requested)."
          : "已注册至 /Library/LaunchDaemons（按需唤醒）。"
        buttonTitle = en ? "Uninstall Service" : "卸载后台服务"
      }
    } else {
      detail =
        en
        ? "Not installed. Running in ephemeral session mode."
        : "未安装系统后台服务（当前为临时会话模式，安装后免重复输密码）。"
      buttonTitle = en ? "Install Service" : "安装后台服务"
    }
    serviceRow?.apply(title: title, detail: detail)
    serviceRow?.apply(feedback: feedback)
    actionButton.title = buttonTitle
    actionButton.isEnabled = !busy
  }

  @objc private func handlePrimaryAction() {
    guard !busy else { return }
    if currentStatus.installed {
      confirmWithPassword(isUninstall: true)
    } else {
      confirmWithPassword(isUninstall: false)
    }
  }

  private func confirmWithPassword(isUninstall: Bool) {
    guard let window = view.window else { return }
    let en = isEnglish
    let alert = NSAlert()
    alert.alertStyle = isUninstall ? .warning : .informational
    if isUninstall {
      alert.messageText = en ? "Uninstall Background Engine Service?" : "卸载后台引擎服务？"
      alert.informativeText =
        en
        ? "This stops pax-engine, restores system network settings, and removes /Library/LaunchDaemons/dev.moore.pax-engine.plist. Enter administrator password to confirm."
        : "将停止后台引擎、恢复系统网络，并移除 /Library/LaunchDaemons/dev.moore.pax-engine.plist 与特权核心文件。请输入管理员密码确认。"
    } else {
      alert.messageText = en ? "Install Background Engine Service" : "安装后台引擎服务"
      alert.informativeText =
        en
        ? "Installs pax-engine to /Library/PrivilegedHelperTools with launchd Socket Activation so closing the window leaves zero UI memory and avoids repeated prompts."
        : "将引擎安装至 /Library/PrivilegedHelperTools 并注册 launchd 按需唤醒，关闭窗口后主界面零常驻且无需重复输入密码。"
    }
    let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
    field.placeholderString = en ? "Administrator password" : "管理员密码"
    alert.accessoryView = field
    alert.addButton(withTitle: isUninstall ? (en ? "Uninstall" : "卸载") : (en ? "Install" : "安装"))
    alert.addButton(withTitle: en ? "Cancel" : "取消")

    alert.beginSheetModal(for: window) { [weak self] response in
      guard response == .alertFirstButtonReturn, let self else { return }
      let pwd = field.stringValue
      field.stringValue = ""
      guard !pwd.isEmpty else {
        self.feedback = en ? "Password is required." : "请输入管理员密码。"
        self.render()
        return
      }
      self.runOperation(isUninstall: isUninstall, password: pwd)
    }
    window.makeFirstResponder(field)
  }

  private func runOperation(isUninstall: Bool, password: String) {
    let en = isEnglish
    busy = true
    feedback =
      isUninstall
      ? (en ? "Uninstalling service…" : "正在卸载后台引擎服务…")
      : (en ? "Installing service…" : "正在安装后台引擎服务…")
    render()

    Task { @MainActor [weak self] in
      guard let self else { return }
      do {
        if isUninstall {
          try await self.actions.uninstall(password)
          self.feedback = en ? "Background service uninstalled." : "后台引擎服务已卸载。"
        } else {
          try await self.actions.installOrUpgrade(password)
          self.feedback = en ? "Background service installed." : "后台引擎服务已安装并就绪。"
        }
      } catch {
        self.feedback =
          en
          ? "Operation failed: \(error.localizedDescription)"
          : "操作失败：请检查管理员密码后重试。"
      }
      self.busy = false
      self.refreshStatus()
    }
  }
}
