import Foundation
import PaxClient

public enum CurrentPathBadgeState: Equatable, Sendable {
  case warning, working, success, idle
}

extension ConnectionStore {
  public var currentPathBadgeState: CurrentPathBadgeState {
    let state = currentPathCheck.state
    let cause = currentPathCheck.cause
    let isOffline =
      (state == "waiting_network" && cause != "captive_portal")
      || (state == "inconclusive"
        && ["physical_network_wait", "wifi_disconnected"].contains(cause))
    let isCaptive = state == "waiting_network" && cause == "captive_portal"
    if isOffline || isCaptive { return .warning }
    if state == "passed" || (state == "stale" && cause == "routing_changed") { return .success }
    if state == "checking" || state == "stale" { return .working }
    return .idle
  }

  public var canCheckCurrentPath: Bool {
    connection == .connected && proxyEnabled && status != .starting && currentPathCommand != nil
      && currentPathSupported && !currentPathRequesting && currentPathCheck.state != "checking"
      && currentPathCheck.cause != "device_sleeping"
  }

  public func recheckCurrentPath() async {
    guard canCheckCurrentPath, let currentPathCommand else { return }
    currentPathRequesting = true
    defer { currentPathRequesting = false }
    do {
      _ = try await currentPathCommand(UUID().uuidString)
      currentPathMessage = ""
    } catch { currentPathMessage = ProductErrorPresentation.display(error) }
  }

  public var currentPathSummary: String { currentPathSummary(context: .chinese) }
  public func currentPathSummary(context: PresentationContext) -> String {
    guard connection == .connected else { return context.text("network_controls.3922a28064") }
    guard proxyEnabled else { return context.text("network_controls.29a31f33c0") }
    if currentPathCheck.cause == "device_sleeping" {
      return context.text("network_controls.f116cc9e73")
    }
    switch currentPathCheck.state {
    case "waiting_network":
      switch currentPathCheck.cause {
      case "captive_portal": return context.text("network_controls.captive_portal")
      case "wifi_disconnected": return context.text("network_controls.wifi_disconnected")
      default: return context.text("network_controls.da9fdc1a1e")
      }
    case "checking":
      return currentPathCheck.cause == "network_recovering"
        ? context.text("network_controls.1d0751517f")
        : proxyProgressText(context: context)
    case "passed": return context.text("network_controls.d3db8fb9a0")
    case "failed": return context.text("network_controls.52b005b46c")
    case "stale":
      return currentPathCheck.cause == "routing_changed"
        ? context.text("network_controls.d3db8fb9a0")
        : context.text("network_controls.1d0751517f")
    case "inconclusive":
      switch currentPathCheck.cause {
      case "wifi_disconnected": return context.text("network_controls.wifi_disconnected")
      case "physical_network_wait": return context.text("network_controls.da9fdc1a1e")
      default: return context.text("network_controls.05fd8d8653")
      }
    default: return context.text("network_controls.b63f6d873e")
    }
  }

  public var currentPathVerificationTime: String? { currentPathVerificationTime(context: .chinese) }
  public func currentPathVerificationTime(context: PresentationContext) -> String? {
    guard connection == .connected, proxyEnabled, currentPathCheck.state == "passed",
      let at = currentPathCheck.completedAt
    else { return nil }
    return context.text("network_controls.67dabf54cd") + TrafficFormatting.time(at)
  }
}
