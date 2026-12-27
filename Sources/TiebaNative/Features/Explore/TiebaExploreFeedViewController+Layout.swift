// 发现流控制器 · 布局与页面状态（S3 千行拆分：从 TiebaExploreFeedViewController.swift 逐字搬出，纯搬运）。
// 职责：安全区/顶栏留白（applyInsets）、主题重刷（applyPalette / applyEntrancePreference）、
//       空/错/载入覆盖层（emptyState / showState / handleStateButton）、列表显隐（showList）、
//       刷新后的 top anchor 维护。
// 状态仍声明在主文件（extension 不能存属性）；类内 private 因跨文件访问放宽为 internal。

import UIKit

extension TiebaExploreFeedViewController {
  func applyInsets() {
    // 父页已计入系统导航和分段，首行自身提供顶部留白。
    let top = max(view.safeAreaInsets.top, chromeTopInset)
    let bottom = view.safeAreaInsets.bottom + TiebaExploreSurface.pageBottomExtra
    list.contentInsetTop = top
    list.contentInsetBottom = bottom
    // 滚动条与内容内白同口径，避免扎进顶栏/底栏安全区。
    let indicatorInsets = UIEdgeInsets(top: top, left: 0, bottom: bottom, right: 0)
    if list.collectionView.verticalScrollIndicatorInsets != indicatorInsets {
      list.collectionView.verticalScrollIndicatorInsets = indicatorInsets
    }
    // 状态内容区让出固定顶栏（空/错/登录态在剩余区域内排版，AX 大字号滚动不钻到栏下）。
    let stateTop = top
    if let stateTopConstraint, abs(stateTopConstraint.constant - stateTop) > 0.5 {
      stateTopConstraint.constant = stateTop
    }
    // 骨架屏和列表同一静止位口径，避免加载态首屏顶到顶栏下或与内容错位。
    stateView.skeletonInsets = UIEdgeInsets(
      top: top, left: 0, bottom: TiebaDesignSystem.Space.l, right: 0)
    feedSkeleton.setInsets(
      top: top, bottom: view.safeAreaInsets.bottom + TiebaExploreSurface.pageBottomExtra)
  }

  /// 主题变化（含跟随系统时的实时切换）→ 重取主题重刷自绘色（页面底色/列表色板/页头）。
  func screenThemeDidChange() {
    applyPalette()
  }

  func applyPalette() {
    var palette = TiebaSimpleRowPalette.default
    palette.base = TiebaExploreSurface.palette()
    list.palette = palette
    stateView.isDark = TiebaChromeTheme.current.dark
    stateView.tintColor = TiebaChromeTheme.current.tint
    // 两档的页面边距均由行模型计算，列表不重复内缩。
    if list.horizontalInset != 0 { list.horizontalInset = 0 }
    list.pageBackgroundOverride = TiebaExploreSurface.listBackground
    feedSkeleton.refreshColors()
  }

  /// 入场动画开关（现读偏好；批次判定在列表内，见 endEntranceBatch）。
  func applyEntrancePreference() {
    list.entranceAnimationEnabled = TiebaPreferenceSnapshot.bool("entranceAnimation", default: true)
  }

  // MARK: - 状态

  var emptyState: TiebaState {
    .empty(
      image: "tray",
      text: "暂无内容",
      secondary: segment == .personalized ? "去关注一些贴吧获取推荐" : "暂无关注动态",
      retryTitle: "刷新"
    )
  }

  /// D2-3：空/错态不再把列表整体隐藏（那会把下拉刷新一起藏掉）；改为覆盖层 + 触摸穿透，
  /// 列表始终在底下接收下拉手势，状态区由 stateView 绘制（等价于 backgroundView 行为）。
  func showState(_ state: TiebaState, animated: Bool = false) {
    if items.isEmpty {
      list.customHeaderView = nil
      list.footerState = .hidden
    }
    listVisibilityGeneration += 1
    if case .loading = state {
      // 加载态：独立连续阅读骨架（stateView 隐藏，避免通用 spinner/卡片骨架混入）；
      // 列表可能还留有上一账号/上一词条的旧行（整页重推在后台测量），先藏起来防穿透。
      stateView.isHidden = true
      stateView.alpha = 1
      list.isHidden = true
      feedSkeleton.alpha = 1
      feedSkeleton.isHidden = false
      return
    }
    let wasSkeleton = feedSkeleton.isHidden == false
    feedSkeleton.isHidden = true
    feedSkeleton.alpha = 1
    // 空/错/登录态保持列表在底下（行数为空）承接下拉刷新；列表本身不绘制卡面。
    list.isHidden = false
    let shouldAnimate = animated
      && (stateView.isHidden || wasSkeleton)
      && !TiebaReduceMotion.isEnabled
      && view.window != nil
    stateView.state = state
    stateView.isHidden = false
    guard shouldAnimate else {
      stateView.alpha = 1
      return
    }
    stateView.alpha = 0
    TiebaAnimation.animate(
      curve: .easeOut,
      duration: TiebaAnimationDuration.stateChange,
      options: [.beginFromCurrentState, .allowUserInteraction],
      animations: { self.stateView.alpha = 1 }
    )
  }

  func handleStateButton(_ id: String) {
    if id == "login" {
      TiebaNavigator.shared.navigate(.login)
      return
    }
    guard !isLoading else { return }
    reload()
  }

  func showRefreshRetry() {
    footerRetryNeedsRefresh = true
    guard list.isAtTop || list.customHeaderView is TiebaExploreRetryButton else {
      list.footerState = .retry
      return
    }
    list.footerState = .hidden
    let button = list.customHeaderView as? TiebaExploreRetryButton ?? TiebaExploreRetryButton(frame: .zero)
    button.setLoading(false)
    button.accessibilityHint = lastLoadError
    guard list.customHeaderView == nil else { return }
    button.addAction(UIAction { [weak self] _ in
      guard let self, self.footerRetryNeedsRefresh, !self.isLoading else { return }
      self.reload()
    }, for: .touchUpInside)
    list.customHeaderView = button
  }

  func showList() {
    listVisibilityGeneration += 1
    let generation = listVisibilityGeneration
    // 数据到手 ≠ 行能画：整页测量在后台跑，提前让位就是状态/骨架先消失、正文空白。
    list.revealWhenReady { [weak self] in
      guard let self, generation == self.listVisibilityGeneration else { return }
      let fromSkeleton = self.feedSkeleton.isHidden == false
      let fromState = self.stateView.isHidden == false || fromSkeleton
      self.list.isHidden = false
      self.list.isUserInteractionEnabled = true
      self.scheduleTopAnchorAfterRefresh()
      let shouldAnimate = fromState
        && !TiebaReduceMotion.isEnabled
        && self.view.window != nil
      guard shouldAnimate else {
        self.stateView.isHidden = true
        self.stateView.alpha = 1
        self.feedSkeleton.isHidden = true
        self.feedSkeleton.alpha = 1
        self.list.alpha = 1
        self.list.transform = .identity
        return
      }
      self.list.alpha = 0
      self.list.transform = CGAffineTransform(translationX: 0, y: 6)
      self.stateView.alpha = self.stateView.isHidden ? 0 : 1
      self.feedSkeleton.alpha = fromSkeleton ? 1 : 0
      TiebaAnimation.animate(
        curve: .easeOut,
        duration: TiebaAnimationDuration.stateChange,
        options: [.beginFromCurrentState, .allowUserInteraction],
        animations: {
          self.list.alpha = 1
          self.list.transform = .identity
          self.stateView.alpha = 0
          self.feedSkeleton.alpha = 0
        },
        completion: { [weak self] _ in
          guard let self, generation == self.listVisibilityGeneration else { return }
          self.stateView.isHidden = true
          self.stateView.alpha = 1
          self.feedSkeleton.isHidden = true
          self.feedSkeleton.alpha = 1
          self.list.alpha = 1
          self.list.transform = .identity
          self.scheduleTopAnchorAfterRefresh()
        }
      )
    }
  }

  /// 刷新成功后的可验证 top anchor：立即锁一次，等新行布局后再锁两次。
  /// 不触碰分页/缓存；只在由 tab 重按或顶部下拉触发的刷新里启用。
  func scheduleTopAnchorAfterRefresh() {
    guard needsTopAnchorAfterRefresh else { return }
    topAnchorGeneration += 1
    let generation = topAnchorGeneration
    let lockTop = { [weak self] in
      guard let self, self.topAnchorGeneration == generation else { return }
      self.list.scrollToTop(animated: false)
      if let scrollView = self.observedListScrollView {
        TiebaExploreRefreshAnchor.lock(scrollView)
      }
    }
    lockTop()
    DispatchQueue.main.async { [weak self] in
      guard let self, self.topAnchorGeneration == generation else { return }
      // 新行高度/header inset 落地后再锁定；这是一次刷新收尾，不在滚动热路径。
      // 只标脏、让同一 runloop 的 CA commit 统一布局一次（下面嵌套的 async 块在
      // 布局落地之后才跑）；不再连续同步 layoutIfNeeded() 强制布局两遍。
      self.view.setNeedsLayout()
      self.list.setNeedsLayout()
      self.captureListScrollViewIfNeeded()
      lockTop()
      DispatchQueue.main.async { [weak self] in
        guard let self, self.topAnchorGeneration == generation else { return }
        self.captureListScrollViewIfNeeded()
        lockTop()
        #if DEBUG
        if let scrollView = self.observedListScrollView {
          TiebaExploreRefreshAnchor.logIfClipped(context: "explore-feed.refresh", scrollView: scrollView)
        }
        #endif
        self.cancelPendingTopAnchorRefresh()
      }
    }
  }

  func cancelPendingTopAnchorRefresh() {
    topAnchorGeneration += 1
    needsTopAnchorAfterRefresh = false
  }

  func captureListScrollViewIfNeeded() {
    guard observedListScrollView == nil else { return }
    observedListScrollView = Self.firstScrollView(in: list)
  }

  static func firstScrollView(in view: UIView) -> UIScrollView? {
    if let scrollView = view as? UIScrollView { return scrollView }
    for subview in view.subviews {
      if let scrollView = firstScrollView(in: subview) { return scrollView }
    }
    return nil
  }
}

final class TiebaExploreRetryButton: UIButton, TiebaKindListHeaderView {
  var onAction: ((TiebaKindListHeaderAction, [String: Any]) -> Void)?

  func setLoading(_ loading: Bool) {
    isEnabled = !loading
    if loading { accessibilityHint = nil }
    var style = UIButton.Configuration.plain()
    style.title = loading ? "正在刷新" : "刷新失败，点此重试"
    style.titleLineBreakMode = .byWordWrapping
    style.titleAlignment = .center
    style.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
      var attributes = incoming
      attributes.font = UIFont.preferredFont(forTextStyle: .subheadline)
      return attributes
    }
    configuration = style
  }

  func applyPalette(_ palette: TiebaSimpleRowPalette) { tintColor = TiebaChromeTheme.current.tint }

  func headerHeight(forWidth width: CGFloat) -> CGFloat {
    let font = UIFont.preferredFont(forTextStyle: .subheadline)
    let size = ("刷新失败，点此重试" as NSString).boundingRect(
      with: CGSize(width: max(1, width - 40), height: .greatestFiniteMagnitude),
      options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font], context: nil)
    return max(44, ceil(size.height) + 20)
  }
}

/// 状态覆盖层宿主：只把触摸交给状态块内的按钮（重试/登录/刷新），其余区域穿透给下方列表，
/// 让空/错态下仍可下拉刷新与滚动（状态视图本身不再整体禁用交互，否则重试按钮点不到）。
final class TiebaStatePassthroughHostView: UIView {
  override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
    guard let hit = super.hitTest(point, with: event) else { return nil }
    var candidate: UIView? = hit
    while let current = candidate {
      if current is UIControl { return hit }
      if current === self { return nil }
      candidate = current.superview
    }
    return nil
  }
}
