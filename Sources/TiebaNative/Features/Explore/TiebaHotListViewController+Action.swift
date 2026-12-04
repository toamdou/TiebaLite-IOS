// TiebaHotListViewController 的 动作/交互 分片（由 TiebaHotListViewController.swift 逐字拆出，行为与原实现完全一致）。
// 拆分纪律：只搬方法/嵌套类型；跨文件访问的 private 成员已放宽为 internal。
import UIKit

extension TiebaHotListViewController {

  // MARK: - 外部驱动（tab 根屏）

  /// 底栏重复点击（用户口径）：不在顶部 → 只回顶，不刷新；已在顶部 → 顶部
  /// 展示刷新动画并重拉。
  func tabReselected() {
    TiebaSceneHaptics.fire("press")
    let top = -collectionView.adjustedContentInset.top
    guard collectionView.contentOffset.y <= top + 0.5 else {
      collectionView.setContentOffset(
        CGPoint(x: 0, y: top),
        animated: UIAccessibility.isReduceMotionEnabled == false
      )
      return
    }
    guard refreshControl.isRefreshing == false else { return }
    needsTopAnchorAfterRefresh = true
    refreshControl.beginRefreshing()
    // 与 KindList 同款：refreshControl 未布局时 bounds.height 可能为 0，偏移量取 0 就
    // 等于「只 beginRefreshing 不滚」，用户看不到刷新动画（同仓 KindList 已用 44 兜底）。
    collectionView.setContentOffset(
      CGPoint(x: 0, y: top - max(refreshControl.bounds.height, 44)),
      animated: UIAccessibility.isReduceMotionEnabled == false
    )
    reload()
  }

  // MARK: - 数据

  @objc func handleRefreshControl() {
    TiebaSceneHaptics.fire("press")
    needsTopAnchorAfterRefresh = true
    reload()
  }

  func selectTab(_ code: String) {
    guard code != activeTab else { return }
    TiebaSceneHaptics.fire("press")
    activeTab = code
    reload()
  }

  func openTopic(_ topic: TiebaFeedAPI.Hot.Topic) {
    TiebaSceneHaptics.fire("press")
    TiebaNavigator.shared.navigate(.topic(id: topic.id, name: topic.name))
  }

  func openThread(_ index: Int) {
    guard threads.indices.contains(index) else { return }
    let id = TiebaSimpleRowParser.string(threads[index].row["id"]) ?? ""
    guard !id.isEmpty else { return }
    TiebaSceneHaptics.fire("press")
    TiebaNavigator.shared.navigate(.thread(id: id))
  }

  func openForum(_ index: Int) {
    guard threads.indices.contains(index) else { return }
    let name = TiebaFeedRowFallback.resolve(threads[index].row).name
    guard !name.isEmpty else { return }
    TiebaSceneHaptics.fire("press")
    TiebaNavigator.shared.navigate(.forum(name: name))
  }

  func openAuthor(_ index: Int) {
    guard threads.indices.contains(index) else { return }
    let uid = TiebaSimpleRowParser.string(threads[index].row["authorId"]) ?? ""
    guard !uid.isEmpty else { return }
    TiebaSceneHaptics.fire("press")
    TiebaNavigator.shared.navigate(.user(uid: uid))
  }

  // MARK: - 长按卡片菜单的四个动作（分享 / 复制内容 / 不感兴趣 / 屏蔽作者）

  /// 帖子 id → 当前下标。菜单动作一律按 id 现查（期间可能已删行/换 tab）。
  func hotIndex(ofThread id: String) -> Int? {
    guard !id.isEmpty else { return nil }
    return threads.firstIndex { TiebaSimpleRowParser.string($0.row["id"]) == id }
  }

  func openAuthor(ofThread id: String) {
    guard let index = hotIndex(ofThread: id) else { return }
    openAuthor(index)
  }

  func openForum(ofThread id: String) {
    guard let index = hotIndex(ofThread: id) else { return }
    openForum(index)
  }

  /// 分享帖子：标题 + 帖子链接（与动态流/吧页同一条文案与同一分享面板）。
  func shareThread(_ id: String) {
    guard let index = hotIndex(ofThread: id) else { return }
    TiebaSceneHaptics.fire("press")
    let url = "https://tieba.baidu.com/p/\(id)"
    let title = TiebaSimpleRowParser.string(threads[index].row["title"]) ?? ""
    TiebaShareSheet.present(text: title.isEmpty ? url : "\(title)\n\(url)", from: self)
  }

  /// 复制帖子内容：标题 + 正文纯文本（不含图片）。取段与拼接复用
  /// TiebaFeedRowInteraction.postPlainText（动态流/吧页同一实现）。
  func copyPostContent(_ id: String) {
    guard let index = hotIndex(ofThread: id) else { return }
    let text = TiebaFeedRowInteraction.postPlainText(threads[index].row)
    guard !text.isEmpty else { return }
    TiebaClipboard.setString(text)
    TiebaSceneHaptics.fire("action-success")
    TiebaStatusPill.shared.show(message: "已复制帖子内容", style: .success)
  }

  /// 不感兴趣：原因面板（与动态流/吧页同一个面板类）→ 上报 → 移除本行。
  func presentDislikeSheet(_ id: String) {
    guard hotIndex(ofThread: id) != nil else { return }
    TiebaSceneHaptics.fire("sheet-present")
    let sheet = TiebaDislikeSheetViewController { [weak self] ids in
      self?.submitDislike(id, ids: ids)
    }
    present(sheet, animated: true)
  }

  func submitDislike(_ id: String, ids: String) {
    guard let index = hotIndex(ofThread: id) else { return }
    let forumId = TiebaSimpleRowParser.string(threads[index].row["forumId"]) ?? ""
    Task { @MainActor in
      do {
        try await TiebaFeedAPI.submitDislike(threadId: id, dislikeIds: ids, forumId: forumId)
        TiebaSceneHaptics.fire("action-success")
        TiebaStatusPill.shared.show(message: "已减少此类内容推荐", style: .success)
        threads.removeAll { TiebaSimpleRowParser.string($0.row["id"]) == id }
        applyThreadRemoval()
      } catch {
        TiebaSceneHaptics.fire("action-fail")
        TiebaStatusPill.shared.show(message: "提交失败，请稍后重试", style: .error)
      }
    }
  }

  /// 屏蔽作者：写本地屏蔽表（逐 uid 键，同吧页）→ 其所有行立即从本页移除。
  func blockAuthor(ofThread id: String) {
    guard let index = hotIndex(ofThread: id) else { return }
    let row = threads[index].row
    let uid = TiebaSimpleRowParser.string(row["authorId"]) ?? ""
    guard !uid.isEmpty else { return }
    let name = TiebaSimpleRowParser.nonEmpty(row["authorNameShow"])
      ?? TiebaSimpleRowParser.string(row["authorName"]) ?? ""
    do {
      try TiebaBlockStore.add(
        user: TiebaBlockedUser(id: uid, uid: uid, username: name.isEmpty ? nil : name)
      )
    } catch {
      TiebaSceneHaptics.fire("action-fail")
      return
    }
    TiebaSceneHaptics.fire("action-success")
    threads.removeAll { TiebaSimpleRowParser.string($0.row["authorId"]) == uid }
    applyThreadRemoval()
  }
}

// MARK: - 列表数据源

extension TiebaHotListViewController: UICollectionViewDataSource, UICollectionViewDelegate {
  /// 只更新两个标量并把值交给父页；不扫可见 cell、不碰布局。
  func scrollViewDidScroll(_ scrollView: UIScrollView) {
    chromeScrollOffsetY = scrollView.contentOffset.y
    onChromeScrollChange?(scrollView.contentOffset.y)
  }

  /// 落点已贴顶时做 30pt 内的轻吸附；不改变分页/刷新事件。
  func scrollViewWillEndDragging(
    _ scrollView: UIScrollView,
    withVelocity velocity: CGPoint,
    targetContentOffset: UnsafeMutablePointer<CGPoint>
  ) {
    let top = -scrollView.adjustedContentInset.top
    if targetContentOffset.pointee.y > top, targetContentOffset.pointee.y - top < 30 {
      targetContentOffset.pointee.y = top
    }
  }

  /// 滚动停稳（减速结束 / 拖动结束且不再减速 / 程序滚动结束）→ 可见行进帖预热。
  func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
    scheduleWarmupForVisibleRows()
  }

  func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
    guard decelerate == false else { return }
    scheduleWarmupForVisibleRows()
  }

  func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
    scheduleWarmupForVisibleRows()
  }

  /// 首屏 fluid 入场（照帖子页/首页）：首屏这批可见行按 index 做 stagger；
  /// 异步关闸，之后滚动进屏不再重播。
  func collectionView(
    _ collectionView: UICollectionView,
    willDisplay cell: UICollectionViewCell,
    forItemAt indexPath: IndexPath
  ) {
    guard entrancePending, indexPath.item < 8 else { return }
    TiebaEntrance.play(on: cell, index: indexPath.item)
  }

  func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
    threads.count
  }

  func collectionView(
    _ collectionView: UICollectionView,
    cellForItemAt indexPath: IndexPath
  ) -> UICollectionViewCell {
    let cell = collectionView.dequeueReusableCell(
      withReuseIdentifier: TiebaHotListCell.reuseIdentifier,
      for: indexPath
    )
    (cell as? TiebaHotListCell)?.configure(rank: indexPath.item + 1, thread: threads[indexPath.item])
    return cell
  }

  func collectionView(
    _ collectionView: UICollectionView,
    viewForSupplementaryElementOfKind kind: String,
    at indexPath: IndexPath
  ) -> UICollectionReusableView {
    if kind == UICollectionView.elementKindSectionHeader {
      let header = collectionView.dequeueReusableSupplementaryView(
        ofKind: kind,
        withReuseIdentifier: TiebaHotHeaderView.reuseIdentifier,
        for: indexPath
      )
      (header as? TiebaHotHeaderView)?.configure(
        topics: topics,
        tabs: tabs,
        activeTab: activeTab,
        tint: TiebaExploreSurface.brandFill,
        isReloading: isReloading,
        onTopic: { [weak self] topic in self?.openTopic(topic) },
        onTab: { [weak self] code in self?.selectTab(code) }
      )
      return header
    }
    let footer = collectionView.dequeueReusableSupplementaryView(
      ofKind: kind,
      withReuseIdentifier: TiebaHotFooterView.reuseIdentifier,
      for: indexPath
    )
    // 页脚三态（与 KindList 同口径）：无内容整块收起；刷新失败留一颗可点的重试药丸。
    let footerState: TiebaKindFooterState = threads.isEmpty ? .hidden : self.footerState
    (footer as? TiebaHotFooterView)?.configure(state: footerState) { [weak self] in
      self?.reload()
    }
    return footer
  }

  func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
    collectionView.deselectItem(at: indexPath, animated: false)
    openThread(indexPath.item)
  }

  /// 热榜长按菜单：本页**已有**这套菜单（查看作者 / 进入吧），帖子长按需求落地时
  /// 按「有就扩展、不挂第二套」原则在它后面追加四项（分享帖子 / 复制帖子内容 /
  /// 不感兴趣 / 屏蔽作者）—— 全页仍然只有一个 UIContextMenuInteraction 入口。
  func collectionView(
    _ collectionView: UICollectionView,
    contextMenuConfigurationForItemAt indexPath: IndexPath,
    point: CGPoint
  ) -> UIContextMenuConfiguration? {
    guard threads.indices.contains(indexPath.item) else { return nil }
    // 长按那一刻的帖子 id（不是下标）：菜单是异步的，动作触发时列表可能已经删行/
    // 换 tab，下标会指到别人 —— 下面所有动作一律按 id 现查（hotIndex(ofThread:)）。
    let threadId = TiebaSimpleRowParser.string(threads[indexPath.item].row["id"]) ?? ""
    return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
      guard let self, self.hotIndex(ofThread: threadId) != nil else { return nil }
      let author = UIAction(title: "查看作者", image: UIImage(systemName: "person.crop.circle")) { _ in
        self.openAuthor(ofThread: threadId)
      }
      let forum = UIAction(title: "进入吧", image: UIImage(systemName: "text.bubble")) { _ in
        self.openForum(ofThread: threadId)
      }
      let share = UIAction(title: "分享帖子", image: UIImage(systemName: "square.and.arrow.up")) { _ in
        self.shareThread(threadId)
      }
      let copy = UIAction(title: "复制帖子内容", image: UIImage(systemName: "doc.on.doc")) { _ in
        self.copyPostContent(threadId)
      }
      let dislike = UIAction(title: "不感兴趣", image: UIImage(systemName: "hand.thumbsdown")) { _ in
        self.presentDislikeSheet(threadId)
      }
      let block = UIAction(
        title: "屏蔽作者",
        image: UIImage(systemName: "person.crop.circle.badge.xmark")
      ) { _ in
        self.blockAuthor(ofThread: threadId)
      }
      return UIMenu(children: [author, forum, share, copy, dislike, block])
    }
  }
}