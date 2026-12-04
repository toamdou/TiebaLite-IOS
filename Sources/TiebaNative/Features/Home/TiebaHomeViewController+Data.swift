// TiebaHomeViewController 的 数据/状态 分片（由 TiebaHomeViewController.swift 逐字拆出，行为与原实现完全一致）。
// 拆分纪律：只搬方法/嵌套类型；跨文件访问的 private 成员已放宽为 internal。
import SQLite3
import UIKit

extension TiebaHomeViewController {

  /// 最近访问异步加载（U3-1）：SQL 读走 TiebaSQLite 的串行 IO 队列，主线程只做
  /// 装箱与 header 刷新。首帧可为空，读完后 `refreshHistoryHeader()` 补上 —— 与旧
  /// 行为（ появляется 即已就绪）的差异只在一帧内，且不阻塞首屏。
  func loadRecentForums() {
    // 旧实现只在已登录分支渲染最近访问：未登录态不出药丸行（偏好显式开启也不出）。
    guard isLoggedIn,
      TiebaPreferenceSnapshot.bool("homePageShowHistoryForum", default: true)
    else {
      recentForumsTask?.cancel()
      recentForums = []
      refreshHistoryHeader()
      return
    }
    // 旧的未完成读取直接取消：连续 viewWillAppear / 刷新只保留最后一次结果。
    recentForumsTask?.cancel()
    recentForumsTask = Task { [weak self] in
      let rows = await TiebaHomeRecentForumsLoader.load(limit: 20)
      // 取消（页面已走 / 又发起了新读取）或已销毁 ⇒ 不写 UI。
      guard let self, !Task.isCancelled else { return }
      self.recentForums = rows.map { row in
        var item = RecentForum()
        item.forumName = row.forumName
        item.forumId = row.forumId
        item.avatar = row.avatar
        return item
      }
      self.refreshHistoryHeader()
    }
  }

  func sortedForums() -> [TiebaForumInfo] {
    forums.sorted { lhs, rhs in
      if sortMode == .name {
        return lhs.forumName.localizedStandardCompare(rhs.forumName) == .orderedAscending
      }
      return lhs.levelId > rhs.levelId
    }
  }

  // MARK: - 数据

  /// force = 用户主动刷新/签到后：跳过原生缓存直连服务端。
  func loadFollowedForums(force: Bool = false) {
    let uid = TiebaUserAPI.uid
    // 同一账号已有在途请求：沿用原「只保留一次」语义（下拉刷新把转圈收掉）。
    // 账号已变（切号/登出）：旧账号请求立即作废（cancel + 响应按 uid 丢弃），新账号的
    // 请求照发 —— 否则旧 in-flight 会把切号后的重拉挡在门外，旧账号列表随后覆写到新屏。
    if followedForumsUid == uid, followedForumsTask != nil {
      refreshControl.endRefreshing()
      return
    }
    followedForumsTask?.cancel()
    followedForumsTask = nil
    followedForumsUid = uid
    guard isLoggedIn else {
      isLoading = false
      refreshControl.endRefreshing()
      forums = []
      showState(compactLoginState)
      return
    }
    isLoading = true
    if forums.isEmpty, !hasLoadedOnce { showState(.loading) }
    followedForumsTask = Task { @MainActor in
      defer {
        // 切号后旧请求的收尾不得碰新账号的状态（新请求可能已经在飞）。
        if self.followedForumsUid == uid {
          self.followedForumsTask = nil
          isLoading = false
          isUserRefresh = false
          refreshControl.endRefreshing()
        }
      }
      do {
        let list = try await TiebaFollowedForums.fetchAll(force: force)
        // 响应落地前再校验账号：切号后旧账号列表不能覆写新账号的屏（B8）。
        guard uid == TiebaUserAPI.uid else { return }
        forums = list
        loadedDay = TiebaFollowedForums.today()
        hasLoadedOnce = true
        if forums.isEmpty {
          showState(compactState(
            image: "tray",
            text: "还没有关注的贴吧",
            secondary: "去动态页发现感兴趣的贴吧",
            buttonID: "retry",
            buttonTitle: "刷新",
            buttonIcon: "arrow.clockwise"
          ), animated: true)
        } else {
          startEntrance()
          showList(animated: true)
        }
        if isUserRefresh { TiebaSceneHaptics.fire("action-success") }
      } catch {
        guard uid == TiebaUserAPI.uid else { return }
        if forums.isEmpty {
          showState(compactState(
            image: "wifi.exclamationmark",
            text: "加载失败",
            secondary: error.localizedDescription,
            buttonID: "retry",
            buttonTitle: "重试",
            buttonIcon: "arrow.clockwise"
          ), animated: true)
        } else {
          TiebaStatusPill.shared.show(message: "加载失败", style: .error)
        }
        if isUserRefresh { TiebaSceneHaptics.fire("action-fail") }
      }
    }
  }

  func applyList(animated: Bool = false) {
    displayedForums = sortedForums()
    var snapshot = NSDiffableDataSourceSnapshot<String, String>()
    snapshot.appendSections(["main"])
    if activeState != nil {
      // 有状态就是"列表里只有状态这一项"：列表保持可见（下拉刷新因此始终可达）。
      snapshot.appendItems([Self.stateItemID], toSection: "main")
    } else {
      snapshot.appendItems(displayedForums.map(\.forumId), toSection: "main")
      if snapshot.itemIdentifiers.isEmpty == false,
        snapshot.itemIdentifiers == dataSource?.snapshot().itemIdentifiers
      {
        snapshot.reloadItems(snapshot.itemIdentifiers)
      }
    }
    let shouldAnimate = animated
      && UIAccessibility.isReduceMotionEnabled == false
      && view.window != nil
      && entrancePending == false
    if shouldAnimate {
      UIView.transition(
        with: collectionView,
        duration: TiebaAnimationDuration.stateChange,
        options: [.transitionCrossDissolve, .allowUserInteraction],
        animations: {
          _ = self.dataSource?.apply(snapshot, animatingDifferences: false)
        }
      )
    } else {
      dataSource?.apply(snapshot, animatingDifferences: false)
    }
  }

  // MARK: - 状态

  /// 状态 = 列表的一项（改前：stateView 显示 + collectionView 隐藏，两套视图轮流占位；
  /// 空态下下拉刷新不可达，只能靠状态块里的「刷新」按钮兜底）。
  func showState(_ state: TiebaState, animated: Bool = false) {
    let wasShowingContent = activeState == nil
    activeState = state
    stateView.isHidden = false
    let applyState = {
      self.stateView.state = state
      if case .loading = state { return }
      // 系统 ContentUnavailableView 层级 + 更小的符号；避开大图与大阴影 CTA。
      self.stateView.imageSize = 30
      self.stateView.imageColor = TiebaHomeAccessibleColor.tertiaryIcon
      self.stateView.textStyle = "headline"
      self.stateView.textWeight = "semibold"
      self.stateView.secondaryStyle = "subheadline"
      self.stateView.secondaryColor = TiebaHomeAccessibleColor.secondaryText
    }
    if animated, wasShowingContent == false,
      UIAccessibility.isReduceMotionEnabled == false,
      view.window != nil
    {
      UIView.transition(
        with: stateView,
        duration: TiebaAnimationDuration.stateChange,
        options: [.transitionCrossDissolve, .allowUserInteraction],
        animations: applyState
      )
    } else {
      applyState()
    }
    applyList(animated: animated && wasShowingContent)
  }

  func showList(animated: Bool = false) {
    let hadState = activeState != nil
    activeState = nil
    applyList(animated: animated && hadState)
  }

  func compactState(
    image: String,
    text: String,
    secondary: String?,
    buttonID: String,
    buttonTitle: String,
    buttonIcon: String?
  ) -> TiebaState {
    var raw: [String: Any] = [
      "id": buttonID,
      "title": buttonTitle,
      "style": "bordered",
      "capsule": true,
    ]
    if let buttonIcon { raw["icon"] = buttonIcon }
    return .custom(
      image: image,
      text: text,
      secondary: secondary,
      buttons: [TiebaStateButton(raw: raw)]
    )
  }

  var compactLoginState: TiebaState {
    compactState(
      image: "person.crop.circle",
      text: "尚未登录",
      secondary: "登录后查看关注的贴吧和最新动态",
      buttonID: "login",
      buttonTitle: "登录百度账号",
      buttonIcon: "person.crop.circle.badge.checkmark"
    )
  }

  /// 未登录：头像用克制的 SF 占位；列表换成紧凑、玻璃 CTA 的登录引导。
  func applyLoginState(animated: Bool = false) {
    let loggedIn = isLoggedIn
    let previousState = lastAppliedLoginState
    lastAppliedLoginState = loggedIn
    let account = TiebaUserAPI.currentAccount()
    avatarView.isHidden = loggedIn == false
    signedOutAvatarGlyph.isHidden = loggedIn
    if loggedIn {
      avatarView.configure(
        url: TiebaSimpleRowParser.avatarURL(account?.portrait ?? "")?.absoluteString ?? "",
        initial: account?.initials ?? "吧"
      )
    } else {
      avatarView.configure(url: "", initial: "")
    }
    avatarControl.accessibilityLabel = loggedIn ? "个人中心" : "登录百度账号"
    avatarControl.accessibilityHint = loggedIn ? "打开我的主页" : "前往登录"
    guard loggedIn else {
      forums = []
      showState(compactLoginState, animated: animated)
      if previousState == true, animated {
        TiebaSceneHaptics.fire("toggle")
      }
      return
    }
    if previousState == false, animated {
      TiebaSceneHaptics.fire("action-success")
    }
  }

  // MARK: - 排序偏好（page-private 键；共享偏好只读）

  func loadSortMode() -> SortMode {
    if let raw = TiebaKvStore.shared.get(key: Self.sortKey) {
      return SortMode(rawValue: raw) ?? .level
    }
    return SortMode(rawValue: TiebaPreferenceSnapshot.string("forumSortMode") ?? "level") ?? .level
  }
}

// MARK: - 最近访问异步读取（U3-1）
//
// 原实现 `readRecentForums()` 在 viewWillAppear 主线程同步 query：探针 + 整表排序 +
// 头像 KV 的 JSON 解。主库被旧实现的 synchronous=FULL 事务占用时主线程最多等
// busy_timeout（1s），一帧掉光。现在：SQL 全部走 TiebaSQLite 的串行 IO 队列
// （readAsync），回主线程只做装箱 + 刷历史头（首帧可先空、加载后刷新，行为一致）；
// 两个静态缓存（最近访问 / 头像映射）收进一个 TiebaMutex，后台读路径也能安全命中。

private struct TiebaHomeRecentForumRow: Sendable {
  var forumName = ""
  var forumId = ""
  var avatar = ""
}
private enum TiebaHomeRecentForumsLoader {
  /// 两个静态缓存共用一把锁：最近访问快照 + 头像 KV 解析结果。
  /// （原实现是主线程专属的 static var；异步化后读写会跨线程，必须互斥。）
  struct Cache {
    var recent: (stamp: Double, count: Int, items: [TiebaHomeRecentForumRow])?
    var avatarRaw: String?
    var avatarMap: [String: String] = [:]
  }

  static let cache = TiebaMutex<Cache>(Cache())

  /// 异步读最近访问（visit_history 表，type=forum，时间倒序 + 吧名去重，最多 limit 条）：
  /// 返回时头像已回填。命中 (MAX(timestamp), COUNT(*)) 快照时跳过重装箱。
  static func load(limit: Int = 20) async -> [TiebaHomeRecentForumRow] {
    guard let read = await readRecentRows() else { return [] }
    let cached = cache.withLock { state -> [TiebaHomeRecentForumRow]? in
      guard let recent = state.recent, recent.stamp == read.stamp, recent.count == read.count
      else { return nil }
      return recent.items
    }
    if let cached { return Array(cached.prefix(limit)) }

    let avatarMap = avatarMapIfNeeded()
    var seen = Set<String>()
    var items: [TiebaHomeRecentForumRow] = []
    for row in read.rows {
      guard !row.forumName.isEmpty, seen.insert(row.forumName).inserted else { continue }
      var item = row
      if item.avatar.isEmpty {
        let key = item.forumId.isEmpty || item.forumId == "0" ? "n:\(item.forumName)" : item.forumId
        item.avatar = avatarMap[key] ?? ""
      }
      items.append(item)
      if items.count >= limit { break }
    }
    cache.withLock { $0.recent = (read.stamp, read.count, items) }
    return items
  }

  /// SQL 读：探针与明细在同一个 readAsync 调用内完成 —— 都在 TiebaSQLite 的
  /// 串行 IO 队列上执行，主线程既不阻塞也不持锁。
  static func readRecentRows() async -> (stamp: Double, count: Int, rows: [TiebaHomeRecentForumRow])? {
    do {
      return try await TiebaSQLite.shared.readAsync(database: TiebaSQLite.mainDatabase) { db in
        var stamp: Double = 0
        var count = 0
        if let probe = TiebaSQLiteCore.prepare(
          db,
          "SELECT MAX(timestamp) AS ts, COUNT(*) AS n FROM visit_history WHERE type = 'forum'"
        ) {
          defer { sqlite3_finalize(probe) }
          if sqlite3_step(probe) == SQLITE_ROW {
            stamp = sqlite3_column_double(probe, 0)
            count = Int(sqlite3_column_int64(probe, 1))
          }
        }
        guard let statement = TiebaSQLiteCore.prepare(
          db,
          // LIMIT：历史表随使用无限增长；ORDER BY 保证取到的是最新几条。
          "SELECT forum_name, forum_id, avatar FROM visit_history WHERE type = 'forum' ORDER BY timestamp DESC, id DESC LIMIT 60"
        ) else { return (stamp, count, [TiebaHomeRecentForumRow]()) }
        defer { sqlite3_finalize(statement) }
        var rows: [TiebaHomeRecentForumRow] = []
        while sqlite3_step(statement) == SQLITE_ROW {
          rows.append(
            TiebaHomeRecentForumRow(
              forumName: TiebaSQLiteCore.columnString(statement, 0) ?? "",
              forumId: TiebaSQLiteCore.columnString(statement, 1) ?? "",
              avatar: TiebaSQLiteCore.columnString(statement, 2) ?? ""
            )
          )
        }
        return (stamp, count, rows)
      }
    } catch {
      return nil
    }
  }

  /// 全站吧头像磁盘缓存（旧实现写的同一份 KV，只读）：原文相同直接复用解析结果
  /// （比较字符串 ≪ 解 JSON）。TiebaKvStore 内部有锁，可安全在 IO 队列上调用。
  static func avatarMapIfNeeded() -> [String: String] {
    guard let raw = TiebaKvStore.shared.get(key: "forum_avatars_v1") else { return [:] }
    let cached = cache.withLock { state -> [String: String]? in
      state.avatarRaw == raw ? state.avatarMap : nil
    }
    if let cached { return cached }
    guard let data = raw.data(using: .utf8),
      let object = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Any]]
    else { return [:] }
    var out: [String: String] = [:]
    for (key, value) in object {
      if let avatar = value["avatar"] as? String, !avatar.isEmpty { out[key] = avatar }
    }
    cache.withLock { state in
      state.avatarRaw = raw
      state.avatarMap = out
    }
    return out
  }
}