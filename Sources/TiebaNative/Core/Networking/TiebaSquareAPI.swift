// F-D · 贴吧广场找吧 + 全站签到榜
//
// 两个端点：
//   ① get_square_forums（app proto 通道，cmd=309653，path /c/f/forum/getForumSquare）
//      —— 本仓 Proto/Generated 没有 GetForumSquare 的 wrapper pb，走 TiebaProtoChannel
//      手工 wire 编码（字段号来自 aiotieba protocols/get_square_forums.proto）。
//   ② get_rank_forums（web HTML，GET /sign/index）—— 页面是 GBK 编码的签到排行榜，
//      每页 20 行，解析 table 里的 tr.j_rank_row。
//
// 参考：aiotieba src/aiotieba/api/get_square_forums.py、get_rank_forums.py。
import Foundation

/// 广场找吧 / 签到榜的本地错误（api 层错误仍用 TiebaForumAPIError.api）。
enum TiebaSquareAPIError: LocalizedError {
  case emptyForumName
  case http(Int)
  case invalidResponse
  case invalidTextEncoding

  var errorDescription: String? {
    switch self {
    case .emptyForumName: return "榜单需要吧名（用于确定榜单目录）"
    case .http(let status): return "签到榜请求失败（HTTP \(status)）"
    case .invalidResponse: return "签到榜页面解析失败"
    case .invalidTextEncoding: return "签到榜页面编码无法识别"
    }
  }
}

enum TiebaSquareAPI {
  /// 广场找吧条目（get_square_forums · RecommendForumInfo）。
  struct SquareForum: Sendable, Identifiable, Equatable {
    let forumId: Int64
    let name: String
    let isLiked: Bool
    let memberCount: Int
    let threadCount: Int

    var id: Int64 { forumId }
  }

  /// 广场找吧分页结果。
  struct SquareForumsPage: Sendable, Equatable {
    let items: [SquareForum]
    let hasMore: Bool
    let page: Int
    let totalPage: Int

    static let empty = SquareForumsPage(items: [], hasMore: false, page: 1, totalPage: 0)
  }

  /// 签到排行榜周期（aiotieba RankForumType，网页参数 type）。
  enum RankType: Int, Sendable, CaseIterable {
    case today = 0
    case yesterday = 1
    case weekly = 2
    case monthly = 3

    var title: String {
      switch self {
      case .today: return "今日"
      case .yesterday: return "昨日"
      case .weekly: return "本周"
      case .monthly: return "本月"
      }
    }
  }

  /// 全站签到榜条目（get_rank_forums · tr.j_rank_row）。
  struct RankForum: Sendable, Identifiable, Equatable {
    let rank: Int
    let name: String
    let signCount: Int
    let memberCount: Int
    /// 签到率（页面展示形如 "1.40%"，解析失败为 nil）。
    let signRate: Double?
    /// 是否有吧务（页面 td.forum_sign_manager 内第一个 div 的 class 不是 no_bawu）。
    let hasBawu: Bool

    var id: String { "\(rank)-\(name)" }
  }

  /// 签到排行榜分页结果。
  struct RankForumsPage: Sendable, Equatable {
    let items: [RankForum]
    let hasMore: Bool
    let page: Int
    let totalPage: Int

    static let empty = RankForumsPage(items: [], hasMore: false, page: 1, totalPage: 0)
  }

  // MARK: - 广场找吧（proto）

  /// 分类找吧列表。
  /// - Parameters:
  ///   - className: 分类名，空串表示「全部」。
  ///   - page: 从 1 开始。
  ///   - count: 每页条数（服务端通常上限 20~30）。
  static func squareForums(
    className: String = "",
    page: Int = 1,
    count: Int = 20
  ) async throws -> SquareForumsPage {
    let safePage = max(page, 1)
    let safeCount = min(max(count, 1), 50)
    let uid = TiebaBackgroundSnapshot.shared.uid
    let data = try await TiebaProtoChannel.post(
      path: "/c/f/forum/getForumSquare",
      cmd: "309653",
      coalescingKey: "square-forums|\(uid)|\(className.utf8.count):\(className)|\(safePage)|\(safeCount)"
    ) { common in
      var body: [UInt8] = []
      body += TiebaProtoWire.fieldString(2, className)
      body += TiebaProtoWire.fieldVarint(3, Int64(safePage))
      body += TiebaProtoWire.fieldVarint(4, Int64(safeCount))
      return TiebaProtoWire.requestEnvelope(common: common, body: body)
    }
    return try parseSquareResponse(data, requestedPage: safePage, requestedCount: safeCount)
  }

  private static func parseSquareResponse(
    _ data: Data,
    requestedPage: Int,
    requestedCount: Int
  ) throws -> SquareForumsPage {
    var outer = TiebaProtoReader(data)
    var forums: [SquareForum] = []
    var rawForumCount = 0
    var pageInfo: Tieba_Page?
    while let field = try outer.nextField() {
      switch (field.field, field.wire) {
      case (1, 2):
        try TiebaProtoChannel.throwIfError(try outer.readBytes())
      case (2, 2):
        let payload = try outer.readBytes()
        var inner = TiebaProtoReader(payload)
        while let innerField = try inner.nextField() {
          switch (innerField.field, innerField.wire) {
          case (2, 2):
            rawForumCount += 1
            if let forum = try parseSquareForum(try inner.readBytes()) {
              forums.append(forum)
            }
          case (3, 2):
            pageInfo = try Tieba_Page(serializedBytes: inner.readBytes())
          default:
            try inner.skip(wire: innerField.wire)
          }
        }
      default:
        try outer.skip(wire: field.wire)
      }
    }
    let parsedCurrent = pageInfo.map { Int($0.currentPage) } ?? 0
    let currentPage = parsedCurrent > 0 ? parsedCurrent : requestedPage
    let hasMore = pageInfo.map { $0.hasMore_p != 0 } ?? (rawForumCount >= requestedCount)
    return SquareForumsPage(
      items: forums,
      hasMore: hasMore,
      page: currentPage,
      totalPage: pageInfo.map { max(Int($0.totalPage), 0) } ?? 0
    )
  }

  /// 字段号来自 aiotieba protocols/get_square_forums.proto（RecommendForumInfo）：
  /// forum_id=2、forum_name=3、is_like=4、member_count=5、thread_count=6。
  private static func parseSquareForum(_ data: Data) throws -> SquareForum? {
    var rawForumId: UInt64 = 0
    var name = ""
    var isLiked = false
    var memberCount = 0
    var threadCount = 0
    var reader = TiebaProtoReader(data)
    while let field = try reader.nextField() {
      switch (field.field, field.wire) {
      case (2, 0): rawForumId = try reader.readUInt64()
      case (3, 2): name = try reader.readString()
      case (4, 0): isLiked = try reader.readUInt32() != 0
      case (5, 0):
        memberCount = max(Int(Int32(truncatingIfNeeded: try reader.readUInt32())), 0)
      case (6, 0):
        threadCount = max(Int(Int32(truncatingIfNeeded: try reader.readUInt32())), 0)
      default: try reader.skip(wire: field.wire)
      }
    }
    let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard rawForumId > 0, rawForumId <= UInt64(Int64.max), !trimmedName.isEmpty else {
      return nil
    }
    return SquareForum(
      forumId: Int64(rawForumId),
      name: trimmedName,
      isLiked: isLiked,
      memberCount: memberCount,
      threadCount: threadCount
    )
  }

  // MARK: - 全站签到榜（HTML）

  /// 全站签到排行榜。
  /// - Parameters:
  ///   - forumName: 用于确定榜单目录的吧名（页面以吧所属目录为单位排名）。
  ///   - type: 日/周/月榜。
  ///   - page: 从 1 开始，每页 20 条。
  static func rankForums(
    forumName: String,
    type: RankType = .weekly,
    page: Int = 1
  ) async throws -> RankForumsPage {
    let keyword = forumName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !keyword.isEmpty else { throw TiebaSquareAPIError.emptyForumName }
    let safePage = max(page, 1)
    var components = URLComponents()
    components.scheme = "https"
    components.host = "tieba.baidu.com"
    components.path = "/sign/index"
    components.queryItems = [
      URLQueryItem(name: "kw", value: keyword),
      URLQueryItem(name: "type", value: String(type.rawValue)),
      URLQueryItem(name: "pn", value: String(safePage)),
      URLQueryItem(name: "ie", value: "utf-8"),
    ]
    guard let url = components.string else { throw TiebaSquareAPIError.invalidResponse }
    var headers: [String: String] = [
      "User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1",
      "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
      "Accept-Language": "zh-CN,zh;q=0.9",
    ]
    // 榜单页无需登录即可看，但带上已登录 Cookie 能避免服务端给未登录页。
    let snapshot = TiebaBackgroundSnapshot.shared
    var cookies: [String] = []
    if !snapshot.bduss.isEmpty { cookies.append("BDUSS=\(snapshot.bduss)") }
    if !snapshot.stoken.isEmpty { cookies.append("STOKEN=\(snapshot.stoken)") }
    if !cookies.isEmpty {
      headers["Cookie"] = cookies.joined(separator: "; ")
    }
    headers[TiebaHttpClient.coalescingKeyHeader] =
      "square-rank|\(snapshot.uid)|\(keyword.utf8.count):\(keyword)|\(type.rawValue)|\(safePage)"
    let urlString = url
    let response = try await TiebaHttpClient.retryRead {
      let result = try await TiebaHttpClient.shared.send(
        urlString: urlString,
        method: "GET",
        headers: headers,
        body: nil,
        formParts: [],
        requestId: "native-square-rank-\(UUID().uuidString)",
        timeoutMs: 15000
      )
      guard (200..<300).contains(result.status) else {
        throw TiebaSquareAPIError.http(result.status)
      }
      return result
    }
    guard let html = decodeHTML(response.bodyData) else {
      throw TiebaSquareAPIError.invalidTextEncoding
    }
    return parseRankPage(html, requestedPage: safePage)
  }

  /// 签到榜页面声明 `<meta charset="gbk">`，实测为 GB18030 兼容编码；优先 UTF-8、回落 GB18030。
  private static func decodeHTML(_ data: Data) -> String? {
    if let text = String(data: data, encoding: .utf8) { return text }
    let cfEncoding = CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
    let nsEncoding = CFStringConvertEncodingToNSStringEncoding(cfEncoding)
    return String(data: data, encoding: String.Encoding(rawValue: nsEncoding))
  }

  /// 离线回归/单元测试入口：直接把页面 HTML 解析成榜单（不联网、不依赖登录态）。
  /// - Note: 页面是 GBK，通常应传 `parseRankForumsData` 让它走编码回退。
  static func parseRankForumsHTML(_ html: String, page: Int = 1) -> RankForumsPage {
    parseRankPage(html, requestedPage: page)
  }

  /// 离线回归/单元测试入口：从原始字节解码（GB18030 回退）并解析榜单。
  static func parseRankForumsData(_ data: Data, page: Int = 1) -> RankForumsPage? {
    guard let html = decodeHTML(data) else { return nil }
    return parseRankPage(html, requestedPage: page)
  }

  private static func parseRankPage(_ html: String, requestedPage: Int) -> RankForumsPage {
    // 分页信息：div.pagination 内 span.current=当前页，最后一个 a 的 pn= 是总页数。
    let pagination = slice(html, from: "<div class=\"pagination", to: "</div>") ?? html
    let parsedTotal = maxPaginationPage(in: pagination)
    let parsedCurrent = intValue(stripTags(
      slice(pagination, from: "<span class=\"current\"", to: "</span>") ?? ""
    )) ?? requestedPage
    let currentPage = max(parsedCurrent, 1)
    let totalPage = max(parsedTotal ?? currentPage, currentPage)

    // 逐行切分 tr.j_rank_row（每页 20 行）。
    var rows: [RankForum] = []
    var searchStart = html.startIndex
    while let marker = html.range(of: "<tr class=\"j_rank_row", range: searchStart..<html.endIndex) {
      guard let rowEnd = html.range(of: "</tr>", range: marker.upperBound..<html.endIndex) else { break }
      let row = String(html[marker.lowerBound..<rowEnd.upperBound])
      if let parsed = parseRankRow(row) {
        rows.append(parsed)
      }
      searchStart = rowEnd.upperBound
    }
    let hasMore = currentPage < totalPage
    return RankForumsPage(items: rows, hasMore: hasMore, page: currentPage, totalPage: totalPage)
  }

  private static func parseRankRow(_ row: String) -> RankForum? {
    guard let nameCell = slice(row, from: "<td class=\"forum_name\"", to: "</td>") else { return nil }
    let rawName = anchorText(nameCell) ?? stripTags(nameCell)
    let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty else { return nil }
    func cell(_ key: String) -> String {
      guard let raw = slice(row, from: "<td class=\"\(key)\"", to: "</td>"),
            let boundary = raw.firstIndex(of: ">") else { return "" }
      return stripTags(String(raw[raw.index(after: boundary)...])).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    // 页内行号和标签属性中的数字都不能作为名次。缺少关键数据的行不进入榜单。
    guard let rank = Int(cell("rank_index")), rank > 0,
          let signCount = intValue(cell("forum_sign_num")), signCount >= 0,
          let memberCount = intValue(cell("forum_member")), memberCount >= 0 else { return nil }
    let rateText = cell("forum_sign_rate")
    let manager = slice(row, from: "forum_sign_manager", to: "</td>") ?? ""
    let hasBawu = !manager.isEmpty && !manager.contains("no_bawu")
    return RankForum(
      rank: rank,
      name: name,
      signCount: signCount,
      memberCount: memberCount,
      signRate: parsePercent(rateText),
      hasBawu: hasBawu
    )
  }

  // MARK: - HTML 小工具（不引第三方解析器）

  /// 取 from 标记之后、to 标记之前的一段文本；找不到返回 nil。
  private static func slice(_ text: String, from start: String, to end: String) -> String? {
    guard let startRange = text.range(of: start) else { return nil }
    guard let endRange = text.range(of: end, range: startRange.upperBound..<text.endIndex) else {
      return String(text[startRange.upperBound...])
    }
    return String(text[startRange.upperBound..<endRange.lowerBound])
  }

  /// 取一段 HTML 里第一个 <a ...> 的可见文本。
  private static func anchorText(_ text: String) -> String? {
    guard let open = text.range(of: ">") else { return nil }
    guard let close = text.range(of: "</a>", range: open.upperBound..<text.endIndex) else { return nil }
    return stripTags(String(text[open.upperBound..<close.lowerBound]))
  }

  /// 去掉标签并还原常见实体。
  private static func stripTags(_ text: String) -> String {
    var result = ""
    var insideTag = false
    for character in text {
      if character == "<" {
        insideTag = true
      } else if character == ">" {
        insideTag = false
      } else if !insideTag {
        result.append(character)
      }
    }
    let entities: [(String, String)] = [
      ("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""),
      ("&#39;", "'"), ("&amp;", "&"),
    ]
    for (entity, replacement) in entities {
      result = result.replacingOccurrences(of: entity, with: replacement)
    }
    return result
  }

  private static func intValue(_ text: String) -> Int? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    var negative = false
    var digits = ""
    for character in trimmed {
      if character == "-", digits.isEmpty, !negative {
        negative = true
      } else if character.isASCII, character.isNumber {
        digits.append(character)
      }
    }
    guard !digits.isEmpty, let value = Int(digits) else { return nil }
    return negative ? -value : value
  }

  private static func parsePercent(_ text: String) -> Double? {
    let cleaned = text.replacingOccurrences(of: "%", with: "")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !cleaned.isEmpty, let value = Double(cleaned),
      value.isFinite, (0...100).contains(value)
    else { return nil }
    return value
  }

  private static func maxPaginationPage(in text: String) -> Int? {
    var cursor = text.startIndex
    var maximum: Int?
    while let range = text.range(of: "pn=", range: cursor..<text.endIndex) {
      var digits = ""
      var index = range.upperBound
      while index < text.endIndex, text[index].isASCII, text[index].isNumber {
        digits.append(text[index])
        index = text.index(after: index)
      }
      if let value = Int(digits) {
        maximum = max(maximum ?? value, value)
      }
      cursor = range.upperBound
    }
    return maximum
  }
}
