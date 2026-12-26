// TiebaHomeViewController 的 动作/交互 分片（由 TiebaHomeViewController.swift 逐字拆出，行为与原实现完全一致）。
// 拆分纪律：只搬方法/嵌套类型；跨文件访问的 private 成员已放宽为 internal。
import UIKit

extension TiebaHomeViewController {

  /// 底栏重复点击：不在顶部先回顶；已在顶部再触发刷新（与发现/热榜同口径）。
  func tabReselected() {
    let top = -collectionView.adjustedContentInset.top
    guard collectionView.contentOffset.y <= top + 0.5 else {
      collectionView.setContentOffset(
        CGPoint(x: collectionView.contentOffset.x, y: top),
        animated: !TiebaReduceMotion.isEnabled
      )
      return
    }
    guard refreshControl.isRefreshing == false else { return }
    TiebaSceneHaptics.fire("press")
    isUserRefresh = true
    refreshControl.beginRefreshing()
    let reveal = max(refreshControl.bounds.height, 44)
    collectionView.setContentOffset(
      CGPoint(x: 0, y: top - reveal),
      animated: !TiebaReduceMotion.isEnabled
    )
    loadFollowedForums(force: true)
    loadRecentForums()
  }

  // MARK: - 最近访问（列表 section header）

  func toggleHistory() {
    let top = -collectionView.adjustedContentInset.top
    let oldOffset = collectionView.contentOffset.y
    let oldHeight = historyHeaderHeight
    historyExpanded.toggle()
    TiebaSceneHaptics.fire("toggle")
    refreshHistoryHeader()
    UIAccessibility.post(
      notification: .announcement,
      argument: historyExpanded ? "已展开最近访问" : "已收起最近访问"
    )
    // header 在内容顶部：已滚离顶部时展开/收起会改变下方所有行的位置，
    // 用高度差补偿 contentOffset，保持当前可见行不动。
    let delta = historyHeaderHeight - oldHeight
    guard oldOffset > top + 0.5, abs(delta) > 0.5 else { return }
    collectionView.layoutIfNeeded()
    let target = max(oldOffset + delta, top)
    collectionView.setContentOffset(
      CGPoint(x: collectionView.contentOffset.x, y: target),
      animated: false
    )
  }

  func openForum(_ name: String) {
    guard !name.isEmpty else { return }
    TiebaNavigator.shared.navigate(.forum(name: name))
  }

  // MARK: - 动作

  func handleAvatarTap() {
    TiebaSceneHaptics.fire("press")
    TiebaUserAPI.navigateToOwnProfile()
  }

  @objc func handleSortTap() {
    guard isLoggedIn else { return }
    TiebaSceneHaptics.fire("toggle")
    sortModeTouched = true
    sortMode = sortMode == .level ? .name : .level
    saveSortMode()
    collectionView.setContentOffset(
      CGPoint(x: 0, y: -collectionView.adjustedContentInset.top),
      animated: !TiebaReduceMotion.isEnabled
    )
    applySignButton()
    if forums.isEmpty == false {
      activeState = nil
    }
    applyList(animated: true)
    UIAccessibility.post(
      notification: .announcement,
      argument: sortMode == .level ? "已按等级排序" : "已按名称排序"
    )
  }

  /// 签到「进行中 → 结束」这一拍：成功给顶栏签到胶囊一次柔光（失败/取消/无事可做都不给）。
  func handleSignStateChange() {
    let service = TiebaSignService.shared
    let signing = service.isSigning
    defer {
      wasSigning = signing
      if signing { didCelebrateSign = false }
    }
    guard wasSigning, !signing else { return }
    guard service.lastError == nil, service.progressSuccess > 0, !didCelebrateSign else { return }
    // 本页不在屏上时不撒（签到可能是从设置页发起的）：省掉一次全屏动画。
    guard view.window != nil else { return }
    didCelebrateSign = true
    TiebaSceneHaptics.fire("action-success")
    // D2-6：签到成功只留顶栏签到胶囊的柔和微光；Reduce Motion / 高速滚动闸门下整段不播。
    guard TiebaReduceMotion.allowsDecorations, TiebaDecorationAnimationGate.shouldPlayDecorative
    else { return }
    // 单实例柔光：连续成功先摘旧视图，避免叠层。
    signGlowView?.removeFromSuperview()
    signGlowView = nil
    let glow = UIView(frame: signButton.bounds)
    glow.backgroundColor = TiebaChromeTheme.current.tint.withAlphaComponent(0.18)
    glow.layer.cornerRadius = signButton.bounds.height / 2
    glow.isUserInteractionEnabled = false
    signButton.addSubview(glow)
    signGlowView = glow
    TiebaMotionSpec.snappy {
      glow.alpha = 0
    } completion: { [weak self, weak glow] _ in
      glow?.removeFromSuperview()
      if let self, self.signGlowView === glow { self.signGlowView = nil }
    }
  }

  // MARK: - B5 签到（飞行体链路已删除，仅保留无动画的完成反馈）

  @objc func handleSignTap() {
    TiebaSceneHaptics.fire("press")
    guard isLoggedIn else {
      let alert = UIAlertController(title: "提示", message: "签到需要先登录百度账号", preferredStyle: .alert)
      alert.addAction(UIAlertAction(title: "去登录", style: .default) { _ in
        TiebaNavigator.shared.navigate(.login)
      })
      alert.addAction(UIAlertAction(title: "取消", style: .cancel))
      present(alert, animated: true)
      return
    }
    // 空列表 = 还在加载或加载失败，不能当成「全部已签到」：contains 恒 false 会把这个快捷检查
    // 变成提前 return，真实签到流程根本不启动。列表为空时放行，让服务端自己判断。
    if !forums.isEmpty, !forums.contains(where: { !$0.isSign }) {
      TiebaStatusPill.shared.show(message: "今天所有关注的吧都已签到过了", style: .info)
      return
    }
    TiebaSignService.shared.start(presenter: self)
  }

  @objc func handleRefreshControl() {
    TiebaSceneHaptics.fire("press")
    isUserRefresh = true
    loadFollowedForums(force: true)
    loadRecentForums()
  }

  func confirmUnfollow(_ forum: TiebaForumInfo) {
    let alert = UIAlertController(
      title: "取消关注",
      message: "确定不再关注「\(forum.forumName)吧」吗？",
      preferredStyle: .alert
    )
    alert.addAction(UIAlertAction(title: "取消", style: .cancel))
    alert.addAction(UIAlertAction(title: "取消关注", style: .destructive) { [weak self] _ in
      Task { @MainActor in
        do {
          try await TiebaFollowedForums.unfollow(forumId: forum.forumId, forumName: forum.forumName)
          TiebaSceneHaptics.fire("action-success")
          self?.forums.removeAll { $0.forumId == forum.forumId }
          self?.applyList()
          self?.loadFollowedForums(force: true)
        } catch {
          TiebaSceneHaptics.fire("action-fail")
          let message = TiebaErrorCopy.message(for: error)
          TiebaStatusPill.shared.show(
            message: TiebaErrorCopy.isOffline(error) ? "网络不可用，请检查连接后重试" : message,
            style: .error
          )
        }
      }
    })
    present(alert, animated: true)
  }
}

// MARK: - 原生搜索提交（C3）

extension TiebaHomeViewController: UISearchBarDelegate {
  /// 关注页搜索入口：点搜索框直接进入搜索页（搜索页首帧展示搜索历史并聚焦键盘），
  /// 不再先在关注页展开一套无历史的激活态、提交时又收起再压页（多次跳转/闪动）。
  func searchBarShouldBeginEditing(_ searchBar: UISearchBar) -> Bool {
    guard !isOpeningSearch else { return false }
    isOpeningSearch = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.isOpeningSearch = false
      TiebaNavigator.shared.navigate(.search())
    }
    return false
  }

  func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
    let keyword = (searchBar.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    searchController.isActive = false
    TiebaNavigator.shared.navigate(keyword.isEmpty ? .search() : .search(keyword: keyword))
  }

  func searchBarCancelButtonClicked(_ searchBar: UISearchBar) {
    searchController.isActive = false
  }
}