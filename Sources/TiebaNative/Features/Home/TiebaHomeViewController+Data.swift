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
        // 头像走 TiebaForumAvatarCache 内存命中（不再解析整张 forum_avatars_v1 JSON）。
        if item.avatar.isEmpty,
          let key = TiebaForumAvatarCache.key(forumId: row.forumId, forumName: row.forumName)
        {
          item.avatar = TiebaForumAvatarCache.shared.cached(key: key)
        }
        return item
      }
      self.refreshHistoryHeader()
      // 未命中内存缓存的吧头像异步补齐；回来后只补空头像并刷 header，不重建列表。
      let missing = self.recentForums
        .filter { $0.avatar.isEmpty }
        .map { (forumId: $0.forumId, forumName: $0.forumName) }
      let pending = TiebaForumAvatarCache.entries(from: missing)
      guard !pending.isEmpty else { return }
      TiebaForumAvatarCache.shared.ensure(entries: pending) { [weak self] in
        guard let self else { return }
        var changed = false
        for index in self.recentForums.indices {
          guard self.recentForums[index].avatar.isEmpty else { continue }
          let forum = self.recentForums[index]
          guard let key = TiebaForumAvatarCache.key(
            forumId: forum.forumId, forumName: forum.forumName
          ) else { continue }
          let avatar = TiebaForumAvatarCache.shared.cached(key: key)
          if !avatar.isEmpty {
            self.recentForums[index].avatar = avatar
            changed = true
          }
        }
        if changed { self.refreshHistoryHeader() }
      }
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
    // 同一账号已有在途请求：不丢弃刷新请求，而是登记待补拉（force 合并保留），
    // 在飞首屏收尾后立刻重入（同 MessageList 的 pending reload 模式）。
    if followedForumsUid == uid, followedForumsTask != nil {
      pendingFollowedForumsRefresh = true
      if force { pendingFollowedForumsForceRefresh = true }
      if isUserRefresh { pendingFollowedForumsUserRefresh = true }
      endRefreshingAndRestoreTopIfNeeded()
      return
    }
    // 账号已变（切号/登出）：旧账号请求立即作废（cancel + 响应按 uid 丢弃），新账号的
    // 请求照发 —— 否则旧 in-flight 会把切号后的重拉挡在门外，旧账号列表随后覆写到新屏。
    followedForumsTask?.cancel()
    followedForumsTask = nil
    let accountChanged = followedForumsUid != uid
    followedForumsUid = uid
    pendingFollowedForumsRefresh = false
    pendingFollowedForumsForceRefresh = false
    pendingFollowedForumsUserRefresh = false
    followedForumsGeneration += 1
    let generation = followedForumsGeneration
    guard isLoggedIn else {
      isLoading = false
      isUserRefresh = false
      endRefreshingAndRestoreTopIfNeeded()
      forums = []
      showState(compactLoginState)
      return
    }
    if accountChanged, !forums.isEmpty {
      // 切号：旧账号关注列表不能留在屏上（加载失败时会永久残留旧账号行）。
      forums = []
      lastAppliedForumSignatures = [:]
      hasLoadedOnce = false
      showState(.loading)
    }
    isLoading = true
    if forums.isEmpty, !hasLoadedOnce { showState(.loading) }
    followedForumsTask = Task { @MainActor [weak self] in
      guard let self else { return }
      defer {
        // 切号/重发后旧请求的收尾不得碰新请求的状态（新请求可能已经在飞）。
        if !Task.isCancelled, self.followedForumsGeneration == generation,
          self.followedForumsUid == uid
        {
          self.followedForumsTask = nil
          self.isLoading = false
          self.endRefreshingAndRestoreTopIfNeeded()
          let shouldReload = self.pendingFollowedForumsRefresh
          let forceReload = self.pendingFollowedForumsForceRefresh
          let userRefresh = self.pendingFollowedForumsUserRefresh
          self.pendingFollowedForumsRefresh = false
          self.pendingFollowedForumsForceRefresh = false
          self.pendingFollowedForumsUserRefresh = false
          if shouldReload {
            self.isUserRefresh = userRefresh
            self.loadFollowedForums(force: forceReload)
          } else {
            self.isUserRefresh = false
          }
        }
      }
      do {
        let list = try await TiebaFollowedForums.fetchAll(force: force)
        // 响应落地前再校验账号：切号后旧账号列表不能覆写新账号的屏（B8）。
        guard !Task.isCancelled, generation == self.followedForumsGeneration,
          uid == TiebaUserAPI.uid
        else { return }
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
        guard !Task.isCancelled, generation == self.followedForumsGeneration,
          uid == TiebaUserAPI.uid
        else { return }
        let message = TiebaErrorCopy.message(for: error)
        if forums.isEmpty {
          showState(compactState(
            image: "exclamationmark.triangle",
            text: TiebaErrorCopy.isOffline(error) ? "网络不可用" : "加载失败",
            secondary: message,
            buttonID: "retry",
            buttonTitle: "重试",
            buttonIcon: "arrow.clockwise"
          ), animated: true)
        } else {
          TiebaStatusPill.shared.show(
            message: TiebaErrorCopy.isOffline(error) ? "网络不可用，请检查连接后重试" : message,
            style: .error
          )
        }
        if isUserRefresh { TiebaSceneHaptics.fire("action-fail") }
      }
    }
  }

  private func forumSignature(_ forum: TiebaForumInfo) -> String {
    "\(forum.displayName)|\(forum.avatar)|\(forum.memberCount)|\(forum.levelId)|\(forum.isSign)"
  }

  func applyList(animated: Bool = false) {
    displayedForums = sortedForums()
    let currentIdentifiers = dataSource?.snapshot().itemIdentifiers
    var snapshot = NSDiffableDataSourceSnapshot<String, String>()
    snapshot.appendSections(["main"])
    if activeState != nil {
      // 有状态就是"列表里只有状态这一项"：列表保持可见（下拉刷新因此始终可达）。
      snapshot.appendItems([Self.stateItemID], toSection: "main")
      lastAppliedForumSignatures = [:]
      // 状态项内容由 stateView 就地更新；标识未变时无需再次 apply。
      guard currentIdentifiers != snapshot.itemIdentifiers else { return }
      dataSource?.apply(snapshot, animatingDifferences: false)
      return
    }
    let ids = displayedForums.map(\.forumId)
    snapshot.appendItems(ids, toSection: "main")
    let signatures = Dictionary(
      displayedForums.map { ($0.forumId, forumSignature($0)) },
      uniquingKeysWith: { _, last in last }
    )
    let sameIdentifiers = currentIdentifiers == snapshot.itemIdentifiers
    if sameIdentifiers {
      // 同 ID 列表：只重载内容真正变化的行；全都没变就跳过整次 apply。
      let changedIds = ids.filter { lastAppliedForumSignatures[$0] != signatures[$0] }
      lastAppliedForumSignatures = signatures
      guard !changedIds.isEmpty else { return }
      snapshot.reloadItems(changedIds)
    } else {
      lastAppliedForumSignatures = signatures
    }
    let shouldAnimate = animated
      && TiebaReduceMotion.allowsDecorations
      && view.window != nil
      && entrancePending == false
    // 用 diffable 自带动画代替整屏 collectionView 交叉溶解（避免离屏合成掉帧）。
    dataSource?.apply(snapshot, animatingDifferences: shouldAnimate)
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
      TiebaReduceMotion.allowsDecorations,
      view.window != nil
    {
      stateView.alpha = 0
      applyState()
      TiebaMotionSpec.snappy { self.stateView.alpha = 1 }
    } else {
      applyState()
      stateView.alpha = 1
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
    avatarView.isHidden = loggedIn == false
    signedOutAvatarGlyph.isHidden = loggedIn
    if loggedIn {
      let uid = TiebaUserAPI.uid
      if let cached = cachedAccountAvatar, cached.uid == uid {
        avatarView.configure(
          url: TiebaSimpleRowParser.avatarURL(cached.portrait)?.absoluteString ?? "",
          initial: cached.initials
        )
      } else {
        avatarView.configure(url: "", initial: uid.isEmpty ? "吧" : "贴")
      }
      // 账号档案缓存是 KV JSON：放后台解析，回来只刷头像（不阻塞出现/切号帧）。
      loadAccountAvatarAsync(uid: uid)
    } else {
      accountAvatarTask?.cancel()
      accountAvatarTask = nil
      cachedAccountAvatar = nil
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

  /// 后台解析账号档案（KV JSON）后回主线程刷新顶栏头像；只接受当前登录 uid 的结果。
  func loadAccountAvatarAsync(uid: String) {
    accountAvatarTask?.cancel()
    accountAvatarTask = Task { @MainActor [weak self] in
      let info = await Task.detached(priority: .userInitiated) {
        () -> (uid: String, portrait: String, initials: String) in
        let account = TiebaUserAPI.currentAccount()
        return (account?.uid ?? uid, account?.portrait ?? "", account?.initials ?? "吧")
      }.value
      guard let self, !Task.isCancelled, self.isLoggedIn, TiebaUserAPI.uid == info.uid else { return }
      self.cachedAccountAvatar = info
      self.avatarView.configure(
        url: TiebaSimpleRowParser.avatarURL(info.portrait)?.absoluteString ?? "",
        initial: info.initials
      )
    }
  }

  // MARK: - 排序偏好（page-private 键；共享偏好只读）

  /// 异步读排序偏好：KV 点查/偏好读取放后台，避免 viewDidLoad 主线程等库。
  func loadSortModeAsync() {
    let key = Self.sortKey
    Task { @MainActor [weak self] in
      let raw = await Task.detached(priority: .userInitiated) { () -> String in
        if let raw = TiebaKvStore.shared.get(key: key) { return raw }
        return TiebaPreferenceSnapshot.string("forumSortMode") ?? "level"
      }.value
      guard let self, !self.sortModeTouched else { return }
      let loaded = SortMode(rawValue: raw) ?? .level
      guard loaded != self.sortMode else { return }
      self.sortMode = loaded
      self.applySignButton()
      self.applyList()
    }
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
  /// 两个静态缓存共用一把锁：最近访问快照（异步化后读写会跨线程，必须互斥）。
  /// 头像不再解析整张 forum_avatars_v1 JSON：回主线程后按 key 查 TiebaForumAvatarCache 内存表。
  struct Cache {
    var recent: (stamp: Double, count: Int, items: [TiebaHomeRecentForumRow])?
  }

  static let cache = TiebaMutex<Cache>(Cache())

  /// 异步读最近访问（visit_history 表，type=forum，时间倒序 + 吧名去重，最多 limit 条）：
  /// 命中 (MAX(timestamp), COUNT(*)) 快照时跳过重装箱。
  static func load(limit: Int = 20) async -> [TiebaHomeRecentForumRow] {
    guard let read = await readRecentRows() else { return [] }
    let cached = cache.withLock { state -> [TiebaHomeRecentForumRow]? in
      guard let recent = state.recent, recent.stamp == read.stamp, recent.count == read.count
      else { return nil }
      return recent.items
    }
    if let cached { return Array(cached.prefix(limit)) }

    var seen = Set<String>()
    var items: [TiebaHomeRecentForumRow] = []
    for row in read.rows {
      guard !row.forumName.isEmpty, seen.insert(row.forumName).inserted else { continue }
      items.append(row)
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

  // 旧的全量 KV JSON 解析（avatarMapIfNeeded）已移除：头像由 TiebaForumAvatarCache 内存表提供。
}