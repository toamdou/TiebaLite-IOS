// TiebaThreadViewController 的第二片（由 TiebaThreadViewController.swift 拆出，逐字搬运；成员跨文件可见性只在确实被引用的那一处放宽）。

import UIKit

extension TiebaThreadViewController {
  /// 当前吧名：首包 forumName 为空串时回落快照，避免把快照里的吧名盖掉。
  private var resolvedForumName: String {
    let live = thread?.forumName ?? ""
    return live.isEmpty ? (knownSnapshot?.forumName ?? "") : live
  }

  func forumBarItems() -> [UIBarButtonItem]? {
    // 数据没落地时用快照（点卡片进帖必写）；深链无快照时仍等首包。
    let forumName = resolvedForumName
    guard !forumName.isEmpty else { return nil }
    let label = "进入\(forumName.tiebaForumDisplayName)"
    let liveAvatar = thread?.forumAvatar ?? ""
    let snapshotAvatar = knownSnapshot?.forumAvatarURL?.absoluteString ?? ""
    let avatar = liveAvatar.isEmpty ? snapshotAvatar : liveAvatar
    // 缓存命中即复用（签名 = 吧名|头像|是否显示吧名）：加载更多回复时 apply 会再调
    // syncNativeScreenChrome，若重建 customView，头像会重新异步加载而闪一下。
    let showsForumNameForCache = TiebaPreferenceSnapshot.bool("threadShowForumName", default: true)
    // 主题也进签名：深浅色/强调色切换都要换 navTint / 头像占位底色，不能复用旧 item
    //（此前只记 dark，切到另一个同为浅色/深色的主题时吧名文字仍停在旧色）。
    let theme = TiebaChromeTheme.current
    let signature = "\(forumName)|\(avatar)|\(showsForumNameForCache)|\(theme.dark)|\(theme.tint.description)|\(theme.navTint.description)|\(TiebaTypography.generation)"
    if let cachedForumBarSignature, cachedForumBarSignature == signature,
       let cachedForumBarItems {
      return cachedForumBarItems
    }
    func remember(_ items: [UIBarButtonItem]) -> [UIBarButtonItem] {
      cachedForumBarSignature = signature
      cachedForumBarItems = items
      return items
    }
    guard let url = TiebaSimpleRowParser.avatarURL(avatar) else {
      // 缺吧头像：退化成通用头像符号（与原 headerRight 的 symbolItem 分支同语义）。
      let item = UIBarButtonItem(
        image: UIImage(systemName: "person.crop.circle"),
        style: .plain,
        target: nil,
        action: nil
      )
      item.accessibilityLabel = label
      item.accessibilityHint = "打开吧主页"
      item.primaryAction = UIAction { [weak self] _ in self?.openForum() }
      item.tintColor = TiebaChromeTheme.current.navTint
      return remember([item])
    }
    // 头像 + 吧名（issue #8）：只给头像时用户不知道当前是哪个吧，右侧直接带上
    // 吧名文字（随头像一起作为同一个 bar item 点击进吧）。吧名文字可由
    // 「设置 → 贴子 → 帖子页显示吧名」关闭（需求），关闭时只留头像。
    let item = TiebaThreadForumAvatarItem(frame: CGRect(x: 0, y: 0, width: 30, height: 30))
    item.setForumName(showsForumNameForCache ? forumName : "")
    let button = item.button
    button.accessibilityLabel = label
    button.accessibilityHint = "打开吧主页"
    button.load(url: url)
    button.onTap = { [weak self] in self?.openForum() }
    return remember([UIBarButtonItem(customView: item)])
  }

  private func openForum() {
    let name = resolvedForumName
    guard !name.isEmpty else { return }
    TiebaSceneHaptics.fire("press")
    TiebaNavigator.shared.navigate(.forum(name: name, forumId: thread?.forumId ?? ""))
  }

  // MARK: - 浏览记录 / 收藏图片快照（原生 KV / SQLite，与旧实现同一份存储）

  func recordVisitIfNeeded() {
    guard !recordedVisit, let thread, !thread.id.isEmpty else { return }
    guard !TiebaPreferenceSnapshot.bool("incognitoMode", default: false) else { return }
    recordedVisit = true
    let threadId = thread.id
    let forumId = thread.forumId
    let forumName = thread.forumName
    let title = thread.title
    let authorName = thread.authorName
    let authorPortrait = thread.authorPortrait
    Task.detached(priority: .utility) {
      // 单事务完成「去重删除 → 插入 → 截断」，不再在主线程/协作线程上连做三次同步 run。
      _ = try? await TiebaVisitHistoryStore.recordVisit(
        type: "thread",
        threadId: threadId,
        forumId: forumId,
        forumName: forumName,
        title: title,
        authorName: authorName,
        authorPortrait: authorPortrait
      )
    }
  }

  func saveFavoriteImages(threadId: String) {
    let images = (mainPost?.images ?? [])
      .map { $0.src.isEmpty ? $0.originSrc : $0.src }
      .filter { !$0.isEmpty }
      .prefix(6)
    guard !images.isEmpty else { return }
    TiebaVisitHistoryStore.saveFavoriteImages(tid: threadId, images: Array(images))
  }

  func removeFavoriteImages(threadId: String) {
    TiebaVisitHistoryStore.removeFavoriteImages(tid: threadId)
  }
}
