// TiebaSearchViewController 的数据片（由 TiebaSearchViewController.swift 拆出，逐字搬运；
// 成员跨文件可见性只在确实被引用的那一处放宽）。
//
// 历史/联想、搜索请求与分页、F-F 贴吧号精准搜人、下一页预取、结果去重过滤与发布行。

import UIKit

extension TiebaSearchViewController {

  // MARK: - 历史

  func refreshHistory() {
    // 历史读走 TiebaSQLite IO 队列上的 loadAsync；回来只更新内存副本与建议区。
    historyTask?.cancel()
    historySeq += 1
    let seq = historySeq
    historyTask = Task { @MainActor [weak self] in
      let items = await TiebaSearchHistory.loadAsync(forumId: nil, limit: 20)
      guard let self, !Task.isCancelled, seq == self.historySeq else { return }
      self.applyHistory(items)
    }
  }

  private func applyHistory(_ items: [TiebaSearchHistory.Item]) {
    history = items
    // 历史变了：折叠形缓存整体作废旧项。
    historyFoldedCache.removeAll(keepingCapacity: true)
    refreshSuggestionDisplay()
  }

  /// 历史关键词折叠形：按关键词缓存，只在前缀原样/小写都未命中时才计算。
  private func foldedKeyword(_ keyword: String) -> String {
    if let cached = historyFoldedCache[keyword] { return cached }
    let folded = TiebaTransliteration.searchFolded(keyword)
    historyFoldedCache[keyword] = folded
    return folded
  }

  private static func hasNonASCII(_ text: String) -> Bool {
    text.unicodeScalars.contains { $0.value > 0x7F }
  }

  /// 建议区 = 服务端联想词在前，本地历史前缀匹配补位（去重，最多 8 条）。
  private func currentSuggestions() -> [String] {
    let text = (searchField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return [] }
    // 服务端联想词直接采信（它们就是为这个词生成的，未必前缀命中）；历史只补前缀命中。
    // 前缀比对先走原样/小写（零 ICU）；只有原样前缀未命中且涉及非 ASCII（跨文字/重音）
    // 时才做折叠形转写，并用每项缓存避免每次输入重复跑 ICU。
    let queryLower = text.lowercased()
    let queryNeedsFold = Self.hasNonASCII(text)
    var foldedQuery: String?
    var localMatches: [String] = []
    for item in history {
      let keyword = item.keyword
      guard !keyword.isEmpty else { continue }
      if keyword.hasPrefix(text) || keyword.lowercased().hasPrefix(queryLower) {
        localMatches.append(keyword)
        continue
      }
      guard queryNeedsFold || Self.hasNonASCII(keyword) else { continue }
      if foldedQuery == nil {
        foldedQuery = TiebaTransliteration.searchFolded(text)
      }
      guard let foldedQuery, !foldedQuery.isEmpty else { continue }
      if foldedKeyword(keyword).hasPrefix(foldedQuery) {
        localMatches.append(keyword)
      }
    }
    var seen: Set<String> = []
    var out: [String] = []
    for candidate in remoteSuggestions + localMatches where !candidate.isEmpty {
      if seen.insert(candidate).inserted { out.append(candidate) }
      if out.count >= 8 { break }
    }
    return out
  }

  func refreshSuggestionDisplay(force: Bool = false) {
    updateQueryPrompt()
    suggestions = currentSuggestions()
    historyView.directSearchKeyword =
      (searchField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    historyView.configure(
      suggestions: suggestions,
      history: history,
      expanded: historyViewExpanded,
      force: force
    )
  }

  /// 输入联想：250ms 防抖 + 词一致才落库（旧请求回来时输入已变则丢弃）。
  func scheduleSuggestions(for text: String) {
    suggestTask?.cancel()
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      remoteSuggestions = []
      refreshSuggestionDisplay()
      return
    }
    suggestTask = Task { @MainActor [weak self] in
      try? await Task.sleep(nanoseconds: 250_000_000)
      guard !Task.isCancelled else { return }
      let list = (try? await TiebaSearchAPI.suggest(word: trimmed)) ?? []
      guard let self, !Task.isCancelled, self.searchField.markedTextRange == nil else { return }
      let current = (self.searchField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      guard current == trimmed else { return }
      self.remoteSuggestions = list
      self.refreshSuggestionDisplay()
    }
  }

  func deleteHistory(_ text: String) {
    let presenter: UIViewController = searchController.isActive ? searchController : self
    guard presenter.presentedViewController == nil else { return }
    TiebaDestructiveConfirm.present(
      title: "删除搜索历史",
      message: "确定删除“\(text)”？",
      confirmTitle: "删除",
      cancelTitle: "取消",
      from: presenter
    ) { [weak self] in
      self?.performDeleteHistory(text)
    }
  }

  private func performDeleteHistory(_ text: String) {
    // 确认动作的 destructive 触觉由 TiebaDestructiveConfirm 统一触发，避免重复震两下。
    historyTask?.cancel()
    historySeq += 1
    let seq = historySeq
    historyTask = Task { @MainActor [weak self] in
      let items = await TiebaSearchHistory.removeAsync(keyword: text, forumId: nil, limit: 20)
      guard let self, !Task.isCancelled, seq == self.historySeq else { return }
      self.applyHistory(items)
      UIAccessibility.post(notification: .announcement, argument: "已删除搜索记录")
    }
  }

  func clearHistory() {
    let presenter: UIViewController = searchController.isActive ? searchController : self
    guard presenter.presentedViewController == nil else { return }
    TiebaDestructiveConfirm.present(
      title: "清空搜索历史",
      message: "确定要清空所有搜索历史吗？此操作不可恢复。",
      confirmTitle: "清空",
      cancelTitle: "取消",
      from: presenter
    ) { [weak self] in
      self?.performClearHistory()
    }
  }

  private func performClearHistory() {
    historyTask?.cancel()
    historySeq += 1
    let seq = historySeq
    historyTask = Task { @MainActor [weak self] in
      await TiebaSearchHistory.clearAsync(forumId: nil)
      // 以落库后的真实列表为准：写盘失败时不能假装已清空。
      let items = await TiebaSearchHistory.loadAsync(forumId: nil, limit: 20)
      guard let self, !Task.isCancelled, seq == self.historySeq else { return }
      self.applyHistory(items)
      if items.isEmpty {
        UIAccessibility.post(notification: .announcement, argument: "搜索历史已清空")
      } else {
        TiebaStatusPill.shared.show(
          message: "清空搜索历史失败，请重试", style: .error, in: self.view
        )
      }
    }
  }

  // MARK: - 搜索

  /// 切换搜索分类：已搜过的 tab 直接显示自己的桶（零请求），
  /// 未搜的才发起——与旧实现"切 tab 才发起"同语义。
  func handleScopeChange(_ index: Int) {
    guard let next = Tab(rawValue: index), next != activeTab else { return }
    TiebaSceneHaptics.fire("segment")
    // 切 tab 取消旧 tab 的在途搜索/预取，旧关键词网络工作到此为止。
    cancelActiveSearch()
    activeTab = next
    updateChrome()
    guard hasSearched, !keyword.isEmpty else { return }
    if searchedTabs.contains(next) {
      showCurrentTabContent()
    } else {
      runSearch(reset: true)
    }
  }

  /// 取消当前搜索与预取（切 tab / 改排序 / 离屏 / 离开页面）。
  private func restorePendingSort() {
    guard let previous = pendingSortRollback else { return }
    pendingSortRollback = nil
    order = previous
    rebuildSortMenu()
    updateSummaryBar(animated: false)
  }

  func cancelActiveSearch() {
    uidMatchTask?.cancel()
    uidMatchTask = nil
    restorePendingSort()
    searchTask?.cancel()
    searchTask = nil
    prefetchTask?.cancel()
    prefetchTask = nil
    prefetchSeq += 1
    prefetchingPage = 0
    requestSeq += 1
    isLoading = false
    loadMoreAwaitingLand = false
    isUserRefresh = false
    // 取消在途行发布，避免旧结果在切 tab/清空/离屏后才落地执行 reveal。
    driver.cancelPendingPublish()
    list.endRefreshing()
    // 翻页被取消（切 tab/离屏/改排序）时不能让页脚停在 .loading。
    if list.footerState == .loading {
      list.footerState = activeTab == .thread && hasMore ? .more : .none
    }
    hideInlineLoading()
  }

  /// 清空搜索框 / 取消搜索后回到初始态：历史区恢复，旧关键词的结果不再作为当前结果露出。
  /// 调用方先取消在途搜索/联想/uid 命中任务。
  func resetForClearedQuery() {
    hasSearched = false
    keyword = ""
    searchedTabs.removeAll()
    hasMore = false
    page = 1
    expandedIds.removeAll()
    currentState = nil
    threadHits = []
    forumHits = []
    userHits = []
    prefetched = nil
    loadMoreAwaitingLand = false
    list.footerState = .none
    stateView.isHidden = true
    skeletonView.isHidden = true
    list.isHidden = true
    driver.discardPendingPublish()
  }

  /// 切回已搜 tab：立即上该 tab 自己的桶（空桶 = 空态，有行 = 列表）。
  private func showCurrentTabContent() {
    if currentCount == 0 {
      showState(emptyResultState())
      return
    }
    list.footerState = activeTab == .thread && hasMore ? .more : .none
    // 行测量 + 设页完成后才显示（reveal）：否则上一 tab 的旧结果会多停一帧。
    // 测量期间先铺当前 tab 同形骨架，避免空白帧；落位后由 showList 200ms 淡入。
    // 切到缓存 tab 属于换内容：回到顶部，不能沿用上一 tab 的滚动偏移。
    showState(.loading)
    publish(fresh: true, reveal: true, resetOffset: true)
  }

  func commit(_ text: String) {
    guard searchField.markedTextRange == nil else { return }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    searchField.resignFirstResponder()
    searchController.isActive = false
    searchController.searchBar.text = trimmed
    suggestTask?.cancel()
    suggestTask = nil
    remoteSuggestions = []
    suggestions = []
    // 历史写盘（3 条写 + 重读）走 append 异步事务；回来后只更内存副本。
    historyTask?.cancel()
    historySeq += 1
    let historyRequestSeq = historySeq
    historyTask = Task { @MainActor [weak self] in
      let items = await TiebaSearchHistory.append(keyword: trimmed, forumId: nil, limit: 20)
      guard let self, !Task.isCancelled, historyRequestSeq == self.historySeq else { return }
      self.applyHistory(items)
    }
    if trimmed == keyword, hasSearched {
      // 错误态下同词再提交 = 重试当前 tab；正常结果/加载中保持零请求。
      if let state = currentState, case .error = state, !isLoading {
        updateChrome()
        runSearch(reset: true)
        return
      }
      updateChrome()
      return
    }
    keyword = trimmed
    hasSearched = true
    // 换词：取消旧搜索/预取，三桶全清 + 已搜集合清空（只在请求成功后记录已搜 tab，
    // 否则搜索中途切走再切回会被误当已出结果而显示假空态）。
    cancelActiveSearch()
    threadHits = []
    forumHits = []
    userHits = []
    searchedTabs.removeAll()
    expandedIds = []
    page = 1
    hasMore = false
    prefetched = nil
    // F-F：纯数字（≤20 位）= 可能是贴吧号，与普通搜索**并行**按 uid 查人。
    cancelUIDMatch()
    updateChrome()
    runSearch(reset: true)
    if let tiebaUid = Self.numericTiebaUid(in: trimmed) {
      startUIDMatch(tiebaUid: tiebaUid)
    }
  }

  // MARK: - F-F 贴吧号精准搜人

  /// 纯数字贴吧号（1…20 位）；含任何非 ASCII 数字一律不当作 uid。
  private static func numericTiebaUid(in text: String) -> String? {
    guard (1...20).contains(text.count) else { return nil }
    return text.allSatisfy { $0.isASCII && $0.isNumber } ? text : nil
  }

  private func startUIDMatch(tiebaUid: String) {
    let seq = requestSeq
    uidMatchTask = Task { @MainActor [weak self] in
      guard !Task.isCancelled, self?.requestSeq == seq else { return }
      guard let user = try? await TiebaUserCardAPI.userByTiebaUid(tiebaUid),
            user.tiebaUid == tiebaUid else { return }
      guard let self, !Task.isCancelled, self.requestSeq == seq, self.keyword == tiebaUid else { return }
      self.uidMatchTask = nil
      self.applyUIDMatch(user)
    }
  }

  func cancelUIDMatch() {
    uidMatchTask?.cancel()
    uidMatchTask = nil
    uidMatch = nil
    uidMatchKeyword = ""
  }

  /// 命中后置顶到「人」tab：普通搜索结果照旧并行跑，人 tab 首次出结果时把命中行排在最前。
  /// 未搜过人 tab 时主动切过去（否则用户看不到命中），已搜过就直接重发当前桶。
  private func applyUIDMatch(_ user: TiebaUserCardAPI.UidUser) {
    guard hasSearched, uidMatchKeyword.isEmpty || uidMatchKeyword == keyword else { return }
    uidMatch = user
    uidMatchKeyword = keyword
    if activeTab != .user {
      cancelActiveSearch()
      activeTab = .user
      scopeControl.selectedSegmentIndex = Tab.user.rawValue
    }
    updateChrome()
    if searchedTabs.contains(.user) {
      showCurrentTabContent()
    } else if !isLoading {
      runSearch(reset: true)
    }
  }

  /// 已生效的 uid 命中行（人 tab 已有一条同 uid 的普通结果时不再重复置顶）。
  var visibleUIDMatch: TiebaUserCardAPI.UidUser? {
    guard let uidMatch, uidMatchKeyword == keyword else { return nil }
    guard !userHits.contains(where: { $0.uid == uidMatch.tiebaUid }) else { return nil }
    return uidMatch
  }

  /// uid 命中行：与 TiebaSearchAPI.UserHit 的 row 同 schema（kind simple + variant user），
  /// 左侧头像区用贴吧号做角标，副标题给简介 / 吧龄 / 贴吧号，点击走既有 .user(uid:)。
  private func uidMatchRow(_ user: TiebaUserCardAPI.UidUser) -> TiebaTypedSimpleRow {
    var subtitle: [String] = []
    if !user.intro.isEmpty { subtitle.append(user.intro) }
    if !user.tbAge.isEmpty { subtitle.append("吧龄 \(user.tbAge)") }
    subtitle.append("贴吧号 \(user.tiebaUid)")
    return TiebaTypedSimpleRow(
      variant: .user,
      a11y: "贴吧号精确命中 \(user.displayName)",
      title: user.displayName,
      subtitle: subtitle.joined(separator: " · "),
      badge: "贴吧号",
      avatar: user.portrait,
      avatarInitial: String(user.displayName.prefix(1)),
      showsChevron: true,
      marginH: Double(TiebaDesignSystem.Space.m),
      marginV: 0,
      paddingH: 0,
      paddingV: Double(TiebaDesignSystem.Space.ms),
      gap: Double(TiebaDesignSystem.Space.ms),
      radius: 0,
      borderWidth: 0,
      avatarSize: 44,
      subtitleMarginTop: Double(TiebaDesignSystem.Space.xxs),
      badgePaddingH: Double(TiebaDesignSystem.Space.s),
      badgePaddingV: Double(TiebaDesignSystem.Space.xs),
      badgeRadius: Double(TiebaDesignSystem.Radius.micro),
      titleSize: TiebaDesignSystem.Typography.title,
      titleWeight: 600,
      titleLineHeight: 22,
      subtitleSize: TiebaDesignSystem.Typography.footnote,
      subtitleLineHeight: 18,
      badgeSize: TiebaDesignSystem.Typography.meta,
      badgeWeight: 600
    )
  }

  func runSearch(reset: Bool) {
    guard !keyword.isEmpty else {
      if !reset, list.footerState == .loading {
        list.footerState = activeTab == .thread && hasMore ? .more : .none
      }
      return
    }
    // 下一页页码只在成功后提交：失败不回退就会跳过一页（page 保持原值可重试）。
    let requestPage = reset ? 1 : page + 1
    // 新请求取消旧搜索/预取；旧回包按 requestSeq 丢弃。
    searchTask?.cancel()
    searchTask = nil
    prefetchTask?.cancel()
    prefetchTask = nil
    prefetchSeq += 1
    prefetchingPage = 0
    if reset {
      loadMoreAwaitingLand = false
      if list.footerState == .loading {
        list.footerState = activeTab == .thread && hasMore ? .more : .none
      }
      // page 由成功后写回的 requestPage 提交：刷新失败保留旧结果时也必须保留旧游标，
      // 避免下一次翻页重拉 page 2。
      if activeTab == .thread { prefetched = nil }
    }
    requestSeq += 1
    let seq = requestSeq
    let target = activeTab
    let keywordSnapshot = keyword
    let orderSnapshot = order
    // 只有「当前 tab 已搜过且屏上确实有内容」才保留旧结果走轻量加载；
    // 首次搜/未搜 tab/uid 命中切 tab 仍清桶进骨架，避免把上一 tab 的旧行当成本 tab 内容。
    let hadResults = searchedTabs.contains(target) && currentCount > 0 && currentState == nil
    isLoading = true
    if reset {
      if hadResults {
        // 刷新/改排序且屏上已有结果：保留旧内容，只亮顶部轻量加载指示；
        // 用户下拉刷新已有列表自带的 refreshControl 转圈，不叠第二颗。
        if isUserRefresh {
          hideInlineLoading()
        } else {
          showInlineLoading()
        }
      } else {
        // 首次加载/换词/未搜 tab：只清当前桶并显示骨架。
        switch target {
        case .thread:
          threadHits = []
          expandedIds = []
          hasMore = false
          page = 1
        case .forum: forumHits = []
        case .user: userHits = []
        }
        publish(fresh: true)
        showState(.loading)
        hideInlineLoading()
      }
    } else {
      hideInlineLoading()
    }
    searchTask = Task { @MainActor [weak self] in
      guard let self, !Task.isCancelled, self.requestSeq == seq else { return }
      defer {
        if seq == self.requestSeq {
          // 翻页成功时 isLoading 保持到真正 land（发布收口），避免测量期再次触底重发。
          if !self.loadMoreAwaitingLand { self.isLoading = false }
          self.isUserRefresh = false
          self.list.endRefreshing()
          self.hideInlineLoading()
          self.searchTask = nil
          self.updateSummaryBar(animated: false)
        }
      }
      do {
        var coldLoad = false
        switch target {
        case .thread:
          let result = try await TiebaSearchAPI.threads(
            keyword: keywordSnapshot, page: requestPage, order: orderSnapshot
          )
          coldLoad = !result.cached && reset && !hadResults
          guard !Task.isCancelled, seq == self.requestSeq else { return }
          if reset {
            threadHits = dedupedThreads(visibleThreadHits(result.hits), excluding: [])
          } else {
            threadHits.append(
              contentsOf: dedupedThreads(
                visibleThreadHits(result.hits), excluding: Set(threadHits.map(\.id))
              )
            )
          }
          page = requestPage
          // 翻页空页直接收口，避免 has_more 失真时触底循环请求。
          hasMore = result.hasMore && (reset || !result.hits.isEmpty)
        // 吧/人两桶不分页，**不写 hasMore**：它跨 tab 共享，这里清零会把贴桶的分页游标
        // 一起抹掉——切回贴 tab 后页脚变 .none、loadMore 直接被拒（走查 D10-2）。
        // 两桶的页脚本来就由 target == .thread 判定压成 .none，不需要它参与。
        case .forum:
          let hits = try await TiebaSearchAPI.forums(keyword: keywordSnapshot)
          guard !Task.isCancelled, seq == requestSeq else { return }
          forumHits = dedupedForums(hits)
        case .user:
          let hits = try await TiebaSearchAPI.users(keyword: keywordSnapshot)
          guard !Task.isCancelled, seq == requestSeq else { return }
          var users = dedupedUsers(hits)
          // F-F：uid 精确命中优先占位（同 uid 的模糊结果去掉，避免一行重复两次）。
          if let match = uidMatch, uidMatchKeyword == keywordSnapshot {
            users.removeAll { $0.uid == match.tiebaUid }
          }
          userHits = users
        }
        if target == .thread, pendingSortRollback != nil {
          pendingSortRollback = nil
          if activeTab == target, viewIfLoaded?.window != nil {
            UIAccessibility.post(notification: .announcement, argument: orderSnapshot == 5 ? "已按时间排序" : "已按相关性排序")
          }
        }
        searchedTabs.insert(target)
        // 只有目标 tab 还是当前 tab 才动 UI：切到已缓存 tab 期间到达的响应
        // 只落桶，屏上显示的是新 activeTab 自己的内容。
        if target == activeTab {
          if currentCount == 0 {
            showState(emptyResultState())
          } else {
            if !reset, target == .thread { self.loadMoreAwaitingLand = true }
            // 设页完成后再显示：新页落位前不露出上一 tab 的旧结果。
            // 新词/换 tab/状态→列表回到顶部；仅已有结果上的刷新/排序保留滚动位。
            publish(
              fresh: reset,
              reveal: reset,
              resetOffset: reset && !hadResults,
              coldLoad: coldLoad
            ) { [weak self] in
              guard let self, seq == self.requestSeq else { return }
              self.loadMoreAwaitingLand = false
              if !reset { self.isLoading = false }
              self.list.footerState = target == .thread && self.hasMore ? .more : .none
            }
          }
          if reset, isUserRefresh { TiebaSceneHaptics.fire("toggle") }
        }
      } catch {
        guard !Task.isCancelled, seq == requestSeq else { return }
        if target == .thread { restorePendingSort() }
        let message = TiebaErrorCopy.message(for: error)
        if target == activeTab, isUserRefresh {
          TiebaSceneHaptics.fire("action-fail")
        }
        if target == activeTab, !hadResults, currentCount == 0 {
          showState(.error(message: message, image: "exclamationmark.triangle"))
        } else if target == activeTab {
          // 已有结果时保留旧内容：翻页失败留可点重试页脚（同 KindList 口径），
          // 刷新失败则恢复原分页状态并弹行内错误药丸（可下拉重试）。
          self.loadMoreAwaitingLand = false
          self.isLoading = false
          if !reset, target == .thread {
            list.footerState = .retry
          } else {
            list.footerState = target == .thread && hasMore ? .more : .none
          }
          if !hadResults, currentCount > 0 {
            // 首次加载失败但本地 uid 命中行仍在：撤掉骨架并露出该行（状态→列表回顶）。
            publish(fresh: true, reveal: true, resetOffset: true)
          }
          TiebaStatusPill.shared.show(
            message: TiebaErrorCopy.isOffline(error) ? "网络不可用，请检查连接后重试" : message,
            style: .error,
            in: view
          )
        }
      }
    }
  }

  var currentCount: Int {
    switch activeTab {
    case .thread: return threadHits.count
    case .forum: return forumHits.count
    case .user: return userHits.count + (visibleUIDMatch == nil ? 0 : 1)
    }
  }

  /// 空态：带当前关键词 + 可真实切换并重搜的分类按钮（帖子空 → 搜索贴吧 / 搜索用户）。
  func emptyResultState() -> TiebaState {
    let others = Tab.allCases.filter { $0 != activeTab }
    let buttons = others.map { tab in
      TiebaStateButton(raw: [
        "id": tab.buttonID,
        "title": "搜索\(tab.title)",
        "style": tab == others.first ? "borderedProminent" : "bordered",
        "capsule": false,
      ])
    }
    return .custom(
      image: "doc.text.magnifyingglass",
      text: "没有找到与“\(keyword)”相关的内容",
      secondary: "可以尝试更短的关键词或切换搜索分类",
      buttons: buttons
    )
  }

  func loadMore() {
    guard activeTab == .thread, hasMore, !isLoading else { return }
    // 预取命中：直接发布，不再发一次网络（用户滚到底的等待被提前消化掉了）。
    if let ready = prefetched, ready.page == page + 1,
      ready.keyword == keyword, ready.order == order
    {
      prefetched = nil
      // 预取页在"预取之后才拉黑"的情况下可能带旧行：落地时同样过一遍屏蔽表，
      // 并按 id 对已有页去重（与 runSearch 非重置分支同口径）。
      threadHits.append(contentsOf: dedupedThreads(
        visibleThreadHits(ready.hits), excluding: Set(threadHits.map(\.id))))
      page = ready.page
      hasMore = ready.hasMore && !ready.hits.isEmpty
      isLoading = true
      loadMoreAwaitingLand = true
      let seq = requestSeq
      publish(fresh: false) { [weak self] in
        guard let self, self.requestSeq == seq, self.activeTab == .thread else { return }
        self.loadMoreAwaitingLand = false
        self.isLoading = false
        self.list.footerState = self.hasMore ? .more : .none
      }
      return
    }
    list.footerState = .loading
    runSearch(reset: false)
  }

  /// 距页尾 ≤4 行时提前拉下一页；关键词/排序/页码任一变化即作废。
  func prefetchNextPageIfNeeded(visibleEnd: Int, total: Int) {
    guard activeTab == .thread, hasMore, !isLoading, total > 0 else { return }
    guard total - visibleEnd <= 4 else { return }
    guard TiebaNuke.allowsOpportunisticNetworkWork else { return }
    let next = page + 1
    if let prefetched, prefetched.page == next,
      prefetched.keyword == keyword, prefetched.order == order
    {
      return
    }
    guard prefetchingPage != next else { return }
    prefetchTask?.cancel()
    prefetchSeq += 1
    let pseq = prefetchSeq
    prefetchingPage = next
    let word = keyword
    let sortOrder = order
    let expectedRequestSeq = requestSeq
    prefetchTask = Task { @MainActor [weak self] in
      defer {
        if let self, pseq == self.prefetchSeq {
          self.prefetchTask = nil
          if self.prefetchingPage == next { self.prefetchingPage = 0 }
        }
      }
      guard !Task.isCancelled, self?.prefetchSeq == pseq, self?.activeTab == .thread,
        TiebaNuke.allowsOpportunisticNetworkWork else { return }
      guard let result = try? await TiebaSearchAPI.threads(
        keyword: word, page: next, order: sortOrder
      ) else { return }
      guard let self, !Task.isCancelled else { return }
      // 响应回来时用户可能已经改词/改排序/翻页：只在"游标没动"时才收下。
      guard self.prefetchSeq == pseq, self.activeTab == .thread,
        word == self.keyword, sortOrder == self.order,
        self.page + 1 == next, !self.isLoading,
        expectedRequestSeq == self.requestSeq
      else { return }
      self.prefetched = PrefetchedPage(
        keyword: word, order: sortOrder, page: next,
        hits: result.hits, hasMore: result.hasMore
      )
    }
  }

  /// 拉黑/屏蔽词过滤（审计 B8）：贴子结果落地前过 TiebaPostBlockFilter。
  /// 屏蔽作者只在本地 removeAll 行不够——重搜/翻页/预取命中时同一批内容会复活，
  /// 所以过滤放在每次写 threadHits 的入口（runSearch 两个分支 + 预取消费）。
  /// 同时把标题里的搜索高亮 HTML 洗掉（接口 title 带 `<em>` 标记，摘要已走 htmlToText）；
  /// 清洗放在落地入口，展示/高亮/复制/分享都拿同一份纯文本。
  private func visibleThreadHits(_ hits: [TiebaSearchAPI.ThreadHit]) -> [TiebaSearchAPI.ThreadHit] {
    let filter = TiebaPostBlockFilter.load()
    let hasContentFilter = !filter.isEmpty
    let hasUserFilter = !filter.users.isEmpty
    return hits.compactMap { raw in
      var hit = raw
      if let liked = likeMirror[hit.id], likeTasks[hit.id] != nil, hit.item.hasAgree != liked {
        hit.item.hasAgree = liked
        hit.item.zanNum = max(0, hit.item.zanNum + (liked ? 1 : -1))
      } else if likeTasks[hit.id] == nil {
        likeMirror[hit.id] = nil
      }
      if hit.item.title.contains("<") || hit.item.title.contains("&") {
        hit.item.title = TiebaSearchAPI.htmlToText(hit.item.title)
      }
      let item = hit.item
      if hasContentFilter, filter.isContentBlocked("\(item.title) \(item.abstractText)") {
        return nil
      }
      if hasUserFilter {
        let name = item.authorNameShow.isEmpty ? item.authorName : item.authorNameShow
        if filter.isUserBlocked(uid: item.authorId, name: name) { return nil }
      }
      return hit
    }
  }

  /// 结果去重（服务端跨页重复/抖动）：贴按 id、吧按名、人按 uid；空 id 原样保留。
  private func dedupedThreads(
    _ hits: [TiebaSearchAPI.ThreadHit], excluding existing: Set<String>
  ) -> [TiebaSearchAPI.ThreadHit] {
    var seen = existing
    return hits.filter { hit in
      guard !hit.id.isEmpty else { return true }
      return seen.insert(hit.id).inserted
    }
  }

  private func dedupedForums(_ hits: [TiebaSearchAPI.ForumHit]) -> [TiebaSearchAPI.ForumHit] {
    var seen = Set<String>()
    return hits.filter { $0.name.isEmpty || seen.insert($0.name).inserted }
  }

  private func dedupedUsers(_ hits: [TiebaSearchAPI.UserHit]) -> [TiebaSearchAPI.UserHit] {
    var seen = Set<String>()
    return hits.filter { $0.uid.isEmpty || seen.insert($0.uid).inserted }
  }

  // MARK: - 发布行

  /// 造行 + 发布交给驱动：页键换代、宽度闸门、序号守卫、后台整页测量、换页全在驱动里，
  /// 本页只提供行源与"新页落地后要不要露出列表"。
  /// - Parameter resetOffset: reveal 前把列表滚回顶部（新词/换 tab/状态→列表）；
  ///   为 false 且 reveal 时保留当前偏移（已有结果上的刷新/排序/追加）。
  func publish(
    fresh: Bool,
    reveal: Bool = false,
    resetOffset: Bool = false,
    coldLoad: Bool = false,
    afterLand: (@MainActor () -> Void)? = nil
  ) {
    let preservedOffset: CGFloat? = (reveal && !resetOffset)
      ? list.collectionView.contentOffset.y
      : nil
    var revealHandler: (@MainActor () -> Void)?
    if reveal {
      revealHandler = { [weak self] in
        guard let self else { return }
        // 清空搜索框回到历史态后旧发布才落地：不能再把旧结果露出来。
        guard self.hasSearched, !self.keyword.isEmpty else { return }
        // 编辑态（历史/建议区）只静默换页，不能把列表顶到历史区上面；退出编辑后
        // updateChrome 会按 currentState=nil 显示新页。
        if self.searchField.isFirstResponder {
          self.currentState = nil
          self.stateView.isHidden = true
          self.skeletonView.isHidden = true
          self.list.isHidden = true
          if resetOffset {
            self.list.scrollToTop(animated: false)
          }
          return
        }
        self.showList()
        if resetOffset {
          self.list.scrollToTop(animated: false)
        } else if let preservedOffset {
          self.list.collectionView.layoutIfNeeded()
          self.list.withoutScrollCallbacks {
            self.list.collectionView.setContentOffset(
              CGPoint(x: 0, y: preservedOffset),
              animated: false
            )
          }
        }
      }
    }
    driver.publishTypedRows(
      fresh: fresh,
      isColdLoad: coldLoad,
      onLanded: {
        revealHandler?()
        afterLand?()
      },
      makeRows: { [weak self] in self?.makeTypedRows() ?? [] }
    )
  }

  private func makeTypedRows() -> [TiebaTypedKindRow] {
    switch activeTab {
    case .thread:
      let options = TiebaTypedFeedRowOptions.current(
        closeMenuOptions: ["dislike", "block", "copy-title"],
        imageContextMenu: true,
        cardContextMenu: false
      )
      return threadHits.map { hit in
        .feed(TiebaTypedFeedRowInput(
          item: normalizedMediaURLs(in: hit.item),
          options: options,
          expanded: expandedIds.contains(hit.id),
          timeType: "create",
          highlightQuery: hit.keyword,
          searchCard: true,
          flushContent: true,
          // 统一连续阅读面：无独立卡面/阴影/大圆角，16pt 边距 + 行底 1px 细线；
          // 标题 16.5 / 摘要 15.5 / 元信息含吧名·时间，头像列显示用户名，媒体内部 10pt 圆角。
          forumStyle: true
        ))
      }
    case .forum:
      let colors = styledSimpleRowColors()
      return forumHits.map { hit in
        var row = hit.row
        styleSimpleRow(&row, colors: colors)
        return .simple(row)
      }
    case .user:
      let colors = styledSimpleRowColors()
      var rows: [TiebaTypedKindRow] = []
      if let match = visibleUIDMatch {
        var row = uidMatchRow(match)
        styleSimpleRow(&row, colors: colors)
        rows.append(.simple(row))
      }
      for hit in userHits {
        var row = hit.row
        styleSimpleRow(&row, colors: colors)
        rows.append(.simple(row))
      }
      return rows
    }
  }

  /// 贴吧/用户结果统一连续行几何：16pt 页面边距、无卡面/边框/大圆角、
  /// 44pt 圆头像、标题 17 semibold、元信息 13；列表列居中的 iPad 700 由列表内缩负责。
  private func styleSimpleRow(_ row: inout TiebaTypedSimpleRow, colors: TiebaTypedSimpleRowColors) {
    row.marginH = Double(TiebaDesignSystem.Space.m)
    row.marginV = 0
    row.paddingH = 0
    row.paddingV = Double(TiebaDesignSystem.Space.ms)
    row.gap = Double(TiebaDesignSystem.Space.ms)
    row.radius = 0
    row.borderWidth = 0
    row.avatarSize = 44
    row.subtitleMarginTop = Double(TiebaDesignSystem.Space.xxs)
    row.titleSize = TiebaDesignSystem.Typography.title
    row.titleWeight = 600
    row.titleLineHeight = 22
    row.subtitleSize = TiebaDesignSystem.Typography.footnote
    row.subtitleLineHeight = 18
    row.showsChevron = true
    row.colors = colors
  }

  /// 透明行底（页面底统一透出，不再画独立卡面）；文本/图标色沿用当前主题。
  private func styledSimpleRowColors() -> TiebaTypedSimpleRowColors {
    var colors = TiebaTypedSimpleRowColors.currentTheme()
    colors.bg = "#00000000"
    colors.borderColor = nil
    return colors
  }

  /// 搜索接口的图片字段可能下发 `//…` 或 `http://…`；`URL(string:)` 对无 scheme
  /// 地址会返回无法请求的相对 URL，Nuke 取图失败后只剩一整块占位底（灰块）。
  /// 与信息流解析同口径统一升成 https（不改宽高比例，不裁剪原图）。
  private func normalizedMediaURLs(in item: TiebaTypedFeedItem) -> TiebaTypedFeedItem {
    var item = item
    if !item.mediaList.isEmpty {
      item.mediaList = item.mediaList.map { media in
        var media = media
        media.src = Self.httpsImageURL(media.src)
        media.smallSrc = Self.httpsImageURL(media.smallSrc)
        media.originSrc = Self.httpsImageURL(media.originSrc)
        return media
      }
    }
    item.videoPoster = Self.httpsImageURL(item.videoPoster)
    return item
  }

  private static func httpsImageURL(_ value: String) -> String {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return "" }
    return TiebaViewModelMapper.toHttpsImgUrl(trimmed)
  }
}
