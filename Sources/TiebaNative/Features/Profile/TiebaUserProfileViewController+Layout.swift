// TiebaUserProfileViewController 的 布局/视图装配 分片（由 TiebaUserProfileViewController.swift 逐字拆出，行为与原实现完全一致）。
// 拆分纪律：只搬方法/嵌套类型；跨文件访问的 private 成员已放宽为 internal。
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
    // 骨架与真实行同栅格：左右各一层 16pt（Space.m），不再与行内 padding 叠第二层。
    skeletonView.contentInsets = UIEdgeInsets(
      top: top,
      left: Metrics.contentInsetH,
      bottom: TiebaDesignSystem.Space.l,
      right: Metrics.contentInsetH
    )
  }

  /// 滚动头：资料卡 + 分段（数据/关注态/选中段变化时同步）。
  func syncHeader() {
    guard let detail else {
      list.headerSpec = nil
      return
    }
    // 回复段只在本人主页出现（旧实现同判据）；过滤只做在这里，页头只管显示与回传。
    let visibleTabs = isOwn ? Self.tabs : Self.tabs.filter { $0.value != "replies" }
    var spec: [String: Any] = [
      "kind": "userProfile",
      "name": detail.name,
      "nameShow": detail.nameShow,
      "portrait": detail.portrait,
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
      // 页头仅用 loggedIn 控制关注/拉黑动作行显隐；未登录也保留按钮，点按由动作层引导登录
      //（toggleFollow/toggleBlock 已有未登录守卫）。
      "loggedIn": true,
      "tabs": visibleTabs.map(\.label),
      // 标签只管显示，回传的是值：页头把标签当值传回来会把「贴子」当成数据 tab 名。
      "tabValues": visibleTabs.map(\.value),
      "tabValue": activeTab,
      "colors": TiebaRowTheme.colors(),
    ]
    if !detail.bazhuDesc.isEmpty { spec["bazhuDesc"] = detail.bazhuDesc }
    if detail.godStatus != 0 {
      spec["godField"] = detail.godFieldName.isEmpty ? "大神认证" : detail.godFieldName
    }
    list.headerSpec = spec
  }

  /// 列表色板跟导航壳主题（自定义主题的强调色与底栏一致；其余为默认语义色）。
  /// 主题变化（含跟随系统时的实时切换）→ 重取主题重刷自绘色（页面底色/列表色板/页头）。
  func screenThemeDidChange() {
    applyPalette()
    // 根背景与滚动头卡也要跟主题：此前只刷了列表色板/骨架深浅，
    // 切深色或换主题后页面底与页头仍是旧色（漏刷）。
    view.backgroundColor = TiebaChromeTheme.current.background
    syncHeader()
    (parent as? TiebaRouteHostViewController)?.syncNativeScreenChrome()
  }

  func applyPalette() {
    list.palette = TiebaChromePalette.listPalette()
    skeletonView.isDark = TiebaChromeTheme.current.dark
    stateView.tintColor = TiebaChromeTheme.current.tint
  }
}
