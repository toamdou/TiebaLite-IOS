// TiebaWebViewController —— 内置浏览器（旧实现 webview 页的原生重建）
//
// 整屏原生：产品导航层（返回/关闭/前进/刷新/标题/更多）+ 顶部细进度条 + WKWebView + 统一失败空态。
//
// 逐项对齐旧实现（行为是硬指标，勿"顺手优化"）：
//   · 路由参数：TiebaRoute.webview(url:title:) 的类型化值（原生解析，旧实现侧不参与）。
//   · 可信域名：整张信任表下沉（tieba.baidu.com / tiebac /
//     static.tieba / tb1.bdstatic / passport / wappass / wapp），host 等于或为其
//     子域；只对**顶层导航**裁决，子资源一律放行（否则贴吧页面内嵌第三方资源
//     会被拦成残缺页）。
//   · 非可信 URL：立刻用系统内置浏览器（SFSafariViewController，overFullScreen）
//     打开，并回到 tab 根屏（原生等价 = selectTab(0)，先把栈收敛回根屏）。
//     ⚠️ 这一支**不发起 WebView 加载**：旧实现是先渲染再弹走，WebView
//     那一帧的加载是渲染顺序的副产物；WKWebView 一旦 load 就拉起 ~200MB 的
//     WebContent 进程（见 TiebaCookieStore 注释），为一个正在被关掉的页面付这笔钱
//     没有道理（用户可见行为不变）。
//   · 加载态：内容区顶部 2pt 细进度条（真实 WKWebView.estimatedProgress KVO 驱动，
//     完成淡出、Reduce Motion 直接终态，不遮内容、不拦触摸）；标题为空时显示「加载中…」。
//   · 工具按钮：关闭 / 后退 / 前进 / 刷新 / 更多（UIMenu：分享链接、复制链接、
//     在 Safari 中打开）。后退不可用时不置灰（点它 = router.back() 兜底退出，仅视觉
//     0.3 透明）；前进不可用 = 真禁用（不触发触觉）；每个动作前 press 触觉。
//   · 内容进程崩溃：恢复加载态并 reload（避免黑屏 + 假 loading 结束）。
//   · 加载失败：统一状态空态（图标/标题/说明/重试/返回）盖住正文区（工具栏上下文仍在），
//     重试回原地址、返回走既有路由。
//   · 非 http(s) scheme（weixin:// 等）：旧行为是点了没反应，现在交回系统打开。
//   · target="_blank" / window.open：单标签浏览器就地加载。
//   · UA 用平台默认：旧实现同样没设（登录页那条 UA 是 passport 专用伪装，不通用）。
//   · Cookie：加载前把 Foundation 存储的会话 cookie 灌进 WK 存储，并把 WK 侧
//     变化写回 Foundation（旧实现"共享 Cookie 双向同步"的语义）；退出时摘观察者。
//   · JS 对话框（alert/confirm/prompt）：UIAlertController 实现，按钮文案
//     Ok / Cancel 与旧实现一致（通行证校验失败提示就是 alert）。
import UIKit
import WebKit

final class TiebaWebViewController: UIViewController, TiebaNativeScreen {
  // MARK: - 常量（可信域名表，旧实现同表）
  private static let trustedHosts = [
    "tieba.baidu.com",
    "tiebac.baidu.com",
    "static.tieba.baidu.com",
    "tb1.bdstatic.com",
    "passport.baidu.com",
    "wappass.baidu.com",
    "wapp.baidu.com",
  ]
  /// 缺省/兜底地址（旧实现缺省值 `https://tieba.baidu.com`）
  private static let defaultURL = "https://tieba.baidu.com"
  /// 工具栏图标按钮视觉边长（40pt，命中区由按钮外扩到 44pt）。
  private static let toolButtonSize: CGFloat = 40
  /// 最小可点命中边长（HIG）。
  private static let minHitTarget: CGFloat = 44

  // MARK: - 页面状态（旧实现的状态变量）
  /// 初始地址（空串 = 走 defaultURL，见 viewDidAppear）。
  private let url: String
  private let webView: WKWebView
  private var isLoading = true
  private var activeNavigation: WKNavigation?
  private var canGoBack = false
  private var canGoForward = false
  private var currentURL = ""
  private var pageTitle = ""
  /// 外链只外开一次（原 externalOpenedRef）
  private var externalOpened = false
  /// 首次加载只做一次（viewDidAppear 会因 SafariVC 覆盖/关闭再触发）
  private var didPerformInitialNavigation = false
  private var didLoadOnce = false
  private var cookiesObserverInstalled = false
  /// 上一次失败的地址（错误页「重试」用它；成功导航后清空）。
  private var failedURL: String?

  // MARK: - 视图
  private let toolbar = UIView()
  private let toolbarRow = UIStackView()
  private let hairline = UIView()
  private let titleLabel = UILabel()
  private let domainLabel = UILabel()
  private let navigationRow = UIStackView()
  private let closeButton = TiebaToolbarIconButton(symbol: "xmark", slot: 22, label: "关闭")
  private let backButton = TiebaToolbarIconButton(symbol: "chevron.left", slot: 22, label: "后退")
  private let forwardButton = TiebaToolbarIconButton(symbol: "chevron.right", slot: 22, label: "前进")
  private let refreshButton = TiebaToolbarIconButton(symbol: "arrow.clockwise", slot: 20, label: "刷新")
  private let moreButton = TiebaToolbarIconButton(symbol: "ellipsis", slot: 22, label: "更多")
  private let progressBar = TiebaWebProgressBarView()
  private let errorView = TiebaStateContentView()
  private var hairlineHeightConstraint: NSLayoutConstraint?
  /// KVO：真实加载进度（顶部细进度条）/ 页面标题（标题栏更新）。
  private var progressObservation: NSKeyValueObservation?
  private var titleObservation: NSKeyValueObservation?

  init(url: String, title: String) {
    self.url = url
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .default()
    // 旧实现 iOS 默认值（同登录页 WebView 的配置）：不允许内联播放、媒体播放需要手势。
    configuration.allowsInlineMediaPlayback = false
    configuration.mediaTypesRequiringUserActionForPlayback = .all
    configuration.defaultWebpagePreferences.allowsContentJavaScript = true
    webView = WKWebView(frame: .zero, configuration: configuration)
    super.init(nibName: nil, bundle: nil)
    // 初始标题 = title（旧实现 `title || ''`，空串时界面显示「加载中…」）。
    pageTitle = title
    webView.allowsBackForwardNavigationGestures = true  // allowsBackForwardNavigationGestures
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  // MARK: - 生命周期

  override func viewDidLoad() {
    super.viewDidLoad()
    // 容器底色 = 主题页面底色（默认主题 = systemBackground；自定义主题跟主题底）。
    view.backgroundColor = TiebaChromeTheme.current.pageBackground
    webView.navigationDelegate = self
    webView.uiDelegate = self
    setUpToolbar()
    setUpWebView()
    setUpErrorView()
    setUpProgressBar()
    observeWebViewProgressAndTitle()
    updateChrome()
  }

  isolated deinit {
    progressObservation?.invalidate()
    titleObservation?.invalidate()
    progressObservation = nil
    titleObservation = nil
    // 观察者/ cookie 观察者清理（离屏已摘；deinit 兜底防强引用残留）。
    removeCookieObserver()
    NotificationCenter.default.removeObserver(self)
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    guard !didPerformInitialNavigation else { return }
    didPerformInitialNavigation = true
    let raw = url
    if !raw.isEmpty, !Self.isTrustedWebURL(raw) {
      // 旧实现：非可信 → 外开 + 回根屏。见文件头的说明（不加载）。
      openInBrowser(raw)
      TiebaNavigator.shared.selectTab(0)
      return
    }
    load(Self.isTrustedWebURL(raw) ? raw : Self.defaultURL)
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    // SafariVC 覆盖再回来：观察者重新装上（load 时装过一次）。
    if didLoadOnce { installCookieObserver() }
    // 主题/深浅可能在离开期间变化：重取页面/工具栏/错误页底色与主色。
    updateChrome()
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    // WKHTTPCookieStore 是进程级单例、强引用观察者，离屏必须摘（同登录页 WebView）。
    removeCookieObserver()
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    // borderBottomWidth = 1 物理像素（旧实现 hairline 宽）
    hairlineHeightConstraint?.constant = 1 / max(traitCollection.displayScale, 1)
  }

  /// 应用主题变化（导航壳回调）：页面/工具栏/失败页底色与主色一起重取。
  func screenThemeDidChange() {
    guard isViewLoaded else { return }
    updateChrome()
  }

  // MARK: - 布局

  private func setUpToolbar() {
    // 导航层与页面同底（页背景），无栏内外两色断层；底部一条发丝线界定内容区。
    toolbar.backgroundColor = TiebaChromeTheme.current.pageBackground
    toolbar.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(toolbar)

    hairline.backgroundColor = TiebaChromeTheme.current.separatorColor
    hairline.translatesAutoresizingMaskIntoConstraints = false
    toolbar.addSubview(hairline)
    hairlineHeightConstraint = hairline.heightAnchor.constraint(equalToConstant: 0.5)

    toolbarRow.axis = .horizontal
    toolbarRow.alignment = .center
    toolbarRow.spacing = TiebaDesignSystem.Space.xs
    toolbarRow.translatesAutoresizingMaskIntoConstraints = false
    toolbar.addSubview(toolbarRow)

    let titleRow = UIStackView(arrangedSubviews: [titleLabel, domainLabel])
    titleRow.axis = .vertical
    titleRow.alignment = .fill
    titleLabel.textAlignment = .center
    domainLabel.textAlignment = .center
    domainLabel.font = TiebaSimpleText.uiFont(style: .caption1)
    domainLabel.adjustsFontForContentSizeCategory = true
    domainLabel.lineBreakMode = .byTruncatingHead
    domainLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    titleRow.isLayoutMarginsRelativeArrangement = true
    titleRow.directionalLayoutMargins = NSDirectionalEdgeInsets(
      top: 5, leading: TiebaDesignSystem.Space.s,
      bottom: 5, trailing: TiebaDesignSystem.Space.s)
    titleRow.setContentHuggingPriority(.defaultLow, for: .horizontal)
    titleRow.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    titleLabel.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.body, weight: .medium)
    titleLabel.adjustsFontForContentSizeCategory = true
    titleLabel.textColor = .label  // colors.text
    titleLabel.numberOfLines = 1
    titleLabel.lineBreakMode = .byTruncatingTail
    titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
    titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    closeButton.onTap = { [weak self] in self?.handleClose() }
    backButton.onTap = { [weak self] in self?.handleGoBack() }
    forwardButton.onTap = { [weak self] in self?.handleGoForward() }
    refreshButton.onTap = { [weak self] in self?.handleRefresh() }
    // 更多：轻量 UIMenu（同一组动作：分享链接 / 复制链接 / 在 Safari 中打开）。
    moreButton.accessibilityHint = "分享、复制链接或在 Safari 中打开"
    moreButton.menu = makeMoreMenu()
    moreButton.showsMenuAsPrimaryAction = true
    navigationRow.translatesAutoresizingMaskIntoConstraints = false
    navigationRow.distribution = .equalSpacing
    navigationRow.alignment = .center
    view.addSubview(navigationRow)
    let safe = view.safeAreaLayoutGuide
    let preferredWidth = navigationRow.widthAnchor.constraint(equalTo: safe.widthAnchor, constant: -32)
    preferredWidth.priority = .defaultHigh
    NSLayoutConstraint.activate([
      navigationRow.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
      navigationRow.widthAnchor.constraint(lessThanOrEqualToConstant: TiebaLayout.maxContentWidth - 32),
      preferredWidth,
      navigationRow.heightAnchor.constraint(equalToConstant: 48),
      navigationRow.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
    ])
    for button in [closeButton, backButton, forwardButton, refreshButton] {
      button.translatesAutoresizingMaskIntoConstraints = false
      (button === closeButton ? toolbarRow : navigationRow).addArrangedSubview(button)
      NSLayoutConstraint.activate([
        button.widthAnchor.constraint(equalToConstant: Self.toolButtonSize),
        button.heightAnchor.constraint(equalToConstant: Self.toolButtonSize),
      ])
    }
    toolbarRow.addArrangedSubview(titleRow)
    moreButton.translatesAutoresizingMaskIntoConstraints = false
    toolbarRow.addArrangedSubview(moreButton)
    NSLayoutConstraint.activate([
      moreButton.widthAnchor.constraint(equalToConstant: Self.toolButtonSize),
      moreButton.heightAnchor.constraint(equalToConstant: Self.toolButtonSize),
    ])

    // 工具栏内容在 iPad 上收进 700pt 可读列并居中（HStack 内容不再被拉散）；
    // 页面左右边距 16；行高下限 44，Dynamic Type 放大时随标题自然增高（不裁字）。
    let rowFill = toolbarRow.widthAnchor.constraint(
      equalTo: toolbar.widthAnchor, constant: -(TiebaDesignSystem.Space.m * 2))
    rowFill.priority = UILayoutPriority(999)
    NSLayoutConstraint.activate([
      toolbar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      toolbar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      toolbar.topAnchor.constraint(equalTo: view.topAnchor),

      // toolbarRow: 高度 >= 44、左右 16pt 页面边距、顶部让出状态栏（原 paddingTop: insets.top）。
      toolbarRow.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
      toolbarRow.widthAnchor.constraint(lessThanOrEqualToConstant: TiebaLayout.maxContentWidth),
      toolbarRow.leadingAnchor.constraint(
        greaterThanOrEqualTo: safe.leadingAnchor, constant: TiebaDesignSystem.Space.m),
      toolbarRow.trailingAnchor.constraint(
        lessThanOrEqualTo: safe.trailingAnchor, constant: -TiebaDesignSystem.Space.m),
      toolbarRow.topAnchor.constraint(equalTo: toolbar.safeAreaLayoutGuide.topAnchor),
      toolbarRow.heightAnchor.constraint(greaterThanOrEqualToConstant: Self.minHitTarget),
      toolbar.bottomAnchor.constraint(equalTo: toolbarRow.bottomAnchor),
      rowFill,

      // borderBottomWidth = 1 物理像素（旧实现 hairline 宽，画在栏内底部）。
      hairline.leadingAnchor.constraint(equalTo: toolbar.leadingAnchor),
      hairline.trailingAnchor.constraint(equalTo: toolbar.trailingAnchor),
      hairline.bottomAnchor.constraint(equalTo: toolbar.bottomAnchor),
    ])
    hairlineHeightConstraint?.isActive = true
  }

  private func setUpWebView() {
    webView.translatesAutoresizingMaskIntoConstraints = false
    let theme = TiebaChromeTheme.current
    webView.backgroundColor = theme.pageBackground
    webView.scrollView.backgroundColor = theme.pageBackground
    webView.underPageBackgroundColor = theme.pageBackground
    view.addSubview(webView)
    // 内容列：手机全宽；iPad / 宽屏收进 700pt 可读列并居中（页面底色与外侧一致，无断层）。
    let fillWidth = webView.widthAnchor.constraint(equalTo: view.widthAnchor)
    fillWidth.priority = UILayoutPriority(999)
    NSLayoutConstraint.activate([
      webView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      webView.widthAnchor.constraint(lessThanOrEqualToConstant: TiebaLayout.maxContentWidth),
      fillWidth,
      webView.topAnchor.constraint(equalTo: toolbar.bottomAnchor),
      webView.bottomAnchor.constraint(equalTo: navigationRow.topAnchor),
    ])
  }

  /// 顶部细进度条：贴在网页内容区上缘，真实 estimatedProgress 驱动，不挡内容/不拦触摸。
  private func setUpProgressBar() {
    progressBar.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(progressBar)
    NSLayoutConstraint.activate([
      progressBar.leadingAnchor.constraint(equalTo: webView.leadingAnchor),
      progressBar.trailingAnchor.constraint(equalTo: webView.trailingAnchor),
      progressBar.topAnchor.constraint(equalTo: webView.topAnchor),
      progressBar.heightAnchor.constraint(equalToConstant: TiebaWebProgressBarView.lineHeight),
    ])
  }

  /// 失败页盖在 WebView 上（顶到工具栏底下）：正文区整块被统一空态替掉，
  /// 重试回原地址，返回走既有路由；工具栏/标题上下文保持可用。
  private func setUpErrorView() {
    errorView.backgroundColor = TiebaChromeTheme.current.pageBackground
    errorView.isHidden = true
    errorView.onButtonPress = { [weak self] id in
      guard let self else { return }
      switch id {
      case "retry":
        self.retryFailedLoad()
      case "back":
        // TiebaStateContentView 已在按钮动作里给过 press 触觉，这里直接走路由。
        if self.webView.canGoBack {
          self.webView.goBack()
        } else {
          _ = TiebaNavigator.shared.goBack()
        }
      default:
        break
      }
    }
    errorView.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(errorView)
    let fillWidth = errorView.widthAnchor.constraint(equalTo: view.widthAnchor)
    fillWidth.priority = UILayoutPriority(999)
    NSLayoutConstraint.activate([
      errorView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      errorView.widthAnchor.constraint(lessThanOrEqualToConstant: TiebaLayout.maxContentWidth),
      fillWidth,
      errorView.topAnchor.constraint(equalTo: webView.topAnchor),
      errorView.bottomAnchor.constraint(equalTo: webView.bottomAnchor),
    ])
  }

  private func observeWebViewProgressAndTitle() {
    progressObservation = webView.observe(\.estimatedProgress, options: [.new]) {
      [weak self] _, change in
      let value = change.newValue ?? 0
      Task { @MainActor [weak self] in
        self?.progressDidChange(value)
      }
    }
    titleObservation = webView.observe(\.title, options: [.new]) { [weak self] _, change in
      let title = change.newValue ?? nil
      Task { @MainActor [weak self] in
        guard let self, let title else { return }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != self.pageTitle else { return }
        self.pageTitle = trimmed
        self.updateChrome()
      }
    }
  }

  private func progressDidChange(_ value: Double) {
    guard isLoading else { return }
    if progressBar.isHidden { progressBar.reveal() }
    progressBar.setProgress(CGFloat(value))
  }

  private func finishProgressBar(animated: Bool) {
    progressBar.finish(animated: animated && !TiebaReduceMotion.isEnabled)
  }

  private func retryFailedLoad() {
    let target = failedURL ?? url
    failedURL = nil
    errorView.isHidden = true
    guard !target.isEmpty else { return }
    load(Self.isTrustedWebURL(target) ? target : Self.defaultURL)
  }

  // MARK: - 状态刷新

  private func updateChrome() {
    let theme = TiebaChromeTheme.current
    // 页面/导航层/失败页/网页容器统一同底（外加发丝分隔线），无断层、无双层玻璃。
    view.backgroundColor = theme.pageBackground
    toolbar.backgroundColor = theme.pageBackground
    hairline.backgroundColor = theme.separatorColor
    errorView.backgroundColor = theme.pageBackground
    progressBar.applyTheme(theme)
    webView.backgroundColor = theme.pageBackground
    webView.scrollView.backgroundColor = theme.pageBackground
    webView.underPageBackgroundColor = theme.pageBackground
    let host = webView.url?.host ?? URL(string: currentURL)?.host
    titleLabel.text = errorView.isHidden ? displayTitle : "网页加载失败"
    domainLabel.text = host
    domainLabel.textColor = theme.metadataLabel
    domainLabel.isHidden = (host?.isEmpty ?? true) || host == titleLabel.text
    titleLabel.textColor = .label
    closeButton.accessibilityLabel = "关闭网页，返回应用"
    backButton.accessibilityLabel = "网页后退"
    backButton.isEnabled = canGoBack
    backButton.alpha = canGoBack ? 1 : 0.3
    moreButton.isEnabled = errorView.isHidden && Self.isTrustedWebURL(currentURL)
    refreshButton.isEnabled = !isLoading
    forwardButton.alpha = canGoForward ? 1 : 0.3
    forwardButton.isEnabled = canGoForward
  }

  /// 标题栏文案：页面标题（旧实现 title 优先）→ 加载中占位 → 域名兜底（加载完成后不再常驻「加载中…」）。
  private var displayTitle: String {
    let trimmed = pageTitle.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmed.isEmpty { return trimmed }
    if isLoading { return "加载中…" }
    if let host = webView.url?.host ?? URL(string: currentURL)?.host, !host.isEmpty {
      return host
    }
    return "网页"
  }

  /// 导航状态同步（原 onNavigationStateChange：canGoBack/canGoForward/currentUrl/title）。
  private func syncNavigationState() {
    canGoBack = webView.canGoBack
    canGoForward = webView.canGoForward
    currentURL = webView.url?.absoluteString ?? ""
    if let title = webView.title, !title.isEmpty { pageTitle = title }
  }

  // MARK: - 加载

  private func load(_ urlString: String) {
    guard let url = URL(string: urlString) else { return }
    didLoadOnce = true
    isLoading = true
    // 旧实现 currentUrl 初值 = 进入地址：首个导航事件之前「分享/复制」也要有值。
    currentURL = urlString
    updateChrome()
    installCookieObserver()
    // 新一轮加载：从 0 亮起细进度条（随后由真实 estimatedProgress KVO 推进）。
    progressBar.reset()
    progressBar.reveal()
    // **先发起加载**，再并行把 Foundation 的会话 cookie 灌进 WK 存储。
    // 改前是"逐条 await setCookie 的完成回调、全部落定才 load"：任一回调不来
    //（跨进程 IPC 回调没有超时保证），load 就永远不会发出 —— 本页没有超时安全网，
    // isLoading 恒 true、骨架/转圈/加载条无限停留，didFailProvisionalNavigation 等
    // 错误出口也永远不会触发。登录页早已因同款真机现象改成不等待并行写入（见其注释），
    // 本页此前漏跟。副作用（有意接受）：极端情况下页面 JS 首次读 cookie 可能早于最后
    // 一条 setCookie 落定；会话 cookie 在下一次导航/请求前写入即可。
    webView.load(URLRequest(url: url))
    Self.syncSharedCookiesToWebKit(webView: webView)
  }

  /// 共享 Cookie → WebKit（同名时 WK 覆盖，与旧实现取原生 Cookie 的口径一致）。
  /// **不等待完成**：这条链路只影响页面看到的登录态，一条坏 cookie 不该让整页卡在加载中。
  /// 安全审计 S3：只灌百度系域的 cookie，避免把共享存储里的其它站点 cookie 带进
  /// 贴吧页面上下文。
  private static func syncSharedCookiesToWebKit(webView: WKWebView) {
    let store = webView.configuration.websiteDataStore.httpCookieStore
    for cookie in HTTPCookieStorage.shared.cookies ?? [] where tiebaIsSharedCookieDomain(cookie) {
      store.setCookie(cookie, completionHandler: nil)
    }
  }

  private func installCookieObserver() {
    guard !cookiesObserverInstalled else { return }
    cookiesObserverInstalled = true
    webView.configuration.websiteDataStore.httpCookieStore.add(self)
  }

  private func removeCookieObserver() {
    guard cookiesObserverInstalled else { return }
    cookiesObserverInstalled = false
    webView.configuration.websiteDataStore.httpCookieStore.remove(self)
  }

  // MARK: - 动作（触觉调用点与原页面一致）

  private func handleGoBack() {
    guard webView.canGoBack else { return }
    TiebaSceneHaptics.fire("press")
    webView.goBack()
  }

  private func handleGoForward() {
    guard webView.canGoForward else { return }
    TiebaSceneHaptics.fire("press")
    webView.goForward()
  }

  private func handleRefresh() {
    guard !isLoading else { return }
    TiebaSceneHaptics.fire("press")
    if !errorView.isHidden { retryFailedLoad(); return }
    webView.reload()
  }

  private func handleClose() {
    TiebaSceneHaptics.fire("press")
    if !TiebaNavigator.shared.goBack() { TiebaNavigator.shared.selectTab(0) }
  }

  /// 「…」轻量 UIMenu：与旧 ActionSheet 动作一致（分享链接 / 复制链接 / 在 Safari 中打开）。
  private func makeMoreMenu() -> UIMenu {
    UIMenu(children: [
      UIAction(
        title: "分享链接",
        image: UIImage(systemName: "square.and.arrow.up")
      ) { [weak self] _ in
        self?.shareLink()
      },
      UIAction(
        title: "复制链接",
        image: UIImage(systemName: "doc.on.doc")
      ) { [weak self] _ in
        self?.copyLink()
      },
      UIAction(
        title: "在 Safari 中打开",
        image: UIImage(systemName: "safari")
      ) { [weak self] _ in
        guard let self else { return }
        self.openInBrowser(self.currentURL)
      },
    ])
  }

  /// 分享链接。原 `Share.share({message: currentUrl, title: pageTitle})`：iOS 侧
  /// 旧实现只把 message 放进 activityItems（title 在 iOS 被忽略），且 presenter 取
  /// "当前最顶的 presented VC"、失败静默。
  private func shareLink() {
    let controller = UIActivityViewController(activityItems: [currentURL], applicationActivities: nil)
    if let popover = controller.popoverPresentationController {
      popover.sourceView = moreButton
      popover.sourceRect = moreButton.bounds
    }
    // 等菜单退场一拍（旧实现同样是 dispatch_async 到主队列后再 present）。
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      (TiebaTopViewController.find() ?? self).present(controller, animated: true)
    }
  }

  private func copyLink() {
    TiebaClipboard.setString(currentURL)
  }

  /// 外开（SafariVC，旧实现缺省选项：overFullScreen / done / 不折叠栏 / 非 readerMode），
  /// done / 不折叠栏 / 非 readerMode），失败静默（原实现 .catch(() => {})）。
  private func openInBrowser(_ urlString: String) {
    guard !urlString.isEmpty else { return }
    Task { @MainActor in
      _ = try? await TiebaInAppBrowser.open(
        urlString: urlString,
        controlsColor: nil,
        dismissButtonStyle: .done,
        presentationStyle: .overFullScreen,
        enableBarCollapsing: false,
        readerMode: false
      )
    }
  }

  /// 非可信导航外开（原 openExternal：一次页面生命周期内只开一次）。
  private func openExternal(_ urlString: String) {
    guard !externalOpened else { return }
    externalOpened = true
    openInBrowser(urlString)
  }

  // MARK: - 可信域名

  /// 与旧实现的可信域名判定同义：hostname 等于宿或为其子域。
  /// 安全审计 S1：scheme 必须是 https。host 白名单只约束"域名"，`http://` 可被
  /// 中间人改写、`file:`/自定义 scheme 根本不是网页；只查 host 会让这些内容在
  /// 应用 WebView 里以可信身份加载。
  static func isTrustedWebURL(_ rawURL: String) -> Bool {
    guard let components = URLComponents(string: rawURL),
      components.scheme?.lowercased() == "https",
      let host = components.host?.lowercased(), !host.isEmpty
    else { return false }
    return trustedHosts.contains { host == $0 || host.hasSuffix(".\($0)") }
  }
}

// MARK: - WKNavigationDelegate

extension TiebaWebViewController: WKNavigationDelegate {
  func webView(
    _ webView: WKWebView,
    decidePolicyFor navigationAction: WKNavigationAction,
    decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
  ) {
    let request = navigationAction.request
    // 非 http(s) 的自定义 scheme（weixin:// taobao:// bilibili://…）：WKWebView 自己
    // 处理不了。安全审计 S2：不能无条件交给 UIApplication——页面里的链接可借此
    // 静默唤起任意 App / 系统动作；只认用户真的点了链接（linkActivated），档位由
    // tiebaExternalSchemeVerdict 决定（直开/确认/拒绝），iframe 里的 data:/about:
    // 之类别误伤。
    if navigationAction.navigationType == .linkActivated,
      let url = request.url, let scheme = url.scheme?.lowercased(),
      scheme != "http", scheme != "https"
    {
      decisionHandler(.cancel)
      TiebaLinkOpener.openExternalScheme(url)
      return
    }
    // isTopFrame 判据与旧实现一致：请求 URL == 主文档 URL = 顶层导航。
    let isTopFrame = request.url == request.mainDocumentURL
    guard isTopFrame else {
      // 子资源（图片/脚本/XHR/iframe）一律放行。
      decisionHandler(.allow)
      return
    }
    let urlString = request.url?.absoluteString ?? ""
    guard Self.isTrustedWebURL(urlString) else {
      // 外部链接交给系统浏览器，禁止在应用 WebView 内继续加载。
      openExternal(urlString)
      decisionHandler(.cancel)
      return
    }
    decisionHandler(.allow)
  }

  func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
    activeNavigation = navigation
    // 原 onLoadStart：loading=true + 导航状态同步（onNavigationStateChange）。
    isLoading = true
    failedURL = nil
    errorView.isHidden = true
    syncNavigationState()
    updateChrome()
    progressBar.reveal()
    progressBar.setProgress(CGFloat(webView.estimatedProgress))
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    guard activeNavigation === navigation else { return }
    activeNavigation = nil
    isLoading = false
    failedURL = nil
    errorView.isHidden = true
    syncNavigationState()
    updateChrome()
    progressBar.setProgress(1)
    finishProgressBar(animated: true)
  }

  func webView(
    _ webView: WKWebView,
    didFailProvisionalNavigation navigation: WKNavigation!,
    withError error: Error
  ) {
    finishFailedNavigation(navigation, error: error)
  }

  /// 已提交导航中途失败（didFailProvisionalNavigation 之外的那半）：原 onLoadEnd
  /// 在 loadingError 路径同样触发，不收尾就会留一个永远转的加载条。
  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
    finishFailedNavigation(navigation, error: error)
  }

  private func finishFailedNavigation(_ navigation: WKNavigation?, error: Error) {
    guard activeNavigation === navigation else { return }
    activeNavigation = nil
    isLoading = false
    updateChrome()
    finishProgressBar(animated: true)
    let failure = error as NSError
    if failure.domain == NSURLErrorDomain && failure.code == NSURLErrorCancelled { return }
    if failure.domain == "WebKitErrorDomain" && [101, 102].contains(failure.code) { return }
    showLoadFailure(error)
  }

  /// 加载失败页 = 统一空态（图标 / 标题 / 说明 / 重试 + 返回，Token 由 TiebaStateContentView 提供）。
  private func showLoadFailure(_ error: Error) {
    let failing = (error as NSError).userInfo[NSURLErrorFailingURLStringErrorKey] as? String
    failedURL = failing.flatMap { Self.isTrustedWebURL($0) ? $0 : nil }
      ?? webView.url?.absoluteString ?? (url.isEmpty ? Self.defaultURL : url)
    let message = TiebaErrorCopy.message(for: error)
    let failure = TiebaContentUnavailable.failurePresentation(for: message)
    errorView.state = .custom(
      image: failure.symbol,
      text: failure.title,
      secondary: message.isEmpty ? "请检查网络连接后重试" : message,
      buttons: [
        TiebaStateButton(raw: ["id": "retry", "title": "重试", "style": "borderedProminent"]),
        TiebaStateButton(raw: ["id": "back", "title": "返回", "style": "bordered"]),
      ]
    )
    errorView.isHidden = false
    updateChrome()
  }

  /// target="_blank" / window.open：单标签浏览器就地加载，不返回新 WebView
  ///（旧行为是点了什么都不发生）。
  func webView(
    _ webView: WKWebView,
    createWebViewWith configuration: WKWebViewConfiguration,
    for navigationAction: WKNavigationAction,
    windowFeatures: WKWindowFeatures
  ) -> WKWebView? {
    if navigationAction.targetFrame == nil {
      webView.load(navigationAction.request)
    }
    return nil
  }

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    // 渲染进程崩溃：恢复加载态并 reload（避免黑屏 + 假 loading 结束）。
    isLoading = true
    updateChrome()
    progressBar.reveal()
    progressBar.setProgress(CGFloat(webView.estimatedProgress))
    webView.reload()
  }
}

// MARK: - WKUIDelegate（页面内 JS 对话框，按钮文案与旧实现一致）

extension TiebaWebViewController: WKUIDelegate {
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
      alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in
        completionHandler(nil)
      })
    }
  }

  private func presentJavaScriptPanel(message: String, actions: @escaping (UIAlertController) -> Void) {
    let alert = UIAlertController(title: "", message: message, preferredStyle: .alert)
    actions(alert)
    (TiebaTopViewController.find() ?? self).present(alert, animated: true)
  }
}

// MARK: - WKHTTPCookieStoreObserver

extension TiebaWebViewController: WKHTTPCookieStoreObserver {
  func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
    // WK 侧 cookie 变化 → 写回 Foundation 存储（旧实现 cookie 变化回调同款）。
    // 安全审计 S3：WebView 里的第三方资源（广告/统计/iframe）也会触发这里，原实现
    // 全量写回，等于把第三方 cookie 灌进进程级共享存储（之后所有 WebView/URLSession
    // 都能看到）。只回写百度系域。
    cookieStore.getAllCookies { cookies in
      for cookie in cookies where tiebaIsSharedCookieDomain(cookie) {
        HTTPCookieStorage.shared.setCookie(cookie)
      }
    }
  }
}

// MARK: - 工具栏图标按钮

/// 工具栏图标按钮（原 HdrPressable + SymbolView）。
///
/// 图标在固定图槽中保持原始比例。
/// 按压反馈：M-B 起接 TiebaLiquidAnimation.press（0.97 液态缩放，只动 layer.transform）；
/// 高速滚动期 TiebaMotionWiring.isPressFeedbackAnimated=false 直接落终值，RM 由组件内部兜底。
final class TiebaToolbarIconButton: UIButton {
  var onTap: (() -> Void)?
  private static let minHitTarget: CGFloat = 44

  /// 图槽 = 容器边长；命中区外扩到 44pt，视觉尺寸不变。
  private let glyphView = UIImageView()

  init(symbol: String, slot: CGFloat, label: String) {
    super.init(frame: .zero)
    isAccessibilityElement = true
    accessibilityLabel = label
    accessibilityTraits = .button
    glyphView.contentMode = .scaleAspectFit
    glyphView.image = UIImage(
      systemName: symbol,
      withConfiguration: UIImage.SymbolConfiguration(pointSize: UIFont.systemFontSize)
    )
    glyphView.tintColor = .label  // colors.text
    glyphView.translatesAutoresizingMaskIntoConstraints = false
    glyphView.isUserInteractionEnabled = false
    addSubview(glyphView)
    NSLayoutConstraint.activate([
      glyphView.centerXAnchor.constraint(equalTo: centerXAnchor),
      glyphView.centerYAnchor.constraint(equalTo: centerYAnchor),
      glyphView.widthAnchor.constraint(equalToConstant: slot),
      glyphView.heightAnchor.constraint(equalToConstant: slot),
    ])
    addTarget(self, action: #selector(handleTap), for: .touchUpInside)
    addTarget(self, action: #selector(handlePressDown), for: [.touchDown, .touchDragEnter])
    addTarget(
      self,
      action: #selector(handlePressUp),
      for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit]
    )
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// 视觉 40×40（slot 22）：命中区外扩到 44×44，左右各 2pt 正好吃掉相邻
  /// 按钮间 4pt 间距，不互相抢触摸也不改布局。
  override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
    guard isUserInteractionEnabled, !isHidden, alpha > 0.01 else { return false }
    let dx = max((Self.minHitTarget - bounds.width) / 2, 0)
    let dy = max((Self.minHitTarget - bounds.height) / 2, 0)
    return bounds.insetBy(dx: -dx, dy: -dy).contains(point)
  }

  @objc private func handleTap() { onTap?() }

  @objc private func handlePressDown() {
    TiebaLiquidAnimation.press(self, isPressed: true, animated: TiebaMotionWiring.isPressFeedbackAnimated)
  }

  @objc private func handlePressUp() {
    TiebaLiquidAnimation.press(self, isPressed: false, animated: TiebaMotionWiring.isPressFeedbackAnimated)
  }
}
