import AppKit
import PaxCore
import PaxUI

extension RouteDetailController {
  static func ipSupportBadges(for node: NodeProfile, isEN: Bool) -> [PaxRouteFeatureBadge] {
    guard let exit = node.exitSummary, exit.success else { return [] }
    if exit.testedConfigRevision != 0 && node.configRevision != 0
      && exit.testedConfigRevision != node.configRevision
    {
      return []
    }
    var badges: [PaxRouteFeatureBadge] = []
    switch exit.ipv4Support {
    case "supported":
      badges.append(
        PaxRouteFeatureBadge(
          title: "IPv4", tone: .green,
          tooltip: isEN ? "Verified IPv4 egress support." : "实测支持 IPv4 出站"))
    case "unsupported":
      badges.append(
        PaxRouteFeatureBadge(
          title: isEN ? "No IPv4" : "无 IPv4", tone: .red,
          tooltip: isEN ? "No IPv4 egress detected." : "实测不支持 IPv4 出站"))
    default: break
    }
    switch exit.ipv6Support {
    case "supported":
      badges.append(
        PaxRouteFeatureBadge(
          title: "IPv6", tone: .green,
          tooltip: isEN ? "Verified IPv6 egress support." : "实测支持 IPv6 出站"))
    case "unsupported":
      badges.append(
        PaxRouteFeatureBadge(
          title: isEN ? "No IPv6" : "无 IPv6", tone: .warning,
          tooltip: isEN
            ? "No IPv6 egress detected; fixed-route DNS suppresses AAAA automatically."
            : "实测不支持 IPv6 出站；固定规则已自动过滤 AAAA 防止断连"))
    default: break
    }
    return badges
  }

  static func legacyDualStackHint(for node: NodeProfile, isEN: Bool) -> String? {
    guard let exit = node.exitSummary, exit.success, !exit.ip.isEmpty else { return nil }
    if exit.testedConfigRevision != 0 && node.configRevision != 0
      && exit.testedConfigRevision != node.configRevision
    {
      return nil
    }
    guard exit.ipv4Support.isEmpty && exit.ipv6Support.isEmpty else { return nil }
    return isEN
      ? "Legacy check record without IPv4/IPv6 data. Click “Check Routes” to fill it in."
      : "旧版检测记录，尚未包含 IPv4/IPv6 探测；点击「检测线路」即可自动补全。"
  }

  func tags() -> NSView {
    let row = NSStackView()
    row.spacing = PaxTheme.Spacing.xs
    if let n = store.node(id) {
      row.addArrangedSubview(
        PaxFeatureTag(ProxyRoutePresentation.protocolLabel(n), style: .protocolLabel))
      for badge in Self.ipSupportBadges(
        for: n, isEN: self.interfaceCopy.context.language == .english)
      {
        let tag = PaxFeatureTag(badge.title, tone: badge.tone)
        tag.toolTip = badge.tooltip
        row.addArrangedSubview(tag)
      }
    }
    let p = store.info(id, context: self.interfaceCopy.context)
    if p.cfIP != nil {
      row.addArrangedSubview(PaxFeatureTag("CF", tone: .blue))
    }
    if p.chain != nil {
      row.addArrangedSubview(
        PaxFeatureTag(self.interfaceCopy.text("action.routes.chain_proxy"), tone: .purple))
    }
    if store.isCurrent(id) {
      row.addArrangedSubview(
        PaxFeatureTag(
          self.interfaceCopy.text("dashboard.current_route"), symbol: "checkmark", tone: .blue))
    }
    return row
  }
}
