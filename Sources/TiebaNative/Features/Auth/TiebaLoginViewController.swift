// 登录页（视觉重构版）：先展示原生引导面（贴吧Lite / 登录百度账号 /
// 同步关注、签到、收藏和个人资料 / 品牌主按钮 / 隐私说明入口）；点击主按钮后
// 才发起 WKWebView 百度通行证授权，跳回贴吧时从 Cookie 双存储取 BDUSS/STOKEN
// → /c/s/login 换账号信息 → TiebaSession.activate。
// 业务链路（Cookie 双存储/等待者/60s 安全网/取消/错误文案/触觉/信任域名/
// TiebaSession 激活与返回原页面上下文）逐项保留；信任域名见 TiebaWebViewController
// 的同一套 + 登录额外的 tb.himg.baidu.com。
import UIKit
import WebKit

final class TiebaLoginViewController: UIViewController, TiebaNativeScreen {
  private static let loginURL: URL = {
    // 字面量 URL 构造不了就是代码写错了：precondition 大声失败，不做静默降级。
    guard let url = URL(
      string: "https://wappass.baidu.com/passport?login&u=https%3A%2F%2Ftieba.baidu.com%2Findex%2Ftbwise%2Fmine"
    ) else {
      preconditionFailure("登录 URL 字面量非法")
    }
    return url
  }()
  private static let trustedHosts = [
    "tieba.baidu.com",
    "tiebac.baidu.com",
    "static.tieba.baidu.com",
    "tb1.bdstatic.com",
    "passport.baidu.com",
    "wappass.baidu.com",
    "wapp.baidu.com",
    "tb.himg.baidu.com",
  ]
  private static let timeoutSeconds: TimeInterval = 60

  private enum Phase: Equatable {
    /// 引导面：尚未发起 WebKit 授权（不启动超时）。
    case intro
    case loading
    case extracting
    case success
    case error(String)
    /// 用户正在通行证网页中填表（WebView 可见，60s 安全网已在进入此相位时停表）。
    case idle
  }

  /// 栏标题只保留「登录」；主标题「登录百度账号」在页面内容区，避免同屏重复。
  var screenTitle: String? { "登录" }
  var screenLeftBarItems: [UIBarButtonItem]? { [closeItem] }
  var screenRightBarItems: [UIBarButtonItem]? { [helpItem] }

  private lazy var closeItem: UIBarButtonItem = {
    let item = UIBarButtonItem(image: UIImage(systemName: "xmark"), style: .plain, target: nil, action: nil)
    item.accessibilityLabel = "关闭登录"
    item.primaryAction = UIAction { [weak self] _ in self?.handleClose() }
    return item
  }()
  private lazy var helpItem: UIBarButtonItem = {
    let item = UIBarButtonItem(
      image: UIImage(systemName: "questionmark.circle"),
      style: .plain,
      target: nil,
      action: nil
    )
    item.accessibilityLabel = "登录帮助"
    item.primaryAction = UIAction { [weak self] _ in self?.handleHelp() }
    return item
  }()

  private static let loadingMessage = "正在加载登录页面..."
  private static let extractingMessage = "正在获取用户信息..."

  private let webView: WKWebView
  private let landingView = TiebaLoginLandingView()
  private var traitRegistration: UITraitChangeRegistration?
  /// 当前是否显示 WebView（false = 显示引导面）；用于只在相位真正切换时做淡入淡出。
  private var isShowingWebView = false
  /// 可见性过渡代次：快速连续切换相位时旧动画回调不再改可见性。
  private var visibilityGeneration: UInt64 = 0

  private var phase: Phase = .intro {
    didSet {
      guard phase != oldValue else { return }
      applyPhase(animated: viewIfLoaded?.window != nil)
      announcePhaseIfNeeded(phase)
    }
  }
  private var loginProcessed = false
  private var activeNavigation: WKNavigation?
  private var timeoutTask: Task<Void, Never>?
  /// 提取阶段任务（等 Cookie + 激活）：页面关闭时取消，避免挂起等待泄漏。
  private var loginTask: Task<Void, Never>?
  /// CookieStore 变更观察者（提取阶段挂上，收尾/取消时摘除）。
  private var cookieObserver: TiebaLoginCookieObserver?
  /// 挂起等 cookiesDidChange 的等待者：正常唤醒与取消放行都经
  /// resumeCookieWaiters（continuation 不能悬着，否则任务与页面互相持有）。
  private var cookieWaiters: [CheckedContinuation<Void, Never>] = []
  /// CookieStore 变更代次：每次 cookiesDidChange 递增。读取 Cookie 的 await
  /// 期间可能已有变更到达（当时还没有等待者），用它判断是否需要重读而不是空等。
  private var cookieGeneration: UInt64 = 0

  init() {
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .default()
    configuration.allowsInlineMediaPlayback = false
    configuration.mediaTypesRequiringUserActionForPlayback = .all
    configuration.defaultWebpagePreferences.allowsContentJavaScript = true
    webView = WKWebView(frame: .zero, configuration: configuration)
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  // MARK: - 生命周期

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = TiebaChromeTheme.current.pageBackground
    webView.navigationDelegate = self
    webView.uiDelegate = self
    // 旧实现显式 UA（非默认 WKWebView 串）。
    webView.customUserAgent =
      "Mozilla/5.0 (iPhone; CPU iPhone OS 16_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.0 Mobile/15E148 Safari/604.1"

    webView.translatesAutoresizingMaskIntoConstraints = false
    webView.alpha = 0
    webView.isHidden = true
    webView.isUserInteractionEnabled = false
    webView.accessibilityElementsHidden = true
    view.addSubview(webView)

    landingView.translatesAutoresizingMaskIntoConstraints = false
    landingView.onPrimary = { [weak self] in self?.handlePrimary() }
    landingView.onSecondary = { [weak self] in self?.handleSecondary() }
    view.addSubview(landingView)

    NSLayoutConstraint.activate([
      // WebView 保持原贴边布局（滚动内边距由 WKWebView 自行避让安全区）。
      webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      webView.topAnchor.constraint(equalTo: view.topAnchor),
      webView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      // 引导面避让导航栏与底部安全区，内部再按 16pt / 700pt 列排版。
      landingView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      landingView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      landingView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      landingView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
    ])
    traitRegistration = registerForTraitChanges([
      UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self,
    ]) { (controller: TiebaLoginViewController, _: UITraitCollection) in
      controller.applyTheme()
    }
    landingView.refreshTheme()
    applyPhase(animated: false)
  }

  /// 页面被关闭（收起转场结束）：提取任务与超时安全网一起停——否则等待/失败提示
  /// 与触觉会落到已关闭的页面上。
  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    guard isBeingDismissed || presentingViewController == nil else { return }
    cancelLoginTask()
    timeoutTask?.cancel()
  }

  // MARK: - 主题

  /// 应用主题变化（导航壳回调）：刷新底色与引导面主色/文字色。
  func screenThemeDidChange() {
    applyTheme()
  }

  private func applyTheme() {
    guard isViewLoaded else { return }
    view.backgroundColor = TiebaChromeTheme.current.pageBackground
    landingView.refreshTheme()
  }

  // MARK: - 相位渲染

  private var landingState: TiebaLoginLandingView.State {
    switch phase {
    case .intro, .idle:
      return .intro
    case .loading:
      return .loading(Self.loadingMessage)
    case .extracting:
      return .extracting(Self.extractingMessage)
    case .success:
      return .success
    case .error(let message):
      return .error(message)
    }
  }

  private func applyPhase(animated: Bool) {
    guard isViewLoaded else { return }
    // 只有终态（成功/失败）、.idle（用户填表）与 .intro（尚未开始）停表：
    // 加载/提取阶段保留 60s 安全网（Cookie 永不到或首载卡住不能一直转）；
    // .idle 是用户正在通行证页填表（输验证码、等短信、调密码管理器），没有任何
    // 机器驱动的进展可等，超时只会把表单连同已输入内容一起盖掉（走查 D14-1）——
    // 所以这里就停表，不靠调用点记得别开。
    switch phase {
    case .intro, .success, .error, .idle:
      timeoutTask?.cancel()
    case .loading, .extracting:
      break
    }
    landingView.setState(
      landingState,
      animated: animated && phase != .idle)
    setWebViewVisible(phase == .idle, animated: animated)
  }

  /// 引导面 ↔ WebView 淡入淡出（200ms；Reduce Motion 直接终态）。
  private func setWebViewVisible(_ visible: Bool, animated: Bool) {
    guard visible != isShowingWebView else { return }
    isShowingWebView = visible
    visibilityGeneration &+= 1
    let generation = visibilityGeneration

    webView.isUserInteractionEnabled = visible
    landingView.isUserInteractionEnabled = !visible
    webView.accessibilityElementsHidden = !visible
    landingView.accessibilityElementsHidden = visible

    let settle: () -> Void = { [weak self] in
      guard let self, self.visibilityGeneration == generation else { return }
      self.webView.isHidden = !visible
      self.landingView.isHidden = visible
      self.webView.alpha = visible ? 1 : 0
      self.landingView.alpha = visible ? 0 : 1
    }
    guard animated, TiebaReduceMotion.allowsDecorations, view.window != nil else {
      webView.layer.removeAnimation(forKey: "opacity")
      landingView.layer.removeAnimation(forKey: "opacity")
      settle()
      return
    }
    webView.isHidden = false
    landingView.isHidden = false
    TiebaAnimation.animate(
      duration: TiebaAnimationDuration.tapFeedback,
      options: [.beginFromCurrentState, .allowUserInteraction],
      animations: {
        self.webView.alpha = visible ? 1 : 0
        self.landingView.alpha = visible ? 0 : 1
      },
      completion: { _ in settle() })
  }

  /// VoiceOver：加载/提取/成功/失败状态切换时播报，避免焦点落在已隐藏的按钮上失声。
  private func announcePhaseIfNeeded(_ newPhase: Phase) {
    guard UIAccessibility.isVoiceOverRunning else { return }
    switch newPhase {
    case .loading:
      UIAccessibility.post(notification: .announcement, argument: Self.loadingMessage)
    case .extracting:
      UIAccessibility.post(notification: .announcement, argument: Self.extractingMessage)
    case .error(let message):
      UIAccessibility.post(notification: .announcement, argument: "登录失败：\(message)")
    case .success:
      UIAccessibility.post(notification: .announcement, argument: "登录成功")
    case .idle:
      UIAccessibility.post(notification: .screenChanged, argument: webView)
    case .intro:
      break
    }
  }

  // MARK: - 超时

  private func startTimeout() {
    timeoutTask?.cancel()
    timeoutTask = Task { @MainActor [weak self] in
      try? await Task.sleep(nanoseconds: UInt64(Self.timeoutSeconds * 1_000_000_000))
      guard !Task.isCancelled, let self else { return }
      // 终态不覆盖；提取阶段（loginProcessed 已置位）同样要有安全网；.idle = 用户填表，
      // 这一拍已经不该再报超时（applyPhase 已停表，这里是兜底：任务可能在相位切换前
      // 就已排上队）。走查 D14-1。
      switch self.phase {
      case .intro, .success, .error, .idle: return
      case .loading, .extracting: break
      }
      self.activeNavigation = nil
      self.webView.stopLoading()
      self.phase = .error("登录超时，请重新加载登录页")
      TiebaSceneHaptics.fire("action-fail")
      // 超时是终态：把还在等 Cookie 的提取任务一并停掉（先放行等待者再取消）。
      self.cancelLoginTask()
    }
  }

  // MARK: - 登录检测

  private func isLoginRedirect(_ url: String) -> Bool {
    url.hasPrefix("https://tieba.baidu.com/index/tbwise/")
      || url.hasPrefix("https://tiebac.baidu.com/index/tbwise/")
  }

  private func handleNavigation(_ rawURL: String) {
    guard phase == .loading || phase == .idle else { return }
    let url = rawURL
    if !loginProcessed, isLoginRedirect(url) {
      loginProcessed = true
      // 提取阶段重启 60s 安全网（不再在进入提取时取消：等 Cookie 必须可被兜住）。
      startTimeout()
      phase = .extracting
      cancelLoginTask()
      loginTask = Task { @MainActor in await processLogin() }
    }
    // 进入用户填表相位（.idle）改由 didCommit/didFinish 触发：请求刚发起就停表会让
    // 首载卡住时一直停在「正在加载登录页面...」没有兜底；页面真正提交/载完后再停表，
    // 既保留走查 D14-1（填表时不被超时盖掉输入），也让加载阶段仍有 60s 安全网。
  }

  /// 用 WKHTTPCookieStoreObserver（cookiesDidChange）驱动"BDUSS+STOKEN 齐备"
  /// 判定：两者异步下发，每来一次变更就重读一遍；60s 超时是安全网。
  private func processLogin() async {
    let store = webView.configuration.websiteDataStore.httpCookieStore
    let observer = TiebaLoginCookieObserver { [weak self] in
      self?.cookieStoreDidChange()
    }
    cookieObserver = observer
    store.add(observer)
    defer {
      store.remove(observer)
      // 只清自己那一个：重试时新任务可能已挂上新观察者，不能误清（观察者不被
      // store 持有，被误清即被释放 → 后续变更再也唤不醒等待）。
      if cookieObserver === observer { cookieObserver = nil }
      resumeCookieWaiters()
    }

    var generation = cookieGeneration
    var cookies = await Self.nativeCookies()
    while !Task.isCancelled, cookies["BDUSS"] == nil || cookies["STOKEN"] == nil {
      // 读 Cookie 的 await 期间若已有变更，代次会变；此时直接重读，不能挂起等
      // 下一次变更（这次变更已经过去，等下去只会一直空挂到超时）。
      if cookieGeneration == generation {
        await waitForCookieChange()
      }
      generation = cookieGeneration
      cookies = await Self.nativeCookies()
    }
    guard !Task.isCancelled else { return }
    let bduss = cookies["BDUSS"] ?? ""
    let stoken = cookies["STOKEN"] ?? ""
    guard !bduss.isEmpty else {
      fail("无法读取登录凭据（BDUSS）。\n\n请在开发构建中登录，或确认系统 Cookie 已写入。")
      return
    }
    guard !stoken.isEmpty else {
      fail("登录凭据不完整（已取得 BDUSS，STOKEN 未下发）。\n\n请重新登录一次；若仍复现，把 [login] 开头的日志发给开发者。")
      return
    }
    guard !Task.isCancelled else { return }
    do {
      var account = try await TiebaSession.fetchLoginAccount(bduss: bduss)
      account.sToken = stoken
      account.cookie = cookies.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "; ")
      account.zid = cookies["BAIDUZID"] ?? cookies["ZID"] ?? cookies["BAIDUID"] ?? ""
      let activated = try await TiebaSession.activate(account)
      TiebaSceneHaptics.fire("action-success")
      phase = .success
      // 资料刷新（nameShow/头像）落地即收尾：轻量「登录成功」态保持到真回调返回，
      // 返回上一屏时账号资料已就绪（原"成功后 1.5s 定时器"的语义等价）。
      // 不弹整屏成功弹窗，直接返回原页面；刷新失败不阻断关闭（与旧行为一致）。
      _ = await TiebaSession.refreshProfile(uid: activated.uid)
      guard !Task.isCancelled else { return }
      handleClose()
    } catch {
      fail("登录信息提取失败：\(error.localizedDescription)")
    }
  }

  /// 等下一次 CookieStore 变更（唤醒只来自 cookiesDidChange 或 cancelLoginTask）。
  private func waitForCookieChange() async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      cookieWaiters.append(continuation)
    }
  }

  /// CookieStore 变更：先记代次，再放行全部等待者（两者都在主 actor 同步完成，
  /// 不会和 processLogin 的检查/挂起交错）。
  private func cookieStoreDidChange() {
    cookieGeneration &+= 1
    resumeCookieWaiters()
  }

  private func resumeCookieWaiters() {
    let waiters = cookieWaiters
    cookieWaiters.removeAll()
    for waiter in waiters { waiter.resume() }
  }

  /// 取消提取任务前必须先放行等待者：continuation 悬着则任务与页面互相持有，
  /// 页面关闭后也永远不释放（所有取消点都走这里，不依赖 Task 自身的取消传播）。
  private func cancelLoginTask() {
    loginTask?.cancel()
    resumeCookieWaiters()
  }

  private func fail(_ message: String) {
    phase = .error(message)
    TiebaSceneHaptics.fire("action-fail")
    loginProcessed = false
  }

  /// Foundation + WK 两存储合并（同名时 WK 覆盖，与旧实现的 Cookie 合并逻辑一致）。
  private static func nativeCookies() async -> [String: String] {
    var merged: [String: String] = [:]
    for webKit in [false, true] {
      let raw = await TiebaCookieStore.get(urlString: "https://tieba.baidu.com", webKit: webKit)
      for (name, value) in raw { merged[name.uppercased()] = value }
    }
    return merged
  }

  /// 共享 Cookie → WebKit（同名时 WK 覆盖，与旧实现的 Cookie 合并逻辑一致）。
  /// **不等待完成**：这条链路只影响通行证页看到的登录态，一条坏 cookie 不该让整页
  /// 卡在加载中。
  /// 安全审计 S3：只同步百度系域的 cookie——共享存储里可能有其它站点的 cookie，
  /// 原实现全量灌进登录页的 WK 存储，等于把无关凭据暴露给第三方页面上下文。
  private static func syncSharedCookiesToWebKit(webView: WKWebView) {
    let store = webView.configuration.websiteDataStore.httpCookieStore
    for cookie in HTTPCookieStorage.shared.cookies ?? [] where tiebaIsSharedCookieDomain(cookie) {
      store.setCookie(cookie, completionHandler: nil)
    }
  }

  // MARK: - 动作

  /// 引导面主按钮：首次点击发起授权，失败态点击重试；加载/提取/成功态按钮已禁用
  /// （这里仍做相位守卫，防重复提交/竞态触发）。
  private func handlePrimary() {
    switch phase {
    case .intro:
      TiebaSceneHaptics.fire("press")
      beginLogin()
    case .error:
      TiebaSceneHaptics.fire("press")
      handleRetry()
    case .loading, .extracting, .success, .idle:
      break
    }
  }

  /// 次级按钮：加载/提取中「取消」、失败「返回」，都回到原页面。
  private func handleSecondary() {
    switch phase {
    case .loading, .extracting, .error:
      handleClose()
    case .intro, .success, .idle:
      break
    }
  }

  /// 开始 WebKit 授权：先发起加载，再并行同步共享 Cookie（不等待 setCookie 回调，
  /// 避免坏 cookie 让页面永远停在加载中）；60s 安全网覆盖首载。
  private func beginLogin() {
    guard phase == .intro else { return }
    loginProcessed = false
    phase = .loading
    startTimeout()
    activeNavigation = webView.load(URLRequest(url: Self.loginURL))
    Self.syncSharedCookiesToWebKit(webView: webView)
  }

  private func handleRetry() {
    guard case .error = phase else { return }
    // 清理可能残留的等待者/旧提取任务，再显式重载同一 URL。
    cancelLoginTask()
    loginProcessed = false
    phase = .loading
    startTimeout()
    // 首载失败（离线进页等连接级失败）时 WKWebView 没有已提交导航，reload() 什么都不做、
    // 也不发导航回调——页面停在加载状态直到超时。登录页单一用途，显式重载同一 URL。
    activeNavigation = webView.load(URLRequest(url: Self.loginURL))
  }

  private func handleClose() {
    // router.back()：登录页是上推表单，dismiss 即回原页面；栈底兜底切「我的」。
    if !TiebaNavigator.shared.goBack() {
      TiebaNavigator.shared.selectTab(3)
    }
  }

  private func handleHelp() {
    let alert = UIAlertController(
      title: "登录帮助",
      message: "1. 在页面中输入你的百度账号和密码\n"
        + "2. 如需验证，请按页面提示完成\n"
        + "3. 登录成功后会自动跳转至贴吧\n"
        + "4. 应用将自动获取用户信息\n\n"
        + "如自动获取失败，可能是百度安全策略所致。\n"
        + "建议重新尝试或检查网络连接。",
      preferredStyle: .alert
    )
    alert.addAction(UIAlertAction(title: "知道了", style: .cancel))
    present(alert, animated: true)
  }

  static func isTrustedLoginURL(_ rawURL: String) -> Bool {
    // 安全审计 S1：先卡 scheme。登录页若被导航到 http:// 或 https:// 之外的同名
    // host（http 可被中间人篡改；file:/custom scheme 根本不是网页），一律不可信，
    // 原实现只查 host 白名单，攻击者可用不安全的 scheme 把非网页内容塞进登录流程。
    guard let components = URLComponents(string: rawURL),
      components.scheme?.lowercased() == "https",
      let host = components.host?.lowercased(), !host.isEmpty
    else {
      return false
    }
    return trustedHosts.contains { host == $0 || host.hasSuffix(".\($0)") }
  }
}

// MARK: - WKNavigationDelegate

extension TiebaLoginViewController: WKNavigationDelegate {
  func webView(
    _ webView: WKWebView,
    decidePolicyFor navigationAction: WKNavigationAction,
    decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
  ) {
    let request = navigationAction.request
    guard request.url == request.mainDocumentURL else {
      decisionHandler(.allow)  // 子资源一律放行
      return
    }
    let url = request.url?.absoluteString ?? ""
    // 旧实现把 onShouldStartLoadWithRequest 置 false：不可信顶层导航直接拦下（不外开）。
    guard Self.isTrustedLoginURL(url) else {
      decisionHandler(.cancel)
      return
    }
    if let targetFrame = navigationAction.targetFrame, !targetFrame.isMainFrame {
      decisionHandler(.allow)
      return
    }
    decisionHandler(.allow)
    handleNavigation(url)
  }

  func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
    if case .error = phase { return }
    activeNavigation = navigation
    handleNavigation(webView.url?.absoluteString ?? "")
  }

  /// 页面内容开始提交（真正能显示通行证表单）才切入 .idle：此时停表（用户填表相位，
  /// 走查 D14-1）并显示 WebView；若提交的已是回跳贴吧地址，handleNavigation 会先切
  /// .extracting，这里不再改动。
  func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
    guard activeNavigation === navigation else { return }
    handleNavigation(webView.url?.absoluteString ?? "")
    if phase == .loading { phase = .idle }
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    guard activeNavigation === navigation else { return }
    handleNavigation(webView.url?.absoluteString ?? "")
    if phase == .loading { phase = .idle }
  }

  func webView(
    _ webView: WKWebView,
    didFailProvisionalNavigation navigation: WKNavigation!,
    withError error: Error
  ) {
    guard activeNavigation === navigation else { return }
    let nsError = error as NSError
    if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCancelled { return }
    if nsError.domain == "WebKitErrorDomain", nsError.code == 101 || nsError.code == 102 { return }
    guard !loginProcessed else { return }
    phase = .error("页面加载失败，请检查网络连接后重试")
  }

  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
    guard activeNavigation === navigation, !loginProcessed else { return }
    if (error as? URLError)?.code == .cancelled { return }
    phase = .error("页面加载失败，请检查网络连接后重试")
  }
}

// MARK: - WKUIDelegate（通行证页的 alert/confirm/prompt；文案与旧实现一致）

extension TiebaLoginViewController: WKUIDelegate {
  func webView(
    _ webView: WKWebView,
    runJavaScriptAlertPanelWithMessage message: String,
    initiatedByFrame frame: WKFrameInfo,
    completionHandler: @escaping @MainActor () -> Void
  ) {
    presentJavaScriptPanel(message: message) { alert in
      alert.addAction(UIAlertAction(title: "Ok", style: .default) { _ in completionHandler() })
    }
  }

  func webView(
    _ webView: WKWebView,
    runJavaScriptConfirmPanelWithMessage message: String,
    initiatedByFrame frame: WKFrameInfo,
    completionHandler: @escaping @MainActor (Bool) -> Void
  ) {
    presentJavaScriptPanel(message: message) { alert in
      alert.addAction(UIAlertAction(title: "Ok", style: .default) { _ in completionHandler(true) })
      alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in completionHandler(false) })
    }
  }

  func webView(
    _ webView: WKWebView,
    runJavaScriptTextInputPanelWithPrompt prompt: String,
    defaultText: String?,
    initiatedByFrame frame: WKFrameInfo,
    completionHandler: @escaping @MainActor (String?) -> Void
  ) {
    presentJavaScriptPanel(message: prompt) { alert in
      alert.addTextField { textField in textField.text = defaultText }
      alert.addAction(UIAlertAction(title: "Ok", style: .default) { _ in
        completionHandler(alert.textFields?.last?.text)
      })
      alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in completionHandler(nil) })
    }
  }

  private func presentJavaScriptPanel(message: String, actions: @escaping (UIAlertController) -> Void) {
    let alert = UIAlertController(title: "", message: message, preferredStyle: .alert)
    actions(alert)
    (TiebaTopViewController.find() ?? self).present(alert, animated: true)
  }
}

// MARK: - WKHTTPCookieStore 变更观察者

/// CookieStore 变更驱动（协议本身是 WK_SWIFT_UI_ACTOR，回调恒在主 actor）：
/// ⚠️ 协议文档明确"观察者不被 store 持有"，宿主必须强持有（见 cookieObserver）。
@MainActor
private final class TiebaLoginCookieObserver: NSObject, WKHTTPCookieStoreObserver {
  private let onChange: @MainActor @Sendable () -> Void

  init(onChange: @escaping @MainActor @Sendable () -> Void) {
    self.onChange = onChange
    super.init()
  }

  func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
    onChange()
  }
}
