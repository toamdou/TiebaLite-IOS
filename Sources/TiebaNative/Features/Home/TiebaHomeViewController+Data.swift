// TiebaHomeViewController 的 数据/状态 分片（由 TiebaHomeViewController.swift 逐字拆出，行为与原实现完全一致）。
// 拆分纪律：只搬方法/嵌套类型；跨文件访问的 private 成员已放宽为 internal。
import SQLite3
import UIKit

extension TiebaHomeViewController {

  /// 最近访问异步加载（U3-1）：SQL 读走 TiebaSQLite 的串行 IO 队列，主线程只做
  /// 装箱与 header 刷新。首帧可为空，读完后 `refreshHistoryHeader()` 补上 —— 与旧
  /// 行为（出现即已就绪）的差异只在一帧内，且不阻塞首屏。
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
    let uid = TiebaUserAPI.uid
    let generation = accountGeneration
    recentForumsTask = Task { [weak self] in
      let rows = await TiebaHomeRecentForumsLoader.load(uid: uid, limit: 20)
      // 取消（页面已走 / 又发起了新读取）或已销毁 ⇒ 不写 UI。
      guard let self, !Task.isCancelled, self.accountGeneration == generation, uid == TiebaUserAPI.uid else { return }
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
        guard let self, self.accountGeneration == generation, uid == TiebaUserAPI.uid else { return }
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

  /// 字段级相等：`TiebaForumInfo` 未声明 Equatable，这里显式覆盖所有展示/排序输入
  /// 字段（含 levelName），避免局部刷新漏判或误判。
  func forumFieldsEqual(_ lhs: TiebaForumInfo, _ rhs: TiebaForumInfo) -> Bool {
    lhs.forumId == rhs.forumId
      && lhs.forumName == rhs.forumName
      && lhs.avatar == rhs.avatar
      && lhs.memberCount == rhs.memberCount
      && lhs.levelId == rhs.levelId
      && lhs.levelName == rhs.levelName
      && lhs.isSign == rhs.isSign
  }

  func forumsEqual(_ lhs: [TiebaForumInfo], _ rhs: [TiebaForumInfo]) -> Bool {
    guard lhs.count == rhs.count else { return false }
    for index in lhs.indices where !forumFieldsEqual(lhs[index], rhs[index]) {
      return false
    }
    return true
  }

  /// 下次 applyList 需重配全部在屏行（主题/字号/外观档变化）。只清内容快照，
  /// 保留最后 ID 列表以便走「同 ID 仅 reload 变化项」的 diffable 局部更新。
  func invalidateAppliedForumsCache() {
    lastAppliedForums = []
    lastAppliedContextSignature = ""
    lastAppliedRecentSignature = ""
    lastAppliedListTitleSignature = ""
  }

  func sortedForums() -> [TiebaForumInfo] {
    // 签到、头像等变化不影响顺序。源顺序或排序字段改变才重新排序。
    let order: [Int]
    if let cached = sortedForumsCache, cached.mode == sortMode,
      cached.source.count == forums.count,
      forums.indices.allSatisfy({ i in
        let old = cached.source[i], new = forums[i]
        return old.forumId == new.forumId && (sortMode == .name
          ? old.forumName == new.forumName : old.levelId == new.levelId)
      }) {
      order = cached.order
    } else {
      order = forums.indices.sorted { a, b in
        let lhs = forums[a], rhs = forums[b]
        if sortMode == .name {
          return lhs.forumName.localizedStandardCompare(rhs.forumName) == .orderedAscending
        }
        return lhs.levelId > rhs.levelId
      }
    }
    sortedForumsCache = (source: forums, mode: sortMode, order: order)
    let result = order.map { forums[$0] }
    return result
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
      // 用户下拉刷新撞上在途请求：刷新动画保持到补拉结束，不能提前收掉。
      if !isUserRefresh { endRefreshingAndRestoreTopIfNeeded() }
      return
    }
    // 账号已变（切号/登出）：旧账号请求立即作废（cancel + 响应按 uid 丢弃），新账号的
    // 请求照发 —— 否则旧 in-flight 会把切号后的重拉挡在门外，旧账号列表随后覆写到新屏。
    followedForumsTask?.cancel()
    followedForumsTask = nil
    let accountChanged = followedForumsUid != uid
    followedForumsUid = uid
    if accountChanged {
      isUserRefresh = false
      signingForumIDs.removeAll()
    }
    pendingFollowedForumsRefresh = false
    pendingFollowedForumsForceRefresh = false
    pendingFollowedForumsUserRefresh = false
    followedForumsGeneration += 1
    let generation = followedForumsGeneration
    let userRefreshAtStart = isUserRefresh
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
      invalidateAppliedForumsCache()
      hasLoadedOnce = false
      showState(.loading)
    }
    isLoading = true
    if forums.isEmpty {
      if refreshControl.isRefreshing { endRefreshingAndRestoreTopIfNeeded() }
      showState(.loading)
    }
    followedForumsTask = Task { @MainActor [weak self] in
      guard let self else { return }
      defer {
        // 切号/重发后旧请求的收尾不得碰新请求的状态（新请求可能已经在飞）。
        if !Task.isCancelled, self.followedForumsGeneration == generation,
          self.followedForumsUid == uid
        {
          self.followedForumsTask = nil
          self.isLoading = false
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
            self.endRefreshingAndRestoreTopIfNeeded()
          }
        }
      }
      guard !Task.isCancelled, generation == self.followedForumsGeneration,
        uid == TiebaUserAPI.uid, self.isLoggedIn else { return }
      do {
        let list = try await TiebaFollowedForums.fetchAll(force: force)
        // 响应落地前再校验账号：切号后旧账号列表不能覆写新账号的屏（B8）。
        guard !Task.isCancelled, generation == self.followedForumsGeneration,
          uid == TiebaUserAPI.uid
        else { return }
        refreshFailure = nil
        if loadedDay != TiebaFollowedForums.today() { failedSingles.removeAll() }
        failedSingles.formIntersection(list.filter { !$0.isSign }.map(\.forumId))
        if !forumsEqual(forums, list) { forums = list }
        loadedDay = TiebaFollowedForums.today()
        applySignButton()
        hasLoadedOnce = true
        if forums.isEmpty {
          showState(compactState(
            image: "tray",
            text: "还没有关注贴吧",
            secondary: "关注感兴趣的贴吧后，会在这里集中查看",
            buttonID: "explore",
            buttonTitle: "发现贴吧",
            buttonIcon: "square.grid.2x2"
          ), animated: true)
        } else {
          showList(animated: true)
        }
        if userRefreshAtStart, !pendingFollowedForumsUserRefresh, viewIfLoaded?.window != nil {
          TiebaSceneHaptics.fire("action-success")
        }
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
          refreshFailure = TiebaErrorCopy.isOffline(error) ? "网络不可用" : message
          applyList()
        }
        if userRefreshAtStart, !pendingFollowedForumsUserRefresh, viewIfLoaded?.window != nil {
          TiebaSceneHaptics.fire("action-fail")
        }
      }
    }
  }

  /// 当前应呈现的列表项：上下文区 / 最近访问 / 列表标题行 / 连续吧行；状态项始终保留一项。
  private func targetItemIDs() -> [String] {
    if isShowingSkeleton { return [Self.stateItemID] }
    guard isLoggedIn else { return [Self.stateItemID] }
    guard !displayedForums.isEmpty else { return [Self.stateItemID] }
    var items: [String] = [Self.contextItemID]
    if showsRecentBar { items.append(Self.recentItemID) }
    items.append(Self.listTitleItemID)
    items.append(contentsOf: displayedForums.map(\.forumId))
    return items
  }

  private func contextSignature() -> String {
    let signed = signedForumCount
    return "\(refreshFailure ?? "")|\(isLoggedIn)|\(forums.count)|\(signed)|\(failedSignCount)|\(TiebaSignService.shared.isSigning)"
  }

  private func recentSignature() -> String {
    let pref = TiebaPreferenceSnapshot.bool("homePageShowHistoryForum", default: true)
    let body = recentForums.map { "\($0.forumName)|\($0.avatar)" }.joined(separator: "\u{1F}")
    return "\(isLoggedIn)|\(pref)|\(historyExpanded)|\(body)"
  }

  private func listTitleSignature() -> String {
    "\(sortMode.rawValue)|\(displayedForums.count)"
  }

  private func stateSignature() -> String {
    guard let state = activeState else { return "" }
    let logged = isLoggedIn
    let skeleton = isShowingSkeleton
    let prefix = "\(logged)|\(skeleton)|"
    switch state {
    case .loading: return prefix + "loading"
    case .empty(_, let text, let secondary, let retry):
      return prefix + "empty|\(text)|\(secondary ?? "")|\(retry ?? "")"
    case .error(let message, _, let retry):
      return prefix + "error|\(message)|\(retry)"
    case .login(let text, let secondary):
      return prefix + "login|\(text)|\(secondary)"
    case .custom(_, let text, let secondary, let buttons):
      return prefix + "custom|\(text ?? "")|\(secondary ?? "")|"
        + buttons.map { "\($0.id):\($0.title)" }.joined(separator: ",")
    }
  }

  func applyList(animated: Bool = false) {
    if displayedRevision != forumsRevision || sortedForumsCache?.mode != sortMode {
      displayedForums = sortedForums()
      displayedForumsByID = Dictionary(
        displayedForums.lazy.map { ($0.forumId, $0) }, uniquingKeysWith: { _, latest in latest })
      signedForumCount = forums.lazy.filter(\.isSign).count
      displayedRevision = forumsRevision
    }
    let targetIDs = targetItemIDs()
    let contextSig = contextSignature()
    let recentSig = recentSignature()
    let titleSig = listTitleSignature()
    let stateSig = stateSignature()
    let currentSnapshot = dataSource?.snapshot()
    let existingIDs = currentSnapshot?.itemIdentifiers ?? []
    let sameIdentifiers = targetIDs == existingIDs

    var changedIDs: [String] = []
    if sameIdentifiers {
      if targetIDs.contains(Self.contextItemID), contextSig != lastAppliedContextSignature {
        changedIDs.append(Self.contextItemID)
      }
      if targetIDs.contains(Self.recentItemID), recentSig != lastAppliedRecentSignature {
        changedIDs.append(Self.recentItemID)
      }
      if targetIDs.contains(Self.listTitleItemID), titleSig != lastAppliedListTitleSignature {
        changedIDs.append(Self.listTitleItemID)
      }
      if targetIDs.contains(Self.stateItemID),
        stateSig != lastAppliedStateSignature || !lastAppliedStateShown
      {
        changedIDs.append(Self.stateItemID)
      }
      if targetIDs.contains(Self.listTitleItemID), !displayedForums.isEmpty {
        let previous = lastAppliedForums
        if previous.count == displayedForums.count {
          for index in displayedForums.indices
          where !forumFieldsEqual(previous[index], displayedForums[index]) {
            changedIDs.append(displayedForums[index].forumId)
          }
        } else {
          changedIDs.append(contentsOf: displayedForums.map(\.forumId))
        }
      }
      lastAppliedForums = displayedForums
      lastAppliedForumIDs = displayedForums.map(\.forumId)
      lastAppliedContextSignature = contextSig
      lastAppliedRecentSignature = recentSig
      lastAppliedListTitleSignature = titleSig
      lastAppliedStateSignature = stateSig
      lastAppliedStateShown = activeState != nil
      guard !changedIDs.isEmpty, var snapshot = currentSnapshot else { return }
      snapshot.reloadItems(changedIDs)
      dataSource?.apply(snapshot, animatingDifferences: false)
      return
    }

    // 空快照的首个状态项也走这里（状态视图内容由 stateView 就地更新）。
    var snapshot = NSDiffableDataSourceSnapshot<String, String>()
    snapshot.appendSections(["main"])
    snapshot.appendItems(targetIDs, toSection: "main")
    // 重排或增删时同 ID 的可见行也可能变化，例如排序文案、取消关注后的签到总数。
    let retained = Set(existingIDs).intersection(targetIDs)
    let previous = Dictionary(lastAppliedForums.map { ($0.forumId, $0) }, uniquingKeysWith: { _, new in new })
    let updates = retained.filter { id in
      switch id {
      case Self.contextItemID: return contextSig != lastAppliedContextSignature
      case Self.recentItemID: return recentSig != lastAppliedRecentSignature
      case Self.listTitleItemID: return titleSig != lastAppliedListTitleSignature
      default:
        if (lastAppliedForums.first?.forumId == id) != (displayedForums.first?.forumId == id)
          || (lastAppliedForums.last?.forumId == id) != (displayedForums.last?.forumId == id) { return true }
        guard let old = previous[id], let new = displayedForumsByID[id] else { return true }
        return !forumFieldsEqual(old, new)
      }
    }
    snapshot.reconfigureItems(Array(updates))
    lastAppliedForums = displayedForums
    lastAppliedForumIDs = displayedForums.map(\.forumId)
    lastAppliedContextSignature = contextSig
    lastAppliedRecentSignature = recentSig
    lastAppliedListTitleSignature = titleSig
    lastAppliedStateSignature = stateSig
    lastAppliedStateShown = activeState != nil
    lastAppliedItemIDs = targetIDs
    // 骨架/状态 → 列表：整块 200ms 淡入（无逐行弹跳）；列表重排与 Reduce Motion 直接终态。
    let shouldAnimate = animated
      && activeState == nil
      && TiebaReduceMotion.allowsDecorations
      && view.window != nil
      && !existingIDs.isEmpty
    guard shouldAnimate else {
      collectionView.alpha = 1
      dataSource?.apply(snapshot, animatingDifferences: false)
      return
    }
    collectionView.alpha = 0
    dataSource?.apply(snapshot, animatingDifferences: false)
    collectionView.layoutIfNeeded()
    UIView.animate(
      withDuration: 0.20,
      delay: 0,
      options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut]
    ) {
      self.collectionView.alpha = 1
    }
  }

  // MARK: - 状态

  /// 状态 = 列表的一项（改前：stateView 显示 + collectionView 隐藏，两套视图轮流占位；
  /// 空态下下拉刷新不可达，只能靠状态块里的「刷新」按钮兜底）。
  func showState(_ state: TiebaState, animated: Bool = false) {
    activeState = state
    stateView.isHidden = false
    stateView.state = state
    if case .loading = state {
      // 独立骨架由宿主 cell 切换（见 applyList / dataSource）。
    } else {
      stateView.imageSize = 30
      stateView.imageColor = TiebaHomeAccessibleColor.tertiaryIcon
      stateView.textStyle = "headline"
      stateView.textWeight = "semibold"
      stateView.secondaryStyle = "subheadline"
      stateView.secondaryColor = TiebaHomeAccessibleColor.secondaryText
    }
    stateView.alpha = 1
    applyList(animated: animated)
  }

  func showList(animated: Bool = false) {
    activeState = nil
    applyList(animated: animated)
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
      "capsule": false,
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
      text: "登录后管理你的关注贴吧",
      secondary: "同步关注列表、签到状态和浏览记录",
      buttonID: "login",
      buttonTitle: "登录百度账号",
      buttonIcon: "person.crop.circle.badge.checkmark"
    )
  }

  /// 未登录：列表项换成内容区引导（登录 / 先去逛逛），不居中大空白。
  func applyLoginState(animated: Bool = false) {
    let loggedIn = isLoggedIn
    lastAppliedLoginState = loggedIn
    guard loggedIn else {
      forums = []
      showState(compactLoginState, animated: animated)
      return
    }
    if activeState != nil, forums.isEmpty, !hasLoadedOnce {
      showState(.loading)
    } else {
      applyList()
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
      self.applyList()
    }
  }
}

// MARK: - 最近访问异步读取

private struct TiebaHomeRecentForumRow: Sendable {
  var forumName = ""
  var forumId = ""
  var avatar = ""
}

private enum TiebaHomeRecentForumsLoader {
  static func load(uid: String, limit: Int) async -> [TiebaHomeRecentForumRow] {
    guard !uid.isEmpty else { return [] }
    do {
      return try await TiebaSQLite.shared.readAsync(database: TiebaSQLite.mainDatabase) { db in
        guard let statement = TiebaSQLiteCore.prepare(db, """
          SELECT v.forum_name, v.forum_id, v.avatar FROM visit_history v
          JOIN home_forum_owner o ON o.visit_id = v.id
          WHERE v.type = 'forum' AND o.uid = ? ORDER BY v.timestamp DESC, v.id DESC LIMIT 60
          """) else { return [] }
        defer { sqlite3_finalize(statement) }
        TiebaSQLiteCore.bind(statement, 1, uid)
        var rows: [TiebaHomeRecentForumRow] = []
        var seen = Set<String>()
        while rows.count < limit, sqlite3_step(statement) == SQLITE_ROW {
          guard let name = TiebaSQLiteCore.columnString(statement, 0), !name.isEmpty,
            seen.insert(name).inserted else { continue }
          rows.append(TiebaHomeRecentForumRow(forumName: name,
            forumId: TiebaSQLiteCore.columnString(statement, 1) ?? "",
            avatar: TiebaSQLiteCore.columnString(statement, 2) ?? ""))
        }
        return rows
      }
    } catch { return [] }
  }
}
