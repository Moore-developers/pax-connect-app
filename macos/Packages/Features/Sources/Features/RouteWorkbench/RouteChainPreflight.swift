import AppKit
import PaxCore
import PaxUI

/// Real-time protocol preflight & visual metadata for two-hop chained proxy composition.
struct RouteChainPreflight: Equatable {
  enum Level: Equatable { case ok, warn, error }

  let level: Level
  let text: String
  let blocked: Bool
  let missingFront: Bool
  let missingFinal: Bool

  static func canCarryQUIC(_ node: NodeProfile) -> Bool {
    ["shadowsocks", "hysteria2"].contains(node.protocolName)
  }

  static func evaluate(
    front: NodeProfile?,
    frontInfo: RouteWorkbenchStore.Presentation?,
    final: NodeProfile?,
    finalInfo: RouteWorkbenchStore.Presentation?,
    isEnglish: Bool
  ) -> RouteChainPreflight {
    guard let front, !front.hidden, !front.sourceRemoved else {
      return RouteChainPreflight(
        level: .error,
        text: isEnglish
          ? "Front relay is unavailable. Choose a replacement relay to restore this chain."
          : "前置中转已失效，请重新选择前置节点后保存",
        blocked: true, missingFront: true, missingFinal: final == nil || final?.hidden == true)
    }
    guard let final, !final.hidden, !final.sourceRemoved else {
      return RouteChainPreflight(
        level: .error,
        text: isEnglish
          ? "Final exit is unavailable. Choose a valid exit route."
          : "最终出口已失效，请重新选择最终出口后保存",
        blocked: true, missingFront: false, missingFinal: true)
    }
    if front.id == final.id {
      return RouteChainPreflight(
        level: .error,
        text: isEnglish
          ? "Front relay and final exit must be two different routes."
          : "前置中转与最终出口不能是同一条线路",
        blocked: true, missingFront: false, missingFinal: false)
    }
    if final.transport == "quic" && !canCarryQUIC(front) {
      return RouteChainPreflight(
        level: .error,
        text: isEnglish
          ? "Blocked: \(final.name) uses QUIC (UDP); select a Shadowsocks or Hysteria2 front relay."
          : "阻断：\(final.name) 使用 QUIC 需 UDP，当前前置不支持承载 QUIC",
        blocked: true, missingFront: false, missingFinal: false)
    }
    if frontInfo?.cfIP != nil {
      return RouteChainPreflight(
        level: .ok,
        text: isEnglish
          ? "Via CF preferred entry; landing DNS resolves via front DoH to avoid self-looping."
          : "经 CF 优选入口中转，落地主机名强制经前置走 DoH 避免回环限速",
        blocked: false, missingFront: false, missingFinal: false)
    }
    let frontEncrypted = !["socks", "http"].contains(front.protocolName)
    let finalPlaintext = ["socks", "http"].contains(final.protocolName)
    if frontEncrypted && finalPlaintext {
      let fp = ProxyRoutePresentation.protocolLabel(front)
      let lp = ProxyRoutePresentation.protocolLabel(final)
      return RouteChainPreflight(
        level: .ok,
        text: isEnglish
          ? "Recommended: \(fp) encrypted tunnel wraps plaintext \(lp) exit."
          : "推荐组合：\(fp) 加密隧道封装明文 \(lp) 落地，防本地窥探",
        blocked: false, missingFront: false, missingFinal: false)
    }
    let tcpOverlayTransports: Set<String> = ["ws", "httpupgrade", "grpc"]
    if tcpOverlayTransports.contains(front.transport)
      && tcpOverlayTransports.contains(final.transport)
    {
      return RouteChainPreflight(
        level: .warn,
        text: isEnglish
          ? "Notice: stacked TCP/TLS tunnels may amplify head-of-line blocking under packet loss."
          : "提醒：双层 TCP / TLS 叠加，弱网丢包时易放大队头阻塞与抖动",
        blocked: false, missingFront: false, missingFinal: false)
    }
    if front.security == "reality" && final.security == "reality" {
      return RouteChainPreflight(
        level: .warn,
        text: isEnglish
          ? "Notice: double Reality handshake may increase first-packet latency."
          : "提醒：双层 Reality / TLS 重型握手，首包建立耗时可能偏高",
        blocked: false, missingFront: false, missingFinal: false)
    }
    return RouteChainPreflight(
      level: .ok,
      text: isEnglish
        ? "Compatible stack; two hops forward via native sing-box detour."
        : "协议栈兼容，两跳经原生 sing-box detour 转发",
      blocked: false, missingFront: false, missingFinal: false)
  }

  static func stackSummary(for node: NodeProfile) -> String {
    let proto = ProxyRoutePresentation.protocolLabel(node)
    var parts: [String] = []
    if !node.transport.isEmpty && node.transport != "tcp" {
      parts.append(node.transport.uppercased())
    }
    if !node.security.isEmpty && node.security != "none" {
      parts.append(node.security.uppercased())
    }
    if parts.isEmpty {
      if node.protocolName == "socks" || node.protocolName == "http" {
        return "\(proto) · \(node.server)"
      }
      return "\(proto) · TCP"
    }
    return parts.joined(separator: " · ")
  }

  @MainActor
  static func regionSummary(
    for node: NodeProfile, info: RouteWorkbenchStore.Presentation, context: PresentationContext
  ) -> String {
    if let loc = info.exitLocation {
      let region = ExitLocationPresentation.region(loc, context: context)
      if !region.isEmpty { return region }
    }
    if let exit = info.exitIP, !exit.isEmpty { return exit }
    if !node.server.isEmpty { return node.server }
    return ProxyRoutePresentation.protocolLabel(node)
  }

  static func rttColor(ms: Double?) -> NSColor {
    guard let ms else { return PaxTheme.Routes.muted }
    if ms <= 65 { return PaxTheme.DashboardColor.green }
    if ms <= 120 { return PaxTheme.DashboardColor.amber }
    return PaxTheme.DashboardColor.red
  }
}

/// Shared adaptive palette for the chained-proxy sheet, faithful to the macOS Light-Mode prototype.
enum RouteChainPalette {
  static func adaptive(_ name: String, light: UInt32, dark: UInt32, alpha: CGFloat = 1) -> NSColor {
    NSColor(name: NSColor.Name(name)) { appearance in
      let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
      return NSColor(
        srgbRed: CGFloat((hex >> 16) & 255) / 255,
        green: CGFloat((hex >> 8) & 255) / 255,
        blue: CGFloat(hex & 255) / 255, alpha: alpha)
    }
  }

  static let fieldBg = adaptive("ChainFieldBg", light: 0xf8fafc, dark: 0x2d3038)
  static let fieldHoverBg = adaptive("ChainFieldHoverBg", light: 0xf1f5f9, dark: 0x353944)
  static let fieldBorder = adaptive(
    "ChainFieldBorder", light: 0x0f172a, dark: 0xffffff, alpha: 0.10)
  static let fieldFocusBorder = adaptive("ChainFieldFocus", light: 0x007aff, dark: 0x0a84ff)
  static let canvasBg = adaptive("ChainCanvasBg", light: 0xf8fafc, dark: 0x1e2128)
  static let canvasBorder = adaptive(
    "ChainCanvasBorder", light: 0x0f172a, dark: 0xffffff, alpha: 0.08)
  static let divider = adaptive("ChainDivider", light: 0x0f172a, dark: 0xffffff, alpha: 0.08)

  static let neutralNodeBg = adaptive("ChainNodeNeutralBg", light: 0xffffff, dark: 0x2a2d35)
  static let neutralNodeBorder = adaptive(
    "ChainNodeNeutralBorder", light: 0x0f172a, dark: 0xffffff, alpha: 0.09)

  static let blue = adaptive("ChainBlue", light: 0x007aff, dark: 0x0a84ff)
  static let blueSoft = adaptive("ChainBlueSoft", light: 0x007aff, dark: 0x0a84ff, alpha: 0.11)
  static let blueCardBg = adaptive("ChainBlueCardBg", light: 0xeff6ff, dark: 0x1d2b42)
  static let blueCardBorder = adaptive(
    "ChainBlueCardBorder", light: 0x3b82f6, dark: 0x60a5fa, alpha: 0.38)

  static let purple = adaptive("ChainPurple", light: 0x7c3aed, dark: 0xa78bfa)
  static let purpleSoft = adaptive("ChainPurpleSoft", light: 0x7c3aed, dark: 0xa78bfa, alpha: 0.12)
  static let purpleCardBg = adaptive("ChainPurpleCardBg", light: 0xf5f3ff, dark: 0x28213d)
  static let purpleCardBorder = adaptive(
    "ChainPurpleCardBorder", light: 0x8b5cf6, dark: 0xa78bfa, alpha: 0.40)

  static let green = adaptive("ChainGreen", light: 0x15803d, dark: 0x4ade80)
  static let greenSoft = adaptive("ChainGreenSoft", light: 0x16a34a, dark: 0x4ade80, alpha: 0.10)

  static let amber = adaptive("ChainAmber", light: 0xb45309, dark: 0xfbbf24)
  static let amberSoft = adaptive("ChainAmberSoft", light: 0xf59e0b, dark: 0xfbbf24, alpha: 0.13)
  static let amberBorder = adaptive(
    "ChainAmberBorder", light: 0xf59e0b, dark: 0xfbbf24, alpha: 0.42)

  static let red = adaptive("ChainRed", light: 0xdc2626, dark: 0xf87171)
  static let redSoft = adaptive("ChainRedSoft", light: 0xef4444, dark: 0xf87171, alpha: 0.11)
  static let redBorder = adaptive("ChainRedBorder", light: 0xef4444, dark: 0xf87171, alpha: 0.42)

  static let chipBg = adaptive("ChainChipBg", light: 0x0f172a, dark: 0xffffff, alpha: 0.06)
  static let chipText = adaptive("ChainChipText", light: 0x334155, dark: 0xe2e8f0)
  static let textPrimary = adaptive("ChainText1", light: 0x0f172a, dark: 0xf1f5f9)
  static let textSecondary = adaptive("ChainText2", light: 0x475569, dark: 0xcbd5e1)
  static let textTertiary = adaptive("ChainText3", light: 0x64748b, dark: 0x94a3b8)
}

/// Compact rounded pill label used across the chain sheet (status, protocol, diff tags).
@MainActor
final class RouteChainPill: NSView {
  private let label = NSTextField(labelWithString: "")
  private var fillColor: NSColor
  private var borderColor: NSColor?
  private let hPad: CGFloat
  private let vPad: CGFloat
  private let cornerRadius: CGFloat

  init(
    _ text: String = "",
    textColor: NSColor = RouteChainPalette.chipText,
    fillColor: NSColor = RouteChainPalette.chipBg,
    borderColor: NSColor? = nil,
    font: NSFont = PaxTheme.Typography.label(size: 11, weight: .semibold),
    hPad: CGFloat = 6, vPad: CGFloat = 2, cornerRadius: CGFloat = 6
  ) {
    self.fillColor = fillColor
    self.borderColor = borderColor
    self.hPad = hPad
    self.vPad = vPad
    self.cornerRadius = cornerRadius
    super.init(frame: .zero)
    wantsLayer = true
    label.stringValue = text
    label.font = font
    label.textColor = textColor
    label.lineBreakMode = .byTruncatingTail
    label.translatesAutoresizingMaskIntoConstraints = false
    addSubview(label)
    NSLayoutConstraint.activate([
      label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: hPad),
      label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -hPad),
      label.topAnchor.constraint(equalTo: topAnchor, constant: vPad),
      label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -vPad),
    ])
    setContentHuggingPriority(.required, for: .horizontal)
    setContentCompressionResistancePriority(.required, for: .horizontal)
    applyLayer()
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("代码构建") }

  func update(
    _ text: String, textColor: NSColor, fillColor: NSColor, borderColor: NSColor? = nil
  ) {
    label.stringValue = text
    label.textColor = textColor
    self.fillColor = fillColor
    self.borderColor = borderColor
    applyLayer()
    invalidateIntrinsicContentSize()
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    applyLayer()
  }

  private func applyLayer() {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      layer?.backgroundColor = fillColor.cgColor
      layer?.cornerRadius = cornerRadius
      if let borderColor {
        layer?.borderWidth = 1
        layer?.borderColor = borderColor.cgColor
      } else {
        layer?.borderWidth = 0
      }
    }
  }
}
