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
        case 1: shareThread(thread)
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
        sourceRect: CGRect(x: view.bounds.midX, y: view.bounds.maxY - 40, width: 1, height: 1)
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
    guard !hit.id.isEmpty else { return }
    let forumId = hit.item.forumId
    Task { @MainActor [weak self] in
      do {
        try await TiebaFeedAPI.submitDislike(
          threadId: hit.id,
          dislikeIds: ids,
          forumId: forumId
        )
        TiebaSceneHaptics.fire("action-success")
        guard let self else { return }
        // 先折叠再删（旧实现的折叠 id + 360ms 兜底）：下面卡片等新快照补位。
        self.list.collapseRowThen(atIndex: index) {
          self.threadHits.removeAll { $0.id == hit.id }
          if self.threadHits.isEmpty {
            self.showState(.empty(image: "doc.text.magnifyingglass", text: self.emptyText, retryTitle: "重试"))
          } else {
            self.publish(fresh: true)
          }
        }
      } catch {
        TiebaSceneHaptics.fire("action-fail")
        let message = TiebaErrorCopy.message(for: error)
        TiebaStatusPill.shared.show(
          message: TiebaErrorCopy.isOffline(error) ? "网络不可用，请检查连接后重试" : message,
          style: .error,
          in: self?.view
        )
      }
    }
  }

  private func openThread(_ hit: TiebaSearchAPI.ThreadHit) {
    guard !hit.id.isEmpty else { return }
    TiebaSceneHaptics.fire("press")
    TiebaNavigator.shared.navigate(.thread(id: hit.id))
  }

  private func shareThread(_ hit: TiebaSearchAPI.ThreadHit) {
    let url = "https://tieba.baidu.com/p/\(hit.id)"
    let title = hit.item.title
    TiebaShareSheet.present(text: title.isEmpty ? url : "\(title)\n\(url)", from: self)
  }

  private func toggleLike(_ hit: TiebaSearchAPI.ThreadHit, index: Int) {
    let id = hit.id
    guard !id.isEmpty else { return }
    guard !TiebaBackgroundSnapshot.shared.bduss.isEmpty else {
      TiebaNavigator.shared.navigate(.login)
      return
    }
    let latest = likeMirror[id] ?? hit.item.hasAgree
    let next = !latest
    likeMirror[id] = next
    let generation = (likeGeneration[id] ?? 0) + 1
    likeGeneration[id] = generation
    TiebaSceneHaptics.fire("like")
    applyLike(index, next)
    let previous = likeTasks[id]
    likeTasks[id] = Task { @MainActor [weak self] in
      // 同一行串行发送；只有最后一次点按负责回包/回滚，避免乱序响应把新状态拨回去。
      if let previous { await previous.value }
      guard let self, self.likeGeneration[id] == generation else { return }
      defer {
        if self.likeGeneration[id] == generation { self.likeTasks[id] = nil }
      }
      do {
        try await TiebaThreadActionAPI.setAgree(threadId: id, postId: id, agree: next)
        guard self.likeGeneration[id] == generation else { return }
        TiebaSceneHaptics.fire("action-success")
        TiebaStatusPill.shared.show(message: next ? "点赞成功" : "已取消点赞", style: .success, in: self.view)
      } catch {
        if let vmError = error as? TiebaViewModelError, vmError.message.contains("点过赞") {
          TiebaSceneHaptics.fire("action-success")
          return
        }
        guard self.likeGeneration[id] == generation else { return }
        TiebaSceneHaptics.fire("action-fail")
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
    threadHits[index].item.hasAgree = liked
    threadHits[index].item.zanNum = max(0, threadHits[index].item.zanNum + (liked ? 1 : -1))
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
      showState(.empty(image: "doc.text.magnifyingglass", text: emptyText, retryTitle: "重试"))
    } else {
      publish(fresh: true)
    }
  }
}

// MARK: - UISearchBarDelegate

extension TiebaSearchViewController: UISearchBarDelegate {
  func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
    // 清空输入 = 回到历史态：撤掉旧关键词结果/排序入口，避免空搜索框下仍显示旧结果。
    let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty, hasSearched || !keyword.isEmpty {
      cancelActiveSearch()
      cancelUIDMatch()
      resetForClearedQuery()
    }
    // 编辑态决定历史/建议区可见性（聚焦显示建议，收起键盘回结果）。
    updateChrome()
    scheduleSuggestions(for: searchText)
    refreshSuggestionDisplay()
  }

  func searchBarTextDidBeginEditing(_ searchBar: UISearchBar) {
    updateChrome()
    refreshSuggestionDisplay()
    scheduleScopeBarOverlapUpdate()
  }

  func searchBarTextDidEndEditing(_ searchBar: UISearchBar) {
    updateChrome()
    scheduleScopeBarOverlapUpdate()
  }

  func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
    searchBar.resignFirstResponder()
    commit(searchBar.text ?? "")
  }

  /// 「贴 / 吧 / 人」= 系统 scope bar 的选中项（替代旧实现自绘分段行）。
  func searchBar(_ searchBar: UISearchBar, selectedScopeButtonIndexDidChange selectedScope: Int) {
    handleScopeChange(selectedScope)
  }

  func searchBarCancelButtonClicked(_ searchBar: UISearchBar) {
    // 系统搜索控制器的取消既清文本又收起搜索态（scope bar 一并消失）；
    // 空文本点取消 = 返回上一屏（旧实现交互保留）。
    if (searchBar.text ?? "").isEmpty {
      TiebaNavigator.shared.goBack()
      return
    }
    searchBar.text = ""
    cancelActiveSearch()
    cancelUIDMatch()
    resetForClearedQuery()
    suggestTask?.cancel()
    suggestTask = nil
    remoteSuggestions = []
    refreshHistory()
    updateChrome()
    scheduleScopeBarOverlapUpdate()
  }
}
