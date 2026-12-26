// TiebaThreadViewController 的动作片（由 TiebaThreadViewController.swift 拆出，逐字搬运；
// 成员跨文件可见性只在确实被引用的那一处放宽）。
//
// 浮动胶囊/更多 sheet 的事件分发、收藏/点赞/点踩/投票、分享与跳页弹窗，以及
// TiebaPostRowInlineActionHost 的扩展实现。

import UIKit

extension TiebaThreadViewController {

  func handleBarAction(_ action: TiebaThreadFloatingBar.Action) {
    switch action {
    case .reply:
      // 当前版本只读（TiebaThreadActionAPI 无回复写接口）：不发起请求、不伪造成功，
      // 给出诚实信息提示。
      TiebaSceneHaptics.fire("press")
      TiebaStatusPill.shared.show(message: "当前版本暂不支持回复", style: .info)
    case .copyLink:
      TiebaSceneHaptics.fire("press")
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
      if !trimmed.isEmpty { return trimmed }
    }
    let fromThread = (thread?.firstPostId ?? "")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    // 与帖子 id 相同即可断定那是映射层的兜底值，不是真首楼 id。
    return (fromThread.isEmpty || fromThread == threadId) ? "" : fromThread
  }

  /// 收藏/取消：**乐观翻转 + 失败回滚**（先翻星标、先弹提示，不等网络）。
  /// 图片快照（收藏页缩略图 KV）仍在服务端确认后才写——那写的是本地缓存，
  /// 失败时留在里面等于把"没收藏成功"的帖子塞进收藏页。
  private func toggleCollect() {
    guard requireLogin(), runOnce("collect") else { return }
    // 触觉放在登录/去重闸门之后：未登录或连点被忽略时不该响「收藏」。
    TiebaSceneHaptics.fire("favorite")
    let wasCollected = isCollected
    let next = !wasCollected
    applyCollectedState(next)
    TiebaStatusPill.shared.show(message: next ? "已收藏" : "已取消收藏", style: .success)
    let targetThreadId = threadId
    let knownFirstPostId = firstFloorPostId
    let epoch = sessionEpoch
    Task { @MainActor [weak self] in
      defer { self?.finishOnce("collect", epoch: epoch) }
      var targetFirstPostId = knownFirstPostId
      if targetFirstPostId.isEmpty {
        targetFirstPostId = await TiebaThreadActionAPI.resolveThreadFirstPostId(
          threadId: targetThreadId,
          known: ""
        ) ?? ""
      }
      guard let self, self.sessionEpoch == epoch else { return }
      do {
        try await TiebaThreadActionAPI.setStore(
          threadId: targetThreadId,
          firstPostId: targetFirstPostId,
          store: next
        )
        guard self.sessionEpoch == epoch else { return }
        if next {
          self.saveFavoriteImages(threadId: targetThreadId)
        } else {
          self.removeFavoriteImages(threadId: targetThreadId)
        }
        TiebaSceneHaptics.fire("action-success")
      } catch {
        guard self.sessionEpoch == epoch else { return }
        self.applyCollectedState(wasCollected)
        TiebaSceneHaptics.fire("action-fail")
        let detail = TiebaErrorCopy.message(for: error)
        let fallback = wasCollected ? "取消收藏失败" : "收藏失败"
        TiebaStatusPill.shared.show(message: detail.isEmpty ? fallback : detail, style: .error)
      }
    }
  }

  /// 收藏态落 UI（乐观写入与失败回滚**同一份**）：isCollected + 浮条星标。
  private func applyCollectedState(_ value: Bool) {
    isCollected = value
    syncFloatingBar()
  }

  /// 浮条（底栏）三态落 UI：赞/踩数、已赞、已收藏。thread 尚未回来时按未赞/0 显示。
  func syncFloatingBar() {
    floatingBar.configure(
      hasAgree: thread?.hasAgree ?? false,
      zanNum: thread?.zanNum ?? 0,
      isCollected: isCollected,
      palette: list.palette.base
    )
  }

  func toggleAgree(_ post: TiebaThreadPost) {
    // 主贴（1 楼）的赞在服务端是**帖级赞**：obj_type=3 + 首楼 pid。拿 obj_type=1 打首楼
    // 会被服务端按"楼层不存在"拒绝——issue #13 反馈的"帖子页主贴右上角红心 100% 失败"，
    // 而底栏浮条用同一个 pid + obj_type=3 是成功的。所以主贴红心改走帖级链路，
    // 并同步翻转/回滚浮条与主贴行两处显示，避免两个显示面状态漂移。
    if let mainPost, post.id == mainPost.id {
      agreeMainPost(post)
      return
    }
    guard !post.id.isEmpty, requireLogin(), runOnce("agree:\(post.id)") else { return }
    let next = !post.isAgree
    patchPost(post.id) {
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
        TiebaSceneHaptics.fire("action-success")
        TiebaStatusPill.shared.show(message: next ? "点赞成功" : "已取消点赞", style: .success)
      } catch {
        guard let self, self.sessionEpoch == epoch else { return }
        self.patchPost(targetPostId) {
          $0.isAgree = !next
          $0.agreeNum = max(0, $0.agreeNum + (next ? -1 : 1))
        }
        self.republishRow(postId: targetPostId)
        TiebaSceneHaptics.fire("action-fail")
        TiebaStatusPill.shared.show(message: "点赞失败，请稍后重试", style: .error)
      }
    }
  }

  /// 主贴红心 = 帖级点赞（见 toggleAgree 顶部注释）：与底栏浮条同一条链路，
  /// 额外同步主贴行的 isAgree/agreeNum（两处显示同一个"已赞"状态）。
  private func agreeMainPost(_ post: TiebaThreadPost) {
    guard requireLogin(), runOnce("threadAgree") else { return }
    // 触觉已由行视图的 handleAgree 发过（TiebaPostRowView+Action），这里不再重复发。
    // 优先信 thread（浮条的数据源）；线程信息还没回来时退回主贴行自己。
    let next = !(thread?.hasAgree ?? post.isAgree)
    applyAgreeState(next, toMainPostId: post.id)
    let targetThreadId = threadId
    let knownFirstPostId = firstFloorPostId
    let mainPostId = post.id
    let epoch = sessionEpoch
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
        self.applyAgreeState(!next, toMainPostId: mainPostId)
        TiebaSceneHaptics.fire("action-fail")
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
        TiebaSceneHaptics.fire("action-success")
        TiebaStatusPill.shared.show(message: next ? "点赞成功" : "已取消点赞", style: .success)
      } catch {
        guard self.sessionEpoch == epoch else { return }
        // 「已经点过赞了」= 目标态已达成（幂等翻转）：保持乐观态不回滚。
        if let vmError = error as? TiebaViewModelError, vmError.message.contains("点过赞") {
          TiebaSceneHaptics.fire("action-success")
          TiebaStatusPill.shared.show(message: next ? "点赞成功" : "已取消点赞", style: .success)
          return
        }
        self.applyAgreeState(!next, toMainPostId: mainPostId)
        TiebaSceneHaptics.fire("action-fail")
        TiebaStatusPill.shared.show(message: "点赞失败，请稍后重试", style: .error)
      }
    }
  }

  /// 帖级赞的显示态写入（乐观态与失败回滚共用）：thread.hasAgree/zanNum + 浮条 +
  /// 主贴行的 isAgree/agreeNum。两处显示同一计数，必须一起动。
  private func applyAgreeState(_ agreed: Bool, toMainPostId mainPostId: String) {
    if var current = thread {
      current.hasAgree = agreed
      current.zanNum = max(0, current.zanNum + (agreed ? 1 : -1))
      thread = current
    }
    patchPost(mainPostId) {
      $0.isAgree = agreed
      $0.agreeNum = max(0, $0.agreeNum + (agreed ? 1 : -1))
    }
    republishRow(postId: mainPostId)
    syncFloatingBar()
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
        // 显式保留 heroThreadId / sourceTitle / 工具栏：点赞后返回仍要命中原来的
        // Hero 配对；convenience init 不携带 hero 身份，不能在这条热路径上丢。
        TiebaPostRowModel(
          pageKey: current.pageKey,
          index: current.index,
          post: updated,
          isMain: current.isMain,
          canDelete: current.canDelete,
          threadAuthorId: current.threadAuthorId,
          toolbar: current.toolbar,
          preferences: current.preferences,
          blockFilter: current.blockFilter,
          palette: current.palette,
          forumName: current.forumName,
          containerWidth: current.containerWidth,
          title: current.sourceTitle,
          heroThreadId: current.heroThreadId
        )
      }.value
      guard !Task.isCancelled, let self, self.sessionEpoch == epoch,
            self.pageKey == key,
            self.rowPosts.indices.contains(index),
            self.rowPosts[index].id == postId,
            self.rowIdentities.indices.contains(index),
            self.rowIdentities[index] == identity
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
    // 触觉在**触摸回调里同步发**（改前在下面的 Task 体内：主 actor 调度一跳才振，
    // 且排在乐观更新之后——主线程正忙时这一跳就是可感的延迟）。
    TiebaSceneHaptics.fire("like")
    let next = !thread.hasAgree
    var updated = thread
    updated.hasAgree = next
    updated.zanNum = max(0, updated.zanNum + (next ? 1 : -1))
    self.thread = updated
    syncFloatingBar()
    let targetThreadId = threadId
    let knownFirstPostId = firstFloorPostId
    let epoch = sessionEpoch
    // 行内容不读 thread.hasAgree/zanNum（浮条是唯一显示面，已在上面 configure），
    // 此前这里的 publish 会触发整页重发布：可见行逐行重贴 attributedText（每个
    // UITextView 一次全文排版，主线程 10-30ms 一卡）——两处 publish 全删。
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
        self.rollbackThreadAgree(next: next)
        TiebaSceneHaptics.fire("action-fail")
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
        TiebaSceneHaptics.fire("action-success")
        TiebaStatusPill.shared.show(message: next ? "点赞成功" : "已取消点赞", style: .success)
      } catch {
        guard self.sessionEpoch == epoch else { return }
        // 「已经点过赞了」= 目标态已达成（幂等翻转）：保持乐观态不回滚。
        if let vmError = error as? TiebaViewModelError, vmError.message.contains("点过赞") {
          TiebaSceneHaptics.fire("action-success")
          TiebaStatusPill.shared.show(message: next ? "点赞成功" : "已取消点赞", style: .success)
          return
        }
        self.rollbackThreadAgree(next: next)
        TiebaSceneHaptics.fire("action-fail")
        TiebaStatusPill.shared.show(message: "点赞失败，请稍后重试", style: .error)
      }
    }
  }

  private func rollbackThreadAgree(next: Bool) {
    guard var rollback = thread else { return }
    rollback.hasAgree = !next
    rollback.zanNum = max(0, rollback.zanNum + (next ? -1 : 1))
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
    TiebaNavigator.shared.navigate(
      .subposts(
        threadId: threadId,
        postId: post.id,
        forumId: thread?.forumId ?? "",
        // 热门档服务端不回楼层号（floor=0）：传 nil 让楼中楼页显示"第?楼"，
        // 首包后由 floorPost.floor 补——传 0 会顶栏固定成"第0楼回复"（用户实证）。
        floor: post.floor > 0 ? post.floor : nil,
        threadAuthorId: thread?.authorId ?? "",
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

/// 行内投票卡与踩按钮的回调宿主：两个动作都要「网络状态机 + 单行模型重建 +
/// 失败回滚」，行视图只负责命中与画，状态全在这里收敛（与点赞 toggleAgree 同纪律：
/// 乐观更新 → republishRow 局部重贴 → 失败整段回滚 → pill 提示）。
extension TiebaThreadViewController: TiebaPostRowInlineActionHost {
  func postRow(_ row: TiebaPostRowView, didRequestPollVoteFor postId: String, optionIndex: Int) {
    votePoll(postId: postId, optionIndex: optionIndex)
  }

  func postRow(_ row: TiebaPostRowView, didRequestDisagreeFor postId: String) {
    toggleDisagree(postId: postId)
  }

  /// F-B：投票。单选 = 换选（点已选项只提示、不撤票：百度没有撤票接口）；
  /// 多选 = 逐项加减。乐观结算后走 cmd=309006，失败把整份 poll 回滚。
  private func votePoll(postId: String, optionIndex: Int) {
    guard let snapshot = sourcePost(id: postId), let poll = snapshot.poll else { return }
    guard poll.isClosed == false else {
      TiebaStatusPill.shared.show(message: "投票已结束", style: .info)
      return
    }
    let validIndexes = Set(poll.options.map(\.index))
    guard validIndexes.contains(optionIndex) else { return }
    guard requireLogin(), runOnce("poll:\(postId)") else { return }
    let current = poll.polledIndexes.filter { validIndexes.contains($0) }
    var nextPolled = current
    if poll.isMulti {
      if let index = nextPolled.firstIndex(of: optionIndex) {
        nextPolled.remove(at: index)
      } else {
        nextPolled.append(optionIndex)
      }
    } else if current.contains(optionIndex) {
      nextPolled = []
    } else {
      nextPolled = [optionIndex]
    }
    guard nextPolled != current else {
      finishOnce("poll:\(postId)")
      return
    }
    guard nextPolled.isEmpty == false else {
      // 单选再点已选项 = 想撤票：本地不重置，只提示（与网页/安卓一致）。
      TiebaStatusPill.shared.show(message: "投票后不能撤销", style: .info)
      finishOnce("poll:\(postId)")
      return
    }
    let targetThreadId: String = {
      if let id = thread?.id, !id.isEmpty { return id }
      return threadId
    }()
    TiebaSceneHaptics.fire("toggle")
    patchPost(postId) { post in
      guard var updated = post.poll else { return }
      updated.applyingVote(indexes: nextPolled)
      post.poll = updated
    }
    republishRow(postId: postId)
    let epoch = sessionEpoch
    Task { @MainActor [weak self] in
      defer { self?.finishOnce("poll:\(postId)", epoch: epoch) }
      do {
        try await TiebaThreadActionAPI.votePoll(
          threadId: targetThreadId,
          optionIndexes: nextPolled
        )
        guard let self, self.sessionEpoch == epoch else { return }
        TiebaSceneHaptics.fire("action-success")
        TiebaStatusPill.shared.show(message: "投票成功", style: .success)
      } catch {
        guard let self, self.sessionEpoch == epoch else { return }
        self.patchPost(postId) { $0.poll = poll }
        self.republishRow(postId: postId)
        TiebaSceneHaptics.fire("action-fail")
        TiebaStatusPill.shared.show(message: "投票失败，请稍后重试", style: .error)
      }
    }
  }

  /// F-C：点踩/取消点踩。与赞互斥：踩下去先本地清赞（服务端 agree_type=5 会顶掉赞，
  /// 不额外发一次取消赞请求），失败把赞态与 thread 浮条一起回滚。
  private func toggleDisagree(postId: String) {
    guard let snapshot = sourcePost(id: postId) else { return }
    guard requireLogin(), runOnce("disagree:\(postId)") else { return }
    let next = !snapshot.isDisagree
    let isMain = postId == mainPost?.id
    // 主贴踩落到首楼 id（与点赞同判据）；objs_type 3 = 帖级、1 = 楼层。
    let targetPostId = isMain && firstFloorPostId.isEmpty == false ? firstFloorPostId : postId
    let objType = isMain ? 3 : 1
    let threadBefore = thread
    TiebaSceneHaptics.fire("toggle")
    if next, snapshot.isAgree {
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
      defer { self?.finishOnce("disagree:\(postId)", epoch: epoch) }
      do {
        try await TiebaThreadActionAPI.setDisagree(
          threadId: targetThreadId,
          postId: targetPostId,
          disagree: next,
          objType: objType
        )
        guard let self, self.sessionEpoch == epoch else { return }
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
        if isMain {
          self.thread = threadBefore
          self.syncFloatingBar()
        }
        self.republishRow(postId: postId)
        TiebaSceneHaptics.fire("action-fail")
        TiebaStatusPill.shared.show(message: "点踩失败，请稍后重试", style: .error)
      }
    }
  }
}
