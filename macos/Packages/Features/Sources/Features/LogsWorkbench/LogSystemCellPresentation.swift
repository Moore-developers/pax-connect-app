import AppKit
import PaxCore
import PaxUI

/// System includes non-user-app connections as well as product events.
func logSystemCellText(_ record: LogRecord, column: Int, context: PresentationContext = .chinese)
  -> String
{
  switch column {
  case 0:
    return record.lastAt.map(TrafficFormatting.logDate) ?? context.text("session_limits.7450cc5b16")
  case 1:
    return record.flow.map {
      FlowPresentation.application($0, context: context) + " → "
        + FlowPresentation.target($0, context: context)
    }
      ?? record.systemEvent.map { ProductTextPresentation.eventName($0, context: context) }
      ?? ProductTextPresentation.recordTitle(record, context: context)
  default:
    return record.flow.map { FlowPresentation.actualConnection($0, context: context) }
      ?? (!record.operationFrom.isEmpty && !record.operationTo.isEmpty
        ? record.operationFrom + " → " + record.operationTo : "—")
  }
}

extension LogsWorkbenchViewController {
  func cell(_ id: String, column: Int) -> NSView? {
    if let record = store.record(for: id) {
      let flow = record.flow
      let context = interfaceCopy.context
      if column == 0 {
        let date = record.lastAt
        let full = date.map(TrafficFormatting.logDate) ?? context.text("session_limits.7450cc5b16")
        let label = compactLabel(
          (context.language == .english ? date.map(TrafficFormatting.logDateWithoutYear) : nil)
            ?? full)
        label.toolTip = full
        return label
      }
      if store.dimension == .system {
        return column == 2
          ? statusLabel(record)
          : compactLabel(logSystemCellText(record, column: column, context: interfaceCopy.context))
      }

      switch column {
      case 1:
        return compactLabel(store.recordIdentity(record, context: interfaceCopy.context))
      case 2: return statusLabel(record)
      case 3:
        return compactLabel(
          flow.map { FlowPresentation.actualConnection($0, context: interfaceCopy.context) } ?? "—")
      case 4:
        let text = TrafficFormatting.milliseconds(flow.flatMap(TrafficFormatting.responseLatency))
        let label = compactLabel(
          text
            + (flow?.purpose == "dns" && text != "—"
              ? self.interfaceCopy.text("interface_detail.21bf143e09") : ""))
        label.alignment = .center
        label.toolTip =
          flow.map { FlowPresentation.latencyReason($0, context: interfaceCopy.context) }
          ?? self.interfaceCopy.text("interface_detail.2746d99580")
        return label
      default:
        let cell = LogTransferCellView()
        cell.update(record: record, context: context)
        return cell
      }
    }
    guard let event = store.events.first(where: { $0.id == id }) else { return nil }
    if column == 0 { return compactLabel(event.time) }
    switch column {
    case 1:
      return compactLabel(
        store.eventIdentity(event, context: interfaceCopy.context))
    case 2: return PaxText.label(event.title, wrapping: true)
    case 3: return PaxText.label(event.route, secondary: true)
    default: return PaxText.label("—", secondary: true)
    }
  }
  func transferCellKey(_ id: String) -> [String] {
    guard let metrics = store.record(for: id)?.metrics else {
      return []
    }
    return [
      metrics.bytesState, String(metrics.upload), String(metrics.download),
      TrafficFormatting.connectionMetricsNote(metrics, context: self.interfaceCopy.context),
    ]
  }
  private func statusLabel(_ record: LogRecord) -> NSTextField {
    let label = compactLabel(
      FlowPresentation.recordedStatus(
        record.flow,
        fallback: ProductTextPresentation.recordTitle(record, context: interfaceCopy.context),
        context: interfaceCopy.context))
    let flow = record.flow
    label.textColor =
      flow?.direction == "blocked" || flow?.failure == "rule_rejected" || flow?.stateUnknown == true
      ? PaxTheme.Logs.warningText
      : record.level == .error
        ? PaxTheme.Logs.errorText
        : record.level == .warning ? PaxTheme.Logs.warningText : PaxTheme.Color.text
    return label
  }
  private func compactLabel(_ value: String) -> NSTextField {
    let label = PaxText.label(value, font: PaxTheme.Typography.caption())
    label.lineBreakMode = .byTruncatingTail
    label.maximumNumberOfLines = 1
    label.toolTip = value
    return label
  }

  /// Zero-allocation in-place update for recycled event/system table cells.
  func updateEventCell(_ existing: NSView, id: String, column: Int) -> Bool {
    guard let record = store.record(for: id) else { return false }
    let context = interfaceCopy.context
    if store.dimension != .system && column == 5 {
      guard let transferCell = existing as? LogTransferCellView else { return false }
      transferCell.update(record: record, context: context)
      return true
    }
    guard let label = existing as? NSTextField else { return false }
    let text: String
    var tip: String?
    var color: NSColor = PaxTheme.Color.text
    if column == 0 {
      let date = record.lastAt
      let full = date.map(TrafficFormatting.logDate) ?? context.text("session_limits.7450cc5b16")
      text =
        (context.language == .english ? date.map(TrafficFormatting.logDateWithoutYear) : nil)
        ?? full
      tip = full
    } else if store.dimension == .system {
      if column == 2 {
        text = FlowPresentation.recordedStatus(
          record.flow,
          fallback: ProductTextPresentation.recordTitle(record, context: context),
          context: context)
        tip = text
        color = statusColor(record)
      } else {
        text = logSystemCellText(record, column: column, context: context)
        tip = text
      }
    } else {
      let flow = record.flow
      switch column {
      case 1:
        text = store.recordIdentity(record, context: context)
        tip = text
      case 2:
        text = FlowPresentation.recordedStatus(
          flow,
          fallback: ProductTextPresentation.recordTitle(record, context: context),
          context: context)
        tip = text
        color = statusColor(record)
      case 3:
        text = flow.map { FlowPresentation.actualConnection($0, context: context) } ?? "—"
        tip = text
      case 4:
        let ms = TrafficFormatting.milliseconds(flow.flatMap(TrafficFormatting.responseLatency))
        text =
          ms
          + (flow?.purpose == "dns" && ms != "—"
            ? self.interfaceCopy.text("interface_detail.21bf143e09") : "")
        tip =
          flow.map { FlowPresentation.latencyReason($0, context: context) }
          ?? self.interfaceCopy.text("interface_detail.2746d99580")
      default:
        return false
      }
    }
    if label.stringValue != text { label.stringValue = text }
    if label.toolTip != tip { label.toolTip = tip }
    if label.textColor != color { label.textColor = color }
    return true
  }

  private func statusColor(_ record: LogRecord) -> NSColor {
    let flow = record.flow
    return flow?.direction == "blocked" || flow?.failure == "rule_rejected"
      || flow?.stateUnknown == true
      ? PaxTheme.Logs.warningText
      : record.level == .error
        ? PaxTheme.Logs.errorText
        : record.level == .warning ? PaxTheme.Logs.warningText : PaxTheme.Color.text
  }
}

/// Reusable transfer column view that toggles between transfer metrics and "—" without view rebuilds.
@MainActor
private final class LogTransferCellView: NSView {
  private var transferView: NSView?
  private var dashLabel: NSTextField?
  override var isFlipped: Bool { true }
  func update(record: LogRecord, context: PresentationContext) {
    let metrics = record.metrics
    guard ["complete", "partial"].contains(metrics.bytesState) else {
      transferView?.isHidden = true
      if dashLabel == nil {
        let label = PaxText.label("—", font: PaxTheme.Typography.caption())
        label.alignment = .center
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.toolTip = "—"
        addSubview(label)
        dashLabel = label
        needsLayout = true
      }
      dashLabel?.isHidden = false
      return
    }
    dashLabel?.isHidden = true
    let upload = TrafficFormatting.bytes(metrics.upload)
    let download = TrafficFormatting.bytes(metrics.download)
    let note = TrafficFormatting.connectionMetricsNote(metrics, context: context)
    let readout = context.text("traffic.transfer_readout", ["up": upload, "down": download])
    if let existing = transferView {
      existing.isHidden = false
      _ = PaxTrafficCells.updateTransfer(
        existing, uploadText: upload, downloadText: download,
        upload: Double(metrics.upload), download: Double(metrics.download),
        tooltip: nil, note: note, accessibilityReadout: readout)
    } else {
      let view = PaxTrafficCells.transfer(
        uploadText: upload, downloadText: download,
        upload: Double(metrics.upload), download: Double(metrics.download),
        note: note, accessibilityReadout: readout,
        stacksWhenNarrow: context.language == .english)
      addSubview(view)
      transferView = view
      needsLayout = true
    }
  }
  override func layout() {
    super.layout()
    transferView?.frame = bounds
    if let dash = dashLabel {
      let h = dash.intrinsicContentSize.height
      dash.frame = NSRect(x: 0, y: (bounds.height - h) / 2, width: bounds.width, height: h)
    }
  }
}
