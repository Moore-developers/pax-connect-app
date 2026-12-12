import AppKit
import PaxCore
import PaxUI

/// Projects both end-to-end route latency (validation) and physical CF edge metrics.
@MainActor enum CFRecordPresentation {
  static func row(
    _ record: CFRecord, currentNetwork: String = "", selected: String, pendingColumn: Int? = nil,
    context: PresentationContext = .chinese
  )
    -> PaxCFRecordTable.Row
  {
    let location = record.location
    let region =
      location.flatMap { value -> String? in
        guard value.errorCode.isEmpty else { return nil }
        return ExitLocationPresentation.region(
          .init(
            ip: record.ip, countryCode: value.countryCode, country: value.country,
            region: value.region, city: value.city, at: value.at ?? Date()))
      } ?? context.text("route_readouts.c9c37a1eba")
    func caption(_ sample: CFSample) -> String {
      let time =
        (record.network != currentNetwork && sample.value > 0
          ? context.text("route_readouts.bc849d9979") : "")
        + MeasurementTimestamp.text(sample.measuredAt)
      return sample.errorCode.isEmpty
        ? time
        : time + context.text("route_readouts.bb62f62a2e")
          + MeasurementTimestamp.text(sample.attemptedAt)
    }
    let routeMatches = record.validationMatches
    let routeValue: Double? =
      routeMatches && record.validation.errorCode.isEmpty && record.validation.value > 0
      ? record.validation.value : nil
    let validationFailed =
      !currentNetwork.isEmpty && record.network == currentNetwork && routeMatches
      && record.validation.attemptedAt != nil && !record.validation.errorCode.isEmpty
    let routeLatencyText: String =
      validationFailed
      ? context.text("cf.workspace.route_failed")
      : (MeasurementFormatting.latency(routeValue)?.text ?? "—")
    let routeLatencyCaption: String =
      validationFailed
      ? ProductErrorPresentation.message(
        ProductError(code: record.validation.errorCode), context: context)
        + " · " + MeasurementTimestamp.text(record.validation.attemptedAt)
      : (routeMatches ? caption(record.validation) : "")
    var values = [
      record.ip,
      routeLatencyText,
      MeasurementFormatting.latency(record.tcp.value > 0 ? record.tcp.value : nil)?.text ?? "—",
      MeasurementFormatting.speed(
        bytesPerSecond: record.download.value > 0 ? record.download.value : nil)?.text ?? "—",
      region,
      "",
    ]
    var captions = [
      record.prefix,
      routeLatencyCaption,
      caption(record.tcp),
      caption(record.download),
      location?.source ?? "",
      "",
    ]
    if let pendingColumn, (1...4).contains(pendingColumn) {
      let previous = values[pendingColumn]
      values[pendingColumn] =
        pendingColumn == 4
        ? context.text("route_readouts.d302f90b09") : context.text("route_readouts.105a9082c3")
      captions[pendingColumn] =
        previous == "—" || (pendingColumn == 4 && location == nil)
        ? context.text("route_readouts.029954b7a5")
        : context.text("route_readouts.4ce1601064") + previous
    }
    return .init(
      id: record.ip, values: values, captions: captions,
      numbers: [
        1: routeValue ?? .infinity,
        2: record.tcp.value > 0 ? record.tcp.value : .infinity,
        3: record.download.value,
      ], failed: validationFailed)
  }
}
