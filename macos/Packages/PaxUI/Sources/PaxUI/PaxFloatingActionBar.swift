import AppKit

/// 通用浮动材质操作胶囊（Tier 2）：
/// 使用单个 `PaxMaterialContainer` 合批内部控件（26/27 单 Backdrop Pass，27 支持交互折射，15 自动回落原生毛玻璃）。
/// 适用于多选批量操作、筛选快捷胶囊、悬浮图表工具栏等。
public final class PaxFloatingActionBar: NSView {
  private let container: PaxMaterialContainer
  private let stack = NSStackView()

  public var spacing: CGFloat {
    get { stack.spacing }
    set { stack.spacing = newValue }
  }

  public init(
    views: [NSView],
    spacing: CGFloat = PaxTheme.Spacing.tight,
    mergeDistance: CGFloat = 0,
    insets: NSEdgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10),
    interactive: Bool = true
  ) {
    container = PaxMaterialContainer(spacing: mergeDistance)
    super.init(frame: .zero)
    wantsLayer = true

    stack.orientation = .horizontal
    stack.alignment = .centerY
    stack.spacing = spacing
    stack.edgeInsets = insets
    for view in views { stack.addArrangedSubview(view) }

    let surface = PaxMaterialSurface(
      style: .regular,
      cornerRadius: 18,
      interactive: interactive,
      role: .floatingControl
    )
    surface.contentView = stack
    container.surfaceHost = surface
    container.translatesAutoresizingMaskIntoConstraints = false
    addSubview(container)
    NSLayoutConstraint.activate([
      container.leadingAnchor.constraint(equalTo: leadingAnchor),
      container.trailingAnchor.constraint(equalTo: trailingAnchor),
      container.topAnchor.constraint(equalTo: topAnchor),
      container.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
  }

  @available(*, unavailable)
  public required init?(coder: NSCoder) {
    fatalError("PaxUI 不使用 XIB/Storyboard（code-standards.md §二）")
  }
}

/// 顶部筛选分段器与日期胶囊的 Tier 2 合批容器：
/// 将相邻的 `PaxTabs`（开启 `usesMaterialChrome`）与 `PaxCompactButton` 收口进同一个
/// `PaxMaterialContainer(spacing: 0)`，在 macOS 26/27 上合批为单次 Backdrop Pass；
/// 在 macOS 15 或降低透明度下自动退化为普通水平堆栈，零额外渲染开销。
public final class PaxMaterialFilterGroup: NSView {
  private let container = PaxMaterialContainer(spacing: 0)
  private let stack = NSStackView()
  private var wrappedButtons: [(button: PaxCompactButton, surface: PaxMaterialSurface)] = []
  private nonisolated(unsafe) var observer: NSObjectProtocol?

  public init(
    views: [NSView],
    spacing: CGFloat = PaxTheme.Spacing.tight
  ) {
    super.init(frame: .zero)
    stack.orientation = .horizontal
    stack.alignment = .centerY
    stack.spacing = spacing

    for view in views {
      if let tabs = view as? PaxTabs {
        tabs.usesMaterialChrome = true
        stack.addArrangedSubview(tabs)
      } else if let button = view as? PaxCompactButton {
        let surface = PaxMaterialSurface(
          style: .regular,
          cornerRadius: PaxTheme.Dashboard.tabRadius,
          interactive: true,
          role: .floatingControl
        )
        surface.contentView = button
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        surface.setContentCompressionResistancePriority(.required, for: .horizontal)
        surface.setContentHuggingPriority(.required, for: .horizontal)
        wrappedButtons.append((button, surface))
        stack.addArrangedSubview(surface)
      } else {
        stack.addArrangedSubview(view)
      }
    }

    container.surfaceHost = stack
    container.translatesAutoresizingMaskIntoConstraints = false
    addSubview(container)
    NSLayoutConstraint.activate([
      container.leadingAnchor.constraint(equalTo: leadingAnchor),
      container.trailingAnchor.constraint(equalTo: trailingAnchor),
      container.topAnchor.constraint(equalTo: topAnchor),
      container.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
    syncButtons()
    observer = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.syncButtons() }
    }
  }

  deinit {
    if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
  }

  @available(*, unavailable)
  public required init?(coder: NSCoder) {
    fatalError("PaxUI 不使用 XIB/Storyboard（code-standards.md §二）")
  }

  private func syncButtons() {
    let useGlass =
      !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
      && PaxMaterialTier.current != .sequoia15
    for entry in wrappedButtons {
      entry.button.suppressesBackground = useGlass
    }
  }
}
