import Foundation

/// Translates Cloudflare IATA 3-letter POP codes (e.g. `EWR`, `LAX`, `NRT`)
/// into human-readable city names while keeping raw codes for hover tooltips.
public enum CloudflareEdgeCatalog {
  private struct Entry {
    let zhShort: String
    let zhFull: String
    let enShort: String
    let enFull: String
  }

  private static let entries: [String: Entry] = [
    // North America — US West / Mountain / Central / East
    "LAX": .init(zhShort: "洛杉矶", zhFull: "美国洛杉矶", enShort: "Los Angeles", enFull: "Los Angeles, US"),
    "SJC": .init(zhShort: "圣何塞", zhFull: "美国圣何塞", enShort: "San Jose", enFull: "San Jose, US"),
    "SFO": .init(zhShort: "旧金山", zhFull: "美国旧金山", enShort: "San Francisco", enFull: "San Francisco, US"),
    "SEA": .init(zhShort: "西雅图", zhFull: "美国西雅图", enShort: "Seattle", enFull: "Seattle, US"),
    "PDX": .init(zhShort: "波特兰", zhFull: "美国波特兰", enShort: "Portland", enFull: "Portland, US"),
    "PHX": .init(zhShort: "凤凰城", zhFull: "美国凤凰城", enShort: "Phoenix", enFull: "Phoenix, US"),
    "LAS": .init(zhShort: "拉斯维加斯", zhFull: "美国拉斯维加斯", enShort: "Las Vegas", enFull: "Las Vegas, US"),
    "DEN": .init(zhShort: "丹佛", zhFull: "美国丹佛", enShort: "Denver", enFull: "Denver, US"),
    "SLC": .init(zhShort: "盐湖城", zhFull: "美国盐湖城", enShort: "Salt Lake", enFull: "Salt Lake City, US"),
    "DFW": .init(zhShort: "达拉斯", zhFull: "美国达拉斯", enShort: "Dallas", enFull: "Dallas, US"),
    "IAH": .init(zhShort: "休斯顿", zhFull: "美国休斯顿", enShort: "Houston", enFull: "Houston, US"),
    "ORD": .init(zhShort: "芝加哥", zhFull: "美国芝加哥", enShort: "Chicago", enFull: "Chicago, US"),
    "MSP": .init(zhShort: "明尼阿波利斯", zhFull: "美国明尼阿波利斯", enShort: "Minneapolis", enFull: "Minneapolis, US"),
    "EWR": .init(zhShort: "纽约", zhFull: "美国纽瓦克 / 纽约", enShort: "Newark", enFull: "Newark / NY, US"),
    "JFK": .init(zhShort: "纽约", zhFull: "美国纽约", enShort: "New York", enFull: "New York, US"),
    "BOS": .init(zhShort: "波士顿", zhFull: "美国波士顿", enShort: "Boston", enFull: "Boston, US"),
    "IAD": .init(zhShort: "华盛顿", zhFull: "美国阿什本 / 华盛顿", enShort: "Ashburn", enFull: "Ashburn, US"),
    "ATL": .init(zhShort: "亚特兰大", zhFull: "美国亚特兰大", enShort: "Atlanta", enFull: "Atlanta, US"),
    "MIA": .init(zhShort: "迈阿密", zhFull: "美国迈阿密", enShort: "Miami", enFull: "Miami, US"),
    "CLT": .init(zhShort: "夏洛特", zhFull: "美国夏洛特", enShort: "Charlotte", enFull: "Charlotte, US"),
    "PHL": .init(zhShort: "费城", zhFull: "美国费城", enShort: "Philadelphia", enFull: "Philadelphia, US"),
    "DTW": .init(zhShort: "底特律", zhFull: "美国底特律", enShort: "Detroit", enFull: "Detroit, US"),
    "HNL": .init(zhShort: "檀香山", zhFull: "美国檀香山", enShort: "Honolulu", enFull: "Honolulu, US"),
    "YVR": .init(zhShort: "温哥华", zhFull: "加拿大温哥华", enShort: "Vancouver", enFull: "Vancouver, CA"),
    "YYZ": .init(zhShort: "多伦多", zhFull: "加拿大多伦多", enShort: "Toronto", enFull: "Toronto, CA"),
    "YUL": .init(zhShort: "蒙特利尔", zhFull: "加拿大蒙特利尔", enShort: "Montreal", enFull: "Montreal, CA"),
    "MEX": .init(zhShort: "墨西哥城", zhFull: "墨西哥城", enShort: "Mexico City", enFull: "Mexico City, MX"),

    // Asia-Pacific
    "HKG": .init(zhShort: "香港", zhFull: "中国香港", enShort: "Hong Kong", enFull: "Hong Kong"),
    "MFM": .init(zhShort: "澳门", zhFull: "中国澳门", enShort: "Macau", enFull: "Macau"),
    "TPE": .init(zhShort: "台北", zhFull: "中国台北", enShort: "Taipei", enFull: "Taipei"),
    "KHH": .init(zhShort: "高雄", zhFull: "中国高雄", enShort: "Kaohsiung", enFull: "Kaohsiung"),
    "NRT": .init(zhShort: "东京", zhFull: "日本东京", enShort: "Tokyo", enFull: "Tokyo, JP"),
    "HND": .init(zhShort: "东京", zhFull: "日本东京", enShort: "Tokyo", enFull: "Tokyo, JP"),
    "KIX": .init(zhShort: "大阪", zhFull: "日本大阪", enShort: "Osaka", enFull: "Osaka, JP"),
    "FUK": .init(zhShort: "福冈", zhFull: "日本福冈", enShort: "Fukuoka", enFull: "Fukuoka, JP"),
    "OKA": .init(zhShort: "冲绳", zhFull: "日本冲绳", enShort: "Okinawa", enFull: "Okinawa, JP"),
    "ICN": .init(zhShort: "首尔", zhFull: "韩国首尔", enShort: "Seoul", enFull: "Seoul, KR"),
    "SIN": .init(zhShort: "新加坡", zhFull: "新加坡", enShort: "Singapore", enFull: "Singapore"),
    "KUL": .init(zhShort: "吉隆坡", zhFull: "马来西亚吉隆坡", enShort: "Kuala Lumpur", enFull: "Kuala Lumpur, MY"),
    "BKK": .init(zhShort: "曼谷", zhFull: "泰国曼谷", enShort: "Bangkok", enFull: "Bangkok, TH"),
    "MNL": .init(zhShort: "马尼拉", zhFull: "菲律宾马尼拉", enShort: "Manila", enFull: "Manila, PH"),
    "CGK": .init(zhShort: "雅加达", zhFull: "印尼雅加达", enShort: "Jakarta", enFull: "Jakarta, ID"),
    "SGN": .init(zhShort: "胡志明", zhFull: "越南胡志明市", enShort: "Ho Chi Minh", enFull: "Ho Chi Minh City, VN"),
    "HAN": .init(zhShort: "河内", zhFull: "越南河内", enShort: "Hanoi", enFull: "Hanoi, VN"),
    "BOM": .init(zhShort: "孟买", zhFull: "印度孟买", enShort: "Mumbai", enFull: "Mumbai, IN"),
    "DEL": .init(zhShort: "德里", zhFull: "印度新德里", enShort: "Delhi", enFull: "New Delhi, IN"),
    "BLR": .init(zhShort: "班加罗尔", zhFull: "印度班加罗尔", enShort: "Bengaluru", enFull: "Bengaluru, IN"),
    "SYD": .init(zhShort: "悉尼", zhFull: "澳大利亚悉尼", enShort: "Sydney", enFull: "Sydney, AU"),
    "MEL": .init(zhShort: "墨尔本", zhFull: "澳大利亚墨尔本", enShort: "Melbourne", enFull: "Melbourne, AU"),
    "BNE": .init(zhShort: "布里斯班", zhFull: "澳大利亚布里斯班", enShort: "Brisbane", enFull: "Brisbane, AU"),
    "AKL": .init(zhShort: "奥克兰", zhFull: "新西兰奥克兰", enShort: "Auckland", enFull: "Auckland, NZ"),

    // Europe
    "LHR": .init(zhShort: "伦敦", zhFull: "英国伦敦", enShort: "London", enFull: "London, UK"),
    "MAN": .init(zhShort: "曼彻斯特", zhFull: "英国曼彻斯特", enShort: "Manchester", enFull: "Manchester, UK"),
    "FRA": .init(zhShort: "法兰克福", zhFull: "德国法兰克福", enShort: "Frankfurt", enFull: "Frankfurt, DE"),
    "MUC": .init(zhShort: "慕尼黑", zhFull: "德国慕尼黑", enShort: "Munich", enFull: "Munich, DE"),
    "DUS": .init(zhShort: "杜塞尔多夫", zhFull: "德国杜塞尔多夫", enShort: "Dusseldorf", enFull: "Dusseldorf, DE"),
    "HAM": .init(zhShort: "汉堡", zhFull: "德国汉堡", enShort: "Hamburg", enFull: "Hamburg, DE"),
    "AMS": .init(zhShort: "阿姆斯特丹", zhFull: "荷兰阿姆斯特丹", enShort: "Amsterdam", enFull: "Amsterdam, NL"),
    "CDG": .init(zhShort: "巴黎", zhFull: "法国巴黎", enShort: "Paris", enFull: "Paris, FR"),
    "MRS": .init(zhShort: "马赛", zhFull: "法国马赛", enShort: "Marseille", enFull: "Marseille, FR"),
    "MAD": .init(zhShort: "马德里", zhFull: "西班牙马德里", enShort: "Madrid", enFull: "Madrid, ES"),
    "BCN": .init(zhShort: "巴塞罗那", zhFull: "西班牙巴塞罗那", enShort: "Barcelona", enFull: "Barcelona, ES"),
    "MXP": .init(zhShort: "米兰", zhFull: "意大利米兰", enShort: "Milan", enFull: "Milan, IT"),
    "FCO": .init(zhShort: "罗马", zhFull: "意大利罗马", enShort: "Rome", enFull: "Rome, IT"),
    "ZRH": .init(zhShort: "苏黎世", zhFull: "瑞士苏黎世", enShort: "Zurich", enFull: "Zurich, CH"),
    "VIE": .init(zhShort: "维也纳", zhFull: "奥地利维也纳", enShort: "Vienna", enFull: "Vienna, AT"),
    "PRG": .init(zhShort: "布拉格", zhFull: "捷克布拉格", enShort: "Prague", enFull: "Prague, CZ"),
    "WAW": .init(zhShort: "华沙", zhFull: "波兰华沙", enShort: "Warsaw", enFull: "Warsaw, PL"),
    "ARN": .init(zhShort: "斯德哥尔摩", zhFull: "瑞典斯德哥尔摩", enShort: "Stockholm", enFull: "Stockholm, SE"),
    "CPH": .init(zhShort: "哥本哈根", zhFull: "丹麦哥本哈根", enShort: "Copenhagen", enFull: "Copenhagen, DK"),
    "OSL": .init(zhShort: "奥斯陆", zhFull: "挪威奥斯陆", enShort: "Oslo", enFull: "Oslo, NO"),
    "HEL": .init(zhShort: "赫尔辛基", zhFull: "芬兰赫尔辛基", enShort: "Helsinki", enFull: "Helsinki, FI"),
    "DUB": .init(zhShort: "都柏林", zhFull: "爱尔兰都柏林", enShort: "Dublin", enFull: "Dublin, IE"),
    "BRU": .init(zhShort: "布鲁塞尔", zhFull: "比利时布鲁塞尔", enShort: "Brussels", enFull: "Brussels, BE"),
    "LIS": .init(zhShort: "里斯本", zhFull: "葡萄牙里斯本", enShort: "Lisbon", enFull: "Lisbon, PT"),
    "ATH": .init(zhShort: "雅典", zhFull: "希腊雅典", enShort: "Athens", enFull: "Athens, GR"),
    "IST": .init(zhShort: "伊斯坦布尔", zhFull: "土耳其伊斯坦布尔", enShort: "Istanbul", enFull: "Istanbul, TR"),

    // Middle East / South America / Africa
    "DXB": .init(zhShort: "迪拜", zhFull: "阿联酋迪拜", enShort: "Dubai", enFull: "Dubai, AE"),
    "DOH": .init(zhShort: "多哈", zhFull: "卡塔尔多哈", enShort: "Doha", enFull: "Doha, QA"),
    "GRU": .init(zhShort: "圣保罗", zhFull: "巴西圣保罗", enShort: "Sao Paulo", enFull: "Sao Paulo, BR"),
    "EZE": .init(zhShort: "布宜诺斯艾利斯", zhFull: "阿根廷布宜诺斯艾利斯", enShort: "Buenos Aires", enFull: "Buenos Aires, AR"),
    "SCL": .init(zhShort: "圣地亚哥", zhFull: "智利圣地亚哥", enShort: "Santiago", enFull: "Santiago, CL"),
    "JNB": .init(zhShort: "约翰内斯堡", zhFull: "南非约翰内斯堡", enShort: "Johannesburg", enFull: "Johannesburg, ZA"),
  ]

  /// Compact badge label for a Cloudflare POP code (e.g. `EWR` -> `"纽约"` / `"Newark"`).
  public static func shortName(for rawCode: String, context: PresentationContext = .chinese)
    -> String
  {
    let code = rawCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    guard !code.isEmpty else { return "" }
    if let entry = entries[code] {
      return context.language == .chinese ? entry.zhShort : entry.enShort
    }
    return context.text("diagnostic.conn.edge_unknown", ["code": code])
  }

  /// Full hover tooltip explaining the edge server location and original IATA code.
  public static func tooltip(for rawCode: String, context: PresentationContext = .chinese) -> String
  {
    let code = rawCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    guard !code.isEmpty else { return "" }
    if let entry = entries[code] {
      let place = context.language == .chinese ? entry.zhFull : entry.enFull
      return context.text("diagnostic.conn.edge_tip_known", ["place": place, "code": code])
    }
    return context.text("diagnostic.conn.edge_tip_unknown", ["code": code])
  }

  /// Inline detail label combining human city name with code (e.g. `"纽约（EWR）"` / `"Newark (EWR)"`).
  public static func displayWithCode(for rawCode: String, context: PresentationContext = .chinese)
    -> String
  {
    let code = rawCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    guard !code.isEmpty else { return "" }
    if let entry = entries[code] {
      return context.language == .chinese ? "\(entry.zhShort)（\(code)）" : "\(entry.enShort) (\(code))"
    }
    return code
  }
}
