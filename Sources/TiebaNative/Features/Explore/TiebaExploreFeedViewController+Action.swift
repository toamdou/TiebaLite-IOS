// 发现流控制器 · 事件与动作（S3 千行拆分：从 TiebaExploreFeedViewController.swift 逐字搬出，纯搬运）。
// 职责：列表事件分发（handleEvent）、行点击/菜单/图片长按、目标解析（resolvedThreadTarget）、
//       打开/分享/复制/点赞/屏蔽作者、屏蔽吧（blockForum / removeForumRows）、不感兴趣面板（dislike）。
// 状态仍声明在主文件（extension 不能存属性）；类内 private 因跨文件访问放宽为 internal。

import UIKit

extension TiebaExploreFeedViewController {
  // MARK: - 事件

  func handleEvent(_ event: TiebaKindListEvent) {
    switch event {
    case .rowTap(let index, let region, let actionIndex):
      handleRowTap(index: index, region: region, actionIndex: actionIndex)
    case .menuAction(let index, let action):
      handleMenuAction(index: index, action: action)
    case .mediaAction(let index, _, let action, let url, let originURL):
      handleMediaAction(index: index, action: action, url: url, originURL: originURL)
    case .reachEnd, .footerTap:
      loadMore()
    case .visibleRangeChange(let start, let end, _):
      // 滚动停稳后预热可见的前两条帖子（issue #16 第 4 点：进帖更快）。
      let ids = (start..<min(end, items.count)).compactMap { index -> String? in
        guard let thread = items[index]["threadInfo"] as? [String: Any] else { return nil }
        return TiebaSimpleRowParser.string(thread["id"])
      }
      TiebaThreadWarmup.schedule(ids)
    case .refreshRequested:
      TiebaSceneHaptics.fire("press")
      isUserRefresh = true
      needsTopAnchorAfterRefresh = list.isAtTop
      reload()
    default:
      break
    }
  }

  func thread(at index: Int) -> [String: Any]? {
    guard items.indices.contains(index) else { return nil }
    return items[index]["threadInfo"] as? [String: Any]
  }

  func value(_ thread: [String: Any], _ key: String) -> String {
    TiebaSimpleRowParser.string(thread[key]) ?? ""
  }

  func handleRowTap(index: Int, region: String, actionIndex: Int?) {
    guard let thread = thread(at: index) else { return }
    switch region {
    case "avatar":
      // 动态页卡片作者区是「吧头像 + 吧名」：点头像/名字进吧，不再进用户主页。
      if thread["forumIdentity"] as? Bool == true {
        let forumName = value(thread, "forumName")
        guard !forumName.isEmpty else { return }
        TiebaSceneHaptics.fire("press")
        TiebaNavigator.shared.navigate(.forum(name: forumName))
        return
      }
      let uid = value(thread, "authorId")
      guard !uid.isEmpty else { return }
      TiebaSceneHaptics.fire("press")
      TiebaNavigator.shared.navigate(.user(uid: uid))
    case "chip":
      let forumName = value(thread, "forumName")
      guard !forumName.isEmpty else { return }
      TiebaSceneHaptics.fire("press")
      TiebaNavigator.shared.navigate(.forum(name: forumName))
    case "showMore":
      let id = value(thread, "id")
      guard !id.isEmpty, expandedIds.insert(id).inserted else { return }
      TiebaSceneHaptics.fire("toggle")
      // 只改了一行的展开态：换页键会让全部行标识失效 → 整页 reload 重建（位图/图片全重贴）。
      // 与话题页同动作、以及本页 applyLike 一致，走同页键 diff 只重配这一行。
      publishInPlace()
    case "action":
      switch actionIndex {
      case 0: openThread(thread)
      case 1: shareThread(thread)
      case 2: toggleLike(thread)
      default: break
      }
    case "media":
      // 真图点击已由原生查看器直开；到这里的只有视频 poster（进帖）。
      guard !hasImageMedia(thread) else { return }
      openThread(thread)
    case "quote":
      // 转发引用卡 → 原帖；老数据缺 tid 退回整卡进帖。
      if let quoteId = TiebaFeedRowInteraction.quotedThreadId(in: thread) {
        TiebaSceneHaptics.fire("press")
        TiebaNavigator.shared.navigate(.thread(id: quoteId))
      } else {
        openThread(thread)
      }
    default:
      openThread(thread)
    }
  }

  func handleMenuAction(index: Int, action: String) {
    guard let thread = thread(at: index) else { return }
    switch action {
    case "share":
      // 长按卡片菜单的「分享帖子」：与操作栏分享同一份实现（同一入口，不另写一套）。
      shareThread(thread)
    case "copy-content":
      copyPostContent(thread)
    case "dislike":
      presentDislikeSheet(thread)
    case "block":
      blockAuthor(thread)
    case "block-forum":
      blockForum(thread)
    case "copy-title":
      let title = value(thread, "title")
      guard !title.isEmpty else { return }
      TiebaClipboard.setString(title)
    default:
      break
    }
  }

  /// 行内图片长按菜单（保存照片 / 分享照片）：url 优先 originURL（空串按缺省，
  /// 与旧 payload 判读同）。
  func handleMediaAction(index: Int, action: String, url: String?, originURL: String?) {
    guard let thread = thread(at: index) else { return }
    let source = (originURL.flatMap { $0.isEmpty ? nil : $0 }) ?? url ?? ""
    guard !source.isEmpty else { return }
    let forumName = value(thread, "forumName")
    if action == "save-image" {
      TiebaFeedImageActions.save(url: source, forumName: forumName, presenter: self)
    } else {
      TiebaFeedImageActions.share(
        url: source,
        forumName: forumName,
        presenter: self,
        sourceRect: CGRect(x: view.bounds.midX, y: view.bounds.maxY - 40, width: 1, height: 1)
      )
    }
  }

  // MARK: - 动作

  /// 推荐卡的 **id 通道**解析：回复类卡片的 id(1) 是**回复 pid**、threadId(2) 才是帖子本体；
  /// 普通卡片的 id 与 threadId 是同一个对象。点击与点赞共用这一处，避免两边各判一次
  /// （判错一次就是"帖子已被删除"或赞错对象）。
  ///
  /// - Returns: threadId 为空 = 解析不出帖子本体。**绝不退回 id**：把 pid 当帖子 id 请求，
  ///   服务端只会回"帖子不存在"，前端就显示"帖子已被删除"——正是用户报的那个 bug。
  ///   replyPostId 非空 = 要定位到的那一楼（有它进帖直接落楼）。
  func resolvedThreadTarget(_ thread: [String: Any]) -> (threadId: String, replyPostId: String?) {
    let postId = value(thread, "postId")
    // 回复卡判据：被推荐回复的 pid 与首楼 pid 不同（普通帖卡的 post_id 就是首楼 pid）。
    let isReplyCard = !postId.isEmpty && postId != value(thread, "firstPostId")
    // ① 首选：threadId 字段（回复卡上它才是帖子本体）。带 pid 锚点 → 进帖直接落到那一楼。
    let threadId = value(thread, "threadId")
    if !threadId.isEmpty { return (threadId, isReplyCard ? postId : nil) }
    if isReplyCard {
      // ② 次选：被回复的主题帖（mapper 的 originThreadInfo.threadId，"回复：xxx" 的 xxx）。
      //    能点开就行；**不带 pid 锚点**——无法确认被推荐的那条回复就在这张帖里
      //    （origin 可能是"引用"的那张帖），带错 pid 只会让帖子页白找一趟。
      let origin = thread["originThreadInfo"] as? [String: Any]
      let originThreadId = TiebaSimpleRowParser.string(origin?["threadId"]) ?? ""
      return (originThreadId, nil)
    }
    // ③ 普通卡：id 与 threadId 是同一个对象，允许用 id。
    return (value(thread, "id"), nil)
  }

  func openThread(_ thread: [String: Any]) {
    let target = resolvedThreadTarget(thread)
    guard !target.threadId.isEmpty else { return }
    TiebaSceneHaptics.fire("press")
    TiebaNavigator.shared.navigate(.thread(id: target.threadId, postId: target.replyPostId))
  }

  func shareThread(_ thread: [String: Any]) {
    // 帖子本体 id 必须走与导航/点赞**同一个**解析：回复推荐卡的 id 是回复 pid，
    // 拿它拼 /p/<pid> 只会分享出一个打不开的链接（分享按钮此前就是这条路径）。
    let id = resolvedThreadTarget(thread).threadId
    guard !id.isEmpty else { return }
    TiebaSceneHaptics.fire("press")
    let url = "https://tieba.baidu.com/p/\(id)"
    let title = value(thread, "title")
    TiebaShareSheet.present(text: title.isEmpty ? url : "\(title)\n\(url)", from: self)
  }

  /// 复制帖子内容（长按卡片菜单）：标题 + 正文纯文本，**不含图片**。
  /// 取段与拼接的唯一定义在 TiebaFeedRowInteraction.postPlainText（吧页共用）。
  func copyPostContent(_ thread: [String: Any]) {
    let text = TiebaFeedRowInteraction.postPlainText(thread)
    guard !text.isEmpty else { return }
    TiebaClipboard.setString(text)
    TiebaSceneHaptics.fire("action-success")
    TiebaStatusPill.shared.show(message: "已复制帖子内容", style: .success)
  }

  /// 点赞：乐观翻转 + 失败回滚（与帖子页/话题页同一竞态策略，镜像表防连点）。
  func toggleLike(_ thread: [String: Any]) {
    let id = value(thread, "id")
    guard !id.isEmpty, let index = items.firstIndex(where: {
      TiebaSimpleRowParser.string(($0["threadInfo"] as? [String: Any])?["id"]) == id
    }) else { return }
    guard isLoggedIn else {
      TiebaNavigator.shared.navigate(.login)
      return
    }
    let latest = likeMirror[id] ?? (TiebaSimpleRowParser.bool(thread["hasAgree"]) ?? false)
    let next = !latest
    likeMirror[id] = next
    TiebaSceneHaptics.fire("like")
    applyLike(index, next)

    // 与点击同一处解析：回复卡上 id 是 pid，不能当 threadId 发出去（否则赞错对象/请求失败）。
    let target = resolvedThreadTarget(thread)
    let knownFirstPostId = value(thread, "firstPostId")
    guard !target.threadId.isEmpty else { return }
    Task { @MainActor in
      // 首楼 pid：帖级点赞（obj_type=3）的 post_id 必须是首楼 pid，不能拿帖子 id 顶上
      //（服务端回"楼层不存在"）——issue #13：分享按钮右侧红心 100% 失败即此。
      // 推荐流 ThreadInfo 不回首楼字段，缺了就按需解析（帖子页数据缓存可直接命中）。
      guard let likePostId = await TiebaThreadActionAPI.resolveThreadFirstPostId(
        threadId: target.threadId,
        known: knownFirstPostId
      ) else {
        likeMirror[id] = latest
        if let current = items.firstIndex(where: {
          TiebaSimpleRowParser.string(($0["threadInfo"] as? [String: Any])?["id"]) == id
        }) {
          applyLike(current, latest)
        }
        TiebaSceneHaptics.fire("action-fail")
        TiebaStatusPill.shared.show(message: "点赞失败，请稍后重试", style: .error)
        return
      }
      do {
        try await TiebaThreadActionAPI.setAgree(
          threadId: target.threadId,
          postId: likePostId,
          agree: next
        )
        TiebaSceneHaptics.fire("action-success")
        TiebaStatusPill.shared.show(message: next ? "点赞成功" : "已取消点赞", style: .success)
      } catch {
        if let vmError = error as? TiebaViewModelError, vmError.message.contains("点过赞") {
          TiebaSceneHaptics.fire("action-success")
          return
        }
        TiebaSceneHaptics.fire("action-fail")
        likeMirror[id] = latest
        // 回包期间 blockAuthor / removeForumRows / submitDislike 会删行、成功 reload 会整页
        // 替换：捕获时的 index 可能已指向别行（indices.contains 挡不住）→ 按 id 现查再回滚。
        if let current = items.firstIndex(where: {
          TiebaSimpleRowParser.string(($0["threadInfo"] as? [String: Any])?["id"]) == id
        }) {
          applyLike(current, latest)
        }
        TiebaStatusPill.shared.show(message: "点赞失败，请稍后重试", style: .error)
      }
    }
  }

  func applyLike(_ index: Int, _ liked: Bool) {
    guard items.indices.contains(index), var info = items[index]["threadInfo"] as? [String: Any] else {
      return
    }
    info["hasAgree"] = liked
    let count = TiebaSimpleRowParser.double(info["zanNum"]) ?? 0
    info["zanNum"] = max(0, count + (liked ? 1 : -1))
    items[index]["threadInfo"] = info
    publishInPlace()
  }

  func blockAuthor(_ thread: [String: Any]) {
    let uid = value(thread, "authorId")
    guard !uid.isEmpty else { return }
    let name = value(thread, "authorNameShow").isEmpty
      ? value(thread, "authorName")
      : value(thread, "authorNameShow")
    let user = TiebaBlockedUser(
      id: String(Int(Date().timeIntervalSince1970 * 1000)),
      uid: uid,
      username: name.isEmpty ? nil : name
    )
    do {
      try TiebaBlockStore.add(user: user)
    } catch {
      TiebaSceneHaptics.fire("action-fail")
      return
    }
    TiebaSceneHaptics.fire("action-success")
    items.removeAll { item in
      guard let info = item["threadInfo"] as? [String: Any] else { return false }
      return value(info, "authorId") == uid
    }
    if items.isEmpty {
      showState(emptyState, animated: true)
    } else {
      publishFresh()
    }
  }

  func hasImageMedia(_ thread: [String: Any]) -> Bool {
    let media = thread["mediaList"] as? [[String: Any]] ?? []
    return media.contains { ($0["type"] as? String ?? "image") == "image" }
  }

  // MARK: - 屏蔽吧

  /// 屏蔽这个吧 = 提交推荐流的不感兴趣理由「不想看这个吧」（Kotlin DislikeBtn 同一条
  /// 链路：服务端收到该理由即不再推荐这个吧），成功后立刻收起本页该吧的所有行。
  func blockForum(_ thread: [String: Any]) {
    // 回复推荐卡上 id 是回复 pid：提交给服务端的必须是与进帖/点赞同一个帖子本体 id。
    let threadId = resolvedThreadTarget(thread).threadId
    guard !threadId.isEmpty else { return }
    let name = TiebaFeedRowFallback.forumName(thread)
    let forumId = value(thread, "forumId")
    Task { @MainActor in
      do {
        try await TiebaFeedAPI.submitDislike(
          threadId: threadId,
          dislikeIds: TiebaDislikeSheetViewController.forumReasonId,
          forumId: forumId
        )
        TiebaSceneHaptics.fire("action-success")
        TiebaStatusPill.shared.show(
          message: name.isEmpty ? "已屏蔽这个吧" : "已屏蔽 \(name)吧",
          style: .success
        )
        removeForumRows(name: name, threadId: threadId)
      } catch {
        TiebaSceneHaptics.fire("action-fail")
        TiebaStatusPill.shared.show(message: "屏蔽失败，请稍后重试", style: .error)
      }
    }
  }

  /// 移除本页该吧的所有行（被点那行先折叠，同不感兴趣的退场时序）。吧名缺失的行
  /// 只按帖子 id 命中那一行，不至于把同吧的行漏在外。
  func removeForumRows(name: String, threadId: String) {
    let remove: () -> Void = { [weak self] in
      guard let self else { return }
      self.items.removeAll { item in
        guard let info = item["threadInfo"] as? [String: Any] else { return false }
        if !name.isEmpty, TiebaFeedRowFallback.forumName(info) == name { return true }
        return TiebaSimpleRowParser.string(info["id"]) == threadId
      }
      if self.items.isEmpty {
        self.showState(self.emptyState, animated: true)
      } else {
        self.publishFresh()
      }
    }
    let index = items.firstIndex {
      TiebaSimpleRowParser.string(($0["threadInfo"] as? [String: Any])?["id"]) == threadId
    }
    guard let index else {
      remove()
      return
    }
    list.collapseRowThen(atIndex: index, remove: remove)
  }

  // MARK: - 不感兴趣

  /// 原因面板（原 BottomSheet）：系统 sheet + 多选列表（可多选，提交逗号串）。
  func presentDislikeSheet(_ thread: [String: Any]) {
    TiebaSceneHaptics.fire("sheet-present")
    let sheet = TiebaDislikeSheetViewController { [weak self] ids in
      self?.submitDislike(thread, ids: ids)
    }
    present(sheet, animated: true)
  }

  func submitDislike(_ thread: [String: Any], ids: String) {
    // 同 blockForum：不感兴趣要挂到帖子本体，回复卡的 pid 会让理由挂错对象。
    let threadId = resolvedThreadTarget(thread).threadId
    guard !threadId.isEmpty else { return }
    let forumId = value(thread, "forumId")
    Task { @MainActor in
      do {
        try await TiebaFeedAPI.submitDislike(threadId: threadId, dislikeIds: ids, forumId: forumId)
        TiebaSceneHaptics.fire("action-success")
        TiebaStatusPill.shared.show(message: "已减少此类内容推荐", style: .success)
        // 先折叠再删数据（原 JS collapsingId + 360ms 兜底同一时序）：动画期间数据
        // 保持在位，下面卡片等新快照落地才补位。
        let index = items.firstIndex {
          TiebaSimpleRowParser.string(($0["threadInfo"] as? [String: Any])?["id"]) == threadId
        }
        guard let index else { return }
        list.collapseRowThen(atIndex: index) { [weak self] in
          guard let self else { return }
          self.items.removeAll {
            TiebaSimpleRowParser.string(($0["threadInfo"] as? [String: Any])?["id"]) == threadId
          }
          if self.items.isEmpty {
            self.showState(self.emptyState, animated: true)
          } else {
            self.publishFresh()
          }
        }
      } catch {
        TiebaSceneHaptics.fire("action-fail")
        TiebaStatusPill.shared.show(message: "提交失败，请稍后重试", style: .error)
      }
    }
  }
}
