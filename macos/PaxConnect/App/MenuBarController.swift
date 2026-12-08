import AppKit
import Features
import PaxCore

/// Owns the system status item for exactly the App lifetime.
@MainActor
final class MenuBarController: NSObject {
  private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
  private let loadingMenu: NSMenu
  private(set) var content: MenuBarMenuController?
  init(context: PresentationContext = .chinese) {
    NSApp.appearance = NSAppearance(named: .aqua)
    let loading = NSMenu(title: "Pax Connect")
    loading.appearance = NSAppearance(named: .aqua)
    loading.addItem(withTitle: context.text("app.backend_starting"), action: nil, keyEquivalent: "")
      .isEnabled = false
    let quit = loading.addItem(
      withTitle: context.text("app.quit"), action: #selector(NSApplication.terminate(_:)),
      keyEquivalent: "")
    quit.target = NSApp
    loadingMenu = loading
    super.init()
    item.menu = nil
    if let button = item.button {
      button.appearance = NSAppearance(named: .aqua)
      button.target = self
      button.action = #selector(openStatusMenu(_:))
      button.sendAction(on: [.leftMouseUp, .rightMouseUp])
      button.setAccessibilityIdentifier("pax-status-item")
    }
    update(MenuBarMenuController.loadingImage, context.text("app.menubar_starting"))
  }
  func attach(_ content: MenuBarMenuController) {
    self.content = content
    content.menu.appearance = NSAppearance(named: .aqua)
    content.onStatusChange = { [weak self] image, title in self?.update(image, title) }
  }
  @objc private func openStatusMenu(_ sender: NSStatusBarButton) {
    let activeMenu = content?.menu ?? loadingMenu
    sender.appearance = NSAppearance(named: .aqua)
    activeMenu.appearance = NSAppearance(named: .aqua)
    activeMenu.popUp(
      positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
  }
  func showMenuPreview(in view: NSView) {
    content?.menu.popUp(
      positioning: nil,
      at: NSPoint(x: view.bounds.midX, y: view.bounds.midY), in: view)
  }
  private func update(_ image: NSImage, _ title: String) {
    item.button?.image = image
    item.button?.toolTip = title
    item.button?.setAccessibilityLabel(title)
  }
}
