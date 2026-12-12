import AppKit
import CoreGraphics
import PaxCore

/// 后台应用图标引擎：将 LaunchServices / IconServices XPC 与光栅化完全移出主线程，
/// 并持久化至 64×64 (@2x) 预乘 BGRA8888 mmap 图集（二次启动亚微秒零解码命中）。
final class AppIconEngine: @unchecked Sendable {
  private let queue = DispatchQueue(
    label: "com.paxconnect.app-icon-engine", qos: .userInitiated, attributes: .concurrent)
  private let lock = NSLock()
  private var resolved: [String: CGImage] = [:]
  private var missing: Set<String> = []
  private var inflight: [String: [@MainActor @Sendable (NSImage?) -> Void]] = [:]
  private var warmedUp = false
  private let atlas: AppIconAtlas? = AppIconAtlas.defaultPath().map { AppIconAtlas(path: $0) }

  static func cacheKey(id: String, name: String) -> String {
    "\(id)\u{0}\(name)"
  }

  /// 主线程非阻塞快查：先查 L1 内存表 (~50 ns)，再查持久化 mmap 图集 (~0.5 μs)，永不触发 XPC。
  func cachedImage(id: String, name: String) -> NSImage? {
    let key = Self.cacheKey(id: id, name: name)
    lock.lock()
    if let cg = resolved[key] {
      lock.unlock()
      let img = NSImage(cgImage: cg, size: NSSize(width: 32, height: 32))
      img.isTemplate = false
      return img
    }
    lock.unlock()
    if let cg = atlas?.lookup(key: key) {
      lock.lock()
      if resolved.count < 1024 { resolved[key] = cg }
      lock.unlock()
      let img = NSImage(cgImage: cg, size: NSSize(width: 32, height: 32))
      img.isTemplate = false
      return img
    }
    return nil
  }

  func isKnownMissing(id: String, name: String) -> Bool {
    let key = Self.cacheKey(id: id, name: name)
    lock.lock()
    let miss = missing.contains(key)
    lock.unlock()
    return miss
  }

  /// 异步提取应用图标并合并同 key 并发请求；完成后回调到 MainActor。
  func resolveAsync(
    id: String, name: String,
    completion: @escaping @MainActor @Sendable (NSImage?) -> Void
  ) {
    let key = Self.cacheKey(id: id, name: name)
    lock.lock()
    if let cg = resolved[key] {
      lock.unlock()
      let img = NSImage(cgImage: cg, size: NSSize(width: 32, height: 32))
      img.isTemplate = false
      Task { @MainActor in completion(img) }
      return
    }
    if missing.contains(key) {
      lock.unlock()
      Task { @MainActor in completion(nil) }
      return
    }
    if inflight[key] != nil {
      inflight[key]?.append(completion)
      lock.unlock()
      return
    }
    inflight[key] = [completion]
    lock.unlock()

    queue.async { [weak self] in
      guard let self else { return }
      let extracted = Self.extractApplicationBGRA(identity: id, name: name)
      let cg = extracted?.cgImage
      if let extracted {
        self.atlas?.store(key: key, mtime: extracted.mtime, bgra64: extracted.bgra64)
      }
      self.lock.lock()
      if let cg {
        if self.resolved.count >= 1024 {
          self.resolved.removeAll(keepingCapacity: true)
        }
        self.resolved[key] = cg
      } else {
        if self.missing.count >= 1024 {
          self.missing.removeAll(keepingCapacity: true)
        }
        self.missing.insert(key)
      }
      let callbacks = self.inflight.removeValue(forKey: key) ?? []
      self.lock.unlock()

      let image: NSImage? = cg.map {
        let img = NSImage(cgImage: $0, size: NSSize(width: 32, height: 32))
        img.isTemplate = false
        return img
      }
      Task { @MainActor in
        for cb in callbacks { cb(image) }
      }
    }
  }

  /// 后台低优先级预热常见已安装应用，消除首次打开工作台时的冷提取延迟。
  func warmUpInstalledApplicationsIfNeeded() {
    lock.lock()
    if warmedUp {
      lock.unlock()
      return
    }
    warmedUp = true
    lock.unlock()

    DispatchQueue.global(qos: .utility).async { [weak self] in
      guard let self else { return }
      let roots = [
        "/Applications",
        NSHomeDirectory() + "/Applications",
        "/System/Applications",
      ]
      let fm = FileManager.default
      var warmed = 0
      for root in roots {
        guard let items = try? fm.contentsOfDirectory(atPath: root) else { continue }
        for item in items where item.hasSuffix(".app") {
          if warmed >= 96 { return }
          let fullPath = (root as NSString).appendingPathComponent(item)
          let appName = String(item.dropLast(4))
          let bundleID = Bundle(path: fullPath)?.bundleIdentifier
          let pathKey = Self.cacheKey(id: fullPath, name: appName)
          let bundleKey = bundleID.flatMap { $0.isEmpty ? nil : Self.cacheKey(id: $0, name: appName) }
          if let hit = self.atlas?.lookup(key: bundleKey ?? pathKey) {
            self.lock.lock()
            if let bundleKey { self.resolved[bundleKey] = hit }
            self.resolved[pathKey] = hit
            self.lock.unlock()
            warmed += 1
            continue
          }
          guard let extracted = Self.rasterizeBGRA(atPath: fullPath) else { continue }
          if let bundleKey {
            self.atlas?.store(key: bundleKey, mtime: extracted.mtime, bgra64: extracted.bgra64)
          }
          self.atlas?.store(key: pathKey, mtime: extracted.mtime, bgra64: extracted.bgra64)
          self.lock.lock()
          if let bundleKey { self.resolved[bundleKey] = extracted.cgImage }
          self.resolved[pathKey] = extracted.cgImage
          self.lock.unlock()
          warmed += 1
        }
      }
    }
  }

  func trimMemory() {
    lock.lock()
    resolved.removeAll(keepingCapacity: false)
    missing.removeAll(keepingCapacity: false)
    warmedUp = false
    lock.unlock()
  }

  private struct ExtractedIcon {
    let cgImage: CGImage
    let bgra64: Data
    let mtime: Int64
  }

  /// 将任意 NSImage 预解码为 64×64 预乘 BGRA8888 CGImage，消除提交 WindowServer 时的隐式解码与拷贝。
  static func predecodeToBGRA64(_ source: NSImage) -> CGImage? {
    rasterizeNSImageToBGRA(source)?.cgImage
  }

  private static func rasterizeNSImageToBGRA(_ source: NSImage) -> (cgImage: CGImage, data: Data)? {
    let pixelSize = 64
    let byteCount = pixelSize * pixelSize * 4
    var data = Data(count: byteCount)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let bitmapInfo =
      CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
    let ok = data.withUnsafeMutableBytes { raw -> Bool in
      guard let base = raw.baseAddress,
        let ctx = CGContext(
          data: base, width: pixelSize, height: pixelSize, bitsPerComponent: 8,
          bytesPerRow: pixelSize * 4, space: colorSpace, bitmapInfo: bitmapInfo
        )
      else { return false }
      ctx.interpolationQuality = .high
      let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = nsCtx
      source.draw(
        in: NSRect(x: 0, y: 0, width: pixelSize, height: pixelSize),
        from: .zero, operation: .copy, fraction: 1.0
      )
      NSGraphicsContext.restoreGraphicsState()
      return true
    }
    guard ok, let cg = SiteIconAtlasReader.makeCGImage(bgra64: data) else { return nil }
    return (cg, data)
  }

  private static func extractApplicationBGRA(identity: String, name: String) -> ExtractedIcon? {
    let stripped = identity.hasPrefix("process:") ? String(identity.dropFirst(8)) : identity
    var url = recordedApplicationURL(stripped)
    if url == nil, !stripped.isEmpty, !stripped.hasPrefix("/") {
      url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: stripped)
    }
    if url == nil, !name.isEmpty, !name.contains("/"), name != ".", name != ".." {
      let roots = [
        "/Applications", NSHomeDirectory() + "/Applications", "/System/Applications",
        "/System/Applications/Utilities",
      ]
      url = roots.map { URL(fileURLWithPath: $0).appendingPathComponent(name + ".app") }
        .first { FileManager.default.fileExists(atPath: $0.path) }
    }
    guard let url, FileManager.default.fileExists(atPath: url.path) else { return nil }
    return rasterizeBGRA(atPath: url.path)
  }

  private static func rasterizeBGRA(atPath path: String) -> ExtractedIcon? {
    let source = NSWorkspace.shared.icon(forFile: path)
    guard let pair = rasterizeNSImageToBGRA(source) else { return nil }
    let mtime =
      (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date)
      .map { Int64($0.timeIntervalSince1970) } ?? 0
    return ExtractedIcon(cgImage: pair.cgImage, bgra64: pair.data, mtime: mtime)
  }

  static func recordedApplicationURL(_ raw: String) -> URL? {
    let path = raw.hasPrefix("process:") ? String(raw.dropFirst(8)) : raw
    guard path.hasPrefix("/") else { return nil }
    let components = URL(fileURLWithPath: path).pathComponents
    guard let index = components.firstIndex(where: { $0.hasSuffix(".app") }) else { return nil }
    return URL(fileURLWithPath: NSString.path(withComponents: Array(components[...index])))
  }
}
