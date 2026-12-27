import Foundation
import SwiftProtobuf

// MARK: - 板块模型（F-A：服务端下发板块）

/// 板块种类。`hot/latest/good` 是回退三档（服务端不下发 navTab 时使用），
/// `server` 表示服务端下发的板块（携带 tabID/tabType，走 GeneralTabList）。
enum TiebaForumBoardKind: String, Sendable, Equatable, Codable {
  case hot
  case latest
  case good
  case server
}

/// 板块内的二级标签（FrsTabInfo.subTabList）。当前只做数据层保留，
/// 呈现层仍是「一级板块胶囊 + 该板块列表」，二级标签待后续接（报告已注明）。
struct TiebaForumSubTab: Sendable, Equatable, Codable {
  let id: Int32
  let title: String
}

/// 板块列表的取数通道。
enum TiebaForumBoardEndpoint: Sendable, Equatable, Codable {
  /// 标准列表：走 `/c/f/frs/page`（与改造前完全一致的三档语义）。
  case frsPage(sortType: Int32, isGood: Bool)
  /// 服务端板块：走 `/c/f/frs/generalTabList`（携带 tabID/tabType/isGeneralTab）。
  case generalTab(tabID: Int32, tabType: Int32, isGeneralTab: Bool, tabName: String, sortType: Int32)
}

/// 吧页一个吸顶板块。
struct TiebaForumBoard: Sendable, Equatable, Codable {
  /// 稳定身份（切板块时用于定位列表实例、滚动隔离）。
  let id: String
  let title: String
  let kind: TiebaForumBoardKind
  let endpoint: TiebaForumBoardEndpoint
  /// 服务端标记的默认板块（is_default）。
  let isDefault: Bool
  /// 是否服务端下发（false = 本地回退三档）。
  let isServerBoard: Bool
  let subTabs: [TiebaForumSubTab]

  var isGood: Bool {
    if case .frsPage(_, let isGood) = endpoint { return isGood }
    return false
  }

  /// 精品档才需要「分类」筛选。
  var supportsClassify: Bool { kind == .good }
}

// MARK: - 板块解析（FrsPage.nav_tab_info / frs_tab_info → 板块）

enum TiebaForumBoards {
  /// 服务端没有下发板块时可用的回退三档（与改造前「热门/最新/精品」逐字一致）。
  static let fallback: [TiebaForumBoard] = [
    TiebaForumBoard(
      id: "fallback:hot",
      title: "热门",
      kind: .hot,
      endpoint: .frsPage(sortType: -1, isGood: false),
      isDefault: true,
      isServerBoard: false,
      subTabs: []
    ),
    TiebaForumBoard(
      id: "fallback:latest",
      title: "最新",
      kind: .latest,
      endpoint: .frsPage(sortType: 0, isGood: false),
      isDefault: false,
      isServerBoard: false,
      subTabs: []
    ),
    TiebaForumBoard(
      id: "fallback:good",
      title: "精品",
      kind: .good,
      endpoint: .frsPage(sortType: -1, isGood: true),
      isDefault: false,
      isServerBoard: false,
      subTabs: []
    ),
  ]

  /// 从版块页响应解析板块。优先 `nav_tab_info.tab`，其次 `.head`/`.menu`，
  /// 最后 `frs_tab_info`；全部为空返回 nil → 调用方回退三档。
  static func resolve(
    navTabInfo: Tieba_FrsPage_NavTabInfo,
    frsTabInfo: [Tieba_FrsTabInfo]
  ) -> [TiebaForumBoard]? {
    var seeds = navTabInfo.tab
    if seeds.isEmpty { seeds = navTabInfo.head }
    if seeds.isEmpty { seeds = navTabInfo.menu }
    if seeds.isEmpty { seeds = frsTabInfo }
    guard !seeds.isEmpty else { return nil }

    var seen = Set<String>()
    var boards: [TiebaForumBoard] = []
    for tab in seeds {
      guard let board = makeBoard(from: tab) else { continue }
      if seen.insert(board.id).inserted { boards.append(board) }
    }
    // 只认出一两个板块时也不丢：服务端说了算。
    return boards.isEmpty ? nil : boards
  }

  private static func makeBoard(from tab: Tieba_FrsTabInfo) -> TiebaForumBoard? {
    let title = firstNonEmpty(tab.tabName, tab.tabTitle, tab.tabCode)
    guard !title.isEmpty else { return nil }

    let subTabs = tab.subTabList.compactMap { item -> TiebaForumSubTab? in
      let name = item.className.tiebaWithoutReplacementCharacters
        .trimmingCharacters(in: .whitespacesAndNewlines)
      guard !name.isEmpty else { return nil }
      return TiebaForumSubTab(id: item.classID, title: name)
    }

    let tabID = tab.tabID
    let isGeneral = tab.isGeneralTab == 1
    let id: String
    if !tab.tabCode.isEmpty {
      id = "code:\(tab.tabCode)"
    } else if tabID != 0 {
      id = "tab:\(tabID)"
    } else {
      id = "name:\(title)"
    }

    // 非通用板块（is_general_tab == 0）不能一律按标题压成标准三档：
    //  - 已识别的标准档（热门/最新/精品…）走 frs/page（这类即使带非 0 tab_id，
    //    实测「最新」tabID=1/tabType=14 走 generalTabList 也会返回空 general_list）；
    //  - 未识别但带专用 tab_id 的非通用板块（如「吧主推荐」）保留自己的
    //    generalTabList 通道，不能因为标题里含「推荐」就误映射成热门；
    //  - 只有 tab_id == 0 且无法识别标题时才退回标准列表语义（frsPage 没有 tab_id）。
    if !isGeneral {
      if let endpoint = standardEndpoint(for: title, sortMenu: tab.sortMenu) {
        return TiebaForumBoard(
          id: id,
          title: title,
          kind: kind(for: endpoint),
          endpoint: endpoint,
          isDefault: tab.isDefault == 1,
          isServerBoard: true,
          subTabs: subTabs
        )
      }
      if tabID == 0 {
        let endpoint = sortMenuEndpoint(tab.sortMenu)
        return TiebaForumBoard(
          id: id,
          title: title,
          kind: kind(for: endpoint),
          endpoint: endpoint,
          isDefault: tab.isDefault == 1,
          isServerBoard: true,
          subTabs: subTabs
        )
      }
    }

    let sortType = tab.sortMenu.first?.sourceID ?? 0
    return TiebaForumBoard(
      id: id,
      title: title,
      kind: .server,
      endpoint: .generalTab(
        tabID: tabID,
        tabType: tab.tabType,
        isGeneralTab: isGeneral,
        tabName: title,
        sortType: sortType
      ),
      isDefault: tab.isDefault == 1,
      isServerBoard: true,
      subTabs: subTabs
    )
  }

  /// 服务端板块标题 → 标准列表语义（热门/最新/精品）。只认明确的标准档标题，
  /// 未知标题返回 nil（交给调用方决定走 generalTabList 还是 sortMenu 兜底）。
  /// 注意「吧主推荐」这类带前缀的板块名不能因含「推荐」被误判成热门。
  private static func standardEndpoint(
    for title: String,
    sortMenu: [Tieba_SortButton]
  ) -> TiebaForumBoardEndpoint? {
    let normalized = title.trimmingCharacters(in: .whitespacesAndNewlines)
    if normalized.contains("精品") || normalized.contains("精华") {
      return .frsPage(sortType: -1, isGood: true)
    }
    if normalized.contains("最新") || normalized.contains("发帖") {
      return .frsPage(sortType: 0, isGood: false)
    }
    if normalized.hasPrefix("热门") || normalized.hasPrefix("推荐")
      || normalized.hasPrefix("默认")
    {
      return .frsPage(sortType: -1, isGood: false)
    }
    return nil
  }

  /// 无法识别标题时的标准列表兜底：保留服务端 sort_menu 的 sourceID 语义。
  private static func sortMenuEndpoint(_ sortMenu: [Tieba_SortButton]) -> TiebaForumBoardEndpoint {
    if let sourceID = sortMenu.first?.sourceID {
      return .frsPage(sortType: sourceID, isGood: false)
    }
    return .frsPage(sortType: -1, isGood: false)
  }

  private static func kind(for endpoint: TiebaForumBoardEndpoint) -> TiebaForumBoardKind {
    switch endpoint {
    case .frsPage(let sortType, let isGood):
      if isGood { return .good }
      return sortType == 0 ? .latest : .hot
    case .generalTab:
      return .server
    }
  }

  /// 吧页 link 里的板块名/子标签：清掉损坏字符并把纯空白项当成缺失。
  private static func firstNonEmpty(_ values: String...) -> String {
    for value in values {
      let trimmed = value.tiebaWithoutReplacementCharacters
        .trimmingCharacters(in: .whitespacesAndNewlines)
      if !trimmed.isEmpty { return trimmed }
    }
    return ""
  }

  // MARK: - 元数据增量更新 / 首屏合并请求判定（纯逻辑，便于回归）

  /// 冷启动合并请求（标准 frs/page：第 1 页、sortType=-1、非精品、无分类）能否
  /// 直接作为该板块的第 1 页。只有标准「热门」语义等价才允许；最新/精品/服务端
  /// generalTab 板块必须走各自原请求，绝不能把热门结果错播到别的板块。
  static func acceptsStandardFirstPage(_ board: TiebaForumBoard) -> Bool {
    guard board.kind == .hot, !board.supportsClassify else { return false }
    if case .frsPage(let sortType, let isGood) = board.endpoint {
      return sortType == -1 && !isGood
    }
    return false
  }

  /// 元数据刷新后的板块表是否与当前板块表结构等价（同 key / 标题 / endpoint / kind）。
  /// 等价时只原地更新 card/classifies/默认态，不重建分页容器、不重置分页与驱动。
  /// isDefault 与 subTabs 属于可原地替换的元数据，不参与结构等价判定。
  static func sameStructure(_ lhs: [TiebaForumBoard], _ rhs: [TiebaForumBoard]) -> Bool {
    guard lhs.count == rhs.count else { return false }
    for (a, b) in zip(lhs, rhs) {
      guard a.id == b.id, a.title == b.title, a.endpoint == b.endpoint, a.kind == b.kind else {
        return false
      }
    }
    return true
  }

  /// 结构变化时把新板块映射回可复用内容的旧板块下标（新下标 → 旧下标）。
  /// 优先「同 id + 同 endpoint」；其次本地回退档与服务端标准档同语义时复用
  /// （例如回退「热门」升级为服务端下发的热门板块，内容语义一致）。
  static func contentMapping(
    from oldBoards: [TiebaForumBoard],
    to newBoards: [TiebaForumBoard]
  ) -> [Int?] {
    var mapping = [Int?](repeating: nil, count: newBoards.count)
    var used = Set<Int>()
    for (newIndex, newBoard) in newBoards.enumerated() {
      if let oldIndex = oldBoards.indices.first(where: {
        !used.contains($0)
          && oldBoards[$0].id == newBoard.id
          && oldBoards[$0].endpoint == newBoard.endpoint
      }) {
        mapping[newIndex] = oldIndex
        used.insert(oldIndex)
      }
    }
    for (newIndex, newBoard) in newBoards.enumerated() where mapping[newIndex] == nil {
      if let oldIndex = oldBoards.indices.first(where: {
        !used.contains($0)
          && !oldBoards[$0].isServerBoard
          && oldBoards[$0].endpoint == newBoard.endpoint
          && oldBoards[$0].kind == newBoard.kind
      }) {
        mapping[newIndex] = oldIndex
        used.insert(oldIndex)
      }
    }
    return mapping
  }

  /// 结构变化后的选中板块：优先保留当前板块（同 id+endpoint，其次同 id），
  /// 否则落回新默认板块 / 0 号，保证 currentTab 始终有效。
  static func preservedSelectionIndex(
    oldBoards: [TiebaForumBoard],
    currentIndex: Int,
    newBoards: [TiebaForumBoard],
    serverResolved: Bool
  ) -> Int {
    guard !newBoards.isEmpty else { return 0 }
    if oldBoards.indices.contains(currentIndex) {
      let current = oldBoards[currentIndex]
      if let index = newBoards.firstIndex(where: {
        $0.id == current.id && $0.endpoint == current.endpoint
      }) {
        return index
      }
      if let index = newBoards.firstIndex(where: { $0.id == current.id }) {
        return index
      }
      if !current.isServerBoard,
         let index = newBoards.firstIndex(where: {
           $0.endpoint == current.endpoint && $0.kind == current.kind
         })
      {
        return index
      }
    }
    if serverResolved, let index = newBoards.firstIndex(where: { $0.isDefault }) {
      return index
    }
    return 0
  }
}

// MARK: - 板块取数（bootstrap + 分页）

/// 首屏 bootstrap 产物：板块表 + 吧名片 + 精品分类（一次 frs/page 请求拿齐）。
struct TiebaForumBoardBootstrap: Sendable {
  let boards: [TiebaForumBoard]
  let card: TiebaForumCard?
  let classifies: [TiebaForumClassify]
  /// true = boards 来自服务端 navTabInfo/frsTabInfo（可缓存）；false = 本地回退三档。
  let serverResolved: Bool
  /// 冷启动合并请求（mode = .firstPageSeed）随元数据一起带回的标准默认板块第 1 页。
  /// 仅当 serverResolved 且默认板块通过 `TiebaForumBoards.acceptsStandardFirstPage`
  /// 校验时由页面播种到对应板块；否则忽略并走普通 load。
  var needsMetadataRefresh = false
  let firstPage: TiebaForumFeedPage?

  init(
    boards: [TiebaForumBoard],
    card: TiebaForumCard?,
    classifies: [TiebaForumClassify],
    serverResolved: Bool = true,
    firstPage: TiebaForumFeedPage? = nil
  ) {
    self.boards = boards
    self.card = card
    self.classifies = classifies
    self.serverResolved = serverResolved
    self.firstPage = firstPage
  }
}

/// 吧页元数据 bootstrap 的请求策略。
enum TiebaForumBootstrapMode: Sendable, Equatable {
  /// 只取元数据（rn=1）：resolveForumId / 等级成长复核等轻量入口。
  case metadataOnly
  /// 冷启动未命中元数据缓存：标准第 1 页请求体，一并解出默认板块首屏并写入首页缓存。
  case firstPageSeed
  /// 缓存命中后的后台元数据重验：请求体/合并键与标准首页一致（可与首页/SWR 请求
  /// 在传输层合并），但只消费元数据——不返回 firstPage、不写首页缓存，也不触碰已展示内容。
  case metadataRefresh
}

enum TiebaForumBoardAPI {
  private static let bootstrapCacheTTL: TimeInterval = 24 * 60 * 60

  private struct CachedBootstrapPayload: Codable, Sendable {
    var boards: [TiebaForumBoard]
    var card: TiebaForumCard?
    var classifies: [TiebaForumClassify]
  }

  private static func bootstrapCacheScope(for forumName: String) -> TiebaPageCacheScope {
    let key = "forum-bootstrap-v1\u{1F}" + encodedForumName(forumName)
    return TiebaPageCache.scope(kind: .forum, pageKey: key)
  }

  /// 仅知吧名时解析吧 ID：深链子页（吧规/吧务/吧资料/成员）不带 forumId 参数时
  /// 用吧页同一份 bootstrap（先缓存后网络）取回真实 forum.id，避免「缺少吧 ID」。
  static func resolveForumId(forumName: String) async throws -> String {
    let name = forumName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty else { return "" }
    if let cached = await cachedBootstrap(forumName: name),
      let id = cached.card?.forumId, !id.isEmpty
    {
      return id
    }
    let fetched = try await bootstrap(forumName: name, mode: .metadataOnly)
    return fetched.card?.forumId ?? ""
  }

  /// 缓存命中：同一账号 + 同一吧 24h 内直接还原板块/吧名片/分类，重进吧页只拉第 1 页。
  static func cachedBootstrap(forumName: String) async -> TiebaForumBoardBootstrap? {
    let scope = bootstrapCacheScope(for: forumName)
    guard TiebaPageCache.isScopeCurrent(scope) else { return nil }
    let entry = await TiebaPageCache.shared.load(
      scope: scope,
      maxStale: bootstrapCacheTTL
    )
    guard let entry, TiebaPageCache.isScopeCurrent(scope) else { return nil }
    let payload = await Task.detached(priority: .utility) { () -> CachedBootstrapPayload? in
      try? JSONDecoder().decode(CachedBootstrapPayload.self, from: entry.payload)
    }.value
    guard let payload, !payload.boards.isEmpty, TiebaPageCache.isScopeCurrent(scope) else {
      return nil
    }
    var card = payload.card
    // 写接口凭据（tbs）不落缓存、不复用；跨天的签到态也不可信（否则会挡住今天签到）。
    card?.tbs = ""
    let fetchedToday = Calendar.current.isDateInToday(
      Date(timeIntervalSince1970: Double(entry.fetchedAt) / 1000)
    )
    if !fetchedToday {
      card?.isSignIn = false
      card?.contSignNum = 0
    }
    var cached = TiebaForumBoardBootstrap(
      boards: payload.boards,
      card: card,
      classifies: payload.classifies,
      serverResolved: true
    )
    cached.needsMetadataRefresh = !fetchedToday || !entry.isFresh()
    return cached
  }

  private static func storeBootstrapCache(
    _ bootstrap: TiebaForumBoardBootstrap,
    scope: TiebaPageCacheScope
  ) {
    guard bootstrap.serverResolved, !bootstrap.boards.isEmpty else { return }
    guard TiebaPageCache.isScopeCurrent(scope) else { return }
    // 缓存只存板块元数据/名片展示字段：tbs 是写接口凭据，不落盘。
    var card = bootstrap.card
    card?.tbs = ""
    let payload = CachedBootstrapPayload(
      boards: bootstrap.boards,
      card: card,
      classifies: bootstrap.classifies
    )
    guard let data = try? JSONEncoder().encode(payload) else { return }
    TiebaPageCache.shared.storeInBackground(scope: scope, payload: data, ttl: bootstrapCacheTTL)
  }

  /// 吧页首屏/元数据：frs/page 同时拿 nav_tab_info（+吧名片/分类），按 mode 决定
  /// 是否同时携带默认板块第一页（冷启动合并请求）或仅元数据（rn=1 / 后台重验）。
  /// 带 7s 总超时（withThrowingTaskGroup 竞速，超时取消在途请求），避免弱网把
  /// 首屏骨架挂到 15s+；失败由调用方静默回退三档。
  static func bootstrap(
    forumName: String,
    timeout: TimeInterval = 7,
    mode: TiebaForumBootstrapMode = .firstPageSeed
  ) async throws -> TiebaForumBoardBootstrap {
    // 账号作用域在发请求前固定：回包落地前若已切号，旧账号响应不得写入新账号缓存。
    let cacheScope = bootstrapCacheScope(for: forumName)
    let result = try await withThrowingTaskGroup(of: TiebaForumBoardBootstrap.self) { group in
      group.addTask {
        try await TiebaHttpClient.withReadBudget(seconds: timeout) {
          try await fetchBootstrap(forumName: forumName, mode: mode)
        }
      }
      group.addTask {
        try await Task.sleep(
          nanoseconds: UInt64(max(timeout, 0) * 1_000_000_000)
        )
        throw URLError(.timedOut)
      }
      defer { group.cancelAll() }
      guard let first = try await group.next() else {
        throw TiebaForumAPIError.invalidResponse
      }
      return first
    }
    try Task.checkCancellation()
    if TiebaPageCache.isScopeCurrent(cacheScope) {
      storeBootstrapCache(result, scope: cacheScope)
    }
    return result
  }

  private static func fetchBootstrap(
    forumName: String,
    mode: TiebaForumBootstrapMode
  ) async throws -> TiebaForumBoardBootstrap {
    let encodedKw = encodedForumName(forumName)
    let accountKey = TiebaPageCache.currentAccountKey()
    // .firstPageSeed 与 .metadataRefresh 都发标准默认板块第 1 页请求体：
    // 前者解码并播种首屏；后者只取元数据，但可与同语义首页/SWR 请求在传输层合并。
    let usesStandardPageRequest = mode != .metadataOnly
    let coalescingKey = usesStandardPageRequest
      ? "forumpage|\(accountKey)|\(encodedKw)|1|-1|all|"
      : "forumboards|\(accountKey)|\(encodedKw)"
    let feedScope = TiebaForumFeedAPI.cacheScope(
      forumName: forumName,
      page: 1,
      sortType: -1,
      isGood: false,
      classifyId: nil,
      accountKey: accountKey
    )
    let data = try await TiebaForumAPI.protoPost(
      path: "/c/f/frs/page",
      cmd: "301001&format=protobuf",
      extraHeaders: ["forum_name": encodedKw],
      clientVersion: TiebaForumAPI.forumListClientVersion,
      coalescingKey: coalescingKey
    ) { common in
      var request = Tieba_FrsPage_FrsPageRequestData()
      request.common = common
      request.kw = encodedKw
      request.pn = 1
      // 合并首屏请求沿用标准第 1 页的 rn/rnNeed（45/30）才对得上默认板块语义；
      // metadataOnly 仍压到 1，只拿板块/吧名片/分类。
      request.rn = usesStandardPageRequest ? 45 : 1
      request.rnNeed = usesStandardPageRequest ? 30 : 1
      request.qType = 2
      request.sortType = -1
      request.stType = "recom_flist"
      request.withGroup = 1
      request.loadType = 1
      request.isGood = 0
      request.scrW = 1170
      request.scrH = 2532
      request.scrDip = 3
      request.callFrom = 0
      var wrapper = Tieba_FrsPage_FrsPageRequest()
      wrapper.data = request
      return wrapper
    }

    let decoded = try await TiebaForumAPI.decodeRead(
      priority: mode == .firstPageSeed ? .userInitiated : .utility
    ) { () -> (boards: [TiebaForumBoard]?, page: TiebaForumFeedPage, firstPage: TiebaForumFeedPage?) in
      let decoded = try TiebaForumAPI.decodeFrsPageTyped(
        data: data, page: 1, forumName: forumName
      )
      switch mode {
      case .firstPageSeed:
        // 只在冷启动合并请求里播种并写首页缓存；card 同步走关注缓存兜底，和首页解码一致。
        try TiebaHttpClient.checkReadBudget()
        let page = TiebaForumFeedAPI.adoptBootstrapFirstPage(
          data: data,
          decoded: decoded,
          scope: feedScope
        )
        return (decoded.boards, page, page)
      case .metadataRefresh, .metadataOnly:
        // 后台重验只消费元数据，不返回 firstPage、不写首页缓存（避免与 SWR 回源竞态）。
        let page = TiebaForumFeedAPI.normalizedPage(from: decoded)
        return (decoded.boards, page, nil)
      }
    }
    return TiebaForumBoardBootstrap(
      boards: decoded.boards ?? TiebaForumBoards.fallback,
      card: decoded.page.card,
      classifies: decoded.page.classifies,
      serverResolved: decoded.boards != nil,
      firstPage: decoded.firstPage
    )
  }

  /// 单板块分页请求。标准档复用 `TiebaForumFeedAPI.page`（含 SWR 缓存）；
  /// 服务端板块走 generalTabList。
  static func page(
    board: TiebaForumBoard,
    forumName: String,
    forumId: String,
    page: Int,
    classifyId: String? = nil,
    preferCache: Bool = true,
    sortOverride: Int? = nil
  ) async throws -> TiebaForumFeedPage {
    return try await TiebaHttpClient.withReadBudget(seconds: 20) {
      switch board.endpoint {
      case .frsPage(let sortType, let isGood):
        return try await TiebaForumFeedAPI.page(
          forumName: forumName,
          page: page,
          sortType: sortOverride ?? Int(sortType),
          isGood: isGood,
          classifyId: classifyId,
          preferCache: preferCache
        )
      case .generalTab(let tabID, let tabType, let isGeneralTab, let tabName, let sortType):
        let effectiveSort = sortOverride.map { Int32(clamping: $0) } ?? sortType
        let result = try await generalTabPage(
          forumName: forumName,
          forumId: forumId,
          tabID: tabID,
          tabType: tabType,
          isGeneralTab: isGeneralTab,
          tabName: tabName,
          sortType: effectiveSort,
          page: page
        )
        if page == 1 {
          // 服务端板块偶发返回空 general_list（tab 已下线/协议版本不匹配）：仅首屏退回
          // 标准列表语义（frs/page），保留 sortType 原义（不把 0 改成 -1），保证吧页首屏
          // 永远有内容，不至于整屏空白。
          if result.threads.isEmpty, result.card == nil {
            return try await TiebaForumFeedAPI.page(
              forumName: forumName,
              page: 1,
              sortType: Int(effectiveSort),
              isGood: false,
              classifyId: nil,
              preferCache: preferCache
            )
          }
          return result
        }
        // 翻页绝不回退到 frs/page（分页语义不同，会重复/错位）；空页直接收口
        // hasMore，避免触底无限循环请求同一页。
        if result.threads.isEmpty {
          var stopped = result
          stopped.hasMore = false
          return stopped
        }
        return result
      }
    }
  }

  // MARK: generalTabList（cmd 309622）

  private static func generalTabPage(
    forumName: String,
    forumId: String,
    tabID: Int32,
    tabType: Int32,
    isGeneralTab: Bool,
    tabName: String,
    sortType: Int32,
    page: Int
  ) async throws -> TiebaForumFeedPage {
    let encodedKw = encodedForumName(forumName)
    let data = try await TiebaForumAPI.protoPost(
      path: "/c/f/frs/generalTabList",
      cmd: "309622&format=protobuf",
      extraHeaders: ["forum_name": encodedKw],
      clientVersion: TiebaForumAPI.forumListClientVersion,
      coalescingKey: "forumtab|\(TiebaPageCache.currentAccountKey())|\(encodedKw)|\(tabID)|\(sortType)|\(page)"
    ) { common in
      var request = Tieba_GeneralTabList_GeneralTabListRequestData()
      request.common = common
      request.forumID = Int64(forumId.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
      request.tabID = tabID
      request.tabType = tabType
      request.isGeneralTab = isGeneralTab ? 1 : 0
      request.tabName = tabName
      request.sortType = sortType
      request.pn = Int32(clamping: max(page, 1))
      request.rn = page == 1 ? 45 : 90
      request.isDefaultNavtab = tabID == 0 && isGeneralTab ? 1 : 0
      request.scrW = 1170
      request.scrH = 2532
      request.scrDip = 3
      var wrapper = Tieba_GeneralTabList_GeneralTabListRequest()
      wrapper.data = request
      return wrapper
    }

    // 解码 + 强类型映射下放后台：服务端板块首屏 45 条（翻页 90 条）帖子，
    // 在调用方（吧页主线程 Task）同步解会卡住首屏。
    return try await TiebaForumAPI.decodeRead { () throws -> TiebaForumFeedPage in
      let response = try Tieba_GeneralTabList_GeneralTabListResponse(serializedBytes: data)
      if response.error.errorCode != 0 {
        throw TiebaForumAPIError.api(
          code: response.error.errorCode,
          message: response.error.errorMsg
        )
      }
      guard response.hasData else { return TiebaForumFeedPage() }
      let payload = response.data

      // 纯强类型直解（零 [String: Any]）：直接构造 TiebaTypedFeedItem 并用 user_list 补齐作者信息。
      var users: [String: Tieba_User] = [:]
      users.reserveCapacity(payload.userList.count)
      for user in payload.userList where user.id != 0 {
        users[String(user.id)] = user
      }
      var items: [TiebaTypedFeedItem] = []
      items.reserveCapacity(payload.generalList.count)
      for thread in payload.generalList {
        try TiebaHttpClient.checkReadBudget()
        guard !thread.hasAlaInfo else { continue }
        var item = TiebaFeedDirectDecoder.typedThread(thread)
        guard !item.id.isEmpty || !item.title.isEmpty else { continue }
        if item.forumName.isEmpty { item.forumName = forumName }
        if let user = users[item.authorId] {
          if item.authorName.isEmpty { item.authorName = user.name }
          if item.authorNameShow.isEmpty {
            item.authorNameShow = user.nameShow.isEmpty ? user.name : user.nameShow
          }
          if item.authorPortrait.isEmpty { item.authorPortrait = user.portrait }
          if item.authorLevelId == 0, user.levelID != 0 {
            item.authorLevelId = Double(user.levelID)
          }
        }
        items.append(item)
      }

      var result = TiebaForumFeedPage()
      result.threads = items
      // 空页（尤其翻页）不再声称还有更多，防触底循环请求。
      result.hasMore = payload.hasMore_p > 0 && (page == 1 || !items.isEmpty)
      return result
    }
  }

  private static func encodedForumName(_ value: String) -> String {
    let allowed = CharacterSet(
      charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()"
    )
    return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
  }
}
