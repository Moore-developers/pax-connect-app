import AppKit
import ImageIO

/// Downsamples local PNG assets directly via Image I/O so full-resolution bitmaps
/// are never decoded into `Image IO` / `CG Image` backing memory.
enum ImageIODownsampler {
  static func load(url: URL, pointSize: CGFloat, maxPixels: Int = 64) -> NSImage? {
    let sourceOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
    if let source = CGImageSourceCreateWithURL(url as CFURL, sourceOpts as CFDictionary) {
      let thumbOpts: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceShouldCacheImmediately: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: maxPixels,
      ]
      if let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOpts as CFDictionary) {
        let img = NSImage(cgImage: cg, size: NSSize(width: pointSize, height: pointSize))
        img.isTemplate = false
        return img
      }
    }
    guard let raw = NSImage(contentsOf: url) else { return nil }
    raw.isTemplate = false
    return raw
  }
}
