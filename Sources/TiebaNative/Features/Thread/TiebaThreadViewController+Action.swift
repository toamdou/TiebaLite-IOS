// TiebaThreadViewController 的动作片（由 TiebaThreadViewController.swift 拆出，逐字搬运；
// 成员跨文件可见性只在确实被引用的那一处放宽）。
//
// 浮动胶囊/更多 sheet 的事件分发、收藏/点赞/点踩/投票、分享与跳页弹窗，以及
// TiebaPostRowInlineActionHost 的扩展实现。

import UIKit

extension TiebaThreadViewController {

  func handleBarAction(_ action: TiebaThreadFloatingBar.Action) {
    switch action {
    case .copyLink:
      copyLink(postId: nil)
    case .agree:
      guard let thread else { return }
      agreeThread(thread)
    case .collect:
      toggleCollect()
    case .more:
      TiebaSceneHaptics.fire("sheet-present")
      // title/forumId/forumName/isCollected 在迁移前也只是随路由携带、sheet 从未读取，
      // 类型化后不再传（sheet 实际消费的只有这四项）。
      TiebaNavigator.shared.navigate(
        .threadMore(
          id: threadId,
          canDelete: thread?.authorId == TiebaBackgroundSnapshot.shared.uid,
          seeLz: seeLz,
          sort: sort
        )
      )
    }
  }

  func handleMoreAction(_ action: TiebaThreadMoreSignal.Action) {
    switch action {
    case .seeLz:
      let previous = seeLz
      seeLz.toggle()
      TiebaSceneHaptics.fire("toggle")
      reloadReplies(rollbackSeeLz: previous)
    case .selectSort(let next):
      guard next != sort else { return }
      let previous = sort
      sort = next
      TiebaSceneHaptics.fire("toggle")
      reloadReplies(rollbackSort: previous)
    case .jump:
      presentJumpDialog()
    case .copyLink:
      copyLink(postId: nil)
    case .share:
      share(post: nil)
    }
  }

  // MARK: - 动作

  /// 帖级写操作的 post_id（帖级点赞 / 收藏的锚点）：**必须是首楼的 post id，不能是
  /// 帖子 id**。`thread.firstPostId` 不可信——服务端不回 ThreadInfo.first_post_id(40)
  /// 时映射层会拿**帖子 id** 顶上（TiebaThreadAPI 的兜底），拿它当 post_id 发出去
  /// 服务端按"该楼层不存在"回错，表现就是"点收藏永远失败"（旧实现/Kotlin 传的都是
  /// 首楼 id：旧实现 = 钉住主贴 id，Kotlin = 可见楼 id）。
  private var firstFloorPostId: String {
    if let id = mainPost?.id {
      let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
      if !trimmed.isEmpty, trimmed != "0", trimmed != threadId { return trimmed }
    }
    let fromThread = (thread?.firstPostId ?? "")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    // 与帖子 id 相同即可断定那是映射层的兜底值，不是真首楼 id。
    return (fromThread.isEmpty || fromThread == "0" || fromThread == threadId) ? "" : fromThread
  }

  @objc func favoriteChanged(_ note: Notification) {
    guard note.object as? String == threadId else { return }
    syncFavoriteChange()
  }

  func syncFavoriteChange() {
    guard let state = TiebaFavoriteChanges.state(threadId) else {
      if collectionPending {
        collectionPending = false
        isCollected.toggle()
        syncFloatingBar()
      }
      return
    }
    collectionPending = state.pending
    isCollected = state.selected
    syncFloatingBar()
  }

  private func toggleCollect() {
    guard requireLogin(), !collectionPending else { return }
    let previous = isCollected
    let next = !previous
    let id = threadId
    let uid = TiebaSession.activeUid
    let epoch = TiebaSession.currentSessionEpoch
    guard TiebaFavoriteChanges.begin(id, selected: next) else { return }
    let known = firstFloorPostId
    let images = (mainPost?.images ?? []).map { $0.src.isEmpty ? $0.originSrc : $0.src }
      .filter { !$0.isEmpty }.prefix(6)
    // 离开详情不取消用户已经提交的操作。换号时连同补查首楼的旧结果一起作废。
    Task { @MainActor [weak self] in
      let current = { epoch == TiebaSession.currentSessionEpoch && uid == TiebaSession.activeUid }
      do {
        guard current() else { return }
        var pid = known
        if next && pid.isEmpty {
          pid = await TiebaThreadActionAPI.resolveThreadFirstPostId(threadId: id) ?? ""
        }
        guard current() else { return }
        guard !next || !pid.isEmpty else { throw TiebaForumAPIError.invalidResponse }
        try await TiebaThreadActionAPI.setStore(threadId: id, firstPostId: pid, store: next)
        guard current() else { return }
        if !next { TiebaVisitHistoryStore.removeFavoriteImages(tid: id) }
        else if !images.isEmpty { TiebaVisitHistoryStore.saveFavoriteImages(tid: id, images: Array(images)) }
        TiebaFavoriteChanges.finish(id, selected: next, success: true, fromDetail: true)
        guard self?.hasAppeared == true else { return }
        TiebaSceneHaptics.fire("favorite")
        TiebaStatusPill.shared.show(message: next ? "已收藏" : "已取消收藏", style: .success)
      } catch {
        guard current() else { return }
        TiebaFavoriteChanges.finish(id, selected: previous, success: false)
        guard self?.hasAppeared == true else { return }
        let detail = TiebaErrorCopy.message(for: error)
        let fallback = previous ? "取消收藏失败" : "收藏失败"
        TiebaStatusPill.shared.show(message: detail.isEmpty ? fallback : "\(fallback)，\(detail)", style: .error)
      }
    }
  }

  /// 浮条（底栏）三态落 UI：赞/踩数、已赞、已收藏。thread 尚未回来时按未赞/0 显示。
  func syncFloatingBar() {
    floatingBar.configure(
      hasAgree: thread?.hasAgree ?? false,
      zanNum: thread?.zanNum ?? 0,
      isCollected: isCollected,
      collectionPending: collectionPending,
      palette: list.palette.base
    )
  }

  func toggleAgree(_ post: TiebaThreadPost) {
    // 主贴（1 楼）的赞在服务端是**帖级赞**：obj_type=3 + 首楼 pid。拿 obj_type=1 打首楼
    // 会被服务端按"楼层不存在"拒绝——issue #13 反馈的"帖子页主贴右上角红心 100% 失败"，
    // 而底栏浮条用同一个 pid + obj_type=3 是成功的。所以主贴红心改走帖级链路，
    // 并同步翻转/回滚浮条与主贴行两处显示，避免两个显示面状态漂移。
    if let mainPost, post.id == mainPost.id {
      if let thread { agreeThread(thread) }
      return
    }
    guard !post.id.isEmpty, let post = sourcePost(id: post.id),
          requireLogin(), runOnce("agree:\(post.id)") else { return }
    let next = !post.isAgree
    patchPost(post.id) {
      if next && $0.isDisagree {
        $0.isDisagree = false
        $0.disagreeNum = max(0, $0.disagreeNum - 1)
      }
      $0.isAgree = next
      $0.agreeNum = max(0, $0.agreeNum + (next ? 1 : -1))
    }
    republishRow(postId: post.id)
    let targetThreadId = threadId
    let targetPostId = post.id
    let epoch = sessionEpoch
    Task { @MainActor [weak self] in
      defer { self?.finishOnce("agree:\(targetPostId)", epoch: epoch) }
      do {
        try await TiebaThreadActionAPI.setAgree(
          threadId: targetThreadId,
          postId: targetPostId,
          agree: next,
          objType: 1
        )
        guard let self, self.sessionEpoch == epoch else { return }
        if self.hasAppeared { TiebaSceneHaptics.fire("like") }
      } catch {
        guard let self, self.sessionEpoch == epoch else { return }
        self.patchPost(targetPostId) {
          $0.isDisagree = post.isDisagree
          $0.disagreeNum = post.disagreeNum
          $0.isAgree = post.isAgree
          $0.agreeNum = max(0, post.agreeNum)
        }
        self.republishRow(postId: targetPostId)
        guard self.hasAppeared else { return }
        TiebaStatusPill.shared.show(message: "点赞失败，请稍后重试", style: .error)
      }
    }
  }

  /// 点赞的单行重建（乐观态与失败回滚同路径）：整页 publish 会把每层楼的富文本
  /// 装配与 TextKit 测量全部重跑一遍，而点赞只改本行的 isAgree/agreeNum。
  private func republishRow(postId: String) {
    guard let index = rowIndexById[postId] ?? rowPosts.firstIndex(where: { $0.id == postId }),
          let current = TiebaPostRowMetrics.shared.row(pageKey: pageKey, index: index),
          let updated = sourcePost(id: postId)
    else { return }
    if rowIndexById[postId] == nil { rowIndexById[postId] = index }
    rowPosts[index] = updated
    let fingerprint = TiebaPostRowFingerprint.make(updated)
    let identity = TiebaPostRowIdentity.make(updated, fingerprint: fingerprint)
    if rowIdentities.indices.contains(index) { rowIdentities[index] = identity }
    let key = pageKey
    let epoch = sessionEpoch
    Task { @MainActor [weak self] in
      let model = await Task.detached(priority: .userInitiated) {
        TiebaPostRowModel(replacing: current, post: updated)
      }.value
      guard !Task.isCancelled, let self, self.sessionEpoch == epoch,
            self.pageKey == key,
            self.rowPosts.indices.contains(index),
            self.rowPosts[index].id == postId,
            self.rowIdentities.indices.contains(index),
            self.rowIdentities[index] == identity,
            TiebaPostRowMetrics.shared.row(pageKey: key, index: index) === current
      else { return }
      TiebaPostRowMetrics.shared.replace(pageKey: key, index: index, model: model)
      // 模型与内容摘要一并落定：下次整页发布可直接复用这一行，不重算摘要/重测。
      // 仅当上一轮发布槽位仍是我们出发时那一份模型才回写，避免期间已落地的
      // 换主题/换宽整页重推被这份按旧输入构建的模型覆盖（缓存污染）。
      if self.lastPublishedModels.indices.contains(index),
        self.lastPublishedModels[index] === current
      {
        self.lastPublishedModels[index] = model
        self.lastPublishedFingerprints[postId] = fingerprint
        self.lastPublishedIdentityCache[postId] = TiebaPostIdentityCacheEntry(
          fingerprint: fingerprint,
          context: TiebaPostRowFingerprint.identityContext,
          identity: identity
        )
      }
      // 单行重配：只更新该行身份/几何，不重建整页快照、不重算整页 O(N) 身份。
      self.list.reconfigureRow(pageKey: key, index: index, identity: identity)
    }
  }

  private func agreeThread(_ thread: TiebaThreadInfo) {
    guard requireLogin(), runOnce("threadAgree") else { return }
    let previousPost = mainPost
    let next = !thread.hasAgree
    var updated = thread
    updated.hasAgree = next
    updated.zanNum = max(0, updated.zanNum + (next ? 1 : -1))
    self.thread = updated
    syncFloatingBar()
    let targetThreadId = threadId
    let knownFirstPostId = firstFloorPostId
    let epoch = sessionEpoch
    if let id = previousPost?.id, !id.isEmpty {
      patchPost(id) {
        $0.isAgree = next
        $0.agreeNum = updated.zanNum
        if next && $0.isDisagree {
          $0.isDisagree = false
          $0.disagreeNum = max(0, $0.disagreeNum - 1)
        }
      }
      republishRow(postId: id)
    }
    Task { @MainActor [weak self] in
      defer { self?.finishOnce("threadAgree", epoch: epoch) }
      let resolvedPostId: String?
      if knownFirstPostId.isEmpty {
        resolvedPostId = await TiebaThreadActionAPI.resolveThreadFirstPostId(
          threadId: targetThreadId,
          known: ""
        )
      } else {
        resolvedPostId = knownFirstPostId
      }
      guard let self, self.sessionEpoch == epoch else { return }
      guard let targetPostId = resolvedPostId else {
        self.rollbackThreadAgree(previous: thread, post: previousPost)
        guard self.hasAppeared else { return }
        TiebaStatusPill.shared.show(message: "点赞失败，请稍后重试", style: .error)
        return
      }
      do {
        try await TiebaThreadActionAPI.setAgree(
          threadId: targetThreadId,
          postId: targetPostId,
          agree: next,
          objType: 3
        )
        guard self.sessionEpoch == epoch else { return }
        if self.hasAppeared { TiebaSceneHaptics.fire("like") }
      } catch {
        guard self.sessionEpoch == epoch else { return }
        // 「已经点过赞了」= 目标态已达成（幂等翻转）：保持乐观态不回滚。
        if next, let vmError = error as? TiebaViewModelError, vmError.message.contains("点过赞") {
          return
        }
        self.rollbackThreadAgree(previous: thread, post: previousPost)
        guard self.hasAppeared else { return }
        TiebaStatusPill.shared.show(message: "点赞失败，请稍后重试", style: .error)
      }
    }
  }

  private func rollbackThreadAgree(previous: TiebaThreadInfo, post: TiebaThreadPost?) {
    if let post, mainPost?.id == post.id {
      patchPost(post.id) {
        $0.isAgree = post.isAgree
        $0.agreeNum = post.agreeNum
        $0.isDisagree = post.isDisagree
        $0.disagreeNum = post.disagreeNum
      }
      republishRow(postId: post.id)
    }
    guard var rollback = thread else { return }
    rollback.hasAgree = previous.hasAgree
    rollback.zanNum = max(0, previous.zanNum)
    thread = rollback
    syncFloatingBar()
  }

  /// 按 id 取当前楼：主贴钉在 mainPost、回复在 posts。
  /// 主贴被排除出 posts（第 0 行单独发布），只查一个集合会让主贴的乐观更新、
  /// 失败回滚、单行重建三条链路一起空转（点红心不动、失败也不回滚）。
  private func sourcePost(id: String) -> TiebaThreadPost? {
    if let parent = mainPost, parent.id == id { return parent }
    return posts.first { $0.id == id }
  }

  private func patchPost(_ postId: String, _ patch: (inout TiebaThreadPost) -> Void) {
    postRevision &+= 1
    // 内容摘要/身份按 id 缓存：改写过的楼先失效，下次整页发布/prepare 按新内容重算。
    lastPublishedFingerprints[postId] = nil
    lastPublishedIdentityCache[postId] = nil
    if let index = posts.firstIndex(where: { $0.id == postId }) {
      patch(&posts[index])
    } else if var parent = mainPost, parent.id == postId {
      patch(&parent)
      mainPost = parent
    }
  }

  func share(post: TiebaThreadPost?) {
    TiebaSceneHaptics.fire("press")
    let url = post.map { buildThreadUrl(postId: $0.id) } ?? buildThreadUrl(postId: nil)
    // 分享文案 = 标题 + 吧名 + 链接。吧名对收件人是有用信息（判断这是哪个吧的帖子），
    // 贴在标题下面一行，和吧页分享的「XX吧\n链接」同构。
    let forumName = thread?.forumName.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let forumDisplay = forumName.tiebaForumDisplayName
    let title = thread?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    var lines: [String] = []
    if title.isEmpty == false { lines.append(title) }
    if forumDisplay.isEmpty == false { lines.append(forumDisplay) }
    lines.append(url)
    TiebaShareSheet.present(text: lines.joined(separator: "\n"), from: presenterViewController)
  }

  func copyLink(postId: String?) {
    TiebaClipboard.setString(buildThreadUrl(postId: postId))
    TiebaSceneHaptics.fire("action-success")
    TiebaStatusPill.shared.show(message: "已复制", style: .success)
  }

  private func buildThreadUrl(postId: String?) -> String {
    let tid = threadId.trimmingCharacters(in: .whitespacesAndNewlines)
      .addingPercentEncoding(withAllowedCharacters: .tiebaThreadPathSegmentAllowed) ?? threadId
    guard let postId else { return "https://tieba.baidu.com/p/\(tid)" }
    let pid = postId.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !pid.isEmpty else { return "https://tieba.baidu.com/p/\(tid)" }
    let encodedPid = pid.addingPercentEncoding(withAllowedCharacters: .tiebaURLQueryValueAllowed) ?? pid
    return "https://tieba.baidu.com/p/\(tid)?pid=\(encodedPid)\(seeLz ? "&see_lz=1" : "")"
  }

  func openSubPosts(_ post: TiebaThreadPost) {
    guard !post.id.isEmpty else { return }
    let scroll = list.collectionView
    if let index = rowIndexById[post.id],
      let frame = scroll.layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.frame {
      let offset = frame.minY - scroll.contentOffset.y - scroll.adjustedContentInset.top
      let restore: @MainActor () -> Void
      if let anchor = list.captureContentScrollAnchor() {
        restore = anchorRestorer(anchor)
      } else {
        let id = post.id
        restore = { [weak self] in
          guard let self, let index = self.rowIndexById[id] else { return }
          self.restoreReadingPosition(index: index, offset: offset)
        }
      }
      subpostsReturnAnchor = (post.id, restore)
    }
    TiebaNavigator.shared.navigate(
      .subposts(
        threadId: threadId,
        postId: post.id,
        forumId: thread?.forumId ?? "",
        // 热门档服务端不回楼层号（floor=0）：传 nil 让楼中楼页显示"第?楼"，
        // 首包后由 floorPost.floor 补——传 0 会顶栏固定成"第0楼回复"（用户实证）。
        floor: post.floor > 0 ? post.floor : nil,
        threadAuthorId: resolvedThreadAuthorId,
        forumName: thread?.forumName ?? "",
        threadTitle: thread?.title ?? ""
      )
    )
  }

  func openImageBrowser(post: TiebaThreadPost, index: Int, rect: CGRect) {
    let contextTitle = post.id == mainPost?.id
      ? (thread?.title ?? "")
      : Self.floorSummary(post)
    presentImageBrowser(post: post, index: index, rect: rect, contextTitle: contextTitle)
  }

  // MARK: - 弹窗 / 顶栏

  private func presentJumpDialog() {
    let alert = UIAlertController(title: "跳转页面", message: nil, preferredStyle: .alert)
    alert.addTextField { field in
      field.keyboardType = .numberPad
      field.placeholder = self.totalPages > 0 ? "1-\(self.totalPages)" : "页码"
      field.text = String(max(self.currentPage, 1))
    }
    alert.addAction(UIAlertAction(title: "取消", style: .cancel))
    alert.addAction(UIAlertAction(title: "跳转", style: .default) { [weak self, weak alert] _ in
      guard let self else { return }
      let raw = alert?.textFields?.first?.text ?? ""
      guard let page = Int(raw.trimmingCharacters(in: .whitespaces)),
            page >= 1, page <= Int(Int32.max),
            self.totalPages == 0 || page <= self.totalPages
      else {
        TiebaStatusPill.shared.show(
          message: self.totalPages > 0
            ? "请输入 1-\(self.totalPages) 之间的页码"
            : "请输入有效的页码",
          style: .info
        )
        return
      }
      guard page != self.currentPage else { return }
      self.jump(to: page)
    })
    presenterViewController.present(alert, animated: true)
  }
}

// MARK: - URL 编码

extension CharacterSet {
  /// 路径段编码集：只保留 unreserved，避免 `?`/`#`/`/` 等截断路径。
  static let tiebaThreadPathSegmentAllowed = CharacterSet(
    charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.~"
  )
}

// MARK: - 行内扩展动作（F-B 投票 / F-C 点踩）

extension TiebaThreadViewController: TiebaPostRowInlineActionHost {
  func pollSelection(for postId: String) -> (choices: Set<Int>, pending: Bool) {
    (pollDrafts[postId] ?? [], inFlight.contains("poll:\(postId)"))
  }

  func postRow(_ row: TiebaPostRowView, didRequestDisagreeFor postId: String) {
    toggleDisagree(postId: postId)
  }

  // 选项只改草稿。提交按钮传 nil，服务端确认前不修改人数或进度条。
  func postRow(_ row: TiebaPostRowView, didRequestPollVoteFor postId: String, optionIndex: Int?) {
    let key = "poll:\(postId)"
    guard !postId.isEmpty, !inFlight.contains(key), let poll = sourcePost(id: postId)?.poll,
          !poll.isPolled, poll.polledIndexes.isEmpty else { return }
    guard !poll.isClosed else {
      row.refreshPoll(for: postId)
      TiebaStatusPill.shared.show(message: "投票已结束", style: .info)
      return
    }
    let valid = Set(poll.options.map(\.index).filter { $0 > 0 })
    var choices = (pollDrafts[postId] ?? []).intersection(valid)
    if let optionIndex {
      guard valid.contains(optionIndex) else { return }
      if !poll.isMulti { choices = [optionIndex] }
      else if !choices.insert(optionIndex).inserted { choices.remove(optionIndex) }
      pollDrafts[postId] = choices
      row.refreshPoll(for: postId)
      return
    }
    guard !choices.isEmpty, poll.isMulti || choices.count == 1, requireLogin(), runOnce(key) else { return }
    let indexes = choices.sorted()
    let target = threadId
    let epoch = sessionEpoch
    row.refreshPoll(for: postId)
    Task { @MainActor [weak self, weak row] in
      do {
        try await TiebaThreadActionAPI.votePoll(threadId: target, optionIndexes: indexes)
        guard let self, self.sessionEpoch == epoch else { return }
        self.finishOnce(key, epoch: epoch)
        self.pollDrafts[postId] = nil
        self.patchPost(postId) { post in
          guard var updated = post.poll, !updated.isPolled, updated.polledIndexes.isEmpty else { return }
          // 写接口只确认提交，票数以随后读到的服务端快照为准。
          updated.isPolled = true
          updated.polledIndexes = indexes
          updated.tips = ["票数为提交前数据，请刷新核对", updated.tips]
            .filter { !$0.isEmpty }.joined(separator: " · ")
          post.poll = updated
        }
        self.republishRow(postId: postId)
        if self.hasAppeared {
          TiebaSceneHaptics.fire("action-success")
          TiebaStatusPill.shared.show(message: "投票成功", style: .success)
        }
        let generation = self.loadGeneration
        let page = try? await TiebaThreadAPI.page(
          threadId: target, page: 1, postId: nil, seeLz: false, sort: self.sort,
          preferCache: false, retryRead: false
        )
        guard self.sessionEpoch == epoch, self.loadGeneration == generation,
              self.mainPost?.id == postId, var result = page?.thread?.poll,
              result.isPolled || !result.polledIndexes.isEmpty else { return }
        if result.polledIndexes.isEmpty { result.polledIndexes = indexes }
        self.thread?.poll = result
        self.patchPost(postId) { $0.poll = result }
        self.republishRow(postId: postId)
      } catch {
        guard let self, self.sessionEpoch == epoch else { return }
        self.finishOnce(key, epoch: epoch)
        row?.refreshPoll(for: postId)
        // 等待提交时原行可能已被复用，当前可见的同一楼也要解除禁用。
        self.republishRow(postId: postId)
        guard self.hasAppeared else { return }
        TiebaStatusPill.shared.show(message: "未能确认投票结果，已保留选择，请刷新核对", style: .error)
      }
    }
  }

  /// F-C：点踩/取消点踩。与赞互斥：踩下去先本地清赞（服务端 agree_type=5 会顶掉赞，
  /// 不额外发一次取消赞请求），失败把赞态与 thread 浮条一起回滚。
  private func toggleDisagree(postId: String) {
    guard let snapshot = sourcePost(id: postId) else { return }
    let next = !snapshot.isDisagree
    let isMain = postId == mainPost?.id
    let key = isMain ? "threadAgree" : "agree:\(postId)"
    guard !postId.isEmpty, requireLogin(), runOnce(key) else { return }
    // 主贴踩落到首楼 id（与点赞同判据）；objs_type 3 = 帖级、1 = 楼层。
    let targetPostId = isMain && firstFloorPostId.isEmpty == false ? firstFloorPostId : postId
    let objType = isMain ? 3 : 1
    let threadBefore = thread
    if next, snapshot.isAgree || (isMain && thread?.hasAgree == true) {
      if isMain, var current = thread {
        current.hasAgree = false
        current.zanNum = max(0, current.zanNum - 1)
        thread = current
        syncFloatingBar()
      }
      patchPost(postId) { post in
        post.isAgree = false
        post.agreeNum = max(0, post.agreeNum - 1)
      }
    }
    patchPost(postId) { post in
      post.isDisagree = next
      post.disagreeNum = max(0, post.disagreeNum + (next ? 1 : -1))
    }
    republishRow(postId: postId)
    let targetThreadId: String = {
      if let id = thread?.id, !id.isEmpty { return id }
      return threadId
    }()
    let epoch = sessionEpoch
    Task { @MainActor [weak self] in
      defer { self?.finishOnce(key, epoch: epoch) }
      do {
        try await TiebaThreadActionAPI.setDisagree(
          threadId: targetThreadId,
          postId: targetPostId,
          disagree: next,
          objType: objType
        )
        guard let self, self.sessionEpoch == epoch else { return }
        guard self.hasAppeared else { return }
        TiebaSceneHaptics.fire("action-success")
        TiebaStatusPill.shared.show(message: next ? "已点踩" : "已取消点踩", style: .success)
      } catch {
        guard let self, self.sessionEpoch == epoch else { return }
        self.patchPost(postId) { post in
          post.isDisagree = snapshot.isDisagree
          post.disagreeNum = snapshot.disagreeNum
          post.isAgree = snapshot.isAgree
          post.agreeNum = snapshot.agreeNum
        }
        if isMain, let threadBefore {
          self.thread?.hasAgree = threadBefore.hasAgree
          self.thread?.zanNum = threadBefore.zanNum
          self.syncFloatingBar()
        }
        self.republishRow(postId: postId)
        guard self.hasAppeared else { return }
        TiebaSceneHaptics.fire("action-fail")
        TiebaStatusPill.shared.show(message: "点踩失败，请稍后重试", style: .error)
      }
    }
  }
}
