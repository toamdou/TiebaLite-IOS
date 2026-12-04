// 吧页数据面：加载/刷新/翻页、行缓存与派发、列表头 spec（原 TiebaForumViewController.swift
// 拆分而来，函数体逐字节搬运，仅把 private 放宽为 internal，行为不变）。
import UIKit

extension TiebaForumViewController {
  // MARK: - 数据

  /// 板块 → (sort_type, isGood, timeType)。
  /// 回退三档与改造前逐字一致：热门/精品走吧默认列表 -1，最新用用户排序；
  /// 服务端板块用 endpoint 自带的 sortType（通用 tab 的排序来自 navTabInfo/sortMenu）。
  func semantics(_ tab: Int) -> (sort: Int, isGood: Bool, timeType: String) {
    guard boards.indices.contains(tab) else { return (-1, false, "last") }
    switch boards[tab].endpoint {
    case .frsPage(let sort, let isGood):
      let timeType = boards[tab].kind == .hot ? "last" : (sortType == 1 ? "create" : "last")
      return (Int(sort), isGood, timeType)
    case .generalTab(_, _, _, _, let sort):
      let effective = sortType == 1 ? 1 : Int(sort)
      return (effective, false, effective == 1 ? "create" : "last")
    }
  }

  /// 切排序/分类、或快速切回还没加载完的 tab：旧语义的在途请求若还挂在去重集合里，
  /// 会把新语义请求静默挡掉（旧回包又会被新一次 load 的 loadSeq 自增作废 ⇒ 列表空转）。
  /// 这里先把该 tab 的在途键摘掉，让新请求照发；旧回包是否落地仍只由 loadSeq 判断。
  func invalidateInFlight(tab: Int) {
    inFlightLoads = inFlightLoads.filter { $0.tab != tab }
  }

  func load(tab: Int, page: Int) {
    guard !forumName.isEmpty else {
      showState(.error("缺少吧名"))
      return
    }
    // 同语义已有在途请求就别再发：连点刷新/切分段回来时原来会整串重发，
    // 只有 loadSeq 在事后丢旧响应（网络与解析白做一遍）。旧响应仍由 loadSeq 兜底。
    // 切排序/分类走另一条语义键 ⇒ 新请求照发，旧的在途响应被这里的 loadSeq 自增作废
    //（不再像旧实现那样被去重守卫静默丢弃、让旧语义结果占着列表）；切排序/分类/切 tab 的
    // 入口还会先 invalidateInFlight(tab:) 摘掉旧语义键，快速来回切时也不会被旧键挡住。
    guard boards.indices.contains(tab) else { return }
    let semantics = self.semantics(tab)
    let classify = boards[tab].supportsClassify ? classifyId : nil
    let loadKey = LoadKey(tab: tab, page: page, sort: semantics.sort, classifyId: classify)
    guard !inFlightLoads.contains(loadKey) else {
      boardLists[tab]?.endRefreshing()
      return
    }
    inFlightLoads.insert(loadKey)
    loadSeq += 1
    let seq = loadSeq
    if page == 1, buckets[tab].isEmpty {
      loadingBoards.insert(tab)
      if tab == currentTab { boardLists[tab]?.content.footerState = .loading }
    }
    Task { @MainActor in
      defer {
        self.inFlightLoads.remove(loadKey)
        self.loadingBoards.remove(tab)
        if seq == self.loadSeq {
          self.isUserRefresh = false
          self.boardLists[tab]?.endRefreshing()
        }
      }
      do {
        let result = try await TiebaForumBoardAPI.page(
          board: self.boards[tab],
          forumName: self.forumName,
          forumId: self.card?.forumId ?? self.routeForumId,
          page: page
        )
        guard seq == self.loadSeq else { return }
        self.apply(result, tab: tab, page: page, timeType: semantics.timeType)
      } catch {
        guard seq == self.loadSeq else { return }
        if page == 1, self.buckets[tab].isEmpty {
          self.recordVisitIfNeeded()
          self.showState(.error(self.message(from: error)))
        } else if page > 1 {
          TiebaStatusPill.shared.show(message: "加载失败", style: .error)
        }
      }
    }
  }

  func apply(_ result: TiebaForumFeedPage, tab: Int, page: Int, timeType: String) {
    rowInputsVersion += 1
    if let card = result.card {
      self.card = card
      if !card.tbs.isEmpty { TiebaBackgroundSnapshot.shared.tbs = card.tbs }
      if !result.classifies.isEmpty { classifies = result.classifies }
    }
    if page == 1 {
      buckets[tab] = result.threads
      pages[tab] = 1
    } else {
      // 上限 200 条（原 MAX_THREADS_PER_LIST，长翻页不无限增长）。
      buckets[tab] = Array((buckets[tab] + result.threads).suffix(200))
      pages[tab] = page
    }
    hasMores[tab] = result.hasMore
    // 用户主动刷新（下拉/FAB）成功才有触觉；首次载入/切 tab 静默（原 refreshTab 同）。
    if page == 1, isUserRefresh { TiebaSceneHaptics.fire("toggle") }
    recordVisitIfNeeded()
    // 首屏载入时播种吧默认排序（preferences.defaultSortType，只影响最新 tab）
    if !didSeedSort {
      didSeedSort = true
      if TiebaPreferenceSnapshot.string("defaultSortType") == "1" {
        sortType = 1
      }
    }
    updateHeader()
    refreshMoreMenu()
    if makeRows().isEmpty {
      publish(fresh: page == 1)
      // 分页就绪后空态不再全屏盖住吧头/吸顶栏（板块可继续切）。
      if !pagingBuilt { showState(.empty) }
    } else {
      boardLists[tab]?.content.footerState = hasMores[tab] ? .more : .none
      // 分页只看同页键重推（pageSeq 只在刷新/切 tab 的 fresh 发布里动），
      // 否则每次加载更多都换页键整页重测。
      publish(fresh: page == 1)
      showList()
    }
  }

  func loadMore() {
    guard !isLoading, !isLoadingMore, hasMores[currentTab], !buckets[currentTab].isEmpty else { return }
    guard boards.indices.contains(currentTab) else { return }
    isLoadingMore = true
    boardLists[currentTab]?.content.footerState = .loading
    let tab = currentTab
    let next = pages[tab] + 1
    // 与 load() 共用同一条代际：翻页在途时若发生下拉刷新/换排序（loadSeq 自增），
    // 旧实现响应必须整份作废 —— 否则会 append 进已重置的新列表，还会用旧值回写 pages/hasMores。
    let seq = loadSeq
    let pageSemantics = self.semantics(tab)
    Task { @MainActor in
      // [用户口径 2026-10-06] 正常态（.more）不显示「加载更多」药丸 —— 触底即自动加载就够了。
      // 只有**这次翻页失败**才把页脚置成 .retry（那颗药丸现在只在失败态出现），
      // 否则用户停在这一屏没有任何再试一次的入口。
      var didFail = false
      defer {
        self.isLoadingMore = false
        // 页脚是所有 tab 共享的：请求期间切了 tab 就别拿旧 tab 的结果覆写它
        //（会把有更多内容的新 tab 置成"没有更多了"，只剩触底自动加载）。
        if tab == self.currentTab, seq == self.loadSeq {
          self.boardLists[tab]?.content.footerState = didFail ? .retry : (self.hasMores[tab] ? .more : .none)
        }
      }
      do {
        let result = try await TiebaForumBoardAPI.page(
          board: self.boards[tab],
          forumName: self.forumName,
          forumId: self.card?.forumId ?? self.routeForumId,
          page: next
        )
        guard tab == self.currentTab, seq == self.loadSeq else { return }
        self.apply(result, tab: tab, page: next, timeType: pageSemantics.timeType)
      } catch {
        didFail = true
        TiebaStatusPill.shared.show(message: "加载失败", style: .error)
      }
    }
  }

  // MARK: - 行数据

  /// 置顶帖跨桶按 id 去重（原 topThreads：热门/最新/精品都可能带同一批）。
  func pinnedThreads() -> [[String: Any]] {
    var seen = Set<String>()
    var result: [[String: Any]] = []
    for bucket in buckets {
      for thread in bucket where TiebaSimpleRowParser.bool(thread["isTop"]) == true {
        let id = TiebaSimpleRowParser.string(thread["id"]) ?? ""
        guard !id.isEmpty, seen.insert(id).inserted else { continue }
        result.append(thread)
      }
    }
    return result
  }


  /// 行派发的输入版本串（偏好/屏蔽表/字号/网格开关都会让它变）。
  /// 抽出来给「点击路径只读缓存」判定用，保证两处同一口径。
  func rowVersionString() -> String {
    "\(rowInputsVersion)|\(TiebaBlockStore.changeVersion)|\(TiebaPreferenceSnapshot.bool("hideMedia", default: false))|\(TiebaPreferenceSnapshot.bool("showIpLocation", default: true))|\(TiebaPreferenceSnapshot.bool("imageGridLayout", default: false))|\(TiebaTypography.snapshot().bodyScale)"
  }

  func makeRows() -> [[String: Any]] {
    // 版本串里的字号 = **正文级当前倍率**（新两级体系）。不能再读旧键 fontScale：
    // 新体系只写 bodyFontSize，旧键不跟着动，版本串不变 ⇒ 行缓存把旧字号的整页行
    // 原样吐回来，用户拖完滑杆回吧页"没反应"。
    // Issue #5：网格开关必须进版本串。只把键塞进行字典、不更新版本串的话，
    // 切完开关回来版本串没变 ⇒ 命中旧 rowCache ⇒ 整页行原样吐回（"设置开了没反应"）。
    let version = rowVersionString()
    if let cached = rowCache, cached.version == version { return cached.rows }
    let hideMedia = TiebaPreferenceSnapshot.bool("hideMedia", default: false)
    let showIp = TiebaPreferenceSnapshot.bool("showIpLocation", default: true)
    let imageGrid = TiebaPreferenceSnapshot.bool("imageGridLayout", default: false)
    let fontScale = TiebaTypography.snapshot().bodyScale
    let blockFilter = TiebaPostBlockFilter.load()
    let timeType = semantics(currentTab).timeType
    var rows: [[String: Any]] = []
    for thread in pinnedThreads() {
      if let row = row(thread, timeType: "last", hideMedia: hideMedia, showIp: showIp,
                       fontScale: fontScale, imageGrid: imageGrid, blockFilter: blockFilter) {
        rows.append(row)
      }
    }
    for thread in buckets[currentTab] {
      guard TiebaSimpleRowParser.bool(thread["isTop"]) != true else { continue }
      if let row = row(thread, timeType: timeType, hideMedia: hideMedia, showIp: showIp,
                       fontScale: fontScale, imageGrid: imageGrid, blockFilter: blockFilter) {
        rows.append(row)
      }
    }
    rowCache = (version, rows)
    return rows
  }

  /// 行字典 = 投影字典 + feed 行契约键（屏蔽词/用户命中返回 nil）。
  func row(
    _ thread: [String: Any],
    timeType: String,
    hideMedia: Bool,
    showIp: Bool,
    fontScale: Double,
    imageGrid: Bool,
    blockFilter: TiebaPostBlockFilter
  ) -> [String: Any]? {
    let text = "\(TiebaSimpleRowParser.string(thread["title"]) ?? "") \(TiebaSimpleRowParser.string(thread["abstract"]) ?? "")"
    if blockFilter.isContentBlocked(text) { return nil }
    if blockFilter.isUserBlocked(
      uid: TiebaSimpleRowParser.string(thread["authorId"]) ?? "",
      name: TiebaSimpleRowParser.string(thread["authorName"]) ?? ""
    ) { return nil }
    var row = thread
    row["kind"] = TiebaKindRowKind.feed.rawValue
    row["timeType"] = timeType
    row["expanded"] = expandedIds.contains(TiebaSimpleRowParser.string(thread["id"]) ?? "")
    row["hideMedia"] = hideMedia
    row["showIpLocation"] = showIp
    row["fontScale"] = fontScale
    // 旧实现的卡片未传 closeMenuOptions → 默认只有「屏蔽作者」；不感兴趣按用户要求
    // 与动态流对齐（同一原因面板 + submitDislike + 折叠退场）。
    row["closeMenuOptions"] = ["dislike", "block"]
    // 卡片长按菜单（分享帖子/复制帖子内容/不感兴趣/屏蔽作者）：接线在本页
    // handleMenuAction，与行字典开关同生同灭（见 TiebaFeedRowModel）。
    row["cardContextMenu"] = true
    row["imageGridLayout"] = imageGrid
    // 正文列与头像左对齐（与动态流/搜索同一档；偏好 cardContentFlush 是总开关）
    row["flushContent"] = true
    return row
  }

  func publish(fresh: Bool) {
    // 行字典在主线程**发布路径**一次性构建并写回 rowCache：之后的点击/菜单/预热
    // 路径都只读缓存，不再在主线程重跑屏蔽表扫描 + 逐行字典拷贝
    //（style/perf 的「点击时主线程 makeRows」条目 → 预算从点击挪到发布）。
    let rows = makeRows()
    driver(for: currentTab).publish(fresh: fresh) { rows }
  }

  /// 点击/菜单/预热路径的行数据读取口：命中发布期写好的缓存就直接复用，
  /// 版本不匹配才回退重派（例如偏好刚变、下一次 publish 还没到）。
  func cachedRows() -> [[String: Any]] {
    if let rowCache, rowCache.version == rowVersionString() { return rowCache.rows }
    return makeRows()
  }

  // MARK: - 列表头

  func headerSpec() -> [String: Any] {
    var spec: [String: Any] = [
      "kind": "forum",
      "forumName": forumName,
      "tab": currentTab,
      "loggedIn": isLoggedIn,
      "sortType": sortType,
      "hasClassifies": !classifies.isEmpty,
      // 分页就绪：分段/排序/分类三行由吸顶板块栏接管，吧头只留吧名片。
      "hideBoardRows": pagingBuilt,
    ]
    if let card {
      var cardSpec: [String: Any] = [
        "name": card.name.isEmpty ? forumName : card.name,
        "avatar": card.avatar,
        "memberCount": card.memberCount,
        "threadCount": card.threadCount,
        "isLike": card.isLike,
        "isSignIn": card.isSignIn,
        "contSignNum": card.contSignNum,
        "intro": card.intro,
        "curScore": card.curScore,
        "levelupScore": card.levelupScore,
      ]
      if card.levelId > 0 { cardSpec["levelId"] = card.levelId }
      spec["card"] = cardSpec
    }
    if let label = selectedClassifyLabel { spec["classifyLabel"] = label }
    return spec
  }

  var selectedClassifyLabel: String? {
    guard let classifyId else { return nil }
    return classifies.first { $0.id == classifyId }?.name
  }

  /// 吧名片状态变化（关注/签到/等级）：只刷页头，不动列表行。
  func updateHeader() {
    let spec = headerSpec()
    pagingHeader?.update(spec: spec)
    stateHeader?.update(spec: spec)
    // 页头高可能随字段变化（会员数/等级文案/等级徽章），重新量一次。
    lastPagingHeaderHeight = -1
    view.setNeedsLayout()
    refreshMoreMenu()
  }
}
