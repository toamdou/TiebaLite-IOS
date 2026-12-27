// TiebaUserProfileViewController 的 数据 分片（由 TiebaUserProfileViewController.swift 逐字拆出，行为与原实现完全一致）。
// 拆分纪律：只搬方法/嵌套类型；跨文件访问的 private 成员已放宽为 internal。
import UIKit

extension TiebaUserProfileViewController {
  // MARK: - 数据

  @objc func reload() {
    if isBlocked {
      clearProfilePresentation()
      skeletonView.showBlocked { [weak self] in self?.toggleBlock() }
      skeletonView.isHidden = false
      return
    }
    guard !isLoading else {
      pendingReload = true
      list.endRefreshing()
      return
    }
    guard !uid.isEmpty else {
      list.endRefreshing()
      showState(.error("缺少用户 ID"))
      return
    }
    isLoading = true
    pendingReload = false
    reloadSeq += 1
    let seq = reloadSeq
    if detail == nil { showState(.loading) }
    reloadTask?.cancel()
    reloadTask = Task { @MainActor [weak self] in
      guard let self, !Task.isCancelled, self.reloadSeq == seq else { return }
      defer {
        if seq == self.reloadSeq {
          self.isLoading = false
          self.reloadTask = nil
          self.list.endRefreshing()
          if Task.isCancelled {
            self.pendingReload = false
            self.isUserRefresh = false
          } else if self.pendingReload {
            self.pendingReload = false
            self.reload()
          } else {
            self.isUserRefresh = false
          }
        }
      }
      // 列表 tab 校正要在并发前定下来（loadList 一进去就读 activeTab）：回复 tab
      // 默认只在本人主页存在；开启隐藏功能「旧版历史动态接口」后，他人主页也可
      // 通过旧协议查看历史回复，因此此时保留 replies 分段（关掉开关后回落贴子）。
      if uid != TiebaBackgroundSnapshot.shared.uid,
        activeTab == "replies",
        !TiebaHiddenFeature.legacyUserPostEnabled
      {
        activeTab = "threads"
      }
      // 资料卡与第一页列表**并发**（原来 profile → userpost 串两个 RTT，首屏白等
      // 一个来回）。两边都回来后各走各的落地：列表落地在 loadList 里。
      let preferCache = !isUserRefresh
      async let profileTask = TiebaProfileAPI.profile(uid: uid, preferCache: preferCache)
      async let listTask: Void = loadList(reset: true)
      do {
        let result = try await profileTask
        guard !Task.isCancelled, seq == self.reloadSeq else { return }
        detail = result
        isFollowing = result.isConcerned
        isOwn = result.uid == TiebaBackgroundSnapshot.shared.uid
        if !isOwn, activeTab == "replies", !TiebaHiddenFeature.legacyUserPostEnabled {
          activeTab = "threads"
        }
        // 行还没测量落地时不让位：列表行由 loadList 另路发布，数据到手 ≠ 行能画，
        // 这里提前让位就是页头先画出来、正文空白。
        list.revealWhenReady { [weak self] in
          guard let self, seq == self.reloadSeq else { return }
          self.skeletonView.isHidden = true
          self.list.isHidden = false
          self.updateStickyGeometry()
          self.syncStickyVisibility(animated: false)
        }
        syncHeader()
        loadForumCardIfNeeded()
        // 标题来自资料卡（路由表标题为空），到数据后让壳重刷一次。
        (parent as? TiebaRouteHostViewController)?.syncNativeScreenChrome()
        await listTask
        guard !Task.isCancelled, seq == self.reloadSeq else { return }
        if isUserRefresh { TiebaSceneHaptics.fire("toggle") }
      } catch {
        guard !Task.isCancelled, seq == self.reloadSeq else { return }
        if TiebaErrorAvailability.isPermanent(error) || error is TiebaViewModelError {
          clearProfilePresentation()
        }
        if detail == nil {
          showState(.error(TiebaErrorCopy.message(for: error)))
        } else {
          TiebaStatusPill.shared.show(
            message: TiebaErrorCopy.isOffline(error) ? "网络不可用，请检查连接后重试" : TiebaErrorCopy.message(for: error),
            style: .error
          )
        }
      }
    }
  }

  /// 列表加载（reset = 回第 1 页；否则追加下一页）。
  func loadList(reset: Bool) async {
    guard !Task.isCancelled else { return }
    let seq = reset ? (loadSeq + 1) : loadSeq
    if reset {
      loadSeq += 1
      avatarRepublishWork?.cancel()
      avatarRepublishWork = nil
    }
    let tab = activeTab
    if reset {
      isLoadingMore = false
      loadMoreAwaitingLand = false
      if list.footerState == .loading { list.footerState = hasMore ? .more : .none }
      // page 只在成功（或切 tab 失败清空）时重置：刷新失败保留旧内容时也必须保留
      // 旧分页游标，否则下一次 loadMore 会重拉 page 2 并重复追加已有行。
      if rowsTab != tab {
        // 切到新 tab：旧 tab 内容不视为当前 tab 已加载（失败时不能显示空态）。
        listLoaded = false
      }
      listLoading = true
      listLoadFailed = false
      if rows.isEmpty {
        // 无旧内容：列表里先放「加载中」占位行（页头保留）。
        publish(fresh: true)
      } else {
        // 有旧内容：保留并压暗，等新结果替换。
        list.alpha = 0.5
      }
    }
    let targetPage = reset ? 1 : page + 1
    do {
      let result = try await fetch(tab: tab, page: targetPage)
      guard !Task.isCancelled, seq == loadSeq, tab == activeTab else { return }
      if reset {
        rows = result.rows
        rowItems = result.items
        rowsTab = tab
        page = 1
        expandedKeys.removeAll()
        listLoading = false
        listLoaded = true
        listLoadFailed = false
        list.alpha = 1
      } else {
        rows.append(contentsOf: result.rows)
        // 与 rows 严格同序同步追加：rowItems 曾是「整表替换」，翻到第 2 页后
        // 前半段行的点击索引会错位/越界（上一页数据被新页 items 顶掉）。
        rowItems.append(contentsOf: result.items)
        page = targetPage
      }
      hasMore = result.hasMore && (reset || !result.rows.isEmpty)
      // 吧头像补齐（userPost 不下发吧头像）：命中先写回行，未命中异步拉取后重推。
      if tab != "forums" {
        let start = rows.count - result.rows.count
        fillCachedForumAvatars(from: start)
        ensureForumAvatars(seq: seq, tab: tab, from: start)
      }
      // 分页同页键重推（换页键会整页重测）；刷新/切 tab 才换页键。
      // 翻页成功也必须等后台测量真正 land 后才把 footer 从 .loading 收回并释放 isLoadingMore。
      if reset {
        publish(fresh: true) { [weak self] in
          guard let self else { return }
          self.list.footerState = self.hasMore ? .more : .none
        }
      } else {
        loadMoreAwaitingLand = true
        publish(fresh: false)
      }
    } catch {
      guard !Task.isCancelled, seq == loadSeq, tab == activeTab else { return }
      let message = TiebaErrorCopy.message(for: error)
      if reset {
        isLoadingMore = false
        loadMoreAwaitingLand = false
        let canKeepOldContent = rowsTab == tab && (listLoaded || !rows.isEmpty)
        listLoading = false
        list.alpha = 1
        if canKeepOldContent {
          // 同 tab 刷新失败：保留旧内容/旧空态，只弹错误药丸；页脚收回（刷新前可能
          // 正在翻页而停在 .loading）。
          listLoadFailed = false
          list.footerState = hasMore ? .more : .none
          if rows.isEmpty { publish(fresh: true) }
        } else {
          // 切 tab/首屏失败且没有本 tab 内容：清空并放「加载失败」占位（不是假空态）。
          rows = []
          rowItems = []
          rowsTab = tab
          hasMore = false
          page = 1
          expandedKeys.removeAll()
          listLoaded = false
          listLoadFailed = true
          publish(fresh: true)
          list.footerState = .none
        }
        TiebaStatusPill.shared.show(
          message: TiebaErrorCopy.isOffline(error) ? "网络不可用，请检查连接后重试" : message,
          style: .error
        )
      } else {
        // 翻页失败：页脚留唯一一颗可点的「重试」（点它 = 再触发一次 loadMore）。
        isLoadingMore = false
        loadMoreAwaitingLand = false
        list.footerState = .retry
        TiebaStatusPill.shared.show(message: message, style: .error)
      }
    }
  }

  struct FetchResult {
    var rows: [TiebaTypedKindRow]
    var items: [ProfileRowItem]
    var hasMore: Bool
  }

  func fetch(tab: String, page: Int) async throws -> FetchResult {
    switch tab {
    case "forums":
      let result = try await TiebaProfileAPI.likedForums(uid: uid, page: page)
      let theme = TiebaTypedSimpleRowColors.currentTheme()
      return FetchResult(
        rows: result.items.map { forumRow($0, theme: theme) },
        items: result.items.map { .forum($0) },
        hasMore: result.hasMore
      )
    default:
      let result = try await TiebaProfileAPI.posts(
        uid: uid,
        page: page,
        isThread: tab == "threads",
        detail: detail
      )
      let filter = TiebaPostBlockFilter.load()
      let items = result.items.filter { item in
        TiebaFeedFilter.isVisible(
          item,
          filterAds: false,
          filterDeleted: false,
          filterReply: false,
          filter: filter
        )
      }
      let options = TiebaTypedFeedRowOptions.current(
        closeMenuOptions: ["block", "copy-title"],
        imageContextMenu: true,
        cardContextMenu: false
      )
      let prepared: [TiebaTypedKindRow] = items.map { item in
        .feed(TiebaTypedFeedRowInput(
          item: item,
          options: options,
          expanded: expandedKeys.contains(rowKey(item)),
          timeType: "create",
          flushContent: true
        ))
      }
      return FetchResult(
        rows: prepared,
        items: items.map { .post($0) },
        hasMore: result.hasMore
      )
    }
  }

  func rowKey(_ item: TiebaTypedFeedItem) -> String {
    "\(item.threadId)-\(item.firstPostId)"
  }

  func ensureForumAvatars(seq: Int, tab: String, from start: Int) {
    let entries: [(forumId: String, forumName: String)] = rows[start...].compactMap { row in
      guard case .feed(let input) = row, input.item.forumAvatar.isEmpty else { return nil }
      return (forumId: input.item.forumId, forumName: input.item.forumName)
    }
    let pending = TiebaForumAvatarCache.entries(from: entries)
    guard !pending.isEmpty else { return }
    TiebaForumAvatarCache.shared.ensure(entries: pending) { [weak self] in
      guard let self, self.loadSeq == seq, self.activeTab == tab else { return }
      self.scheduleAvatarRepublish(seq: seq, tab: tab)
    }
  }

  func scheduleAvatarRepublish(seq: Int, tab: String) {
    avatarRepublishSeq = seq
    avatarRepublishTab = tab
    guard avatarRepublishWork == nil else { return }
    let work = DispatchWorkItem { [weak self] in
      guard let self else { return }
      self.avatarRepublishWork = nil
      let seq = self.avatarRepublishSeq
      let tab = self.avatarRepublishTab
      guard self.loadSeq == seq, self.activeTab == tab, self.rowsTab == tab,
        self.fillCachedForumAvatars() else { return }
      // 头像回填是同一列表内容更新：保留页键（fresh: false）并锚定当前可见行，
      // 避免 0.35s 后整页 fresh 重发导致滚动位置跳回顶部。
      let anchor = self.captureListAnchor()
      self.publish(fresh: false, onLanded: { [weak self] in
        guard let self else { return }
        DispatchQueue.main.async {
          guard self.loadSeq == seq, self.activeTab == tab else { return }
          self.restoreListAnchor(anchor)
        }
      })
    }
    avatarRepublishWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
  }

  /// 头像补齐：只读内存命中（其他实现方异步 ensure 回填）；逐行不触发同步磁盘查询。
  @discardableResult
  func fillCachedForumAvatars(from start: Int = 0) -> Bool {
    var changed = false
    for index in start..<rows.count {
      guard case .feed(var input) = rows[index],
        input.item.forumAvatar.isEmpty,
        let key = TiebaForumAvatarCache.key(forumId: input.item.forumId, forumName: input.item.forumName)
      else { continue }
      let avatar = TiebaForumAvatarCache.shared.cached(key: key)
      if !avatar.isEmpty {
        input.item.forumAvatar = avatar
        rows[index] = .feed(input)
        changed = true
      }
    }
    return changed
  }

  func forumRow(_ forum: TiebaProfileForum, theme: TiebaTypedSimpleRowColors) -> TiebaTypedKindRow {
    .simple(TiebaTypedSimpleRow(
      variant: .user,
      a11y: "\(forum.forumName)吧，\(forum.levelName)",
      title: "\(forum.forumName)吧",
      subtitle: forum.levelName,
      avatar: forum.avatar,
      avatarInitial: String(forum.forumName.prefix(2)),
      showsChevron: true,
      marginV: Double(TiebaDesignSystem.Space.s),
      paddingH: Double(Metrics.contentInsetH),
      paddingV: Double(TiebaDesignSystem.Space.ms),
      gap: Double(TiebaDesignSystem.Space.ms),
      radius: Double(TiebaDesignSystem.Radius.card),
      avatarSize: 44,
      subtitleMarginTop: Double(TiebaDesignSystem.Space.xs),
      titleSize: TiebaDesignSystem.Typography.body,
      titleWeight: 600,
      subtitleSize: TiebaDesignSystem.Typography.footnote,
      subtitleWeight: 400,
      colors: theme
    ))
  }

  // MARK: - 强类型发布

  struct ListAnchor {
    let index: Int
    let screenOffset: CGFloat
  }

  /// 记录首个可见行的屏幕位置，供同页内容更新后恢复（不打断用户当前位置）。
  func captureListAnchor() -> ListAnchor? {
    let collectionView = list.collectionView
    guard collectionView.window != nil,
      let first = collectionView.indexPathsForVisibleItems.min(by: { $0.item < $1.item }),
      let attrs = collectionView.collectionViewLayout.layoutAttributesForItem(at: first)
    else { return nil }
    return ListAnchor(
      index: first.item,
      screenOffset: attrs.frame.minY - collectionView.contentOffset.y
    )
  }

  func restoreListAnchor(_ anchor: ListAnchor?, indexShift: Int = 0) {
    guard let anchor else { return }
    let collectionView = list.collectionView
    guard !collectionView.isDragging, !collectionView.isDecelerating,
      !collectionView.isTracking
    else { return }
    collectionView.layoutIfNeeded()
    let targetIndex = anchor.index + indexShift
    guard targetIndex >= 0, targetIndex < list.currentItemCount,
      let attrs = collectionView.collectionViewLayout.layoutAttributesForItem(
        at: IndexPath(item: targetIndex, section: 0)
      )
    else { return }
    let targetY = attrs.frame.minY - anchor.screenOffset
    guard abs(collectionView.contentOffset.y - targetY) > 0.5 else { return }
    list.withoutScrollCallbacks {
      collectionView.setContentOffset(
        CGPoint(x: collectionView.contentOffset.x, y: targetY),
        animated: false
      )
    }
  }

  /// Dynamic Type 变化：清字号/测量缓存并重推行与页头（页头高度需重算）。
  func contentSizeDidChange() {
    guard isViewLoaded else { return }
    let anchor = captureListAnchor()
    let seq = loadSeq
    let tab = activeTab
    TiebaTypography.invalidateForSystemContentSizeCategoryChange()
    syncHeader()
    list.refreshHeaderForContentSizeChange()
    stickyChrome.refreshTypography()
    updateStickyGeometry()
    applyInsets()
    publish(fresh: true, onLanded: { [weak self] in
      guard let self else { return }
      DispatchQueue.main.async {
        guard self.loadSeq == seq, self.activeTab == tab else { return }
        self.restoreListAnchor(anchor)
      }
    })
    view.setNeedsLayout()
  }

  func publish(fresh: Bool, onLanded: (@MainActor () -> Void)? = nil) {
    let seq = loadSeq
    let tab = activeTab
    list.horizontalInset = 0
    driver.updateWidth(list.bounds.width - list.horizontalInset * 2)
    driver.publishTypedRows(
      fresh: fresh,
      onLanded: { [weak self] in
        guard let self, self.loadSeq == seq, self.activeTab == tab else { return }
        if self.loadMoreAwaitingLand {
          self.loadMoreAwaitingLand = false
          self.isLoadingMore = false
          self.list.footerState = self.hasMore ? .more : .none
        }
        onLanded?()
      }
    ) { [weak self] () -> [TiebaTypedKindRow] in
      guard let self else { return [] }
      return displayRows()
    }
  }

  func displayRows() -> [TiebaTypedKindRow] {
    let content: [TiebaTypedKindRow]
    if rows.isEmpty {
      if listLoading || (!listLoaded && !listLoadFailed) {
        content = loadingRows()
      } else if listLoadFailed {
        content = failedRows()
      } else {
        content = emptyRows()
      }
    } else {
      content = refreshedRows(rows)
    }
    return content
  }

  /// fetch 时行已固化当时的字号/隐藏媒体/主题色：发布前按当前偏好重写行输入，
  /// 让设置页改动（含旧版 userpost 之外的显示项）无需重拉网络即可生效。
  func refreshedRows(_ source: [TiebaTypedKindRow]) -> [TiebaTypedKindRow] {
    let options = TiebaTypedFeedRowOptions.current(
      closeMenuOptions: ["block", "copy-title"],
      imageContextMenu: true,
      cardContextMenu: false
    )
    let colors = TiebaTypedSimpleRowColors.currentTheme()
    return source.map { row in
      switch row {
      case .feed(var input):
        input.options = options
        return .feed(input)
      case .simple(var simple):
        simple.colors = colors
        return .simple(simple)
      }
    }
  }

  func forumCardSubtitle(_ card: TiebaUserCardAPI.ForumUserCard) -> String {
    var parts: [String] = []
    if !card.forumName.isEmpty { parts.append("\(card.forumName)吧") }
    parts.append("头衔 \(card.levelName.isEmpty ? "Lv.\(card.levelId)" : card.levelName)")
    if card.levelUpScore > 0 {
      parts.append("经验 \(card.currentScore)/\(card.levelUpScore)")
    } else if card.currentScore > 0 {
      parts.append("经验 \(card.currentScore)")
    }
    return parts.joined(separator: " · ")
  }

  /// 可选吧内等级：仅当入口带吧上下文且资料卡已就绪才拉；失败静默不插行（降级 = 主页照旧）。
  func loadForumCardIfNeeded() {
    guard let forumContext, !forumCardRequested, let detail else { return }
    guard !detail.portrait.isEmpty else {
      self.forumContext = nil
      return
    }
    forumCardRequested = true
    let forumId = forumContext.forumId
    let portrait = detail.portrait
    forumCardTask?.cancel()
    forumCardTask = Task { @MainActor [weak self] in
      do {
        let card = try await TiebaUserCardAPI.userForumInfo(
          forumId: forumId,
          portrait: portrait
        )
        guard let self, !Task.isCancelled else { return }
        self.forumCardTask = nil
        // 吧内名片入口收进资料详情 sheet：拉到数据只更新状态/菜单摘要，不再插入列表首行
        // （不打断滚动锚点，列表结构与旧内容保持一致）。
        self.forumCard = card
        self.refreshMoreMenuIfNeeded()
        (self.parent as? TiebaRouteHostViewController)?.syncNativeScreenChrome()
      } catch {
        guard let self, !Task.isCancelled else { return }
        self.forumCardTask = nil
        // 降级：详情 sheet 仍保留吧内名片入口（无卡数据时提示查看本吧等级），主页其余功能不受影响。
        self.forumCard = nil
      }
    }
  }

  /// 空 tab 的占位行（列表头/分段仍在，保持页面上下文与可操作引导）。
  func emptyRows() -> [TiebaTypedKindRow] {
    let title: String
    let subtitle: String
    let icon: String
    switch activeTab {
    case "replies":
      title = "还没有回复"
      subtitle = "该用户还没有回复过帖子，下拉刷新或稍后再来看看"
      icon = "bubble.left"
    case "forums":
      title = "还没有关注任何吧"
      subtitle = "关注感兴趣的贴吧后，会出现在这里"
      icon = "tray"
    default:
      title = "还没有发布帖子"
      subtitle = "该用户还没有发布过帖子，下拉刷新或稍后再来看看"
      icon = "tray"
    }
    return [
      .simple(TiebaTypedSimpleRow(
        variant: .summary,
        a11y: "\(title)，\(subtitle)",
        title: title,
        subtitle: subtitle,
        icon: icon
      ))
    ]
  }

  /// 切 tab / 首屏加载中的占位行（不把加载中误显示成「暂无内容」）。
  func loadingRows() -> [TiebaTypedKindRow] {
    let description: String
    switch activeTab {
    case "replies": description = "正在加载回复"
    case "forums": description = "正在加载关注的吧"
    default: description = "正在加载贴子"
    }
    return [
      .simple(TiebaTypedSimpleRow(
        variant: .summary,
        a11y: "加载中，\(description)",
        title: "加载中…",
        subtitle: description,
        icon: "hourglass"
      ))
    ]
  }

  /// 加载失败且没有可保留内容时的占位行（不是空态，提示下拉重试）。
  func failedRows() -> [TiebaTypedKindRow] {
    [
      .simple(TiebaTypedSimpleRow(
        variant: .summary,
        a11y: "加载失败，下拉刷新重试",
        title: "加载失败",
        subtitle: "下拉刷新重试",
        icon: "exclamationmark.triangle"
      ))
    ]
  }

}
