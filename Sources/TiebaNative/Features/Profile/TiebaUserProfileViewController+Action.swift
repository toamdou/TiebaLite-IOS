// TiebaUserProfileViewController 的 动作/导航 分片（由 TiebaUserProfileViewController.swift 逐字拆出，行为与原实现完全一致）。
// 拆分纪律：只搬方法/嵌套类型；跨文件访问的 private 成员已放宽为 internal。
import UIKit

extension TiebaUserProfileViewController {
  // MARK: - 顶栏

  func shareBarItem() -> [UIBarButtonItem]? {
    let item = UIBarButtonItem(
      image: UIImage(systemName: "square.and.arrow.up"),
      style: .plain,
      target: nil,
      action: nil
    )
    item.accessibilityLabel = "分享主页"
    item.tintColor = TiebaChromeTheme.current.navTint
    item.primaryAction = UIAction { [weak self] _ in self?.shareProfile() }
    return [item]
  }

  func forumCardBarItem() -> [UIBarButtonItem] {
    guard forumCard != nil else { return [] }
    let item = UIBarButtonItem(
      image: UIImage(systemName: "person.text.rectangle"),
      style: .plain,
      target: nil,
      action: nil
    )
    item.accessibilityLabel = "吧内名片"
    item.tintColor = TiebaChromeTheme.current.navTint
    item.primaryAction = UIAction { [weak self] _ in self?.openForumCard() }
    return [item]
  }

  func openForumCard() {
    guard let forumContext else { return }
    let portrait: String
    if let card = forumCard, !card.portrait.isEmpty {
      portrait = card.portrait
    } else {
      portrait = detail?.portrait ?? ""
    }
    TiebaSceneHaptics.fire("press")
    present(
      TiebaUserCardViewController.makeSheet(
        forumId: forumContext.forumId,
        forumName: forumContext.forumName,
        uid: uid,
        portrait: portrait
      ),
      animated: true
    )
  }

  func shareProfile() {
    guard let detail else { return }
    let id = detail.portrait.isEmpty ? uid : detail.portrait
    // [采用] 单个参数值编码集，见 TiebaURLQueryValue。
    let link = "https://tieba.baidu.com/home/main?id=\(id.addingPercentEncoding(withAllowedCharacters: .tiebaURLQueryValueAllowed) ?? id)"
    TiebaClipboard.setString(link)
    TiebaSceneHaptics.fire("action-success")
    TiebaStatusPill.shared.show(message: "已复制用户主页链接", style: .success)
  }

  // MARK: - 事件

  func handleEvent(_ event: TiebaKindListEvent) {
    switch event {
    case .headerAction(let action, let payload):
      handleHeaderAction(action: action, payload: payload)
    case .rowTap(let index, let region, let actionIndex):
      handleRowTap(index: index, region: region, actionIndex: actionIndex)
    case .mediaAction(let index, _, let action, let url, let originURL):
      handleMediaAction(index: index, action: action, url: url, originURL: originURL)
    case .reachEnd, .footerTap:
      loadMore()
    case .refreshRequested:
      TiebaSceneHaptics.fire("press")
      isUserRefresh = true
      reload()
    default:
      break
    }
  }

  /// 页头动作（本页页头 = TiebaUserProfileHeaderAction；payload 只带 avatar 的测量矩形）。
  func handleHeaderAction(action: TiebaKindListHeaderAction, payload: [String: Any]) {
    guard case .userProfile(let headerAction) = action else { return }
    switch headerAction {
    case .avatar:
      openAvatarPreview(payload)
    case .follow:
      toggleFollow()
    case .block:
      toggleBlock()
    case .copyUid:
      copyUid()
    case .social(let mode):
      presentSocial(mode: mode)
    case .tab(let value):
      switchTab(value)
    }
  }

  func openAvatarPreview(_ payload: [String: Any]) {
    guard let detail, !detail.portrait.isEmpty,
      let url = TiebaSimpleRowParser.avatarURL(detail.portrait)
    else { return }
    TiebaSceneHaptics.fire("press")
    // payload 只带页头测量的头像矩形（协议约定的唯一字典通路）→ 转场取测量值。
    let sourceFrame = TiebaPhotoTransition.measuredFrame(in: payload)
    TiebaPhotoBrowser.present(
      items: [
        TiebaPhotoItem(
          url: url,
          thumbUrl: url,
          isLong: false,
          width: 0,
          height: 0
        )
      ],
      initialIndex: 0,
      transition: TiebaPhotoTransition(
        frame: sourceFrame,
        contextTitle: nil
      ),
      // 页头头像：已加载位图 + 圆形圆角都由源视图提供，免掉查看器对整窗视图树的扫描。
      sourceImage: payload["sourceImage"] as? UIImage,
      sourceCornerRadius: sourceFrame.map { $0.width / 2 }
    )
  }

  func switchTab(_ value: String) {
    guard value != activeTab else { return }
    TiebaSceneHaptics.fire("segment")
    activeTab = value
    isLoadingMore = false
    loadMoreAwaitingLand = false
    if list.footerState == .loading { list.footerState = hasMore ? .more : .none }
    list.scrollToTop(animated: false)
    syncHeader()
    // 换 tab 不立即清空：旧 tab 内容保留并压暗（或无内容时显示加载占位行），
    // 只有新 tab 成功返回空结果才显示空态；失败则显示错误占位行，不再假空态。
    listLoading = true
    listLoadFailed = false
    if rowsTab != value { listLoaded = false }
    if rows.isEmpty {
      publish(fresh: true)
    } else {
      list.alpha = 0.5
    }
    listLoadTask?.cancel()
    listLoadTask = Task { @MainActor [weak self] in
      guard let self else { return }
      await self.loadList(reset: true)
    }
  }

  func loadMore() {
    guard hasMore, !isLoading, !isLoadingMore, !listLoading else { return }
    isLoadingMore = true
    list.footerState = .loading
    listLoadTask?.cancel()
    listLoadTask = Task { @MainActor [weak self] in
      guard let self else { return }
      await self.loadList(reset: false)
    }
  }

  /// 出栈/关闭：取消在途首屏、翻页、点赞与头像重推，避免离屏后仍写 UI/持有页面。
  func cancelInFlightWork() {
    reloadTask?.cancel()
    reloadTask = nil
    listLoadTask?.cancel()
    listLoadTask = nil
    followTask?.cancel()
    followTask = nil
    blockTask?.cancel()
    blockTask = nil
    forumCardTask?.cancel()
    forumCardTask = nil
    for task in likeTasks.values { task.cancel() }
    likeTasks.removeAll()
    avatarRepublishWork?.cancel()
    avatarRepublishWork = nil
    driver.cancelPendingPublish()
    pendingReload = false
    isLoading = false
    isLoadingMore = false
    loadMoreAwaitingLand = false
    listLoading = false
    isUserRefresh = false
    list.alpha = 1
    list.endRefreshing()
  }

  func handleRowTap(index: Int, region: String, actionIndex: Int?) {
    if forumCardRow != nil {
      guard index != 0 else {
        openForumCard()
        return
      }
    }
    let contentIndex = index - (forumCardRow == nil ? 0 : 1)
    guard rows.indices.contains(contentIndex) else { return }
    if activeTab == "forums" {
      guard case .forum(let forum) = rowItems[safe: contentIndex] else { return }
      openForum(forum.forumName)
      return
    }
    guard case .feed(var input) = rows[contentIndex] else { return }
    let item = input.item
    switch region {
    case "chip":
      openForum(item.forumName)
    case "avatar":
      openUser(item.authorId)
    case "showMore":
      let expanded = expandedKeys.toggle(rowKey(item))
      TiebaSceneHaptics.fire("toggle")
      input.expanded = expanded
      rows[contentIndex] = .feed(input)
      publish(fresh: false)
    case "action":
      switch actionIndex {
      case 1: shareThread(item)
      case 2: toggleLike(contentIndex)
      default: openThread(item)
      }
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

  /// 行内图片长按菜单（保存照片 / 分享照片）：与动态流/搜索同口径（originURL 优先）。
  func handleMediaAction(index: Int, action: String, url: String?, originURL: String?) {
    let contentIndex = index - (forumCardRow == nil ? 0 : 1)
    guard rows.indices.contains(contentIndex),
      case .feed(let input) = rows[contentIndex]
    else { return }
    let source = (originURL.flatMap { $0.isEmpty ? nil : $0 }) ?? url ?? ""
    guard !source.isEmpty else { return }
    let forumName = input.item.forumName
    if action == "save-image" {
      TiebaFeedImageActions.save(url: source, forumName: forumName, presenter: self)
    } else {
      TiebaFeedImageActions.share(
        url: source,
        forumName: forumName,
        presenter: self,
        sourceRect: CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
      )
    }
  }

  func openThread(_ item: TiebaTypedFeedItem) {
    guard !item.threadId.isEmpty else { return }
    TiebaSceneHaptics.fire("press")
    TiebaNavigator.shared.navigate(.thread(id: item.threadId))
  }

  func openForum(_ name: String) {
    guard !name.isEmpty else { return }
    TiebaSceneHaptics.fire("press")
    TiebaNavigator.shared.navigate(.forum(name: name))
  }

  func openUser(_ uid: String) {
    guard !uid.isEmpty, uid != self.uid else { return }
    TiebaSceneHaptics.fire("press")
    TiebaNavigator.shared.navigate(.user(uid: uid))
  }

  func shareThread(_ item: TiebaTypedFeedItem) {
    guard !item.threadId.isEmpty else { return }
    TiebaSceneHaptics.fire("press")
    let url = "https://tieba.baidu.com/p/\(item.threadId)"
    TiebaShareSheet.present(text: item.title.isEmpty ? url : "\(item.title)\n\(url)", from: self)
  }

  func toggleLike(_ index: Int) {
    guard rows.indices.contains(index), case .feed(let input) = rows[index] else { return }
    let item = input.item
    let id = item.threadId
    guard !id.isEmpty else { return }
    guard !TiebaBackgroundSnapshot.shared.bduss.isEmpty else {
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
    let postId = item.firstPostId
    let previous = likeTasks[id]
    likeTasks[id] = Task { @MainActor [weak self] in
      if let previous { await previous.value }
      guard let self, self.likeGeneration[id] == generation else { return }
      defer {
        if self.likeGeneration[id] == generation { self.likeTasks[id] = nil }
      }
      do {
        try await TiebaThreadActionAPI.setAgree(
          threadId: id,
          postId: postId.isEmpty ? id : postId,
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
        if let current = self.rows.firstIndex(where: {
          if case .feed(let r) = $0 { return r.item.threadId == id }
          return false
        }) {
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
    guard rows.indices.contains(index), case .feed(var input) = rows[index] else { return }
    input.item.hasAgree = liked
    input.item.zanNum = max(0, input.item.zanNum + (liked ? 1 : -1))
    rows[index] = .feed(input)
    publish(fresh: false)
  }

  // MARK: - 动作

  func toggleFollow() {
    guard let detail else { return }
    guard !TiebaBackgroundSnapshot.shared.bduss.isEmpty else {
      TiebaNavigator.shared.navigate(.login)
      return
    }
    guard followTask == nil else { return }
    let portrait = detail.portrait
    let next = !isFollowing
    isFollowing = next
    syncHeader()
    followTask = Task { @MainActor [weak self] in
      defer { self?.followTask = nil }
      do {
        try await TiebaProfileAPI.follow(portrait: portrait, follow: next)
        guard !Task.isCancelled else { return }
        TiebaSceneHaptics.fire("action-success")
        TiebaStatusPill.shared.show(message: next ? "已关注" : "已取消关注", style: .success)
      } catch {
        guard let self, !Task.isCancelled else { return }
        if self.isFollowing == next {
          self.isFollowing = !next
          self.syncHeader()
        }
        TiebaSceneHaptics.fire("action-fail")
        TiebaStatusPill.shared.show(
          message: TiebaErrorCopy.message(for: error),
          style: .error
        )
      }
    }
  }

  func toggleBlock() {
    guard let detail else { return }
    guard blockTask == nil else { return }
    guard !TiebaBackgroundSnapshot.shared.bduss.isEmpty else {
      TiebaNavigator.shared.navigate(.login)
      return
    }
    let next = !isBlocked
    let displayName = detail.displayName
    let targetUid = uid
    blockTask = Task { @MainActor [weak self] in
      defer { self?.blockTask = nil }
      do {
        try await TiebaProfileAPI.setBlack(uid: targetUid, black: next)
        if next {
          try? TiebaBlockStore.add(user: TiebaBlockedUser(
            id: String(Int(Date().timeIntervalSince1970 * 1000)),
            uid: targetUid,
            username: displayName
          ))
        } else {
          try? TiebaBlockStore.removeUser(uid: targetUid)
        }
        guard let self, !Task.isCancelled else { return }
        self.isBlocked = next
        self.syncHeader()
        TiebaSceneHaptics.fire(next ? "action-success" : "toggle")
        TiebaStatusPill.shared.show(message: next ? "已拉黑该用户" : "已取消拉黑", style: .success)
      } catch {
        guard !Task.isCancelled else { return }
        TiebaSceneHaptics.fire("action-fail")
        TiebaStatusPill.shared.show(message: next ? "拉黑失败" : "取消拉黑失败", style: .error)
      }
    }
  }

  func copyUid() {
    guard let detail else { return }
    TiebaClipboard.setString(detail.uidText)
    TiebaSceneHaptics.fire("action-success")
    TiebaStatusPill.shared.show(message: "已复制贴吧UID：\(detail.uidText)", style: .success)
  }

  func presentSocial(mode: String) {
    guard !uid.isEmpty else { return }
    TiebaSceneHaptics.fire("press")
    let controller = TiebaUserSocialViewController(uid: uid, fans: mode != "follows")
    let nav = UINavigationController(rootViewController: controller)
    if let sheet = nav.sheetPresentationController {
      sheet.detents = [.large()]
      sheet.prefersGrabberVisible = true
    }
    present(nav, animated: true)
  }

}

private extension Array {
  subscript(safe index: Int) -> Element? {
    indices.contains(index) ? self[index] : nil
  }
}
