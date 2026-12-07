import Foundation
import SwiftProtobuf

// MARK: - 板块模型（F-A：服务端下发板块）

/// 板块种类。`hot/latest/good` 是回退三档（服务端不下发 navTab 时使用），
/// `server` 表示服务端下发的板块（携带 tabID/tabType，走 GeneralTabList）。
enum TiebaForumBoardKind: String, Sendable, Equatable {
  case hot
  case latest
  case good
  case server
}

/// 板块内的二级标签（FrsTabInfo.subTabList）。当前只做数据层保留，
/// 呈现层仍是「一级板块胶囊 + 该板块列表」，二级标签待后续接（报告已注明）。
struct TiebaForumSubTab: Sendable, Equatable {
  let id: Int32
  let title: String
}

/// 板块列表的取数通道。
enum TiebaForumBoardEndpoint: Sendable, Equatable {
  /// 标准列表：走 `/c/f/frs/page`（与改造前完全一致的三档语义）。
  case frsPage(sortType: Int32, isGood: Bool)
  /// 服务端板块：走 `/c/f/frs/generalTabList`（携带 tabID/tabType/isGeneralTab）。
  case generalTab(tabID: Int32, tabType: Int32, isGeneralTab: Bool, tabName: String, sortType: Int32)
}

/// 吧页一个吸顶板块。
struct TiebaForumBoard: Sendable, Equatable {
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
      let name = item.className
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

    // tabID == 0 且不是通用板块：服务端没有给专用通道，按标题映射回标准三档语义
    // （frs/page 请求体没有 tab_id 字段，只能靠 sortType/isGood 表达，报告已注明降级）。
    if tabID == 0 && !isGeneral {
      let endpoint = standardEndpoint(for: title, sortMenu: tab.sortMenu)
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

  /// 服务端板块标题 → 标准列表语义（热门/最新/精品）。未知标题按默认列表处理。
  private static func standardEndpoint(
    for title: String,
    sortMenu: [Tieba_SortButton]
  ) -> TiebaForumBoardEndpoint {
    if title.contains("精品") || title.contains("精华") {
      return .frsPage(sortType: -1, isGood: true)
    }
    if title.contains("最新") || title.contains("发帖") {
      return .frsPage(sortType: 0, isGood: false)
    }
    if title.contains("热门") || title.contains("推荐") || title.contains("默认") {
      return .frsPage(sortType: -1, isGood: false)
    }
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

  private static func firstNonEmpty(_ values: String...) -> String {
    for value in values where !value.isEmpty { return value }
    return ""
  }
}

// MARK: - 板块取数（bootstrap + 分页）

/// 首屏 bootstrap 产物：板块表 + 吧名片 + 精品分类（一次 frs/page 请求拿齐）。
struct TiebaForumBoardBootstrap: Sendable {
  let boards: [TiebaForumBoard]
  let card: TiebaForumCard?
  let classifies: [TiebaForumClassify]
}

enum TiebaForumBoardAPI {
  /// 吧页首屏：frs/page 拿 nav_tab_info（+吧名片/分类）。`rn` 压到 1 —— 只要 tab 元数据。
  static func bootstrap(forumName: String) async throws -> TiebaForumBoardBootstrap {
    let encodedKw = encodedForumName(forumName)
    let data = try await TiebaForumAPI.protoPost(
      path: "/c/f/frs/page",
      cmd: "301001&format=protobuf",
      extraHeaders: ["forum_name": encodedKw],
      clientVersion: TiebaForumAPI.forumListClientVersion,
      coalescingKey: "forumboards|\(encodedKw)"
    ) { common in
      var request = Tieba_FrsPage_FrsPageRequestData()
      request.common = common
      request.kw = encodedKw
      request.pn = 1
      request.rn = 1
      request.rnNeed = 1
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

    let decoded = try TiebaForumAPI.decodeFrsPageTyped(data: data, page: 1, forumName: forumName)
    return TiebaForumBoardBootstrap(
      boards: decoded.boards ?? TiebaForumBoards.fallback,
      card: decoded.page.card,
      classifies: decoded.page.classifies
    )
  }

  /// 单板块分页请求。标准档复用 `TiebaForumFeedAPI.page`（含 SWR 缓存）；
  /// 服务端板块走 generalTabList。
  static func page(
    board: TiebaForumBoard,
    forumName: String,
    forumId: String,
    page: Int
  ) async throws -> TiebaForumFeedPage {
    switch board.endpoint {
    case .frsPage(let sortType, let isGood):
      return try await TiebaForumFeedAPI.page(
        forumName: forumName,
        page: page,
        sortType: Int(sortType),
        isGood: isGood,
        classifyId: nil
      )
    case .generalTab(let tabID, let tabType, let isGeneralTab, let tabName, let sortType):
      return try await generalTabPage(
        forumName: forumName,
        forumId: forumId,
        tabID: tabID,
        tabType: tabType,
        isGeneralTab: isGeneralTab,
        tabName: tabName,
        sortType: sortType,
        page: page
      )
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
      coalescingKey: "forumtab|\(encodedKw)|\(tabID)|\(sortType)|\(page)"
    ) { common in
      var request = Tieba_GeneralTabList_GeneralTabListRequestData()
      request.common = common
      request.forumID = Int64(forumId) ?? 0
      request.tabID = tabID
      request.tabType = tabType
      request.isGeneralTab = isGeneralTab ? 1 : 0
      request.tabName = tabName
      request.sortType = sortType
      request.pn = Int32(page)
      request.rn = page == 1 ? 45 : 90
      request.isDefaultNavtab = tabID == 0 && isGeneralTab ? 1 : 0
      request.scrW = 1170
      request.scrH = 2532
      request.scrDip = 3
      var wrapper = Tieba_GeneralTabList_GeneralTabListRequest()
      wrapper.data = request
      return wrapper
    }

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
    result.hasMore = payload.hasMore_p > 0
    return result
  }

  private static func encodedForumName(_ value: String) -> String {
    let allowed = CharacterSet(
      charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()"
    )
    return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
  }
}
