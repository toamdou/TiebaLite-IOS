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
      boardsBar.setSelected(boardIndex, animated: false)
      updateHeader()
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
    let rows = cachedRows()
    guard !rows.isEmpty else { return }
    let lower = max(0, min(start, rows.count))
    let upper = max(lower, min(end, rows.count))
    guard lower < upper else { return }
    let ids = rows[lower..<upper].compactMap { row in
      TiebaSimpleRowParser.nonEmpty(row["id"])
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
      buckets[latestTab] = []
      pages[latestTab] = 1
      hasMores[latestTab] = true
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
    // 只读发布期缓存（不再在点击路径全量重派）。
    let rows = cachedRows()
    guard rows.indices.contains(index) else { return }
    let row = rows[index]
    func value(_ key: String) -> String { TiebaSimpleRowParser.string(row[key]) ?? "" }
    switch region {
    case "avatar":
      let uid = value("authorId")
      guard !uid.isEmpty else { return }
      TiebaSceneHaptics.fire("press")
      TiebaNavigator.shared.navigate(.user(uid: uid))
    case "chip":
      let forum = value("forumName")
      guard !forum.isEmpty else { return }
      TiebaSceneHaptics.fire("press")
      TiebaNavigator.shared.navigate(.forum(name: forum))
    case "showMore":
      let id = value("id")
      guard !id.isEmpty, expandedIds.insert(id).inserted else { return }
      rowInputsVersion += 1
      TiebaSceneHaptics.fire("toggle")
      publish(fresh: false)
    case "action":
      switch actionIndex {
      case 0: openThread(row)
      case 1: shareThread(row)
      case 2: toggleLike(row)
      default: break
      }
    case "media":
      // 真图点击已由原生查看器直开；到这里的只有视频 poster（进帖）。
      openThread(row)
    case "quote":
      // 转发引用卡 → 原帖；老数据缺 tid 退回整卡进帖。
      if let quoteId = TiebaFeedRowInteraction.quotedThreadId(in: row) {
        TiebaSceneHaptics.fire("press")
        TiebaNavigator.shared.navigate(.thread(id: quoteId))
      } else {
        openThread(row)
      }
    default:
      openThread(row)
    }
  }

  func handleMenuAction(index: Int, action: String) {
    let rows = cachedRows()
    guard rows.indices.contains(index) else { return }
    let row = rows[index]
    switch action {
    case "share":
      // 长按卡片菜单的「分享帖子」：与操作栏分享同一份实现（同一入口，不另写一套）。
      shareThread(row)
    case "copy-content":
      copyPostContent(row)
    case "block":
      blockAuthor(row)
    case "dislike":
      presentDislikeSheet(row, index: index)
    case "copy-title":
      let title = TiebaSimpleRowParser.string(row["title"]) ?? ""
      guard !title.isEmpty else { return }
      TiebaClipboard.setString(title)
    default:
      break
    }
  }

  /// 行内图片长按菜单（保存照片 / 分享照片）：url 优先 originURL（空串按缺省，
  /// 与旧 payload 判读同）。
  func handleMediaAction(index: Int, action: String, url: String?, originURL: String?) {
    let rows = makeRows()
    guard rows.indices.contains(index) else { return }
    let row = rows[index]
    let source = TiebaSimpleRowParser.nonEmpty(originURL)
      ?? TiebaSimpleRowParser.string(url) ?? ""
    guard !source.isEmpty else { return }
    let forum = TiebaSimpleRowParser.string(row["forumName"])
    if action == "save-image" {
      TiebaFeedImageActions.save(url: source, forumName: forum, presenter: presenterViewController)
    } else {
      TiebaFeedImageActions.share(
        url: source,
        forumName: forum,
        presenter: presenterViewController,
        sourceRect: CGRect(x: view.bounds.midX, y: view.bounds.maxY - 40, width: 1, height: 1)
      )
    }
  }

  // MARK: - 行动作

  /// 不感兴趣：原因面板 → 上报 → 折叠退场（与动态流同一面板类/上报接口）。
  func presentDislikeSheet(_ row: [String: Any], index: Int) {
    TiebaSceneHaptics.fire("sheet-present")
    let sheet = TiebaDislikeSheetViewController { [weak self] ids in
      self?.submitDislike(row, index: index, ids: ids)
    }
    present(sheet, animated: true)
  }

  func submitDislike(_ row: [String: Any], index: Int, ids: String) {
    let threadId = TiebaSimpleRowParser.string(row["id"]) ?? ""
    guard !threadId.isEmpty else { return }
    Task { @MainActor in
      do {
        try await TiebaFeedAPI.submitDislike(
          threadId: threadId,
          dislikeIds: ids,
          forumId: card?.forumId ?? ""
        )
        TiebaSceneHaptics.fire("action-success")
        // 先折叠再删（旧实现的折叠 id + 360ms 兜底）：三个桶一起摘，下面卡片补位。
        self.boardLists[self.currentTab]?.content.collapseRowThen(atIndex: index) { [weak self] in
          guard let self else { return }
          for tab in buckets.indices {
            buckets[tab].removeAll { TiebaSimpleRowParser.string($0["id"]) == threadId }
            rowInputsVersion += 1
          }
          publish(fresh: true)
          if makeRows().isEmpty { showState(.empty) }
        }
      } catch {
        TiebaSceneHaptics.fire("action-fail")
        TiebaStatusPill.shared.show(message: "提交失败，请稍后重试", style: .error)
      }
    }
  }

  func openThread(_ row: [String: Any]) {
    let id = TiebaSimpleRowParser.string(row["id"]) ?? ""
    guard !id.isEmpty else { return }
    TiebaSceneHaptics.fire("press")
    TiebaNavigator.shared.navigate(.thread(id: id))
  }

  func shareThread(_ row: [String: Any]) {
    let id = TiebaSimpleRowParser.string(row["id"]) ?? ""
    guard !id.isEmpty else { return }
    TiebaSceneHaptics.fire("press")
    let url = "https://tieba.baidu.com/p/\(id)"
    let title = TiebaSimpleRowParser.string(row["title"]) ?? ""
    TiebaShareSheet.present(
      text: title.isEmpty ? url : "\(title)\n\(url)",
      from: presenterViewController
    )
  }

  /// 复制帖子内容（长按卡片菜单）：标题 + 正文纯文本，**不含图片**。
  /// 取段与拼接的唯一定义在 TiebaFeedRowInteraction.postPlainText（动态流共用）。
  func copyPostContent(_ row: [String: Any]) {
    let text = TiebaFeedRowInteraction.postPlainText(row)
    guard !text.isEmpty else { return }
    TiebaClipboard.setString(text)
    TiebaSceneHaptics.fire("action-success")
    TiebaStatusPill.shared.show(message: "已复制帖子内容", style: .success)
  }

  /// 点赞：乐观翻转 + 失败回滚（旧实现的三桶更新收成本页）。
  func toggleLike(_ row: [String: Any]) {
    let id = TiebaSimpleRowParser.string(row["id"]) ?? ""
    guard !id.isEmpty else { return }
    guard isLoggedIn else {
      promptLogin("请先登录后再操作")
      return
    }
    let latest = likeMirror[id] ?? (TiebaSimpleRowParser.bool(row["hasAgree"]) ?? false)
    let next = !latest
    likeMirror[id] = next
    TiebaSceneHaptics.fire("like")
    applyLike(id: id, liked: next)
    let threadId = TiebaSimpleRowParser.string(row["threadId"]) ?? ""
    let firstPostId = TiebaSimpleRowParser.string(row["firstPostId"]) ?? ""
    Task { @MainActor in
      do {
        try await TiebaThreadActionAPI.setAgree(
          threadId: threadId.isEmpty ? id : threadId,
          postId: firstPostId.isEmpty ? id : firstPostId,
          agree: next
        )
        TiebaSceneHaptics.fire("action-success")
        TiebaStatusPill.shared.show(message: next ? "点赞成功" : "已取消点赞", style: .success)
      } catch {
        // 「已经点过赞了」= 目标态已达成（幂等翻转）：保持乐观态不回滚。
        if let vmError = error as? TiebaViewModelError, vmError.message.contains("点过赞") {
          TiebaSceneHaptics.fire("action-success")
          TiebaStatusPill.shared.show(message: next ? "点赞成功" : "已取消点赞", style: .success)
          return
        }
        TiebaSceneHaptics.fire("action-fail")
        self.likeMirror[id] = latest
        self.applyLike(id: id, liked: latest)
        TiebaStatusPill.shared.show(message: "点赞失败，请稍后重试", style: .error)
      }
    }
  }

  /// 三桶 + 置顶行统一改（原 updateAllBuckets）。
  func applyLike(id: String, liked: Bool) {
    // 桶数随服务端板块数变化（可能 <3）：按实际下标遍历，固定 0..<3 会越界崩溃。
    for tab in buckets.indices {
      for index in buckets[tab].indices
      where TiebaSimpleRowParser.string(buckets[tab][index]["id"]) == id {
        buckets[tab][index]["hasAgree"] = liked
        rowInputsVersion += 1
        let count = TiebaSimpleRowParser.double(buckets[tab][index]["zanNum"]) ?? 0
        buckets[tab][index]["zanNum"] = max(0, count + (liked ? 1 : -1))
      }
    }
    publish(fresh: false)
  }

  /// 屏蔽作者：只写逐 uid 键（不整表重写，避免与旧实现内存副本互相覆盖），并移除其行。
  func blockAuthor(_ row: [String: Any]) {
    let uid = TiebaSimpleRowParser.string(row["authorId"]) ?? ""
    guard !uid.isEmpty else { return }
    let name = TiebaSimpleRowParser.nonEmpty(row["authorNameShow"])
      ?? TiebaSimpleRowParser.string(row["authorName"]) ?? ""
    do {
      try TiebaBlockStore.add(
        user: TiebaBlockedUser(id: uid, uid: uid, username: name.isEmpty ? nil : name)
      )
    } catch {
      TiebaSceneHaptics.fire("action-fail")
      return
    }
    TiebaSceneHaptics.fire("action-success")
    for tab in buckets.indices {
      buckets[tab].removeAll { TiebaSimpleRowParser.string($0["authorId"]) == uid }
      rowInputsVersion += 1
    }
    publish(fresh: true)
    if makeRows().isEmpty { showState(.empty) }
  }

  // MARK: - 关注 / 签到

  func handleFollow() {
    guard isLoggedIn else {
      promptLogin("请先登录后再操作")
      return
    }
    guard let card else { return }
    TiebaSceneHaptics.fire("favorite")
    // 先翻页头（关注/已关注按钮与更多菜单同一判据），失败回滚——与主页关注
    // （TiebaUserProfileViewController.toggleFollow）同一条乐观策略：不等网络。
    let wasLike = card.isLike
    self.card?.isLike = !wasLike
    updateHeader()
    Task { @MainActor in
      // 卡片带的 tbs 优先；否则现取（缺失会向 /c/s/login 续期，对齐旧实现的 tbs 续期判据）
      let tbs = card.tbs.isEmpty ? ((try? await TiebaSession.requireTbs()) ?? "") : card.tbs
      do {
        // 用捕获时的原态分派（card 是值类型快照，但乐观翻转后读它容易误判方向）。
        if wasLike {
          try await TiebaForumFeedAPI.unlike(forumId: card.forumId, forumName: self.forumName, tbs: tbs)
          self.card?.isLike = false
          self.updateHeader()
          TiebaStatusPill.shared.show(message: "取消关注成功", style: .success)
        } else {
          let result = try await TiebaForumFeedAPI.like(
            forumId: card.forumId,
            forumName: self.forumName,
            tbs: tbs
          )
          self.card?.isLike = true
          if let levelId = result.levelId, levelId > 0 { self.card?.levelId = levelId }
          if let levelName = result.levelName, !levelName.isEmpty { self.card?.levelName = levelName }
          if let curScore = result.curScore { self.card?.curScore = curScore }
          if let levelupScore = result.levelupScore { self.card?.levelupScore = levelupScore }
          if let memberSum = result.memberSum, memberSum > 0 { self.card?.memberCount = memberSum }
          self.updateHeader()
          let text = (result.memberSum ?? 0) > 0
            ? "关注成功，本吧会员\(TiebaForumFormat.count(result.memberSum ?? 0))人"
            : "关注成功"
          TiebaStatusPill.shared.show(message: text, style: .success)
        }
        (self.parent as? TiebaRouteHostViewController)?.syncNativeScreenChrome()
        self.refreshMoreMenu()
      } catch {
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
    TiebaSceneHaptics.fire("action-success")
    Task { @MainActor in
      // 卡片带的 tbs 优先；否则现取（缺失会向 /c/s/login 续期，对齐旧实现的 tbs 续期判据）
      let tbs = card.tbs.isEmpty ? ((try? await TiebaSession.requireTbs()) ?? "") : card.tbs
      do {
        let result = try await TiebaForumFeedAPI.sign(
          forumName: self.forumName,
          tbs: tbs,
          forumId: card.forumId
        )
        if result.isSuccess {
          self.markSigned(exp: result.exp)
          TiebaStatusPill.shared.show(
            message: result.exp > 0 ? "签到成功，经验+\(result.exp)" : "签到成功",
            style: .success
          )
        } else if result.errorCode == 1101 {
          self.markSigned(exp: result.exp)
          TiebaStatusPill.shared.show(message: "今天已经签到过了", style: .success)
        } else {
          TiebaStatusPill.shared.show(
            message: result.errorMessage.isEmpty ? "签到失败，请稍后重试" : result.errorMessage,
            style: .error
          )
        }
      } catch {
        TiebaStatusPill.shared.show(message: "签到失败，请稍后重试", style: .error)
      }
    }
  }

  /// 原 markForumSigned：签到态立即上卡，经验直接加进进度（否则要等下次加载）。
  func markSigned(exp: Int) {
    card?.isSignIn = true
    // 先读后写：`card?.x = (card?.x ?? 0) + n` 的读写重叠会触发独占访问错误。
    let contSign = (card?.contSignNum ?? 0) + 1
    card?.contSignNum = contSign
    if exp > 0 {
      let curScore = (card?.curScore ?? 0) + exp
      card?.curScore = curScore
    }
    updateHeader()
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
    // payload 只带页头测量的头像矩形（协议约定的唯一字典通路）→ 转场取测量值。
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
        frame: TiebaPhotoTransition.measuredFrame(in: payload),
        contextTitle: "\(forumName)吧"
      )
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
    TiebaSceneHaptics.fire("toggle")
    classifyId = id
    let goodTab = boards.firstIndex { $0.kind == .good } ?? 2
    guard boards.indices.contains(goodTab) else { return }
    buckets[goodTab] = []
    rowInputsVersion += 1
    pages[goodTab] = 1
    hasMores[goodTab] = true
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
    switch fabFunction {
    case "back_to_top":
      revealFabIfHidden()
      boardLists[currentTab]?.scrollToTop(animated: true)
    default:
      refreshFromFab()
    }
  }

  /// FAB 刷新：回顶 + 重拉当前分段（原实现还伪造 -60 偏移强拉刷新控件，原生不必）。
  func refreshFromFab() {
    if lastScrollY > 1 { boardLists[currentTab]?.scrollToTop(animated: true) }
    revealFabIfHidden()
    animateRefreshGlyph()
    isUserRefresh = true
    load(tab: currentTab, page: 1)
  }

  @objc func fabTouchDown() {
    guard fabHidden == false else { return }
    if fabPressActive == false {
      fabPressActive = true
      // 原生 prominentGlass 自带按压反馈，不再手写缩放。
      TiebaSceneHaptics.fire("press")
    }
  }

  @objc func fabTouchUp() {
    fabPressActive = false
  }

  /// FAB 的按压/回弹与显隐共用一个表示层 transform：先读 presentation 当前值，

  func handleScroll(_ scrollView: UIScrollView) {
    let y = scrollView.contentOffset.y
    lastScrollY = y
    let isAtTop = y <= 1
    if isAtTop {
      let wasFabHidden = fabHidden
      revealFabIfHidden()
      if wasAtTop == false, wasFabHidden == false, fab.isHidden == false,
         fab.layer.animation(forKey: "tieba.fab.presentation") == nil {
        TiebaInteractiveMotion.pulse(fab, from: 0.94)
      }
      fabDirectionGate.reset()
    }
    wasAtTop = isAtTop
    // 累积方向门：一次同向滚动只翻一次；这里只做 O(1) 状态机，不触发布局/材质创建。
    guard fabFunction != "hide" else {
      fabDirectionGate.reset()
      return
    }
    guard let direction = fabDirectionGate.update(scrollView: scrollView) else { return }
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
    let values: [[String: Any]] = [
      ["v": "forum"], ["v": ""], ["v": forumId], ["v": name],
      ["v": avatar], ["v": "\(name)吧"], ["v": ""], ["v": ""],
      ["v": Int(Date().timeIntervalSince1970 * 1000)],
    ]
    Task.detached(priority: .utility) {
      let database = TiebaSQLite.mainDatabase
      _ = try? TiebaSQLite.shared.run(
        database: database,
        sql: "DELETE FROM visit_history WHERE type = ? AND forum_name = ?",
        params: [["v": "forum"], ["v": name]]
      )
      _ = try? TiebaSQLite.shared.run(
        database: database,
        sql: """
          INSERT INTO visit_history (
            type, thread_id, forum_id, forum_name, avatar, title, author_name, author_portrait, timestamp
          ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
          """,
        params: values
      )
      _ = try? TiebaSQLite.shared.run(
        database: database,
        sql: """
          DELETE FROM visit_history WHERE id NOT IN (
            SELECT id FROM visit_history ORDER BY timestamp DESC, id DESC LIMIT ?
          )
          """,
        params: [["v": 200]]
      )
    }
  }
}
