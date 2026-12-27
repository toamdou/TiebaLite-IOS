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

  func signForum(_ forum: TiebaForumInfo) {
    let id = forum.forumId
    let uid = TiebaUserAPI.uid
    let service = TiebaSignService.shared
    guard isLoggedIn, !id.isEmpty, uid == followedForumsUid, !batchSuccess.contains(id),
      !unfollowingIDs.contains(id), accountGeneration == service.accountGeneration,
      displayedForumsByID[id]?.isSign == false, !signingForumIDs.contains(id),
      let generation = service.beginSingle(id, uid: uid) else { return }
    let signDay = TiebaFollowedForums.today()
    let verifyFirst = failedSingles.contains(id) || failedBatch.contains(id)
    signingForumIDs.insert(id)
    failedSingles.remove(id)
    applySignButton()
    Task { @MainActor [weak self] in
      defer {
        service.endSingle(id, generation: generation)
        if uid == TiebaUserAPI.uid, generation == self?.accountGeneration {
          self?.signingForumIDs.remove(id)
          self?.applySignButton()
        }
      }
      do {
        guard generation == service.accountGeneration, uid == TiebaUserAPI.uid else { return }
        if verifyFirst {
          let latest = try await TiebaFollowedForums.fetchAll(force: true)
          guard generation == service.accountGeneration, uid == TiebaUserAPI.uid,
            let self, self.isLoggedIn else { return }
          guard let current = latest.first(where: { $0.forumId == id }), !current.isSign else {
            self.failedSingles.remove(id)
            self.loadFollowedForums()
            return
          }
        }
        let tbs = try await TiebaSession.requireTbs()
        guard signDay == TiebaFollowedForums.today(), generation == service.accountGeneration, uid == TiebaUserAPI.uid, self?.isLoggedIn == true else { return }
        let result = try await TiebaForumFeedAPI.sign(forumName: forum.forumName, tbs: tbs, forumId: id)
        guard generation == service.accountGeneration, uid == TiebaUserAPI.uid, let self, self.isLoggedIn else { return }
        guard signDay == TiebaFollowedForums.today() else {
          self.loadFollowedForums(force: true)
          return
        }
        guard result.isSuccess || result.errorCode == 1101 else {
          self.failedSingles.insert(id)
          guard self.viewIfLoaded?.window != nil else { return }
          TiebaSceneHaptics.fire("action-fail")
          TiebaStatusPill.shared.show(
            message: result.errorMessage.isEmpty ? "签到失败，请稍后重试" : result.errorMessage, style: .error)
          return
        }
        TiebaFollowedForums.markSigned([id], uid: uid)
        if let index = self.forums.firstIndex(where: { $0.forumId == id }) {
          self.forums[index].isSign = true
          self.applyList()
        }
        if self.viewIfLoaded?.window != nil {
          TiebaSceneHaptics.fire("action-success")
          UIAccessibility.post(notification: .announcement, argument: "\(TiebaSignCopy.forumDisplayName(forum.displayName))已签到")
        }
      } catch {
        guard generation == service.accountGeneration, uid == TiebaUserAPI.uid, self?.isLoggedIn == true else { return }
        self?.failedSingles.insert(id)
        guard self?.viewIfLoaded?.window != nil else { return }
        TiebaSceneHaptics.fire("action-fail")
        TiebaStatusPill.shared.show(message: TiebaErrorCopy.message(for: error), style: .error)
      }
    }
  }

  // MARK: - 一键签到

  @objc func handleSignTap() {
    guard signingForumIDs.isEmpty else { return }
    let service = TiebaSignService.shared
    guard service.accountGeneration == accountGeneration, followedForumsUid == TiebaUserAPI.uid else { return }
    if service.isSigning {
      service.cancel()
      return
    }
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
    if loadedDay != TiebaFollowedForums.today() {
      loadFollowedForums(force: true)
      return
    }
    if !forums.isEmpty, forums.allSatisfy({ $0.isSign || batchSuccess.contains($0.forumId) }) {
      TiebaStatusPill.shared.show(message: "今天所有关注的吧都已签到过了", style: .info)
      return
    }
    let failed = failedSingles.union(failedBatch).intersection(forums.filter { !$0.isSign }.map(\.forumId)).subtracting(batchSuccess)
    service.start(presenter: self, retryIDs: failedSignCount > 0 ? failed : nil)
  }

  @objc func handleRefreshControl() {
    isUserRefresh = true
    loadFollowedForums(force: true)
    loadRecentForums()
  }

  func confirmUnfollow(_ forum: TiebaForumInfo) {
    guard !unfollowingIDs.contains(forum.forumId) else { return }
    let generation = accountGeneration
    let uid = followedForumsUid
    TiebaDestructiveConfirm.present(
      title: "取消关注",
      message: "确定不再关注「\(forum.forumName)吧」吗？",
      confirmTitle: "取消关注",
      cancelTitle: "取消",
      from: self
    ) { [weak self] in
      Task { @MainActor in
        guard generation == self?.accountGeneration, uid == TiebaUserAPI.uid,
          self?.unfollowingIDs.insert(forum.forumId).inserted == true else { return }
        defer {
          if generation == self?.accountGeneration { self?.unfollowingIDs.remove(forum.forumId) }
        }
        do {
          try await TiebaFollowedForums.unfollow(forumId: forum.forumId, forumName: forum.forumName)
          guard generation == self?.accountGeneration, uid == TiebaUserAPI.uid else { return }
          // 确认弹层已提供触觉，结果只更新列表或显示错误。
          self?.failedSingles.remove(forum.forumId)
          self?.forums.removeAll { $0.forumId == forum.forumId }
          self?.applyList()
          self?.loadFollowedForums(force: true)
        } catch {
          guard generation == self?.accountGeneration, uid == TiebaUserAPI.uid else { return }
          guard self?.viewIfLoaded?.window != nil else { return }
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
