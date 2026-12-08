import Foundation
import Observation

/// Reusable visibility-gated `@Observable` region tracker for AppKit view controllers.
/// While `isVisible == false`, gated regions record only their latest value and defer `apply`
/// until `setVisible(true)`, eliminating hidden-tab CPU and redraw work.
@MainActor
public final class PaxVisibleRegionObserver {
  @MainActor
  private final class Box<Value> {
    var observed: Value?
    var applied: Value?
  }

  public private(set) var isVisible = false
  private var pendingOrder: [String] = []
  private var pendingApplies: [String: @MainActor () -> Void] = [:]

  public init() {}

  public func setVisible(_ visible: Bool) {
    guard isVisible != visible else { return }
    isVisible = visible
    guard visible, !pendingOrder.isEmpty else { return }
    let order = pendingOrder
    let applies = pendingApplies
    pendingOrder.removeAll(keepingCapacity: true)
    pendingApplies.removeAll(keepingCapacity: true)
    for id in order {
      applies[id]?()
    }
  }

  public func observe<Value: Equatable>(
    id: String,
    gated: Bool = true,
    read: @escaping @MainActor () -> Value,
    apply: @escaping @MainActor (Value?, Value) -> Void
  ) {
    let box = Box<Value>()
    run(id: id, gated: gated, box: box, read: read, apply: apply)
  }

  private func run<Value: Equatable>(
    id: String,
    gated: Bool,
    box: Box<Value>,
    read: @escaping @MainActor () -> Value,
    apply: @escaping @MainActor (Value?, Value) -> Void
  ) {
    let previousObserved = box.observed
    let next = withObservationTracking {
      read()
    } onChange: { [weak self] in
      Task { @MainActor [weak self] in
        self?.run(id: id, gated: gated, box: box, read: read, apply: apply)
      }
    }
    box.observed = next
    guard previousObserved != next else { return }
    if !gated || isVisible {
      let previousApplied = box.applied
      box.applied = next
      pendingApplies.removeValue(forKey: id)
      apply(previousApplied, next)
    } else {
      if pendingApplies[id] == nil {
        pendingOrder.append(id)
      }
      pendingApplies[id] = {
        guard let latest = box.observed else { return }
        let previousApplied = box.applied
        guard previousApplied != latest else { return }
        box.applied = latest
        apply(previousApplied, latest)
      }
    }
  }
}
