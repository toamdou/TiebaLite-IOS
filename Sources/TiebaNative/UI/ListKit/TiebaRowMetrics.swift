// TiebaLite — 信息流行模型 / 高度缓存（TiebaRowMetrics）
//
// 唯一形态：原生列表容器（TiebaKindRowPages / TiebaRowPageDriver）在后台线程调
// prepareTypedFeedRowsBlocking 一次性推整页强类型行并同步测完（返回即可查）；行视图只拿
// (pageKey, index) 两个原始 prop 从本缓存同步取模型（与测量同一实例，
// NSAttributedString 已在测量期构建，绘制期零重建）。
//
// 缓存约束（[精简] 度量缓存键已从 (pageKey, width) 换成 (内容身份, width)）：
//   - **行内容**：键 =（TiebaRowDiff.Entry.Identity, 0.5pt 量化宽度），存 TiebaRowStore
//     （行预算 + 读刷新 LRU）。同一行内容在任何页里命中同一份测量 —— 重推、跨页、跨屏
//     都不重测；位置不再是内容的一部分。
//   - **页索引**：键 =（pageKey, 0.5pt 量化宽度）→ 该页每行的内容键（顺序即行序），仍是
//     整页 LRU + 在显页跳过；只用于位置查询、行数与顺序，不含几何。
//   - 逐行复用：prepare 时**内容键命中**就复用旧模型（点赞/展开重推整页时只有被点的行
//     需要重测富文本与 TextKit；同一行出现在别的页时也不再重测）。
//   - 行内容指纹：**行身份**用 TiebaRowDiff.Entry.Identity（其序列化必须覆盖全部影响渲染的
//     字段，改字段集要 version += 1）。模型自己那份 fingerprint 已删
//     （R4-3：消费方为零，每行白算一遍整行哈希）。
//   - 动态字号档变化（UIContentSizeCategory）→ 内容与索引一起作废，由页面重推恢复。
//
// 并发：所有共享状态由 lock 保护；类以 @unchecked Sendable 声明该不变量
//（仓库既有惯例：TiebaBackgroundSync / TiebaBackgroundSnapshot）。
// NSAttributedString / UIFont / NSLayoutManager 的测量在后台线程使用是安全的
//（TextKit 自 iOS 7 起线程安全，绘制只在主线程读取缓存结果）。
//
// ── 将来做"自绘可交互富文本"时的基座思路（只记录，本文件不落地）──
//   借鉴自上游（早期 vendored 的 Display 模块/Sources/Text/TextNode.swift 的
//   TextNodeLayout / TextNodeLine，:484-560、:283-303；"逐行属性矩形"见 allAttributeRects :1001）：
//   **layout 与视图分离**——测量产出的是一份纯值（可缓存、可后台产出后交主线程），
//   视图只把这套几何画出来并做命中测试；其中"逐行属性矩形"（每行的下划线/删除线/
//   嵌入项等属性的行内 rect）是它比接收方多出来的那一样东西。
//   接收方现状（19 号报告 §2.3 的核对口径）：测量产物是三个标量
//（height / exactHeight / truncated，见 TiebaRowParser.measure），行内片段的矩形没有留下来 ⇒
//   行内命中只能整块近似（如 showMoreFrame 的外扩 6pt）。将来真要做行内可点
//（@ 跳用户页 / 话题跳吧页）或自绘富文本，把"逐行属性矩形"加进这份测量结果即可——测量
//   本来就在后台整页跑、结果按页缓存，是放这份几何的正确位置；渲染仍走 UITextView
//（选择 UI / 无障碍 / iOS 26 系统文本服务都在它身上，换成自绘是净功能回退，见 19 号报告 §2.4）。

import UIKit


// MARK: - 页面级缓存

public nonisolated final class TiebaRowMetrics: @unchecked Sendable {
  public static let shared = TiebaRowMetrics()

  /// 页索引键 =（pageKey, 0.5pt 量化宽度）：**只剩位置**，每行存的是它的**内容键**。
  /// [精简] 原键直接挂 Page(rows: + raws:)：位置即内容，于是整页一被 LRU 挤掉，这些行
  /// 的测量就跟着没了（→ 缺页自愈 / 兜底高 / 在显页 pin 那一整串补偿）。现在重的是行
  /// 内容（内容键，见 TiebaRowStore），本索引只是"位置 → 内容键"的轻量映射（每行 ~24B）。
  /// 宽度仍是键的一部分：同屏不同宽度的列表互不清页。
  private struct PageKey: Hashable {
    let pageKey: String
    let width: CGFloat
  }

  /// 行内容存储：键 =（内容身份, 量化宽度）—— 同一行内容在任何页里命中同一份测量。
  /// 行预算 512 ≈ 旧整页 LRU(8) × 每页 64 行的量级；内容去重后覆盖的实际屏数更多。
  private let rows = TiebaRowStore<TiebaRowCacheKey, TiebaFeedRowModel>(maxRows: 512)

  /// 强类型信息流行源（零 [String: Any] 路径专用，支持换宽度同步补测）。
  private let typedRaws = TiebaRowStore<TiebaRowDiff.Entry.Identity, TiebaTypedFeedRowInput>(maxRows: 512)

  /// 页索引缓存（LRU + 在显页跳过）：四族度量缓存共用 TiebaPageStore。
  /// [精简] 预算 8 → 32 页：索引不含几何、很轻，而旧预算原本是给"整页模型"定的 ——
  /// 位置查询不该因为别的屏又插了几页就整页查不到。
  private let pages = TiebaPageStore<PageKey, [TiebaRowCacheKey]>(
    maxPages: 32,
    pinKey: { $0.pageKey }
  )

  private init() {
    // 系统内容尺寸档（动态字体）变化 → 已测高度全部失效（UIFontMetrics 随之变）。
    // 通知在主队列投递；清空后 feedRow* 返回 nil，页面重推即恢复。
    NotificationCenter.default.addObserver(
      forName: UIContentSizeCategory.didChangeNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      self?.invalidateAll()
    }
  }

  /// 内存告警：只裁掉最久未用的行 / 页索引，保留最近读过的行和在显页；被裁的行由
  /// 现有缺页自愈重推恢复（读取会刷新 LRU，在屏行天然留在最近 64 行内）。
  func clearMemoryCache() {
    rows.trim(to: 64)
    typedRaws.trim(to: 64)
    pages.evictUnpinned(keepingRecent: 2)
  }

  /// 丢弃全部缓存（外观/字号等全局度量变化时用）。锁内 O(页数)。
  /// [精简] 行内容存储也要清：它是**跨页**共享的，只清页索引会留下"别的页还在引用"
  /// 的旧测量（字号变了却复用旧高度）。
  private func invalidateAll() {
    pages.removeAll()
    rows.removeAll()
  }

  // MARK: - 公共契约

  /// 强类型整页后台测量（零 [String: Any] 装箱/拆箱、零字典哈希）。
  public func prepareTypedFeedRowsBlocking(
    pageKey: String,
    inputs: [TiebaTypedFeedRowInput],
    containerWidth: CGFloat,
    identities: [TiebaRowDiff.Entry.Identity]? = nil
  ) {
    guard !pageKey.isEmpty, !inputs.isEmpty, containerWidth > 0 else { return }
    if Task.isCancelled { return }
    let width = TiebaLayout.quantize(containerWidth)
    let ids = (identities?.count == inputs.count ? identities : nil)
      ?? TiebaTypedFeedRowInput.identities(for: inputs)
    guard ids.count == inputs.count else { return }
    let keys = ids.map { TiebaRowCacheKey(identity: $0, width: width) }
    for (offset, identity) in ids.enumerated() where offset < inputs.count {
      if Task.isCancelled { return }
      typedRaws.insert(inputs[offset], forKey: identity)
    }
    // 与 TiebaRowStore.resolve 同语义（内容键命中复用、未命中现测并写入），
    // 但每行检查取消：切页/新发布取消后不再把剩余楼层全部排版完。
    for (offset, input) in inputs.enumerated() {
      if Task.isCancelled { return }
      let key = keys[offset]
      if rows.value(forKey: key) != nil { continue }
      let model = TiebaFeedRowModel(
        pageKey: pageKey,
        index: offset,
        typed: input,
        containerWidth: width
      )
      rows.insert(model, forKey: key)
    }
    if Task.isCancelled { return }
    pages.publish(keys, forKey: PageKey(pageKey: pageKey, width: width))
  }

  /// 页内行数（按显式宽度取页；未测量/未知 → 0）：**位置行数**（索引在就算），
  /// 不代表内容还在 —— 要「真能画的行数」用 presentRowCount。
  public func feedRowCount(pageKey: String, containerWidth: CGFloat) -> Int {
    let width = TiebaLayout.quantize(containerWidth)
    return pages.value(forKey: PageKey(pageKey: pageKey, width: width))?.count ?? 0
  }

  /// 本页在本宽度下**真正可渲染**的行数（位置索引在、内容也在）。
  /// [精简] 行级缓存的淘汰粒度是行，「整页行数」给不出这个信息（TiebaKindRowPages
  /// 的 liveRowCount 用它判「度量是否还在」）。
  public func presentRowCount(pageKey: String, containerWidth: CGFloat) -> Int {
    let width = TiebaLayout.quantize(containerWidth)
    guard let index = pages.value(forKey: PageKey(pageKey: pageKey, width: width)) else { return 0 }
    var present = 0
    for key in index where rows.contains(key) { present += 1 }
    return present
  }

  /// 页内行数（该页最新一次 prepare 的宽度条目）。
  public func feedRowCount(pageKey: String) -> Int {
    newestIndex(pageKey: pageKey)?.count ?? 0
  }

  /// 取行模型（与测量时同一实例；越界/未知 → nil）。高度/模型查询必须显式传
  /// 宽度：拿错宽度条目会按旧帧计划绘制（与 TiebaKindListView 的高度闸门同判据）。
  /// 位置只是**入口**：页索引 → 内容键 → 行内容存储（内容本身与页无关）。
  public func feedRow(pageKey: String, containerWidth: CGFloat, index: Int) -> TiebaFeedRowModel? {
    let width = TiebaLayout.quantize(containerWidth)
    guard let keys = pages.value(forKey: PageKey(pageKey: pageKey, width: width)),
          keys.indices.contains(index) else { return nil }
    return rows.value(forKey: keys[index])
  }

  /// 行视图查询（旧布局系统只给 (pageKey, index) 两个入参，不下发行宽）：取该页
  /// 最新一次 prepare 的宽度条目。列表侧高度/预取查询走显式宽度重载。
  public func feedRow(pageKey: String, index: Int) -> TiebaFeedRowModel? {
    guard let keys = newestIndex(pageKey: pageKey), keys.indices.contains(index) else { return nil }
    return rows.value(forKey: keys[index])
  }

  /// **内容键查询**（列表侧用：TiebaKindItem.identity 就是它）：与 pageKey、与页索引的
  /// 整页淘汰都无关 —— 同一行内容在任何页里都命中同一份测量（同一实例）。命中同时刷新该行
  /// 时效，所以正在被列表逐行读取的内容不会被别的屏挤掉。
  public func feedRow(
    identity: TiebaRowDiff.Entry.Identity,
    containerWidth: CGFloat
  ) -> TiebaFeedRowModel? {
    let width = TiebaLayout.quantize(containerWidth)
    return rows.value(forKey: TiebaRowCacheKey(identity: identity, width: width))
  }

  /// **单行同步补测**（强类型源）：内容键里含宽度 ⇒ 换宽度（旋转/分屏/首帧宽度未定）后
  /// 旧测量不再命中，布局那一趟就会拿不到高度。这里用内容键对应的强类型源按新宽度当场重测，
  /// 而不是编一个假高度。
  ///
  /// - Returns: nil = 这一行确实没有强类型源可重测。调用方应触发缺页重推，
  ///   **不要**再退回假高度。
  public func ensureFeedRow(
    identity: TiebaRowDiff.Entry.Identity,
    pageKey: String,
    index: Int,
    containerWidth: CGFloat
  ) -> TiebaFeedRowModel? {
    let width = TiebaLayout.quantize(containerWidth)
    guard width > 0 else { return nil }
    let key = TiebaRowCacheKey(identity: identity, width: width)
    if let cached = rows.value(forKey: key) { return cached }
    guard let typed = typedRaws.value(forKey: identity) else { return nil }
    let model = TiebaFeedRowModel(pageKey: pageKey, index: index, typed: typed, containerWidth: width)
    rows.insert(model, forKey: key)
    return model
  }

  // MARK: - 内部

  /// 该 pageKey 最新一次发布（order 最大）的页索引；无 → nil。
  /// 行视图只拿得到 (pageKey, index)，不知道宽度，所以按 pageKey 找最新。
  private func newestIndex(pageKey: String) -> [TiebaRowCacheKey]? {
    pages.newest { $0.pageKey == pageKey }
  }

}

/// 行文本测量：TextKit 单次测量 + 单行宽度。TiebaFeedRowLayout / TiebaSimpleText
/// 的同类实现都收敛到这里（此前两处逐字重复；改一处不再漏另一处）。
