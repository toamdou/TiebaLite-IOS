import Foundation

/// 一次提交只接收目标吧的第一条有效回执。缺失或格式错误保留在待核对集合。
struct TiebaSignReceipts {
  private(set) var pending: Set<String>

  init(_ ids: [String]) {
    pending = Set(ids.filter { !$0.isEmpty && $0 != "0" })
  }

  mutating func accept(id: String, code: String) -> Int? {
    guard let result = Int(code), pending.remove(id) != nil else { return nil }
    return result
  }

  static func day(_ date: Date, compact: Bool = false) -> String {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? TimeZone(secondsFromGMT: 8 * 3600)!
    let parts = calendar.dateComponents([.year, .month, .day], from: date)
    return String(format: compact ? "%04d%d%02d" : "%04d-%02d-%02d",
      parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
  }
}
