import Foundation
import PaxCore
import PaxUI

enum DashboardTrafficProjection {
  static let hourCount = 12
  /// Only the overview axis uses whole byte units; hourly values and tooltip precision are unchanged.
  static func axisByteLabel(_ megabytes: Double) -> String {
    let bytes = megabytes * 1_000_000
    let units: [(scale: Double, name: String)] = [
      (1_000_000_000_000_000_000, "EB"), (1_000_000_000_000_000, "PB"),
      (1_000_000_000_000, "TB"), (1_000_000_000, "GB"), (1_000_000, "MB"), (1_000, "KB"),
    ]
    let unit = units.first { bytes >= $0.scale } ?? (scale: 1, name: "B")
    let rounded = Int((bytes / unit.scale).rounded(.toNearestOrEven))
    return "\(rounded) \(unit.name)"
  }

  /// 「今日流量」卡。`snapshot` 是 `Snapshot.today_traffic`（大数与占比），`page` 是今日窗口的
  /// 趋势点；`trendPage` 仅在凌晨提供跨日趋势。`page == nil` 表示尚未读到；`failed` 表示读取失败。
  static func card(
    snapshot: TrafficSnapshot?, page: TrafficPage?, trendPage: TrafficPage? = nil,
    precomputedHourly: [PaxChartSample]? = nil,
    failed: Bool = false, now: Date,
    calendar: Calendar = .current, context: PresentationContext = .chinese
  ) -> PaxTodayTrafficModel {
    var model = PaxTodayTrafficModel()
    // 大数与「截至」优先取今日窗口读到的合计（与流量页同源，代理关闭时仍是本地历史）；
    // 占比取 `Snapshot.today_traffic` 的三项去向。
    let measured = page.flatMap { $0.history.revision > 0 ? $0 : nil }
    let hourly =
      precomputedHourly
      ?? hours(page: trendPage ?? page, now: now, calendar: calendar, context: context)
    let hasStats = page?.trend.contains { !$0.gap } == true
    // 缺统计显示「—」（模型默认值），不把没读到的数据写成 0 流量。
    if let measured {
      if hasStats || measured.upload + measured.download > 0 {
        model.upload = TrafficFormatting.bytes(measured.upload)
        model.download = TrafficFormatting.bytes(measured.download)
      }
    } else if let snapshot {
      let total = snapshot.uploadBytes + snapshot.downloadBytes
      if snapshot.collectionState == "collecting" || total > 0 {
        model.upload = TrafficFormatting.bytes(snapshot.uploadBytes)
        model.download = TrafficFormatting.bytes(snapshot.downloadBytes)
      }
    }
    let asOf = snapshot?.asOf ?? measured.map(\.asOf)
    model.asOf =
      asOf.map {
        context.text("dashboard_value.as_of") + DashboardFormat.clock($0, calendar: calendar)
      } ?? ""
    if let snapshot {
      model.shares = [snapshot.proxiedBytes, snapshot.directBytes, snapshot.unclassifiedBytes].map {
        Double($0)
      }
      if model.shares.reduce(0, +) == 0 {
        model.shareEmpty =
          snapshot.collectionState == "collecting"
          ? context.text("dashboard_value.no_traffic")
          : context.text("dashboard_value.directions_missing")
      }
    } else {
      model.shareEmpty = context.text("dashboard_value.stats_unread")
    }
    model.hourly = hourly
    if !hourly.contains(where: { !$0.values.isEmpty }) {
      model.hourly = []
      model.hourlyNote =
        failed
        ? context.text("dashboard_value.stats_unavailable")
        : page == nil
          ? context.text("dashboard_value.stats_loading")
          : context.text("dashboard_value.stats_missing")
    }
    return model
  }

  /// 当前小时及之前11个完整小时；用绝对时间分桶，跨日和夏令时重复小时不会混到同一根柱。
  static func hours(
    page: TrafficPage?, now: Date, calendar: Calendar, context: PresentationContext = .chinese
  ) -> [PaxChartSample] {
    guard let page, let current = calendar.dateInterval(of: .hour, for: now)?.start else {
      return []
    }
    let start = current.addingTimeInterval(-Double(hourCount - 1) * 3600)
    var upload = [UInt64](repeating: 0, count: hourCount)
    var download = upload
    var seen = [Bool](repeating: false, count: hourCount)
    for point in page.trend where !point.gap && point.at >= start && point.at <= now {
      let hour = Int(point.at.timeIntervalSince(start) / 3600)
      upload[hour] += point.upload
      download[hour] += point.download
      seen[hour] = true
    }
    return (0..<hourCount).map { hour in
      let at = start.addingTimeInterval(Double(hour) * 3600)
      let label = DashboardFormat.clock(at, calendar: calendar)
      let time = TrafficFormatting.hourReadout(at, calendar: calendar)
      guard seen[hour] else {
        var gap = PaxChartSample(label, values: [], at: at)
        gap.readout = [time, context.text("dashboard_value.missing_sample")]
        return gap
      }
      var sample = PaxChartSample(
        label, values: [Double(upload[hour]) / 1_000_000, Double(download[hour]) / 1_000_000],
        at: at)
      sample.amountLabel = TrafficFormatting.bytes(upload[hour] + download[hour])
      sample.readout = [
        time, context.text("dashboard_value.upload_prefix") + TrafficFormatting.bytes(upload[hour]),
        context.text("dashboard_value.download_prefix") + TrafficFormatting.bytes(download[hour]),
        context.text("dashboard_value.total_prefix")
          + TrafficFormatting.bytes(upload[hour] + download[hour]),
      ]
      return sample
    }
  }

  /// 将字节数拆分为紧排数值与单位（严格锁定 KB / MB / GB，永不出现 B；高敏精度便于感知实时增量）。
  static func splitBytes(_ bytes: UInt64) -> (value: String, unit: String) {
    if bytes >= 1_000_000_000 {
      let gb = Double(bytes) / 1_000_000_000
      return (String(format: gb < 10 ? "%.3f" : "%.2f", gb), "GB")
    }
    if bytes >= 1_000_000 {
      let mb = Double(bytes) / 1_000_000
      return (String(format: "%.2f", mb), "MB")
    }
    if bytes == 0 {
      return ("0", "KB")
    }
    let kb = Double(bytes) / 1_000
    let text = kb < 10 ? String(format: "%.1f", max(0.1, kb)) : String(format: "%.0f", kb)
    return (text, "KB")
  }

  /// 将字节/秒格式化为速率数值与单位（严格锁定 KB/s · MB/s · GB/s，永不出现 B/s）。
  static func splitRate(_ bytesPerSec: Double) -> (value: String, unit: String) {
    let bps = max(0, bytesPerSec)
    if bps >= 1_000_000_000 {
      return (String(format: "%.2f", bps / 1_000_000_000), "GB/s")
    }
    if bps >= 1_000_000 {
      return (String(format: "%.2f", bps / 1_000_000), "MB/s")
    }
    if bps <= 0 {
      return ("0", "KB/s")
    }
    let kbps = bps / 1_000
    if kbps < 0.1 {
      return ("0.1", "KB/s")
    }
    if kbps < 10 {
      return (String(format: "%.1f", kbps), "KB/s")
    }
    return (String(format: "%.0f", kbps), "KB/s")
  }

  static func rateScaleLabel(_ bytesPerSec: Double) -> String {
    let pair = splitRate(bytesPerSec)
    return "\(pair.value) \(pair.unit)"
  }

  /// 概览右上「上传 / 下载」实时速率小卡投影（右上角展示峰值，波形按最近 24s 窗口自适应缩放）。
  static func speedCard(
    title: String, currentBps: Double, peakBps: Double = 0, history: [Double], active: Bool,
    context: PresentationContext = .chinese
  ) -> PaxLiveSpeedModel {
    let effectiveBps = active ? currentBps : 0
    let pair = splitRate(effectiveBps)
    let windowMax = max(history.max() ?? 0, effectiveBps)
    let rawPeak = max(peakBps, windowMax)
    let scaleMax = max(1_000, windowMax * 1.2)
    // Square-root compression keeps KB/s background activity visibly alive after MB/s spikes.
    let normalized = history.map { sample -> Double in
      let ratio = min(1.0, max(0.0, sample / scaleMax))
      return ratio > 0 ? sqrt(ratio) : 0
    }
    let peakPrefix = context.language == .english ? "Peak " : "峰值 "
    return PaxLiveSpeedModel(
      title: title, value: pair.value, unit: pair.unit,
      peakLabel: active && rawPeak >= 1 ? (peakPrefix + rateScaleLabel(rawPeak)) : "",
      midLabel: "",
      samples: normalized, active: active)
  }

  /// 概览右下「总流量与去向」卡投影（代理蓝 / 直连绿 / 阻断红）。
  static func totalCard(
    snapshot: TrafficSnapshot?, todayPage: TrafficPage?,
    directToday: (
      upload: UInt64, download: UInt64, proxied: UInt64, direct: UInt64, blocked: UInt64
    )? = nil,
    monthTotals: (
      upload: UInt64, download: UInt64, proxied: UInt64, direct: UInt64, blocked: UInt64
    )?,
    range: PaxTotalTrafficRange, activeFilter: PaxTotalTrafficFilter,
    proxyRunning: Bool = true,
    context: PresentationContext = .chinese
  ) -> PaxTotalTrafficModel {
    let isEN = context.language == .english
    let blockUnit = isEN ? "" : "次"
    let hint = proxyRunning ? "" : (isEN ? "Proxy off · Recorded" : "代理已关（已记录累计）")
    if range == .month {
      guard let m = monthTotals else {
        // 绝不在本月尚未读回时拿今日数据冒充本月！
        return PaxTotalTrafficModel(
          totalValue: "…", blockedValue: "—", blockedUnit: "",
          hasData: false, range: .month, activeFilter: activeFilter,
          proxyRunning: proxyRunning, statusHint: hint)
      }
      return buildTotalModel(
        upload: m.upload, download: m.download, proxied: m.proxied, direct: m.direct,
        blocked: m.blocked, hasData: m.upload + m.download > 0 || m.blocked > 0,
        range: .month, activeFilter: activeFilter, blockUnit: blockUnit,
        proxyRunning: proxyRunning, statusHint: hint)
    }
    let measured = todayPage.flatMap { $0.history.revision > 0 ? $0 : nil }
    let up = max(directToday?.upload ?? 0, max(measured?.upload ?? 0, snapshot?.uploadBytes ?? 0))
    let dn = max(
      directToday?.download ?? 0, max(measured?.download ?? 0, snapshot?.downloadBytes ?? 0))
    let proxied = max(directToday?.proxied ?? 0, snapshot?.proxiedBytes ?? 0)
    let direct = max(directToday?.direct ?? 0, snapshot?.directBytes ?? 0)
    let blocked = max(directToday?.blocked ?? 0, snapshot?.blockedCount ?? 0)
    let hasData =
      up + dn > 0 || blocked > 0 || snapshot?.collectionState == "collecting"
    return buildTotalModel(
      upload: up, download: dn, proxied: proxied, direct: direct,
      blocked: blocked, hasData: hasData, range: range, activeFilter: activeFilter,
      blockUnit: blockUnit, proxyRunning: proxyRunning, statusHint: hint)
  }

  private static func buildTotalModel(
    upload: UInt64, download: UInt64, proxied: UInt64, direct: UInt64, blocked: UInt64,
    hasData: Bool, range: PaxTotalTrafficRange, activeFilter: PaxTotalTrafficFilter,
    blockUnit: String, proxyRunning: Bool, statusHint: String
  ) -> PaxTotalTrafficModel {
    guard hasData else {
      return PaxTotalTrafficModel(
        blockedValue: "0", blockedUnit: blockUnit, hasData: false, range: range,
        activeFilter: activeFilter, proxyRunning: proxyRunning, statusHint: statusHint)
    }
    let total = upload + download
    let t = splitBytes(total)
    let u = splitBytes(upload)
    let d = splitBytes(download)
    let p = splitBytes(proxied)
    let dir = splitBytes(direct)
    // 代理与直连按真实字节占比加满 100%；阻断为独立拦截次数，不伪造字节占比。
    let pdTotal = proxied + direct
    let proxyPct: Int
    let directPct: Int
    if pdTotal > 0 {
      proxyPct = Int((Double(proxied) / Double(pdTotal) * 100.0).rounded())
      directPct = max(0, 100 - proxyPct)
    } else {
      proxyPct = 0
      directPct = 0
    }
    return PaxTotalTrafficModel(
      totalValue: t.value, totalUnit: t.unit,
      uploadValue: u.value, uploadUnit: u.unit,
      downloadValue: d.value, downloadUnit: d.unit,
      proxyValue: p.value, proxyUnit: p.unit, proxyPercent: proxyPct,
      directValue: dir.value, directUnit: dir.unit, directPercent: directPct,
      blockedValue: "\(blocked)", blockedUnit: blockUnit, blockedPercent: 0,
      hasData: true, range: range, activeFilter: activeFilter,
      proxyRunning: proxyRunning, statusHint: statusHint)
  }
}
