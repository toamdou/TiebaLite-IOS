// TiebaLinkOpener —— 链接打开（旧实现链接打开逻辑的原生版）
//
// 调用方：关于页的 5 个仓库按钮 / 吧规正文里的链接（open(url)）、
// Release 相关按钮（openExternal(url)）。
// 吧规链接会命中 tryTiebaInApp（贴吧站内链接直达）——这两个分支不是死代码。
//
// 行为对齐（逐条）：
//   - 贴吧站内链接（/p/<tid>、/f?kw=<吧名>）直接站内跳转，不开浏览器；
//     百度站外链接确认页 /mo/q/checkurl?url= 解包后直开真实目标；
//   - useBuiltInBrowser 偏好从原生 KV 现读（缺省 true，与 DEFAULT_PREFERENCES 一致）；
//   - 内置浏览器 = SFSafariViewController（TiebaInAppBrowser），controlsColor 用
//     应用内主题主色——与导航壳收到的 themeTint 同源同值；
//   - 系统浏览器 = UIApplication.open(_:options:)（现代面）；打不开时弹 Alert（标题
//     「无法打开链接」，正文是 URL 本身）——与旧实现的提示框同形；
//     安全审计 S2：该分支只放行 http/https（系统浏览器该有的协议），其余 scheme 走
//     openExternalScheme 的显式策略（直开/确认/拒绝），不得原样交给 UIApplication；
//   - 内置浏览器 present 失败时回落系统浏览器（旧实现捕获失败后同样回落）。
import Darwin
import UIKit

@MainActor
enum TiebaLinkOpener {
  /// 解析 URL：去首尾空白；含未转义字符（中文/空格）时按 query 允许集补转义再试，
  /// 避免服务端/正文给的原样链接因 URL(string:) 失败而打不开。
  private static func parseURL(_ raw: String) -> URL? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    if let url = URL(string: trimmed) { return url }
    guard let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else {
      return nil
    }
    return URL(string: encoded)
  }

  /// open(url)：站内直达 → 确认页解包 → 非 http(s) 走 scheme 策略 → 按「内置浏览器」偏好分流。
  static func open(_ urlString: String) {
    if openTiebaInApp(urlString) { return }
    if let target = checkURLRedirectTarget(urlString) {
      openInApp(target)
      return
    }
    // 安全审计 S2：帖子正文里的链接可以是任意 scheme（tel:/mailto:/自定义 App 深链）。
    // 原实现会一路落到系统浏览器分支；现在按显式策略处理，不能让页面内容静默唤起
    // 任意 App 或系统动作。
    if let url = parseURL(urlString), let scheme = url.scheme?.lowercased(),
      scheme != "http", scheme != "https"
    {
      openExternalScheme(url)
      return
    }
    let resolved = parseURL(urlString)?.absoluteString ?? urlString
    if TiebaPreferenceSnapshot.bool("useBuiltInBrowser", default: true) {
      openInApp(resolved)
    } else {
      openExternal(urlString)
    }
  }

  /// 贴吧站内链接直达（旧实现的站内直达入口，2026-08-29 用户反馈）：帖子 /p/<tid> 与
  /// 吧 /f?kw=<吧名> 命中时原生压栈站内页；短链无法静态还原，维持原行为。
  /// 分享链接带的 pid（目标楼层）与 see_lz=1 一并透传，避免点开分享帖丢锚点。
  private static func openTiebaInApp(_ raw: String) -> Bool {
    guard let parsed = parseURL(raw),
      let components = URLComponents(url: parsed, resolvingAgainstBaseURL: false),
      let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
      let host = components.host?.lowercased(),
      host == "tieba.baidu.com" || host == "www.tieba.baidu.com"
    else { return false }
    let query = { (name: String) in
      components.queryItems?.first(where: { $0.name == name })?.value
    }
    // /p/<tid>：其后可能还有路径与查询（?pn=2 等），取紧邻的数字段。
    if components.path.hasPrefix("/p/") {
      let threadId = components.path.dropFirst(3).prefix { $0.isNumber }
      if !threadId.isEmpty, threadId.count <= 20 {
        let pid = query("pid").flatMap { value -> String? in
          guard !value.isEmpty, value.count <= 20, value.allSatisfy({ $0.isNumber }) else {
            return nil
          }
          return value
        }
        let seeLz = query("see_lz") == "1"
        return TiebaNavigator.shared.navigate(
          .thread(id: String(threadId), postId: pid, seeLz: seeLz)
        )
      }
    }
    // /f?kw=<吧名>
    if components.path == "/f",
      let kw = query("kw"), !kw.isEmpty, kw.count <= 64
    {
      // 类型化参数直接带吧名：路径段编码（原 .urlPathAllowed）已无处需要。
      return TiebaNavigator.shared.navigate(.forum(name: kw))
    }
    return false
  }

  /// 百度站外链接安全确认页（/mo/q/checkurl?url=…）：该确认页依赖贴吧环境，
  /// 在应用内 SafariVC 打不开（2026-09-01 用户实测）→ 解析 url 参数、校验目标
  /// host 后直接打开真实目标；目标是环回/私有/保留地址（或非 https）时返回 nil。
  private static func checkURLRedirectTarget(_ raw: String) -> String? {
    guard let parsed = parseURL(raw),
      let components = URLComponents(url: parsed, resolvingAgainstBaseURL: false),
      let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
      components.host?.lowercased() == "tieba.baidu.com",
      components.path == "/mo/q/checkurl",
      let rawTarget = components.queryItems?.first(where: { $0.name == "url" })?.value,
      let targetURL = parseURL(rawTarget),
      let target = URLComponents(url: targetURL, resolvingAgainstBaseURL: false),
      target.scheme?.lowercased() == "https",
      let rawHost = target.host?.lowercased(), !rawHost.isEmpty
    else { return nil }
    // 末尾的点是 FQDN 写法（localhost. = localhost），全部去掉再判定，
    // 防止 "localhost.." 之类的多尾点形态绕过环回判定。
    var host = rawHost
    while host.hasSuffix(".") { host.removeLast() }
    guard !host.isEmpty, host != "localhost", !host.hasSuffix(".localhost"),
      !host.hasSuffix(".local"), !isIPLiteral(host)
    else { return nil }
    return target.url?.absoluteString
  }

  /// IP 字面量一律拒绝（无法可靠区分环回/私有/保留，公开站点用域名）。
  /// 安全审计 S5：原实现只识别纯十进制 IPv4，IPv6（[::1]、fe80::、v4-mapped）、
  /// 十六进制/八进制变体、带方括号与 .local（mDNS）都会漏过；改用 inet_pton 双栈
  /// 判定，并对任何含 ":"/"["/"]" 的 host 直接拒绝。
  private static func isIPLiteral(_ host: String) -> Bool {
    if host.contains(":") || host.contains("[") || host.contains("]") { return true }
    // inet_pton 只认标准十进制点分四段与标准 IPv6；十进制整数（2130706433）、
    // 八进制（0177.0.0.1）、十六进制（0x7f.0.0.1）变体会漏过，按全数字/hex 标签补拦。
    if isNumericHostLiteral(host) { return true }
    var ipv4 = in_addr()
    if host.withCString({ inet_pton(AF_INET, $0, &ipv4) }) == 1 { return true }
    var ipv6 = in6_addr()
    return host.withCString({ inet_pton(AF_INET6, $0, &ipv6) }) == 1
  }

  private static func isNumericHostLiteral(_ host: String) -> Bool {
    let labels = host.split(separator: ".", omittingEmptySubsequences: false)
    guard !labels.isEmpty else { return false }
    return labels.allSatisfy { label in
      if label.hasPrefix("0x") {
        let digits = label.dropFirst(2)
        return !digits.isEmpty && digits.allSatisfy { $0.isHexDigit }
      }
      return !label.isEmpty && label.allSatisfy { $0.isASCII && $0.isNumber }
    }
  }

  /// openExternal(url)：强制系统浏览器（Release 页面 / 弹窗里的「在浏览器中打开」）。
  /// 不预检 canOpenURL：SDK 已标记它废弃（UIApplication.h:98，"Prefer attempting to
  /// open URLs and handling any failures"），open 的 completion(false) 就是同一失败信号。
  static func openExternal(_ urlString: String) {
    guard let url = parseURL(urlString) else {
      showCannotOpen(urlString)
      return
    }
    // 安全审计 S2：本分支只放行 http/https。openInApp 的 catch 也回落这里——原实现
    // 会把任意 scheme（tel:/file:/自定义 App 深链）原样交给 UIApplication.open。
    // 合法非 http(s) 链接已在 open()/openExternalScheme 里按显式策略确认过。
    guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
      showCannotOpen(urlString)
      return
    }
    UIApplication.shared.open(url, options: [:]) { success in
      guard !success else { return }
      Task { @MainActor in showCannotOpen(urlString) }
    }
  }

  /// 非 http(s) scheme 的外开（安全审计 S2）。页面/帖子内容不可信，不能让链接直接
  /// 唤起任意 App 或系统动作。档位由 `tiebaExternalSchemeVerdict` 决定：
  ///   - 百度系自家 App 深链（tieba://、com.baidu.tieba://、百度 App）：直接打开；
  ///   - tel:/mailto:/常见三方 App 深链：先弹确认框展示真实 URL，用户点「打开」才唤起；
  ///   - 其余 scheme：不打开（恢复旧实现"点了没反应"的行为）。
  static func openExternalScheme(_ url: URL) {
    switch tiebaExternalSchemeVerdict(url) {
    case .open:
      UIApplication.shared.open(url)
    case .confirm:
      guard let presenter = TiebaTopViewController.find() else { return }
      let alert = UIAlertController(
        title: "打开外部应用",
        message: "即将离开贴吧，打开：\n\(url.absoluteString)",
        preferredStyle: .alert
      )
      alert.addAction(UIAlertAction(title: "取消", style: .cancel))
      alert.addAction(
        UIAlertAction(title: "打开", style: .default) { _ in
          UIApplication.shared.open(url)
        })
      presenter.present(alert, animated: true)
    case .deny:
      break
    }
  }

  /// 内置浏览器（SFSafariViewController）。参数逐条对齐 linkOpener 的 in-app 分支：
  /// dismissButtonStyle done / presentationStyle automatic / barCollapsing /
  /// 非 readerMode。
  static func openInApp(_ urlString: String) {
    let controlsColor = TiebaFormListView.hexString(from: TiebaChromeTheme.current.tint)
    Task { @MainActor in
      do {
        _ = try await TiebaInAppBrowser.open(
          urlString: urlString,
          controlsColor: controlsColor,
          dismissButtonStyle: .done,
          presentationStyle: .automatic,
          enableBarCollapsing: true,
          readerMode: false
        )
      } catch {
        // 旧实现的 catch 分支同样回落系统浏览器（再失败才提示）。
        openExternal(urlString)
      }
    }
  }

  private static func showCannotOpen(_ urlString: String) {
    guard let presenter = TiebaTopViewController.find() else { return }
    let alert = UIAlertController(title: "无法打开链接", message: urlString, preferredStyle: .alert)
    // 提示框不给按钮时，系统补的是本地化的 "OK"
    //（UIKit 的本地化字符串，中文环境显示「好」）。
    let okTitle = Bundle(for: UIApplication.self)
      .localizedString(forKey: "OK", value: nil, table: "Localizable")
    alert.addAction(UIAlertAction(title: okTitle, style: .default))
    presenter.present(alert, animated: true)
  }
}
