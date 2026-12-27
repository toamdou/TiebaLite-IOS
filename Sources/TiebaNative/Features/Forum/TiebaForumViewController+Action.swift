// 吧页交互面：顶栏菜单、列表事件、行/名片动作、关注签到、FAB 按压与滚动驱动
// （原 TiebaForumViewController.swift 拆分而来，函数体逐字节搬运，仅把 private 放宽为
// internal，行为不变）。
import UIKit

extension TiebaForumViewController {
  func barItems() -> [UIBarButtonItem]? {
    // UIKit 语义：下标 0 在最右——视觉从左到右是 [搜索][更多]（与旧实现一致）。
    [moreItem, searchItem]
  }

  func refreshMoreMenu() {
    moreItem.menu = moreMenu()
  }

  func moreMenu() -> UIMenu {
    var actions: [UIAction] = [
      UIAction(title: "分享", image: UIImage(systemName: "square.and.arrow.up")) { [weak self] _ in
        self?.shareForum()
      },
      UIAction(title: "复制链接", image: UIImage(systemName: "link")) { [weak self] _ in
        TiebaClipboard.setString(TiebaForumLink.forum(self?.forumName ?? ""))
        TiebaSceneHaptics.fire("action-success")
        TiebaStatusPill.shared.show(message: "吧链接已复制到剪贴板", style: .success)
      },
    ]
    if isLoggedIn, card?.isLike == true {
      actions.append(
        UIAction(
          title: "取消关注",
          image: UIImage(systemName: "heart.slash"),
          attributes: .destructive
        ) { [weak self] _ in self?.handleFollow() }
      )
    }
    if isLoggedIn, !forumName.isEmpty {
      actions.append(UIAction(title: "本地发帖草稿", image: UIImage(systemName: "square.and.pencil")) { [weak self] _ in
        guard let self else { return }
        TiebaLocalDraftEditor.open(from: self.presenterViewController, forum: self.forumName)
      })
    }
    return UIMenu(children: actions)
  }

  func openSearch() {
    guard !forumName.isEmpty else { return }
    TiebaSceneHaptics.fire("press")
    TiebaNavigator.shared.navigate(
      .forumSearch(name: forumName, forumId: card?.forumId ?? routeForumId)
    )
  }

  func shareForum() {
    let text = "\(forumName)吧\n\(TiebaForumLink.forum(forumName))"
    TiebaShareSheet.present(text: text, from: presenterViewController)
  }

  var presenterViewController: UIViewController { parent ?? self }

  // MARK: - 列表事件

  /// 板块子页转发的事件：先把 currentTab 对齐到该子页（横滑落位后事件可能先于
  /// didAppear 回调到达），再走同一套事件处理，避免两套实现。
  func handleListEvent(_ event: TiebaKindListEvent, boardIndex: Int) {
    if boardIndex != currentTab, boards.indices.contains(boardIndex) {
      currentTab = boardIndex
      lastWarmupRange = nil
      rowInputsVersion += 1
      invalidateLoadMore()
      boardsBar.setSelected(boardIndex, animated: false)
      updateHeader()
      activateCurrentBoard(boardIndex)
      syncFabForCurrentBoard()
    }
    handleListEvent(event)
  }

  func handleListEvent(_ event: TiebaKindListEvent) {
    switch event {
    case .rowTap(let index, let region, let actionIndex):
      handleRowTap(index: index, region: region, actionIndex: actionIndex)
    case .menuAction(let index, let action):
      handleMenuAction(index: index, action: action)
    case .mediaAction(let index, _, let action, let url, let originURL):
      handleMediaAction(index: index, action: action, url: url, originURL: originURL)
    case .headerAction(let action, let payload):
      handleHeaderAction(action, payload)
    case .reachEnd, .footerTap:
      loadMore()
    case .visibleRangeChange(let start, let end, _):
      // 可视区预热：进帖首屏图片/首楼提前拉（style/perf：吧页进帖触发点）。
      // B 队 TiebaThreadWarmup 自带 320ms 防抖 + 每轮 2 条，这里只负责给 id。
      scheduleWarmup(start: start, end: end)
    case .refreshRequested:
      isUserRefresh = true
      load(tab: currentTab, page: 1)
    default:
      break
    }
  }

  /// 列表可视区变化 → 预热范围内的帖子（只读行缓存，不重派）。
  func scheduleWarmup(start: Int, end: Int) {
    guard end > start else { return }
    // 触发条件收紧：滚动回调每帧都会带同一段可见区间，只有起点移动 ≥3 行
    //（翻过一屏）或终点扩大 ≥6 行（新一批行进入可见区）才重新排一次。
    // TiebaThreadWarmup 自身还有 320ms 合并 + 每轮 2 个上限，这里只去掉重复调用。
    if let last = lastWarmupRange {
      let moved = abs(start - last.start)
      let grew = end - last.end
      if moved < 3, grew < 6 { return }
    }
    let inputs = cachedInputs()
    guard !inputs.isEmpty else { return }
    let lower = max(0, min(start, inputs.count))
    let upper = max(lower, min(end, inputs.count))
    guard lower < upper else { return }
    let ids = inputs[lower..<upper].compactMap { input -> String? in
      input.item.id.isEmpty ? nil : input.item.id
    }
    guard !ids.isEmpty else { return }
    lastWarmupRange = (start, end)
    TiebaThreadWarmup.schedule(ids)
  }

  /// 页头动作（本页页头 = TiebaForumHeaderAction；payload 只带 avatar 的测量矩形）。
  func handleHeaderAction(_ action: TiebaKindListHeaderAction, _ payload: [String: Any]) {
    guard case .forum(let headerAction) = action else { return }
    switch headerAction {
    case .avatar:
      openAvatarViewer(payload)
    case .card:
      openForumDetail()
    case .follow:
      handleFollow()
    case .sign:
      handleSign()
    case .segment(let index):
      switchTab(index)
    case .sort(let value):
      guard value != sortType else { return }
      sortType = value
      rowInputsVersion += 1
      let latestTab = boards.firstIndex { $0.kind == .latest } ?? 1
      guard boards.indices.contains(latestTab) else { return }
      ensureBoardStorage()
      guard buckets.indices.contains(latestTab), pages.indices.contains(latestTab),
            hasMores.indices.contains(latestTab)
      else { return }
      buckets[latestTab] = []
      pages[latestTab] = 1
      hasMores[latestTab] = true
      boardLoaded.remove(latestTab)
      boardErrors.removeValue(forKey: latestTab)
      boardRevision[latestTab] = (boardRevision[latestTab] ?? 0) + 1
      invalidateLoadMore()
      updateHeader()
      // 旧排序的在途请求先作废，避免快速切回时旧键挡住新排序请求（审计 B3：取消而非静默丢弃）。
      invalidateInFlight(tab: latestTab)
      load(tab: latestTab, page: 1)
    case .clearClassify:
      setClassify(nil)
    case .classifyPicker:
      openClassifyPicker()
    }
  }

  /// 旧的写死三档切换入口（页头 .segment）。动态板块模式下页头分段行已隐藏，
  /// 这里只作为回退路径保留：直接转成板块切换。
  func switchTab(_ tab: Int) {
    switchBoard(to: tab, animated: true)
  }

  func handleRowTap(index: Int, region: String, actionIndex: Int?) {
    let inputs = cachedInputs()
    guard inputs.indices.contains(index) else { return }
    let item = inputs[index].item
    switch region {
    case "avatar":
      guard !item.authorId.isEmpty else { return }
      TiebaSceneHaptics.fire("press")
      TiebaNavigator.shared.navigate(.user(uid: item.authorId))
    case "chip":
      guard !item.forumName.isEmpty else { return }
      TiebaSceneHaptics.fire("press")
      TiebaNavigator.shared.navigate(.forum(name: item.forumName))
    case "showMore":
      guard !item.id.isEmpty else { return }
      expandedIds.toggle(item.id)
      rowInputsVersion += 1
      TiebaSceneHaptics.fire("toggle")
      publish(fresh: false)
    case "action":
      switch actionIndex {
      case 0: openThread(item)
      case 1: shareThread(item, index: index)
      case 2: toggleLike(item)
      default: break
      }
    case "media":
      openThread(item)
    case "quote":
      if item.originThread?.isDeleted == true {
        TiebaStatusPill.shared.show(message: "原帖已删除", style: .error)
      } else if let quoteId = item.originThread?.threadId, !quoteId.isEmpty {
        TiebaSceneHaptics.fire("press")
        TiebaNavigator.shared.navigate(.thread(id: quoteId))
      } else {
        TiebaStatusPill.shared.show(message: "原帖暂不可用", style: .error)
      }
    default:
      openThread(item)
    }
  }

  func handleMenuAction(index: Int, action: String) {
    let inputs = cachedInputs()
    guard inputs.indices.contains(index) else { return }
    let item = inputs[index].item
    switch action {
    case "share":
      shareThread(item, index: index)
    case "copy-content":
      copyPostContent(item)
    case "block":
      blockAuthor(item)
    case "dislike":
      presentDislikeSheet(item, index: index)
    case "copy-title":
      guard !item.title.isEmpty else { return }
      TiebaClipboard.setString(item.title)
    default:
      break
    }
  }

  func handleMediaAction(index: Int, action: String, url: String?, originURL: String?) {
    let inputs = cachedInputs()
    guard inputs.indices.contains(index) else { return }
    let item = inputs[index].item
    let source = (originURL.flatMap { $0.isEmpty ? nil : $0 }) ?? url ?? ""
    guard !source.isEmpty else { return }
    let forum: String? = item.forumName.isEmpty ? nil : item.forumName
    if action == "save-image" {
      TiebaFeedImageActions.save(url: source, forumName: forum, presenter: presenterViewController)
    } else {
      TiebaFeedImageActions.share(
        url: source,
        forumName: forum,
        presenter: presenterViewController,
        sourceRect: boardLists[currentTab]?.content.shareAnchor(row: index, in: presenterViewController.view)
          ?? CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
      )
    }
  }

  // MARK: - 行动作

  func presentDislikeSheet(_ item: TiebaTypedFeedItem, index: Int) {
    guard isLoggedIn else {
      promptLogin("请先登录后再操作")
      return
    }
    TiebaSceneHaptics.fire("sheet-present")
    let sheet = TiebaDislikeSheetViewController { [weak self] ids in
      self?.submitDislike(item, index: index, ids: ids)
    }
    present(sheet, animated: true)
  }

  func submitDislike(_ item: TiebaTypedFeedItem, index: Int, ids: String) {
    let threadId = item.id
    guard !threadId.isEmpty else { return }
    guard isLoggedIn else {
      promptLogin("请先登录后再操作")
      return
    }
    guard !isDislikeActionInFlight else { return }
    isDislikeActionInFlight = true
    let forumId = card?.forumId ?? ""
    let epoch = sessionEpoch
    let tab = currentTab
    Task { @MainActor [weak self] in
      defer {
        if let self, self.sessionEpoch == epoch { self.isDislikeActionInFlight = false }
      }
      do {
        try await TiebaFeedAPI.submitDislike(
          threadId: threadId,
          dislikeIds: ids,
          forumId: forumId
        )
        guard !Task.isCancelled, let self, self.sessionEpoch == epoch else { return }
        TiebaSceneHaptics.fire("action-success")
        let removeRow = { [weak self] in
          guard let self, self.sessionEpoch == epoch else { return }
          for tab in self.buckets.indices {
            self.buckets[tab].removeAll { $0.id == threadId }
          }
          self.rowInputsVersion += 1
          self.publish(fresh: true)
          if self.makeTypedInputs().isEmpty { self.showState(.empty) }
        }
        if tab == self.currentTab, let list = self.boardLists[tab],
          let current = self.makeTypedInputs().rows.firstIndex(where: { $0.item.id == threadId }) {
          list.content.collapseRowThen(atIndex: current, remove: removeRow)
        } else {
          removeRow()
        }
      } catch {
        guard !Task.isCancelled, self?.sessionEpoch == epoch else { return }
        TiebaSceneHaptics.fire("action-fail")
        TiebaStatusPill.shared.show(message: "提交失败，请稍后重试", style: .error)
      }
    }
  }

  func openThread(_ item: TiebaTypedFeedItem) {
    guard !item.isDeleted else {
      TiebaStatusPill.shared.show(message: "帖子已删除", style: .error)
      return
    }
    guard !item.id.isEmpty else { return }
    TiebaSceneHaptics.fire("press")
    TiebaNavigator.shared.navigate(.thread(id: item.id))
  }

  func shareThread(_ item: TiebaTypedFeedItem, index: Int) {
    guard !item.isDeleted, !item.id.isEmpty else { return }
    TiebaSceneHaptics.fire("press")
    let tid = item.id.trimmingCharacters(in: .whitespacesAndNewlines)
      .addingPercentEncoding(withAllowedCharacters: .tiebaThreadPathSegmentAllowed) ?? item.id
    let url = "https://tieba.baidu.com/p/\(tid)"
    TiebaShareSheet.present(
      text: item.title.isEmpty ? url : "\(item.title)\n\(url)",
      from: presenterViewController,
      sourceRect: boardLists[currentTab]?.content.shareAnchor(row: index, in: presenterViewController.view)
    )
  }

  func copyPostContent(_ item: TiebaTypedFeedItem) {
    let text = item.plainTextForCopy
    guard !text.isEmpty else { return }
    TiebaClipboard.setString(text)
    TiebaSceneHaptics.fire("action-success")
    TiebaStatusPill.shared.show(message: "已复制帖子内容", style: .success)
  }

  func toggleLike(_ item: TiebaTypedFeedItem) {
    let id = item.id
    guard !item.isDeleted, !id.isEmpty else { return }
    guard isLoggedIn else {
      promptLogin("请先登录后再操作")
      return
    }
    let targetThreadId = item.threadId.isEmpty ? id : item.threadId
    guard !targetThreadId.isEmpty, likeTasks[id] == nil else { return }
    let latest = likeMirror[id] ?? item.hasAgree
    let next = !latest
    likeMirror[id] = next
    let generation = (likeGeneration[id] ?? 0) + 1
    likeGeneration[id] = generation
    TiebaSceneHaptics.fire("like")
    applyLike(id: id, liked: next)
    // 帖级赞（obj_type=3）的 post_id 必须是首楼 pid；ThreadInfo.first_post_id 服务端
    // 常缺省、映射层会兜底成帖子 id，直接发会被按"楼层不存在"拒绝。缺省时按需拉第 1 页解析。
    let knownFirstPostId = item.firstPostId
    let epoch = sessionEpoch
    likeTasks[id] = Task { @MainActor [weak self] in
      guard let self, self.sessionEpoch == epoch,
        self.likeGeneration[id] == generation
      else { return }
      defer {
        if self.sessionEpoch == epoch, self.likeGeneration[id] == generation {
          self.likeTasks[id] = nil
        }
      }
      guard let likePostId = await TiebaThreadActionAPI.resolveThreadFirstPostId(
        threadId: targetThreadId,
        known: knownFirstPostId
      ) else {
        guard self.sessionEpoch == epoch, self.likeGeneration[id] == generation else { return }
        self.likeMirror[id] = latest
        self.applyLike(id: id, liked: latest)
        TiebaStatusPill.shared.show(message: "点赞失败，请稍后重试", style: .error)
        return
      }
      guard self.sessionEpoch == epoch, self.likeGeneration[id] == generation else { return }
      do {
        try await TiebaThreadActionAPI.setAgree(
          threadId: targetThreadId,
          postId: likePostId,
          agree: next
        )
        guard self.sessionEpoch == epoch, self.likeGeneration[id] == generation else { return }
        TiebaStatusPill.shared.show(message: next ? "点赞成功" : "已取消点赞", style: .success)
      } catch {
        guard self.sessionEpoch == epoch, self.likeGeneration[id] == generation else { return }
        if next, let vmError = error as? TiebaViewModelError, vmError.message.contains("点过赞") {
          TiebaStatusPill.shared.show(message: next ? "点赞成功" : "已取消点赞", style: .success)
          return
        }
        self.likeMirror[id] = latest
        self.applyLike(id: id, liked: latest)
        TiebaStatusPill.shared.show(message: "点赞失败，请稍后重试", style: .error)
      }
    }
  }

  func applyLike(id: String, liked: Bool) {
    var changed = false
    for tab in buckets.indices {
      for index in buckets[tab].indices where buckets[tab][index].id == id {
        // 幂等：已处于目标赞态时不能重复增减赞数（回包/镜像与行状态可能短暂不一致）。
        guard buckets[tab][index].hasAgree != liked else { continue }
        buckets[tab][index].hasAgree = liked
        buckets[tab][index].zanNum = max(0, buckets[tab][index].zanNum + (liked ? 1 : -1))
        changed = true
      }
    }
    guard changed else { return }
    rowInputsVersion += 1
    publish(fresh: false)
  }

  func blockAuthor(_ item: TiebaTypedFeedItem) {
    let uid = item.authorId
    guard !uid.isEmpty else { return }
    let name = item.authorNameShow.isEmpty ? item.authorName : item.authorNameShow
    do {
      try TiebaBlockStore.add(
        user: TiebaBlockedUser(id: uid, uid: uid, username: name.isEmpty ? nil : name)
      )
    } catch {
      TiebaSceneHaptics.fire("action-fail")
      return
    }
    observedBlockVersion = TiebaBlockStore.changeVersion
    TiebaSceneHaptics.fire("action-success")
    for tab in buckets.indices {
      buckets[tab].removeAll { $0.authorId == uid }
      rowInputsVersion += 1
    }
    publish(fresh: true)
    if makeTypedInputs().isEmpty { showState(.empty) }
  }

  // MARK: - 关注 / 签到

  func handleFollow() {
    guard isLoggedIn else {
      promptLogin("请先登录后再操作")
      return
    }
    guard let card else { return }
    guard !membershipPending, !isFollowActionInFlight, !isSignActionInFlight else { return }
    growthCheck?.cancel()
    isFollowActionInFlight = true
    let epoch = sessionEpoch
    // 先翻页头（关注/已关注按钮与更多菜单同一判据），失败回滚——与主页关注
    // （TiebaUserProfileViewController.toggleFollow）同一条乐观策略：不等网络。
    let wasLike = card.isLike
    self.card?.isLike = !wasLike
    updateHeader()
    let forumId = card.forumId
    let forumName = self.forumName
    let cardTbs = card.tbs
    Task { @MainActor [weak self] in
      defer {
        if let self, self.sessionEpoch == epoch {
          self.isFollowActionInFlight = false
          self.updateHeader()
        }
      }
      // 卡片带的 tbs 优先；否则现取（缺失会向 /c/s/login 续期，对齐旧实现的 tbs 续期判据）
      let tbs = cardTbs.isEmpty ? ((try? await TiebaSession.requireTbs()) ?? "") : cardTbs
      do {
        guard !Task.isCancelled, self?.sessionEpoch == epoch else { return }
        // 用捕获时的原态分派（card 是值类型快照，但乐观翻转后读它容易误判方向）。
        if wasLike {
          try await TiebaForumFeedAPI.unlike(forumId: forumId, forumName: forumName, tbs: tbs)
          guard !Task.isCancelled, let self, self.sessionEpoch == epoch else { return }
          self.card?.isLike = false
          self.card?.levelId = 0
          self.card?.levelName = ""
          self.card?.curScore = 0
          self.card?.levelupScore = 0
          self.updateHeader()
          TiebaStatusPill.shared.show(message: "取消关注成功", style: .success)
        } else {
          let result = try await TiebaForumFeedAPI.like(
            forumId: forumId,
            forumName: forumName,
            tbs: tbs
          )
          guard !Task.isCancelled, let self, self.sessionEpoch == epoch else { return }
          self.card?.isLike = true
          if let levelId = result.levelId, levelId > 0 { self.card?.levelId = levelId }
          if let levelName = result.levelName, !levelName.isEmpty { self.card?.levelName = levelName }
          self.card?.curScore = result.curScore ?? 0
          self.card?.levelupScore = result.curScore == nil ? 0 : (result.levelupScore ?? 0)
          self.reconcileGrowth()
          if let memberSum = result.memberSum, memberSum > 0 { self.card?.memberCount = memberSum }
          self.updateHeader()
          let text = (result.memberSum ?? 0) > 0
            ? "关注成功，本吧会员\(TiebaForumFormat.count(result.memberSum ?? 0))人"
            : "关注成功"
          TiebaStatusPill.shared.show(message: text, style: .success)
        }
        guard let self, self.sessionEpoch == epoch else { return }
        let uid = TiebaUserAPI.uid
        Task {
          guard uid == TiebaUserAPI.uid else { return }
          _ = try? await TiebaFollowedForums.fetchAll(force: true)
        }
        TiebaSceneHaptics.fire("favorite")
        (self.parent as? TiebaRouteHostViewController)?.syncNativeScreenChrome()
      } catch {
        guard !Task.isCancelled, let self, self.sessionEpoch == epoch else { return }
        // 回滚乐观翻转：按钮/菜单一起回到原态，再报错。
        self.card?.isLike = wasLike
        self.updateHeader()
        TiebaSceneHaptics.fire("action-fail")
        let message = (error as? TiebaViewModelError)?.message ?? "网络错误，请稍后重试"
        TiebaStatusPill.shared.show(message: message, style: .error)
      }
    }
  }

  func handleSign() {
    guard isLoggedIn else {
      promptLogin("请先登录")
      return
    }
    guard let card else { return }
    if card.isSignIn {
      TiebaStatusPill.shared.show(message: "今天已经签到过了", style: .success)
      return
    }
    guard !membershipPending, card.isLike, !isFollowActionInFlight, !isSignActionInFlight else { return }
    let service = TiebaSignService.shared
    let uid = TiebaUserAPI.uid
    let day = TiebaFollowedForums.today()
    guard !card.forumId.isEmpty, card.forumId != "0",
      let generation = service.beginSingle(card.forumId, uid: uid) else {
      TiebaStatusPill.shared.show(message: "暂时无法签到，请稍后重试", style: .info)
      return
    }
    let verify = needsSignVerification
    isSignActionInFlight = true
    updateHeader()
    let epoch = sessionEpoch
    let forumId = card.forumId
    let forumName = self.forumName
    let cardTbs = card.tbs
    Task { @MainActor [weak self] in
      defer {
        service.endSingle(forumId, generation: generation)
        if let self, self.sessionEpoch == epoch {
          self.isSignActionInFlight = false
          self.updateHeader()
        }
      }
      // 卡片带的 tbs 优先；否则现取（缺失会向 /c/s/login 续期，对齐旧实现的 tbs 续期判据）
      let tbs = cardTbs.isEmpty ? ((try? await TiebaSession.requireTbs()) ?? "") : cardTbs
      do {
        guard self?.sessionEpoch == epoch, !Task.isCancelled else { return }
        if verify {
          let list = try await TiebaFollowedForums.fetchAll(force: true)
          guard let self, self.sessionEpoch == epoch, generation == service.accountGeneration,
            uid == TiebaUserAPI.uid, day == TiebaFollowedForums.today() else { return }
          guard let entry = list.first(where: { $0.forumId == forumId }) else {
            self.load(tab: self.currentTab, page: 1, forceNetwork: true)
            return
          }
          if entry.isSign {
            self.markSigned()
            return
          }
          self.needsSignVerification = false
        }
        guard generation == service.accountGeneration, uid == TiebaUserAPI.uid,
          day == TiebaFollowedForums.today(), !tbs.isEmpty else { throw CancellationError() }
        let result = try await TiebaForumFeedAPI.sign(
          forumName: forumName,
          tbs: tbs,
          forumId: forumId
        )
        guard generation == service.accountGeneration, uid == TiebaUserAPI.uid,
          day == TiebaFollowedForums.today(), !Task.isCancelled else { return }
        if result.isSuccess || result.errorCode == 1101 {
          TiebaFollowedForums.markSigned([forumId], uid: uid)
        }
        guard let self, self.sessionEpoch == epoch, self.card?.forumId == forumId else { return }
        if result.isSuccess {
          self.markSigned()
          guard self.viewIfLoaded?.window != nil else { return }
          TiebaSceneHaptics.fire("action-success")
          TiebaStatusPill.shared.show(
            message: result.exp > 0 ? "签到成功，经验+\(result.exp)" : "签到成功",
            style: .success
          )
        } else if result.errorCode == 1101 {
          self.markSigned()
          guard self.viewIfLoaded?.window != nil else { return }
          TiebaStatusPill.shared.show(message: "今天已经签到过了", style: .success)
        } else {
          TiebaSceneHaptics.fire("action-fail")
          TiebaStatusPill.shared.show(
            message: result.errorMessage.isEmpty ? "签到失败，请稍后重试" : result.errorMessage,
            style: .error
          )
        }
      } catch {
        guard !Task.isCancelled, let self, self.sessionEpoch == epoch else { return }
        guard day == TiebaFollowedForums.today(), uid == TiebaUserAPI.uid else { return }
        self.needsSignVerification = true
        guard self.viewIfLoaded?.window != nil else { return }
        TiebaSceneHaptics.fire("action-fail")
        TiebaStatusPill.shared.show(message: "签到结果未确认，请点按核对", style: .error)
      }
    }
  }

  /// 签到接口只给奖励增量，跨级后的目标与连续天数由新名片确认。
  func markSigned() {
    needsSignVerification = false
    confirmedSignDate = Date()
    card?.isSignIn = true
    card?.contSignNum = 0
    card?.levelupScore = 0
    reconcileGrowth()
  }

  func promptLogin(_ message: String) {
    let alert = UIAlertController(title: "提示", message: message, preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: "取消", style: .cancel))
    alert.addAction(UIAlertAction(title: "去登录", style: .default) { _ in
      TiebaNavigator.shared.navigate(.login)
    })
    presenterViewController.present(alert, animated: true)
  }

  // MARK: - 吧名片动作

  func openAvatarViewer(_ payload: [String: Any]) {
    guard let card, let url = TiebaSimpleRowParser.avatarURL(card.avatar), !card.avatar.isEmpty else {
      return
    }
    TiebaSceneHaptics.fire("press")
    // payload 带页头测量的头像矩形与已加载位图 → 转场不再全窗扫描。
    let sourceFrame = TiebaPhotoTransition.measuredFrame(in: payload)
    TiebaPhotoBrowser.present(
      items: [
        TiebaPhotoItem(
          url: url,
          thumbUrl: url,
          isLong: false,
          width: 0,
          height: 0
        )
      ],
      initialIndex: 0,
      transition: TiebaPhotoTransition(
        frame: sourceFrame,
        contextTitle: "\(forumName)吧"
      ),
      sourceImage: payload["sourceImage"] as? UIImage,
      sourceCornerRadius: sourceFrame.map { $0.width / 2 }
    )
  }

  func openForumDetail() {
    guard !forumName.isEmpty else { return }
    TiebaSceneHaptics.fire("press")
    TiebaNavigator.shared.navigate(
      .forumDetail(name: forumName, forumId: card?.forumId ?? routeForumId)
    )
  }

  func setClassify(_ id: String?) {
    guard id != classifyId else { return }
    // 触觉由入口发（分类 sheet 选中发 toggle / 页头清除分类发 press），此处不再重复发。
    classifyId = id
    let goodTab = boards.firstIndex { $0.kind == .good } ?? 2
    guard boards.indices.contains(goodTab) else { return }
    ensureBoardStorage()
    guard buckets.indices.contains(goodTab), pages.indices.contains(goodTab),
          hasMores.indices.contains(goodTab)
    else { return }
    buckets[goodTab] = []
    rowInputsVersion += 1
    pages[goodTab] = 1
    hasMores[goodTab] = true
    boardLoaded.remove(goodTab)
    boardErrors.removeValue(forKey: goodTab)
    boardRevision[goodTab] = (boardRevision[goodTab] ?? 0) + 1
    invalidateLoadMore()
    updateHeader()
    // 旧分类的在途请求先作废，避免分类来回切时旧键挡住新分类请求（审计 B3：取消而非静默丢弃）。
    invalidateInFlight(tab: goodTab)
    if currentTab == goodTab { load(tab: goodTab, page: 1) }
  }

  func openClassifyPicker() {
    let sheet = TiebaForumClassifySheetViewController(classifies: classifies, selectedId: classifyId) {
      [weak self] id in
      self?.setClassify(id)
    }
    presenterViewController.present(sheet, animated: true)
  }

  func handleFabPress() {
    guard !fabHidden else { return }
    switch fabFunction {
    case "back_to_top":
      TiebaSceneHaptics.fire("press")
      scrollBothLayersToTop(animated: !TiebaReduceMotion.isEnabled)
    default:
      refreshFromFab()
    }
  }

  /// FAB 刷新：主表与当前子列表一起回顶 + 重拉当前分段（原实现还伪造 -60 偏移
  /// 强拉刷新控件，原生不必）。
  func refreshFromFab() {
    guard !isUserRefresh else { return }
    scrollBothLayersToTop(animated: !TiebaReduceMotion.isEnabled)
    animateRefreshGlyph()
    isUserRefresh = true
    load(tab: currentTab, page: 1)
  }

  @objc func fabTouchDown() {
    guard fabHidden == false else { return }
    if fabPressActive == false {
      fabPressActive = true
    }
  }

  @objc func fabTouchUp() {
    fabPressActive = false
  }

  /// FAB 深滚显现阈值：近顶部隐藏，只有超过视口一定比例（至少 200pt）才允许出现。
  func fabRevealThreshold() -> CGFloat {
    max(200, max(view.bounds.height, 0) * 0.35)
  }

  /// FAB 的按压/回弹与显隐共用一个表示层 transform：先读 presentation 当前值，
  /// 主表与子列表的滚动统一按「两层叠加距离」驱动 FAB 显隐与顶边回弹，
  /// 避免两套坐标系在交接处互相跳变。
  func handleScroll(_ scrollView: UIScrollView) {
    guard pagingBuilt else { return }
    let y = combinedScrollOffsetY()
    lastScrollY = y
    let isAtTop = y <= 1
    updateCompactTitleVisibility()
    // FAB 固定隐藏时不要走 reveal：否则 fabHidden 会被置回 false，与 fab.isHidden 脱节。
    guard fabFunction != "hide", fab.isHidden == false else {
      wasAtTop = isAtTop
      fabDirectionGate = TiebaScrollDirectionGate()
      return
    }
    if isAtTop {
      // 近顶部隐藏 FAB：回到顶部同时清方向态，下一次深滚由方向门重新判定。
      hideFabIfVisible()
      fabDirectionGate = TiebaScrollDirectionGate()
      wasAtTop = true
      return
    }
    wasAtTop = false
    // 累积方向门：一次同向滚动只翻一次；这里只做 O(1) 状态机，不触发布局/材质创建。
    // 传有效滚动区间：滚到底/顶的橡皮筋回弹位移不进方向累加，否则到内容底部
    // 回弹被误判成「往回翻」，刚收起的 FAB 又弹出来压在末行标题上。
    let maxCombinedY = max(combinedMaxScrollOffsetY(), 1)
    // 先夹到有效滚动区间再喂方向门：越界回弹帧（底部橡皮筋）原样喂入会把基线留在
    // 越界值上，回弹回落的那段负位移被误判成「往回滚」→ 收起后的 FAB 又弹出来压末行。
    let clampedY = min(max(y, 0), maxCombinedY)
    let threshold = fabRevealThreshold()
    guard y >= threshold else {
      hideFabIfVisible()
      return
    }
    guard let direction = fabDirectionGate.update(
      contentOffsetY: clampedY,
      validRange: 0...maxCombinedY
    ) else { return }
    switch direction {
    case .forward:
      hideFabIfVisible()
    case .backward:
      revealFabIfHidden()
    }
  }

  // MARK: - 浏览记录（原 recordForumVisit；incognitoMode 下不记）

  func recordVisitIfNeeded() {
    guard !recordedVisit, !forumName.isEmpty else { return }
    guard !TiebaPreferenceSnapshot.bool("incognitoMode", default: false) else { return }
    recordedVisit = true
    let forumId = card?.forumId ?? routeForumId
    let avatar = card?.avatar ?? ""
    let name = forumName
    let timestamp = Date().timeIntervalSince1970 * 1000
    Task.detached(priority: .utility) {
      // 与帖子页同一份单事务写入：去重删除 → 插入 → 按类截断一次完成，
      // 不再在协作线程上连做三次独立写事务。
      _ = try? await TiebaVisitHistoryStore.recordVisit(
        type: "forum",
        forumId: forumId,
        forumName: name,
        avatar: avatar,
        title: "\(name)吧",
        timestamp: timestamp
      )
    }
  }
}
