// TiebaThreadViewController 的第二片（由 TiebaThreadViewController.swift 拆出，逐字搬运；成员跨文件可见性只在确实被引用的那一处放宽）。

import UIKit

extension TiebaThreadViewController {
  var resolvedThreadAuthorId: String {
    if let id = thread?.authorId, !id.isEmpty, id != "0" { return id }
    guard let mainPost, mainPost.floor == 1, mainPost.authorId != "0" else { return "" }
    return mainPost.authorId
  }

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
    let snapshotAvatar = knownSnapshot?.forumName == forumName ? (knownSnapshot?.forumAvatarURL?.absoluteString ?? "") : ""
    let avatar = TiebaForumHeaderMetrics.allowsAvatar ? (liveAvatar.isEmpty ? snapshotAvatar : liveAvatar) : ""
    // 缓存命中即复用（签名 = 吧名|头像|是否显示吧名）：加载更多回复时 apply 会再调
    // syncNativeScreenChrome，若重建 customView，头像会重新异步加载而闪一下。
    let showsForumNameForCache = TiebaPreferenceSnapshot.bool("threadShowForumName", default: true)
    // 主题也进签名：深浅色/强调色切换都要换 navTint / 头像占位底色，不能复用旧 item
    //（此前只记 dark，切到另一个同为浅色/深色的主题时吧名文字仍停在旧色）。
    let theme = TiebaChromeTheme.current
    let signature = "\(forumName)|\(avatar)|\(showsForumNameForCache)|\(theme.dark)|\(theme.tint.description)|\(theme.navTint.description)|\(TiebaTypography.generation)"
    if let cachedForumBarSignature, cachedForumBarSignature == signature,
       let cachedForumBarItems {
      // 缓存命中：复用同一组 item（头像不重载），但阅读上下文随数据/滚动同步：
      // 标题到达后渐显、当前滚动进度即时落位（签名不含标题，不触发重排导航栏）。
      if let item = cachedForumBarItems.compactMap({
        $0.customView as? TiebaThreadForumAvatarItem
      }).first {
        item.setReadingSource(readingSourceLabel)
        item.setThreadTitle(thread?.title ?? "")
        item.setReadingProgress(currentForumReadingProgress())
      }
      return cachedForumBarItems
    }
    func remember(_ items: [UIBarButtonItem]) -> [UIBarButtonItem] {
      cachedForumBarSignature = signature
      cachedForumBarItems = items
      return items
    }
    // 头像 + 吧名（issue #8）：只给头像时用户不知道当前是哪个吧，右侧直接带上
    // 吧名文字（随头像一起作为同一个 bar item 点击进吧）。吧名文字可由
    // 「设置 → 贴子 → 帖子页显示吧名」关闭（需求），关闭时只留头像。
    let item = TiebaThreadForumAvatarItem(frame: CGRect(x: 0, y: 0, width: 30, height: 30))
    item.setForumName(showsForumNameForCache ? forumName : "")
    item.setReadingSource(readingSourceLabel)
    // 初始显示吧名；滚动后标题渐进（单行截断）与吧名缩为次级。标题不参与缓存签名，
    // 避免首包/翻页/主题同步时重载头像造成闪烁。
    item.setThreadTitle(thread?.title ?? "")
    item.setReadingProgress(currentForumReadingProgress())
    let button = item.button
    button.accessibilityLabel = label
    button.accessibilityHint = "打开吧主页"
    button.isAccessibilityElement = true
    button.accessibilityTraits = .button
    let initial = UILabel(frame: button.bounds)
    initial.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    initial.text = String(forumName.prefix(1))
    initial.textAlignment = .center
    initial.font = .systemFont(ofSize: 15, weight: .semibold)
    initial.isAccessibilityElement = false
    button.insertSubview(initial, at: 0)
    if !avatar.isEmpty, let url = TiebaSimpleRowParser.avatarURL(avatar) {
      button.load(url: url, fallback: initial)
    }
    item.onTap = { [weak self] in self?.openForum() }
    return remember([UIBarButtonItem(customView: item)])
  }

  /// 当前吧头像 → 标题上下文条目（缓存复用，不重建）。
  private var cachedForumAvatarItem: TiebaThreadForumAvatarItem? {
    cachedForumBarItems?.compactMap { $0.customView as? TiebaThreadForumAvatarItem }.first
  }

  /// 最后一行标题接近导航栏时再过渡，完整换行的长标题不会提前重复出现。
  private func currentForumReadingProgress() -> CGFloat {
    let scrollView = list.collectionView
    let distance = scrollView.contentOffset.y + scrollView.adjustedContentInset.top
    let span: CGFloat = 36
    let start = max(8, (lastPublishedModels.first?.plan.titleFrame?.maxY ?? 0) - span)
    return min(max((distance - start) / span, 0), 1)
  }

  /// 列表滚动：只更新 1/20 量化进度（alpha + ≤3pt 轻位移，Reduce Motion 直接终态），
  /// 不重建条目、不触发头像加载或整行重排。
  func updateForumReadingContext(scrollView: UIScrollView) {
    guard let item = cachedForumAvatarItem else { return }
    let title = thread?.title ?? ""
    if item.readingTitleForCache != title { item.setThreadTitle(title) }
    item.setReadingProgress(currentForumReadingProgress())
  }

  /// 程序化回顶（切排序/只看楼主/翻页）：didScroll 被掐掉时显式把上下文收回吧名态。
  func updateForumReadingContext(resetToTop: Bool) {
    guard let item = cachedForumAvatarItem else { return }
    item.setThreadTitle(thread?.title ?? "")
    item.setReadingProgress(resetToTop ? 0 : currentForumReadingProgress())
  }

  /// 主题/字号实时刷新：复用缓存 item 时同步文字/图标色与标题态，不重新异步加载头像。
  func refreshForumReadingAppearance() {
    guard let item = cachedForumAvatarItem else { return }
    item.applyThemeColors()
    item.setThreadTitle(thread?.title ?? "")
    item.setReadingProgress(currentForumReadingProgress())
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
