import AppKit

/// 运行时材质档位：按当前 macOS 版本自动选择，可通过 `PAX_MATERIAL_TIER=15|26|27` 调试降级。
public enum PaxMaterialTier: String, Equatable, Sendable {
  case sequoia15 = "15"
  case glass26 = "26"
  case interactive27 = "27"

  public static var hardwareMax: PaxMaterialTier {
    if #available(macOS 27.0, *) { return .interactive27 }
    if #available(macOS 26.0, *) { return .glass26 }
    return .sequoia15
  }

  public static var current: PaxMaterialTier {
    let maxTier = hardwareMax
    guard let raw = ProcessInfo.processInfo.environment["PAX_MATERIAL_TIER"]?.trimmingCharacters(in: .whitespacesAndNewlines),
      let requested = PaxMaterialTier(rawValue: raw)
    else { return maxTier }
    switch (requested, maxTier) {
    case (.sequoia15, _): return .sequoia15
    case (.glass26, .sequoia15): return .sequoia15
    case (.glass26, _): return .glass26
    case (.interactive27, _): return maxTier
    }
  }
}

/// 跨版本受控材质层（Tier 2）：
/// - macOS 27：`NSGlassEffectView` + `effectIsInteractive`；
/// - macOS 26：`NSGlassEffectView`；
/// - macOS 15：`NSVisualEffectView` + 1pt 细高光描边；
/// - 降低透明度：自动回落为零离屏高对比实底。
///
/// 约束：1) 材质必须包住 `contentView`；2) 禁止材质叠材质；3) 相邻多块放进 `PaxMaterialContainer` 合批。
public final class PaxMaterialSurface: NSView {
  public enum Style: Sendable {
    case regular
    case clear
  }

  public enum Role: Sendable {
    case floatingControl
    case tooltip
    case sidebar
    case prominentIsland

    fileprivate var visualEffectMaterial: NSVisualEffectView.Material {
      switch self {
      case .floatingControl: return .headerView
      case .tooltip: return .popover
      case .sidebar: return .sidebar
      case .prominentIsland: return .hudWindow
      }
    }
  }

  private let style: Style
  private let role: Role
  private let interactive: Bool
  private var currentMode: Mode?
  private var hostView: NSView?
  private var dormantConstraints: [NSLayoutConstraint] = []
  private var contentOriginalTranslates: Bool?
  private nonisolated(unsafe) var observer: NSObjectProtocol?

  private enum Mode: Equatable { case glass26, vibrancy15, solid }

  public var cornerRadius: CGFloat {
    didSet { applyStyle() }
  }

  public var tintColor: NSColor? {
    didSet { applyStyle() }
  }

  /// 嵌入 `NSControl`（按钮、下拉、分段滑块）内部时开启，将点击/拖拽直接透传给宿主控件。
  public var passesThroughHits = false

  public var contentView: NSView? {
    didSet {
      detachContentView(oldValue)
      contentOriginalTranslates = contentView?.translatesAutoresizingMaskIntoConstraints
      attachContentView()
    }
  }

  public override var isHidden: Bool {
    didSet {
      guard isHidden != oldValue else { return }
      rebuildHostIfNeeded()
    }
  }

  public init(
    style: Style = .regular,
    cornerRadius: CGFloat = PaxTheme.Radius.glass,
    interactive: Bool = false,
    role: Role = .floatingControl
  ) {
    self.style = style
    self.cornerRadius = cornerRadius
    self.interactive = interactive
    self.role = role
    super.init(frame: .zero)
    wantsLayer = true
    observer = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.rebuildHostIfNeeded() }
    }
  }

  deinit {
    if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
  }

  @available(*, unavailable)
  public required init?(coder: NSCoder) {
    fatalError("PaxUI 不使用 XIB/Storyboard（code-standards.md §二）")
  }

  public override var intrinsicContentSize: NSSize {
    contentView?.intrinsicContentSize ?? super.intrinsicContentSize
  }

  public override func hitTest(_ point: NSPoint) -> NSView? {
    passesThroughHits ? nil : super.hitTest(point)
  }

  public override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    rebuildHostIfNeeded()
  }

  public override func viewDidHide() {
    super.viewDidHide()
    rebuildHostIfNeeded()
  }

  public override func viewDidUnhide() {
    super.viewDidUnhide()
    rebuildHostIfNeeded()
  }

  public override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    applyStyle()
  }

  private var shouldMaterializeHost: Bool {
    window != nil && !isHiddenOrHasHiddenAncestor
  }

  private func desiredMode() -> Mode {
    if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency { return .solid }
    switch PaxMaterialTier.current {
    case .interactive27, .glass26: return .glass26
    case .sequoia15: return .vibrancy15
    }
  }

  private func detachContentView(_ view: NSView?) {
    NSLayoutConstraint.deactivate(dormantConstraints)
    dormantConstraints = []
    if #available(macOS 26.0, *), let glass = hostView as? NSGlassEffectView,
      glass.contentView === view
    {
      glass.contentView = nil
    }
    view?.removeFromSuperview()
  }

  private func rebuildHostIfNeeded() {
    guard shouldMaterializeHost else {
      guard hostView != nil || currentMode != nil else {
        if let contentView, contentView.superview !== self { attachContentView() }
        return
      }
      let existingContent = contentView
      detachContentView(existingContent)
      hostView?.removeFromSuperview()
      hostView = nil
      currentMode = nil
      attachContentView()
      return
    }
    let target = desiredMode()
    if target == currentMode, hostView != nil {
      applyStyle()
      return
    }
    let existingContent = contentView
    detachContentView(existingContent)
    hostView?.removeFromSuperview()
    currentMode = target

    let host: NSView
    switch target {
    case .glass26:
      if #available(macOS 26.0, *) {
        let glass = NSGlassEffectView()
        glass.style = style == .clear ? .clear : .regular
        if #available(macOS 27.0, *), PaxMaterialTier.current == .interactive27 {
          glass.effectIsInteractive = interactive
        }
        host = glass
      } else {
        host = makeVibrancyHost()
      }
    case .vibrancy15:
      host = makeVibrancyHost()
    case .solid:
      let solid = NSView()
      solid.wantsLayer = true
      solid.layer?.cornerCurve = .continuous
      solid.layer?.masksToBounds = true
      host = solid
    }

    host.translatesAutoresizingMaskIntoConstraints = false
    addSubview(host)
    NSLayoutConstraint.activate([
      host.leadingAnchor.constraint(equalTo: leadingAnchor),
      host.trailingAnchor.constraint(equalTo: trailingAnchor),
      host.topAnchor.constraint(equalTo: topAnchor),
      host.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
    hostView = host
    applyStyle()
    attachContentView()
    existingContent?.needsDisplay = true
  }

  private func makeVibrancyHost() -> NSVisualEffectView {
    let view = NSVisualEffectView()
    view.material = role.visualEffectMaterial
    view.blendingMode = .withinWindow
    view.state = .active
    view.wantsLayer = true
    view.layer?.cornerCurve = .continuous
    view.layer?.masksToBounds = true
    return view
  }

  private func attachContentView() {
    guard let contentView else { return }
    NSLayoutConstraint.deactivate(dormantConstraints)
    dormantConstraints = []
    if let hostView {
      if #available(macOS 26.0, *), let glass = hostView as? NSGlassEffectView {
        if let original = contentOriginalTranslates {
          contentView.translatesAutoresizingMaskIntoConstraints = original
        }
        glass.contentView = contentView
        return
      }
      contentView.translatesAutoresizingMaskIntoConstraints = false
      hostView.addSubview(contentView)
      dormantConstraints = [
        contentView.leadingAnchor.constraint(equalTo: hostView.leadingAnchor),
        contentView.trailingAnchor.constraint(equalTo: hostView.trailingAnchor),
        contentView.topAnchor.constraint(equalTo: hostView.topAnchor),
        contentView.bottomAnchor.constraint(equalTo: hostView.bottomAnchor),
      ]
      NSLayoutConstraint.activate(dormantConstraints)
      return
    }
    contentView.translatesAutoresizingMaskIntoConstraints = false
    addSubview(contentView)
    dormantConstraints = [
      contentView.leadingAnchor.constraint(equalTo: leadingAnchor),
      contentView.trailingAnchor.constraint(equalTo: trailingAnchor),
      contentView.topAnchor.constraint(equalTo: topAnchor),
      contentView.bottomAnchor.constraint(equalTo: bottomAnchor),
    ]
    NSLayoutConstraint.activate(dormantConstraints)
  }

  private func applyStyle() {
    guard let hostView else { return }
    effectiveAppearance.performAsCurrentDrawingAppearance {
      if #available(macOS 26.0, *), let glass = hostView as? NSGlassEffectView {
        glass.cornerRadius = cornerRadius
        glass.tintColor = tintColor
        return
      }
      hostView.layer?.cornerRadius = cornerRadius
      if currentMode == .solid {
        hostView.layer?.backgroundColor = (tintColor ?? PaxTheme.Color.card).cgColor
        hostView.layer?.borderColor = PaxTheme.Color.cardBorder.cgColor
        hostView.layer?.borderWidth = 1
      } else {
        hostView.layer?.backgroundColor =
          tintColor?.withAlphaComponent(0.16).cgColor ?? NSColor.clear.cgColor
        hostView.layer?.borderColor =
          NSColor.separatorColor.withAlphaComponent(0.35).cgColor
        hostView.layer?.borderWidth = 1
      }
    }
  }
}

/// 多块相邻材质的合批容器（Tier 2）：
/// macOS 26+ 使用 `NSGlassEffectContainerView` 单 Pass 合批并在间距小于 `spacing` 时自动融合；
/// macOS 15 与降低透明度下退化为零开销直通容器。
public final class PaxMaterialContainer: NSView {
  private var glassContainerView: NSView?
  private var fallbackHost = NSView()
  private var fallbackConstraints: [NSLayoutConstraint] = []
  private var surfaceHostOriginalTranslates: Bool?
  private nonisolated(unsafe) var observer: NSObjectProtocol?

  public var spacing: CGFloat {
    didSet {
      if #available(macOS 26.0, *), let container = glassContainerView as? NSGlassEffectContainerView {
        container.spacing = spacing
      }
    }
  }

  public var surfaceHost: NSView? {
    didSet {
      detachSurfaceHost(oldValue)
      surfaceHostOriginalTranslates = surfaceHost?.translatesAutoresizingMaskIntoConstraints
      attachSurfaceHost()
    }
  }

  public override var isHidden: Bool {
    didSet {
      guard isHidden != oldValue else { return }
      rebuildContainerIfNeeded()
    }
  }

  public init(spacing: CGFloat = 0) {
    self.spacing = spacing
    super.init(frame: .zero)
    rebuildContainerIfNeeded()
    observer = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.rebuildContainerIfNeeded() }
    }
  }

  deinit {
    if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
  }

  @available(*, unavailable)
  public required init?(coder: NSCoder) {
    fatalError("PaxUI 不使用 XIB/Storyboard（code-standards.md §二）")
  }

  public override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    rebuildContainerIfNeeded()
  }

  public override func viewDidHide() {
    super.viewDidHide()
    rebuildContainerIfNeeded()
  }

  public override func viewDidUnhide() {
    super.viewDidUnhide()
    rebuildContainerIfNeeded()
  }

  private func usesGlassContainer() -> Bool {
    guard window != nil, !isHiddenOrHasHiddenAncestor else { return false }
    guard !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency else { return false }
    if #available(macOS 26.0, *), PaxMaterialTier.current != .sequoia15 { return true }
    return false
  }

  private func detachSurfaceHost(_ view: NSView?) {
    NSLayoutConstraint.deactivate(fallbackConstraints)
    fallbackConstraints = []
    if #available(macOS 26.0, *),
      let container = glassContainerView as? NSGlassEffectContainerView,
      container.contentView === view
    {
      container.contentView = nil
    }
    view?.removeFromSuperview()
  }

  private func rebuildContainerIfNeeded() {
    let wantGlass = usesGlassContainer()
    let hasGlass = glassContainerView != nil
    if wantGlass == hasGlass && (hasGlass || fallbackHost.superview === self) { return }

    let existing = surfaceHost
    detachSurfaceHost(existing)
    glassContainerView?.removeFromSuperview()
    fallbackHost.removeFromSuperview()
    glassContainerView = nil

    let active: NSView
    if wantGlass, #available(macOS 26.0, *) {
      let container = NSGlassEffectContainerView()
      container.spacing = spacing
      glassContainerView = container
      active = container
    } else {
      active = fallbackHost
    }

    active.translatesAutoresizingMaskIntoConstraints = false
    addSubview(active)
    NSLayoutConstraint.activate([
      active.leadingAnchor.constraint(equalTo: leadingAnchor),
      active.trailingAnchor.constraint(equalTo: trailingAnchor),
      active.topAnchor.constraint(equalTo: topAnchor),
      active.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
    attachSurfaceHost()
  }

  private func attachSurfaceHost() {
    guard let surfaceHost else { return }
    NSLayoutConstraint.deactivate(fallbackConstraints)
    fallbackConstraints = []
    if #available(macOS 26.0, *), let container = glassContainerView as? NSGlassEffectContainerView {
      if let original = surfaceHostOriginalTranslates {
        surfaceHost.translatesAutoresizingMaskIntoConstraints = original
      }
      container.contentView = surfaceHost
      return
    }
    surfaceHost.translatesAutoresizingMaskIntoConstraints = false
    fallbackHost.addSubview(surfaceHost)
    fallbackConstraints = [
      surfaceHost.leadingAnchor.constraint(equalTo: fallbackHost.leadingAnchor),
      surfaceHost.trailingAnchor.constraint(equalTo: fallbackHost.trailingAnchor),
      surfaceHost.topAnchor.constraint(equalTo: fallbackHost.topAnchor),
      surfaceHost.bottomAnchor.constraint(equalTo: fallbackHost.bottomAnchor),
    ]
    NSLayoutConstraint.activate(fallbackConstraints)
  }
}

public typealias GlassSurface = PaxMaterialSurface
public typealias GlassContainer = PaxMaterialContainer
