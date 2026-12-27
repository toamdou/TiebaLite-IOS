// TiebaThreadViewController 的数据片（由 TiebaThreadViewController.swift 拆出，逐字搬运；
// 成员跨文件可见性只在确实被引用的那一处放宽）。
//
// 网络请求 / 分页 / 统一发布 / 首屏两段发布 / 行模型测量与指纹；
// 与同目录 +Action（行事件与动作）、+Layout（外观与滚动）一起构成原 1292 行巨石。

import UIKit

extension TiebaThreadViewController {

  /// 只看楼主 / 排序：只重取回复（主贴卡与工具栏整块不动，也不出现骨架）。
  /// 与 reload() 的区别只有两点：keepMain（不覆盖钉住的主贴）与不换页键。
  func reloadReplies(rollbackSeeLz: Bool? = nil, rollbackSort: TiebaThreadSort? = nil) {
    // 点了就换：作废在飞的旧请求（代际自增）而不是被 isLoading 挡回去——挡回去的话
    // 药丸已显示新档位、列表还是上一次的内容（用户实证"残留切换前的内容"）。
    loadGeneration += 1
    let generation = loadGeneration
    isLoading = true
    pendingScrollRepliesToTop = false
    // 换档要等一次服务端往返（~1.3s）：期间挂个 spinner 药丸，否则点完界面毫无反应
    //（用户实证"没有加载动画"）。
    pill.show(text: "正在加载", progress: nil)
    let threadId = self.threadId
    let seeLz = self.seeLz
    let sort = self.sort
    let restoreSeeLz = rollbackSeeLz
    let restoreSort = rollbackSort
    cancelLoadTasks()
    reloadTask = TiebaLoadTrace.run("thread", owner: self) { [weak self] in
      defer {
        if let self, generation == self.loadGeneration {
          self.isLoading = false
          self.isUserRefresh = false
          self.list.endRefreshing()
        }
      }
      do {
        let page = try await TiebaThreadAPI.page(
          threadId: threadId,
          page: 1,
          postId: nil,
          seeLz: seeLz,
          sort: sort,
          // 换排序/只看楼主是用户显式动作，他要的是按新档位重新拉一遍，不吃缓存。
          preferCache: false
        )
        guard !Task.isCancelled, let self, generation == self.loadGeneration else { return }
        self.apply(page, replacing: true, generation: generation, keepMain: true)
        if generation == self.loadGeneration { self.pill.hide() }
      } catch {
        TiebaLoadTrace.current?.finish(Task.isCancelled ? "cancelled" : "failure")
        guard !Task.isCancelled, let self, generation == self.loadGeneration else { return }
        self.pendingScrollRepliesToTop = false
        self.pill.hide()
        // 失败时列表仍是旧档位内容：把筛选态一并回滚，避免 UI 档位与实际内容错位。
        if let restoreSeeLz { self.seeLz = restoreSeeLz }
        if let restoreSort { self.sort = restoreSort }
        TiebaStatusPill.shared.show(message: TiebaErrorCopy.message(for: error), style: .error)
      }
    }
  }

  func jump(to page: Int) {
    guard !isLoading else { return }
    isLoading = true
    pendingScrollRepliesToTop = false
    loadGeneration += 1
    let generation = loadGeneration
    let threadId = self.threadId
    let seeLz = self.seeLz
    let sort = self.sort
    cancelLoadTasks()
    // 跳页要等一次服务端往返：与切排序/只看楼主同口径挂加载药丸，别让用户以为没点到。
    pill.show(text: "正在加载", progress: nil)
    reloadTask = TiebaLoadTrace.run("thread", owner: self) { [weak self] in
      defer {
        if let self, generation == self.loadGeneration {
          self.isLoading = false
          self.pill.hide()
        }
      }
      do {
        let result = try await TiebaThreadAPI.page(
          threadId: threadId,
          page: page,
          postId: nil,
          seeLz: seeLz,
          sort: sort
        )
        guard !Task.isCancelled, let self, generation == self.loadGeneration else { return }
        let landed = result.current == page
        // 先置「落地后回顶」再 apply/publish：若发布在同步路径上立即落地，marker
        // 不会被错过（改前放在 apply 之后，存在同步 land 时跳页不回顶的时序窗口）。
        if landed { self.pendingScrollRepliesToTop = true }
        self.apply(result, replacing: true, generation: generation)
        if landed {
          // 新页异步测量落地后再归位：在旧页上先滚会导致新页落位时偏移被截断在中途。
          self.floatingBar.resetAtTop()
        } else {
          TiebaStatusPill.shared.show(message: "跳转失败", style: .error)
        }
      } catch {
        TiebaLoadTrace.current?.finish(Task.isCancelled ? "cancelled" : "failure")
        guard !Task.isCancelled, let self, generation == self.loadGeneration else { return }
        TiebaStatusPill.shared.show(message: TiebaErrorCopy.message(for: error), style: .error)
      }
    }
  }

  /// keepMain = 只看楼主/正序倒序的"只换回复"：主贴引用与页键都不动（换页键会让
  /// 列表走整页 reload，观感像整页重新加载了一遍——用户实证）。
  func apply(
    _ page: TiebaThreadPage,
    replacing: Bool,
    generation: Int,
    keepMain: Bool = false
  ) {
    guard generation == loadGeneration else { return }
    var trimmed = false
    /// 400 条窗口裁剪会丢掉前部旧行；按内容身份捕获锚点，落地后还原阅读位置。
    var trimAnchor: TiebaListContentAnchor?
    if replacing {
      // 整页替换：主贴只在 keepMain（切排序/只看楼主）时保持不变，可沿用其内容摘要；
      // 其余回复整批换新，清掉对应摘要缓存由后台按新内容重算（本地 patch 另行失效单行）。
      if keepMain, let mainId = mainPost?.id, !mainId.isEmpty,
        let cached = lastPublishedFingerprints[mainId]
      {
        lastPublishedFingerprints = [mainId: cached]
      } else {
        lastPublishedFingerprints = [:]
      }
      if var incoming = page.thread {
        if keepMain, let previous = thread {
          if incoming.title.isEmpty { incoming.title = previous.title }
          if incoming.authorId.isEmpty || incoming.authorId == "0" { incoming.authorId = previous.authorId }
          if incoming.forumName.isEmpty { incoming.forumName = previous.forumName }
          if incoming.forumAvatar.isEmpty { incoming.forumAvatar = previous.forumAvatar }
        }
        thread = incoming
      }
      // 楼主楼恒按 floor == 1 定位；倒序/只看楼主时服务端可能整页都不回吐楼主楼，
      // 那就保留上一份钉住的主贴（换掉 = 主贴卡整块消失，用户实证"切排序主贴没了"）。
      if !keepMain,
        let op = page.posts.first(where: { $0.floor == 1 }) ?? page.posts.first(where: { $0.id == page.thread?.firstPostId && !$0.id.isEmpty && $0.id != threadId })
      {
        mainPost = op
      }
      var seen = Set<String>()
      if let mainId = mainPost?.id, !mainId.isEmpty { seen.insert(mainId) }
      posts = page.posts.filter { post in
        post.id.isEmpty || seen.insert(post.id).inserted
      }
    } else {
      // 翻页响应可能早于点赞请求，保留当前互动状态。
      if thread == nil { thread = page.thread }
      // 服务端每页都会回吐楼主楼层：按 id 去重（主贴单独钉着，不进回复数组）。
      // 页内/跨页都去重，避免服务端重复下发同楼造成重复行。
      var seen = Set(posts.map(\.id))
      if let mainId = mainPost?.id, !mainId.isEmpty { seen.insert(mainId) }
      let incoming = page.posts.filter { post in
        post.id.isEmpty || seen.insert(post.id).inserted
      }
      posts.append(contentsOf: incoming)
      if posts.count > Self.maxPosts {
        trimAnchor = list.captureContentScrollAnchor()
        posts = Array(posts.suffix(Self.maxPosts))
        // 裁尾丢头会整体前移既有行下标，而快照标识是位置身份 (pageKey#index)：必须视同
        // 整页替换（换页键重测），否则屏上 cell 还显旧楼、行内事件已指向别的楼。
        trimmed = true
      }
    }
    currentPage = page.current
    totalPages = page.total
    hasMore = page.hasMore
    if posts.isEmpty, page.hasMore {
      hasMore = true
    }
    // 翻页返回空页（服务端 has_more 仍为真）直接收口，避免触底反复请求同一页。
    if !replacing, page.posts.isEmpty {
      hasMore = false
    }
    // 主贴是钉住的：没有回复时不能走整页空态（那会把主贴卡一起藏起来——用户
    // 实证"点只看楼主后整页变暂无回复、连主贴都没了"），只在页脚说明。
    if posts.isEmpty, mainPost == nil {
      showState(.empty)
    } else {
      showList()
      // 翻页成功先保持 .loading，等后台行测量真正落地后再切终态，避免 spinner 提前消失。
      if replacing {
        list.footerState = posts.isEmpty ? .empty : (hasMore ? .more : .none)
      }
      // 切排序/只看楼主是换了一批回复行：落地后滚回回复顶部，别停在旧深滚动位。
      if replacing, keepMain {
        pendingScrollRepliesToTop = true
      }
      // ⚠️ 只有"整页替换"才换页键。loadMore 是**追加**：换键 = 快照里所有
      // item 标识 (pageKey#index) 全变 → TiebaKindListView 走 applySnapshotUsingReloadData，
      // 可见楼层 cell 全部回收重建（每行 UITextView 全文重排 10-30ms、图片请求重发、
      // 可见 GIF 从第 0 帧重播、滚动位置可能弹动）。
      // 同页键 + 行数变化走的是另一条路（TiebaKindListView.setPage 的 isSamePage 分支）：
      // diff 追加 + 可见行重配 → 页码等行内内容照样刷新，但 cell 不重建。
      publishPage(fresh: pageKey.isEmpty || (replacing && !keepMain) || trimmed, anchor: trimAnchor)
    }
    floatingBar.configure(
      hasAgree: thread?.hasAgree ?? false,
      zanNum: thread?.zanNum ?? 0,
      isCollected: isCollected,
      collectionPending: collectionPending,
      palette: list.palette.base
    )
    recordVisitIfNeeded()
    if let host = parent as? TiebaRouteHostViewController { host.syncNativeScreenChrome() }
    #if DEBUG
    if ProcessInfo.processInfo.environment["TIEBA_UI_OPEN_SUBPOSTS"] == "1",
      didAutoOpenSubposts == false,
      let post = posts.first
    {
      didAutoOpenSubposts = true
      DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
        self?.openSubPosts(post)
      }
    }
    #endif
  }

  private struct PreparedThreadPage: Sendable {
    let models: [TiebaPostRowModel]
    let posts: [TiebaThreadPost]
    let identities: [TiebaRowDiff.Entry.Identity]
    let fingerprints: [String: String]
    let identityCache: [String: TiebaPostIdentityCacheEntry]
    let postIds: [String]
    let indexById: [String: Int]
  }

  /// 整页发布：后台一次把主贴 + 回复全部测量完成再落地，骨架保持到首屏完整内容就绪。
  /// 不做「主贴 + 前 4 楼先落地、其余楼层再追加」的两段发布——两段会让用户先看到
  /// 半页回复再闪一下补齐，骨架直出完整内容更稳。
  func publishPage(fresh: Bool, anchor: TiebaListContentAnchor? = nil) {
    // 行来源 = 钉住的主贴（第 0 行）+ 回复；主贴卡与回复工具栏只挂在第 0 行上。
    // 不在主线程先拼整页 source，完整 source 留到后台 prepare 里拼。
    let mainSource = mainPost
    let postsSource = posts
    let totalCount = (mainSource == nil ? 0 : 1) + postsSource.count
    // 纯追加判据：新行以旧行**逐行为前缀**（只比 id）。直接比已缓存的上一轮 id 列表，
    // 不再每次发布先 map 出整页 id 数组；完整的模型字典/指纹计算在后台 prepare 里做。
    let appendOnly: Bool = {
      let previousIds = lastPublishedPostIds
      guard !previousIds.isEmpty, totalCount >= previousIds.count else { return false }
      var index = 0
      if let mainSource {
        if index < previousIds.count {
          guard mainSource.id == previousIds[index] else { return false }
          index += 1
        }
      }
      for post in postsSource where index < previousIds.count {
        guard post.id == previousIds[index] else { return false }
        index += 1
      }
      return index == previousIds.count
    }()
    let threadAuthorId = resolvedThreadAuthorId
    let forumName = thread?.forumName ?? ""
    let threadTitle = thread?.title ?? ""
    let mainId = mainPost?.id
    // 进帖转场的配对 id 在跨域之前算好（detached 块里不读 self）。
    let heroThreadId = threadId
    let toolbar = toolbarModel()
    let preferences = TiebaPostPreferences.load(displayScale: view.traitCollection.displayScale)
    let viewportHeight = view.safeAreaLayoutGuide.layoutFrame.height.rounded(.down)
    let blockFilter = TiebaPostBlockFilter.load()
    let palette = list.palette.base
    let accountUid = TiebaBackgroundSnapshot.shared.uid
    let hideBlocked = TiebaPreferenceSnapshot.bool("hideBlockedContent", default: false)
    // 行复用输入：上一轮模型/指纹 + 宽度/工具栏（变化即全量重造）。
    // 上一轮模型按 id 建字典（O(N) 哈希）放到后台 prepare 里，避免主线程整页建表。
    let previousModels = lastPublishedModels
    let previousFingerprints = lastPublishedFingerprints
    let previousIdentityCache = lastPublishedIdentityCache
    let identityContext = TiebaPostRowFingerprint.identityContext
    let previousWidth = lastPublishedWidth
    let previousToolbar = lastPublishedToolbar
    // 页码**不进**指纹：翻页只改工具栏那行文案，主贴行的行高/plan/正文都不变。
    // 进了指纹就是每翻一页把主贴卡重建 + 重测一次（正文一次完整 CoreText 排版）。
    // 三档排序文案等宽，选中态随 refreshToolbar 原位更新。
    let toolbarFingerprint = "\(toolbar.replyNum)|\(totalPages)"
    let revision = postRevision
    let restoreAnchor = anchorRestorer(anchor)
    let epoch = sessionEpoch
    let prepare: @Sendable (String, CGFloat) -> PreparedThreadPage? = { key, width in
      guard !Task.isCancelled else { return nil }
      let source: [TiebaThreadPost]
      if let mainSource {
        source = [mainSource] + postsSource
      } else {
        source = postsSource
      }
      let previousById = Dictionary(
        previousModels.map { ($0.post.id, $0) },
        uniquingKeysWith: { first, _ in first }
      )
      var models: [TiebaPostRowModel] = []
      var kept: [TiebaThreadPost] = []
      var identities: [TiebaRowDiff.Entry.Identity] = []
      var fingerprints: [String: String] = [:]
      var identityCache: [String: TiebaPostIdentityCacheEntry] = [:]
      var postIds: [String] = []
      var indexById: [String: Int] = [:]
      for post in source {
        if Task.isCancelled { return nil }
        // 主贴缺失（深链落中间页/切排序）时第 0 行不能顶替成主贴：它会被渲染成主贴卡
        //（放大头像、注入标题、挂主帖工具栏）并躲过下面的 hideBlocked 过滤 —— 与 apply() 同口径。
        let isMain = mainId.map { $0 == post.id } ?? false
        if hideBlocked, !isMain {
          if blockFilter.users.isEmpty == false,
            blockFilter.isUserBlocked(uid: post.authorId, name: post.authorName)
          { continue }
          // U+FE0F 变体选择符可插进关键词中间绕过匹配，与行内文本过滤同口径先剥掉。
          if blockFilter.isEmpty == false,
            blockFilter.isContentBlocked(post.plainText.strippedEmoji)
          { continue }
        }
        // 内容指纹只算一次：既是模型复用判据，也是 diffable/帧高缓存的内容身份来源。
        // 上一轮已发布且内容未变（分页追加的既有前缀 / 偏好、主题、宽度重推）直接复用
        // 缓存摘要；只有新增或已失效（patchPost/整页替换）的行才需要重算。
        // 空 id 的楼（异常/占位数据可重复出现）不进 id 键缓存，避免互串摘要或模型。
        let cacheable = !post.id.isEmpty
        let previousFingerprint = cacheable ? previousFingerprints[post.id] : nil
        let fingerprint = previousFingerprint ?? TiebaPostRowFingerprint.make(post)
        if cacheable { fingerprints[post.id] = fingerprint }
        // 主帖标题和讨论栏不在楼层数据里，但两者都能改变行高。
        let rowFingerprint = isMain ? "\(fingerprint)|\(threadTitle)|\(toolbarFingerprint)|\(viewportHeight)" : fingerprint
        let identity: TiebaRowDiff.Entry.Identity
        if cacheable,
          let cached = previousIdentityCache[post.id],
          cached.fingerprint == rowFingerprint, cached.context == identityContext
        {
          identity = cached.identity
        } else {
          identity = TiebaPostRowIdentity.make(post, fingerprint: rowFingerprint)
        }
        identities.append(identity)
        if cacheable {
          identityCache[post.id] = TiebaPostIdentityCacheEntry(
            fingerprint: rowFingerprint, context: identityContext, identity: identity
          )
        }
        let canDelete = !accountUid.isEmpty && post.authorId == accountUid
        // 未变行复用：同一 id、行指纹相同、宽度与主贴工具栏/账号与作者上下文未变
        // → 上一份模型原样复用（emoji 升级缓存/plan/测量全部继承，零重测）。
        if cacheable, width == previousWidth,
           let prev = previousById[post.id],
           previousFingerprint == fingerprint,
           prev.isMain == isMain,
           prev.viewportHeight == viewportHeight,
           prev.canDelete == canDelete,
           prev.threadAuthorId == threadAuthorId,
           prev.forumName == forumName,
           prev.sourceTitle == (isMain ? threadTitle : ""),
           prev.compactReply == false,
           (!isMain || toolbarFingerprint == previousToolbar)
        {
          models.append(prev)
          kept.append(post)
          postIds.append(post.id)
          indexById[post.id] = models.count - 1
          continue
        }
        models.append(TiebaPostRowModel(
          pageKey: key,
          index: models.count,
          post: post,
          isMain: isMain,
          canDelete: canDelete,
          threadAuthorId: threadAuthorId,
          toolbar: isMain ? toolbar : nil,
          preferences: preferences,
          blockFilter: blockFilter,
          palette: palette,
          forumName: forumName,
          containerWidth: width,
          viewportHeight: viewportHeight,
          title: isMain ? threadTitle : "",
          // 进帖转场的目标端：只有主贴卡参与配对（回复卡不配对，避免与
          // 列表里的行抢同一个 id）。
          heroThreadId: isMain ? heroThreadId : nil
        ))
        kept.append(post)
        postIds.append(post.id)
        indexById[post.id] = models.count - 1
      }
      if Task.isCancelled { return nil }
      return PreparedThreadPage(
        models: models,
        posts: kept,
        identities: identities,
        fingerprints: fingerprints,
        identityCache: identityCache,
        postIds: postIds,
        indexById: indexById
      )
    }
    let land: @MainActor (String, PreparedThreadPage) -> Void = { [weak self] key, box in
      guard let self, self.sessionEpoch == epoch else { return }
      guard revision == self.postRevision else {
        self.publish(fresh: false, anchor: self.list.captureContentScrollAnchor())
        return
      }
      guard identityContext == TiebaPostRowFingerprint.identityContext else {
        self.discardReuseMemoForAppearance()
        self.publish(fresh: false, anchor: self.list.captureContentScrollAnchor())
        return
      }
      self.rowPosts = box.posts
      self.rowIdentities = box.identities
      self.rowIndexById = box.indexById
      self.lastPublishedPostIds = box.postIds
      self.lastPublishedModels = box.models
      self.lastPublishedFingerprints = box.fingerprints
      self.lastPublishedIdentityCache = box.identityCache
      self.lastPublishedWidth = self.driver.publishedWidth
      self.lastPublishedToolbar = toolbarFingerprint
      // 复用主贴行时把新页码就地写回模型：主贴行沿用同一实例，行视图的 apply 会按身份
      // 提前返回，页码只能走「就地更新 + 只刷工具栏」；写回放在 MainActor 上，
      // 避免后台测量线程去动行视图已经持有的模型。
      if let main = box.models.first(where: { $0.isMain }) { main.updateToolbar(toolbar) }
      TiebaPostRowMetrics.shared.prepare(pageKey: key, models: box.models)
      TiebaKindRowPages.shared.publish(
        pageKey: key, kinds: Array(repeating: .post, count: box.models.count))
      let height = box.models.first?.plan.leadingMediaHeight ?? 0
      if height != self.leadingMediaHeight {
        self.leadingMediaHeight = height
        self.applyInsets()
      }
      self.list.setPage(pageKey: key, identities: box.identities)
      restoreAnchor()
      if self.loadMoreAwaitingLand {
        self.loadMoreAwaitingLand = false
        self.isLoadingMore = false
        self.list.footerState = self.posts.isEmpty ? .empty : (self.hasMore ? .more : .none)
      } else if self.list.footerState == .loading {
        self.list.footerState = self.posts.isEmpty ? .empty : (self.hasMore ? .more : .none)
      }
      // 主贴行（下标 0）的模型实例没换，重配时 apply 直接返回 —— 页码必须显式只刷工具栏，
      // 否则翻页后工具栏还停在上一个页码。
      self.list.refreshToolbar(index: 0)
      if let target = self.pendingReplyID, !target.isEmpty {
        self.pendingReplyID = nil
        self.pendingScrollRepliesToTop = false
        self.list.collectionView.layoutIfNeeded()
        if let index = box.indexById[target] {
          self.restoreReadingPosition(index: index, offset: 0)
        } else {
          TiebaStatusPill.shared.show(message: "该回复已删除或在当前筛选下不可见", style: .info)
        }
      } else if self.pendingScrollRepliesToTop {
        self.pendingScrollRepliesToTop = false
        if let main = box.models.first, let discussion = main.plan.toolbarFrame {
          self.list.collectionView.layoutIfNeeded()
          self.restoreReadingPosition(index: 0, offset: -discussion.minY)
        } else {
          self.scrollListToTop(animated: false)
        }
        self.floatingBar.resetAtTop()
      }
      self.updateForumReadingContext(scrollView: self.list.collectionView)
      self.refreshMediaVisibility()
    }
    driver.publishPostRows(fresh: fresh, appendOnly: appendOnly, prepare: prepare, land: land)
  }

  /// 用容器宽预置 driver 的宽度闸门（首帧布局趟之前就位：数据先到时不必等布局再
  /// 补发一次发布）。
  ///
  /// 与基类 viewDidLayoutSubviews 用**同一算式**（行宽 = 容器宽 − 2×列内缩）：此时
  /// list 还没布局、bounds 为 0，用 view.bounds 顶替；`columnInset` 按同一容器宽
  /// 算，保证与布局趟读回的值一致。拿不到宽度（0）就跳过，退回基类的常规路径。
  func primeDriverWidthIfNeeded() {
    guard driver.publishedWidth == 0 else { return }
    let containerWidth = view.bounds.width
    guard containerWidth > 0 else { return }
    let inset = TiebaLayout.columnInset(for: containerWidth)
    driver.updateWidth(containerWidth - inset * 2)
  }

  private func toolbarModel() -> TiebaPostToolbarModel {
    TiebaPostToolbarModel(
      replyNum: thread?.replyNum ?? 0,
      pageLabel: totalPages > 1 ? "\(max(currentPage, 1))/\(totalPages)页" : nil,
      seeLz: seeLz,
      sort: sort
    )
  }
}

/// 行模型输入指纹：覆盖行视图消费的账号态/正文/媒体/子楼/投票/赞踩态。
/// 命中则整份模型可复用（正文富文本与 CoreText plan 均已烘进 `TiebaPostRowModel`），
/// 不必重新装配与测量。
///
/// 性能：旧实现把正文/子楼/媒体逐项 `map().joined()` 成大字符串再拼接（长帖 400 楼 +
/// 多图/楼中楼每次发布产生 MB 级临时分配）。现改为流式 64 位混合器逐字段喂入
/// （`TiebaRowDiff.Mixer`：跨进程稳定、无 `Hasher` 随机种子），只产出一个 16 字符
/// 十六进制摘要；配合控制器侧按 id 缓存，仅新增/改写/删除的行需要重算。
enum TiebaPostRowFingerprint {
  /// 版本化域种子：覆盖字段或混合顺序变化时递增，避免新旧摘要混用。
  private static let seed: UInt64 = 0x5448_5244_4650_0002 // "THRDFP" + v2

  nonisolated static func make(_ post: TiebaThreadPost) -> String {
    var mixer = TiebaRowDiff.Mixer(seed: seed)
    mixer.mix(post.id)
    mixer.mix(Int64(post.floor))
    mixer.mix(post.authorId)
    mixer.mix(post.authorName)
    mixer.mix(post.authorNameShow)
    mixer.mix(post.authorPortrait)
    mixer.mix(Int64(post.authorLevel))
    mixer.mix(post.authorLevelName)
    mixer.mix(post.ipLocation)
    mixer.mix(post.createTimeMs)
    mixer.mix(Int64(post.agreeNum))
    mixer.mix(Int64(post.isAgree ? 1 : 0))
    mixer.mix(Int64(post.disagreeNum))
    mixer.mix(Int64(post.isDisagree ? 1 : 0))
    mixer.mix(Int64(post.subPostNum))

    if let poll = post.poll {
      mixer.mix(Int64(1))
      mixer.mix(poll.title)
      mixer.mix(Int64(poll.type))
      mixer.mix(Int64(poll.isMulti ? 1 : 0))
      mixer.mix(Int64(poll.totalNum))
      mixer.mix(Int64(poll.totalPoll))
      mixer.mix(Int64(poll.isPolled ? 1 : 0))
      mixer.mix(Int64(poll.polledIndexes.count))
      for index in poll.polledIndexes { mixer.mix(Int64(index)) }
      mixer.mix(poll.tips)
      mixer.mix(Int64(poll.endTime))
      mixer.mix(UInt64(poll.lastTime))
      mixer.mix(Int64(poll.status))
      mixer.mix(Int64(poll.options.count))
      for option in poll.options {
        mixer.mix(Int64(option.id))
        mixer.mix(Int64(option.num))
        mixer.mix(option.text)
        mixer.mix(option.image)
        mixer.mix(Int64(option.index))
      }
    } else {
      mixer.mix(Int64(0))
    }

    mixer.mix(Int64(post.subPosts.count))
    for sub in post.subPosts {
      mixer.mix(sub.id)
      mixer.mix(sub.authorId)
      mixer.mix(sub.authorName)
      mixer.mix(sub.authorNameShow)
      mixer.mix(sub.authorPortrait)
      mixer.mix(Int64(sub.authorLevel))
      mixer.mix(sub.createTimeMs)
      mixContent(sub.content, into: &mixer)
    }
    mixContent(post.content, into: &mixer)
    return String(mixer.value, radix: 16)
  }

  nonisolated private static func mixContent(
    _ content: [TiebaThreadContentSegment],
    into mixer: inout TiebaRowDiff.Mixer
  ) {
    mixer.mix(Int64(content.count))
    for segment in content {
      switch segment {
      case .text(let text):
        mixer.mix(Int64(1))
        mixer.mix(text)
      case .emoji(let emoji):
        mixer.mix(Int64(2))
        mixer.mix(emoji)
      case .emoticon(let name, let src):
        mixer.mix(Int64(3))
        mixer.mix(name)
        mixer.mix(src)
      case .image(let image):
        mixer.mix(Int64(4))
        mixer.mix(image.src)
        mixer.mix(image.bigSrc)
        mixer.mix(image.originSrc)
        mixer.mix(image.width)
        mixer.mix(image.height)
        mixer.mix(Int64(image.isLongPic ? 1 : 0))
        mixer.mix(Int64(image.showOriginalBtn ? 1 : 0))
      case .video(let video):
        mixer.mix(Int64(5))
        mixer.mix(video.src)
        mixer.mix(video.poster)
        mixer.mix(video.width)
        mixer.mix(video.height)
      case .audio(let src, let duration):
        mixer.mix(Int64(6))
        mixer.mix(src)
        mixer.mix(duration)
      case .link(let text, let url):
        mixer.mix(Int64(7))
        mixer.mix(text)
        mixer.mix(url)
      case .at(let uid, let text):
        mixer.mix(Int64(8))
        mixer.mix(uid)
        mixer.mix(text)
      }
    }
  }
}

/// 行身份缓存项：内容摘要 + 全局口径（正文字号/外观档世代）+ 已算好的 Identity。
/// 内容与世代都没变时直接复用，避免每次发布为整页每行重新构造字典并跑 `TiebaRowDiff`。
struct TiebaPostIdentityCacheEntry: Sendable {
  let fingerprint: String
  let context: String
  let identity: TiebaRowDiff.Entry.Identity
}

extension TiebaPostRowFingerprint {
  /// 影响 `TiebaPostRowIdentity.make` 的全局口径（与 TiebaRowDiff.fingerprint 混入的世代一致）。
  nonisolated static var identityContext: String {
    "\(TiebaTypography.textGeneration)|\(TiebaListAppearance.generation)|\(TiebaRowDiff.version)"
  }
}
