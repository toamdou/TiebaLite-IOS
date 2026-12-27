// TiebaHotListViewController 的 动作/交互 分片（由 TiebaHotListViewController.swift 逐字拆出，行为与原实现完全一致）。
// 拆分纪律：只搬方法/嵌套类型；跨文件访问的 private 成员已放宽为 internal。
import UIKit

extension TiebaHotListViewController {

  // MARK: - 外部驱动（tab 根屏）

  /// 底栏重复点击（用户口径）：不在顶部 → 只回顶，不刷新；已在顶部 → 顶部
  /// 展示刷新动画并重拉。
  func tabReselected() {
    let top = -collectionView.adjustedContentInset.top
    guard collectionView.contentOffset.y <= top + 0.5 else {
      collectionView.setContentOffset(
        CGPoint(x: 0, y: top),
        animated: !TiebaReduceMotion.isEnabled
      )
      return
    }
    guard refreshControl.isRefreshing == false else { return }
    TiebaSceneHaptics.fire("press")
    needsTopAnchorAfterRefresh = true
    refreshControl.beginRefreshing()
    // 与 KindList 同款：refreshControl 未布局时 bounds.height 可能为 0，偏移量取 0 就
    // 等于「只 beginRefreshing 不滚」，用户看不到刷新动画（同仓 KindList 已用 44 兜底）。
    collectionView.setContentOffset(
      CGPoint(x: 0, y: top - max(refreshControl.bounds.height, 44)),
      animated: !TiebaReduceMotion.isEnabled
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
    // 切换分类是另一份数据：清掉上一分类的行，避免加载/失败期间旧分类内容挂在
    // 新分类标题下面（失败时也不能把旧 tab 的列表当新 tab 结果留下）。
    // 只删行、不 reloadData：保留真实页头与分类下划线栏实例，指示线才能平滑滑到新档位，
    // 同时页头由 reload() 局部置 loading（内联 spinner），不整页换骨架。
    let oldCount = collectionView.numberOfItems(inSection: 0)
    threads = []
    // 清空行期间页脚整体收起（threads 为空时数据源也按 .hidden 渲染，这里强制失效一次高度）。
    updateFooterState(.hidden)
    preserveHeaderOnEmptyLoad = true
    if oldCount > 0 {
      let all = (0..<oldCount).map { IndexPath(item: $0, section: 0) }
      collectionView.performBatchUpdates({
        self.collectionView.deleteItems(at: all)
      }, completion: nil)
    }
    // 切分类回到顶部（同分类下拉刷新不重置，保留当前位置）。
    let top = -collectionView.adjustedContentInset.top
    if abs(collectionView.contentOffset.y - top) > 0.5 {
      collectionView.setContentOffset(
        CGPoint(x: collectionView.contentOffset.x, y: top),
        animated: false
      )
    }
    reload()
  }

  func openTopic(_ topic: TiebaFeedAPI.Hot.Topic) {
    TiebaSceneHaptics.fire("press")
    TiebaNavigator.shared.navigate(.topic(id: topic.id, name: topic.name))
  }

  func openThread(_ index: Int) {
    guard threads.indices.contains(index) else { return }
    let target = threads[index].item.resolvedThreadTarget()
    let id = target.threadId
    guard !id.isEmpty else { return }
    TiebaSceneHaptics.fire("press")
    // 只读上下文桥：让 Thread 页可展示「来自热榜 · 第N名」（不改路由/协议）。
    TiebaReadingContextStore.record(.hotRank(rank: threads[index].rank), forThreadId: id)
    TiebaNavigator.shared.navigate(.thread(id: id, postId: target.replyPostId))
  }

  func openForum(_ index: Int) {
    guard threads.indices.contains(index) else { return }
    let name = threads[index].item.forumName
    guard !name.isEmpty else { return }
    TiebaSceneHaptics.fire("press")
    TiebaNavigator.shared.navigate(.forum(name: name))
  }

  func openAuthor(_ index: Int) {
    guard threads.indices.contains(index) else { return }
    let uid = threads[index].item.authorId
    guard !uid.isEmpty else { return }
    TiebaSceneHaptics.fire("press")
    TiebaNavigator.shared.navigate(.user(uid: uid))
  }

  // MARK: - 长按卡片菜单的四个动作（分享 / 复制内容 / 不感兴趣 / 屏蔽作者）

  func hotIndex(ofThread id: String) -> Int? {
    guard !id.isEmpty else { return nil }
    return threads.firstIndex { $0.item.id == id }
  }

  func openAuthor(ofThread id: String) {
    guard let index = hotIndex(ofThread: id) else { return }
    openAuthor(index)
  }

  func openForum(ofThread id: String) {
    guard let index = hotIndex(ofThread: id) else { return }
    openForum(index)
  }

  func shareThread(_ id: String) {
    guard let index = hotIndex(ofThread: id) else { return }
    guard let text = threads[index].item.exploreShareText else { return }
    TiebaShareSheet.present(text: text, from: self)
  }

  func copyPostContent(_ id: String) {
    guard let index = hotIndex(ofThread: id) else { return }
    let text = threads[index].item.plainTextForCopy
    guard !text.isEmpty else { return }
    TiebaClipboard.setString(text)
    TiebaSceneHaptics.fire("action-success")
    TiebaStatusPill.shared.show(message: "已复制帖子内容", style: .success)
  }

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
    let forumId = threads[index].item.forumId
    Task { @MainActor in
      do {
        try await TiebaFeedAPI.submitDislike(threadId: id, dislikeIds: ids, forumId: forumId)
        TiebaSceneHaptics.fire("action-success")
        TiebaStatusPill.shared.show(message: "已减少此类内容推荐", style: .success)
        let removed = IndexSet(threads.indices.filter { threads[$0].item.id == id })
        threads.removeAll { $0.item.id == id }
        applyThreadRemoval(removedIndices: removed)
      } catch {
        TiebaSceneHaptics.fire("action-fail")
        let message = TiebaErrorCopy.message(for: error)
        TiebaStatusPill.shared.show(
          message: TiebaErrorCopy.isOffline(error) ? "网络不可用，请检查连接后重试" : message,
          style: .error
        )
      }
    }
  }

  func blockAuthor(ofThread id: String) {
    guard let index = hotIndex(ofThread: id) else { return }
    let item = threads[index].item
    let uid = item.authorId
    guard !uid.isEmpty else { return }
    let name = item.authorNameShow.isEmpty ? item.authorName : item.authorNameShow
    do {
      try TiebaBlockStore.add(
        user: TiebaBlockedUser(id: uid, uid: uid, username: name.isEmpty ? nil : name)
      )
    } catch {
      TiebaSceneHaptics.fire("action-fail")
      TiebaStatusPill.shared.show(message: "屏蔽失败，请重试", style: .error, in: view)
      return
    }
    TiebaSceneHaptics.fire("action-success")
    let removed = IndexSet(threads.indices.filter { threads[$0].item.authorId == uid })
    threads.removeAll { $0.item.authorId == uid }
    applyThreadRemoval(removedIndices: removed)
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
    if let hotCell = cell as? TiebaHotListCell {
      configureHotCell(hotCell, at: indexPath)
    }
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
        tint: TiebaChromeTheme.current.tint,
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
    if let hotFooter = footer as? TiebaHotFooterView { configureFooter(hotFooter) }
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
    let threadId = threads[indexPath.item].item.id
    return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
      guard let self, let index = self.hotIndex(ofThread: threadId) else { return nil }
      let item = self.threads[index].item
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
      let hasAuthor = !item.authorId.isEmpty && item.authorId != "0"
      var actions: [UIMenuElement] = []
      if hasAuthor { actions.append(author) }
      if !item.forumName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { actions.append(forum) }
      if item.exploreShareText != nil { actions.append(share) }
      if !item.plainTextForCopy.isEmpty { actions.append(copy) }
      actions.append(dislike)
      if hasAuthor { actions.append(block) }
      return UIMenu(children: actions)
    }
  }
}
