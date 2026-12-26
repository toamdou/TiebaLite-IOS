// TiebaHomeViewController 的 动作/交互 分片（重构版）。
import UIKit

extension TiebaHomeViewController {

  /// 底栏重复点击：不在顶部先回顶；已在顶部再触发刷新。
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

  // MARK: - 最近访问

  func toggleHistory() {
    let top = -collectionView.adjustedContentInset.top
    let oldOffset = collectionView.contentOffset.y
    let oldHeight = TiebaHomeRecentCell.height(expanded: historyExpanded)
    historyExpanded.toggle()
    TiebaSceneHaptics.fire("toggle")
    refreshHistoryHeader()
    UIAccessibility.post(
      notification: .announcement,
      argument: historyExpanded ? "已展开最近访问" : "已收起最近访问"
    )
    let delta = TiebaHomeRecentCell.height(expanded: historyExpanded) - oldHeight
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

  /// 顶部轻量搜索入口：提交后压搜索页（不在此处展开无历史激活态）。
  func openSearch() {
    guard !isOpeningSearch else { return }
    isOpeningSearch = true
    TiebaSceneHaptics.fire("press")
    DispatchQueue.main.async { [weak self] in
      self?.isOpeningSearch = false
      TiebaNavigator.shared.navigate(.search())
    }
  }

  // MARK: - 动作

  /// 排序切换：只重排关注吧行并保持当前滚动位置（不跳回顶部）。
  @objc func handleSortTap() {
    guard isLoggedIn else { return }
    TiebaSceneHaptics.fire("toggle")
    sortModeTouched = true
    let top = -collectionView.adjustedContentInset.top
    let oldOffset = collectionView.contentOffset
    sortMode = sortMode == .level ? .name : .level
    saveSortMode()
    if forums.isEmpty == false { activeState = nil }
    applyList(animated: false)
    collectionView.layoutIfNeeded()
    let maxY = max(
      top,
      collectionView.contentSize.height - collectionView.bounds.height
        + collectionView.adjustedContentInset.bottom
    )
    let target = min(max(oldOffset.y, top), maxY)
    if abs(collectionView.contentOffset.y - target) > 0.5 {
      collectionView.setContentOffset(
        CGPoint(x: oldOffset.x, y: target), animated: false
      )
    }
    UIAccessibility.post(
      notification: .announcement,
      argument: sortMode == .level ? "已按等级排序" : "已按名称排序"
    )
  }

  // MARK: - 一键签到

  @objc func handleSignTap() {
    TiebaSceneHaptics.fire("press")
    guard isLoggedIn else {
      let alert = UIAlertController(
        title: "提示", message: "签到需要先登录百度账号", preferredStyle: .alert)
      alert.addAction(UIAlertAction(title: "去登录", style: .default) { _ in
        TiebaNavigator.shared.navigate(.login)
      })
      alert.addAction(UIAlertAction(title: "取消", style: .cancel))
      present(alert, animated: true)
      return
    }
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
    TiebaDestructiveConfirm.present(
      title: "取消关注",
      message: "确定不再关注「\(forum.forumName)吧」吗？",
      confirmTitle: "取消关注",
      cancelTitle: "取消",
      from: self
    ) { [weak self] in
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
    }
  }
}
