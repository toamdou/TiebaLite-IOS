// 从 TiebaPhotoBrowser.swift 拆出（H10 千行文件拆分）：浏览会话（转场与手势状态机）。
// 纯搬运：整类型逐字搬走。

import JXPhotoBrowser
import Nuke
import UIKit

@MainActor
final class TiebaPhotoBrowserSession: NSObject, @preconcurrency JXPhotoBrowserDelegate {
  let items: [TiebaPhotoItem]
  let initialIndex: Int
  let contextTitle: String?
  /// 手动「查看原图」的页（下标集合）：这些页改用原图档重载，菜单项随之消失
  ///（旧查看器的 manualOriginalPages，逐页生效、翻页不回退）。
  private var manualOriginalPages: Set<Int> = []
  private weak var host: UIViewController?
  private(set) var browser: TiebaPhotoBrowserViewController?
  private let actions = TiebaPhotoBrowserActionController()

  private let transitionFrame: CGRect?
  /// 初始页以外的退出重算查询（见 SourceFrameProvider）；nil = 只认初始页几何。
  private let sourceFrameProvider: TiebaPhotoBrowser.SourceFrameProvider?
  /// 被点那一格已加载的压缩图（权威转场源）；nil = 退回窗口扫描找源图视图。
  private let sourceImage: UIImage?
  /// 被点那一格的圆角（调用方点名，权威几何）；nil = 退回窗口层级扫描。
  private let sourceCornerRadius: CGFloat?
  /// 展示完成回调（见 TiebaPhotoBrowser.present）；触发一次后即清空。
  private var onPresented: (@MainActor @Sendable () -> Void)?
  /// 关闭回调（见 TiebaPhotoBrowser.present）；触发一次即丢（会话随即释放）。
  private var onClose: (@MainActor @Sendable () -> Void)?
  private var sourceThumbnailView: TiebaPhotoSourceThumbnailView?
  /// 仅供没有动态来源的首次进场使用。
  private var sourceThumbnailInitialFrame: CGRect?
  // 行号会被复用。只允许返回打开时已确认的同一视图和位图，不持有列表资源。
  private struct Source {
    weak var view: UIImageView?
    weak var image: UIImage?
    weak var row: AnyObject?
  }
  private var sources: [Int: Source] = [:]
  /// 进场黑底（撤除见 removePresentBackdrop）。
  private var presentBackdrop: UIView?

  /// 会话级预取器：列表预取在查看器打开期间暂停（TiebaKindListView:727），
  /// 查看器自己按同一像素尺寸预取相邻页，翻页不再空转等 willDisplay 才发请求。
  private let prefetcher = TiebaNuke.makePrefetcher()
  /// 当前已交给预取器的请求（按缓存键记账）：翻页只增量 stop/start 差集，避免整批取消重发。
  private var prefetchedRequests: [ImageCacheKey: ImageRequest] = [:]

  private var chrome: TiebaPhotoBrowserChromeOverlay?
  private var indicator: JXPageIndicatorOverlay?
  private var chromeVisible = true
  private var hasAppeared = false
  private var draggingToDismiss = false
  private var readingPositions: [Int: CGFloat] = [:]
  private var chromeAutoHideWorkItem: DispatchWorkItem?
  private var lastSafeAreaInsets: UIEdgeInsets = .zero
  private var didFinish = false

  /// 长按菜单项 = 旧查看器 VIEWER_IMAGE_ACTIONS（旧实现 74-78）：
  /// 保存 / 保存原图 / 分享 / 查看原图（末项逐页追加，见旧实现 1282-1288）。
  /// 动作在原生执行（TiebaPhotoBrowserActionController），不再上报上层；「保存原图」
  /// 需要 originUrl、「查看原图」需要服务端 showOriginalBtn（缺失时该项不展示，
  /// 见 TiebaPhotoItem）。
  /// 改前症状：动作 id 以裸字符串（save / save-original / view-original / share）在四个类型间
  /// 流转，`perform` 用 `default: break` 收尾 ⇒ 拼错或新增动作是**静默无反应**。
  /// 改后行为：动作收敛成本枚举，菜单表/过滤/执行三处都吃它；Vendor 边界（cell 回传的字符串）
  /// 只解析一次，未知值走 assertionFailure 而不是静默丢弃。
  static let menuActions: [(action: TiebaPhotoBrowserAction, title: String, icon: String)] = [
    (action: .save, title: "保存图片", icon: "square.and.arrow.down"),
    (action: .saveOriginal, title: "保存原图", icon: "arrow.down.to.line"),
    (action: .viewOriginal, title: "查看原图", icon: "photo"),
    (action: .share, title: "分享图片", icon: "square.and.arrow.up"),
  ]

  init(
    items: [TiebaPhotoItem],
    initialIndex: Int,
    transition: TiebaPhotoTransition,
    sourceImage: UIImage?,
    sourceFrameProvider: TiebaPhotoBrowser.SourceFrameProvider?,
    sourceCornerRadius: CGFloat?,
    onClose: (@MainActor @Sendable () -> Void)?,
    onPresented: (@MainActor @Sendable () -> Void)?,
    host: UIViewController
  ) {
    self.items = items
    self.sourceImage = sourceImage
    self.initialIndex = initialIndex
    self.host = host
    self.contextTitle = transition.contextTitle
    self.transitionFrame = transition.frame
    self.sourceFrameProvider = sourceFrameProvider
    self.sourceCornerRadius = sourceCornerRadius
    self.onClose = onClose
    self.onPresented = onPresented
    super.init()
    for name in [UIAccessibility.voiceOverStatusDidChangeNotification,
      UIAccessibility.switchControlStatusDidChangeNotification] {
      NotificationCenter.default.addObserver(self, selector: #selector(readingModeChanged), name: name, object: nil)
    }
  }

  // MARK: 启动 / 收尾

  func start() -> Bool {
    guard let host else { return false }
    // UIViewController.view 在 Swift 里是隐式解包可选：显式标注类型避免
    // `host.view.window` 被推成 Optional 链。
    let hostView: UIView = host.view
    guard hostView.tiebaIsOnScreen else { return false }

    let browser = TiebaPhotoBrowserViewController()
    browser.delegate = self
    browser.initialIndex = initialIndex
    // 减少动态：直接无动画进出（旧查看器 reduceMotion 下也是瞬时开关）。
    browser.transitionType = TiebaReduceMotion.isEnabled ? .none : .zoom
    browser.scrollDirection = .horizontal
    // 循环翻页至少要两张：单张会被循环虚拟数据源复制成 10 个同图页，滑一下只是
    // 同一张重载一次（长图尤其明显）。回弹拖动一并关掉——单张不该有左右位移。
    let hasMultipleItems = items.count > 1
    browser.isLoopingEnabled = hasMultipleItems
    browser.collectionView.bounces = hasMultipleItems
    browser.isDismissGestureEnabled = true
    browser.register(
      TiebaPhotoBrowserImageCell.self,
      forReuseIdentifier: TiebaPhotoBrowserImageCell.tiebaReuseIdentifier
    )
    browser.onDismissed = { [weak self] in self?.finish() }
    browser.onSafeAreaInsetsDidChange = { [weak self] insets in self?.applySafeArea(insets) }
    browser.onDidAppear = { [weak self] in
      guard let self else { return }
      self.hasAppeared = true
      self.draggingToDismiss = false
      // JX 的淡入/淡出会修改根视图 alpha，玻璃只在稳定的层级中挂载。
      if let browser = self.browser, let chrome = self.chrome, chrome.superview == nil {
        browser.addOverlay(chrome)
        if let indicator = self.indicator, indicator.superview === browser.view {
          browser.view.insertSubview(chrome, belowSubview: indicator)
        }
      }
      self.updateChrome()
      self.removePresentBackdrop()
      self.prefetchNeighbors(of: self.browser?.pageIndex ?? self.initialIndex)
      // 展示完成回调只发一次（viewDidAppear 在转场动画结束后才到）。
      let presented = self.onPresented
      self.onPresented = nil
      presented?()
    }
    self.browser = browser

    installSourceThumbnail(hostView: hostView)
    rememberVisibleSources(in: hostView)
    installPresentBackdrop(on: browser)

    let indicator = JXPageIndicatorOverlay()
    indicator.hidesForSinglePage = true
    indicator.position = .bottom(padding: 56)
    // 页码点：白/低对比白（增强对比自动提高），不另占 VoiceOver 焦点——
    // 顶栏中心已聚合成「第 n 张，共 m 张 + 标题」的单一可访问单元，单元格图片本身
    // 也带页码标签，避免重复朗读。
    indicator.pageControl.currentPageIndicatorTintColor = TiebaMediaVisual.pageIndicatorCurrent
    indicator.pageControl.pageIndicatorTintColor = TiebaMediaVisual.pageIndicatorInactive
    indicator.pageControl.isAccessibilityElement = false
    self.indicator = indicator

    let chrome = TiebaPhotoBrowserChromeOverlay(title: contextTitle)
    chrome.onClose = { [weak self] in self?.browser?.dismissSelf() }
    chrome.onToggleGIF = { [weak self] in
      guard let self, let browser = self.browser, let cell = self.currentCell,
            cell.displayedIndex == browser.pageIndex, !self.draggingToDismiss,
            !browser.collectionView.isDragging, !browser.collectionView.isDecelerating else { return }
      cell.toggleGIF()
    }
    chrome.onAction = { [weak self] action in
      guard let self, self.hasAppeared, !self.draggingToDismiss, let browser = self.browser,
            !browser.collectionView.isDragging, !browser.collectionView.isDecelerating else { return }
      let index = browser.pageIndex
      guard self.items.indices.contains(index), self.currentCell?.displayedIndex == index else { return }
      if action == .viewOriginal {
        self.showOriginal(at: index)
        return
      }
      self.actions.perform(action: action, item: self.items[index]) { [weak self] in
        self?.chrome?.shareAnchor
      }
    }
    chrome.setVisible(false)
    indicator.pageControl.isHidden = true
    browser.onWillDisappear = { [weak self] in
      guard let self else { return }
      self.hasAppeared = false
      self.updateChrome()
      if let chrome = self.chrome { self.browser?.removeOverlay(chrome) }
    }
    browser.addOverlay(indicator)
    self.chrome = chrome

    let events = TiebaPhotoBrowserEventOverlay()
    events.onPageChanged = { [weak self] index in
      guard let self else { return }
      self.updateGIFPlayback()
      self.scheduleChromeAutoHide()
      self.prefetchNeighbors(of: index)
    }
    browser.addOverlay(events)

    // 保存/分享胶囊提示（进度/结果）挂在浏览器 view 顶层。
    let pillHost: UIView = browser.view
    actions.presenter = browser
    actions.attach(to: pillHost)

    // 转场期间容器帧只许露出黑：浏览器自身视图恒为黑底（与 installPresentBackdrop
    // 的黑底同一语义）。present/dismiss 的动画帧里若容器做 alpha/圆角补间，透出来的
    // 始终是黑，而不是下层列表/帖子页——用户反馈的「开图、关图时页面闪一下」。
    browser.view.backgroundColor = TiebaMediaVisual.immersiveBackground
    // 模态覆盖统一在这里成对登记（查看器所有入口共用）：底层列表仍在 window 内，
    // 仅靠离屏/可见性判定拦不住，GIF/内联视频/语音会在 modality 打开期间继续跑。
    TiebaGIFPauseGate.shared.pause(.photoBrowser)
    TiebaAudioSession.cancelInterruptedPlayback()
    TiebaThreadMediaCoordinator.shared.setModalSuspended(true)
    browser.present(from: host)
    // 防御：宿主已在转场中/被别的 present 抢占时 UIKit 会丢弃本次展示，
    // 此时不会有 viewDidDisappear 回调 → 静态会话永不释放（后续 present
    // 全被拒）。下一 runloop 校验 present 链，未接上就按关闭收尾。
    DispatchQueue.main.async { [weak self] in
      guard let self, let browser = self.browser else { return }
      if browser.presentingViewController == nil && !browser.isBeingPresented {
        self.finish()
      }
    }
    return true
  }

  func dismiss(animated: Bool) {
    guard let browser else { return }
    if !animated {
      // 关掉转场代理，让 UIKit 走无动画拆除（reduceMotion 直关路径）。
      browser.transitioningDelegate = nil
      browser.transitionType = .none
    }
    browser.dismissSelf()
  }

  private func finish() {
    guard !didFinish else { return }
    didFinish = true
    sourceThumbnailView?.removeFromSuperview()
    sourceThumbnailView = nil
    removePresentBackdrop()
    prefetcher.stopPrefetching()
    prefetchedRequests.removeAll(keepingCapacity: false)
    chromeAutoHideWorkItem?.cancel()
    chromeAutoHideWorkItem = nil
    browser = nil
    // 与 start() 成对解除：模态关闭后底层 GIF/视频/语音恢复结算（Reason 集合幂等）。
    TiebaGIFPauseGate.shared.resume(.photoBrowser)
    TiebaThreadMediaCoordinator.shared.setModalSuspended(false)
    // 关闭回调（宿主恢复打开期间暂停的状态）：与旧 onEvent 同时点、同线程（主）。
    let close = onClose
    onClose = nil
    close?()
    TiebaPhotoBrowser.sessionDidFinish()
  }

  // MARK: 源缩略图桥

  private static func rowModel(containing view: UIView) -> AnyObject? {
    var ancestor = view.superview
    while let current = ancestor {
      if let feed = current as? TiebaFeedRowView { return feed.model }
      if let post = current as? TiebaPostRowView { return post.model }
      ancestor = current.superview
    }
    return nil
  }

  private func rememberVisibleSources(in host: UIView) {
    guard sourceThumbnailView != nil, let sourceFrameProvider, let window = host.window else { return }
    // 限定回查范围，长相册更远的页面普通退出。只遍历一次宿主层级。
    var frames: [Int: CGRect] = [:]
    for index in max(0, initialIndex - 8)...min(items.count - 1, initialIndex + 8) {
      if let frame = sourceFrameProvider(index), !frame.isEmpty, window.bounds.contains(frame) {
        frames[index] = frame
      }
    }
    func visit(_ view: UIView) {
      guard !frames.isEmpty, !view.isHidden, view.alpha > 0.01 else { return }
      if let target = view as? UIImageView, let image = target.image {
        let frame = target.convert(target.bounds, to: window)
        if let index = frames.first(where: { Self.matches(frame, $0.value) })?.key,
           let row = Self.rowModel(containing: target) {
          sources[index] = Source(view: target, image: image, row: row)
          frames[index] = nil
        }
      }
      for child in view.subviews { visit(child) }
    }
    visit(host)
  }

  private static func matches(_ a: CGRect, _ b: CGRect) -> Bool {
    abs(a.width - b.width) <= 2 && abs(a.height - b.height) <= 2
      && hypot(a.midX - b.midX, a.midY - b.midY) <= 2
  }

  /// 建临时源缩略图：几何 + 垫图取自**被点那一格已加载的压缩图**（调用方点名，
  /// 权威源；横滑带格 / 单图 / 九宫格同一条路径）。它恒隐藏，只承担转场起止几何，
  /// 由 JXZoomPresentAnimator 拿它的 image 做"缩略图放大到全屏"的缩放动画。
  ///
  /// 12-03 起这里有了第二职责：**喂给转场的必须是完整构图**（见 `transitionImage`）。
  /// 列表位图对极端长图会退回裁切兜底（`TiebaNuke.TiebaAspectPreservingDisplayResize`），
  /// 再拿它当 zoom 首帧就会出现"先放大裁切图、完整图到了四周突然多出来"。
  ///
  /// ⚠️ 源图拿不到时**不装缩略图**（框架降级 Fade）。绝不按矩形截屏：那截到的是
  /// "那个矩形位置上的屏幕内容"，源图未解析时会露出整张卡片（真机实证）。
  private func installSourceThumbnail(hostView: UIView) {
    guard let window = hostView.window else { return }
    let resolved: (frame: CGRect, image: UIImage?)
    if let sourceImage, let frame = transitionFrame, frame.width >= 2, frame.height >= 2 {
      resolved = (frame, sourceImage)
    } else if let scanned = transitionSource(in: window) {
      resolved = (scanned.frame, scanned.image)
    } else {
      return
    }
    guard resolved.frame.width >= 2, resolved.frame.height >= 2,
          resolved.frame.width.isFinite, resolved.frame.height.isFinite else { return }
    let item = items.indices.contains(initialIndex) ? items[initialIndex] : nil
    guard let image = transitionImage(fallback: resolved.image, item: item, hostView: hostView) else {
      return
    }

    let thumbView = TiebaPhotoSourceThumbnailView(frame: hostView.convert(resolved.frame, from: nil))
    thumbView.image = image
    thumbView.contentMode = .scaleAspectFill
    thumbView.clipsToBounds = true
    thumbView.backgroundColor = .clear
    thumbView.isUserInteractionEnabled = false
    thumbView.isHidden = true
    // 10-10：转场起手必须与列表里那张缩略图**完全同形**，圆角也算形的一部分。
    // 不改的话，放大动画的第一帧是方角图，紧接着落进圆角/方角的查看器，看起来像
    // "图闪了一下"。圆角优先用调用方点名的值（源 Cell 自己知道，O(1)）；没传才退回
    // 窗口层级扫描（整棵视图树 DFS，点图时同步执行，能省则省）。
    let sourceRadius = sourceCornerRadius
      ?? TiebaPhotoBrowserSession.cornerRadius(at: resolved.frame, in: window)
    thumbView.layer.cornerRadius = sourceRadius
    thumbView.layer.cornerCurve = .continuous
    hostView.addSubview(thumbView)
    sourceThumbnailView = thumbView
    // 点击几何只在首次进场有效。
    sourceThumbnailInitialFrame = thumbView.frame
  }

  /// 转场首帧用图：**完整构图优先**，绝不在 present 主线程同步解原始字节。
  ///
  /// 顺序：
  /// 1. 展示档已在 Nuke 内存缓存（二次点开 / 预取命中）→ 直接用它。它就是查看器
  ///    首帧（`TiebaPhotoBrowserImageCell.configure` 里同一个 request 命中缓存），
  ///    落地时不换图、不闪，清晰度也够；
  /// 2. 缓存未命中 → 回退列表那张已加载位图（绝不在 present 主线程同步 ImageIO
  ///    解原始字节：那是文件读 + 600px 解码，点开瞬间卡一帧）。查看器落地后会按正常
  ///    加载链路取完整大图。
  private func transitionImage(
    fallback: UIImage?,
    item: TiebaPhotoItem?,
    hostView: UIView
  ) -> UIImage? {
    guard let fallback, let item else { return fallback }
    // 与 cell 配置时的 `downsamplingPixelSize(for:)` 同口径（present 之前 browser.view
    // 还没布局，用窗口尺寸代替；查看器全屏 present，present 之后两者相等）。
    let containerSize = hostView.window?.bounds.size ?? hostView.bounds.size
    let request = TiebaPhotoBrowserImageLoader.request(
      item,
      pixelSize: Self.expectedDisplayPixelSize(for: hostView),
      containerSize: containerSize
    )
    if let cached = TiebaNuke.pipeline.cache[request] {
      return cached.image
    }
    return fallback
  }

  /// 与 `downsamplingPixelSize(for:)` 同口径的屏幕像素尺寸（present 之前浏览器 view
  /// 还没布局，用宿主窗口尺寸 × 屏幕 scale 代替）。
  private static func expectedDisplayPixelSize(for hostView: UIView) -> CGSize {
    let size = hostView.window?.bounds.size ?? hostView.bounds.size
    let scale = TiebaPhotoBrowserSession.displayScale(for: hostView)
    return CGSize(width: max(size.width, 1) * scale, height: max(size.height, 1) * scale)
  }

  /// 未提供位图时只接受与点击框重合的图，避免拿同尺寸邻图或卡片内头像垫底。
  private func transitionSource(in window: UIWindow) -> (frame: CGRect, image: UIImage?)? {
    guard let rect = transitionFrame, rect.width >= 2, rect.height >= 2,
          rect.width.isFinite, rect.height.isFinite else { return nil }
    if let near = TiebaPhotoBrowserSession.imageView(matching: rect, in: window) {
      return (rect, near.image)
    }
    return nil
  }

  /// 与 rect 同尺寸、离 rect 中心最近的可见图片视图（尺寸差 ≤2pt）：揭示移位后
  /// 的矩形只与真图差一个纵向位移，取最近者避免抓到别处尺寸相同的图。
  private static func imageView(matching rect: CGRect, in window: UIWindow) -> UIImageView? {
    let center = CGPoint(x: rect.midX, y: rect.midY)
    return bestImageView(in: window) { _, frame in
      guard abs(frame.width - rect.width) <= 2, abs(frame.height - rect.height) <= 2 else {
        return nil
      }
      let distance = hypot(frame.midX - center.x, frame.midY - center.y)
      return distance <= 2 ? -distance : nil
    }
  }

  /// 转场起点的圆角（10-10）：找窗口里与该矩形同尺寸的图片视图，再沿父链找**最近一个
  /// 真的在裁剪且圆角非 0** 的视图 —— 圆角常常挂在容器上（图片视图自己 masksToBounds
  /// 为 false），只读图片视图本身会漏掉。
  /// 找不到 / 全为 0 → 0（矩形本来就不是圆角图，方角就是正确起手形）。
  private static func cornerRadius(at rect: CGRect, in window: UIWindow) -> CGFloat {
    guard let view = imageView(matching: rect, in: window) else { return 0 }
    var current: UIView? = view
    var unclipped: CGFloat = 0
    while let candidate = current {
      let radius = candidate.layer.cornerRadius
      if radius > 0 {
        if candidate.clipsToBounds { return radius }
        // 列表行/回复格的圆角是**烘焙进位图**的：图片视图自己 clipsToBounds = false，
        // 只留 cornerRadius 给占位底色（见 TiebaPostRowView 的挂图注释）。
        // 视觉上那张图就是圆角的，所以这里要记下来当兜底 —— 否则转场终点是方角，
        // 落地那一帧真缩略图的四角才"啪"地补上。
        if unclipped == 0 { unclipped = radius }
      }
      current = candidate.superview
    }
    return unclipped
  }

  /// 遍历窗口层级里可见、有图、尺寸非空的图片视图，交给 score 打分取最大者
  /// （score 返回 nil = 不合格）。窗口树数百个视图，present 一次的量级。
  private static func bestImageView(
    in window: UIWindow,
    score: (UIImageView, CGRect) -> CGFloat?
  ) -> UIImageView? {
    var best: (view: UIImageView, score: CGFloat)?
    func walk(_ view: UIView) {
      for sub in view.subviews where !sub.isHidden && sub.alpha > 0.01 {
        if let imageView = sub as? UIImageView, imageView.image != nil, !imageView.bounds.isEmpty,
           let value = score(imageView, sub.convert(sub.bounds, to: window)),
           best == nil || value > best!.score {
          best = (imageView, value)
        }
        walk(sub)
      }
    }
    walk(window)
    return best?.view
  }

  static func displayScale(for view: UIView) -> CGFloat {
    if let scale = view.window?.screen.scale, scale > 0 { return scale }
    let traitScale = view.traitCollection.displayScale
    return traitScale > 0 ? traitScale : 1
  }

  // MARK: 进场黑底

  /// 框架 Zoom 进场从 clear 渐变到 black（JXZoomPresentAnimator.swift:75），这
  /// 0.25s 下层列表的卡片（连文字）会透出来，像"先飞卡片再飞图"。垫一层不透明
  /// 黑底把进场起始帧限成"源图 + 黑底"，进场一结束即撤（下拉的渐透手感不变）。
  /// 2026-12 视觉规范：纯黑沉浸底，不再叠源图模糊装饰层（不依赖旧图/装饰）。
  private func installPresentBackdrop(on browser: JXPhotoBrowserViewController) {
    let backdrop = UIView()
    backdrop.backgroundColor = TiebaMediaVisual.immersiveBackground
    backdrop.frame = browser.view.bounds
    backdrop.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    backdrop.isUserInteractionEnabled = false
    browser.view.insertSubview(backdrop, at: 0)
    presentBackdrop = backdrop
  }

  private func removePresentBackdrop() {
    presentBackdrop?.removeFromSuperview()
    presentBackdrop = nil
  }

  // MARK: 相邻页预取

  /// 预取 index ± 2（循环模式下取环绕页）：请求形态必须与展示完全一致
  /// （同一 URL + 同一处理器），否则内存缓存键不同、预取无效；页码变化重置任务集。
  ///
  /// 10-14：窗口由 ±1 扩到 ±2（知识库口径「前后各两张」）。原来的 ±1 在**快速连翻**时
  /// 不够：一次翻两页（双指/连点）就会撞上没预取的页，出现"白一帧再出图"。
  /// ±2 的代价是同时在途的降采样请求从 2 条涨到 4 条，仍在 Nuke 的并发上限内。
  private func prefetchNeighbors(of index: Int) {
    guard let browser, items.count > 1,
          TiebaPreferenceSnapshot.string("dataSaverMode") != "lite",
          TiebaPreferenceSnapshot.string("imageLoadType") != "all_no",
          !TiebaPreferenceSnapshot.bool("hideMedia", default: false) else {
      prefetcher.stopPrefetching()
      prefetchedRequests.removeAll(keepingCapacity: false)
      return
    }
    // 网络压力：离线/低数据/低电量模式不预取；蜂窝/热点只保 ±1（别在昂贵链路上一次预取 4 张）。
    let network = TiebaNetworkMonitor.shared.snapshot()
    guard TiebaNuke.isAppActive, !ProcessInfo.processInfo.isLowPowerModeEnabled,
          network.isConnected, !network.isConstrained else {
      prefetcher.stopPrefetching()
      prefetchedRequests.removeAll(keepingCapacity: false)
      return
    }
    let offsets = network.isExpensive ? [-1, 1] : [-2, -1, 1, 2]
    let pixelSize = downsamplingPixelSize(for: browser)
    var indexes = Set<Int>()
    for offset in offsets {
      let neighbor = (index + offset + items.count) % items.count
      indexes.insert(neighbor)
    }
    indexes.remove(index)
    // 条目本来就少时别把全部页都预取（等于一次性全解码）。
    // 距离按环绕计算：index 0 的 −1 邻居是 count−1，直接用 abs 会把这一侧误删。
    if items.count <= 4 {
      let count = items.count
      indexes = indexes.filter {
        let distance = abs($0 - index)
        return min(distance, count - distance) <= 1
      }
    }
    // 预取与展示必须同键：处理器由同一个工厂按（item 比例 + 展示框）算，
    // 容器尺寸取与 willDisplay 同一份（browser.view.bounds.size）。
    let containerSize = browser.view.bounds.size
    var desired: [ImageCacheKey: ImageRequest] = [:]
    for target in indexes {
      // [R3-4] 必须走 displayItem(at:)：长按"查看原图"过的页是按原图档展示的，
      // 预取若用原始 items 就取了大图档 —— Nuke 缓存键含 URL，两档永不相等，
      // 下载/解码/占缓存全白做，翻回时 willDisplay 再发一次真实请求。
      // 昂贵链路（蜂窝/热点）下本方法已把窗口缩到 ±1 并显式放行，用 userInfo 标记
      // 告诉 delegate 不要按「低优预取 = 仅 Wi-Fi」一刀切拒绝（userInfo 不影响缓存键）。
      let request = TiebaNuke.allowingExpensiveNetworkPrefetch(
        TiebaPhotoBrowserImageLoader.request(
          displayItem(at: target),
          pixelSize: pixelSize,
          containerSize: containerSize
        )
      )
      desired[TiebaNuke.pipeline.cache.makeImageCacheKey(for: request)] = request
    }
    let removed = prefetchedRequests.keys.filter { desired[$0] == nil }
    let added = desired.keys.filter { prefetchedRequests[$0] == nil }
    if !removed.isEmpty {
      prefetcher.stopPrefetching(with: removed.compactMap { prefetchedRequests[$0] })
    }
    if !added.isEmpty {
      prefetcher.startPrefetching(with: added.compactMap { desired[$0] })
    }
    prefetchedRequests = desired
  }

  // MARK: JXPhotoBrowserDelegate

  func numberOfItems(in browser: JXPhotoBrowserViewController) -> Int {
    items.count
  }

  func photoBrowser(
    _ browser: JXPhotoBrowserViewController,
    cellForItemAt index: Int,
    at indexPath: IndexPath
  ) -> JXPhotoBrowserAnyCell {
    let cell = browser.dequeueReusableCell(
      withReuseIdentifier: TiebaPhotoBrowserImageCell.tiebaReuseIdentifier,
      for: indexPath
    )
    if let imageCell = cell as? TiebaPhotoBrowserImageCell {
      imageCell.onSingleTap = { [weak self, weak imageCell] in
        guard let self, let imageCell, self.currentCell === imageCell,
              imageCell.displayedIndex == index else { return }
        self.toggleChrome()
      }
      imageCell.onGIFChanged = { [weak self, weak imageCell] in
        guard let self, let imageCell, self.currentCell === imageCell else { return }
        if imageCell.gifPlaying == false { self.setChromeVisible(true) }
        else { self.updateGIFPlayback() }
      }
      imageCell.onMenuAction = { [weak self, weak imageCell] rawAction in
        guard let self, let imageCell, self.currentCell === imageCell, imageCell.displayedIndex == index,
              self.items.indices.contains(index), self.browser?.pageIndex == index,
              !self.draggingToDismiss else { return }
        // Vendor 边界：cell 回传的是字符串，进业务层前收敛成枚举（未知值不再静默吞掉）。
        guard let action = TiebaPhotoBrowserAction(rawValue: rawAction) else {
          assertionFailure("未知的查看器动作：\(rawAction)")
          return
        }
        // 「查看原图」是视图状态（逐页切档 + 重载），不是保存/分享那类动作。
        if action == .viewOriginal {
          self.showOriginal(at: index)
          return
        }
        self.actions.perform(action: action, item: self.items[index]) { [weak self] in
          guard let self, self.browser?.pageIndex == index,
                let cell = self.currentCell, cell.displayedIndex == index else { return nil }
          return cell.imageView
        }
      }
      imageCell.onDismissInteractionChange = { [weak self] interacting in
        self?.handleDismissInteraction(interacting)
      }
    }
    return cell
  }

  func photoBrowser(
    _ browser: JXPhotoBrowserViewController,
    willDisplay cell: JXPhotoBrowserAnyCell,
    at index: Int
  ) {
    guard let imageCell = cell as? TiebaPhotoBrowserImageCell,
          items.indices.contains(index) else { return }
    imageCell.configure(
      item: displayItem(at: index),
      index: index,
      totalCount: items.count,
      targetPixelSize: downsamplingPixelSize(for: browser),
      containerSize: browser.view.bounds.size,
      readingPosition: readingPositions[index],
      // 初始页：把转场起手那张位图当首帧垫上（缩放动画结束时屏幕上就是它），
      // 落地那一帧与动画最后一帧同源，不会先黑一下再冒出来。其余页正常两级加载。
      seedImage: index == initialIndex ? sourceThumbnailView?.image : nil
    )
    DispatchQueue.main.async { [weak self] in self?.updateGIFPlayback() }
  }

  /// 该页实际要展示的项：手动「查看原图」的页换成原图档（其余页原样）。切档后
  /// canViewOriginal 变 false → 菜单里「查看原图」消失（与旧实现判据一致）。
  private func displayItem(at index: Int) -> TiebaPhotoItem {
    guard manualOriginalPages.contains(index) else { return items[index] }
    return items[index].showingOriginal()
  }

  /// 长按「查看原图」：记下该页改用原图档，然后整页重载（JXPhotoBrowser 的
  /// reloadData 保当前页与循环位置，会重新走 willDisplay → 用原图档配置）。
  private func showOriginal(at index: Int) {
    guard items.indices.contains(index), items[index].originUrl != nil,
          manualOriginalPages.insert(index).inserted else { return }
    if let position = currentCell?.readingPosition { readingPositions[index] = position }
    browser?.reloadData()
  }

  func photoBrowser(
    _ browser: JXPhotoBrowserViewController,
    didEndDisplaying cell: JXPhotoBrowserAnyCell,
    at index: Int
  ) {
    guard let cell = cell as? TiebaPhotoBrowserImageCell else { return }
    if let position = cell.readingPosition { readingPositions[index] = position }
    cell.cancelLoading()
    updateGIFPlayback()
  }

  /// 只有进场允许使用点击快照，退出必须重新定位当前图。
  func photoBrowser(_ browser: JXPhotoBrowserViewController, thumbnailViewAt index: Int) -> UIView? {
    guard !TiebaReduceMotion.isEnabled, index == browser.pageIndex,
          let thumbnail = sourceThumbnailView else { return nil }
    let bitmap: UIImage
    if browser.isBeingPresented {
      guard index == initialIndex, let image = thumbnail.image else { return nil }
      bitmap = image
    } else {
      guard let cell = currentCell, cell.displayedIndex == index,
            let image = cell.imageView.image, !cell.scrollView.isZooming,
            cell.scrollView.zoomScale <= cell.scrollView.minimumZoomScale + 0.01,
            !browser.collectionView.isDragging,
            !browser.collectionView.isDecelerating else { return nil }
      bitmap = image
    }
    guard items.indices.contains(index), let container = thumbnail.superview,
          let window = container.window, window === browser.view.window || browser.isBeingPresented else { return nil }
    let item = items[index]
    func compatible(_ frame: CGRect) -> Bool {
      guard container.bounds.contains(frame), window.bounds.contains(container.convert(frame, to: window)),
            !item.isLongImage(in: browser.view.bounds.size) else { return false }
      guard item.width > 0, item.height > 0 else { return false }
      let aspect = item.width / item.height
      let bitmapAspect = bitmap.size.width / max(bitmap.size.height, 1)
      return (0.95...1.05).contains(bitmapAspect / aspect)
        && (0.5...2).contains(aspect / (frame.width / frame.height))
    }
    if let rect = sourceFrameProvider?(index),
       rect.origin.x.isFinite, rect.origin.y.isFinite,
       rect.width.isFinite, rect.height.isFinite,
       rect.width >= 2, rect.height >= 2 {
      let frame = container.convert(rect, from: nil)
      guard compatible(frame) else { return nil }
      if !browser.isBeingPresented {
        guard let source = sources[index], let view = source.view, let original = source.image,
              let row = source.row, Self.rowModel(containing: view) === row,
              view.window === window, view.isDescendant(of: container), view.image === original,
              view.tiebaVisibleFractionInWindow >= 0.99,
              Self.matches(view.convert(view.bounds, to: window), rect) else { return nil }
      }
      thumbnail.frame = frame
      return thumbnail
    }
    // 有动态来源但已离屏或复用时，不能缩回另一个帖子的旧坐标。
    guard browser.isBeingPresented, sourceFrameProvider == nil, index == initialIndex, let frame = sourceThumbnailInitialFrame,
      compatible(frame) else { return nil }
    thumbnail.frame = frame
    return thumbnail
  }

  /// 有意覆盖为"恒隐藏"：临时视图只是转场几何/图像载体，屏上真缩略图由原生
  /// 列表持有（Modal 底下本来就在，无需揭示）。默认实现会在转场时显隐该视图——
  /// 列表已滚动时会在错误位置露出重复缩略图。
  func photoBrowser(_ browser: JXPhotoBrowserViewController, setThumbnailHidden hidden: Bool, at index: Int) {
    sourceThumbnailView?.isHidden = true
  }

  // MARK: Chrome（顶栏）显隐

  private func toggleChrome() {
    guard hasAppeared, !draggingToDismiss else { return }
    setChromeVisible(!chromeVisible)
  }

  private var currentCell: TiebaPhotoBrowserImageCell? {
    browser?.visibleCell() as? TiebaPhotoBrowserImageCell
  }

  private func updateGIFPlayback() {
    guard let browser else { return }
    let current = currentCell
    for case let cell as TiebaPhotoBrowserImageCell in browser.collectionView.visibleCells {
      cell.setGIFActive(cell === current && cell.displayedIndex == browser.pageIndex
        && hasAppeared && !draggingToDismiss && !didFinish)
    }
    chrome?.setGIFPlaying(current?.gifPlaying)
    if items.indices.contains(browser.pageIndex) {
      let item = displayItem(at: browser.pageIndex)
      chrome?.setOriginalAvailable(item.canViewOriginal && item.originUrl != nil)
    }
  }

  private func setChromeVisible(_ visible: Bool) {
    chromeVisible = visible
    updateChrome()
  }

  private func updateChrome() {
    chromeAutoHideWorkItem?.cancel()
    chromeAutoHideWorkItem = nil
    let visible = hasAppeared && chromeVisible && !draggingToDismiss && !didFinish
    chrome?.setVisible(visible)
    indicator?.pageControl.isHidden = !visible || items.count <= 1
    updateGIFPlayback()
  }

  private func handleDismissInteraction(_ interacting: Bool) {
    draggingToDismiss = interacting
    updateChrome()
    if !interacting { scheduleChromeAutoHide() }
  }

  private var needsPersistentTools: Bool {
    UIAccessibility.isVoiceOverRunning || UIAccessibility.isSwitchControlRunning
  }

  @objc private func readingModeChanged() {
    guard !didFinish else { return }
    if needsPersistentTools { setChromeVisible(true) }
    else { scheduleChromeAutoHide() }
  }

  private func scheduleChromeAutoHide() {
    chromeAutoHideWorkItem?.cancel()
    guard hasAppeared, chromeVisible, !draggingToDismiss, !didFinish,
          !needsPersistentTools else { return }
    let item = DispatchWorkItem { [weak self] in
      guard let self, self.hasAppeared, !self.didFinish, !self.draggingToDismiss,
            self.chromeVisible, self.currentCell?.gifPlaying != false,
            !self.needsPersistentTools else { return }
      self.setChromeVisible(false)
    }
    chromeAutoHideWorkItem = item
    DispatchQueue.main.asyncAfter(deadline: .now() + 2.6, execute: item)
  }

  private func applySafeArea(_ insets: UIEdgeInsets) {
    guard insets != lastSafeAreaInsets else { return }
    lastSafeAreaInsets = insets
    // 页码点位于底部操作之上，长图集也不遮挡按钮。
    indicator?.position = .bottom(padding: insets.bottom + 56)
    if let browser, let indicator {
      // position 变更走 reloadData 应用（JXPageIndicatorOverlay.swift:90-100）。
      indicator.reloadData(numberOfItems: items.count, pageIndex: browser.pageIndex)
    }
  }

  // MARK: 工具

  private func downsamplingPixelSize(for browser: JXPhotoBrowserViewController) -> CGSize {
    let size = browser.view.bounds.size
    let scale = TiebaPhotoBrowserSession.displayScale(for: browser.view)
    return CGSize(width: max(size.width, 1) * scale, height: max(size.height, 1) * scale)
  }
}

// MARK: - 业务动作（保存 / 保存原图 / 分享，全原生）

/// 取代旧实现链路（saveImageToGallery / shareFile）：
/// - 保存：Nuke 数据层下载原始字节 → PHPhotoLibrary 写相册（GIF 写原始 GIF
///   数据，相册里仍是动图）；写库前后底部胶囊显示进度/结果。
/// - 分享：下载 → 临时文件 → UIActivityViewController（iPad 走 popover 锚点）。
/// - 失败/权限：UIAlertController，文案与旧查看器一致
///   （"权限不足"/"请在设置中允许访问相册以保存图片"、"保存失败"）。
/// @MainActor：方法全在改 UIKit 状态（pill/presenter/相册写入回调），且被
/// Nuke 的 @MainActor @Sendable 回调捕获 self；会话（唯一构造方，见 :701）本身
/// 就在主 actor 上，跟着收敛到主 actor 后闭包捕获不再跨域。
