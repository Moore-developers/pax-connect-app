import Foundation

/// Reusable equality-guarded assignment for `@Observable` stores so unchanged snapshot fields
/// never emit spurious observation notifications.
@inline(__always)
func setIf<T: Equatable>(_ target: inout T, _ value: T) {
  if target != value { target = value }
}
