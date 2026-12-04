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
    TiebaSceneHaptics.fire("press")
    present(
      TiebaUserCardViewController.makeSheet(
        forumId: forumContext.forumId,
        forumName: forumContext.forumName,
        uid: uid,
        portrait: forumCard?.portrait.isEmpty == false ? forumCard!.portrait : (detail?.portrait ?? "")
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
    case .reachEnd, .footerTap:
      loadMore()
    case .refreshRequested:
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
      // 页头头像是圆形：源 Cell 直接点名圆角，省掉查看器对整窗视图树的扫描。
      sourceCornerRadius: sourceFrame.map { $0.width / 2 }
    )
  }

  func switchTab(_ value: String) {
    guard value != activeTab else { return }
    TiebaSceneHaptics.fire("toggle")
    activeTab = value
    list.scrollToTop(animated: false)
    syncHeader()
    // 换 tab = 同一个列表换数据：先清空（空态占位行），避免旧 tab 数据残留。
    rows = []
    rowItems = []
    publish(fresh: true)
    Task { @MainActor in await loadList(reset: true) }
  }

  func loadMore() {
    guard hasMore, !isLoading, !isLoadingMore else { return }
    isLoadingMore = true
    list.footerState = .loading
    Task { @MainActor in
      await loadList(reset: false)
      isLoadingMore = false
    }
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
    let row = rows[contentIndex]
    if activeTab == "forums" {
      guard let forum = rowItems[safe: contentIndex] as? TiebaProfileForum else { return }
      openForum(forum.forumName)
      return
    }
    switch region {
    case "chip":
      openForum(TiebaSimpleRowParser.string(row["forumName"]) ?? "")
    case "avatar":
      openUser(TiebaSimpleRowParser.string(row["authorId"]) ?? "")
    case "showMore":
      let key = rowKey(row)
      guard expandedKeys.insert(key).inserted else { return }
      TiebaSceneHaptics.fire("toggle")
      // publish(fresh: false) 复用已存的 rows：必须就地写入 expanded 才会被重新量高。
      rows[contentIndex]["expanded"] = true
      publish(fresh: false)
    case "action":
      switch actionIndex {
      case 1: shareThread(row)
      case 2: toggleLike(contentIndex)
      default: openThread(row)
      }
    case "quote":
      // 转发引用卡 → 原帖；老数据缺 tid 退回整卡进帖。
      if let quoteId = TiebaFeedRowInteraction.quotedThreadId(in: row) {
        TiebaSceneHaptics.fire("press")
        TiebaNavigator.shared.navigate(.thread(id: quoteId))
      } else {
        openThread(row)
      }
    default:
      openThread(row)
    }
  }

  func openThread(_ row: [String: Any]) {
    let id = TiebaSimpleRowParser.string(row["threadId"]) ?? ""
    guard !id.isEmpty else { return }
    TiebaSceneHaptics.fire("press")
    TiebaNavigator.shared.navigate(.thread(id: id))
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

  func shareThread(_ row: [String: Any]) {
    let id = TiebaSimpleRowParser.string(row["threadId"]) ?? ""
    guard !id.isEmpty else { return }
    TiebaSceneHaptics.fire("press")
    let url = "https://tieba.baidu.com/p/\(id)"
    let title = TiebaSimpleRowParser.string(row["title"]) ?? ""
    TiebaShareSheet.present(text: title.isEmpty ? url : "\(title)\n\(url)", from: self)
  }

  /// 点赞：乐观翻转 + 失败回滚（镜像表防连点）。
  func toggleLike(_ index: Int) {
    guard rows.indices.contains(index) else { return }
    let row = rows[index]
    let id = TiebaSimpleRowParser.string(row["threadId"]) ?? ""
    guard !id.isEmpty else { return }
    guard !TiebaBackgroundSnapshot.shared.bduss.isEmpty else {
      TiebaNavigator.shared.navigate(.login)
      return
    }
    let latest = likeMirror[id] ?? (TiebaSimpleRowParser.bool(row["hasAgree"]) ?? false)
    let next = !latest
    likeMirror[id] = next
    TiebaSceneHaptics.fire("like")
    applyLike(index, next)
    let postId = TiebaSimpleRowParser.string(row["firstPostId"]) ?? ""
    Task { @MainActor in
      do {
        try await TiebaThreadActionAPI.setAgree(
          threadId: id,
          postId: postId.isEmpty ? id : postId,
          agree: next
        )
        TiebaSceneHaptics.fire("action-success")
        TiebaStatusPill.shared.show(message: next ? "点赞成功" : "已取消点赞", style: .success)
      } catch {
        if let vmError = error as? TiebaViewModelError, vmError.message.contains("点过赞") {
          TiebaSceneHaptics.fire("action-success")
          return
        }
        TiebaSceneHaptics.fire("action-fail")
        likeMirror[id] = latest
        if let current = rows.firstIndex(where: { (TiebaSimpleRowParser.string($0["threadId"]) ?? "") == id }) {
          applyLike(current, latest)
        }
        TiebaStatusPill.shared.show(message: "点赞失败，请稍后重试", style: .error)
      }
    }
  }

  func applyLike(_ index: Int, _ liked: Bool) {
    guard rows.indices.contains(index) else { return }
    rows[index]["hasAgree"] = liked
    let count = TiebaSimpleRowParser.double(rows[index]["zanNum"]) ?? 0
    rows[index]["zanNum"] = max(0, count + (liked ? 1 : -1))
    publish(fresh: false)
  }

  // MARK: - 动作

  func toggleFollow() {
    guard let detail else { return }
    guard !TiebaBackgroundSnapshot.shared.bduss.isEmpty else {
      TiebaNavigator.shared.navigate(.login)
      return
    }
    let portrait = detail.portrait
    let next = !isFollowing
    isFollowing = next
    syncHeader()
    Task { @MainActor in
      do {
        try await TiebaProfileAPI.follow(portrait: portrait, follow: next)
        TiebaSceneHaptics.fire("action-success")
        TiebaStatusPill.shared.show(message: next ? "已关注" : "已取消关注", style: .success)
      } catch {
        isFollowing = !next
        syncHeader()
        TiebaSceneHaptics.fire("action-fail")
        TiebaStatusPill.shared.show(message: error.localizedDescription, style: .error)
      }
    }
  }

  func toggleBlock() {
    guard let detail else { return }
    guard !TiebaBackgroundSnapshot.shared.bduss.isEmpty else {
      TiebaNavigator.shared.navigate(.login)
      return
    }
    let next = !isBlocked
    Task { @MainActor in
      do {
        try await TiebaProfileAPI.setBlack(uid: uid, black: next)
        if next {
          try? TiebaBlockStore.add(user: TiebaBlockedUser(
            id: String(Int(Date().timeIntervalSince1970 * 1000)),
            uid: uid,
            username: detail.displayName
          ))
        } else {
          try? TiebaBlockStore.removeUser(uid: uid)
        }
        isBlocked = next
        syncHeader()
        TiebaSceneHaptics.fire(next ? "action-success" : "toggle")
        TiebaStatusPill.shared.show(message: next ? "已拉黑该用户" : "已取消拉黑", style: .success)
      } catch {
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
