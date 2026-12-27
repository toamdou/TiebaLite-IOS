// TiebaUserProfileViewController 的 动作/导航 分片。
import UIKit

extension TiebaUserProfileViewController {
  // MARK: - 顶栏（单一「更多」菜单）

  func moreBarItems() -> [UIBarButtonItem] {
    // 宿主读取 screenRightBarItems 时不能反向 syncNativeScreenChrome，否则
    // host sync → getter → refresh → host sync 在 detail 未到（item 为 nil）时无限递归。
    refreshMoreMenuIfNeeded(notifyHost: false)
    guard let item = cachedMoreBarItem else { return [] }
    item.tintColor = TiebaChromeTheme.current.navTint
    if isOwn, TiebaUserAPI.isLoggedIn {
      return [item, editProfileItem]
    }
    return [item]
  }

  func moreMenuSignature() -> String {
    [
      detail == nil ? "0" : "1",
      isOwn ? "own" : "other",
      isFollowing ? "following" : "notFollowing",
      isBlocked ? "blocked" : "unblocked",
      forumContext == nil ? "noCard" : "card",
      detail?.uidText ?? "",
    ].joined(separator: "|")
  }

  func refreshMoreMenuIfNeeded(force: Bool = false, notifyHost: Bool = true) {
    let sig = moreMenuSignature()
    // 只按签名判重：detail 未到时缓存 item 合法地是 nil，不能用 `item == nil`
    // 当作变化信号，否则每次同步都会重建并触发宿主回调。
    guard force || sig != cachedMoreMenuSignature else { return }
    cachedMoreMenuSignature = sig
    cachedMoreBarItem = makeMoreBarItem()
    guard notifyHost, isViewLoaded, let host = parent as? TiebaRouteHostViewController else {
      return
    }
    host.syncNativeScreenChrome()
  }

  private func makeMoreBarItem() -> UIBarButtonItem? {
    guard detail != nil else { return nil }
    var children: [UIMenuElement] = []
    children.append(
      UIAction(
        title: "分享主页",
        image: UIImage(systemName: "square.and.arrow.up")
      ) { [weak self] _ in self?.shareProfile() }
    )
    children.append(
      UIAction(
        title: "复制 UID",
        image: UIImage(systemName: "doc.on.doc")
      ) { [weak self] _ in self?.copyUid() }
    )
    children.append(
      UIAction(
        title: "资料详情",
        image: UIImage(systemName: "info.circle")
      ) { [weak self] _ in self?.presentDetails() }
    )
    if !isOwn {
      let blockTitle = isBlocked ? "解除拉黑" : "拉黑"
      children.append(
        UIAction(
          title: blockTitle,
          image: UIImage(systemName: isBlocked ? "person.crop.circle.badge.checkmark" : "nosign"),
          attributes: isBlocked ? [] : .destructive
        ) { [weak self] _ in self?.toggleBlock() }
      )
    }
    if forumContext != nil {
      children.append(
        UIAction(
          title: "吧内名片",
          image: UIImage(systemName: "person.text.rectangle")
        ) { [weak self] _ in self?.openForumCard() }
      )
    }
    let item = UIBarButtonItem(
      image: UIImage(systemName: "ellipsis.circle"),
      menu: UIMenu(children: children)
    )
    item.accessibilityLabel = "更多"
    item.tintColor = TiebaChromeTheme.current.navTint
    return item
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

  /// 轻量资料详情 sheet（真实字段；IP 受 showIpLocation 偏好控制；吧内名片作为入口）。
  func presentDetails() {
    guard let detail else { return }
    let model = TiebaUserProfileDetailsViewController.Model(
      displayName: detail.displayName,
      portrait: detail.portrait,
      intro: detail.intro,
      uidText: detail.uidText,
      ipLocation: detail.ipLocation,
      showIp: TiebaPreferenceSnapshot.bool("showIpLocation", default: true),
      tbAge: detail.tbAge,
      sex: detail.sex,
      bazhuDesc: detail.bazhuDesc,
      godField: detail.godStatus != 0
        ? (detail.godFieldName.isEmpty ? "大神认证" : detail.godFieldName) : "",
      forumCardSummary: forumContext == nil
        ? nil : (forumCard.map { forumCardSubtitle($0) } ?? "查看在本吧的等级与头衔")
    )
    let controller = TiebaUserProfileDetailsViewController(model: model)
    controller.onCopyUid = { [weak self] in self?.copyUid() }
    controller.onOpenForumCard = { [weak self] in
      guard let self else { return }
      self.presentedViewController?.dismiss(animated: true) { [weak self] in
        self?.openForumCard()
      }
    }
    if let sheet = controller.sheetPresentationController {
      sheet.detents = [.medium(), .large()]
      sheet.prefersGrabberVisible = true
    }
    present(controller, animated: true)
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
    case .details:
      presentDetails()
    case .social(let mode):
      presentSocial(mode: mode)
    case .tab(let value):
      switchTab(value)
    }
  }

  func openAvatarPreview(_ payload: [String: Any]) {
    guard TiebaProfileCardView.allowsPortrait, let detail, !detail.portrait.isEmpty,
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
    stickyChrome.setVisible(false, animated: false)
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
    loadSeq += 1
    reloadSeq += 1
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
    guard rows.indices.contains(index) else { return }
    if activeTab == "forums" {
      guard case .forum(let forum) = rowItems[index] else { return }
      openForum(forum.forumName)
      return
    }
    guard case .feed(var input) = rows[index] else { return }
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
      rows[index] = .feed(input)
      publish(fresh: false)
    case "action":
      switch actionIndex {
      case 1: shareThread(item)
      case 2: toggleLike(index)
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
    guard rows.indices.contains(index),
      case .feed(let input) = rows[index]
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
    let target = item.resolvedThreadTarget()
    guard !target.threadId.isEmpty else { return }
    TiebaSceneHaptics.fire("press")
    TiebaNavigator.shared.navigate(.thread(id: target.threadId, postId: target.replyPostId))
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
    let target = item.resolvedThreadTarget()
    let threadId = target.threadId.isEmpty ? id : target.threadId
    // 回复 tab 的 post_id 是回复楼层 id，不是首楼；只有贴子 tab 的 postID 可当首楼兜底。
    let knownFirstPostId = activeTab == "threads" ? item.firstPostId : ""
    let previous = likeTasks[id]
    likeTasks[id] = Task { @MainActor [weak self] in
      if let previous { await previous.value }
      guard let self, self.likeGeneration[id] == generation else { return }
      defer {
        if self.likeGeneration[id] == generation { self.likeTasks[id] = nil }
      }
      guard let likePostId = await TiebaThreadActionAPI.resolveThreadFirstPostId(
        threadId: threadId,
        known: knownFirstPostId
      ) else {
        guard !Task.isCancelled, self.likeGeneration[id] == generation else { return }
        TiebaSceneHaptics.fire("action-fail")
        self.likeMirror[id] = latest
        if let current = self.rows.firstIndex(where: {
          if case .feed(let r) = $0 { return r.item.threadId == id }
          return false
        }) {
          self.applyLike(current, latest)
        }
        TiebaStatusPill.shared.show(
          message: "点赞失败，请稍后重试",
          style: .error
        )
        return
      }
      guard !Task.isCancelled, self.likeGeneration[id] == generation else { return }
      do {
        try await TiebaThreadActionAPI.setAgree(
          threadId: threadId,
          postId: likePostId,
          agree: next
        )
        guard !Task.isCancelled, self.likeGeneration[id] == generation else { return }
        TiebaSceneHaptics.fire("action-success")
        TiebaStatusPill.shared.show(message: next ? "点赞成功" : "已取消点赞", style: .success)
      } catch {
        guard !Task.isCancelled, self.likeGeneration[id] == generation else { return }
        if let vmError = error as? TiebaViewModelError, vmError.message.contains("点过赞") {
          TiebaSceneHaptics.fire("action-success")
          return
        }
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

  func toggleFollow(confirmed: Bool = false) {
    guard let detail, !isOwn, !detail.portrait.isEmpty else { return }
    guard !TiebaBackgroundSnapshot.shared.bduss.isEmpty else {
      TiebaNavigator.shared.navigate(.login)
      return
    }
    guard followTask == nil else { return }
    if isFollowing && !confirmed {
      let viewer = TiebaBackgroundSnapshot.shared.uid
      TiebaDestructiveConfirm.present(
        title: "取消关注", message: "确定取消关注这位用户吗？",
        confirmTitle: "取消关注", from: self
      ) { [weak self] in
        guard let self, self.isFollowing, self.detail?.uid == detail.uid,
          viewer == TiebaBackgroundSnapshot.shared.uid else { return }
        self.toggleFollow(confirmed: true)
      }
      return
    }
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
    guard detail != nil || isBlocked else { return }
    guard blockTask == nil else { return }
    guard !TiebaBackgroundSnapshot.shared.bduss.isEmpty else {
      TiebaNavigator.shared.navigate(.login)
      return
    }
    let next = !isBlocked
    let displayName = detail?.displayName ?? uid
    let targetUid = uid
    blockTask = Task { @MainActor [weak self] in
      defer { self?.blockTask = nil }
      do {
        try await TiebaProfileAPI.setBlack(uid: targetUid, black: next)
        guard !Task.isCancelled else { return }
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
        self.reload()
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
