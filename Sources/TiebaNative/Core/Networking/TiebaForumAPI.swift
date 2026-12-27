// 吧详情 / 吧规 / 吧务团队的数据访问。
// proto 解码走生成类型（不经描述符注册表），Cookie 与公共参数从原生
// 快照/KV 现读（与客户端身份参数同值）。
import CoreFoundation
import Foundation
import SwiftProtobuf

enum TiebaForumAPIError: LocalizedError {
  case api(code: Int32, message: String)
  case http(Int)
  case invalidResponse
  case invalidURL

  var errorDescription: String? {
    switch self {
    case .api(let code, let message):
      return message.isEmpty ? "操作失败（\(code)）" : message
    case .http(let status):
      return (500...599).contains(status) ? "服务暂时不可用" : "请求失败（\(status)）"
    case .invalidResponse:
      return "响应解析失败"
    case .invalidURL:
      return "无效请求地址"
    }
  }
}

/// 内容级永久错误（404/已删除/不存在）：重试不会改变结果，
/// 页面应展示不可重试状态而不是反复给出重试按钮。
enum TiebaErrorAvailability {
  static func isPermanent(_ error: Error) -> Bool {
    if let clientError = error as? TiebaClientError,
       case .httpStatus(let status) = clientError
    {
      return status == 404 || status == 410
    }
    if let forumError = error as? TiebaForumAPIError {
      switch forumError {
      case .http(let status):
        return status == 404 || status == 410
      case .api(_, let message):
        return isPermanentMessage(message)
      case .invalidResponse, .invalidURL:
        return false
      }
    }
    if let viewModelError = error as? TiebaViewModelError {
      return isPermanentMessage(viewModelError.message)
    }
    return false
  }

  private static func isPermanentMessage(_ raw: String) -> Bool {
    let message = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !message.isEmpty else { return false }
    return message.contains("已被删除") || message.contains("已删除")
      || message.contains("不存在")
  }
}

struct TiebaForumDetail: Sendable {
  var forumId = ""
  var name = ""
  var avatar = ""
  var slogan = ""
  var intro = ""
  var memberCount = 0
  var threadCount = 0
  var postCount: Int?
  var isLike = false
  var hotText = ""
  var recomReason = ""
}

struct TiebaForumRules: Sendable {
  struct Section: Sendable {
    var title = ""
    var segments: [TiebaRuleSegment] = []
  }

  var title = ""
  var publishTime = ""
  var preface = ""
  var authorName = ""
  var authorPortrait = ""
  var sections: [Section] = []
}

/// 吧规正文的一段（proto PbContent / web fallback 的宽松形状统一到这里）。
enum TiebaRuleSegment: Sendable {
  case text(String, bold: Bool)
  case image(src: String, width: CGFloat, height: CGFloat)
  case link(url: String, title: String)
  case quote(String)
  case lineBreak
}

struct TiebaBawuTeam: Sendable {
  struct Member: Sendable {
    var userId = ""
    var userName = ""
    var nameShow = ""
    var portrait = ""
    var userLevel = 0
    var levelName = ""
    var roleName = ""

    var displayName: String {
      let show = (nameShow.isEmpty ? userName : nameShow)
        .trimmingCharacters(in: .whitespacesAndNewlines)
      return show.isEmpty ? "匿名用户" : show
    }
  }

  struct Role: Sendable {
    var name = ""
    var members: [Member] = []
  }

  var totalNum = 0
  var roles: [Role] = []

  var memberCount: Int {
    roles.reduce(0) { $0 + $1.members.count }
  }
}

enum TiebaForumAPI {
  // MARK: - 吧详情（proto 单源）

  /// ⚠️ 2026-09-15：原来主数据源是 web JSON `/mo/q/forumDetail`，服务端现在对这个
  /// 客户端返回的是 hybrid 的 error_page（HTML），JSONSerialization 必失败 → 页面
  /// 直接报「响应解析失败」（用户报的 bug）。改成走 `/c/f/forum/getforumdetail`：
  /// 与本 App 其它接口同一条 proto 通道（frsPage 同款），字段完备（含热度文本）。
  static func detail(forumId: String) async throws -> TiebaForumDetail {
    try await TiebaHttpClient.withReadBudget(seconds: 20) {
      try await fetchDetail(forumId: forumId)
    }
  }

  private static func fetchDetail(forumId: String) async throws -> TiebaForumDetail {
    guard let info = try await protoForumInfo(forumId: forumId) else {
      throw TiebaForumAPIError.invalidResponse
    }
    var detail = TiebaForumDetail()
    detail.forumId = info.forumID > 0
      ? String(info.forumID)
      : forumId.trimmingCharacters(in: .whitespacesAndNewlines)
    detail.name = info.forumName.tiebaWithoutReplacementCharacters
      .trimmingCharacters(in: .whitespacesAndNewlines)
    detail.avatar = info.avatar.trimmingCharacters(in: .whitespacesAndNewlines)
    detail.slogan = info.slogan.tiebaWithoutReplacementCharacters
      .trimmingCharacters(in: .whitespacesAndNewlines)
    detail.intro = plainText(info.content).trimmingCharacters(in: .whitespacesAndNewlines)
    detail.memberCount = max(0, Int(info.memberCount))
    detail.threadCount = max(0, Int(info.threadCount))
    detail.isLike = info.isLike != 0
    detail.hotText = info.hotText.tiebaWithoutReplacementCharacters
      .trimmingCharacters(in: .whitespacesAndNewlines)
    detail.recomReason = info.recomReason.tiebaWithoutReplacementCharacters
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return detail
  }

  private static func protoForumInfo(forumId: String) async throws -> Tieba_RecommendForumInfo? {
    let data = try await protoPost(
      path: "/c/f/forum/getforumdetail",
      cmd: "303021&format=protobuf",
      coalescingKey: "forumdetail|\(TiebaPageCache.currentAccountKey())|\(forumId)"
    ) { common in
      var request = Tieba_GetForumDetail_GetForumDetailRequestData()
      request.common = common
      request.forumID = Int64(forumId) ?? 0
      var wrapper = Tieba_GetForumDetail_GetForumDetailRequest()
      wrapper.data = request
      return wrapper
    }
    try TiebaHttpClient.checkReadBudget()
    let response = try Tieba_GetForumDetail_GetForumDetailResponse(serializedBytes: data)
    try assertSuccess(response.hasError ? response.error : nil)
    guard response.hasData, response.data.hasForumInfo else { return nil }
    return response.data.forumInfo
  }

  // MARK: - 吧规（proto 单源）

  /// `/mo/q/forumRuleDetail` 与吧详情同命运（返回 error_page），web 降级路径已删：
  /// 留着只会把 proto 的真实错误盖成「响应解析失败」。
  static func rules(forumId: String) async throws -> TiebaForumRules? {
    try await TiebaHttpClient.withReadBudget(seconds: 20) {
      try await protoRules(forumId: forumId)
    }
  }

  private static func protoRules(forumId: String) async throws -> TiebaForumRules? {
    let data = try await protoPost(
      path: "/c/f/forum/forumRuleDetail",
      cmd: "309690",
      coalescingKey: "forumrules|\(TiebaPageCache.currentAccountKey())|\(forumId)"
    ) { common in
      var request = Tieba_ForumRuleDetail_ForumRuleDetailRequestData()
      request.forumID = Int64(forumId) ?? 0
      request.common = common
      var wrapper = Tieba_ForumRuleDetail_ForumRuleDetailRequest()
      wrapper.data = request
      return wrapper
    }
    return try await decodeRead { () throws -> TiebaForumRules? in
      let response = try Tieba_ForumRuleDetail_ForumRuleDetailResponse(serializedBytes: data)
      try assertSuccess(response.hasError ? response.error : nil)
      let info = response.hasData ? response.data : Tieba_ForumRuleDetail_ForumRuleDetailResponseData()

      var rules = TiebaForumRules()
      rules.title = info.title.tiebaWithoutReplacementCharacters
        .trimmingCharacters(in: .whitespacesAndNewlines)
      rules.publishTime = info.publishTime.trimmingCharacters(in: .whitespacesAndNewlines)
      rules.preface = info.preface.tiebaWithoutReplacementCharacters
      if info.hasBazhu {
        rules.authorName = (info.bazhu.nameShow.isEmpty ? info.bazhu.userName : info.bazhu.nameShow)
          .tiebaWithoutReplacementCharacters
          .trimmingCharacters(in: .whitespacesAndNewlines)
        rules.authorPortrait = info.bazhu.portrait.trimmingCharacters(in: .whitespacesAndNewlines)
      }
      rules.sections = info.rules.compactMap { rule in
        let title = rule.title.tiebaWithoutReplacementCharacters
          .trimmingCharacters(in: .whitespacesAndNewlines)
        let segments = rule.content.map { segment(from: $0) }
        guard !title.isEmpty || !segments.isEmpty else { return nil }
        return TiebaForumRules.Section(title: title, segments: segments)
      }
      guard !rules.title.isEmpty || !rules.preface.isEmpty || !rules.sections.isEmpty else { return nil }
      return rules
    }
  }

  /// PbContent → 段（type: 1 链接 / 3·20 图片 / 10 换行，其余按文本）。
  private static func segment(from content: Tieba_PbContent) -> TiebaRuleSegment {
    switch content.type {
    case 1:
      let url = content.link.isEmpty ? content.text : content.link
      let title = (content.text.isEmpty ? url : content.text).tiebaWithoutReplacementCharacters
      return .link(url: url, title: title)
    case 3, 20:
      let src = httpsURL(
        firstNonEmpty(content.cdnSrc, content.bigCdnSrc, content.src, content.bigSrc)
      )
      var width = CGFloat(content.width)
      var height = CGFloat(content.height)
      if width <= 0 || height <= 0 {
        let parts = content.bsize.split(separator: ",")
        if parts.count == 2 {
          if width <= 0,
             let parsed = Double(parts[0].trimmingCharacters(in: .whitespaces)),
             parsed.isFinite, parsed > 0
          {
            width = CGFloat(parsed)
          }
          if height <= 0,
             let parsed = Double(parts[1].trimmingCharacters(in: .whitespaces)),
             parsed.isFinite, parsed > 0
          {
            height = CGFloat(parsed)
          }
        }
      }
      return .image(src: src, width: width, height: height)
    case 10:
      return .lineBreak
    default:
      return .text(
        (content.text.isEmpty ? content.c : content.text).tiebaWithoutReplacementCharacters,
        bold: false
      )
    }
  }

  // MARK: - 吧务团队（proto）

  static func bawuTeam(forumId: String) async throws -> TiebaBawuTeam {
    try await TiebaHttpClient.withReadBudget(seconds: 20) {
      try await fetchBawuTeam(forumId: forumId)
    }
  }

  private static func fetchBawuTeam(forumId: String) async throws -> TiebaBawuTeam {
    let data = try await protoPost(
      path: "/c/f/forum/getBawuInfo",
      cmd: "301007",
      coalescingKey: "bawu|\(TiebaPageCache.currentAccountKey())|\(forumId)"
    ) { common in
      var request = Tieba_GetBawuInfo_GetBawuInfoRequestData()
      request.common = common
      request.forumID = UInt64(forumId) ?? 0
      var wrapper = Tieba_GetBawuInfo_GetBawuInfoRequest()
      wrapper.data = request
      return wrapper
    }
    return try await decodeRead { () throws -> TiebaBawuTeam in
      let response = try Tieba_GetBawuInfo_GetBawuInfoResponse(serializedBytes: data)
      try assertSuccess(response.hasError ? response.error : nil)
      guard response.hasData, response.data.hasBawuTeamInfo else { return TiebaBawuTeam() }

      let team = response.data.bawuTeamInfo
      var result = TiebaBawuTeam()
      result.totalNum = max(0, Int(team.totalNum))
      result.roles = team.bawuTeamList.compactMap { role in
        let rawRoleName = role.roleName.tiebaWithoutReplacementCharacters
          .trimmingCharacters(in: .whitespacesAndNewlines)
        let members = role.roleInfo.map { info -> TiebaBawuTeam.Member in
          var member = TiebaBawuTeam.Member()
          member.userId = info.userID != 0 ? String(info.userID) : ""
          member.userName = info.userName.tiebaWithoutReplacementCharacters
            .trimmingCharacters(in: .whitespacesAndNewlines)
          member.nameShow = info.nameShow.tiebaWithoutReplacementCharacters
            .trimmingCharacters(in: .whitespacesAndNewlines)
          member.portrait = info.portrait.trimmingCharacters(in: .whitespacesAndNewlines)
          member.userLevel = max(0, Int(info.userLevel))
          member.levelName = info.levelName.tiebaWithoutReplacementCharacters
            .trimmingCharacters(in: .whitespacesAndNewlines)
          member.roleName = bawuRoleDisplayName(
            (info.roleName.isEmpty ? role.roleName : info.roleName)
              .tiebaWithoutReplacementCharacters
          )
          return member
        }
        let roleName = bawuRoleDisplayName(rawRoleName)
        guard !roleName.isEmpty || !members.isEmpty else { return nil }
        return TiebaBawuTeam.Role(name: roleName, members: members)
      }
      return result
    }
  }

  /// 吧务角色英文枚举值归一化为中文展示名（中文原名原样透传）。
  private static func bawuRoleDisplayName(_ raw: String) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return "" }
    // 含中文等非 ASCII 的自定义角色名原样保留；纯 ASCII 才按枚举 id 归一化。
    guard trimmed.allSatisfy({ $0.isASCII }) else { return trimmed }
    let tokens = trimmed.lowercased().split { !$0.isLetter && !$0.isNumber }
    guard !tokens.isEmpty else { return trimmed }
    let normalized = tokens.joined(separator: "_")
    switch normalized {
    case "manager", "forum_manager", "bazhu", "owner":
      return "吧主"
    case "assist", "assistant", "vice_manager", "sub_manager":
      return "小吧主"
    case "voiceadmin", "voice_admin", "voice_editor":
      return "语音小编"
    case "publication_editor", "publicationeditor", "magazine_editor":
      return "吧刊主编"
    case "publication_member", "publication_editor_assistant", "magazine_member":
      return "吧刊小编"
    case "picture_editor", "pic_editor", "image_editor":
      return "图片小编"
    case "video_editor", "videoeditor":
      return "视频小编"
    case "forum_helper", "forumhelper", "helper":
      return "吧主助手"
    case "bawu", "moderator":
      return "吧务"
    default:
      // 未识别的英文枚举 / snake_case 标识符不向用户泄露原始值。
      return "吧务"
    }
  }

  // MARK: - 吧成员 / 等级排行

  /// 成员段数据：proto 会员信息为主；proto 为空/失败时由调用方落 web 兜底
  ///（getMemberUsers 的 HTML 解析产物没有 uid，点击不跳转）。
  struct TiebaForumMembers: Sendable {
    struct Member: Sendable {
      var userId = ""
      var userName = ""
      var nameShow = ""
      var portrait = ""
      var userLevel = 0
      var levelName = ""

      var displayName: String {
        let show = (nameShow.isEmpty ? userName : nameShow)
          .trimmingCharacters(in: .whitespacesAndNewlines)
        return show.isEmpty ? "?" : show
      }
    }

    struct Group: Sendable {
      var type = ""
      var num = 0
      var members: [Member] = []
    }

    struct MyInfo: Sendable {
      var isLike = false
      var userLevel = 0
      var levelName = ""
      var curScore = 0
      var levelupScore = 0

      var progress: Double {
        guard levelupScore > 0 else { return 0 }
        return max(0, min(Double(curScore) / Double(levelupScore), 1))
      }
    }

    var groups: [Group] = []
    var myInfo: MyInfo?
  }

  struct TiebaForumRankUser: Sendable {
    var userName = ""
    var level = 0
    var exp = 0
    var isVip = false
  }

  static func members(forumId: String) async throws -> TiebaForumMembers {
    try await TiebaHttpClient.withReadBudget(seconds: 20) {
      try await fetchMembers(forumId: forumId)
    }
  }

  private static func fetchMembers(forumId: String) async throws -> TiebaForumMembers {
    // 吧务名单完整版（含全部吧主/小吧主等）与成员分组并行拉取：getMemberInfo 的
    // 「吧务管理团队」组常常只回预览条目（例如 5 条），完整名单在 getBawuInfo。
    // 失败不影响成员页主体（best effort）。
    async let team = try? bawuTeam(forumId: forumId)
    let data = try await protoPost(
      path: "/c/f/forum/getMemberInfo",
      cmd: "301004",
      coalescingKey: "members|\(TiebaPageCache.currentAccountKey())|\(forumId)"
    ) { common in
      var request = Tieba_GetMemberInfo_GetMemberInfoRequestData()
      request.common = common
      request.forumID = UInt64(forumId) ?? 0
      var wrapper = Tieba_GetMemberInfo_GetMemberInfoRequest()
      wrapper.data = request
      return wrapper
    }
    let decoded = try await decodeRead { () throws -> TiebaForumMembers in
      let response = try Tieba_GetMemberInfo_GetMemberInfoResponse(serializedBytes: data)
      try assertSuccess(response.hasError ? response.error : nil)
      guard response.hasData else { return TiebaForumMembers() }

      let info = response.data
      var result = TiebaForumMembers()
      var groups: [TiebaForumMembers.Group] = info.memberGroupInfo.compactMap { raw in
        let members = raw.memberGroupList.map { pub -> TiebaForumMembers.Member in
          var member = TiebaForumMembers.Member()
          member.userId = pub.userID != 0 ? String(pub.userID) : ""
          member.userName = pub.userName.tiebaWithoutReplacementCharacters
            .trimmingCharacters(in: .whitespacesAndNewlines)
          member.nameShow = pub.nameShow.tiebaWithoutReplacementCharacters
            .trimmingCharacters(in: .whitespacesAndNewlines)
          member.portrait = pub.portrait.trimmingCharacters(in: .whitespacesAndNewlines)
          member.userLevel = max(0, Int(pub.userLevel))
          member.levelName = pub.levelName.tiebaWithoutReplacementCharacters
            .trimmingCharacters(in: .whitespacesAndNewlines)
          return member
        }
        guard !members.isEmpty || raw.memberGroupNum > 0 else { return nil }
        return TiebaForumMembers.Group(
          type: raw.memberGroupType,
          num: max(0, Int(raw.memberGroupNum)),
          members: members
        )
      }
      // 本吧大神在 memberGroupInfo 里可能只下发预览条目（num 是总数、list 只有 2 条），
      // 完整名单在 memberGodInfo.forumGodList；合并后避免「24人」分组只画 2 个头像。
      if info.hasMemberGodInfo, info.memberGodInfo.forumGodList.count > 0 {
        let god = info.memberGodInfo
        let godMembers = god.forumGodList.map { user -> TiebaForumMembers.Member in
          var member = TiebaForumMembers.Member()
          member.userId = user.id != 0 ? String(user.id) : ""
          member.userName = user.name.tiebaWithoutReplacementCharacters
            .trimmingCharacters(in: .whitespacesAndNewlines)
          member.nameShow = user.nameShow.tiebaWithoutReplacementCharacters
            .trimmingCharacters(in: .whitespacesAndNewlines)
          member.portrait = user.portrait.trimmingCharacters(in: .whitespacesAndNewlines)
          member.userLevel = max(0, Int(user.levelID))
          member.levelName = user.levelName.tiebaWithoutReplacementCharacters
            .trimmingCharacters(in: .whitespacesAndNewlines)
          return member
        }
        let godNum = max(max(0, Int(god.forumGodNum)), godMembers.count)
        let existingGod = groups.firstIndex { group in
          let normalized = normalizeMemberGroupType(group.type).lowercased()
          return normalized == "god" || memberGroupTitle(group.type) == "本吧大神"
        }
        if let index = existingGod {
          if godMembers.count >= groups[index].members.count {
            groups[index].members = godMembers
          }
          groups[index].num = max(groups[index].num, godNum, groups[index].members.count)
        } else if !godMembers.isEmpty {
          groups.append(
            TiebaForumMembers.Group(type: "god", num: godNum, members: godMembers)
          )
        }
      }
      result.groups = groups
      if info.hasForumMemberInfo {
        let raw = info.forumMemberInfo
        result.myInfo = TiebaForumMembers.MyInfo(
          isLike: raw.isLike == 1,
          userLevel: max(0, Int(raw.userLevel)),
          levelName: raw.levelName.tiebaWithoutReplacementCharacters
            .trimmingCharacters(in: .whitespacesAndNewlines),
          curScore: max(0, Int(raw.curScore)),
          levelupScore: max(0, Int(raw.levelupScore))
        )
      }
      return result
    }
    var result = decoded
    if !result.groups.isEmpty, let team = await team {
      mergeBawuTeam(team, into: &result.groups)
    }
    return result
  }

  /// 去掉服务端分组类型的前导序号/分隔符（如 "1_吧务管理团队" → "吧务管理团队"）。
  static func normalizeMemberGroupType(_ raw: String) -> String {
    var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    let digits = text.prefix { $0.isNumber }
    if !digits.isEmpty {
      text.removeFirst(digits.count)
      while let first = text.first,
        first == "_" || first == "-" || first == "." || first == "、" || first == " "
          || first == ":" || first == "："
      {
        text.removeFirst()
      }
    }
    return text.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// 成员分组友好标题：已知类型映射 + 去数字前缀后的中文原名，空则回退「成员」。
  static func memberGroupTitle(_ rawType: String) -> String {
    let normalized = normalizeMemberGroupType(rawType)
    switch normalized.lowercased() {
    case "manager": return "吧务管理团队"
    case "god": return "本吧大神"
    case "active": return "活跃成员"
    case "member": return "普通成员"
    case "friend": return "互关好友"
    case "bawu": return "吧务管理团队"
    default: break
    }
    if normalized.isEmpty { return "成员" }
    if normalized.contains("吧务") || normalized.contains("管理团队") { return "吧务管理团队" }
    if normalized.contains("大神") { return "本吧大神" }
    if normalized.contains("活跃") { return "活跃成员" }
    return normalized
  }

  /// 把完整吧务团队名单合并进「吧务管理团队」分组（按 uid 去重并校准人数）。
  private static func mergeBawuTeam(
    _ team: TiebaBawuTeam,
    into groups: inout [TiebaForumMembers.Group]
  ) {
    var teamMembers: [TiebaForumMembers.Member] = []
    var seenTeam = Set<String>()
    for role in team.roles {
      for member in role.members {
        if !member.userId.isEmpty, !seenTeam.insert(member.userId).inserted { continue }
        var item = TiebaForumMembers.Member()
        item.userId = member.userId
        item.userName = member.userName
        item.nameShow = member.nameShow
        item.portrait = member.portrait
        item.userLevel = member.userLevel
        item.levelName = member.levelName
        teamMembers.append(item)
      }
    }
    guard !teamMembers.isEmpty else { return }

    let managerIndex = groups.firstIndex { group in
      memberGroupTitle(group.type) == "吧务管理团队"
    }
    let targetIndex: Int
    if let managerIndex {
      targetIndex = managerIndex
    } else {
      groups.insert(
        TiebaForumMembers.Group(type: "manager", num: 0, members: []),
        at: 0
      )
      targetIndex = 0
    }

    var merged: [TiebaForumMembers.Member] = []
    var seenUIDs = Set<String>()
    for member in groups[targetIndex].members + teamMembers {
      if !member.userId.isEmpty {
        guard seenUIDs.insert(member.userId).inserted else { continue }
      }
      merged.append(member)
    }
    groups[targetIndex].members = merged
    groups[targetIndex].num = max(
      groups[targetIndex].num,
      merged.count,
      team.memberCount,
      team.totalNum
    )
  }

  /// web 兜底（/bawu2/platform/listMemberInfo，HTML 解析，可能因反爬返回空）。
  static func memberUsers(forumName: String) async throws -> [TiebaForumMembers.Member] {
    let html = try await webGETText(
      path: "/bawu2/platform/listMemberInfo",
      query: ["word": forumName, "pn": "1", "ie": "utf-8"]
    )
    return await Task.detached(priority: .userInitiated) {
      parseMemberUsersHtml(html)
    }.value
  }

  /// 等级排行（/f/like/furank，HTML 解析；空页 = 到底）。
  static func rankUsers(forumName: String, pn: Int) async throws -> [TiebaForumRankUser] {
    let html = try await webGETText(
      path: "/f/like/furank",
      query: ["kw": forumName, "pn": String(pn), "ie": "utf-8"]
    )
    return await Task.detached(priority: .userInitiated) {
      parseRankUsersHtml(html)
    }.value
  }

  private static func parseMemberUsersHtml(_ html: String) -> [TiebaForumMembers.Member] {
    let text = html as NSString
    func member(_ name: String, _ portrait: String) -> TiebaForumMembers.Member {
      var item = TiebaForumMembers.Member()
      let cleaned = decodeHTMLEntities(name)
        .tiebaWithoutReplacementCharacters
        .trimmingCharacters(in: .whitespacesAndNewlines)
      item.userName = cleaned
      item.nameShow = cleaned
      item.portrait = decodeHTMLEntities(portrait)
        .trimmingCharacters(in: .whitespacesAndNewlines)
      return item
    }
    var items: [TiebaForumMembers.Member] = []
    if let exact = Self.memberExactRegex {
      for match in exact.matches(in: html, range: NSRange(location: 0, length: text.length)) {
        items.append(member(text.substring(with: match.range(at: 1)), text.substring(with: match.range(at: 2))))
      }
    }
    if items.isEmpty, let loose = Self.memberLooseRegex {
      for match in loose.matches(in: html, range: NSRange(location: 0, length: text.length)) {
        items.append(member(text.substring(with: match.range(at: 1)), ""))
      }
    }
    return items
  }

  private static let memberExactRegex = try? NSRegularExpression(
    pattern: #"<a[^>]*href="[^"]*tieba\.baidu\.com/home/main\?id=[^"]*"[^>]*title="([^"]+)"[^>]*><img[^>]*src="([^"]+)""#
  )
  private static let memberLooseRegex = try? NSRegularExpression(
    pattern: #"title="([^"]+)"[^>]*>\s*</a>"#
  )
  private static let rankUsersRegex = try? NSRegularExpression(
    pattern: #"drl_item_vip|bg_lv(\d+)|<td[^>]*>([^<]+)</td>"#
  )

  /// 网页兜底昵称/头像属性里的常见 HTML 实体（`&amp;` 最后解码，避免二次解码）。
  private static let htmlEntities: [(String, String)] = [
    ("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""),
    ("&#39;", "'"), ("&apos;", "'"), ("&hellip;", "…"), ("&mdash;", "—"),
    ("&ldquo;", "“"), ("&rdquo;", "”"), ("&amp;", "&"),
  ]

  private static func decodeHTMLEntities(_ raw: String) -> String {
    guard raw.contains("&") else { return raw }
    var text = raw
    for (entity, replacement) in htmlEntities {
      text = text.replacingOccurrences(of: entity, with: replacement, options: .caseInsensitive)
    }
    return text
  }

  /// 逐匹配状态机（等价正则 /drl_item_vip|bg_lv(\d+)|<td[^>]*>([^<]+)<\/td>/g）
  ///（vip 标记看命中点前 40 个 UTF-16 单元，td 文本是待配对的用户名）。
  private static func parseRankUsersHtml(_ html: String) -> [TiebaForumRankUser] {
    let text = html as NSString
    guard let re = Self.rankUsersRegex else {
      return []
    }
    var items: [TiebaForumRankUser] = []
    var pendingName = ""
    var pendingVip = false
    for match in re.matches(in: html, range: NSRange(location: 0, length: text.length)) {
      let levelRange = match.range(at: 1)
      let nameRange = match.range(at: 2)
      if levelRange.location != NSNotFound, let level = Int(text.substring(with: levelRange)) {
        items.append(TiebaForumRankUser(userName: pendingName, level: level, exp: 0, isVip: pendingVip))
        pendingName = ""
        pendingVip = false
      } else if nameRange.location != NSNotFound {
        pendingName = decodeHTMLEntities(text.substring(with: nameRange))
          .tiebaWithoutReplacementCharacters
          .trimmingCharacters(in: .whitespacesAndNewlines)
      } else {
        // 该分支命中的就是字面量 drl_item_vip 本身（此前检查命中点前 40 字符，
        // 永远不包含自身 → isVip 恒为 false）。
        pendingVip = true
      }
    }
    return items
  }

  // MARK: - 传输

  /// v12 proto：multipart（stoken + data 部件，无签名字段），解成生成类型。
  /// 非 private：TiebaSocialAPI 的 proto 通道（cmd=309692）复用同一条传输。
  /// extraHeaders：逐请求附加头（如 frsPage 的 forum_name）。
  /// - Parameter allowsRetry: 只读请求默认 true（有限重试传输错误/5xx）；写接口可传
  ///   false 走单次尝试。默认值保持既有调用方行为不变。
  /// - Parameter retryBudget: 含重试在内的总耗时预算（秒），防止弱网下 2 次退避 +
  ///   多次 15s 超时把等待拉长到 45~85s。
  static func protoPost<R: SwiftProtobuf.Message>(
    path: String,
    cmd: String,
    extraHeaders: [String: String] = [:],
    clientVersion: String = clientVersion,
    coalescingKey: String? = nil,
    allowsRetry: Bool = true,
    retryBudget: TimeInterval = 20,
    makeRequest: (Tieba_CommonRequest) -> R
  ) async throws -> Data {
    try TiebaHttpClient.checkReadBudget()
    let snapshot = TiebaBackgroundSnapshot.shared
    guard let url = URL(string: "https://tiebac.baidu.com\(path)?cmd=\(cmd)") else {
      throw TiebaForumAPIError.invalidURL
    }
    let cuid = cuidValue()
    var formFields: [[String]] = []
    if !snapshot.stoken.isEmpty {
      formFields.append(["stoken", snapshot.stoken])
    }
    var headers: [String: String] = [
      "User-Agent": Self.v12UserAgent,
      "Accept-Language": "zh-CN,zh;q=0.9",
      "x_bd_data_type": "protobuf",
      "Charset": "UTF-8",
      "client_user_token": snapshot.uid,
      "Cookie": "ka=open; CUID=\(cuid); TBBRAND=\(Self.deviceModel)",
      "cuid": cuid,
      "cuid_galaxy2": cuid,
      "cuid_gid": "",
      "cuid_galaxy3": cuid,
      "c3_aid": cuid,
      "client_type": "2",
    ].merging(extraHeaders) { _, new in new }
    // 业务语义合并键（page|forum|pn|sort…）：commonRequest 里 4 个毫秒时间戳让
    // body 哈希必不同，不传这个键在途合并率恒为 0（perf.txt P0）。
    if let coalescingKey, !coalescingKey.isEmpty {
      headers[TiebaHttpClient.coalescingKeyHeader] = coalescingKey
    }
    let protoData = try makeRequest(commonRequest(clientVersion: clientVersion)).serializedData()
    func send() async throws -> Data {
      try await TiebaNativeClient.shared.postProto(
        urlString: url.absoluteString,
        headers: headers,
        formFields: formFields,
        protoData: protoData,
        skipSign: true,
        requestId: "native-forum-\(UUID().uuidString)",
        timeout: 15
      )
    }
    guard allowsRetry else {
      try Task.checkCancellation()
      return try await send()
    }
    return try await retryForumRead(retryBudget: retryBudget, send: send)
  }

  private static func retryForumRead(
    retryBudget: TimeInterval, send: () async throws -> Data
  ) async throws -> Data {
    return try await TiebaHttpClient.withReadBudget(seconds: retryBudget) {
      var attempt = 0
      while true {
        try TiebaHttpClient.checkReadBudget()
        do {
          return try await send()
        } catch {
          try propagateReadTermination(error)
          guard attempt < 2, shouldRetryRead(error) else { throw error }
          let delay = (attempt == 0 ? 0.3 : 0.9) + Double.random(in: 0...0.25)
          attempt += 1
          // 外层可能有更短的截止时间。分段退避使等待期间也能及时退出。
          let end = ProcessInfo.processInfo.systemUptime + delay
          while true {
            try TiebaHttpClient.checkReadBudget()
            let remaining = end - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else { break }
            try await Task.sleep(nanoseconds: UInt64(min(remaining, 0.05) * 1_000_000_000))
          }
        }
      }
    }
  }

  static func propagateReadTermination(_ error: Error) throws {
    if error is CancellationError { throw error }
    if let client = error as? TiebaClientError, case .cancelled = client {
      throw CancellationError()
    }
    let ns = error as NSError
    if ns.domain == NSURLErrorDomain, ns.code == NSURLErrorCancelled { throw CancellationError() }
    try TiebaHttpClient.checkReadBudget()
    if ns.domain == NSURLErrorDomain, ns.code == NSURLErrorTimedOut { throw error }
  }

  // 结构化子任务继承 TaskLocal 截止时间和父任务取消；解码仍在后台执行。
  static func decodeRead<T: Sendable>(
    priority: TaskPriority = .userInitiated,
    _ decode: @escaping @Sendable () throws -> T
  ) async throws -> T {
    try TiebaHttpClient.checkReadBudget()
    return try await withThrowingTaskGroup(of: T.self) { group in
      group.addTask(priority: priority) {
        try TiebaHttpClient.checkReadBudget()
        let result = try decode()
        try TiebaHttpClient.checkReadBudget()
        return result
      }
      guard let value = try await group.next() else { throw CancellationError() }
      try TiebaHttpClient.checkReadBudget()
      return value
    }
  }

  /// 只读请求是否值得重试：传输层错误（未连上/连接中断）与服务端 5xx。
  ///
  /// 两个历史坑（perf.txt: 重试）：
  /// - 本文件 proto 通道走 `TiebaHttpClient.sendData`，非 2xx 抛的是
  ///   `TiebaClientError.httpStatus`；原实现只认 `TiebaForumAPIError.http`
  ///   （那是 webGETText 的错误类型）⇒ 5xx 实际永不重试。两类都认。
  /// - `notConnectedToInternet` 重试只会在退避里空等（没网时第二次一样失败），
  ///   剔除以快速失败、把"无网络"直接交给上层展示。
  private static func shouldRetryRead(_ error: Error) -> Bool {
    if error is CancellationError { return false }
    if let clientError = error as? TiebaClientError {
      if case .httpStatus(let status) = clientError { return status >= 500 }
      if case .cancelled = clientError { return false }
      return false
    }
    if let apiError = error as? TiebaForumAPIError, case .http(let status) = apiError {
      return status >= 500
    }
    let ns = error as NSError
    if ns.domain == NSURLErrorDomain {
      switch URLError.Code(rawValue: ns.code) {
      case .cannotConnectToHost, .networkConnectionLost,
        .dnsLookupFailed, .cannotFindHost, .secureConnectionFailed:
        return true
      default:
        return false
      }
    }
    return false
  }

  /// 同一通道的纯文本形态（吧成员/排行的响应是 HTML，不是 JSON）。
  private static func webGETText(path: String, query: [String: String]) async throws -> String {
    var components = URLComponents()
    components.scheme = "https"
    components.host = "tieba.baidu.com"
    components.path = path
    components.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
    guard let url = components.url else { throw TiebaForumAPIError.invalidURL }
    let snapshot = TiebaBackgroundSnapshot.shared
    var cookies: [String] = []
    if !snapshot.bduss.isEmpty { cookies.append("BDUSS=\(snapshot.bduss)") }
    if !snapshot.stoken.isEmpty { cookies.append("STOKEN=\(snapshot.stoken)") }
    let response = try await TiebaHttpClient.shared.send(
      urlString: url.absoluteString,
      method: "GET",
      headers: [
        "User-Agent": "tieba/22.6.5.1",
        "Accept-Language": "zh-CN,zh;q=0.9",
        "Accept": "application/json",
        "Charset": "UTF-8",
        "Cookie": cookies.joined(separator: "; "),
      ],
      body: nil,
      formParts: [],
      requestId: "native-forum-\(UUID().uuidString)",
      timeoutMs: 15000
    )
    guard (200..<300).contains(response.status) else { throw TiebaForumAPIError.http(response.status) }
    return decodeWebText(response.bodyData)
  }

  /// 贴吧网页兜底页（成员/排行）并不总是按请求里的 ie=utf-8 返回：常见 GBK/GB18030。
  /// 直接按 UTF-8 硬解会把昵称变成一堆 U+FFFD（界面显示为「?????」），这里按
  /// UTF-8 → GB18030 → 替换字符 的顺序解码。
  private static func decodeWebText(_ data: Data) -> String {
    if let text = String(data: data, encoding: .utf8) { return text }
    let gb18030 = String.Encoding(
      rawValue: CFStringConvertEncodingToNSStringEncoding(
        CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
    if let text = String(data: data, encoding: gb18030) { return text }
    return String(decoding: data, as: UTF8.self)
  }

  private static func assertSuccess(_ error: Tieba_Error?) throws {
    guard let error, error.errorCode != 0 else { return }
    throw TiebaForumAPIError.api(code: error.errorCode, message: error.errorMsg)
  }

  // MARK: - 请求身份（公共参数 / Cookie 头）

  private static let v12UserAgent =
    "Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 Chrome/135.0.0.0 Mobile Safari/537.36 tieba/12.64.1.1"
  /// 声明给服务端的客户端版本。**能力按版本号下发，且各端点门控方向相反**：
  ///  - 楼中楼图片在 < 22.9 下被服务端压成文本「[图片]」（2026-09-17 实测：22.8 = 文本、
  ///    22.9 = 真图带 cdnSrc）⇒ pbPage / pbFloor **必须** ≥ 22.9；
  ///  - 吧帖子列表（frsPage）反过来：声明 ≥ 20.0 时服务端对部分吧（实测 deepseek、steam）
  ///    返回的 FrsPageResponseData **完全不含 thread_list(#7)**（百度/程序员/原神等正常），
  ///    列表因此空屏 ⇒ frsPage **必须** 12.64.1.1（2026-09-18 逐版本实探：12.41/12.64 有
  ///    thread_list，20.0 起归零）。
  /// 所以版本号按调用方给，不再是单一全局常量。HTTP UA 不参与门控。
  private static let clientVersion = "22.9.1.0"
  /// frsPage 专用：被证实能拿到 thread_list 的客户端版本（沿用历史取值）。
  static let forumListClientVersion = "12.64.1.1"
  private static let deviceModel = "SM-G9910"

  /// 非 private：TiebaThreadAPI 的 pbPage 复用同一份身份参数。
  /// `version` 默认 22.9.1.0（楼中楼图片档）；只有 frsPage 显式传旧版本号。
  static func commonRequest(clientVersion version: String = clientVersion) -> Tieba_CommonRequest {
    let now = Int64(Date().timeIntervalSince1970 * 1000)
    let clientId = clientIdValue()
    let cuid = cuidValue()
    // 凭据必须来自同一份快照：两次单字段读取之间若发生切号，会发出
    // 「新 BDUSS + 旧 STOKEN」的半切换请求。commonParams() 内部一次锁内取整份 State。
    let snapshotParams = TiebaBackgroundSnapshot.shared.commonParams()
    var common = Tieba_CommonRequest()
    common.clientType = 2
    common.clientVersion = version
    common.clientID = clientId
    common.phoneImei = clientId
    common.cuid = cuid
    common.timestamp = now
    common.model = deviceModel
    common.bduss = snapshotParams["BDUSS"] ?? ""
    common.netType = 1
    common.pversion = "1.0.3"
    common.osVersion = "31"
    common.brand = "samsung"
    common.legoLibVersion = "3.0.0"
    common.stoken = snapshotParams["stoken"] ?? ""
    common.cuidGalaxy2 = cuid
    common.cuidGid = ""
    common.oaid = ""
    common.c3Aid = cuid
    common.sampleID = clientId
    common.isTeenager = 0
    common.from = "1020031h"
    common.activeTimestamp = now
    common.androidID = ""
    common.cmode = 1
    common.eventDay = eventDay()
    common.extra = ""
    common.firstInstallTime = now - 86_400_000 * 30
    common.frameworkVer = "3340042"
    common.lastUpdateTime = now - 86_400_000
    common.personalizedRecSwitch = 1
    common.qType = 0
    common.scrDip = 3
    common.scrH = 2532
    common.scrW = 1170
    common.sdkVer = "2.34.0"
    common.startScheme = ""
    common.startType = 1
    common.nawsGameVer = "1038000"
    common.userAgent = "tieba/\(version)"
    common.zID = ""
    return common
  }

  /// 公共参数 / Cookie 头；非 private 供
  /// TiebaSocialAPI 的签名 JSON 通道复用同一份身份参数。
  /// 复用静态 formatter：commonRequest 每请求都调，新建 DateFormatter 的
  /// locale/calendar 解析是热路径上的纯浪费。
  private static let eventDayFormatter: DateFormatter = TiebaDateFormats.fixed("yyyyMdd")

  static func eventDay() -> String {
    eventDayFormatter.string(from: Date())
  }

  private static let identityLock = NSLock()
  nonisolated(unsafe) private static var cachedCuid: String?
  /// client_id 同样内存缓存：它在每个 proto 请求的 common 里，原来是每请求一次
  /// KV 点查（与 cachedCuid 同一动机）。
  ///
  /// B6：只缓存非空值。旧实现在 cold launch 早期 KV 与启动快照都还没有
  /// client_id 时把 `""` 缓存下来，之后即使快照补上、整个进程仍一直发空
  /// client_id（服务端按匿名/异常设备处理，表现为某些接口持续失败）。空值
  /// 不落缓存，下次调用重新读 KV/快照，补齐后立即固化。
  nonisolated(unsafe) private static var cachedClientId: String?

  static func clientIdValue() -> String {
    identityLock.lock()
    defer { identityLock.unlock() }
    if let cached = cachedClientId, cached.isEmpty == false { return cached }
    var value = TiebaKvStore.shared.get(key: "@tiebalite:client_id") ?? ""
    if value.isEmpty { value = TiebaBackgroundSnapshot.shared.clientId }
    cachedClientId = value.isEmpty ? nil : value
    return value
  }

  /// cuid 由客户端生成后写进 KV（wappc_<毫秒>_<随机>）；读不到时按同一形态生成
  /// 并缓存，避免每次请求换一个指纹。非 private：TiebaSocialAPI 复用。
  static func cuidValue() -> String {
    identityLock.lock()
    defer { identityLock.unlock() }
    if let cached = cachedCuid { return cached }
    if let stored = TiebaKvStore.shared.get(key: "@tiebalite:cuid"), !stored.isEmpty {
      cachedCuid = stored
      return stored
    }
    let generated = "wappc_\(Int(Date().timeIntervalSince1970 * 1000))_\(String(UInt32.random(in: 0...UInt32.max), radix: 16))"
    cachedCuid = generated
    // 新生成的 cuid 异步落盘：首个请求可能就在主线程，不能同步写 SQLite；
    // 不落盘则每次冷启动换一个设备指纹。
    Task.detached(priority: .utility) {
      try? TiebaKvStore.shared.set(key: "@tiebalite:cuid", value: generated)
    }
    return generated
  }

  // MARK: - JSON 容错读取

  private static func plainText(_ content: [Tieba_PbContent]) -> String {
    content.map { segment in
      switch segment.type {
      case 3, 20: return ""
      case 10: return "\n"
      default: return segment.text.isEmpty ? segment.c : segment.text
      }
    }.joined().tiebaWithoutReplacementCharacters
  }

  private static func firstNonEmpty(_ values: String...) -> String {
    for value in values {
      let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
      if !trimmed.isEmpty { return trimmed }
    }
    return ""
  }
}

// MARK: - 吧页 thread 列表：生成类型直解（去掉整包 JSON 中转）

extension TiebaForumAPI {
  /// 吧页列表一页的强类型解码（perf.txt「上游列表 6 段式 JSON 解码」）。
  ///
  /// 旧实现：`FrsPageResponse` → `jsonUTF8Bytes()`（整包序列化）→ `JSONSerialization`
  /// （整包反序列化）→ 描述符递归归一化（`TiebaProtoRegistry` 每字段加锁）→ 无类型
  /// 字典 → `TiebaViewModelMapper.mapProtoThread` 再逐条转换。每页 45/90 条线程都
  /// 要付一次整包 JSON 编解码 + 反射。这里直接遍历生成类型构造行字典，只保留
  /// ListKit 需要的 `[String: Any]` 行协议，不再经过 JSON/反射/Mapper。
  ///
  /// 返回值键与 frsPage 行契约完全一致
  /// （threads / hasMore / forum / rawIsLike / rawUserLevel / goodClassify /
  /// navTabInfo），调用方无需感知映射层已换成强类型直解。
  /// 强类型 frsPage 解码产物（零 [String: Any]、零 NSNumber、零二次反序列化）。
  struct FrsPageDecoded: Sendable {
    var page: TiebaForumFeedPage
    var rawIsLike: Bool?
    var rawUserLevel: Int?
    /// 服务端是否下发了 sign_in_info.user_info（已知时不再用关注缓存兜底签到态）。
    var rawSignIn: Bool?
    var boards: [TiebaForumBoard]?
  }

  /// SWR 回源轻量校验：只扫描顶层外壳的 error(1) / data(2) 字段，不解码
  /// thread_list/user_list（避免后台回源把整页 protobuf 再解一遍）。
  static func validateFrsPageEnvelope(_ data: Data) throws {
    try TiebaHttpClient.checkReadBudget()
    var reader = TiebaProtoReader(data)
    var hasData = false
    var errorCode: Int32 = 0
    var errorMessage = ""
    while let field = try reader.nextField() {
      switch field.field {
      case 1 where field.wire == 2:
        var errorReader = TiebaProtoReader(try reader.readBytes())
        while let errorField = try errorReader.nextField() {
          switch errorField.field {
          case 1: errorCode = try errorReader.readInt32()
          case 2: errorMessage = try errorReader.readString()
          case 3: _ = try errorReader.readString()
          default: try errorReader.skip(wire: errorField.wire)
          }
        }
      case 2 where field.wire == 2:
        hasData = true
        try reader.skip(wire: field.wire)
      default:
        try reader.skip(wire: field.wire)
      }
    }
    if errorCode != 0 {
      let message = errorMessage.trimmingCharacters(in: .whitespacesAndNewlines)
      throw TiebaViewModelError(
        code: Double(errorCode),
        message: message.isEmpty ? "加载失败，请稍后重试" : errorMessage
      )
    }
    guard hasData else { throw TiebaForumAPIError.invalidResponse }
  }

  /// 纯强类型直解：`Tieba_FrsPage_FrsPageResponse` → `FrsPageDecoded`（`[TiebaTypedFeedItem]` + `TiebaForumCard` + `[TiebaForumClassify]` + `[TiebaForumBoard]`）。
  static func decodeFrsPageTyped(
    data: Data,
    page: Int,
    forumName: String
  ) throws -> FrsPageDecoded {
    try TiebaHttpClient.checkReadBudget()
    let response: Tieba_FrsPage_FrsPageResponse
    do {
      response = try Tieba_FrsPage_FrsPageResponse(serializedBytes: data)
    } catch {
      throw TiebaForumAPIError.invalidResponse
    }
    if response.hasError, response.error.errorCode != 0 {
      let message = response.error.errorMsg.trimmingCharacters(in: .whitespacesAndNewlines)
      throw TiebaViewModelError(
        code: Double(response.error.errorCode),
        message: message.isEmpty ? "加载失败，请稍后重试" : response.error.errorMsg
      )
    }
    guard response.hasData else { throw TiebaForumAPIError.invalidResponse }
    let payload = response.data
    let forum: Tieba_FrsPage_ForumInfo? = payload.hasForum ? payload.forum : nil

    var userMap: [String: Tieba_User] = [:]
    userMap.reserveCapacity(payload.userList.count)
    for user in payload.userList where user.id != 0 {
      userMap[String(user.id)] = user
    }

    var threads: [TiebaTypedFeedItem] = []
    threads.reserveCapacity(payload.threadList.count)
    for thread in payload.threadList {
      try TiebaHttpClient.checkReadBudget()
      guard !thread.hasAlaInfo else { continue }
      threads.append(typedThread(thread, forum: forum, forumName: forumName, userMap: userMap))
    }

    let hasMore: Bool = payload.hasPage
      ? (payload.page.hasMore_p == 1)
      : (threads.count >= 20)

    var card: TiebaForumCard?
    var rawIsLike: Bool?
    var rawUserLevel: Int?
    var rawSignIn: Bool?
    if let forum, page == 1 {
      var c = TiebaForumCard()
      c.forumId = forum.id != 0 ? String(forum.id) : ""
      c.name = (forum.name.isEmpty ? forumName : forum.name)
        .tiebaWithoutReplacementCharacters
        .trimmingCharacters(in: .whitespacesAndNewlines)
      c.avatar = forum.avatar.trimmingCharacters(in: .whitespacesAndNewlines)
      c.intro = forum.slogan.tiebaWithoutReplacementCharacters
        .trimmingCharacters(in: .whitespacesAndNewlines)
      c.memberCount = max(0, Int(forum.memberNum))
      c.threadCount = max(0, Int(forum.threadNum))
      c.isLike = forum.isLike == 1
      c.levelId = forum.userLevel > 0 ? Int(forum.userLevel) : 0
      c.levelName = forum.levelName.tiebaWithoutReplacementCharacters
        .trimmingCharacters(in: .whitespacesAndNewlines)
      c.curScore = max(0, Int(forum.curScore))
      c.levelupScore = max(0, Int(forum.levelupScore))
      c.tbs = payload.hasAnti
        ? payload.anti.tbs.trimmingCharacters(in: .whitespacesAndNewlines)
        : ""
      if forum.hasSignInInfo, forum.signInInfo.hasUserInfo {
        let user = forum.signInInfo.userInfo
        c.isSignIn = user.isSignIn == 1
        c.contSignNum = max(0, Int(user.contSignNum))
        rawSignIn = user.isSignIn == 1
      }
      card = c
      if forum.isLike != 0 { rawIsLike = forum.isLike == 1 }
      if forum.userLevel > 0 { rawUserLevel = Int(forum.userLevel) }
    }

    let classifies: [TiebaForumClassify] = (forum?.goodClassify ?? []).compactMap { classify in
      let classId = classify.classID != 0 ? classify.classID : Int32(clamping: classify.id)
      let className = decodeHTMLEntities(classify.className.isEmpty ? classify.name : classify.className)
        .tiebaWithoutReplacementCharacters
        .trimmingCharacters(in: .whitespacesAndNewlines)
      guard classId != 0, !className.isEmpty else { return nil }
      return TiebaForumClassify(id: String(classId), name: className)
    }

    let boards: [TiebaForumBoard]? = page == 1
      ? TiebaForumBoards.resolve(navTabInfo: payload.navTabInfo, frsTabInfo: payload.frsTabInfo)
      : nil

    var feedPage = TiebaForumFeedPage()
    feedPage.threads = threads
    feedPage.hasMore = hasMore
    feedPage.card = card
    feedPage.classifies = classifies
    return FrsPageDecoded(
      page: feedPage,
      rawIsLike: rawIsLike,
      rawUserLevel: rawUserLevel,
      rawSignIn: rawSignIn,
      boards: boards
    )
  }

  /// 单条 thread → 纯强类型 `TiebaTypedFeedItem`（零 [String: Any] 装箱）。
  private static func typedThread(
    _ thread: Tieba_ThreadInfo,
    forum: Tieba_FrsPage_ForumInfo?,
    forumName: String,
    userMap: [String: Tieba_User]
  ) -> TiebaTypedFeedItem {
    let authorId: String
    if thread.authorID != 0 {
      authorId = String(thread.authorID)
    } else if thread.hasAuthor, thread.author.id != 0 {
      authorId = String(thread.author.id)
    } else {
      authorId = ""
    }
    // frs/page 实测：thread.author(18) 可能只带扩展/展示字段（154/155），
    // 真正的昵称/头像/等级在同一响应的 user_list(17) 里，由 author_id(56) 关联。
    // 之前只要 hasAuthor 就无条件用内嵌对象，结果整页作者都退化成「吧友」且无头像。
    // 这里合并内嵌与 user_list：优先保留非空基础字段，缺失字段由 user_list 补齐。
    let embeddedAuthor: Tieba_User? = thread.hasAuthor ? thread.author : nil
    let mappedAuthor: Tieba_User? = authorId.isEmpty ? nil : userMap[authorId]
    let author: Tieba_User? = {
      func hasIdentity(_ user: Tieba_User) -> Bool {
        user.id != 0
          || !user.name.isEmpty
          || !user.nameShow.isEmpty
          || !user.portrait.isEmpty
      }
      var resolved: Tieba_User?
      if let embeddedAuthor, hasIdentity(embeddedAuthor) { resolved = embeddedAuthor }
      if let mappedAuthor, hasIdentity(mappedAuthor) {
        guard var merged = resolved else { return mappedAuthor }
        if merged.id == 0 { merged.id = mappedAuthor.id }
        if merged.name.isEmpty { merged.name = mappedAuthor.name }
        if merged.nameShow.isEmpty { merged.nameShow = mappedAuthor.nameShow }
        if merged.portrait.isEmpty { merged.portrait = mappedAuthor.portrait }
        if merged.levelID == 0 { merged.levelID = mappedAuthor.levelID }
        if merged.ip.isEmpty { merged.ip = mappedAuthor.ip }
        if merged.ipAddress.isEmpty { merged.ipAddress = mappedAuthor.ipAddress }
        resolved = merged
      }
      return resolved ?? mappedAuthor ?? embeddedAuthor
    }()
    let authorName = (author?.name ?? "")
      .tiebaWithoutReplacementCharacters
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let authorNameShow: String = {
      if let show = author?.nameShow {
        let cleaned = show.tiebaWithoutReplacementCharacters
          .trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleaned.isEmpty { return cleaned }
      }
      return authorName
    }()

    let idValue = thread.id != 0 ? thread.id : thread.threadID
    let resolvedForumId: String
    if thread.forumID != 0 {
      resolvedForumId = String(thread.forumID)
    } else if thread.hasForumInfo, thread.forumInfo.id != 0 {
      resolvedForumId = String(thread.forumInfo.id)
    } else if let forum, forum.id != 0 {
      resolvedForumId = String(forum.id)
    } else {
      resolvedForumId = ""
    }

    let resolvedForumName: String
    if !thread.forumName.isEmpty {
      resolvedForumName = thread.forumName
    } else if !forumName.isEmpty {
      resolvedForumName = forumName
    } else if thread.hasForumInfo, !thread.forumInfo.name.isEmpty {
      resolvedForumName = thread.forumInfo.name
    } else if let forum, !forum.name.isEmpty {
      resolvedForumName = forum.name
    } else {
      resolvedForumName = ""
    }

    let resolvedForumAvatar: String
    if thread.hasForumInfo, !thread.forumInfo.avatar.isEmpty {
      resolvedForumAvatar = thread.forumInfo.avatar
    } else if let forum, !forum.avatar.isEmpty {
      resolvedForumAvatar = forum.avatar
    } else {
      resolvedForumAvatar = ""
    }

    let lastTimeRaw = thread.lastTime.trimmingCharacters(in: .whitespacesAndNewlines)
    let lastTimeValue: Double = thread.lastTimeInt > 0
      ? Double(thread.lastTimeInt)
      : (Double(lastTimeRaw) ?? 0)
    let zanRaw: Double
    if thread.agreeNum != 0 {
      zanRaw = Double(thread.agreeNum)
    } else if thread.hasAgree {
      zanRaw = Double(thread.agree.agreeNum)
    } else {
      zanRaw = 0
    }
    let zanNum = max(0, zanRaw)

    let medias: [TiebaTypedFeedMedia] = thread.media.compactMap { media in
      let bigPic = media.bigPic.trimmingCharacters(in: .whitespacesAndNewlines)
      let srcPic = media.srcPic.trimmingCharacters(in: .whitespacesAndNewlines)
      let originPic = media.originPic.trimmingCharacters(in: .whitespacesAndNewlines)
      let src = httpsURL(firstNonEmpty(bigPic, srcPic, originPic))
      guard !src.isEmpty else { return nil }
      let originSrc = httpsURL(firstNonEmpty(originPic, bigPic, srcPic))
      let smallSrc = (!srcPic.isEmpty && srcPic != bigPic)
        ? httpsURL(srcPic)
        : ""
      return TiebaTypedFeedMedia(
        src: src,
        smallSrc: smallSrc,
        originSrc: originSrc.isEmpty ? src : originSrc,
        width: Double(media.width),
        height: Double(media.height),
        isLongPic: media.isLongPic == 1,
        showOriginalBtn: media.showOriginalBtn == 1
      )
    }

    let origin: TiebaTypedOriginThread? = thread.hasOriginThreadInfo
      ? TiebaTypedOriginThread(
          threadId: thread.originThreadInfo.tid.trimmingCharacters(in: .whitespacesAndNewlines),
          forumName: thread.originThreadInfo.fname.tiebaWithoutReplacementCharacters
            .trimmingCharacters(in: .whitespacesAndNewlines),
          title: thread.originThreadInfo.title.tiebaWithoutReplacementCharacters
            .trimmingCharacters(in: .whitespacesAndNewlines),
          contentText: thread.originThreadInfo.content
            .map { $0.text.isEmpty ? $0.c : $0.text }
            .joined()
            .tiebaWithoutReplacementCharacters,
          isDeleted: thread.originThreadInfo.isDeleted != 0,
          authorId: thread.originThreadInfo.author.id > 0 ? String(thread.originThreadInfo.author.id) : nil,
          authorName: thread.originThreadInfo.author.name
        )
      : nil

    return TiebaTypedFeedItem(
      id: idValue != 0 ? String(idValue) : "",
      threadId: thread.threadID != 0 ? String(thread.threadID) : "",
      firstPostId: thread.firstPostID != 0 ? String(thread.firstPostID) : "",
      postId: thread.postID != 0 ? String(thread.postID) : "",
      isAd: false,
      isDeleted: thread.isDeleted != 0,
      title: thread.title.tiebaWithoutReplacementCharacters
        .trimmingCharacters(in: .whitespacesAndNewlines),
      abstractText: thread.abstract.map(\.text).joined()
        .tiebaWithoutReplacementCharacters
        .trimmingCharacters(in: .whitespacesAndNewlines),
      forumId: resolvedForumId,
      forumName: resolvedForumName.tiebaWithoutReplacementCharacters
        .trimmingCharacters(in: .whitespacesAndNewlines),
      forumAvatar: resolvedForumAvatar.trimmingCharacters(in: .whitespacesAndNewlines),
      authorId: authorId,
      authorName: authorName,
      authorNameShow: authorNameShow,
      authorPortrait: (author?.portrait ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
      authorLevelId: Double(max(0, author?.levelID ?? 0)),
      authorIP: author.map { firstNonEmpty($0.ipAddress, $0.ip) } ?? "",
      replyNum: Double(max(0, thread.replyNum)),
      viewNum: Double(max(0, thread.viewNum)),
      lastTime: millisDouble(lastTimeValue),
      createTime: millisDouble(Double(thread.createTime)),
      isTop: thread.isTop == 1,
      isGood: thread.isGood == 1,
      isVideo: thread.hasVideoInfo,
      videoPoster: "",
      mediaList: medias,
      zanNum: zanNum,
      shareNum: Double(max(0, thread.shareNum)),
      hasAgree: thread.hasAgree && thread.agree.hasAgree_p == 1,
      isShareThread: thread.isShareThread == 1,
      originThread: origin
    )
  }

  private static func httpsURL(_ value: String) -> String {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return "" }
    let lower = trimmed.lowercased()
    var normalized = trimmed
    if lower.hasPrefix("http://") {
      normalized = "https://" + trimmed.dropFirst("http://".count)
    } else if trimmed.hasPrefix("//") {
      normalized = "https:" + trimmed
    }
    return isAllowedMediaURL(normalized) ? normalized : ""
  }

  private static func isAllowedMediaURL(_ value: String) -> Bool {
    guard let colon = value.firstIndex(of: ":") else { return true }
    let prefix = value[..<colon]
    if prefix.contains("/") || prefix.contains("?") || prefix.contains("#") { return true }
    let scheme = prefix.lowercased()
    return scheme == "https" || scheme == "http"
  }

  private static func millisDouble(_ value: Double) -> Double {
    guard value.isFinite, value > 0 else { return 0 }
    return value >= 100_000_000_000 ? value : value * 1000
  }
}
