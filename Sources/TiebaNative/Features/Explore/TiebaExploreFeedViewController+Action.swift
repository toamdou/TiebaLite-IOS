// 发现流控制器 · 事件与动作（纯强类型 TiebaTypedFeedItem，零 [String: Any]）
import UIKit

extension TiebaTypedFeedItem {
  var exploreQuoteID: String {
    if originThread?.isDeleted == true { return "" }
    if let id = originThread?.threadId, !id.isEmpty { return id }
    let target = resolvedThreadTarget()
    return target.replyPostId == nil ? "" : target.threadId
  }

  var exploreShareText: String? {
    let target = resolvedThreadTarget()
    guard !target.threadId.isEmpty, !isDeleted else { return nil }
    var link = "https://tieba.baidu.com/p/\(target.threadId)"
    if let post = target.replyPostId { link += "?pid=\(post)#\(post)" }
    let headline = originThread?.isDeleted == true ? "" : TiebaRowDict.singleLine(title)
    return headline.isEmpty ? link : "\(headline)\n\(link)"
  }
}

/// 推荐、关注和话题可能以不同的行 ID 展示同一主帖。写请求和计数以主帖为准。
@MainActor
final class TiebaExploreLikes {
  struct Change {
    let id: String
    let liked: Bool
    let count: Double

    @discardableResult
    func apply(to rows: inout [TiebaTypedFeedItem]) -> Bool {
      var changed = false
      for i in rows.indices where rows[i].resolvedThreadTarget().threadId == id {
        guard rows[i].hasAgree != liked || rows[i].zanNum != count else { continue }
        rows[i].hasAgree = liked
        rows[i].zanNum = count
        changed = true
      }
      return changed
    }
  }

  private static let observers = NSHashTable<TiebaExploreLikes>.weakObjects()
  // 只在读请求存活期间记录已结束的写入，避免旧回包冲掉点赞或回滚。
  @MainActor final class Read {
    fileprivate var completed: [String: Change] = [:]

    init() {
      TiebaExploreLikes.syncAccount()
      TiebaExploreLikes.reads.add(self)
    }

    func reconcile(_ rows: inout [TiebaTypedFeedItem]) {
      TiebaExploreLikes.syncAccount()
      guard TiebaExploreLikes.reads.contains(self) else { return }
      for change in completed.values { change.apply(to: &rows) }
    }
  }

  private static let reads = NSHashTable<Read>.weakObjects()
  private static var pending: [String: (token: UUID, change: Change)] = [:]
  private static var account = ""
  var onChange: ((Change) -> Void)?

  init() { Self.observers.add(self) }

  private static func syncAccount() {
    let snapshot = TiebaBackgroundSnapshot.shared
    let uid = snapshot.bduss.isEmpty ? "" : snapshot.uid
    if account != uid {
      pending.removeAll()
      reads.removeAllObjects()
      account = uid
    }
  }

  @discardableResult
  static func mergePending(into rows: inout [TiebaTypedFeedItem]) -> Bool {
    syncAccount()
    var changed = false
    for entry in pending.values where entry.change.apply(to: &rows) { changed = true }
    return changed
  }

  static func toggle(_ item: TiebaTypedFeedItem, displayed: TiebaFeedRowModel?, from presenter: UIViewController) {
    syncAccount()
    // 异步测量期间屏上仍可能是刷新前的行，或尚未呈现上一笔点赞。
    let id = item.resolvedThreadTarget().threadId
    guard let displayed, displayed.threadId == id, displayed.isLiked == item.hasAgree,
          !id.isEmpty, id != "0", !item.isDeleted, pending[id] == nil else { return }
    guard !TiebaBackgroundSnapshot.shared.bduss.isEmpty else {
      TiebaNavigator.shared.navigate(.login)
      return
    }
    let token = UUID()
    let before = Change(id: id, liked: item.hasAgree, count: max(0, item.zanNum))
    let next = Change(id: id, liked: !before.liked, count: max(0, before.count + (before.liked ? -1 : 1)))
    pending[id] = (token, next)
    for observer in observers.allObjects { observer.onChange?(next) }
    TiebaSceneHaptics.fire("like")
    Task { @MainActor [weak presenter] in
      @MainActor func current() -> Bool {
        syncAccount()
        return pending[id]?.token == token
      }
      defer {
        if current() {
          for read in reads.allObjects { read.completed[id] = next }
          pending[id] = nil
        }
      }
      guard current() else { return }
      var message = "点赞失败，请稍后重试"
      let known = item.threadId == id && item.firstPostId != "0" ? item.firstPostId : ""
      if let post = await TiebaThreadActionAPI.resolveThreadFirstPostId(threadId: id, known: known) {
        guard current() else { return }
        do {
          try await TiebaThreadActionAPI.setAgree(threadId: id, postId: post, agree: next.liked)
          return
        } catch {
          if next.liked, let api = error as? TiebaViewModelError, api.message.contains("点过赞") { return }
          message = TiebaErrorCopy.message(for: error)
        }
      }
      guard current() else { return }
      for read in reads.allObjects { read.completed[id] = before }
      pending[id] = nil
      for observer in observers.allObjects { observer.onChange?(before) }
      guard let view = presenter?.viewIfLoaded, let window = view.window,
            view.convert(view.bounds, to: window).intersects(window.bounds),
            presenter?.navigationController?.visibleViewController?.viewIfLoaded.map({ view.isDescendant(of: $0) || view === $0 }) != false
      else { return }
      TiebaStatusPill.shared.show(message: message, style: .error)
    }
  }
}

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
      guard list.footerState == .more else { return }
      loadMore()
    case .footerTap:
      guard list.footerState == .retry, !isLoading, !isLoadingMore else { return }
      if footerRetryNeedsRefresh {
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
        let id = items[index].resolvedThreadTarget().threadId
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
    case "avatar", "author":
      if region == "avatar" && !item.forumName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        TiebaSceneHaptics.fire("press")
        TiebaNavigator.shared.navigate(.forum(name: item.forumName))
        return
      }
      guard !item.authorId.isEmpty, item.authorId != "0" else { return }
      TiebaSceneHaptics.fire("press")
      TiebaNavigator.shared.navigate(.user(uid: item.authorId))
    case "chip":
      guard !item.forumName.isEmpty else { return }
      TiebaSceneHaptics.fire("press")
      TiebaNavigator.shared.navigate(.forum(name: item.forumName))
    case "showMore":
      guard !item.id.isEmpty else { return }
      expandedIds.toggle(item.id)
      let expanded = expandedIds.contains(item.id)
      if canUpdateInputCacheInPlace() {
        inputCache.setExpanded(itemId: item.id, expanded: expanded)
        inputCache.markAligned(to: itemsRevision)
      } else {
        inputCache.invalidate()
      }
      TiebaSceneHaptics.fire("toggle")
      publishInPlace()
    case "action":
      switch actionIndex {
      case 0: openThread(item)
      case 1: shareThread(item, index: index)
      case 2: TiebaExploreLikes.toggle(item, displayed: list.feedModel(at: index), from: self)
      default: break
      }
    case "media":
      guard !item.hasImageMedia else { return }
      openThread(item)
    case "quote":
      guard item.originThread?.isDeleted != true else {
        TiebaStatusPill.shared.show(message: "原帖已删除", style: .error)
        return
      }
      let quoteId = item.exploreQuoteID
      if !quoteId.isEmpty {
        TiebaSceneHaptics.fire("press")
        TiebaNavigator.shared.navigate(.thread(id: quoteId))
      } else {
        TiebaStatusPill.shared.show(message: "原帖暂不可用", style: .error)
      }
    default:
      openThread(item)
    }
  }

  func handleMenuAction(index: Int, action: String) {
    guard let item = item(at: index) else { return }
    switch action {
    case "share":
      shareThread(item, index: index)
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
        sourceRect: list.shareAnchor(row: index, in: view) ?? CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
      )
    }
  }

  // MARK: - 动作

  func openThread(_ item: TiebaTypedFeedItem) {
    guard !item.isDeleted else {
      TiebaStatusPill.shared.show(message: "帖子已删除", style: .error)
      return
    }
    let target = item.resolvedThreadTarget()
    guard !target.threadId.isEmpty else { return }
    TiebaSceneHaptics.fire("press")
    TiebaNavigator.shared.navigate(.thread(id: target.threadId, postId: target.replyPostId))
    if openedThreadIds.insert(target.threadId).inserted {
      if canUpdateInputCacheInPlace() {
        inputCache.setTimeType(
          threadId: target.threadId,
          timeType: exploreScene().timeType(read: true)
        )
        inputCache.markAligned(to: itemsRevision)
      } else {
        inputCache.invalidate()
      }
      publishInPlace()
    }
  }

  func shareThread(_ item: TiebaTypedFeedItem, index: Int) {
    guard let text = item.exploreShareText else { return }
    TiebaShareSheet.present(text: text, from: self, sourceRect: list.shareAnchor(row: index, in: view))
  }

  func copyPostContent(_ item: TiebaTypedFeedItem) {
    let text = item.plainTextForCopy
    guard !text.isEmpty else { return }
    TiebaClipboard.setString(text)
    TiebaSceneHaptics.fire("action-success")
    TiebaStatusPill.shared.show(message: "已复制帖子内容", style: .success)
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
    invalidateInputCache()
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
        return item.resolvedThreadTarget().threadId == threadId
      }
      self.invalidateInputCache()
      if self.items.isEmpty {
        self.showState(self.emptyState, animated: true)
      } else {
        self.publishInPlace()
      }
    }
    guard let index = items.firstIndex(where: { $0.resolvedThreadTarget().threadId == threadId }) else {
      remove()
      return
    }
    list.collapseRowThen(atIndex: index, remove: remove)
  }

  // MARK: - 不感兴趣

  func presentDislikeSheet(_ item: TiebaTypedFeedItem) {
    TiebaSceneHaptics.fire("sheet-present")
    let summary = TiebaRowDict.singleLine(item.title.isEmpty ? item.abstractText : item.title)
    let sheet = TiebaDislikeSheetViewController(summary: summary) { [weak self] ids in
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
        guard let self, let index = self.items.firstIndex(where: { $0.resolvedThreadTarget().threadId == threadId }) else {
          return
        }
        self.list.collapseRowThen(atIndex: index) {
          self.items.removeAll { $0.resolvedThreadTarget().threadId == threadId }
          self.invalidateInputCache()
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
