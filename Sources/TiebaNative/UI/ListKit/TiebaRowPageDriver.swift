// TiebaLite — 行页发布驱动（TiebaRowPageDriver）
//
// 通用列表页共用的「造行 → 后台整页测量 → 回主线程换页」流程：publish 在主线程
// 取强类型行，Task.detached 跑 TiebaKindRowPages.prepareTypedFeedBlocking /
// prepareTypedRowsBlocking，回主后只在 pageKey 仍是本次发布的页时才 setPage——
// 旧页测量后到不得覆盖新页（唯一竞态修复点）。
//
// 行的身份 = **内容指纹**（TiebaRowDiff）：判"纯追加"从"逐行 NSDictionary 递归深比较"
// 换成整数比较（旧行身份由各强类型通道自己缓存，不重算）；变了的时候把**内容身份**
// （TiebaRowDiff.Entry.identity）交给列表（setPage(pageKey:identities:)）：
// （原 vendored 上游 tiebaMergeListsStableWithUpdates 已随 Core/TiebaMergeLists.swift 在
//  2026-12 死代码清理中删除——增量改由 diffable 自己算，不再需要该合并函数。）
// 列表的 TiebaKindItem 以内容身份为标识，diffable 据此自己算增量，
// 因此同页重推不再需要"可见行全量重配"。

import Foundation

@MainActor
public final class TiebaRowPageDriver {
  private let list: TiebaKindListContentView
  private let keyPrefix: String
  private var pageSeq = 0
  private var lastWidth: CGFloat = 0
  private var readingHeight: Double = 0
  /// 上次的强类型造行闭包：宽度变化（旋转/分屏）时用它以同页键重推。
  /// 调用方必须传 `[weak self]` 闭包，否则 page → driver → 闭包 → page 成环。
  private var lastMakeTypedInputs: (() -> [TiebaTypedFeedRowInput])?
  private var lastMakeTypedKindRows: (() -> [TiebaTypedKindRow])?
  private var previousFeed: [TiebaTypedFeedRowInput] = []
  private var feedVersion: (UInt64, UInt64) = (0, 0)
  private var lastTypedIdentities: [TiebaRowDiff.Entry.Identity] = []
  /// 上次发布带的"落地钩子"（搜索页的 reveal 用它）。与发布路径同生命周期：
  /// 宽度未就位而被推迟的那次发布，补发落地时也要补跑它 —— 否则首屏会停在隐藏状态。
  private var lastOnLanded: (@MainActor () -> Void)?
  /// 上一次「宿主自建模型」发布的两个闭包：宽度变化 / 缺页自愈时用它以同页键重推。
  /// 两条发布路径互斥 —— 同一屏只走一条发布路径，谁发布谁就把另一条清空。
  private var lastPrepared: (@MainActor (TiebaRowPageDriver) -> Void)?

  /// 发布序号（单调递增）。**回主守卫必须同时比它**：纯追加（loadMore）与 fresh:false
  /// （乐观点赞）都不换页键，只比 pageKey 时两次在途测量的完成闭包会互相覆盖 ——
  /// 晚到的旧快照把新状态拨回去（N9：刚加载出的行消失 / 红心被翻回去）。
  private var publishSeq = 0
  /// 已落地的最大序号：只有更新的发布才允许覆盖状态。
  private var landedSeq = 0
  /// 最近一次发布对应的异步任务：新发布/宽度重推/页面销毁时取消，避免旧测量继续空跑。
  private var publishTask: Task<Void, Never>?

  #if DEBUG
  /// 复用统计是否已打印（每实例一次；见 TiebaRowLayoutReuseStats）。
  private var didLogReuseStats = false
  #endif

  // [收敛] 原 `lastRowDiff: TiebaRowDiff.Change?` 已删除（2026-10-05）：每次 publish 在主线程白算整页差量却无消费方；
  // 增量更新现由「行内容身份 + diffable」承担（TiebaKindItem.identity）。`TiebaRowDiff.make` / `tailAppend` 作库 API 保留（有 selfCheck 覆盖，插入/删除动画需要 previousIndex 时可直接调用）。

  /// 当前页键（fresh 发布时 = "\(keyPrefix)-\(pageSeq)"；未发布 = ""）。
  public private(set) var pageKey = ""

  /// 上次发布用的量化宽度。宿主拿它记"上一份模型是按多宽测的"（宽度变化即全量重造）。
  public var publishedWidth: CGFloat { lastWidth }

  /// 进程内实例域：页键命名空间原先只由宿主的 keyPrefix 决定，而多个宿主用的是
  /// **常量前缀**（forum-search / history / …）—— 两个存活实例（吧 A 搜索 → 点帖 →
  /// 帖内跳吧 B → 吧 B 搜索）pageSeq 追平即同键：后发布者覆写共享页记录与度量页索引，
  /// 两屏还会互相 pin/unpin（一屏 pop 摘掉另一屏在显页的 pin → 整页 LRU 挤掉在显页 =
  /// "点进帖子退回来只剩那张卡、上下全白"的静默留白重演）。
  /// 在 driver 里追加实例域：**一处修复覆盖全部调用方**，宿主给的 keyPrefix 语义不变。
  /// 用自增序号而不是对象地址：地址会被复用，进程级页记录里可能留着上一实例的同键条目。
  private static let instanceDomain = TiebaMutex<Int>(0)

  public init(list: TiebaKindListContentView, keyPrefix: String) {
    self.list = list
    self.keyPrefix = keyPrefix + "-" + String(Self.instanceDomain.withLock { domain in
      domain += 1
      return domain
    })
    // 缺页自愈：列表发现**行内容确实没有测**（全局度量失效 / 换了宽度还没测完 /
    // 页面发布晚到）时回调这里重推（列表侧已按 0.5s 自适应节流）。
    // [精简] 触发面已收窄：页记录不再靠共享存储（列表自持 currentPage），行内容是
    // 内容键 + 跨页复用，所以"被别的屏挤掉就静默留白"那条链不再成立；留下的都是
    // 内容真不在的情况 —— 那类只有重推能救，且重推现在是内容全命中的廉价操作。
    list.onPageDataMissing = { [weak self] in
      self?.republishCurrentPage()
    }
  }

  isolated deinit {
    publishTask?.cancel()
  }

  /// 取消在途发布（宿主页面离屏/销毁时可显式调用；deinit 也会取消）。
  public func cancelPendingPublish() {
    publishTask?.cancel()
    publishTask = nil
  }

  /// 丢弃在途发布并清空已登记的重推闭包/页键：宿主切到空态/加载态时调用，
  /// 防止晚到的旧发布落地后把状态视图重新盖掉，也避免宽度变化/缺页自愈回放旧内容。
  public func discardPendingPublish() {
    publishTask?.cancel()
    publishTask = nil
    publishSeq += 1
    previousFeed = []
    lastMakeTypedInputs = nil
    lastMakeTypedKindRows = nil
    lastOnLanded = nil
    lastPrepared = nil
    lastTypedIdentities = []
    pageKey = ""
  }

  private func cancelPublishTask() {
    publishTask?.cancel()
    publishTask = nil
  }

  #if DEBUG
  /// 第一个拿到非空复用统计的成功落地打印一次（每实例一次；统计随即清零）。
  ///
  /// 首次落地时列表还没跑过一轮布局，统计是空的——所以这里不满足就先不打印、
  /// 留给下一次落地（通常是翻页后），保证打出来的表一定含"首屏整表重建"记录。
  /// 只读：不参与任何发布/落地决策。
  private func logReuseStatsIfNeeded() {
    guard !didLogReuseStats else { return }
    guard let summary = TiebaRowLayoutReuseStats.takeSummary() else { return }
    didLogReuseStats = true
    print("[TiebaRowLayoutReuse] \(summary)")
  }
  #endif

  /// 用同一页键重推当前页：数据仍在宿主手里（上次发布登记的造行闭包读的就是宿主数据源），
  /// 代价只有一次后台整页测量。
  ///
  /// [精简] 删掉本类里的第二道 TiebaAdaptiveThrottle（机制本身没删，见列表侧
  /// TiebaKindListContentView.pageMissingThrottle）：本方法的唯一调用方是列表的
  /// onPageDataMissing，而列表侧 notifyPageDataMissing 已经用**同一个类、同样的输入**
  /// （now / isOffScreen）做过 0.5s 起步的自适应节流 —— 同一条路上串两个同参数节流器，
  /// 只会把间隔变成两者之积，防不住任何它单独防不住的场景。
  /// 而且重推现在**很便宜**：行级度量缓存键 = 内容身份，重推是"内容全命中 + 重建页索引"，
  /// 不再是整页 TextKit 重测 —— 这正是这道重复保险可以撤掉的直接原因。
  public func republishCurrentPage() {
    // 正在发布的快照落地时也会修复缺行，避免缺行回调取消更新中的数据。
    guard publishTask == nil || landedSeq == publishSeq else { return }
    if let prepared = lastPrepared {
      prepared(self)
      return
    }
    if !pageKey.isEmpty, let makeTyped = lastMakeTypedInputs {
      publishTypedFeed(fresh: false, onLanded: lastOnLanded, makeInputs: makeTyped)
      return
    }
    if !pageKey.isEmpty, let makeTypedRows = lastMakeTypedKindRows {
      publishTypedRows(fresh: false, onLanded: lastOnLanded, makeRows: makeTypedRows)
      return
    }
  }

  /// 宿主 viewDidLayoutSubviews 调用。宽度量化后与上次不同才重推（同页键）：
  /// 首次拿到宽度时把 publish 早期暂存的请求补发。
  public func updateWidth(_ width: CGFloat, readingHeight height: CGFloat? = nil,
                          rebuildPrepared: (() -> Void)? = nil) {
    let quantized = TiebaLayout.quantize(width)
    let previousHeight = readingHeight
    if let height, height.isFinite, height > 0 { readingHeight = Double(height.rounded()) }
    guard quantized != lastWidth || previousHeight != readingHeight else { return }
    lastWidth = quantized
    guard !pageKey.isEmpty else { return }
    // 阅读页闭包捕获了视口高度和锚点，窗口变化时必须由宿主重新构建。
    if quantized > 0, let rebuildPrepared {
      rebuildPrepared()
      return
    }
    if let prepared = lastPrepared {
      prepared(self)
      return
    }
    if let makeTyped = lastMakeTypedInputs {
      publishTypedFeed(fresh: false, onLanded: lastOnLanded, makeInputs: makeTyped)
      return
    }
    if let makeTypedRows = lastMakeTypedKindRows {
      publishTypedRows(fresh: false, onLanded: lastOnLanded, makeRows: makeTypedRows)
      return
    }
  }

  /// 「宿主自建模型」的发布：帖子页 / 楼中楼的行模型带页级上下文（工具栏、偏好、色板、
  /// 主贴标题、Hero 配对），**字典还原不出等价模型**，所以造模型与整页测量留在宿主。
  /// 驱动仍然独占四件事：页键（含 fresh 换键）、宽度闸门、发布序号、回主双守卫。
  ///
  /// 与强类型 feed / simple 通道的分工：那条路由驱动自己调
  /// `TiebaKindRowPages.prepareTypedFeedBlocking` / `prepareTypedRowsBlocking` 测量；
  /// 这条路宿主自己测（`TiebaPostRowMetrics.prepare`），驱动只保证"哪一次的结果算数"。
  ///
  /// - Parameter appendOnly: 本次是否「旧行逐行未变、只是尾部追加」。fresh 且**非**追加才换
  ///   页键 —— 换键 = 整页 reload，而"滚到底加载下一页"正好发生在这个时刻。
  /// - Parameter prepare: 后台执行（驱动已放到 detached），参数是**本次页键与量化宽度**
  ///   （模型构造要用它们，所以由驱动传进来，宿主不要自己再算）。宿主在这里造模型 + 测量，
  ///   结果写进宿主持有的属性；**不要**在这里碰列表/UIKit。
  /// - Parameter land: 双守卫（页键 + 序号）通过后回主调用，参数是本次页键。宿主在这里
  ///   `setPage` / reveal / 滚动恢复 —— 不需要自己再比 pageKey。
  func publishPrepared<Page: Sendable>(
    fresh: Bool,
    appendOnly: Bool,
    prepare: @escaping @Sendable (_ pageKey: String, _ width: CGFloat) -> Page?,
    land: @escaping @MainActor (_ pageKey: String, _ page: Page) -> Void
  ) {
    TiebaLoadTrace.current?.mark("rowsReady")
    publishSeq += 1
    let seq = publishSeq
    cancelPublishTask()
    if fresh, !appendOnly {
      pageSeq += 1
      pageKey = "\(keyPrefix)-\(pageSeq)"
    }
    guard !pageKey.isEmpty else { return }
    // 两条发布路径互斥：谁发布谁就把另一条的重推闭包清掉，避免宽度变化时回放到旧路径。
    previousFeed = []
    lastMakeTypedInputs = nil
    lastMakeTypedKindRows = nil
    lastOnLanded = nil
    lastPrepared = { driver in
      driver.publishPrepared(fresh: false, appendOnly: true, prepare: prepare, land: land)
    }
    // 宽度未就位：直接返回，由 updateWidth 用 lastPrepared 以同页键补发（与强类型 feed 通道同款）。
    guard lastWidth > 0 else { return }
    runPrepared(seq: seq, key: pageKey, prepare: prepare, land: land)
  }

  private func runPrepared<Page: Sendable>(
    seq: Int,
    key: String,
    prepare: @escaping @Sendable (String, CGFloat) -> Page?,
    land: @escaping @MainActor (String, Page) -> Void
  ) {
    let offscreen = list.isOffScreen
    // 宽度在进 Task 前取好：Task 里 self 是 weak，读属性要解包。
    let width = lastWidth
    let task = Task { @MainActor [weak self] in
      // detached 不继承父任务取消：用 cancellation handler 把取消转发给后台测量。
      let work = Task.detached(priority: offscreen ? .utility : .userInitiated) {
        prepare(key, width)
      }
      let result = await withTaskCancellationHandler {
        await work.value
      } onCancel: {
        work.cancel()
      }
      // 与强类型发布通道同一套守卫：晚到的旧页测量不得覆盖新页。
      guard !Task.isCancelled, let self,
            seq == self.publishSeq,
            self.pageKey == key,
            seq > self.landedSeq
      else { return }
      TiebaLoadTrace.current?.mark("layout")
      self.landedSeq = seq
      #if DEBUG
      self.logReuseStatsIfNeeded()
      #endif
      if let result { land(key, result) }
    }
    publishTask = task
  }

  /// 纯强类型信息流发布通道：零 [String: Any]、零 @unchecked Sendable 包装、零字典递归哈希。
  public func publishTypedFeed(
    fresh: Bool,
    onLanded: (@MainActor () -> Void)? = nil,
    makeInputs: @escaping () -> [TiebaTypedFeedRowInput]
  ) {
    let started = ProcessInfo.processInfo.systemUptime
    TiebaLoadTrace.current?.mark("rowsReady")
    publishSeq += 1
    let seq = publishSeq
    cancelPublishTask()
    let source = makeInputs()
    let height = readingHeight
    lastMakeTypedInputs = makeInputs
    lastMakeTypedKindRows = nil
    lastOnLanded = onLanded
    lastPrepared = nil
    guard lastWidth > 0 else {
      previousFeed = []
      let identities = TiebaTypedFeedRowInput.identities(for: source.map { input in
        var row = input
        row.options.readingHeight = height
        return row
      })
      let appendOnly = !lastTypedIdentities.isEmpty
        && TiebaTypedFeedRowInput.isPrefix(left: lastTypedIdentities, right: identities)
      if fresh, !appendOnly {
        pageSeq += 1
        pageKey = "\(keyPrefix)-\(pageSeq)"
      }
      guard !pageKey.isEmpty else { return }
      lastTypedIdentities = identities
      return
    }
    let previous = lastTypedIdentities
    let version = (TiebaTypography.textGeneration, TiebaListAppearance.generation)
    let prior = version == feedVersion ? previousFeed : []
    let offscreen = list.isOffScreen
    let task = Task { @MainActor [weak self] in
      let identityWork = Task.detached(priority: offscreen ? .utility : .userInitiated) {
        var inputs = source
        var ids: [TiebaRowDiff.Entry.Identity] = []
        var seen: [UInt64: Int] = [:]
        ids.reserveCapacity(source.count)
        for index in source.indices {
          if Task.isCancelled { break }
          if inputs[index].options.readingHeight != height { inputs[index].options.readingHeight = height }
          // 仅复用同版本、输入逐字段相等的指纹。重复内容的序号始终按新顺序累计。
          let fp = prior.indices.contains(index) && previous.indices.contains(index) && prior[index] == inputs[index]
            ? previous[index].fingerprint : inputs[index].stableFingerprint
          let ordinal = seen[fp, default: 0]
          seen[fp] = ordinal + 1
          ids.append(.init(fingerprint: fp, ordinal: ordinal))
        }
        return (inputs, ids)
      }
      let (inputs, identities) = await withTaskCancellationHandler {
        await identityWork.value
      } onCancel: {
        identityWork.cancel()
      }
      guard !Task.isCancelled, let self, seq == self.publishSeq else { return }
      let appendOnly = !previous.isEmpty
        && TiebaTypedFeedRowInput.isPrefix(left: previous, right: identities)
      if fresh, !appendOnly {
        self.pageSeq += 1
        self.pageKey = "\(self.keyPrefix)-\(self.pageSeq)"
      }
      guard !self.pageKey.isEmpty else { return }
      let key = self.pageKey
      let width = self.lastWidth
      guard width > 0 else {
        self.lastTypedIdentities = identities
        return
      }
      let batch = TiebaPageBatch()
      let prepareWork = Task.detached(priority: offscreen ? .utility : .userInitiated) {
        TiebaPageBatch.$current.withValue(batch) {
          TiebaKindRowPages.shared.prepareTypedFeedBlocking(
            pageKey: key,
            inputs: inputs,
            containerWidth: width,
            identities: identities
          )
        }
      }
      await withTaskCancellationHandler {
        await prepareWork.value
      } onCancel: {
        prepareWork.cancel()
      }
      let current = !Task.isCancelled && seq == self.publishSeq
        && self.pageKey == key && seq > self.landedSeq
      batch.commit(ifCurrent: current)
      guard current else { return }
      TiebaLoadTrace.current?.mark("layout")
      self.landedSeq = seq
      #if DEBUG
      self.logReuseStatsIfNeeded()
      #endif
      self.previousFeed = inputs
      self.feedVersion = version
      self.lastTypedIdentities = identities
      self.list.setPage(pageKey: key, identities: identities)
      TiebaPerformanceMetrics.shared.record("list.feed.publish",
        duration: ProcessInfo.processInfo.systemUptime - started,
        dimensions: ["rows": String(identities.count), "fresh": String(fresh)])
      onLanded?()
    }
    publishTask = task
  }

  /// 纯强类型混合行族（.feed + .simple）发布通道：零 [String: Any]、零 @unchecked Sendable 装箱。
  public func publishTypedRows(
    fresh: Bool,
    isColdLoad: Bool = false,
    onLanded: (@MainActor () -> Void)? = nil,
    makeRows: @escaping () -> [TiebaTypedKindRow]
  ) {
    let started = ProcessInfo.processInfo.systemUptime
    TiebaLoadTrace.current?.mark("rowsReady")
    publishSeq += 1
    let seq = publishSeq
    cancelPublishTask()
    previousFeed = []
    let rows = makeRows()
    lastMakeTypedKindRows = makeRows
    lastMakeTypedInputs = nil
    lastOnLanded = onLanded
    lastPrepared = nil
    guard lastWidth > 0 else {
      let identities = TiebaTypedKindRow.identities(for: rows)
      let appendOnly = !lastTypedIdentities.isEmpty
        && TiebaTypedFeedRowInput.isPrefix(left: lastTypedIdentities, right: identities)
      if fresh, !appendOnly {
        pageSeq += 1
        pageKey = "\(keyPrefix)-\(pageSeq)"
      }
      guard !pageKey.isEmpty else { return }
      lastTypedIdentities = identities
      return
    }
    let previous = lastTypedIdentities
    let offscreen = list.isOffScreen
    let task = Task { @MainActor [weak self] in
      let identityWork = Task.detached(priority: offscreen ? .utility : .userInitiated) {
        TiebaTypedKindRow.identities(for: rows)
      }
      let identities: [TiebaRowDiff.Entry.Identity] = await withTaskCancellationHandler {
        await identityWork.value
      } onCancel: {
        identityWork.cancel()
      }
      guard !Task.isCancelled, let self, seq == self.publishSeq else { return }
      let appendOnly = !previous.isEmpty
        && TiebaTypedFeedRowInput.isPrefix(left: previous, right: identities)
      if fresh, !appendOnly {
        self.pageSeq += 1
        self.pageKey = "\(self.keyPrefix)-\(self.pageSeq)"
      }
      guard !self.pageKey.isEmpty else { return }
      let key = self.pageKey
      let width = self.lastWidth
      guard width > 0 else {
        self.lastTypedIdentities = identities
        return
      }
      let batch = TiebaPageBatch()
      let prepareWork = Task.detached(priority: offscreen ? .utility : .userInitiated) {
        TiebaPageBatch.$current.withValue(batch) {
          TiebaKindRowPages.shared.prepareTypedRowsBlocking(
            pageKey: key,
            rows: rows,
            containerWidth: width,
            identities: identities
          )
        }
      }
      await withTaskCancellationHandler {
        await prepareWork.value
      } onCancel: {
        prepareWork.cancel()
      }
      let current = !Task.isCancelled && seq == self.publishSeq
        && self.pageKey == key && seq > self.landedSeq
      batch.commit(ifCurrent: current)
      guard current else { return }
      TiebaLoadTrace.current?.mark("layout")
      self.landedSeq = seq
      #if DEBUG
      self.logReuseStatsIfNeeded()
      #endif
      self.lastTypedIdentities = identities
      self.list.setPage(pageKey: key, identities: identities, isColdLoad: isColdLoad)
      TiebaPerformanceMetrics.shared.record("list.mixed.publish",
        duration: ProcessInfo.processInfo.systemUptime - started,
        dimensions: ["rows": String(identities.count), "cold": String(isColdLoad)])
      onLanded?()
    }
    publishTask = task
  }
}
