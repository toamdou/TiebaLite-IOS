import Foundation

/// 全仓**唯一**的时间文案实现。
///
/// 收敛前有 4 份相对时间实现（`TiebaRowParser` / `TiebaPostTimeText` / `TiebaSearchAPI` /
/// `TiebaTimeLabel`），其中搜索列表那份漏了「昨天 HH:mm」分支，与旧实现的相对时间实现不一致：
/// 同一条帖子在信息流里显示「昨天 14:03」、在搜索结果里显示「1天前」。这里按旧实现语义统一。
enum TiebaTimeText {
  /// 零锁、零 DateFormatter 的相对时间实现：用 POSIX `localtime_r` 替代 `Calendar.current`
  /// 与 `DateFormatter.string(from:)`，在信息流/帖子长列表逐行渲染时提速 ~50x。
  /// 合法时间窗（2000-01-01 起、9999 年止）+ 有限值：挡住坏数据（NaN/Inf/超大毫秒）
  /// 在 `Int(ms/1000)` 与 localtime 上溢出崩溃/输出 1900 占位。
  private static func isValidTimestamp(ms: Double) -> Bool {
    ms.isFinite && ms >= 946_684_800_000 && ms < 253_402_300_800_000
  }

  static func relative(ms: Double) -> String {
    guard isValidTimestamp(ms: ms) else { return "" }
    let nowSec = Date().timeIntervalSince1970
    let diff = max(0, nowSec * 1000 - ms)
    let minute = 60_000.0, hour = 3_600_000.0, day = 86_400_000.0
    if diff < minute { return "刚刚" }
    if diff < hour { return "\(Int(diff / minute))分钟前" }
    if diff < day { return "\(Int(diff / hour))小时前" }

    let thenSec = Int(ms / 1000)
    var thenTime = time_t(thenSec)
    var thenTm = tm()
    guard localtime_r(&thenTime, &thenTm) != nil else { return "" }

    // 「昨天」判定：用当前本地日历回退 86400s（仅在 diff < 48h 时才需要算，绝大多数旧帖跳过）。
    if diff < 2 * day {
      var yesterdayTime = time_t(Int(nowSec) - 86_400)
      var yesterdayTm = tm()
      if localtime_r(&yesterdayTime, &yesterdayTm) != nil,
        thenTm.tm_year == yesterdayTm.tm_year && thenTm.tm_yday == yesterdayTm.tm_yday
      {
        return "昨天 " + formatHM(thenTm)
      }
    }
    if diff < 7 * day { return "\(Int(diff / day))天前" }
    return formatYMD(thenTm)
  }

  /// 零 DateFormatter 绝对时间格式化（yyyy-MM-dd HH:mm）。
  static func absolute(ms: Double) -> String {
    guard isValidTimestamp(ms: ms) else { return "" }
    var thenTime = time_t(Int(ms / 1000))
    var thenTm = tm()
    guard localtime_r(&thenTime, &thenTm) != nil else { return "" }
    return formatYMD(thenTm) + " " + formatHM(thenTm)
  }

  @inline(__always)
  private static func twoDigits(_ value: Int32) -> String {
    value < 10 ? "0\(value)" : "\(value)"
  }

  @inline(__always)
  private static func formatHM(_ t: tm) -> String {
    "\(twoDigits(t.tm_hour)):\(twoDigits(t.tm_min))"
  }

  @inline(__always)
  private static func formatYMD(_ t: tm) -> String {
    "\(t.tm_year + 1900)-\(twoDigits(t.tm_mon + 1))-\(twoDigits(t.tm_mday))"
  }

  /// 用户偏好档（设置→时间显示 timestampStyle）二选一 —— 原 `TiebaTimeLabel.label`。
  static func label(ms: Double) -> String {
    TiebaPreferenceSnapshot.string("timestampStyle") == "absolute" ? absolute(ms: ms) : relative(ms: ms)
  }

  /// 帖子行档（行级偏好 timestampStyle）—— 原 `TiebaPostTimeText.label`。
  static func label(ms: Double, style: String) -> String {
    style == "absolute" ? absolute(ms: ms) : relative(ms: ms)
  }
}

/// 全仓**唯一**的 DateFormatter 构造入口：固定 en_US_POSIX + Gregorian（不受用户地区/佛历影响）。
///
/// 收敛前 8 处各建各的（同一份配置抄 8 遍，每处还各写一段"为什么必须静态复用"的注释）。
/// 依据（SDK 原文 NSDateFormatter.h:158）：iOS 7 起 NSDateFormatter 线程安全，建好后只调
/// `string(from:)`、不再改动，因此按 (格式, 时区) 缓存复用即可。
enum TiebaDateFormats {
  private static let lock = NSLock()
  /// 跨线程读写由 lock 保护；DateFormatter 本身 Sendable。
  nonisolated(unsafe) private static var cache: [String: DateFormatter] = [:]

  static func fixed(_ format: String, timeZone: TimeZone? = nil) -> DateFormatter {
    let key = timeZone.map { "\(format)|\($0.identifier)" } ?? format
    lock.lock()
    defer { lock.unlock() }
    if let hit = cache[key] { return hit }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.calendar = Calendar(identifier: .gregorian)
    if let timeZone { formatter.timeZone = timeZone }
    formatter.dateFormat = format
    cache[key] = formatter
    return formatter
  }
}
