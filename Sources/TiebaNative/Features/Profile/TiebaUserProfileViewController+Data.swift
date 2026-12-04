// TiebaUserProfileViewController 的 数据 分片（由 TiebaUserProfileViewController.swift 逐字拆出，行为与原实现完全一致）。
// 拆分纪律：只搬方法/嵌套类型；跨文件访问的 private 成员已放宽为 internal。
import UIKit

extension TiebaUserProfileViewController {
  // MARK: - 数据

  @objc func reload() {
    guard !isLoading else {
      list.endRefreshing()
      return
    }
    guard !uid.isEmpty else {
      list.endRefreshing()
      showState(.error("缺少用户 ID"))
      return
    }
    isLoading = true
    if detail == nil { showState(.loading) }
    Task { @MainActor in
      defer {
        isLoading = false
        isUserRefresh = false
        list.endRefreshing()
      }
      // 列表 tab 校正要在并发前定下来（loadList 一进去就读 activeTab）：回复 tab
      // 只在本人主页存在，别人的主页被指到 replies 时回落贴子（旧实现同判据）。
      if uid != TiebaBackgroundSnapshot.shared.uid, activeTab == "replies" { activeTab = "threads" }
      // 资料卡与第一页列表**并发**（原来 profile → userpost 串两个 RTT，首屏白等
      // 一个来回）。两边都回来后各走各的落地：列表落地在 loadList 里。
      async let profileTask = TiebaProfileAPI.profile(uid: uid)
      async let listTask: Void = loadList(reset: true)
      do {
        let result = try await profileTask
        detail = result
        isFollowing = result.isConcerned
        isOwn = result.uid == TiebaBackgroundSnapshot.shared.uid
        if !isOwn, activeTab == "replies" { activeTab = "threads" }
        // 行还没测量落地时不让位：列表行由 loadList 另路发布，数据到手 ≠ 行能画，
        // 这里提前让位就是页头先画出来、正文空白。
        list.revealWhenReady { [weak self] in
          self?.stateView.isHidden = true
          self?.skeletonView.isHidden = true
          self?.list.isHidden = false
        }
        syncHeader()
        loadForumCardIfNeeded()
        // 标题来自资料卡（路由表标题为空），到数据后让壳重刷一次。
        (parent as? TiebaRouteHostViewController)?.syncNativeScreenChrome()
        await listTask
        if isUserRefresh { TiebaSceneHaptics.fire("toggle") }
      } catch {
        if detail == nil {
          showState(.error(error.localizedDescription))
        } else {
          TiebaStatusPill.shared.show(message: "主页信息刷新失败", style: .error)
        }
      }
    }
  }

  /// 列表加载（reset = 回第 1 页；否则追加下一页）。
  func loadList(reset: Bool) async {
    let seq = reset ? (loadSeq + 1) : loadSeq
    if reset { loadSeq += 1 }
    let tab = activeTab
    if reset { page = 1 }
    let targetPage = reset ? 1 : page + 1
    do {
      let result = try await fetch(tab: tab, page: targetPage)
      guard seq == loadSeq, tab == activeTab else { return }
      if reset {
        rows = result.rows
        rowItems = result.items
        page = 1
        expandedKeys.removeAll()
      } else {
        rows.append(contentsOf: result.rows)
        // 与 rows 严格同序同步追加：rowItems 曾是「整表替换」，翻到第 2 页后
        // 前半段行的点击索引会错位/越界（上一页数据被新页 items 顶掉）。
        rowItems.append(contentsOf: result.items)
        page = targetPage
      }
      hasMore = result.hasMore
      // 吧头像补齐（userPost 不下发吧头像）：命中先写回行，未命中异步拉取后重推。
      if tab != "forums" {
        fillCachedForumAvatars()
        ensureForumAvatars(seq: seq, tab: tab)
      }
      // 分页同页键重推（换页键会整页重测）；刷新/切 tab 才换页键。
      publish(fresh: reset)
      list.footerState = hasMore ? .more : .none
    } catch {
      guard seq == loadSeq, tab == activeTab else { return }
      if reset {
        rows = []
        rowItems = []
        hasMore = false
        page = 1
        publish(fresh: true)
        // 首屏失败由整页错误态/下拉刷新兜底，页脚不再叠一颗点了没反应的「重试」。
        list.footerState = .none
        TiebaStatusPill.shared.show(message: error.localizedDescription, style: .error)
      } else {
        // 翻页失败：页脚留唯一一颗可点的「重试」（点它 = 再触发一次 loadMore）。
        list.footerState = .retry
        TiebaStatusPill.shared.show(message: "加载失败", style: .error)
      }
    }
  }

  struct FetchResult {
    var rows: [[String: Any]]
    var items: [Any]
    var hasMore: Bool
  }

  /// 行源数据（与 rows 同序，用于点击定位；吧 tab 为 nil 占位）。

  func fetch(tab: String, page: Int) async throws -> FetchResult {
    switch tab {
    case "forums":
      let result = try await TiebaProfileAPI.likedForums(uid: uid, page: page)
      return FetchResult(
        rows: result.items.map(forumRow),
        items: result.items,
        hasMore: result.hasMore
      )
    default:
      let result = try await TiebaProfileAPI.posts(
        uid: uid,
        page: page,
        isThread: tab == "threads",
        detail: detail
      )
      let prepared = result.rows.map { row -> [String: Any] in
        var next = row
        next["kind"] = TiebaKindRowKind.feed.rawValue
        next["timeType"] = "create"
        next["showForumPill"] = true
        // 正文列与头像左对齐（与动态流/搜索同一档；偏好 cardContentFlush 是总开关）
        next["flushContent"] = true
        next["expanded"] = expandedKeys.contains(rowKey(row))
        next["closeMenuOptions"] = ["block", "copy-title"]
        next["imageContextMenu"] = true
        next.merge(TiebaFeedRowPreferences.current()) { _, new in new }
        return next
      }
      return FetchResult(rows: prepared, items: result.rows, hasMore: result.hasMore)
    }
  }

  func rowKey(_ row: [String: Any]) -> String {
    "\(TiebaSimpleRowParser.string(row["threadId"]) ?? "")-\(TiebaSimpleRowParser.string(row["firstPostId"]) ?? "")"
  }

  /// 吧头像补齐：userPost 接口不下发吧头像（行内 `forumAvatar` 恒空），与浏览记录 /
  /// 我的收藏同一做法——按 forumId 优先、退 `n:<吧名>` 走全站缓存，未命中现拉。
  func ensureForumAvatars(seq: Int, tab: String) {
    let pending = TiebaForumAvatarCache.entries(
      from: rows.map {
        (
          forumId: TiebaSimpleRowParser.string($0["forumId"]) ?? "",
          forumName: TiebaSimpleRowParser.string($0["forumName"]) ?? ""
        )
      }
    )
    guard !pending.isEmpty else { return }
    TiebaForumAvatarCache.shared.ensure(entries: pending) { [weak self] in
      // 旧实现后到不覆盖新页：页序号/分段变过就当本次回调没发生（同 loadList 守卫）。
      guard let self, self.loadSeq == seq, self.activeTab == tab else { return }
      self.scheduleAvatarRepublish(seq: seq, tab: tab)
    }
  }

  /// 补齐后的重推必须换页键：图只随换行重建（同行重配会保留在途/旧图，见
  /// TiebaFeedRowView.configureChip），而 ensure 每个 key 各回调一次（2 并发 +
  /// 120ms 间隔），逐次换键会连闪——尾部合并成一次。
  func scheduleAvatarRepublish(seq: Int, tab: String) {
    avatarRepublishWork?.cancel()
    let work = DispatchWorkItem { [weak self] in
      guard let self, self.loadSeq == seq, self.activeTab == tab, !self.rows.isEmpty
      else { return }
      self.fillCachedForumAvatars()
      self.publish(fresh: true)
    }
    avatarRepublishWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
  }

  /// 缓存命中即写回行字典（只补空值），行模型与吧徽章点击都按同一份行数据取。
  func fillCachedForumAvatars() {
    for index in rows.indices {
      let row = rows[index]
      guard (TiebaSimpleRowParser.string(row["forumAvatar"]) ?? "").isEmpty,
        let key = TiebaForumAvatarCache.key(
          forumId: TiebaSimpleRowParser.string(row["forumId"]) ?? "",
          forumName: TiebaSimpleRowParser.string(row["forumName"]) ?? ""
        )
      else { continue }
      let avatar = TiebaForumAvatarCache.shared.cached(key: key)
      if !avatar.isEmpty { rows[index]["forumAvatar"] = avatar }
    }
  }

  func forumRow(_ forum: TiebaProfileForum) -> [String: Any] {
    var row: [String: Any] = [
      "kind": TiebaKindRowKind.simple.rawValue,
      "variant": "user",
      "a11y": "\(forum.forumName)吧",
      "avatar": forum.avatar,
      "avatarInitial": String(forum.forumName.prefix(2)),
      "avatarSize": 36,
      "title": "\(forum.forumName)吧",
      "titleSize": 14,
      "titleWeight": 600,
      "subtitle": forum.levelName,
      "subtitleSize": 11,
      "subtitleWeight": 400,
      "subtitleMarginTop": Double(TiebaDesignSystem.Space.xxs),
      "chevron": true,
      // 单层缩进：列表 horizontalInset 恒 0，16pt 只由 paddingH 产出一层；
      // 行卡圆角/间距沿统一令牌（16 / 4 / 8），不再用 20/10 这类散值。
      "marginV": Double(TiebaDesignSystem.Space.xs),
      "paddingH": Double(Metrics.contentInsetH),
      "paddingV": 12,
      "gap": Double(TiebaDesignSystem.Space.s),
      "radius": Double(TiebaDesignSystem.Radius.card),
    ]
    row.merge(TiebaRowTheme.colors()) { _, new in new }
    return row
  }

  // MARK: - 发布

  func publish(fresh: Bool) {
    // 双缩进根因：这里曾给「关注的吧」再叠 10pt 列表内缩，行内 paddingH 又是一层，
    // 内容列比页头多缩 22pt。现在列表内缩恒 0，16pt 只由行内 paddingH 产出一层。
    list.horizontalInset = 0
    driver.updateWidth(list.bounds.width - list.horizontalInset * 2)
    driver.publish(fresh: fresh) { [weak self] () -> [[String: Any]] in
      guard let self else { return [] }
      return displayRows()
    }
  }

  /// 显示序列：吧内等级行（可选）固定第 0 行，其后是数据行（或空态占位行）。
  /// rows/rowItems 本身不插行，点击索引统一走 contentIndex(for:)，避免整套索引错位。
  func displayRows() -> [[String: Any]] {
    let content = rows.isEmpty ? emptyRows() : rows
    guard let cardRow = forumCardRow else { return content }
    return [cardRow] + content
  }

  var forumCardRow: [String: Any]? {
    guard let card = forumCard else { return nil }
    var row: [String: Any] = [
      "kind": TiebaKindRowKind.simple.rawValue,
      "variant": "user",
      "a11y": "在本吧等级 Lv.\(card.levelId)",
      "avatar": card.forumAvatar,
      "avatarInitial": String(card.forumName.prefix(2)),
      "avatarSize": 36,
      "title": "在本吧等级 Lv.\(card.levelId)",
      "titleSize": 14,
      "titleWeight": 600,
      "subtitle": forumCardSubtitle(card),
      "subtitleSize": 11,
      "subtitleWeight": 400,
      "subtitleMarginTop": Double(TiebaDesignSystem.Space.xxs),
      "chevron": true,
      "marginV": Double(TiebaDesignSystem.Space.xs),
      "paddingH": Double(Metrics.contentInsetH),
      "paddingV": 12,
      "gap": Double(TiebaDesignSystem.Space.s),
      "radius": Double(TiebaDesignSystem.Radius.card),
    ]
    row.merge(TiebaRowTheme.colors()) { _, new in new }
    return row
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
    Task { @MainActor in
      do {
        forumCard = try await TiebaUserCardAPI.userForumInfo(
          forumId: forumId,
          portrait: portrait
        )
        publish(fresh: true)
        (parent as? TiebaRouteHostViewController)?.syncNativeScreenChrome()
      } catch {
        // 降级：不展示吧内等级（无数据隐藏），主页其余功能不受影响。
        forumCard = nil
      }
    }
  }

  /// 空 tab 的占位行（列表头仍在，滚动不塌）。
  func emptyRows() -> [[String: Any]] {
    let description: String
    switch activeTab {
    case "replies": description = "还没有回复"
    case "forums": description = "还没有关注的吧"
    default: description = "还没有发过贴子"
    }
    return [
      TiebaEmptyPlaceholderRow.make(
        a11y: "暂无内容",
        icon: "tray",
        title: "暂无内容",
        subtitle: description
      )
    ]
  }

}
