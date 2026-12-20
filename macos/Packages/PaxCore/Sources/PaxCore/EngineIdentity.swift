import Foundation

/// Deterministic identity embedded in `pax-engine` (`--engine-identity`) and
/// `Contents/Resources/engine-identity.json`, decoupled from the App marketing version.
public struct EngineIdentity: Codable, Equatable, Sendable {
  public let fingerprint: String
  public let protocolVersion: Int

  enum CodingKeys: String, CodingKey {
    case fingerprint
    case protocolVersion = "protocol"
  }

  public init(fingerprint: String, protocolVersion: Int) {
    self.fingerprint = fingerprint
    self.protocolVersion = protocolVersion
  }
}

/// Three-tier upgrade requirement between an installed LaunchDaemon `pax-engine`
/// and the `pax-engine` carried by the current or staged app bundle.
public enum EngineUpgradeKind: Equatable, Sendable {
  /// Exact same engine fingerprint and protocol; app-only update needs zero sudo.
  case upToDate
  /// Different engine fingerprint, but installed protocol is compatible with target.
  case compatibleUpdate
  /// Missing identity (e.g. legacy 2.0.2 binary) or installed protocol is older.
  case requiredUpgrade
}

public enum EngineCompatibility {
  public static func evaluate(
    installed: EngineIdentity?,
    target: EngineIdentity?
  ) -> EngineUpgradeKind {
    guard let target, !target.fingerprint.isEmpty, target.protocolVersion > 0,
      let installed, !installed.fingerprint.isEmpty, installed.protocolVersion > 0
    else {
      return .requiredUpgrade
    }
    if installed.fingerprint == target.fingerprint
      && installed.protocolVersion == target.protocolVersion
    {
      return .upToDate
    }
    if installed.protocolVersion >= target.protocolVersion {
      return .compatibleUpdate
    }
    return .requiredUpgrade
  }
}
