// TiebaSearchViewController 的动作片（由 TiebaSearchViewController.swift 拆出，逐字搬运；
// 成员跨文件可见性只在确实被引用的那一处放宽）。
//
// 列表事件分发（点行/菜单/媒体）、拉黑与点踩、点赞、跳转与分享，以及 UISearchBarDelegate。

import UIKit

extension TiebaSearchViewController {

  // MARK: - 事件

  func handleEvent(_ event: TiebaKindListEvent) {
    switch event {
    case .rowTap(let index, let region, let actionIndex):
      handleRowTap(index: index, region: region, actionIndex: actionIndex)
    case .menuAction(let index, let action):
      handleMenuAction(index: index, action: action)
    case .mediaAction(let index, _, let action, let url, let originURL):
      handleMediaAction(index: index, action: action, url: url, originURL: originURL)
    case .reachEnd, .footerTap:
      loadMore()
    case .visibleRangeChange(let start, let end, let count):
      if activeTab == .thread {
        // 可见区间 end 含端点（ListKit 文档约定）：转半开区间要 +1。
        let lower = max(start, 0)
        let upper = min(end + 1, threadHits.count)
        if lower < upper {
          // 滚动停稳后预热可见的前两条帖子（issue #16 第 4 点：进帖更快）。
          let ids = (lower..<upper).map { threadHits[$0].id }
          TiebaThreadWarmup.schedule(ids)
        }
        // 距页尾 ≤4 行时预取下一页，用户滚到底时直接发布（issue #16 第 4 点）。
        prefetchNextPageIfNeeded(visibleEnd: end + 1, total: count)
      }
    case .refreshRequested:
      TiebaSceneHaptics.fire("press")
      isUserRefresh = true
      // 下拉刷新 = 用户主动要最新结果：丢掉进程内搜索页缓存，否则会拿回 5 分钟内的旧结果。
      TiebaSearchAPI.clearThreadPageCache()
      runSearch(reset: true)
    default:
      break
    }
  }

  private func handleRowTap(index: Int, region: String, actionIndex: Int?) {
    switch activeTab {
    case .thread:
      guard threadHits.indices.contains(index) else { return }
      let thread = threadHits[index]
      switch region {
      case "chip":
        guard !thread.item.forumName.isEmpty else { return }
        TiebaNavigator.shared.navigate(.forum(name: thread.item.forumName))
      case "action":
        switch actionIndex {
        case 1: shareThread(thread, index: index)
        case 2: toggleLike(thread, index: index)
        default: openThread(thread)
        }
      case "showMore":
        guard !thread.id.isEmpty else { return }
        expandedIds.toggle(thread.id)
        TiebaSceneHaptics.fire("toggle")
        // 展开/收起长文是同一结果集内的内容更新：同页键重推，不换页、不丢滚动位。
        publish(fresh: false)
      case "quote":
        if let quoteId = thread.item.originThread?.threadId, !quoteId.isEmpty {
          TiebaSceneHaptics.fire("press")
          TiebaNavigator.shared.navigate(.thread(id: quoteId))
        } else {
          openThread(thread)
        }
      default:
        openThread(thread)
      }
    case .forum:
      guard forumHits.indices.contains(index) else { return }
      let name = forumHits[index].name
      guard !name.isEmpty else { return }
      TiebaSceneHaptics.fire("press")
      TiebaNavigator.shared.navigate(.forum(name: name))
    case .user:
      var index = index
      if let match = visibleUIDMatch {
        if index == 0 {
          TiebaSceneHaptics.fire("press")
          TiebaNavigator.shared.navigate(.user(uid: match.tiebaUid))
          return
        }
        index -= 1
      }
      guard userHits.indices.contains(index) else { return }
      let uid = userHits[index].uid
      guard !uid.isEmpty else { return }
      TiebaSceneHaptics.fire("press")
      TiebaNavigator.shared.navigate(.user(uid: uid))
    }
  }

  private func handleMenuAction(index: Int, action: String) {
    guard activeTab == .thread, threadHits.indices.contains(index) else { return }
    let thread = threadHits[index]
    switch action {
    case "block":
      blockAuthor(thread)
    case "dislike":
      presentDislikeSheet(thread, index: index)
    case "copy-title":
      guard !thread.item.title.isEmpty else { return }
      TiebaClipboard.setString(thread.item.title)
    default:
      break
    }
  }

  /// 行内图片长按菜单（保存照片 / 分享照片）：url 优先 originURL（空串按缺省，
  /// 与旧 payload 判读同）。
  private func handleMediaAction(index: Int, action: String, url: String?, originURL: String?) {
    guard activeTab == .thread, threadHits.indices.contains(index) else { return }
    let source = (originURL.flatMap { $0.isEmpty ? nil : $0 }) ?? url ?? ""
    guard !source.isEmpty else { return }
    let forumName = threadHits[index].item.forumName
    if action == "save-image" {
      TiebaFeedImageActions.save(url: source, forumName: forumName, presenter: self)
    } else {
      TiebaFeedImageActions.share(
        url: source,
        forumName: forumName,
        presenter: self,
        sourceRect: list.shareAnchor(row: index, in: view) ?? CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
      )
    }
  }

  /// 不感兴趣：原因面板 → 上报 → 折叠退场（与动态流同一面板类/上报接口）。
  private func presentDislikeSheet(_ hit: TiebaSearchAPI.ThreadHit, index: Int) {
    TiebaSceneHaptics.fire("sheet-present")
    let sheet = TiebaDislikeSheetViewController { [weak self] ids in
      self?.submitDislike(hit, index: index, ids: ids)
    }
    present(sheet, animated: true)
  }

  private func submitDislike(_ hit: TiebaSearchAPI.ThreadHit, index: Int, ids: String) {
    guard !hit.id.isEmpty, activeTab == .thread, threadHits.indices.contains(index),
      threadHits[index].id == hit.id else { return }
    let owner = TiebaBackgroundSnapshot.shared.uid
    let sequence = requestSeq
    let forumId = hit.item.forumId
    Task { @MainActor [weak self] in
      guard owner == TiebaBackgroundSnapshot.shared.uid else { return }
      do {
        try await TiebaFeedAPI.submitDislike(
          threadId: hit.id,
          dislikeIds: ids,
          forumId: forumId
        )
        guard let self, owner == TiebaBackgroundSnapshot.shared.uid,
          self.requestSeq == sequence, self.activeTab == .thread,
          let current = self.threadHits.firstIndex(where: { $0.id == hit.id }) else { return }
        TiebaSceneHaptics.fire("action-success")
        self.list.collapseRowThen(atIndex: current) {
          guard owner == TiebaBackgroundSnapshot.shared.uid,
            self.requestSeq == sequence, self.activeTab == .thread else { return }
          self.threadHits.removeAll { $0.id == hit.id }
          if self.threadHits.isEmpty {
            self.showState(self.emptyResultState())
          } else {
            self.publish(fresh: true)
          }
        }
      } catch {
        guard let self, owner == TiebaBackgroundSnapshot.shared.uid,
          self.requestSeq == sequence, self.activeTab == .thread, self.viewIfLoaded?.window != nil else { return }
        TiebaSceneHaptics.fire("action-fail")
        let message = TiebaErrorCopy.message(for: error)
        TiebaStatusPill.shared.show(
          message: TiebaErrorCopy.isOffline(error) ? "网络不可用，请检查连接后重试" : message,
          style: .error,
          in: self.view
        )
      }
    }
  }

  private func openThread(_ hit: TiebaSearchAPI.ThreadHit) {
    guard !hit.id.isEmpty else { return }
    TiebaSceneHaptics.fire("press")
    TiebaNavigator.shared.navigate(.thread(id: hit.id))
  }

  private func shareThread(_ hit: TiebaSearchAPI.ThreadHit, index: Int) {
    let url = "https://tieba.baidu.com/p/\(hit.id)"
    let title = hit.item.title
    TiebaShareSheet.present(text: title.isEmpty ? url : "\(title)\n\(url)", from: self,
                            sourceRect: list.shareAnchor(row: index, in: view))
  }

  private func toggleLike(_ hit: TiebaSearchAPI.ThreadHit, index: Int) {
    let id = hit.id
    guard !id.isEmpty else { return }
    guard !TiebaBackgroundSnapshot.shared.bduss.isEmpty else {
      TiebaNavigator.shared.navigate(.login)
      return
    }
    guard likeTasks[id] == nil else { return }
    let owner = TiebaBackgroundSnapshot.shared.uid
    let latest = likeMirror[id] ?? hit.item.hasAgree
    let next = !latest
    likeMirror[id] = next
    let generation = (likeGeneration[id] ?? 0) + 1
    likeGeneration[id] = generation
    TiebaSceneHaptics.fire("like")
    applyLike(index, next)
    let target = hit.item.resolvedThreadTarget()
    let threadId = target.threadId.isEmpty ? id : target.threadId
    let knownFirstPostId = hit.item.firstPostId
    likeTasks[id] = Task { @MainActor [weak self] in
      guard let self, self.likeGeneration[id] == generation else { return }
      defer {
        if self.likeGeneration[id] == generation { self.likeTasks[id] = nil }
      }
      guard !Task.isCancelled, owner == TiebaBackgroundSnapshot.shared.uid else { return }
      guard let likePostId = await TiebaThreadActionAPI.resolveThreadFirstPostId(
        threadId: threadId,
        known: knownFirstPostId
      ) else {
        guard !Task.isCancelled, self.likeGeneration[id] == generation, owner == TiebaBackgroundSnapshot.shared.uid else { return }
        self.likeMirror[id] = latest
        if let current = self.threadHits.firstIndex(where: { $0.id == id }) {
          self.applyLike(current, latest)
        }
        TiebaStatusPill.shared.show(
          message: "点赞失败，请稍后重试", style: .error, in: self.view
        )
        return
      }
      guard !Task.isCancelled, self.likeGeneration[id] == generation, owner == TiebaBackgroundSnapshot.shared.uid else { return }
      do {
        try await TiebaThreadActionAPI.setAgree(
          threadId: threadId, postId: likePostId, agree: next
        )
      } catch {
        guard !Task.isCancelled, self.likeGeneration[id] == generation, owner == TiebaBackgroundSnapshot.shared.uid else { return }
        if next, let vmError = error as? TiebaViewModelError, vmError.message.contains("点过赞") {
          return
        }
        self.likeMirror[id] = latest
        if let current = self.threadHits.firstIndex(where: { $0.id == id }) {
          self.applyLike(current, latest)
        }
        TiebaStatusPill.shared.show(
          message: TiebaErrorCopy.message(for: error),
          style: .error,
          in: self.view
        )
      }
    }
  }

  private func applyLike(_ index: Int, _ liked: Bool) {
    guard threadHits.indices.contains(index) else { return }
    let id = threadHits[index].id
    for row in threadHits.indices where threadHits[row].id == id && threadHits[row].item.hasAgree != liked {
      threadHits[row].item.hasAgree = liked
      threadHits[row].item.zanNum = max(0, threadHits[row].item.zanNum + (liked ? 1 : -1))
    }
    publish(fresh: false)
  }

  private func blockAuthor(_ hit: TiebaSearchAPI.ThreadHit) {
    let uid = hit.item.authorId
    guard !uid.isEmpty else { return }
    let name = hit.item.authorName
    let user = TiebaBlockedUser(
      id: String(Int(Date().timeIntervalSince1970 * 1000)),
      uid: uid,
      username: name.isEmpty ? nil : name
    )
    do {
      try TiebaBlockStore.add(user: user)
    } catch {
      TiebaSceneHaptics.fire("action-fail")
      TiebaStatusPill.shared.show(message: "屏蔽失败，请重试", style: .error, in: view)
      return
    }
    TiebaSceneHaptics.fire("action-success")
    threadHits.removeAll { $0.id == hit.id }
    if threadHits.isEmpty {
      showState(emptyResultState())
    } else {
      publish(fresh: true)
    }
  }
}

// MARK: - 搜索输入框事件

extension TiebaSearchViewController: UISearchBarDelegate, UISearchControllerDelegate {
  func didPresentSearchController(_ searchController: UISearchController) {
    searchField.becomeFirstResponder()
  }

  func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
    guard searchField.markedTextRange == nil else { return }
    handleSearchTextChange(searchText)
  }

  func handleSearchTextChange(_ searchText: String) {
    // 清空输入 = 回到历史态：撤掉旧关键词结果/排序入口，避免空搜索框下仍显示旧结果。
    let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty, hasSearched || !keyword.isEmpty {
      cancelActiveSearch()
      cancelUIDMatch()
      resetForClearedQuery()
    }
    // 编辑态决定历史/建议覆盖层可见性（聚焦显示建议，收起键盘回结果）。
    updateChrome()
    scheduleSuggestions(for: searchText)
    refreshSuggestionDisplay()
  }

  func searchBarTextDidBeginEditing(_ searchBar: UISearchBar) {
    updateChrome()
    refreshSuggestionDisplay()
  }

  func searchBarTextDidEndEditing(_ searchBar: UISearchBar) {
    updateChrome()
  }

  func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
    commit(searchBar.text ?? "")
  }

  func searchBarCancelButtonClicked(_ searchBar: UISearchBar) {
    if hasSearched, !keyword.isEmpty {
      suggestTask?.cancel()
      cancelUIDMatch()
      searchBar.text = keyword
      returnAfterSearchDismissal = false
      return
    }
    returnAfterSearchDismissal = (searchBar.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    clearSearchQuery()
  }

  func didDismissSearchController(_ searchController: UISearchController) {
    if returnAfterSearchDismissal {
      returnAfterSearchDismissal = false
      if navigationController?.topViewController === parent { TiebaNavigator.shared.goBack() }
      return
    }
    if hasSearched { searchController.searchBar.text = keyword }
    updateChrome()
  }
}
