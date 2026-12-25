// TiebaUpdateService —— 「检查更新」的实现（数据源：GitHub Releases）
//
// 数据源：GitHub Releases 的 latest API（唯一来源）。限流/网络失败直接抛错，
// 不做 atom feed 兜底（2026-09-13 审查：手写 XML/正则/HTML 反转义的降级链与
// "拒绝一切兜底"冲突，已删）。仓库地址是 toamdou/TiebaLite-IOS ——
// 与本应用仓库不同名，是既有事实，不要改。
//
// 安全约束（发请求前一律校验）：
// 只允许 https；host 必须命中白名单（GitHub）——白名单之外的 host 一律拒绝
// （内网/本机地址天然不在白名单，不再单独识别）。地址/解析错误文案逐字保留
// （会出现在"检查失败：…"里）；网络错误统一经 TiebaErrorCopy 输出中文。
//
// 刻意保留的取舍：
//   - 网络失败统一走 TiebaErrorCopy（离线/超时/5xx 中文文案），不再把英文
//     "Network request failed" 直接展示给用户。
//   - JSON 解析失败统一 "JSON Parse error"（GitHub 返回非 JSON 才会出现，
//     属罕见路径）。
//   - 版本号来源直接读 Info.plist 的 CFBundleShortVersionString（与旧的
//     TiebaSystemUI.TiebaAppInfo 同源；后者已在本轮零调用方清理中删除，
//     全仓只剩这一处版本读取），空串回落 "1.0.0"。
//     ⚠️ 刻意不抽公共 helper：本文件要保持"可裸 swiftc 单测"的零依赖。
//
// 线程：TiebaReleaseAPI 全是 nonisolated（网络与解析在协作线程池）；
// TiebaUpdateService 是 @MainActor 的页面状态容器
//（status / release / hasUpdate / currentVersion / error）。
import Foundation

/// 网络/解析错误的统一载体：errorDescription 即界面展示文案。
struct TiebaUpdateError: LocalizedError {
  let message: String

  var errorDescription: String? { message }
}

/// 最新 Release（字段与服务端 JSON 一一对应）。
struct TiebaReleaseInfo: Sendable {
  /// tag 去掉前缀 v 的版本号
  var version: String
  var tag: String
  var name: String
  /// Release 说明（用户写的日志，markdown 原文）
  var notes: String
  var publishedAt: String?
  /// Release 页面地址（已校验）
  var url: String
  var prerelease: Bool
}

/// 页面状态（检查流程四态）。
enum TiebaUpdateStatus: String, Sendable {
  case idle
  case checking
  case done
  case error
}

// MARK: - 数据源

enum TiebaReleaseAPI {
  /// 仓库 Releases API（latest，唯一数据源）
  static let latestAPI = "https://api.github.com/repos/toamdou/TiebaLite-IOS/releases/latest"
  /// 仓库 Releases 页面：关于页「在浏览器中打开 Release 页面」行的静态目标
  /// （release 为空时才会用到，服务内部不再回落）。
  static let releasesPage = "https://github.com/toamdou/TiebaLite-IOS/releases"

  private static let allowedHosts: Set<String> = ["api.github.com", "github.com", "www.github.com"]
  /// 读不到构建版本时的回落常量。
  private static let fallbackAppVersion = "1.0.0"

  // MARK: 版本号

  /// 当前应用版本（Info.plist CFBundleShortVersionString → CFBundleVersion →
  /// 常量），去掉前缀 v。
  static func currentVersion() -> String {
    let info = Bundle.main.infoDictionary
    var raw = (info?["CFBundleShortVersionString"] as? String) ?? ""
    if raw.isEmpty { raw = (info?["CFBundleVersion"] as? String) ?? "" }
    if raw.isEmpty { raw = fallbackAppVersion }
    return stripLeadingV(raw)
  }

  /// a 是否比 b 新（按数字段比较；预发布后缀视为不大于同号正式版）。
  static func isNewer(_ a: String, than b: String) -> Bool {
    let x = versionSegments(a)
    let y = versionSegments(b)
    for index in 0..<max(x.count, y.count) {
      let xi = index < x.count ? x[index] : 0
      let yi = index < y.count ? y[index] : 0
      if xi != yi { return xi > yi }
    }
    return false
  }

  private static func stripLeadingV(_ value: String) -> String {
    guard let first = value.first, first == "v" || first == "V" else { return value }
    return String(value.dropFirst())
  }

  /// 版本号分段（按 . + - 切分）：无数字前缀的段记 0。
  private static func versionSegments(_ value: String) -> [Int] {
    stripLeadingV(value).components(separatedBy: CharacterSet(charactersIn: ".+-")).map { part in
      var digits = ""
      for character in part {
        guard character.isNumber else { break }
        digits.append(character)
      }
      return Int(digits) ?? 0
    }
  }

  // MARK: 拉取

  /// 拉取最新 Release（GitHub API，唯一来源）。失败直接抛（限流/断网都不换数据源）。
  static func fetchLatest() async throws -> TiebaReleaseInfo {
    let url = try assertAllowed(latestAPI)
    var request = URLRequest(url: url)
    request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
    let (data, response) = try await send(request)
    guard (200...299).contains(response.statusCode) else {
      throw TiebaUpdateError(message: "GitHub 返回 \(response.statusCode)")
    }
    guard let object = try? JSONSerialization.jsonObject(with: data),
      let json = object as? [String: Any]
    else {
      throw TiebaUpdateError(message: "JSON Parse error")
    }
    let tag = json["tag_name"] as? String ?? ""
    let rawName = stringValue(json["name"])
    guard let rawPageURL = json["html_url"] as? String else {
      throw TiebaUpdateError(message: "Release 缺少 html_url")
    }
    return TiebaReleaseInfo(
      version: stripLeadingV(tag.isEmpty ? rawName : tag),
      tag: tag,
      name: (json["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? tag,
      notes: (json["body"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
      publishedAt: json["published_at"] as? String,
      // html_url 同样过校验：白名单外/非 https 一律大声失败（不静默换目标）。
      url: try assertAllowed(rawPageURL).absoluteString,
      prerelease: json["prerelease"] as? Bool ?? false
    )
  }

  /// URLSession 出口：网络错误统一走全局 TiebaErrorCopy（离线/超时中文文案）。
  private static func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    do {
      let (data, response) = try await URLSession.shared.data(for: request)
      guard let http = response as? HTTPURLResponse else {
        throw TiebaUpdateError(message: "网络异常，请稍后重试")
      }
      return (data, http)
    } catch let error as URLError {
      throw TiebaUpdateError(message: TiebaErrorCopy.message(for: error))
    }
  }

  // MARK: URL 校验（旧实现的发布链接校验）

  /// 校验 URL 可安全访问（https + GitHub 白名单），返回规范化 URL。
  /// 判序固定：解析失败 → 协议非 https → host 缺失 → 白名单。
  /// 白名单外一律拒绝——本机/内网地址天然不在白名单，不再单独识别。
  static func assertAllowed(_ raw: String) throws -> URL {
    guard let components = URLComponents(string: raw), let scheme = components.scheme, !scheme.isEmpty else {
      throw TiebaUpdateError(message: "更新地址无效")
    }
    guard scheme.lowercased() == "https" else {
      throw TiebaUpdateError(message: "更新地址仅允许 https")
    }
    guard let host = components.host, !host.isEmpty, let url = components.url else {
      throw TiebaUpdateError(message: "更新地址无效")
    }
    let normalizedHost = host.lowercased()
    guard allowedHosts.contains(normalizedHost) else {
      throw TiebaUpdateError(message: "更新地址 host 不在白名单（\(normalizedHost)）")
    }
    return url
  }

  // MARK: 文本处理

  /// 字符串化：字符串原样，数字走十进制文本，其余空串。
  private static func stringValue(_ value: Any?) -> String {
    if let text = value as? String { return text }
    if let number = value as? NSNumber { return number.stringValue }
    return ""
  }
}

// MARK: - 页面状态容器

/// 关于页「检查更新」的**页面侧**状态（唯一消费方 settings/about）。
/// 保留为单例：离开页面再回来时，上一次的检查结果还在。
///
/// ⚠️ 本类只覆盖关于页手动检查这条链；"启动时自动检测更新"的接法
/// （本类已有全部状态，只差一个启动调用点）是后续任务。
@MainActor
final class TiebaUpdateService {
  static let shared = TiebaUpdateService()

  private(set) var status: TiebaUpdateStatus = .idle
  private(set) var release: TiebaReleaseInfo?
  private(set) var hasUpdate = false
  /// 当前应用版本（检查时快照，供界面显示）
  private(set) var currentVersion = TiebaReleaseAPI.currentVersion()
  private(set) var error: String?

  private var observers: [UUID: () -> Void] = [:]

  /// 自动检测更新的持久化节流键/窗口（每 24h 最多一次，避免每次冷启动都打 GitHub）。
  private static let lastAutoCheckDefaultsKey = "tiebalite.native.last_auto_update_check_at"
  private static let autoCheckInterval: TimeInterval = 24 * 60 * 60

  private init() {}

  /// 启动自动检测入口：24h 节流（UserDefaults 持久化，跨启动生效）；手动
  /// 「检查更新」仍直接调用 check()，不受节流影响。
  func autoCheckIfNeeded() async {
    guard TiebaNuke.allowsOpportunisticNetworkWork else { return }
    let defaults = UserDefaults.standard
    let now = Date().timeIntervalSince1970
    let last = defaults.double(forKey: Self.lastAutoCheckDefaultsKey)
    if last > 0, now >= last, now - last < Self.autoCheckInterval { return }
    // 记录尝试时刻（即使网络失败也节流 24h，避免离线时每次启动都重试）。
    defaults.set(now, forKey: Self.lastAutoCheckDefaultsKey)
    await check()
  }

  /// 订阅状态变化（关于页与结果弹窗各一份）。
  func addObserver(_ block: @escaping () -> Void) -> UUID {
    let token = UUID()
    observers[token] = block
    return token
  }

  func removeObserver(_ token: UUID) {
    observers.removeValue(forKey: token)
  }

  /// 检查更新（重复点击时直接返回，正在检查时早退——调用方仍然会弹结果弹窗，
  /// 即"正在检查更新…"那一态）。
  func check() async {
    guard status != .checking else { return }
    let snapshotVersion = TiebaReleaseAPI.currentVersion()
    status = .checking
    error = nil
    currentVersion = snapshotVersion
    notify()
    do {
      let latest = try await TiebaReleaseAPI.fetchLatest()
      release = latest
      hasUpdate = TiebaReleaseAPI.isNewer(latest.version, than: snapshotVersion)
      status = .done
    } catch {
      self.error = TiebaErrorCopy.message(for: error)
      status = .error
    }
    notify()
  }

  private func notify() {
    for block in observers.values { block() }
  }
}
