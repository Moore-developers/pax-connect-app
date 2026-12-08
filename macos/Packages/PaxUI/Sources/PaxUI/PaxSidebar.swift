import AppKit

/// 共享产品侧栏，只接收导航项和选择回调，不依赖页面或业务状态。
public final class PaxSidebar: NSView {
  public struct Item {
    /// 页面索引，与宿主的页序一致；侧栏只按它报告选择，不认识页面。
    public let pageIndex: Int
    public let title: String
    public let symbol: String
    public init(pageIndex: Int, title: String, symbol: String) {
      self.pageIndex = pageIndex
      self.title = title
      self.symbol = symbol
    }
  }
  public var onSelect: ((Int) -> Void)?
  private var buttons: [PaxNavigationButton] = []
  private var selectedPageIndex: Int?
  private let selectionIndicator = CALayer()
  private var hasPositionedIndicator = false
  private let rootStack = NSStackView()
  private nonisolated(unsafe) var accessibilityObserver: NSObjectProtocol?
  public init(title: String, primaryItems: [Item], secondaryItems: [Item]) {
    super.init(frame: .zero)
    wantsLayer = true
    selectionIndicator.cornerCurve = .continuous
    selectionIndicator.cornerRadius = PaxTheme.Navigation.radius
    selectionIndicator.isHidden = true
    layer?.addSublayer(selectionIndicator)
    let brandRow = PaxText.label(title, font: PaxTheme.Navigation.brandFont)
    brandRow.alignment = .center
    let navigation = NSStackView()
    navigation.orientation = .vertical
    navigation.spacing = PaxTheme.Navigation.itemGap
    navigation.alignment = .leading
    for item in primaryItems {
      let button = PaxNavigationButton(
        title: item.title, symbol: item.symbol, target: self, action: #selector(navigate(_:)))
      button.drawsSelectionBackground = false
      button.tag = item.pageIndex
      buttons.append(button)
      navigation.addArrangedSubview(button)
      button.widthAnchor.constraint(equalTo: navigation.widthAnchor).isActive = true
    }
    let secondary = NSStackView()
    secondary.orientation = .vertical
    secondary.alignment = .leading
    secondary.spacing = PaxTheme.Navigation.itemGap
    for item in secondaryItems {
      let button = PaxNavigationButton(
        title: item.title, symbol: item.symbol, target: self, action: #selector(navigate(_:)))
      button.drawsSelectionBackground = false
      button.tag = item.pageIndex
      buttons.append(button)
      secondary.addArrangedSubview(button)
      button.widthAnchor.constraint(equalTo: secondary.widthAnchor).isActive = true
    }
    for item in [brandRow, navigation, NSView(), secondary] as [NSView] {
      rootStack.addArrangedSubview(item)
    }
    rootStack.orientation = .vertical
    rootStack.alignment = .leading
    rootStack.spacing = PaxTheme.Navigation.sectionGap
    rootStack.setCustomSpacing(PaxTheme.Navigation.brandGap, after: brandRow)
    rootStack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(rootStack)
    NSLayoutConstraint.activate([
      rootStack.leadingAnchor.constraint(
        equalTo: leadingAnchor, constant: PaxTheme.Navigation.horizontalInset),
      rootStack.trailingAnchor.constraint(
        equalTo: trailingAnchor, constant: -PaxTheme.Navigation.horizontalInset),
      rootStack.topAnchor.constraint(
        equalTo: safeAreaLayoutGuide.topAnchor, constant: PaxTheme.Navigation.topInset),
      rootStack.bottomAnchor.constraint(
        equalTo: bottomAnchor, constant: -PaxTheme.Navigation.bottomInset),
      brandRow.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
      navigation.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
      secondary.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
    ])
    accessibilityObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.needsDisplay = true }
    }
  }
  deinit {
    if let accessibilityObserver {
      NSWorkspace.shared.notificationCenter.removeObserver(accessibilityObserver)
    }
  }
  @available(*, unavailable)
  public required init?(coder: NSCoder) { fatalError("代码构建") }
  public override var wantsUpdateLayer: Bool { true }
  public override func updateLayer() {
    // Tier 1：交由 NSSplitViewItem 原生托管材质（26/27 悬浮 Liquid Glass，15 原生 sidebar vibrancy）；
    // 仅在开启「降低透明度」时铺设实底。
    let solid = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    layer?.backgroundColor = solid ? PaxTheme.Navigation.background.cgColor : NSColor.clear.cgColor
    effectiveAppearance.performAsCurrentDrawingAppearance {
      selectionIndicator.backgroundColor = PaxTheme.Navigation.selected.cgColor
      selectionIndicator.shadowColor = PaxTheme.Color.shadow.cgColor
      selectionIndicator.shadowOpacity = PaxTheme.Navigation.shadowOpacity
      selectionIndicator.shadowRadius = PaxTheme.Navigation.shadowRadius
      selectionIndicator.shadowOffset = PaxTheme.Navigation.shadowOffset
    }
  }
  public override func layout() {
    super.layout()
    rootStack.layoutSubtreeIfNeeded()
    syncIndicator(animated: false)
  }
  public override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window != nil {
      needsLayout = true
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        self.rootStack.layoutSubtreeIfNeeded()
        self.syncIndicator(animated: false)
      }
    }
  }
  public override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }
  public func select(_ pageIndex: Int) {
    let changed = selectedPageIndex != pageIndex
    selectedPageIndex = pageIndex
    for button in buttons { button.isSelected = button.tag == pageIndex }
    syncIndicator(animated: changed && hasPositionedIndicator && window != nil)
  }
  private func syncIndicator(animated: Bool) {
    guard let selectedPageIndex,
      let targetButton = buttons.first(where: { $0.tag == selectedPageIndex }),
      targetButton.bounds.width > 0, targetButton.bounds.height > 0
    else {
      selectionIndicator.isHidden = true
      return
    }
    let targetFrame = convert(targetButton.bounds, from: targetButton)
    let targetBounds = CGRect(origin: .zero, size: targetFrame.size)
    let targetPos = CGPoint(x: targetFrame.midX, y: targetFrame.midY)
    let oldPos = selectionIndicator.presentation()?.position ?? selectionIndicator.position
    let oldBounds = selectionIndicator.presentation()?.bounds ?? selectionIndicator.bounds
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    selectionIndicator.isHidden = false
    selectionIndicator.bounds = targetBounds
    selectionIndicator.position = targetPos
    selectionIndicator.shadowPath = CGPath(
      roundedRect: targetBounds, cornerWidth: PaxTheme.Navigation.radius,
      cornerHeight: PaxTheme.Navigation.radius, transform: nil)
    CATransaction.commit()
    if animated {
      PaxMotion.animateLayer(
        selectionIndicator, keyPath: "position", from: oldPos, to: targetPos,
        preset: .snappy, key: "pax.sidebar.pos")
      if oldBounds.size != targetBounds.size {
        PaxMotion.animateLayer(
          selectionIndicator, keyPath: "bounds", from: oldBounds, to: targetBounds,
          preset: .snappy, key: "pax.sidebar.bounds")
      }
    }
    hasPositionedIndicator = true
  }
  public func apply(
    titles: [Int: String], selectedLabel: String = "已选中", unselectedLabel: String = "未选中"
  ) {
    for button in buttons {
      button.applyAccessibility(selected: selectedLabel, unselected: unselectedLabel)
      if let title = titles[button.tag] {
        button.title = title
        button.setAccessibilityLabel(title)
      }
    }
  }
  @objc private func navigate(_ sender: NSButton) { onSelect?(sender.tag) }
}
