// 发现流控制器 · 事件与动作（纯强类型 TiebaTypedFeedItem，零 [String: Any]）
import UIKit

extension TiebaExploreFeedViewController {
  // MARK: - 事件

  func handleEvent(_ event: TiebaKindListEvent) {
    switch event {
    case .rowTap(let index, let region, let actionIndex):
      handleRowTap(index: index, region: region, actionIndex: actionIndex)
    case .menuAction(let index, let action):
      handleMenuAction(index: index, action: action)
    case .mediaAction(let index, _, let action, let url, let originURL):
      handleMediaAction(index: index, action: action, url: url, originURL: originURL)
    case .reachEnd:
      loadMore()
    case .footerTap:
      if footerRetryNeedsRefresh {
        footerRetryNeedsRefresh = false
        reload()
      } else {
        loadMore()
      }
    case .visibleRangeChange(let start, let end, _):
      // 可见区间 end 含端点（ListKit 文档约定）：转半开区间要 +1。
      let lower = max(start, 0)
      let upper = min(end + 1, items.count)
      guard lower < upper else { break }
      let ids = (lower..<upper).compactMap { index -> String? in
        let id = items[index].id
        return id.isEmpty ? nil : id
      }
      TiebaThreadWarmup.schedule(ids)
    case .refreshRequested:
      TiebaSceneHaptics.fire("press")
      isUserRefresh = true
      needsTopAnchorAfterRefresh = list.isAtTop
      reload()
    default:
      break
    }
  }

  func item(at index: Int) -> TiebaTypedFeedItem? {
    guard items.indices.contains(index) else { return nil }
    return items[index]
  }

  func handleRowTap(index: Int, region: String, actionIndex: Int?) {
    guard let item = item(at: index) else { return }
    switch region {
    case "avatar":
      if item.forumIdentity {
        guard !item.forumName.isEmpty else { return }
        TiebaSceneHaptics.fire("press")
        TiebaNavigator.shared.navigate(.forum(name: item.forumName))
        return
      }
      guard !item.authorId.isEmpty else { return }
      TiebaSceneHaptics.fire("press")
      TiebaNavigator.shared.navigate(.user(uid: item.authorId))
    case "chip":
      guard !item.forumName.isEmpty else { return }
      TiebaSceneHaptics.fire("press")
      TiebaNavigator.shared.navigate(.forum(name: item.forumName))
    case "showMore":
      guard !item.id.isEmpty, expandedIds.insert(item.id).inserted else { return }
      TiebaSceneHaptics.fire("toggle")
      publishInPlace()
    case "action":
      switch actionIndex {
      case 0: openThread(item)
      case 1: shareThread(item)
      case 2: toggleLike(item)
      default: break
      }
    case "media":
      guard !item.hasImageMedia else { return }
      openThread(item)
    case "quote":
      if let quoteId = item.originThread?.threadId, !quoteId.isEmpty {
        TiebaSceneHaptics.fire("press")
        TiebaNavigator.shared.navigate(.thread(id: quoteId))
      } else {
        openThread(item)
      }
    default:
      openThread(item)
    }
  }

  func handleMenuAction(index: Int, action: String) {
    guard let item = item(at: index) else { return }
    switch action {
    case "share":
      shareThread(item)
    case "copy-content":
      copyPostContent(item)
    case "dislike":
      presentDislikeSheet(item)
    case "block":
      blockAuthor(item)
    case "block-forum":
      blockForum(item)
    case "copy-title":
      guard !item.title.isEmpty else { return }
      TiebaClipboard.setString(item.title)
    default:
      break
    }
  }

  func handleMediaAction(index: Int, action: String, url: String?, originURL: String?) {
    guard let item = item(at: index) else { return }
    let source = (originURL.flatMap { $0.isEmpty ? nil : $0 }) ?? url ?? ""
    guard !source.isEmpty else { return }
    if action == "save-image" {
      TiebaFeedImageActions.save(url: source, forumName: item.forumName, presenter: self)
    } else {
      TiebaFeedImageActions.share(
        url: source,
        forumName: item.forumName,
        presenter: self,
        sourceRect: CGRect(x: view.bounds.midX, y: view.bounds.maxY - 40, width: 1, height: 1)
      )
    }
  }

  // MARK: - 动作

  func openThread(_ item: TiebaTypedFeedItem) {
    let target = item.resolvedThreadTarget()
    guard !target.threadId.isEmpty else { return }
    TiebaSceneHaptics.fire("press")
    TiebaNavigator.shared.navigate(.thread(id: target.threadId, postId: target.replyPostId))
  }

  func shareThread(_ item: TiebaTypedFeedItem) {
    let id = item.resolvedThreadTarget().threadId
    guard !id.isEmpty else { return }
    TiebaSceneHaptics.fire("press")
    let url = "https://tieba.baidu.com/p/\(id)"
    TiebaShareSheet.present(text: item.title.isEmpty ? url : "\(item.title)\n\(url)", from: self)
  }

  func copyPostContent(_ item: TiebaTypedFeedItem) {
    let text = item.plainTextForCopy
    guard !text.isEmpty else { return }
    TiebaClipboard.setString(text)
    TiebaSceneHaptics.fire("action-success")
    TiebaStatusPill.shared.show(message: "已复制帖子内容", style: .success)
  }

  func toggleLike(_ item: TiebaTypedFeedItem) {
    let id = item.id
    guard !id.isEmpty, let index = items.firstIndex(where: { $0.id == id }) else { return }
    guard isLoggedIn else {
      TiebaNavigator.shared.navigate(.login)
      return
    }
    let latest = likeMirror[id] ?? item.hasAgree
    let next = !latest
    likeMirror[id] = next
    let generation = (likeGeneration[id] ?? 0) + 1
    likeGeneration[id] = generation
    TiebaSceneHaptics.fire("like")
    applyLike(index, next)

    let target = item.resolvedThreadTarget()
    let knownFirstPostId = item.firstPostId
    guard !target.threadId.isEmpty else { return }
    let previous = likeTasks[id]
    likeTasks[id] = Task { @MainActor [weak self] in
      // 同一行串行发送；只有最后一次点按负责回包/回滚，避免乱序响应把新状态拨回去。
      if let previous { await previous.value }
      guard let self, self.likeGeneration[id] == generation else { return }
      defer {
        if self.likeGeneration[id] == generation { self.likeTasks[id] = nil }
      }
      guard let likePostId = await TiebaThreadActionAPI.resolveThreadFirstPostId(
        threadId: target.threadId,
        known: knownFirstPostId
      ) else {
        guard self.likeGeneration[id] == generation else { return }
        self.likeMirror[id] = latest
        if let current = self.items.firstIndex(where: { $0.id == id }) {
          self.applyLike(current, latest)
        }
        TiebaSceneHaptics.fire("action-fail")
        TiebaStatusPill.shared.show(message: "点赞失败，请稍后重试", style: .error)
        return
      }
      guard self.likeGeneration[id] == generation else { return }
      do {
        try await TiebaThreadActionAPI.setAgree(
          threadId: target.threadId,
          postId: likePostId,
          agree: next
        )
        guard self.likeGeneration[id] == generation else { return }
        TiebaSceneHaptics.fire("action-success")
        TiebaStatusPill.shared.show(message: next ? "点赞成功" : "已取消点赞", style: .success)
      } catch {
        if let vmError = error as? TiebaViewModelError, vmError.message.contains("点过赞") {
          TiebaSceneHaptics.fire("action-success")
          return
        }
        guard self.likeGeneration[id] == generation else { return }
        TiebaSceneHaptics.fire("action-fail")
        self.likeMirror[id] = latest
        if let current = self.items.firstIndex(where: { $0.id == id }) {
          self.applyLike(current, latest)
        }
        TiebaStatusPill.shared.show(
          message: TiebaErrorCopy.message(for: error),
          style: .error
        )
      }
    }
  }

  func applyLike(_ index: Int, _ liked: Bool) {
    guard items.indices.contains(index) else { return }
    items[index].hasAgree = liked
    items[index].zanNum = max(0, items[index].zanNum + (liked ? 1 : -1))
    publishInPlace()
  }

  func blockAuthor(_ item: TiebaTypedFeedItem) {
    let uid = item.authorId
    guard !uid.isEmpty else { return }
    let name = item.authorNameShow.isEmpty ? item.authorName : item.authorNameShow
    let user = TiebaBlockedUser(
      id: String(Int(Date().timeIntervalSince1970 * 1000)),
      uid: uid,
      username: name.isEmpty ? nil : name
    )
    do {
      try TiebaBlockStore.add(user: user)
    } catch {
      TiebaSceneHaptics.fire("action-fail")
      TiebaStatusPill.shared.show(message: "屏蔽失败，请重试", style: .error)
      return
    }
    TiebaSceneHaptics.fire("action-success")
    items.removeAll { $0.authorId == uid }
    if items.isEmpty {
      showState(emptyState, animated: true)
    } else {
      // 原地发布（fresh: false）：删行后只重配/收缩现有页，不整页重测。
      publishInPlace()
    }
  }

  // MARK: - 屏蔽吧

  func blockForum(_ item: TiebaTypedFeedItem) {
    let threadId = item.resolvedThreadTarget().threadId
    guard !threadId.isEmpty else { return }
    let name = item.forumName
    let forumId = item.forumId
    Task { @MainActor in
      do {
        try await TiebaFeedAPI.submitDislike(
          threadId: threadId,
          dislikeIds: TiebaDislikeSheetViewController.forumReasonId,
          forumId: forumId
        )
        TiebaSceneHaptics.fire("action-success")
        TiebaStatusPill.shared.show(
          message: name.isEmpty ? "已屏蔽这个吧" : "已屏蔽 \(name)吧",
          style: .success
        )
        removeForumRows(name: name, threadId: threadId)
      } catch {
        TiebaSceneHaptics.fire("action-fail")
        TiebaStatusPill.shared.show(message: "屏蔽失败，请稍后重试", style: .error)
      }
    }
  }

  func removeForumRows(name: String, threadId: String) {
    let remove: () -> Void = { [weak self] in
      guard let self else { return }
      self.items.removeAll { item in
        if !name.isEmpty, item.forumName == name { return true }
        return item.id == threadId
      }
      if self.items.isEmpty {
        self.showState(self.emptyState, animated: true)
      } else {
        self.publishInPlace()
      }
    }
    guard let index = items.firstIndex(where: { $0.id == threadId }) else {
      remove()
      return
    }
    list.collapseRowThen(atIndex: index, remove: remove)
  }

  // MARK: - 不感兴趣

  func presentDislikeSheet(_ item: TiebaTypedFeedItem) {
    TiebaSceneHaptics.fire("sheet-present")
    let sheet = TiebaDislikeSheetViewController { [weak self] ids in
      self?.submitDislike(item, ids: ids)
    }
    present(sheet, animated: true)
  }

  func submitDislike(_ item: TiebaTypedFeedItem, ids: String) {
    let threadId = item.resolvedThreadTarget().threadId
    guard !threadId.isEmpty else { return }
    let forumId = item.forumId
    Task { @MainActor [weak self] in
      do {
        try await TiebaFeedAPI.submitDislike(threadId: threadId, dislikeIds: ids, forumId: forumId)
        TiebaSceneHaptics.fire("action-success")
        TiebaStatusPill.shared.show(message: "已减少此类内容推荐", style: .success)
        guard let self, let index = self.items.firstIndex(where: { $0.id == threadId }) else {
          return
        }
        self.list.collapseRowThen(atIndex: index) {
          self.items.removeAll { $0.id == threadId }
          if self.items.isEmpty {
            self.showState(self.emptyState, animated: true)
          } else {
            self.publishInPlace()
          }
        }
      } catch {
        TiebaSceneHaptics.fire("action-fail")
        TiebaStatusPill.shared.show(message: "提交失败，请稍后重试", style: .error)
      }
    }
  }
}
