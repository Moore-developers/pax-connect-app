import PaxCore
import PaxUI

extension RouteWorkbenchStore {
  func path(_ id: String, frontID: String? = nil, context: PresentationContext = .chinese)
    -> [PaxConnectionPath.Node]
  {
    var chain = info(id).chain
    if let frontID { chain?.front = frontID }
    var value = connectionPath(
      ids: chain.map { [$0.front, $0.final] } ?? [id], chained: chain != nil,
      current: isCurrent(id) && isRunning, context: context)
    if chain != nil, let exit = info(id).exitIP {
      value.append(
        .init(
          context.text("route_readouts.4ebb761ac3"),
          address: exit + "\n" + exitRegion(id, context: context), symbol: "globe"))
    }
    return value
  }

  func path(frontID: String, finalID: String, context: PresentationContext = .chinese)
    -> [PaxConnectionPath.Node]
  {
    connectionPath(ids: [frontID, finalID], chained: true, current: false, context: context)
  }

  private func connectionPath(
    ids: [String], chained: Bool, current: Bool, context: PresentationContext = .chinese
  )
    -> [PaxConnectionPath.Node]
  {
    var result = [
      PaxConnectionPath.Node(
        context.text("route_readouts.545aab0d2a"),
        address: routes.map { store in
          guard store.connected else { return context.text("route_readouts.fa7560e583") }
          guard let egress = store.physicalEgress else {
            return context.text("route_readouts.3acaa83343")
          }
          if egress.phase == "loading" { return context.text("route_readouts.3a1abf3422") }
          guard egress.phase == "ready" else { return context.text("route_readouts.c9c37a1eba") }
          return !egress.ipv4.isEmpty
            ? egress.ipv4
            : !egress.ipv6.isEmpty ? egress.ipv6 : context.text("route_readouts.c9c37a1eba")
        } ?? (current ? "192.0.2.10" : context.text("route_readouts.3acaa83343")),
        symbol: "desktopcomputer")
    ]
    for (index, id) in ids.enumerated() {
      guard let n = node(id) else { continue }
      let hopInfo = info(id)
      if let ip = hopInfo.cfIP {
        result.append(
          .init("CF", address: ip, symbol: "cloud", tone: .blue)
        )
      }
      let address: String
      if chained {
        if let exit = hopInfo.exitIP, !exit.isEmpty {
          address = exit
        } else if !n.server.isEmpty {
          address = n.server
        } else {
          address = context.text("route_readouts.c9c37a1eba")
        }
      } else {
        address =
          (hopInfo.exitIP ?? context.text("route_readouts.c9c37a1eba"))
          + (exitRegion(id, context: context).isEmpty
            ? "" : "\n" + exitRegion(id, context: context))
      }
      result.append(
        .init(
          chained ? n.name : context.text("route_readouts.4ebb761ac3"),
          address: address,
          symbol: chained && index == 0 ? "network" : "server.rack",
          tone: chained && index == 0 ? .purple : .neutral))
    }
    return result
  }
}
