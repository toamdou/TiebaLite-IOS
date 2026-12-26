// 吧页布局与状态面：状态视图/骨架页头、FAB 装配与呈现动画、内边距/调色/偏好应用
// （原 TiebaForumViewController.swift 拆分而来，函数体逐字节搬运，仅把 private 放宽为
// internal，行为不变）。
import UIKit

extension TiebaForumViewController {
  // MARK: - 状态

  enum State {
    case loading
    case empty
    case error(String)
    /// 路由缺少必要身份（吧名/吧 ID）：重试不会改变结果，不提供无意义的重试键。
    case unavailable(String)
  }

  func showState(_ state: State) {
    if case .unavailable(let message) = state {
      if pagingBuilt {
        pagingView.isHidden = true
        boardsBar.isHidden = true
      }
      stateView.state = .custom(
        image: "exclamationmark.triangle",
        text: "无法打开",
        secondary: message,
        buttons: []
      )
      stateView.isHidden = false
      removeStateHeader()
      return
    }
    // 分页就绪后不再用全屏状态页盖住吧头/吸顶栏（否则板块切不了）：
    // 每个板块自己的覆盖层显示骨架/空态/错误重试，切板块仍有可见内容。
    if pagingBuilt {
      guard boards.indices.contains(currentTab) else { return }
      switch state {
      case .loading:
        applyBoardState(for: currentTab)
      case .empty:
        boardLoaded.insert(currentTab)
        boardErrors.removeValue(forKey: currentTab)
        applyBoardState(for: currentTab)
      case .error(let message):
        boardErrors[currentTab] = message
        boardLists[currentTab]?.content.footerState = .retry
        applyBoardState(for: currentTab)
      case .unavailable:
        break
      }
      return
    }
    switch state {
    case .loading:
      stateView.applyListState(.loading)
    case .empty:
      stateView.applyListState(
        .empty(image: "tray", title: "暂无帖子", subtitle: "这个吧还没有帖子", refresh: true)
      )
    case .error(let message):
      stateView.applyListState(.error(message))
    case .unavailable:
      break
    }
    stateView.isHidden = false
    // 空态仍要看到吧名片/分段（旧实现 ListHeaderComponent + EmptyState 同形）。
    if case .empty = state {
      installStateHeader()
    } else {
      removeStateHeader()
    }
  }

  func showList() {
    if pagingBuilt {
      stateView.isHidden = true
      removeStateHeader()
      pagingView.isHidden = false
      boardsBar.isHidden = false
      return
    }
    stateView.isHidden = true
  }

  func installStateHeader() {
    if stateHeader == nil {
      let header = TiebaForumHeaderView(spec: headerSpec())
      header.onAction = { [weak self] action, payload in
        self?.handleHeaderAction(action, payload)
      }
      header.translatesAutoresizingMaskIntoConstraints = false
      stateHeaderHost.addSubview(header)
      NSLayoutConstraint.activate([
        header.leadingAnchor.constraint(equalTo: stateHeaderHost.leadingAnchor),
        header.trailingAnchor.constraint(equalTo: stateHeaderHost.trailingAnchor),
        header.topAnchor.constraint(equalTo: stateHeaderHost.topAnchor),
        header.bottomAnchor.constraint(equalTo: stateHeaderHost.bottomAnchor),
      ])
      stateHeader = header
      headerHeightNeedsUpdate = true
      view.setNeedsLayout()
    }
    stateHeader?.applyPalette(currentHeaderPalette)
    stateHeaderHost.isHidden = false
  }

  func removeStateHeader() {
    stateHeaderHost.isHidden = true
    guard stateHeader != nil else { return }
    stateHeader?.removeFromSuperview()
    stateHeader = nil
    stateHeaderHeight?.constant = 0
  }

  func message(from error: Error) -> String {
    TiebaErrorCopy.message(for: error)
  }

  // MARK: - FAB

  func setupFab() {
    applyFabConfiguration()
    fab.addAction(UIAction { [weak self] _ in self?.handleFabPress() }, for: .touchUpInside)
    fab.addTarget(self, action: #selector(fabTouchDown), for: [.touchDown, .touchDragEnter])
    fab.addTarget(
      self,
      action: #selector(fabTouchUp),
      for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit]
    )
    // C3：iPad + 触控板/鼠标悬停时给一圈圆形指针高亮。
    fabPointer = TiebaPointerInteraction(view: fab, style: .circle(nil))
  }

  func applyFabConfiguration() {
    // 用系统 .glass() 圆钮：材质随深浅色自适应（暗色为深色玻璃 + 浅色图标），
    // 不再用 .prominentGlass()（其把 tintColor 当填充，曾把暗色图标底色渲成近白）。
    var config: UIButton.Configuration = if #available(iOS 26.0, *) {
      .glass()
    } else {
      .gray()
    }
    config.cornerStyle = .capsule
    config.image = UIImage(
      systemName: fabFunction == "back_to_top" ? "arrow.up" : "arrow.clockwise",
      withConfiguration: UIImage.SymbolConfiguration(pointSize: 21, weight: .semibold)
    )
    let foreground = TiebaSimpleRowPalette.default.base.text
    config.baseForegroundColor = foreground
    config.baseBackgroundColor = nil
    fab.tintColor = foreground
    fab.configuration = config
    fab.accessibilityLabel = fabFunction == "back_to_top" ? "回到顶部" : "刷新"
    fab.accessibilityHint = fabFunction == "back_to_top" ? "回到列表顶部" : "刷新当前分段"
  }

  func setFabPresentation(scale: CGFloat, animated: Bool, spring: Bool) {
    let translation: CGFloat = fabHidden ? 120 : 0
    let target = CATransform3DConcat(
      CATransform3DMakeScale(scale, scale, 1),
      CATransform3DMakeTranslation(0, translation, 0)
    )
    let key = "tieba.fab.presentation"
    guard animated, TiebaReduceMotion.allowsDecorations else {
      fab.layer.removeAnimation(forKey: key)
      fab.layer.transform = target
      return
    }
    if spring {
      TiebaInteractiveMotion.springTransform(fab, to: target, key: key)
      return
    }
    let from = fab.layer.presentation()?.transform ?? fab.layer.transform
    fab.layer.removeAnimation(forKey: key)
    fab.layer.transform = target
    let animation = CABasicAnimation(keyPath: "transform")
    animation.fromValue = NSValue(caTransform3D: from)
    animation.toValue = NSValue(caTransform3D: target)
    animation.duration = TiebaAnimationDuration.microFeedback
    animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
    TiebaAnimationFrameRate.align(animation, to: fab)
    fab.layer.add(animation, forKey: key)
  }

  func revealFabIfHidden() {
    guard fabHidden, fabFunction != "hide", fab.isHidden == false else { return }
    fabHidden = false
    fab.isUserInteractionEnabled = true
    fab.accessibilityElementsHidden = false
    setFabPresentation(scale: 1, animated: true, spring: true)
  }

  func hideFabIfVisible() {
    guard fabFunction != "hide", fab.isHidden == false, fabHidden == false else { return }
    fabHidden = true
    // 下滑藏出屏幕后同步退出命中/读屏焦点，避免 VoiceOver 仍聚焦到屏外按钮。
    fab.isUserInteractionEnabled = false
    fab.accessibilityElementsHidden = true
    // 只做下滑位移，不再手写缩放（原生玻璃按钮的按压态由系统负责）。
    setFabPresentation(scale: 1, animated: true, spring: true)
  }

  /// 刷新符号转一圈：只在 FAB 刷新入口触发，不改滚动路径；Reduce Motion 下不动。
  func animateRefreshGlyph() {
    guard TiebaReduceMotion.allowsDecorations, let icon = fab.imageView else { return }
    icon.layer.removeAnimation(forKey: "tieba.fab.refresh")
    let animation = CABasicAnimation(keyPath: "transform.rotation.z")
    animation.fromValue = 0
    animation.toValue = CGFloat.pi * 2
    animation.duration = TiebaAnimationDuration.largeSlide
    animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
    TiebaAnimationFrameRate.align(animation, to: icon)
    icon.layer.add(animation, forKey: "tieba.fab.refresh")
  }

  // MARK: - 生命周期（布局 / 外观 / 偏好）

  /// 右下 FAB 可见时给列表底部留出的让位高度；FAB 固定隐藏时只留紧凑内白。
  var fabBottomClearance: CGFloat {
    fabFunction == "hide" ? 20 : 78
  }

  func applyInsets() {
    lastLayoutSafeAreaInsets = view.safeAreaInsets
    guard pagingBuilt else {
      layoutTopFrost()
      return
    }
    // 吧页通栏：pagingView 铺满全屏（含状态栏/导航栏背后），由主表 contentInset.top
    // 把初始页头放到安全区下方；滚上去后页头/正文从导航栏背后穿过，由 topFrost 柔和虚化。
    // JXPagingView 在 pinSectionHeaderVerticalOffset == 0 时不会清 mainTableView.contentInset。
    let safeTop = max(view.safeAreaInsets.top, 0)
    let main = pagingView.mainTableView
    pagingView.pinSectionHeaderVerticalOffset = 0
    pagingView.mainTableHeaderCollapseInsetTop = safeTop
    let oldTop = main.contentInset.top
    if abs(oldTop - safeTop) > 0.5 {
      let wasAtTop = main.contentOffset.y <= -oldTop + 0.5
      main.contentInset.top = safeTop
      if wasAtTop {
        main.setContentOffset(CGPoint(x: main.contentOffset.x, y: -safeTop), animated: false)
      }
    }
    // 右下 FAB（50pt，距安全区底 12pt）会压住末行操作栏：给列表底部留出
    // 让位高度；FAB 设为隐藏时恢复紧凑内白。
    let fabClearance = fabBottomClearance
    let bottomInset = view.safeAreaInsets.bottom + fabClearance
    let indicatorInsets = UIEdgeInsets(top: 0, left: 0, bottom: bottomInset, right: 0)
    for board in boardLists.values {
      // 子列表首行直接接在页头/板块栏下方；页头收起后其顶边停在安全区下方（见
      // mainTableHeaderCollapseInsetTop），不再额外加 contentInsetTop（否则页头展开时会出现安全区高的空隙）。
      board.content.contentInsetTop = 0
      board.content.contentInsetBottom = bottomInset
      if board.content.collectionView.verticalScrollIndicatorInsets != indicatorInsets {
        board.content.collectionView.verticalScrollIndicatorInsets = indicatorInsets
      }
    }
    layoutTopFrost()
  }

  /// 导航栏背后的透明+轻模糊边缘层：固定贴屏幕顶，随安全区/主题/尺寸重排。
  func layoutTopFrost() {
    guard isViewLoaded else { return }
    let width = view.bounds.width
    let top = max(view.safeAreaInsets.top, 0)
    let height = min(view.bounds.height, top + topFrostFadeHeight)
    guard width > 0, height > 0 else { return }
    topFrost.configure(
      frame: CGRect(x: 0, y: 0, width: width, height: height),
      solidHeight: top,
      fallbackColor: view.backgroundColor ?? TiebaListAppearance.pageBackground,
      traits: traitCollection
    )
  }

  /// 主色跟导航壳的主题（自定义主题的强调色与底栏一致；其余为默认语义色）。
  /// 主题变化（含跟随系统时的实时切换）→ 重取主题重刷自绘色（页面底色/列表色板/页头）。
  func screenThemeDidChange() {
    applyPalette()
  }

  func applyPalette() {
    // 去灰：页面/内容面统一回系统背景，主题色只留给可操作控件与小型状态点。
    view.backgroundColor = TiebaListAppearance.pageBackground
    view.tintColor = TiebaChromeTheme.current.tint
    var palette = TiebaChromePalette.listPalette()
    palette.base.card = TiebaAccessibleColors.elevatedSurface
    palette.base.chip = .secondarySystemFill
    palette.base.onChip = TiebaAccessibleColors.metadata
    currentPalette = palette
    let dark = TiebaChromeTheme.current.dark
    var headerPalette = palette
    // 页头关注按钮以 primary 作实心填充 + onTint 前景；暗色主题强调色偏亮
    // （如 #60A5FA），白字对比不足，因此在暗色下把页头填充色压到白字 ≥4.5:1。
    headerPalette.base.primary = Self.accessibleHeaderPrimary(
      palette.base.primary,
      dark: dark
    )
    currentHeaderPalette = headerPalette
    for board in boardLists.values {
      board.content.palette = palette
      board.stateView.backgroundColor = TiebaListAppearance.pageBackground
      board.stateView.isDark = dark
    }
    pagingHeader?.applyPalette(headerPalette)
    // 板块栏选中态用全对比 label（palette.onChip 是次级 metadata，选中/未选中
    // 仅差透明度，在浅色玻璃兜底下几乎分不出来）。
    boardsBar.applyColors(chip: palette.base.chip, onChip: .label)
    stateView.isDark = dark
    applyFabConfiguration()
    // pagingView 是 lazy：分页器装好前这里不要碰它，否则 viewDidLoad 的 applyPalette
    // 就会提前构造 JXPagingView（此时页头/板块子页都还没装配好）。
    if pagingBuilt {
      pagingView.mainTableView.backgroundColor = TiebaListAppearance.pageBackground
      pagingView.backgroundColor = TiebaListAppearance.pageBackground
    }
    layoutTopFrost()
    stateHeader?.applyPalette(headerPalette)
  }

  /// 暗色下把作为填充色的主题主色压深，直到白字对比度 ≥4.5:1（保持色相）。
  private static func accessibleHeaderPrimary(_ color: UIColor, dark: Bool) -> UIColor {
    guard dark else { return color }
    let traits = UITraitCollection(userInterfaceStyle: .dark)
    let resolved = color.resolvedColor(with: traits)
    if TiebaChromeTheme.contrastRatio(.white, resolved) >= 4.6 { return resolved }
    var r: CGFloat = 0
    var g: CGFloat = 0
    var b: CGFloat = 0
    var a: CGFloat = 1
    guard resolved.getRed(&r, green: &g, blue: &b, alpha: &a) else { return resolved }
    for step in 1...20 {
      let factor = 1 - CGFloat(step) / 20
      let candidate = UIColor(
        red: r * factor,
        green: g * factor,
        blue: b * factor,
        alpha: a
      )
      if TiebaChromeTheme.contrastRatio(.white, candidate) >= 4.6 {
        return candidate
      }
    }
    return .black
  }

  /// 页面级偏好（原生只读，见 docs/native-migration-plan.md「过渡期共享偏好」）。
  func applyPreferences() {
    fabFunction = TiebaPreferenceSnapshot.string("forumFabFunction") ?? "refresh"
    let hidesFab = fabFunction == "hide"
    let wasHidden = fab.isHidden
    fab.isHidden = hidesFab
    if hidesFab {
      fab.isUserInteractionEnabled = false
      fab.accessibilityElementsHidden = true
    } else if wasHidden {
      fab.isUserInteractionEnabled = true
      fab.accessibilityElementsHidden = false
    }
    applyFabConfiguration()
    if hidesFab {
      fabHidden = true
      fabPressActive = false
      setFabPresentation(scale: 0.92, animated: false, spring: true)
    } else if wasHidden {
      fabHidden = false
      setFabPresentation(scale: 1, animated: true, spring: true)
    }
    let entrance = TiebaPreferenceSnapshot.bool("entranceAnimation", default: true)
    for board in boardLists.values { board.content.entranceAnimationEnabled = entrance }
    if pagingBuilt { applyInsets() }
  }
}
