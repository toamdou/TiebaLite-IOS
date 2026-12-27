// TiebaUserProfileViewController 的 布局/视图装配/吸顶 chrome 分片。
import UIKit

extension TiebaUserProfileViewController {
  func applyInsets() {
    // 顶部让位 = 状态栏 + 导航栏 + 资料卡上方留白。
    let top = view.safeAreaInsets.top + Metrics.headerTopGap
    let bottom = view.safeAreaInsets.bottom + TiebaDesignSystem.Space.l
    list.contentInsetTop = top
    list.contentInsetBottom = bottom
    let indicatorInsets = UIEdgeInsets(top: top, left: 0, bottom: bottom, right: 0)
    if list.collectionView.verticalScrollIndicatorInsets != indicatorInsets {
      list.collectionView.verticalScrollIndicatorInsets = indicatorInsets
    }
  }

  /// 回复段默认只在本人主页出现（旧实现同判据）；开启隐藏功能「旧版历史动态
  /// 接口」后，他人主页也显示回复段（旧协议 userpost）。
  func visibleTabs() -> [(label: String, value: String)] {
    var tabs = Self.tabs
    if !isOwn, !TiebaHiddenFeature.legacyUserPostEnabled {
      tabs = tabs.filter { $0.value != "replies" }
    }
    return tabs
  }

  /// 滚动头：资料主卡 + 分段 + 吸顶 chrome 数据（数据/关注态/选中段变化时同步）。
  func syncHeader() {
    skeletonView.configure(tab: activeTab)
    guard let detail else {
      list.headerSpec = nil
      stickyGeometry = nil
      stickyChrome.setVisible(false, animated: false)
      refreshMoreMenuIfNeeded()
      return
    }
    let tabs = visibleTabs()
    let portrait = TiebaProfileCardView.allowsPortrait ? detail.portrait : ""
    var spec: [String: Any] = [
      "kind": "userProfile",
      "name": detail.name,
      "nameShow": detail.nameShow,
      "portrait": portrait,
      "intro": detail.intro,
      "uidText": detail.uidText,
      "sex": detail.sex,
      "ip": detail.ipLocation,
      "tbAge": detail.tbAge,
      "showIp": TiebaPreferenceSnapshot.bool("showIpLocation", default: true),
      "concernNum": detail.concernNum,
      "fansNum": detail.fansNum,
      "agreeNum": detail.totalAgreeNum,
      "following": isFollowing,
      "blocked": isBlocked,
      "own": isOwn,
      // 页头仅用 loggedIn 控制关注动作行显隐；未登录也保留按钮，点按由动作层引导登录
      //（toggleFollow 已有未登录守卫）。
      "loggedIn": true,
      "tabs": tabs.map(\.label),
      // 标签只管显示，回传的是值：页头把标签当值传回来会把「贴子」当成数据 tab 名。
      "tabValues": tabs.map(\.value),
      "tabValue": activeTab,
      "colors": TiebaRowTheme.colors(),
    ]
    if !detail.bazhuDesc.isEmpty { spec["bazhuDesc"] = detail.bazhuDesc }
    if detail.godStatus != 0 {
      spec["godField"] = detail.godFieldName.isEmpty ? "大神认证" : detail.godFieldName
    }
    list.headerSpec = spec

    stickyChrome.configure(
      name: detail.displayName,
      portrait: portrait,
      tabs: tabs.map { (title: $0.label, value: $0.value) },
      selectedValue: activeTab
    )
    stickyChrome.applyTheme()
    updateStickyGeometry()
    refreshMoreMenuIfNeeded()
  }

  /// 主题/字号偏好变化：重建页头（字体/颜色/高度全刷新）并同步吸顶 chrome。
  func refreshHeaderForAppearanceChange() {
    guard isViewLoaded else { return }
    stickyChrome.refreshTypography()
    stickyChrome.applyTheme()
    if list.headerSpec != nil {
      list.refreshHeaderForContentSizeChange()
    }
    updateStickyGeometry()
    syncStickyVisibility(animated: false)
  }

  // MARK: - 两段式吸顶（纯阈值 / alpha / transform，不逐帧重建或重测）

  /// 计算/缓存吸顶阈值：自然分段上缘到达吸顶位置（紧凑栏下沿）时出现紧凑栏。
  func updateStickyGeometry() {
    guard isViewLoaded, !list.isHidden,
      let header = list.headerContentView as? TiebaUserProfileHeaderView
    else {
      stickyGeometry = nil
      stickyChrome.setVisible(false, animated: false)
      return
    }
    let width = list.bounds.width
    guard width > 0 else { return }
    let headerHeight = header.headerHeight(forWidth: width)
    guard headerHeight > 0 else { return }
    let threshold = max(
      Metrics.headerTopGap + headerHeight - header.segmentBarHeight
        - TiebaProfileMetrics.compactChromeHeight,
      0)
    if let existing = stickyGeometry,
      abs(existing.width - width) < 0.5,
      abs(existing.threshold - threshold) < 0.5
    {
      return
    }
    stickyGeometry = StickyGeometry(width: width, threshold: threshold)
  }

  func handleListScroll(_ scrollView: UIScrollView) {
    guard let geometry = stickyGeometry, abs(geometry.width - list.bounds.width) < 0.5 else {
      return
    }
    let delta = scrollView.contentOffset.y + scrollView.adjustedContentInset.top
    stickyChrome.setVisible(delta >= geometry.threshold - 0.5, animated: true)
  }

  func syncStickyVisibility(animated: Bool) {
    guard let geometry = stickyGeometry, isViewLoaded, !list.isHidden,
      abs(geometry.width - list.bounds.width) < 0.5
    else {
      stickyChrome.setVisible(false, animated: false)
      return
    }
    let collectionView = list.collectionView
    let delta = collectionView.contentOffset.y + collectionView.adjustedContentInset.top
    stickyChrome.setVisible(delta >= geometry.threshold - 0.5, animated: animated)
  }

  func scrollToTopFromSticky() {
    list.scrollToTop(animated: true)
    stickyChrome.setVisible(false, animated: true)
    // 程序化滚动期间列表会掐掉 onScroll；动画结束后按真实 offset 再对齐一次（含被手势打断）。
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
      guard let self else { return }
      self.syncStickyVisibility(animated: true)
    }
  }

  /// 列表色板跟导航壳主题（自定义主题的强调色与底栏一致；其余为默认语义色）。
  /// 主题变化（含跟随系统时的实时切换）→ 重取主题重刷自绘色（页面底色/列表色板/页头）。
  func screenThemeDidChange() {
    applyPalette()
    // 根背景与滚动头卡也要跟主题：与列表页统一走 TiebaListAppearance.pageBackground。
    view.backgroundColor = TiebaListAppearance.pageBackground
    refreshHeaderForAppearanceChange()
    syncHeader()
    (parent as? TiebaRouteHostViewController)?.syncNativeScreenChrome()
  }

  func applyPalette() {
    view.backgroundColor = TiebaListAppearance.pageBackground
    list.palette = TiebaChromePalette.listPalette()
    stickyChrome.applyTheme()
  }
}
