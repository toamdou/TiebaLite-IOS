// TiebaLite — 通用列表的"行种类路由"（TiebaKindRowPages）
//
// 页记录 = pageKey → 每行种类（simple/feed/post）+ 该行在自己度量族页里的下标；三族
// 度量仍是唯一测量实现，本文件不复制几何。整页 LRU(8) 与度量缓存同纪律，并发状态
// 由 lock 保护（@unchecked Sendable）；containerWidth 必须是 TiebaLayout 量化值。

import UIKit

// MARK: - 行种类

// MARK: - 页记录

/// 一页的行种类表 + 每行在两族度量页里的下标（init 后不可变，跨线程只读）。
public nonisolated final class TiebaKindRowPage: @unchecked Sendable {
  public let pageKey: String
  /// 页内每行的种类（下标与上层推入的 rows 一一对应）。
  public let kinds: [TiebaKindRowKind]
  /// feed 行在 TiebaRowMetrics 页里的下标（= 这些行在**本页**里的页内下标，升序）。
  /// ⚠️ 是"页内位置"，不是 0…count-1：混合 kind 的页（浏览记录 = 分组标题 simple +
  /// 卡片 feed）里两者不等，写错就会把别的族的行喂进度量页（见 init 注释）。
  let feedIndices: [Int]
  /// simple 行在 TiebaSimpleRowMetrics 页里的下标（同上，= 页内位置）。
  let simpleIndices: [Int]
  /// post 行在 TiebaPostRowMetrics 页里的下标（同上，= 页内位置）。
  let postIndices: [Int]
  /// 页内下标 → 该行在自己族页里的下标。
  private let subIndices: [Int]

  init(pageKey: String, kinds: [TiebaKindRowKind]) {
    self.pageKey = pageKey
    self.kinds = kinds
    // 各族的"子集页内下标"按出现顺序递增：第 i 行是某族的第 n 行 → 该族页里
    // 下标 n（子集保序推给度量实现，各族各自 0…count-1 连续）。
    var subIndices: [Int] = []
    subIndices.reserveCapacity(kinds.count)
    var counters: [TiebaKindRowKind: Int] = [:]
    // 三族的"族内下标 → 页内下标"反向表。各族度量页 = **按页序切片的行子集**
    //（TiebaKindRowPages.prepareTypedFeedBlocking / prepareTypedRowsBlocking 用
    // feedIndices/simpleIndices 去 inputs 里切片），
    // 所以这里必须是"这一族的行各自的页内位置"，不能写成 Array(0..<count)。
    // 改前症状（2026-10-06 用户报「浏览记录不同记录之间大片空白、错位严重」，真机口径）：
    // 浏览记录页 = 1 个分组标题（simple）+ N 张卡片（feed），feedIndices 被算成
    // 0..<N ⇒ 度量页第 0 行装的是"今天"这条标题行、而最后一条记录被挤出切片。
    // 于是：① 行视图按 (页Key, 族内下标) 取到标题行的模型 —— 分组标题被画成一张
    // "吧友 / 今天 / 回复0 分享 赞"的卡片；② 每段少显示一条记录；③ simple 族同样
    // 拿到前 N 行（含 feed 行）⇒ 本该画分组标题的位置画成"只有标题的空白卡"。
    // 收藏页/动态页等**纯一族**的页 feedIndices 恰好等于 0..<count，所以此前没暴露。
    var feedIndices: [Int] = []
    var simpleIndices: [Int] = []
    var postIndices: [Int] = []
    for (index, kind) in kinds.enumerated() {
      let next = counters[kind] ?? 0
      subIndices.append(next)
      counters[kind] = next + 1
      switch kind {
      case .feed: feedIndices.append(index)
      case .simple: simpleIndices.append(index)
      case .post: postIndices.append(index)
      }
    }
    self.subIndices = subIndices
    self.feedIndices = feedIndices
    self.simpleIndices = simpleIndices
    self.postIndices = postIndices
  }

  public var count: Int { kinds.count }

  public func kind(at index: Int) -> TiebaKindRowKind? {
    guard index >= 0, index < kinds.count else { return nil }
    return kinds[index]
  }

  /// 页内下标 → 该行在自己族度量页里的下标（越界 → nil）。
  public func subIndex(at index: Int) -> Int? {
    guard index >= 0, index < subIndices.count else { return nil }
    return subIndices[index]
  }
}

// MARK: - 在显页保活

/// 在显页保活登记表（页记录 + 三族度量四个整页 LRU 共用）。
///
/// 四个存储的淘汰都是"整页 LRU(8) + 纯插入顺序 FIFO"：读不刷新时效，也没有
/// "这一页正在被显示"的概念。而每个屏（信息流两个分段、消息各分类、主页、吧页
/// 各分段、帖子页/楼中楼、收藏/历史/搜索）都往同一个预算里插页——于是**插入最早
/// 的那页必然第一个被别的屏挤掉**，而它往往正是用户从进吧起就在看的那页。
///
/// 页记录被挤掉不报错，只**静默留白**：行内容查不到（`subIndex` → nil，cell 干脆
/// 不配置、保持清空态）、行高查不到（走兜底高）、行数查成 0（快照直接变空）。
/// 用户报的"点进帖子再退回来只剩那张卡、上下全白"就是这条链。
///
/// 所以列表把"当前挂在窗口上、正在显示的页键"登记进来，淘汰时跳过；离窗/换页/
/// 销毁即解绑（条目数被在显列表数限住，不动 LRU 的内存上限）。全部 pinned 时允许
/// 暂时超上限——宁可多留几页，也不能把正在显示的页删掉。缺页的兜底见
/// TiebaKindListContentView.onPageDataMissing（自愈重推）。
public nonisolated final class TiebaRowPagePins: @unchecked Sendable {
  public static let shared = TiebaRowPagePins()
  private let lock = NSLock()
  private var keys: Set<String> = []
  private var owners: [String: Int] = [:]
  /// 登记集合代次：TiebaPageStore 据此只在 pin 状态真的变化时同步（稳态发布 O(1)）。
  private var generation: UInt64 = 0

  private init() {}

  public func pin(_ pageKey: String) {
    guard !pageKey.isEmpty else { return }
    lock.withLock {
      owners[pageKey, default: 0] += 1
      if keys.insert(pageKey).inserted { generation &+= 1 }
    }
  }

  public func unpin(_ pageKey: String) {
    guard !pageKey.isEmpty else { return }
    lock.withLock {
      guard let count = owners[pageKey] else { return }
      if count > 1 { owners[pageKey] = count - 1; return }
      owners[pageKey] = nil
      if keys.remove(pageKey) != nil { generation &+= 1 }
    }
  }

  /// 淘汰前取一次快照（一次加锁，不逐页判）。
  func snapshot() -> Set<String> { snapshotWithGeneration().keys }

  /// 快照 + 代次：代次不变时调用方无需逐页重算 pin 状态。
  func snapshotWithGeneration() -> (keys: Set<String>, generation: UInt64) {
    lock.withLock { (keys, generation) }
  }
}

// MARK: - 行级内容缓存（键 = 内容身份 + 量化宽度）

/// 行级度量缓存的键 =（**行内容身份**, 0.5pt 量化宽度）。
///
/// [精简] 原键 =（pageKey, 0.5pt 量化宽度）：位置进了键，"同一行内容"换个页就是另一份
/// 测量 —— 既重复整页 TextKit 测量（重推、跨屏、跨页各测一遍），又让整页 LRU 一淘汰
/// 就把"内容其实还在别的页/别的屏里"的行一起清掉。那一串补偿（在显页 pin / 缺页自愈 /
/// 节流 / 兜底高）都是为这条链长出来的。
/// 内容身份（TiebaRowDiff.Entry.Identity = 指纹 + 同指纹序号）与位置无关、与宽度无关，
/// 所以同一行内容在**任何页**里都命中同一份测量；宽度仍是键的一部分（高度依赖宽度，
/// 跨宽度复用会按旧帧计划绘制 —— 与列表的宽度闸门同判据）。
public nonisolated struct TiebaRowCacheKey: Hashable, Sendable {
  public let identity: TiebaRowDiff.Entry.Identity
  public let width: CGFloat

  public init(identity: TiebaRowDiff.Entry.Identity, width: CGFloat) {
    self.identity = identity
    self.width = width
  }
}

/// 行级内容缓存：键见 TiebaRowCacheKey，值 = 该行测好的模型（重：模型 + 富文本）。
///
/// 分工（**页只是"行的集合"**）：
///   - 本类存"行内容"：内容键 + **行预算** + 读刷新 LRU；
///   - 页索引（位置 → 内容键）仍走 TiebaPageStore：轻量（每行 ~24B），只给位置查询、
///     行数与顺序用（diffable 仍按内容身份，不受影响）。
///
/// 淘汰粒度从"页"改成"行"的理由：
///   · 同一内容在多页出现只存一份（首页/吧页/搜索/历史常常同帖），同样的预算覆盖更多屏；
///     重推、跨页、跨屏都命中，不再重测；
///   · **读取刷新时效**（read-touch）：列表逐行读的就是正在显示的内容，它们天然最热；
///     而 TiebaPageStore 按设计"读不刷新时效"，一屏只要不再写就必然第一个被别的屏挤掉。
///
/// 值只在 lock 内读写；@unchecked Sendable（供后台测量队列调用）。
public nonisolated final class TiebaRowStore<Key: Hashable, Value>: @unchecked Sendable {
  /// 行预算（不是页预算）：与旧整页 LRU(8) 同量级（8 页 × 每页行数），内容去重后覆盖的
  /// 实际屏数只会更多。
  /// [O(1) LRU] 状态全部收进 TiebaO1LRUCache（字典 + 双向链表）：读写/淘汰/trim 均摊
  /// O(1)，大值被替换或淘汰时只在解锁后释放（锁内只收集 victim）。
  private let lru: TiebaO1LRUCache<Key, Value>
  private let lock = NSLock()

  public init(maxRows: Int, maxCost: Int? = nil) {
    self.lru = TiebaO1LRUCache(maxCount: max(1, maxRows), maxCost: maxCost)
  }

  /// 数量预算（init 时确定，只读）。
  public var capacity: Int { lock.withLock { lru.maxCount } }

  /// 命中并**刷新时效**（read-touch）：正在被列表读的行因此不会被别的屏挤掉。
  func value(forKey key: Key) -> Value? {
    lock.withLock { lru.value(forKey: key) }
  }

  /// 只读探测（不刷新时效）。
  func peek(_ key: Key) -> Value? {
    lock.withLock { lru.peek(key) }
  }

  /// 只读探测（**不**刷新时效）：存活行数统计用 —— "数一遍"不等于"用过"。
  func contains(_ key: Key) -> Bool {
    lock.withLock { lru.peek(key) != nil }
  }

  // MARK: - 可见窗口保护（行级 pin）

  /// 标记内容键为可见窗口保护：永不参与淘汰；允许先 pin 后 insert（后台测量未落地
  /// 也可先登记，插入后立即受保护）。
  public func pin(_ key: Key) {
    lock.withLock { lru.pin(key) }
  }

  /// 解除内容键保护；值保留并回到未 pin 链表 MRU 端。
  public func unpin(_ key: Key) {
    lock.withLock { lru.unpin(key) }
  }

  /// 批量登记保护（单次加锁）。
  public func pin<S: Sequence>(contentsOf keys: S) where S.Element == Key {
    lock.withLock {
      for key in keys { lru.pin(key) }
    }
  }

  /// 批量解除保护（单次加锁）。
  public func unpin<S: Sequence>(contentsOf keys: S) where S.Element == Key {
    lock.withLock {
      for key in keys { lru.unpin(key) }
    }
  }

  /// 整体替换保护集合（例如列表上报当前可见窗口）。
  public func setPinnedKeys<S: Sequence>(_ keys: S) where S.Element == Key {
    lock.withLock { lru.setPinnedKeys(keys) }
  }

  public func isPinned(_ key: Key) -> Bool {
    lock.withLock { lru.isPinned(key) }
  }

  public var pinnedCount: Int { lock.withLock { lru.pinnedCount } }
  public var totalCost: Int { lock.withLock { lru.totalCost } }

  /// 发布一行（同键覆盖）并按数量/成本预算淘汰最久未用的未 pin 行。
  /// 被覆盖旧值与淘汰项在**解锁后**释放（不持锁销毁重模型）。
  func insert(_ value: Value, forKey key: Key, cost: Int = 1) {
    var removed: [(key: Key, value: Value)] = []
    lock.lock()
    removed = lru.insert(value, forKey: key, cost: cost)
    lock.unlock()
    _ = removed
  }

  /// 逐行取用：**内容键命中就复用**（跨页复用也走这条），未命中才 make 现测并写入。
  /// keys 与 inputs 不等长时全部现测且不写缓存（防御性：宁可多测一次，也不能把 A 行的
  /// 测量贴到 B 行上）。
  func resolve<Input>(_ inputs: [Input], keys: [Key], make: (Input) -> Value) -> [Value] {
    guard keys.count == inputs.count else { return inputs.map(make) }
    var result: [Value] = []
    result.reserveCapacity(inputs.count)
    for (index, input) in inputs.enumerated() {
      let key = keys[index]
      if let cached = value(forKey: key) {
        result.append(cached)
        continue
      }
      let value = make(input)
      insert(value, forKey: key)
      result.append(value)
    }
    return result
  }

  public var count: Int { lock.withLock { lru.count } }

  func removeAll() {
    var removed: [(key: Key, value: Value)] = []
    lock.lock()
    removed = lru.removeAll(keepingPins: true)
    lock.unlock()
    _ = removed
  }

  /// 内存告警：裁到最近使用的 `limit` 行（读取会刷新 order，在屏行天然最热）。
  /// 可见窗口 pin 的行保留（允许暂时超过 limit）；淘汰值解锁后释放。
  func trim(to limit: Int) {
    var removed: [(key: Key, value: Value)] = []
    lock.lock()
    removed = lru.trim(toCount: limit)
    lock.unlock()
    _ = removed
  }

  /// 按成本预算裁剪（与 trim(to:) 同纪律：pin 保留、解锁后释放）。
  public func trim(toCost limit: Int) {
    var removed: [(key: Key, value: Value)] = []
    lock.lock()
    removed = lru.trim(toCost: limit)
    lock.unlock()
    _ = removed
  }
}

/// 页级缓存（键控 + 整页 LRU 淘汰）——四族度量缓存的唯一实现：
/// 行度量（TiebaRowMetrics）/ 帖行度量（TiebaPostRowMetrics）/ 通用行度量
/// （TiebaSimpleRowMetrics）/ 页记录（TiebaKindRowPages）。
///
/// 四条纪律原先在四个文件里各抄一遍（连注释都近似），任何一份漏掉 pinned 判断
/// 都会复现"点进帖子退回来只剩一张卡"的静默留白，所以收敛到一处：
///   - 整页淘汰，不逐行（半个页面的高度缺失比多留几页更糟）；
///   - **在显页跳过**（用户正在看的页被挤掉 = 行内容静默留白，见 TiebaRowPagePins）；
///   - 全部 pinned 时允许暂时超上限（宁可多留，不可删在显页）；
///   - maxPages = 8（上一页 + 当前页 + 预取页）。
///
/// Value 由调用方定形（行模型数组 / 页记录 / 原始字典都行），order 由本类维护。
/// @unchecked Sendable：值只在 lock 内读写；nonisolated 供后台测量队列调用。
public nonisolated final class TiebaPageStore<Key: Hashable, Value>: @unchecked Sendable {
  /// key → 在显页键（TiebaRowPagePins 里的字符串形式）；多数调用方就是键本身。
  private let pinKey: @Sendable (Key) -> String
  private let maxPages: Int
  private let lock = NSLock()
  /// [O(1) LRU] 顺序与淘汰交给 TiebaO1LRUCache（pin = 在显页）；不再每次插入排序全表。
  private let lru: TiebaO1LRUCache<Key, Value>
  /// 发布序号：newest(where:) 仍按“最新发布”语义（读取不刷新、pin/unpin 不改），
  /// 与 LRU 链表分离（pin 页不在未 pin 链表里）。
  private var orders: [Key: UInt64] = [:]
  private var orderSeed: UInt64 = 0
  /// 上次同步进 lru 的在显页 pin 快照；只在 TiebaRowPagePins 代次变化时逐键刷新。
  private var lastPinGeneration: UInt64 = .max
  private var lastPinnedSnapshot: Set<String> = []

  public init(maxPages: Int = 8, pinKey: @escaping @Sendable (Key) -> String) {
    self.maxPages = maxPages
    self.pinKey = pinKey
    self.lru = TiebaO1LRUCache(maxCount: max(0, maxPages))
  }

  /// 发布一页（覆盖同键）并做一次整页淘汰；victim 解锁后释放。
  func publish(_ value: Value, forKey key: Key) {
    var removed: [(key: Key, value: Value)] = []
    lock.lock()
    let pinned = syncPinsLocked()
    orderSeed &+= 1
    orders[key] = orderSeed
    if pinned.contains(pinKey(key)) {
      lru.pin(key)
    } else {
      lru.unpin(key)
    }
    removed = lru.insert(value, forKey: key)
    // 同键覆盖时 removed 第一项是旧值（同 key 仍在 lru 中）；只清真正被淘汰的键。
    for item in removed where lru.peek(item.key) == nil {
      orders.removeValue(forKey: item.key)
    }
    lock.unlock()
    _ = removed
  }

  func value(forKey key: Key) -> Value? {
    lock.withLock { lru.peek(key) }
  }

  /// 匹配（同 pageKey 可能有多条不同宽度的键）里**最新发布**的那条；无 → nil。
  /// 行视图查询用：它只拿得到 (pageKey, index)，不知道宽度。
  func newest(where matches: @Sendable (Key) -> Bool) -> Value? {
    lock.withLock { () -> Value? in
      var newestKey: Key?
      var newestOrder: UInt64 = 0
      for (key, order) in orders where matches(key) {
        if newestKey == nil || order > newestOrder {
          newestKey = key
          newestOrder = order
        }
      }
      guard let newestKey else { return nil }
      return lru.peek(newestKey)
    }
  }

  /// 就地改一页（如单行替换）。块内改的是副本；返回 false = 键不存在（不改动）。
  @discardableResult
  func mutate(_ key: Key, _ body: (inout Value) -> Void) -> Bool {
    lock.withLock {
      lru.updateExisting(forKey: key) { value in
        body(&value)
      }
    }
  }

  func removeAll() {
    var removed: [(key: Key, value: Value)] = []
    lock.lock()
    removed = lru.removeAll(keepingPins: false)
    orders.removeAll()
    lastPinGeneration = .max
    lastPinnedSnapshot.removeAll()
    lock.unlock()
    _ = removed
  }

  /// 内存告警：淘汰不在显页的旧页，只保留最近 `keepRecent` 个未 pin 页；
  /// 在显页（TiebaRowPagePins）全部保留（宁可暂时超预算也不留白）。
  /// 页内容解锁后释放，不持锁销毁大型模型。
  func evictUnpinned(keepingRecent keepRecent: Int) {
    let keep = max(0, keepRecent)
    var removed: [(key: Key, value: Value)] = []
    lock.lock()
    _ = syncPinsLocked()
    let target = lru.pinnedCount + keep
    removed = lru.trim(toCount: target)
    for item in removed {
      orders.removeValue(forKey: item.key)
    }
    lock.unlock()
    _ = removed
  }

  var count: Int { lock.withLock { lru.count } }

  // MARK: - 在显页 pin 同步（锁内调用）

  /// 将全局在显页 pin 状态同步进 lru：只在代次变化时扫一次现有页（≤ maxPages）。
  /// 返回当前在显页字符串快照（调用方复用，不再二次加锁）。
  private func syncPinsLocked() -> Set<String> {
    let snapshot = TiebaRowPagePins.shared.snapshotWithGeneration()
    if snapshot.generation != lastPinGeneration {
      lastPinGeneration = snapshot.generation
      lastPinnedSnapshot = snapshot.keys
      for key in lru.keys {
        if snapshot.keys.contains(pinKey(key)) {
          lru.pin(key)
        } else {
          lru.unpin(key)
        }
      }
    }
    return lastPinnedSnapshot
  }
}

// MARK: - 页记录缓存 + 两族测量路由

public nonisolated final class TiebaKindRowPages: @unchecked Sendable {
  public static let shared = TiebaKindRowPages()

  private struct Entry {
    let page: TiebaKindRowPage
  }

  /// 整页缓存（LRU + 在显页跳过）：与其余三族度量缓存共用 TiebaPageStore。
  /// 页记录很轻（每种行几字节），与 feed/simple 页索引同为 32；沿用 8 会让在显页之外
  /// 的页记录比其度量索引更早被淘汰（混合页/回看时缺少行种类）。
  private let pages = TiebaPageStore<String, Entry>(maxPages: 32, pinKey: { $0 })

  private init() {}

  /// 0.5pt 量化统一走 TiebaLayout（全仓唯一实现）。
  static func quantize(_ width: CGFloat) -> CGFloat {
    TiebaLayout.quantize(width)
  }

  // MARK: - 公共契约

  /// 原生页面直接推入整页行种类（帖子页：post 行；数据由 TiebaPostRowMetrics
  /// 在调用前自行 prepare，本方法只发布页记录）。
  /// 强类型信息流整页后台测量与发布（零 [String: Any] 包装）。
  public func prepareTypedFeedBlocking(
    pageKey: String,
    inputs: [TiebaTypedFeedRowInput],
    containerWidth: CGFloat,
    identities: [TiebaRowDiff.Entry.Identity]
  ) {
    guard !pageKey.isEmpty, !inputs.isEmpty, containerWidth > 0 else { return }
    TiebaRowMetrics.shared.prepareTypedFeedRowsBlocking(
      pageKey: pageKey,
      inputs: inputs,
      containerWidth: containerWidth,
      identities: identities
    )
    guard !Task.isCancelled else { return }
    publish(TiebaKindRowPage(pageKey: pageKey, kinds: Array(repeating: .feed, count: inputs.count)))
  }

  /// 纯强类型混合行族（.feed + .simple）整页后台测量与发布（零 [String: Any]）。
  public func prepareTypedRowsBlocking(
    pageKey: String,
    rows: [TiebaTypedKindRow],
    containerWidth: CGFloat,
    identities: [TiebaRowDiff.Entry.Identity]
  ) {
    guard !pageKey.isEmpty, containerWidth > 0, identities.count == rows.count else { return }
    let kinds = rows.map(\.kind)
    let page = TiebaKindRowPage(pageKey: pageKey, kinds: kinds)
    var feedInputs: [TiebaTypedFeedRowInput] = []
    var feedIds: [TiebaRowDiff.Entry.Identity] = []
    var simpleInputs: [TiebaTypedSimpleRow] = []
    var simpleIds: [TiebaRowDiff.Entry.Identity] = []
    for (idx, row) in rows.enumerated() where idx < identities.count {
      switch row {
      case .feed(let input):
        feedInputs.append(input)
        feedIds.append(identities[idx])
      case .simple(let simple):
        simpleInputs.append(simple)
        simpleIds.append(identities[idx])
      }
    }
    if !feedInputs.isEmpty {
      TiebaRowMetrics.shared.prepareTypedFeedRowsBlocking(
        pageKey: pageKey,
        inputs: feedInputs,
        containerWidth: containerWidth,
        identities: feedIds
      )
    }
    if !simpleInputs.isEmpty {
      TiebaSimpleRowMetrics.shared.prepareTypedRowsBlocking(
        pageKey: pageKey,
        rows: simpleInputs,
        containerWidth: containerWidth,
        identities: simpleIds
      )
    }
    guard !Task.isCancelled else { return }
    publish(page)
  }

  public func publish(pageKey: String, kinds: [TiebaKindRowKind]) {
    guard !pageKey.isEmpty, !kinds.isEmpty else { return }
    publish(TiebaKindRowPage(pageKey: pageKey, kinds: kinds))
  }

  /// 页内行数（页记录未发布 → 0）。行数来自页记录本身：行高缺失（被 LRU 淘汰）
  /// 时列表仍要画出等量占位行，不能靠度量缓存的行数。
  public func rowCount(pageKey: String) -> Int {
    pages.value(forKey: pageKey)?.page.count ?? 0
  }

  /// 页记录对象（**调用方可持有**）：列表把当前页记录挂在实例上，共享存储的整页 LRU
  /// 便挤不掉"正在显示的那一页"的种类/顺序/行数 —— [精简] 与在显页 pin 互为冗余的
  /// 第二道保险，零成本（页记录很小：每行 kinds + 族内下标）。
  public func page(pageKey: String) -> TiebaKindRowPage? {
    pages.value(forKey: pageKey)?.page
  }

  public func kind(pageKey: String, index: Int) -> TiebaKindRowKind? {
    pages.value(forKey: pageKey)?.page.kind(at: index)
  }

  public func subIndex(pageKey: String, index: Int) -> Int? {
    pages.value(forKey: pageKey)?.page.subIndex(at: index)
  }

  // MARK: - 内部

  private func publish(_ page: TiebaKindRowPage) {
    TiebaPageBatch.stage { [pages] in pages.publish(Entry(page: page), forKey: page.pageKey) }
  }
}
