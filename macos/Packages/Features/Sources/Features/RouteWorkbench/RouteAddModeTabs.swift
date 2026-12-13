import AppKit
import PaxCore
import PaxUI

@MainActor
enum RouteAddModeTabs {
  static func install(
    in header: NSStackView,
    selected: String,
    canImport: Bool,
    canManual: Bool,
    context: PresentationContext,
    onSwitch: @escaping () -> Void
  ) {
    guard canImport && canManual else { return }
    let tabs = PaxTabBar(style: .detail)
    let importTitle = context.language == .english ? "Import Link / Subscription" : "导入链接 / 订阅"
    let manualTitle = context.language == .english ? "Manual Proxy" : "手动添加代理"
    tabs.apply(
      [
        .init(id: "import", title: importTitle, symbol: "square.and.arrow.down"),
        .init(id: "manual", title: manualTitle, symbol: "slider.horizontal.3"),
      ],
      selected: selected)
    tabs.onSelect = { key in
      guard key != selected else { return }
      onSwitch()
    }
    header.addArrangedSubview(tabs)
    tabs.widthAnchor.constraint(equalTo: header.widthAnchor).isActive = true
  }
}
