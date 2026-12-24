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
    reloadTask = Task { @MainActor [weak self] in
      defer {
        if let self, generation == self.loadGeneration { self.isLoading = false }
        self?.isUserRefresh = false
        self?.list.endRefreshing()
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
    reloadTask = Task { @MainActor [weak self] in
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
        self.apply(result, replacing: true, generation: generation)
        if result.current == page {
          // 新页异步测量落地后再归位：在旧页上先滚会导致新页落位时偏移被截断在中途。
          self.pendingScrollRepliesToTop = true
          self.floatingBar.resetAtTop()
        } else {
          TiebaStatusPill.shared.show(message: "跳转失败", style: .error)
        }
      } catch {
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
    if replacing {
      thread = page.thread ?? thread
      // 楼主楼恒按 floor == 1 定位；倒序/只看楼主时服务端可能整页都不回吐楼主楼，
      // 那就保留上一份钉住的主贴（换掉 = 主贴卡整块消失，用户实证"切排序主贴没了"）。
      if !keepMain,
        let op = page.posts.first(where: { $0.floor == 1 }) ?? (postId == nil ? page.posts.first : nil)
      {
        mainPost = op
      }
      var seen = Set<String>()
      if let mainId = mainPost?.id, !mainId.isEmpty { seen.insert(mainId) }
      posts = page.posts.filter { post in
        post.id.isEmpty || seen.insert(post.id).inserted
      }
    } else {
      thread = page.thread ?? thread
      // 服务端每页都会回吐楼主楼层：按 id 去重（主贴单独钉着，不进回复数组）。
      // 页内/跨页都去重，避免服务端重复下发同楼造成重复行。
      var seen = Set(posts.map(\.id))
      if let mainId = mainPost?.id, !mainId.isEmpty { seen.insert(mainId) }
      let incoming = page.posts.filter { post in
        post.id.isEmpty || seen.insert(post.id).inserted
      }
      posts.append(contentsOf: incoming)
      if posts.count > Self.maxPosts {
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
      list.footerState = posts.isEmpty ? .empty : (hasMore ? .more : .none)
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
      publish(fresh: (replacing && !keepMain) || trimmed)
    }
    floatingBar.configure(
      hasAgree: thread?.hasAgree ?? false,
      zanNum: thread?.zanNum ?? 0,
      isCollected: isCollected,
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

  /// 后台测量结果盒：prepare 在 detached 上写、land 在主线程读；两者在**同一个 Task 内
  /// 顺序 await**（写在前、读在后），不存在并发访问 —— 这是 @unchecked Sendable 的论据。
  private final class PreparedThreadPage: @unchecked Sendable {
    var models: [TiebaPostRowModel] = []
    var posts: [TiebaThreadPost] = []
    var identities: [TiebaRowDiff.Entry.Identity] = []
    var fingerprints: [String: String] = [:]
    var postIds: [String] = []
    var indexById: [String: Int] = [:]
  }

  /// publish 的统一实现。
  ///
  /// - Parameter samePageAppend: true = 走 `TiebaRowPageDriver.appendPrepared` 同页增量
  ///   入口（首屏尾批）：页键不变、不做 fresh/appendOnly 判定；false = 常规
  ///   `publishPrepared`（fresh 换键 / appendOnly 判据都归它）。
  func publish(fresh: Bool, samePageAppend: Bool) {
    // 行来源 = 钉住的主贴（第 0 行）+ 回复；主贴卡与回复工具栏只挂在第 0 行上。
    // 不在这里先拼出整页 source（O(N) 数组分配），只在首屏两段发布时取头部前缀，
    // 完整 source 留到后台 prepare 里拼。
    let mainSource = mainPost
    let postsSource = posts
    let totalCount = (mainSource == nil ? 0 : 1) + postsSource.count
    // [B5] 首屏两段发布（见 scheduleFirstScreenTailAppend）：首次填充整页时第一段只发
    // 「主贴 + 前 4 楼」，骨架据此先撤；其余楼层后台测完后经同页增量入口补齐。
    if fresh { cancelFirstScreenStaging() }
    let staging = fresh && !hasLandedFirstPage && totalCount > firstScreenHeadCount
    if staging { firstScreenStagingActive = true }
    let headCount = firstScreenHeadCount
    let stagingPrefix: [TiebaThreadPost]? = staging
      ? Array(((mainSource.map { [$0] } ?? []) + postsSource).prefix(headCount))
      : nil
    let generation = loadGeneration
    // 纯追加判据：新行以旧行**逐行为前缀**（只比 id）。直接比已缓存的上一轮 id 列表，
    // 不再每次发布先 map 出整页 id 数组；完整的模型字典/指纹计算在后台 prepare 里做。
    let appendOnly: Bool = {
      guard !staging else { return false }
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
    let threadAuthorId = thread?.authorId ?? ""
    let forumName = thread?.forumName ?? ""
    let threadTitle = thread?.title ?? ""
    let mainId = mainPost?.id
    // 进帖转场的配对 id 在跨域之前算好（detached 块里不读 self）。
    let heroThreadId = threadId
    let toolbar = toolbarModel()
    let preferences = TiebaPostPreferences.load()
    let blockFilter = TiebaPostBlockFilter.load()
    let palette = list.palette.base
    let accountUid = TiebaBackgroundSnapshot.shared.uid
    let hideBlocked = TiebaPreferenceSnapshot.bool("hideBlockedContent", default: false)
    // 行复用输入：上一轮模型/指纹 + 宽度/工具栏（变化即全量重造）。
    // 上一轮模型按 id 建字典（O(N) 哈希）放到后台 prepare 里，避免主线程整页建表。
    let previousModels = lastPublishedModels
    let previousFingerprints = lastPublishedFingerprints
    let previousWidth = lastPublishedWidth
    let previousToolbar = lastPublishedToolbar
    // 页码**不进**指纹：翻页只改工具栏那行文案，主贴行的行高/plan/正文都不变。
    // 进了指纹就是每翻一页把主贴卡重建 + 重测一次（正文一次完整 CoreText 排版）。
    let toolbarFingerprint = "\(toolbar.replyNum)|\(toolbar.seeLz)|\(toolbar.sort.rawValue)"
    let box = PreparedThreadPage()
    let prepare: @Sendable (String, CGFloat) -> Void = { key, width in
      guard !Task.isCancelled else { return }
      let source: [TiebaThreadPost]
      if let stagingPrefix {
        source = stagingPrefix
      } else if let mainSource {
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
      var postIds: [String] = []
      var indexById: [String: Int] = [:]
      for post in source {
        if Task.isCancelled { return }
        // 主贴缺失（深链落中间页/切排序）时第 0 行不能顶替成主贴：它会被渲染成主贴卡
        //（放大头像、注入标题、挂主帖工具栏）并躲过下面的 hideBlocked 过滤 —— 与 apply() 同口径。
        let isMain = mainId.map { $0 == post.id } ?? false
        if hideBlocked, !isMain {
          if blockFilter.isUserBlocked(uid: post.authorId, name: post.authorName) { continue }
          // U+FE0F 变体选择符可插进关键词中间绕过匹配，与行内文本过滤同口径先剥掉。
          if blockFilter.isContentBlocked(post.plainText.strippedEmoji) { continue }
        }
        // 内容指纹只算一次：既是模型复用判据，也是 diffable/帧高缓存的内容身份来源。
        let fingerprint = TiebaPostRowFingerprint.make(post)
        fingerprints[post.id] = fingerprint
        identities.append(TiebaPostRowIdentity.make(post, fingerprint: fingerprint))
        let canDelete = !accountUid.isEmpty && post.authorId == accountUid
        // 未变行复用：同一 id、行指纹相同、宽度与主贴工具栏/账号与作者上下文未变
        // → 上一份模型原样复用（emoji 升级缓存/plan/测量全部继承，零重测）。
        if width == previousWidth,
           let prev = previousById[post.id],
           previousFingerprints[post.id] == fingerprint,
           prev.isMain == isMain,
           prev.canDelete == canDelete,
           prev.threadAuthorId == threadAuthorId,
           prev.forumName == forumName,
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
          title: threadTitle,
          // 进帖转场的目标端：只有主贴卡参与配对（回复卡不配对，避免与
          // 列表里的行抢同一个 id）。
          heroThreadId: isMain ? heroThreadId : nil
        ))
        kept.append(post)
        postIds.append(post.id)
        indexById[post.id] = models.count - 1
      }
      if Task.isCancelled { return }
      box.models = models
      box.posts = kept
      box.identities = identities
      box.fingerprints = fingerprints
      box.postIds = postIds
      box.indexById = indexById
    }
    let land: @MainActor (String) -> Void = { [weak self] key in
      guard let self else { return }
      self.hasLandedFirstPage = true
      self.rowPosts = box.posts
      self.rowIdentities = box.identities
      self.rowIndexById = box.indexById
      self.lastPublishedPostIds = box.postIds
      self.lastPublishedModels = box.models
      self.lastPublishedFingerprints = box.fingerprints
      self.lastPublishedWidth = self.driver.publishedWidth
      self.lastPublishedToolbar = toolbarFingerprint
      // 复用主贴行时把新页码就地写回模型：主贴行沿用同一实例，行视图的 apply 会按身份
      // 提前返回，页码只能走「就地更新 + 只刷工具栏」；写回放在 MainActor 上，
      // 避免后台测量线程去动行视图已经持有的模型。
      if let main = box.models.first(where: { $0.isMain }) { main.updateToolbar(toolbar) }
      TiebaPostRowMetrics.shared.prepare(pageKey: key, models: box.models)
      TiebaKindRowPages.shared.publish(
        pageKey: key, kinds: Array(repeating: .post, count: box.models.count))
      self.list.setPage(pageKey: key, identities: box.identities)
      // 主贴行（下标 0）的模型实例没换，重配时 apply 直接返回 —— 页码必须显式只刷工具栏，
      // 否则翻页后工具栏还停在上一个页码。
      self.list.refreshToolbar(index: 0)
      if self.pendingScrollRepliesToTop {
        self.pendingScrollRepliesToTop = false
        self.scrollListToTop(animated: false)
        self.floatingBar.resetAtTop()
      }
      self.refreshMediaVisibility()
      // [B5] 头批（主贴 + 前 4 楼）已上屏：让帧后把其余楼层经同页增量入口补齐。
      if staging {
        self.scheduleFirstScreenTailAppend(headKey: key, generation: generation)
      }
    }
    if samePageAppend {
      driver.appendPrepared(prepare: prepare, land: land)
    } else {
      driver.publishPrepared(fresh: fresh, appendOnly: appendOnly, prepare: prepare, land: land)
    }
  }

  /// 首屏第一段发布的行数：有主贴卡时 = 主贴 + 前 4 楼；深链没有主贴时 = 前 4 楼。
  private var firstScreenHeadCount: Int {
    (mainPost == nil ? 0 : 1) + Self.firstScreenReplyHeadCount
  }

  /// 当前行来源 = 钉住的主贴（第 0 行）+ 回复。首屏两段发布与尾批校验共用。
  private var threadPageSource: [TiebaThreadPost] {
    (mainPost.map { [$0] } ?? []) + posts
  }

  /// 取消渐进发布（下一趟 fresh 发布直接对齐全量）。
  func cancelFirstScreenStaging() {
    firstScreenTailTask?.cancel()
    firstScreenTailTask = nil
    firstScreenStagingActive = false
  }

  /// 首屏尾批（两段发布的第二段）：头批已上屏、让过一帧后，把**其余楼层**交给
  /// `TiebaRowPageDriver.appendPrepared` 同页增量入口 —— 后台 prepare 按内容指纹/宽度
  /// 复用头批模型（不重测），只测新增行；落地时 diffable 只在尾部 insert，既有行不重建、
  /// 滚动位置不动。尾批的 prepare/land 就是"按当前数据源造整页"，因此它同时成为 driver
  /// 的 `lastPrepared`（旋转/分屏的同页重推仍会整页重建，不会只剩头批那几行）。
  ///
  /// 为什么不一次发全量：一次 publish 的 prepare 在后台把整页所有行测完才 land，首屏
  /// 16 楼 = 主贴正文 + 15 楼正文的 CoreText 串行排版，几十到上百毫秒；骨架要等它
  /// land 才撤。两段后首帧只要 5 行就能出，剩余楼层在用户看首屏的同时补齐。
  private func scheduleFirstScreenTailAppend(headKey: String, generation: Int) {
    guard firstScreenStagingActive, firstScreenTailTask == nil else { return }
    firstScreenTailTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: Self.firstScreenFrameDelay)
      guard let self else { return }
      defer {
        self.firstScreenTailTask = nil
        self.firstScreenStagingActive = false
      }
      // 期间数据被整页替换（切排序/只看楼主/返回重载）：本轮作废，由新代际自己发。
      guard !Task.isCancelled,
            generation == self.loadGeneration,
            self.pageKey == headKey,
            self.threadPageSource.count > self.firstScreenHeadCount
      else { return }
      self.publish(fresh: false, samePageAppend: true)
    }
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

/// 行模型输入指纹：覆盖行视图消费的正文/媒体/子楼/投票/赞踩态。命中则整份模型可复用
/// （正文富文本与 CoreText plan 均已烘进 `TiebaPostRowModel`），不必重新装配与测量。
enum TiebaPostRowFingerprint {
  nonisolated static func make(_ post: TiebaThreadPost) -> String {
    let content = post.content.map(segment).joined(separator: "\u{1E}")
    let subPosts = post.subPosts.map { sub in
      "\(sub.id)|\(sub.authorId)|\(sub.authorName)|\(sub.authorNameShow)|\(sub.authorPortrait)|\(sub.authorLevel)|\(sub.createTimeMs)|\(sub.content.map(segment).joined(separator: "\u{1F}"))"
    }.joined(separator: "\u{1D}")
    let poll: String
    if let p = post.poll {
      let options = p.options.map { "\($0.index):\($0.num):\($0.text):\($0.image)" }
        .joined(separator: ",")
      poll = "\(p.title)|\(p.isMulti)|\(p.isPolled)|\(p.totalNum)|\(p.totalPoll)|\(p.endTime)|\(p.polledIndexes.map(String.init).joined(separator: ","))|\(options)"
    } else {
      poll = "-"
    }
    return "\(post.id)|\(post.floor)|\(post.authorId)|\(post.authorName)|\(post.authorNameShow)|\(post.authorPortrait)|\(post.authorLevel)|\(post.authorLevelName)|\(post.ipLocation)|\(post.createTimeMs)|\(post.agreeNum)|\(post.isAgree)|\(post.disagreeNum)|\(post.isDisagree)|\(post.subPostNum)|\(poll)|\(subPosts)|\(post.plainText)|\(content)"
  }

  private nonisolated static func segment(_ segment: TiebaThreadContentSegment) -> String {
    switch segment {
    case .text(let text): return "t\(text)"
    case .emoji(let emoji): return "e\(emoji)"
    case .emoticon(let name, let src): return "m\(name)|\(src)"
    case .image(let image):
      return "i\(image.src)|\(image.bigSrc)|\(image.originSrc)|\(image.width)|\(image.height)|\(image.isLongPic ? 1 : 0)|\(image.showOriginalBtn ? 1 : 0)"
    case .video(let video):
      return "v\(video.src)|\(video.poster)|\(video.width)|\(video.height)"
    case .audio(let src, let duration): return "a\(src)|\(duration)"
    case .link(let text, let url): return "l\(text)|\(url)"
    case .at(let uid, let text): return "u\(uid)|\(text)"
    }
  }
}
