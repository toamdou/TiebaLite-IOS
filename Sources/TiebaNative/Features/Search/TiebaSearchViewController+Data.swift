// TiebaSearchViewController 的数据片（由 TiebaSearchViewController.swift 拆出，逐字搬运；
// 成员跨文件可见性只在确实被引用的那一处放宽）。
//
// 历史/联想、搜索请求与分页、F-F 贴吧号精准搜人、下一页预取、结果去重过滤与发布行。

import UIKit

extension TiebaSearchViewController {

  // MARK: - 历史

  func refreshHistory() {
    history = TiebaSearchHistory.load(forumId: nil, limit: 20)
    refreshSuggestionDisplay()
  }

  /// 建议区 = 服务端联想词在前，本地历史前缀匹配补位（去重，最多 8 条）。
  private func currentSuggestions() -> [String] {
    let text = (searchBar.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return [] }
    // 服务端联想词直接采信（它们就是为这个词生成的，未必前缀命中）；历史只补前缀命中。
    // 前缀比对除了原样，再比一遍**折叠形**（小写 + 去重音 + 西里尔/希腊/汉字转拉丁）：
    // 俄语吧名「Москва」敲 moskva 能命中，反过来敲「МОСКВА」也能被 mosk 命中。
    // 只放宽本地历史，不动发给服务端的查询词——服务端按原词检索，客户端改不了它的规则。
    let foldedQuery = TiebaTransliteration.searchFolded(text)
    let localMatches = history.map(\.keyword).filter { keyword in
      if keyword.hasPrefix(text) { return true }
      guard !foldedQuery.isEmpty else { return false }
      return TiebaTransliteration.searchFolded(keyword).hasPrefix(foldedQuery)
    }
    var seen: Set<String> = []
    var out: [String] = []
    for candidate in remoteSuggestions + localMatches where !candidate.isEmpty {
      if seen.insert(candidate).inserted { out.append(candidate) }
      if out.count >= 8 { break }
    }
    return out
  }

  func refreshSuggestionDisplay() {
    suggestions = currentSuggestions()
    historyView.configure(
      suggestions: suggestions,
      history: history,
      expanded: historyViewExpanded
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
      guard let self, !Task.isCancelled else { return }
      let current = (self.searchBar.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      guard current == trimmed else { return }
      self.remoteSuggestions = list
      self.refreshSuggestionDisplay()
    }
  }

  func deleteHistory(_ text: String) {
    history = TiebaSearchHistory.remove(keyword: text, forumId: nil, limit: 20)
    refreshHistory()
  }

  func clearHistory() {
    TiebaSceneHaptics.fire("destructive")
    TiebaSearchHistory.clear(forumId: nil)
    refreshHistory()
  }

  // MARK: - 搜索

  /// 切 tab（系统 scope bar 选中项变化）：已搜过的 tab 直接显示自己的桶（零请求），
  /// 未搜的才发起——与旧实现"切 tab 才发起"同语义。
  func handleScopeChange(_ index: Int) {
    guard let next = Tab(rawValue: index), next != activeTab else { return }
    TiebaSceneHaptics.fire("segment")
    activeTab = next
    updateChrome()
    guard hasSearched, !keyword.isEmpty else { return }
    if searchedTabs.contains(next) {
      showCurrentTabContent()
    } else {
      runSearch(reset: true)
    }
  }

  /// 切回已搜 tab：立即上该 tab 自己的桶（空桶 = 空态，有行 = 列表）。
  private func showCurrentTabContent() {
    if currentCount == 0 {
      showState(.empty(image: "doc.text.magnifyingglass", text: emptyText, retryTitle: "重试"))
      return
    }
    list.footerState = activeTab == .thread && hasMore ? .more : .none
    // 行测量 + 设页完成后才显示（reveal）：否则上一 tab 的旧结果会多停一帧。
    stateView.isHidden = true
    publish(fresh: true, reveal: true)
  }

  func commit(_ text: String) {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    searchBar.text = trimmed
    searchBar.resignFirstResponder()
    suggestTask?.cancel()
    remoteSuggestions = []
    suggestions = []
    // 历史写盘（3 条写 + 重读）不在主线程同步跑；回来后只更内存副本。
    Task { @MainActor in
      history = await TiebaSearchHistory.append(keyword: trimmed, forumId: nil, limit: 20)
    }
    if trimmed == keyword, hasSearched {
      updateChrome()
      return
    }
    keyword = trimmed
    hasSearched = true
    // 新关键词：三桶全清 + 已搜集合只剩当前 tab（与旧实现"换词即重置"同）。
    threadHits = []
    forumHits = []
    userHits = []
    searchedTabs = [activeTab]
    expandedIds = []
    // F-F：纯数字（≤20 位）= 可能是贴吧号，与普通搜索**并行**按 uid 查人。
    cancelUIDMatch()
    if let tiebaUid = Self.numericTiebaUid(in: trimmed) {
      startUIDMatch(tiebaUid: tiebaUid)
    }
    updateChrome()
    runSearch(reset: true)
  }

  // MARK: - F-F 贴吧号精准搜人

  /// 纯数字贴吧号（1…20 位）；含任何非 ASCII 数字一律不当作 uid。
  private static func numericTiebaUid(in text: String) -> String? {
    guard (1...20).contains(text.count) else { return nil }
    return text.allSatisfy { $0.isASCII && $0.isNumber } ? text : nil
  }

  private func startUIDMatch(tiebaUid: String) {
    uidMatchTask = Task { @MainActor [weak self] in
      guard let self else { return }
      guard let user = try? await TiebaUserCardAPI.userByTiebaUid(tiebaUid),
            user.tiebaUid == tiebaUid else { return }
      guard !Task.isCancelled else { return }
      applyUIDMatch(user)
    }
  }

  private func cancelUIDMatch() {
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
      activeTab = .user
      searchBar.selectedScopeButtonIndex = Tab.user.rawValue
    }
    updateChrome()
    if searchedTabs.contains(.user) {
      showCurrentTabContent()
    } else {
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
      marginH: 10,
      marginV: 6,
      paddingH: 14,
      paddingV: 14,
      gap: 12,
      radius: 20,
      borderWidth: 0.5,
      avatarSize: 44,
      subtitleMarginTop: 2,
      badgePaddingH: 7,
      badgePaddingV: 3,
      badgeRadius: 8,
      titleSize: 16,
      titleWeight: 600,
      titleLineHeight: 21,
      subtitleSize: 13,
      subtitleLineHeight: 18,
      badgeSize: 12,
      badgeWeight: 600
    )
  }

  func runSearch(reset: Bool) {
    guard !keyword.isEmpty else { return }
    // 下一页页码只在成功后提交：失败不回退就会跳过一页（page 保持原值可重试）。
    let requestPage = reset ? 1 : page + 1
    if reset {
      page = 1
      prefetched = nil
      prefetchingPage = 0
    }
    requestSeq += 1
    let seq = requestSeq
    let target = activeTab
    isLoading = true
    if reset {
      // 只清当前桶：切 tab / 换排序重搜时其它桶的已有结果保留（与旧实现同）。
      switch target {
      case .thread: threadHits = []
      case .forum: forumHits = []
      case .user: userHits = []
      }
      expandedIds = []
      publish(fresh: true)
      // 桶已清空 → 立即加载态（不再沿用上一 tab 留在屏上的列表页）。
      showState(.loading)
    }
    Task { @MainActor in
      defer {
        if seq == requestSeq { isLoading = false }
      }
      do {
        switch target {
        case .thread:
          let result = try await TiebaSearchAPI.threads(keyword: keyword, page: requestPage, order: order)
          guard seq == requestSeq else { return }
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
          hasMore = result.hasMore
        // 吧/人两桶不分页，**不写 hasMore**：它跨 tab 共享，这里清零会把贴桶的分页游标
        // 一起抹掉——切回贴 tab 后页脚变 .none、loadMore 直接被拒（走查 D10-2）。
        // 两桶的页脚本来就由 target == .thread 判定压成 .none，不需要它参与。
        case .forum:
          let hits = try await TiebaSearchAPI.forums(keyword: keyword)
          guard seq == requestSeq else { return }
          forumHits = dedupedForums(hits)
        case .user:
          let hits = try await TiebaSearchAPI.users(keyword: keyword)
          guard seq == requestSeq else { return }
          var users = dedupedUsers(hits)
          // F-F：uid 精确命中优先占位（同 uid 的模糊结果去掉，避免一行重复两次）。
          if let match = uidMatch, uidMatchKeyword == keyword {
            users.removeAll { $0.uid == match.tiebaUid }
          }
          userHits = users
        }
        searchedTabs.insert(target)
        // 只有目标 tab 还是当前 tab 才动 UI：切到已缓存 tab 期间到达的响应
        // 只落桶，屏上显示的是新 activeTab 自己的内容。
        if target == activeTab {
          if currentCount == 0 {
            showState(.empty(image: "doc.text.magnifyingglass", text: emptyText, retryTitle: "重试"))
          } else {
            list.footerState = target == .thread && hasMore ? .more : .none
            // 设页完成后再显示：新页落位前不露出上一 tab 的旧结果。
            publish(fresh: true, reveal: true)
          }
          if reset, isUserRefresh { TiebaSceneHaptics.fire("toggle") }
        }
      } catch {
        guard seq == requestSeq else { return }
        if target == activeTab, currentCount == 0 {
          showState(.error(message: error.localizedDescription))
        } else if target == activeTab {
          // 已有结果时静默失败：底部 loadMore 态要复位，否则 spinner 卡住。
          list.footerState = target == .thread && hasMore ? .more : .none
          TiebaStatusPill.shared.show(message: "加载失败", style: .error, in: view)
        }
      }
      isUserRefresh = false
      list.endRefreshing()
      syncBarItems()
    }
  }

  private var currentCount: Int {
    switch activeTab {
    case .thread: return threadHits.count
    case .forum: return forumHits.count
    case .user: return userHits.count + (visibleUIDMatch == nil ? 0 : 1)
    }
  }

  var emptyText: String {
    switch activeTab {
    case .thread: return "未找到相关贴子"
    case .forum: return "未找到相关贴吧"
    case .user: return "未找到相关用户"
    }
  }

  func loadMore() {
    guard activeTab == .thread, hasMore, !isLoading else { return }
    // 预取命中：直接发布，不再发一次网络（用户滚到底的等待被提前消化掉了）。
    if let ready = prefetched, ready.page == page + 1,
      ready.keyword == keyword, ready.order == order
    {
      prefetched = nil
      // 预取页在"预取之后才拉黑"的情况下可能带旧行：落地时同样过一遍屏蔽表。
      threadHits.append(contentsOf: visibleThreadHits(ready.hits))
      page = ready.page
      hasMore = ready.hasMore
      list.footerState = ready.hasMore ? .more : .none
      publish(fresh: true)
      return
    }
    list.footerState = .loading
    runSearch(reset: false)
  }

  /// 距页尾 ≤4 行时提前拉下一页；关键词/排序/页码任一变化即作废。
  func prefetchNextPageIfNeeded(visibleEnd: Int, total: Int) {
    guard activeTab == .thread, hasMore, !isLoading, total > 0 else { return }
    guard total - visibleEnd <= 4 else { return }
    let next = page + 1
    if let prefetched, prefetched.page == next,
      prefetched.keyword == keyword, prefetched.order == order
    {
      return
    }
    guard prefetchingPage != next else { return }
    prefetchingPage = next
    let word = keyword
    let sortOrder = order
    Task { @MainActor in
      defer {
        if prefetchingPage == next { prefetchingPage = 0 }
      }
      guard let result = try? await TiebaSearchAPI.threads(
        keyword: word, page: next, order: sortOrder
      ) else { return }
      // 响应回来时用户可能已经改词/改排序/翻页：只在"游标没动"时才收下。
      guard word == keyword, sortOrder == order, page + 1 == next, !isLoading else { return }
      prefetched = PrefetchedPage(
        keyword: word, order: sortOrder, page: next,
        hits: result.hits, hasMore: result.hasMore
      )
    }
  }

  /// 拉黑/屏蔽词过滤（审计 B8）：贴子结果落地前过 TiebaPostBlockFilter。
  /// 屏蔽作者只在本地 removeAll 行不够——重搜/翻页/预取命中时同一批内容会复活，
  /// 所以过滤放在每次写 threadHits 的入口（runSearch 两个分支 + 预取消费）。
  private func visibleThreadHits(_ hits: [TiebaSearchAPI.ThreadHit]) -> [TiebaSearchAPI.ThreadHit] {
    let filter = TiebaPostBlockFilter.load()
    guard !filter.isEmpty || !filter.users.isEmpty else { return hits }
    return hits.filter { hit in
      let item = hit.item
      if !filter.isEmpty {
        if filter.isContentBlocked("\(item.title) \(item.abstractText)") { return false }
      }
      if !filter.users.isEmpty {
        let name = item.authorNameShow.isEmpty ? item.authorName : item.authorNameShow
        if filter.isUserBlocked(uid: item.authorId, name: name) { return false }
      }
      return true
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
  func publish(fresh: Bool, reveal: Bool = false) {
    var onLanded: (@MainActor () -> Void)?
    if reveal {
      onLanded = { [weak self] in self?.showList() }
    }
    driver.publishTypedRows(
      fresh: fresh,
      onLanded: onLanded,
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
          item: hit.item,
          options: options,
          expanded: expandedIds.contains(hit.id),
          timeType: "create",
          highlightQuery: hit.keyword,
          searchCard: true,
          flushContent: true
        ))
      }
    case .forum:
      let colors = TiebaTypedSimpleRowColors.currentTheme()
      return forumHits.map { hit in
        var row = hit.row
        row.colors = colors
        return .simple(row)
      }
    case .user:
      let colors = TiebaTypedSimpleRowColors.currentTheme()
      var rows: [TiebaTypedKindRow] = []
      if let match = visibleUIDMatch {
        var row = uidMatchRow(match)
        row.colors = colors
        rows.append(.simple(row))
      }
      for hit in userHits {
        var row = hit.row
        row.colors = colors
        rows.append(.simple(row))
      }
      return rows
    }
  }
}
