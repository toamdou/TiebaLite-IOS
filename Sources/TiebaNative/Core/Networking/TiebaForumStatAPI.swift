// F-G · 吧数据趋势 + 吧等级头衔
//
// 两个端点：
//   ① get_statistics：JSON signed POST /c/f/forum/getforumdata（吧务后台统计，时间从旧到新）。
//      data 是长度 8 的数组，每项取值路径固定为 data[i]["group"][1]["values"]（元素
//      形如 {"value": "123"}），aiotieba 先 reversed 再转 int。
//      顺序 i=0 浏览量、1 主题帖数、2 新增会员、3 回复数、4 签到率(%)、5 人均浏览时长、
//      6 人均进吧次数、7 首页推荐数。
//   ② get_forum_level：proto 通道 cmd=301005 /c/f/forum/getLevelInfo，返回当前用户在
//      该吧的等级(user_level)/头衔(level_name)/是否关注(is_like)。本仓无 wrapper pb，
//      手写 wire 编码（字段号已对照 aiotieba 生成的 descriptor 核实：
//      ReqIdl.data=1{forum_id=1, common=2}；ResIdl{error=2, data=1{is_like=2,
//      user_level=3, level_name=4}}）。
//
// 注意：1–18 级的**头衔文案**是每吧自定义的（吧主可改），服务端只在 getLevelInfo 里
// 下发当前等级的头衔，完整 18 条头衔本地无法离线得知 → 这里只提供「经验门槛表」，
// 头衔列用服务端下发的当前等级名兜底，其余级别显示 Lv.N（见交付报告「未确认项」）。
import Foundation
import SwiftProtobuf

enum TiebaForumStatAPIError: LocalizedError {
  case invalidResultFormat

  var errorDescription: String? {
    switch self {
    case .invalidResultFormat: return "吧数据返回格式异常"
    }
  }
}

enum TiebaForumStatAPI {
  /// 吧务后台统计（get_statistics，各数组时间从旧到新）。
  struct ForumStatistics: Sendable, Equatable {
    let forumId: Int64
    let view: [Int]
    let thread: [Int]
    let newMember: [Int]
    let post: [Int]
    let signRatio: [Int]
    let avgTime: [Int]
    let avgTimes: [Int]
    let recommend: [Int]

    /// 近 N 天（取数组末 N 项，时间从旧到新）。
    func last(_ count: Int, of values: [Int]) -> [Int] {
      guard count > 0, !values.isEmpty else { return [] }
      return Array(values.suffix(count))
    }
  }

  /// 当前用户在某吧的等级（getLevelInfo）。
  struct ForumLevelInfo: Sendable, Equatable {
    let forumId: Int64
    let levelId: Int
    let levelName: String
    let isFollowed: Bool

    var levelRow: ForumLevelRow { ForumLevelRow(level: levelId, title: levelName, isCurrent: true) }
  }

  /// 1–18 级头衔表中的一行（升级经验门槛本地可算，头衔以服务端为准）。
  struct ForumLevelRow: Sendable, Equatable, Identifiable {
    let level: Int
    let title: String
    let isCurrent: Bool

    var id: Int { level }
    /// 达到该级所需累计经验。
    var threshold: Int { TiebaForumLevelCatalog.threshold(level: level) }
  }

  // MARK: - 吧数据趋势

  /// 拉取吧务后台统计（需要吧务权限；普通吧友调用会返回错误码）。
  static func statistics(forumId: Int64) async throws -> ForumStatistics {
    let uid = TiebaBackgroundSnapshot.shared.uid
    let body = try await TiebaSocialAPI.signedPost(
      path: "/c/f/forum/getforumdata",
      fields: ["forum_id": String(forumId)],
      coalescingKey: "forum-stat|\(uid)|\(forumId)",
      retryRead: true
    )
    guard let data = body["data"] as? [[String: Any]] else {
      throw TiebaForumStatAPIError.invalidResultFormat
    }
    func series(_ index: Int) -> [Int] {
      guard index < data.count else { return [] }
      guard let groups = data[index]["group"] as? [Any], groups.count > 1 else { return [] }
      guard let group = groups[1] as? [String: Any] else { return [] }
      guard let values = group["values"] as? [[String: Any]] else { return [] }
      return values.reversed().compactMap { item in
        if let text = item["value"] as? String { return Int(text) }
        if let number = item["value"] as? NSNumber { return number.intValue }
        if let number = item["value"] as? Int { return number }
        return nil
      }
    }
    return ForumStatistics(
      forumId: forumId,
      view: series(0),
      thread: series(1),
      newMember: series(2),
      post: series(3),
      signRatio: series(4),
      avgTime: series(5),
      avgTimes: series(6),
      recommend: series(7)
    )
  }

  // MARK: - 吧等级头衔

  /// 当前用户在该吧的等级/头衔。
  static func forumLevel(forumId: Int64) async throws -> ForumLevelInfo {
    let uid = TiebaBackgroundSnapshot.shared.uid
    let data = try await TiebaProtoChannel.post(
      path: "/c/f/forum/getLevelInfo",
      cmd: "301005",
      coalescingKey: "forum-level|\(uid)|\(forumId)"
    ) { common in
      var body: [UInt8] = []
      body += TiebaProtoWire.fieldVarint(1, forumId)
      return TiebaProtoWire.requestEnvelope(common: common, body: body, commonField: 2)
    }
    return try parseForumLevel(data, forumId: forumId)
  }

  private static func parseForumLevel(_ data: Data, forumId: Int64) throws -> ForumLevelInfo {
    var outer = TiebaProtoReader(data)
    var level: Int32 = 0
    var levelName = ""
    var isLiked = false
    while let field = try outer.nextField() {
      switch field.field {
      case 2:
        try TiebaProtoChannel.throwIfError(try outer.readBytes())
      case 1:
        let payload = try outer.readBytes()
        var inner = TiebaProtoReader(payload)
        while let innerField = try inner.nextField() {
          switch innerField.field {
          case 2: isLiked = try inner.readInt32() != 0
          case 3: level = try inner.readInt32()
          case 4: levelName = try inner.readString()
          default: try inner.skip(wire: innerField.wire)
          }
        }
      default:
        try outer.skip(wire: field.wire)
      }
    }
    return ForumLevelInfo(
      forumId: forumId,
      levelId: Int(level),
      levelName: levelName,
      isFollowed: isLiked
    )
  }
}

/// 贴吧吧等级经验门槛（1–18 级）。
///
/// 经验规则：从 Lv.2 起每级所需累计经验为 `5 × level × (level−1) ÷ 2`
/// （Lv.2=5、Lv.3=15、Lv.4=30、Lv.5=50 … Lv.18=765）。该公式是贴吧长期稳定的成长
/// 规则，用于「升级经验门槛」表的本地补全；**头衔文案不在此表**（每吧自定义，
/// 服务端只下发当前等级名），取不到时回退「Lv.N」。
enum TiebaForumLevelCatalog {
  static let maxLevel = 18

  /// 达到某级所需累计经验（Lv.1 为 0）。
  static func threshold(level: Int) -> Int {
    let clamped = min(max(level, 1), maxLevel)
    return 5 * clamped * (clamped - 1) / 2
  }

  /// 由累计经验反查等级。
  static func level(forScore score: Int) -> Int {
    guard score > 0 else { return 1 }
    var level = 1
    while level < maxLevel, score >= threshold(level: level + 1) {
      level += 1
    }
    return level
  }

  /// 生成 1–18 级表；`currentTitle` 是服务端下发的当前等级头衔（只有当前级可用）。
  static func rows(currentLevel: Int, currentTitle: String) -> [TiebaForumStatAPI.ForumLevelRow] {
    (1...maxLevel).map { level in
      let title: String
      if level == currentLevel, !currentTitle.isEmpty {
        title = currentTitle
      } else {
        title = "Lv.\(level)"
      }
      return TiebaForumStatAPI.ForumLevelRow(level: level, title: title, isCurrent: level == currentLevel)
    }
  }
}
