import Foundation

/// 四层统一主域归一器（与 Go `daemon/internal/siteicon/canonical.go` 同口径）：
/// Layer 0: 过滤非合法域名（"仅记录 IP（域名未识别）"、IP 地址、内网）
/// Layer 1: 品牌族后缀匹配（优先于 eTLD+1，解决 *.googleapis.com / *.apple 等私有后缀）
/// Layer 2: 多租户保护（vercel.app / netlify.app / myshopify.com / substack.com）+ 通用 eTLD+1
public enum DomainIconCanonicalizer {
  private static let brandSuffixAliases: [(suffix: String, target: String)] = [
    // 精准细分优先
    ("weixin.qq.com", "weixin.qq.com"),
    ("weixinbridge.com", "weixin.qq.com"),
    ("wx.qlogo.cn", "weixin.qq.com"),
    ("icloud-content.com", "icloud.com"),
    ("icloud.com.cn", "icloud.com"),
    ("icloud.com", "icloud.com"),
    // Tencent / QQ
    ("gtimg.com", "qq.com"),
    ("gtimg.cn", "qq.com"),
    ("qpic.cn", "qq.com"),
    ("qlogo.cn", "qq.com"),
    ("smtcdns.com", "qq.com"),
    ("qq.com.cn", "qq.com"),
    ("qq.com", "qq.com"),
    // Microsoft / Visual Studio
    ("vscode-cdn.net", "visualstudio.com"),
    ("vsassets.io", "visualstudio.com"),
    ("exp-tas.com", "visualstudio.com"),
    ("visualstudio.com", "visualstudio.com"),
    // Google
    ("googleusercontent.com", "google.com"),
    ("googlevideo.com", "google.com"),
    ("googleapis.com", "google.com"),
    ("gstatic.com", "google.com"),
    ("gstatic.cn", "google.com"),
    ("ggpht.com", "google.com"),
    ("gvt1.com", "google.com"),
    ("gvt2.com", "google.com"),
    ("1e100.net", "google.com"),
    ("doubleclick.net", "google.com"),
    ("googletagmanager.com", "google.com"),
    ("google-analytics.com", "google.com"),
    ("googleadservices.com", "google.com"),
    ("googlesyndication.com", "google.com"),
    ("googlezip.net", "google.com"),
    ("run.app", "google.com"),
    ("google.cn", "google.com"),
    ("google.ru", "google.com"),
    // GitHub
    ("githubusercontent.com", "github.com"),
    ("githubassets.com", "github.com"),
    ("githubcopilot.com", "github.com"),
    ("github.io", "github.com"),
    // Apple
    ("apple-cloudkit.com", "apple.com"),
    ("apple-dns.net", "apple.com"),
    ("cdn-apple.com", "apple.com"),
    ("mzstatic.com", "apple.com"),
    ("aaplimg.com", "apple.com"),
    ("apple.com", "apple.com"),
    // OpenAI
    ("oaiusercontent.com", "openai.com"),
    ("oaistatic.com", "openai.com"),
    ("chatgpt.com", "openai.com"),
    // Cloudflare
    ("cloudflare-ech.com", "cloudflare.com"),
    ("cloudflare-dns.com", "cloudflare.com"),
    ("cloudflareinsights.com", "cloudflare.com"),
    ("cloudflareclient.com", "cloudflare.com"),
    ("pages.dev", "cloudflare.com"),
    ("workers.dev", "cloudflare.com"),
    // ByteDance / Doubao
    ("zijieapi.com", "doubao.com"),
    ("byteimg.com", "doubao.com"),
    ("ibytedtos.com", "doubao.com"),
    // X / Twitter, Sogou, Neo & Stripe
    ("twimg.com", "x.com"),
    ("twitter.com", "x.com"),
    ("sogoucdn.com", "sogou.com"),
    ("in-neo.cn", "in-neo.com"),
    ("stripe.network", "stripe.com"),
  ]

  private static let multiTenantSuffixes: [String] = [
    "vercel.app",
    "netlify.app",
    "myshopify.com",
    "substack.com",
  ]

  private static let twoPartTLDs: Set<String> = [
    "com.cn", "net.cn", "org.cn", "gov.cn", "edu.cn",
    "co.uk", "org.uk", "ac.uk", "co.jp", "ne.jp", "or.jp",
    "com.hk", "com.tw", "com.sg", "com.au", "com.br", "co.kr",
  ]

  /// 返回规范化后的主域名；若为非合法域名（如中文占位、含空格、IP 地址、无点号）返回 nil。
  public static func canonicalDomain(for raw: String) -> String? {
    var host = raw.lowercased()
    while host.hasSuffix(".") { host.removeLast() }
    guard !host.isEmpty, host.count <= 253, host.contains(".") else { return nil }

    var allDigitsAndDots = true
    for b in host.utf8 {
      let isAlpha = (b >= 97 && b <= 122)
      let isDigit = (b >= 48 && b <= 57)
      let isHyphen = (b == 45)
      let isDot = (b == 46)
      if !(isAlpha || isDigit || isHyphen || isDot) {
        return nil
      }
      if isAlpha || isHyphen {
        allDigitsAndDots = false
      }
    }
    if allDigitsAndDots { return nil }

    // Layer 1: 品牌族后缀匹配
    for rule in brandSuffixAliases {
      if host == rule.suffix || host.hasSuffix("." + rule.suffix) {
        return rule.target
      }
    }
    if host.hasSuffix(".apple") {
      return "apple.com"
    }

    // Layer 2: 多租户平台保护
    for mt in multiTenantSuffixes {
      let suffix = "." + mt
      if host.hasSuffix(suffix) {
        let prefix = host.dropLast(suffix.count)
        if let dot = prefix.lastIndex(of: ".") {
          return String(prefix[prefix.index(after: dot)...]) + suffix
        }
        return host
      }
    }

    let parts = host.split(separator: ".")
    guard parts.count >= 2 else { return nil }
    let last2 = "\(parts[parts.count - 2]).\(parts[parts.count - 1])"
    if parts.count >= 3 && twoPartTLDs.contains(last2) {
      return "\(parts[parts.count - 3]).\(last2)"
    }
    return last2
  }
}
