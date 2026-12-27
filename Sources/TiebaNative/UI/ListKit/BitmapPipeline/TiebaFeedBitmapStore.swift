// TiebaLite — 异步位图管线 · 位图 LRU（从 TiebaFeedRowView 原样搬出）
//
// 搬出来的唯一目的是让「缓存」和「画布」解耦：
//   - 后台烘制结果要能进缓存（异步路径），而画布只负责 attach（layer.contents 的单一所有者）；
//   - 预取路径（TiebaKindListView 的 prefetchItemsAt 旁边那条并行调用）只写缓存、不 attach；
//   - 缓存键从「逐字段线性比对」升级为 Hashable（见 TiebaFeedBitmapKey / R1）。
//
// 隔离：**@MainActor**（报告 §6 R4）。原实现就是 private static var entries / useClock，
// 搬到独立文件后不要顺手改成「线程安全」—— 那会引入锁，而所有调用点本来就在主线程。
// 命中/未命中计数供验收判据 2（往回滚一屏命中率 100%）。
//
// 预算（2026-12）：单条上限与预热子预算不再写死 8MB，改为「屏幕像素容量 × 内容尺寸
// 类别」推算，内存告警时减半（30s 后恢复）；总预算 byteBudget 仍是 24MB 硬天花板。
// 依据：perf.txt P0-2（固定 8MB 把 8.42MB 整卡画布整类拒收 → 0 命中）+ 预热子预算过小
// 导致预热刚进表就被下一批挤掉。公式与取舍见下方「预算（自适应）」段。
//
// 淘汰结构（P1-5）：旧实现每次 insert 都全表扫两遍（死条目 + 预热/总预算逐张线性找最旧），
// 预算紧张时是 O(N²)。现在维护：
//   · entriesByKey + 侵入式双向 LRU 链（按 lastUsed 升序，尾 = 最近使用）；
//   · 预热档另挂一条只含 prewarm 条目的双向链，并增量记录条数/字节；
//   · 淘汰只看链头（O(1) 每张），死弱引用在走到链头时顺手摘掉，另每 64 次插入做一次
//     均摊清扫（防死条目长期占预算）；
//   · 预热完成回调先在后台侧聚合进线程安全 buffer，主线程每批只 hop 一次统一提交。
//
// 本文件不依赖 TiebaNative 的其他类型（模型只以 AnyObject 弱引用参与身份判定）。

import UIKit

/// 预热完成回调的跨线程载荷（Sendable：模型放 token 箱）。
private struct TiebaPrewarmCompletion: Sendable {
  let key: TiebaFeedBitmapKey
  let result: TiebaFeedBitmapResult?
  let model: TiebaFeedBitmapModelToken
  let generation: UInt64
}

/// 预热完成聚合器：后台烘制线程 append，主线程 drain。只允许一个主线程 flush 在途。
private final class TiebaPrewarmCompletionBuffer: @unchecked Sendable {
  private let lock = NSLock()
  private var items: [TiebaPrewarmCompletion] = []
  private var flushScheduled = false

  /// - Returns: true = 调用方需要投递一次主线程 flush（从无在途变成有在途）。
  func enqueue(_ item: TiebaPrewarmCompletion) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    items.append(item)
    if flushScheduled { return false }
    flushScheduled = true
    return true
  }

  func drain() -> [TiebaPrewarmCompletion] {
    lock.lock()
    defer { lock.unlock() }
    let drained = items
    items.removeAll(keepingCapacity: true)
    flushScheduled = false
    return drained
  }
}

@MainActor
public final class TiebaFeedBitmapStore {
  public static let shared = TiebaFeedBitmapStore()

  /// 弱引用盒：缓存**不持有**模型，否则会把已被整页 LRU 淘汰的行钉在内存里
  /// （模型的 NSAttributedString 才是大头）。同时也是「ObjectIdentifier 复用」的
  /// 唯一防线：模型一旦释放，这条缓存立刻不可命中（见 image(for:) 的清扫）。
  private final class ModelRef {
    weak var value: AnyObject?
    init(_ value: AnyObject) { self.value = value }
  }

  /// 一张缓存位图 + 它的精确身份。class：作为两条侵入式 LRU 链的节点（不额外分配节点对象）。
  private final class Entry {
    let key: TiebaFeedBitmapKey
    let model: ModelRef
    let image: CGImage
    let bytes: Int
    /// P0-3：预热档（epoch == 0）。预算紧张时**先淘汰预热**，保护用户正看着的可见行。
    let prewarm: Bool
    // 全量 LRU 链（头 = 最久未用，尾 = 最近使用）
    weak var lruPrev: Entry?
    var lruNext: Entry?
    // 预热档子链（只串 prewarm 条目，同样头旧尾新）
    weak var prewarmPrev: Entry?
    var prewarmNext: Entry?

    init(
      key: TiebaFeedBitmapKey,
      model: ModelRef,
      image: CGImage,
      bytes: Int,
      prewarm: Bool
    ) {
      self.key = key
      self.model = model
      self.image = image
      self.bytes = bytes
      self.prewarm = prewarm
    }
  }

  // MARK: - 预算（自适应：屏幕 scale/trait + 内容尺寸类别 + 内存告警）

  /// 各档预算的标定结果：只随「屏幕像素容量 × 内容尺寸类别 × 内存压力」变化，
  /// 由 `budgets()` 缓存，不落在每条缓存命中/插入的热路径上。
  private struct Budgets {
    /// 单张位图上限（任务硬顶 ≤8MB）：超过它只画不存（展开长文卡依旧不常驻）。
    let maxEntryBytes: Int
    /// 预热档子预算：预热是「可能用到」，不能挤掉「正在用」的可见行；但也不能小到
    /// 放不下一次预取批次（固定 8MB 在 3x 屏只装得下 2–3 张 → 预热命中≈0）。
    let prewarmByteBudget: Int
  }

  /// 屏幕标定：**不读 UIScreen.main**（iOS 26 起弃用且 @MainActor）。从主窗口所在
  /// UIWindowScene 取逻辑尺寸与 displayScale；窗口还没挂上（冷启动早期）时回退到
  /// 3x 6.7" 标定值 —— 只影响头几帧的预算，不影响正确性（内存告警后 `invalidateBudgets()`
  /// 会让下一次取用按当时窗口重算）。
  private struct ScreenCalibration {
    /// 整屏像素后备存储字节数（逻辑尺寸 × scale² × 4）——「一屏位图」的容量基准。
    let pixelBytes: Int
    /// 内容尺寸类别（Dynamic Type）相对标准字号的放大倍数，夹在 [1, 1.6]：
    /// 大字号行的文字画布更高，单条上限跟着放宽，才不会把大字号长文卡整类拒收。
    let dynamicTypeScale: Double
  }

  /// 总预算（可见 + 预热共享的硬天花板）。不随 trait 变化：它守的是 App 常驻内存，
  /// 与屏幕大小无关；调大能覆盖滚更远，代价是常驻内存线性增长（报告 §5 的 M3 实验①）。
  public var byteBudget = 24 * 1024 * 1024
  private var effectiveBudget: Int {
    min(byteBudget, TiebaPerformanceCenter.currentSnapshot().budget.feedBitmapBytes)
  }
  /// 预热档条数上限（预热行很小，按条数兜底一次，防止极小位图刷屏）。
  public var maxPrewarmEntries = 32
  /// 在途预热请求上限：列表一批最多 16 个，再多的排队价值为零（baker 预热队列深度只有 4）。
  public var maxPrewarmInFlight = 24

  /// 单张位图上限：`min(8MB, max(4MB, 一屏像素 × 0.9 × 字号倍数))`，内存告警期再减半。
  /// 3x 大屏 ≈ 8MB（硬顶），2x 屏 ≈ 4MB（低内存机自然收紧）。
  /// 为什么不再写死 8MB：perf.txt P0-2 的「8.42MB 整卡画布撞 8MB 红线 → 0 命中」说明固定
  /// 常量会把一整类长文/大字号行判死；自适应后由屏幕像素容量与内容尺寸决定上限，
  /// 硬顶仍是 8MB（任务口径，防展开长文卡挤空预算），只是不再是魔法数字。
  public var maxEntryBytes: Int { budgets().maxEntryBytes }
  /// 预热档单独的子预算：约 1.25 屏像素（3x ≈ 15MB、2x ≈ 8MB），内存告警期减半。
  /// 为什么不能写死 8MB：一次预取 16 行、典型文字位图 1–2MB，固定 8MB 只留得下 2–3 张，
  /// 预热产物刚进表就被下一批挤掉（预热命中≈0）；按屏容量伸缩才装得下一批里真正会回看的几张。
  public var prewarmByteBudget: Int { budgets().prewarmByteBudget }

  private var entriesByKey: [TiebaFeedBitmapKey: Entry] = [:]
  private var lruHead: Entry?
  private var lruTail: Entry?
  private var prewarmHead: Entry?
  private var prewarmTail: Entry?
  private var cachedTotalBytes = 0
  private var prewarmTotalBytes = 0
  private var prewarmEntryCount = 0
  private var insertionsSinceDeadSweep = 0
  private var prewarmInFlight: Set<TiebaFeedBitmapKey> = []
  /// 缓存作废代次：invalidate() 后仍可能在途的预热产物据此丢弃，避免刚清完内存又被旧任务填回。
  private var prewarmGeneration: UInt64 = 0
  /// 预热完成回调聚合器（后台线程只碰它，主线程按批 drain）。
  private let prewarmCompletions = TiebaPrewarmCompletionBuffer()
  /// 预算标定缓存（见 budgets()）。nil = 下一次取用重算。
  private var cachedBudgets: Budgets?
  /// 内存告警期预算减半标志（30s 后自动恢复，见 handleMemoryPressure）。
  private var memoryPressureHalved = false
  /// 减半恢复定时（内存告警是瞬时事件，不能永久压低命中率）。
  private var memoryPressureRestoreTask: Task<Void, Never>?

  /// 命中 / 未命中（验收判据 2）。invalidate() 不清零 —— 主题切换不该抹掉统计。
  public private(set) var hits = 0
  public private(set) var misses = 0
  /// 因超预算被淘汰的张数（诊断用）。
  public private(set) var evictions = 0

  public var count: Int { entriesByKey.count }
  public var totalBytes: Int { cachedTotalBytes }

  private init() {
    installMemoryWarningObserver()
  }

  // MARK: - 预算计算

  private func budgets() -> Budgets {
    if let cachedBudgets { return cachedBudgets }
    let budgets = Self.computeBudgets(
      calibration: Self.currentScreenCalibration(),
      memoryPressureHalved: memoryPressureHalved
    )
    cachedBudgets = budgets
    return budgets
  }

  /// 预算重算入口：屏幕标定/字号/内存压力变化时清缓存，下一次读写按新值取用。
  private func invalidateBudgets() {
    cachedBudgets = nil
  }

  private static func computeBudgets(
    calibration: ScreenCalibration,
    memoryPressureHalved: Bool
  ) -> Budgets {
    // 单条上限：一屏像素的 0.9 倍 × 字号倍数，硬顶 8MB、保底 4MB。
    // 3x 大屏约 10.9MB → 被硬顶到 8MB；2x 屏约 3.6MB → 保底 4MB。
    let maxEntryBase = min(
      8 * 1024 * 1024,
      max(4 * 1024 * 1024, Int(Double(calibration.pixelBytes) * 0.9 * calibration.dynamicTypeScale))
    )
    // 预热子预算：一屏像素的 1.25 倍 × 字号倍数，硬顶 16MB、保底 8MB
    //（3x 大屏 ≈ 15MB 装得下约一批预取，2x 屏回到 8MB）。
    let prewarmBase = min(
      16 * 1024 * 1024,
      max(8 * 1024 * 1024, Int(Double(calibration.pixelBytes) * 1.25 * calibration.dynamicTypeScale))
    )
    // 内存告警时减半（任务口径）；保底 2MB / 4MB = 减半是为了让峰值过去，
    // 不是把缓存永久废掉 —— 30s 后自动恢复（handleMemoryPressure）。
    let pressure = memoryPressureHalved ? 0.5 : 1.0
    return Budgets(
      maxEntryBytes: max(2 * 1024 * 1024, Int(Double(maxEntryBase) * pressure)),
      prewarmByteBudget: max(4 * 1024 * 1024, Int(Double(prewarmBase) * pressure))
    )
  }

  /// 屏幕标定：从主窗口所在 UIWindowScene 取逻辑尺寸与 displayScale（不读 UIScreen.main）。
  private static func currentScreenCalibration() -> ScreenCalibration {
    var logicalSize = CGSize(width: 402, height: 874)   // 3x 6.7" 标定值（窗口未就位时兜底）
    var scale: CGFloat = 3
    for case let windowScene as UIWindowScene in UIApplication.shared.connectedScenes {
      let window = windowScene.windows.first(where: { $0.isKeyWindow }) ?? windowScene.windows.first
      guard let window else { continue }
      let size = window.bounds.size
      guard size.width > 1, size.height > 1 else { continue }
      logicalSize = size
      scale = max(window.traitCollection.displayScale, 1)
      break
    }
    let pixelBytes = Int(logicalSize.width * scale) * Int(logicalSize.height * scale) * 4
    // 内容尺寸类别：body 17pt 的当前缩放值 / 17 = 档位倍数（AX 档最大约 1.5–1.6×）。
    let scaledBody = UIFontMetrics(forTextStyle: .body).scaledValue(for: 17)
    let dynamicTypeScale = min(max(Double(scaledBody / 17), 1), 1.6)
    return ScreenCalibration(pixelBytes: pixelBytes, dynamicTypeScale: dynamicTypeScale)
  }

  // MARK: - 内存告警

  /// 内存告警：预算减半（任务口径），30s 后恢复。
  /// 为什么不永久减半：告警是瞬时事件；永久减半会把「往回滚一屏」的命中率长期压死。
  /// 为什么 30s：与系统回收页缓存的节奏同量级，够覆盖告警后的一波重建峰值。
  /// 观察者只弱持有自己，Singleton 生命周期内不注销（与 TiebaGIFPauseGate 同款）。
  private func installMemoryWarningObserver() {
    let _ = NotificationCenter.default.addObserver(
      forName: UIApplication.didReceiveMemoryWarningNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      // block 是 @Sendable nonisolated 闭包，直接改隔离状态过不了 Swift 6 检查；
      // hop 回主 actor（与 TiebaGIFPauseGate 的写法一致）。
      Task { @MainActor in
        self?.handleMemoryPressure()
      }
    }
  }

  private func handleMemoryPressure() {
    memoryPressureHalved = true
    invalidateBudgets()
    memoryPressureRestoreTask?.cancel()
    memoryPressureRestoreTask = Task { @MainActor [weak self] in
      try? await Task.sleep(nanoseconds: 30_000_000_000)
      guard !Task.isCancelled else { return }
      self?.memoryPressureHalved = false
      self?.invalidateBudgets()
    }
  }

  // MARK: - 查找

  /// O(1) 哈希查找：命中则返回位图并记一次 hit；未命中返回 nil 并记一次 miss。
  public func image(for key: TiebaFeedBitmapKey) -> CGImage? {
    guard let entry = entriesByKey[key] else {
      misses += 1
      return nil
    }
    if entry.model.value == nil {
      removeEntry(entry)
      misses += 1
      return nil
    }
    moveToMRUTail(entry)
    hits += 1
    return entry.image
  }

  /// O(1) 静默查询（不计命中率）：预取路径用，别把预热算成用户命中。
  public func isCached(_ key: TiebaFeedBitmapKey) -> Bool {
    guard let entry = entriesByKey[key] else { return false }
    if entry.model.value == nil {
      removeEntry(entry)
      return false
    }
    return true
  }

  /// 静默查询（含在途预热）：列表用它在构建 runs/Job 之前短路，
  /// 避免同一行被 UIKit 的预取回调反复重建输入。
  public func isCachedOrPending(_ key: TiebaFeedBitmapKey) -> Bool {
    prewarmInFlight.contains(key) || isCached(key)
  }

  // MARK: - 存入

  @discardableResult
  public func insert(_ result: TiebaFeedBitmapResult, model: AnyObject) -> Bool {
    // result.epoch 原样带回提交时的 epoch：0 = 预取产物，> 0 = 可见行画布产物。
    insert(
      image: result.image,
      key: result.key,
      bytes: result.bytes,
      model: model,
      prewarm: result.epoch == 0
    )
  }

  /// 存入并按预算淘汰最久未用的一张（绝不动刚存进来的这张）。
  /// - Returns: 是否真的进表（超 maxEntryBytes 时只画不存）。
  @discardableResult
  public func insert(image: CGImage, key: TiebaFeedBitmapKey, bytes: Int, model: AnyObject) -> Bool {
    insert(image: image, key: key, bytes: bytes, model: model, prewarm: false)
  }

  @discardableResult
  private func insert(
    image: CGImage,
    key: TiebaFeedBitmapKey,
    bytes: Int,
    model: AnyObject,
    prewarm: Bool
  ) -> Bool {
    guard bytes <= min(maxEntryBytes, effectiveBudget) else { return false }
    let fresh = Entry(
      key: key,
      model: ModelRef(model),
      image: image,
      bytes: bytes,
      prewarm: prewarm
    )
    // 同键重复插入（在途去重漏网 / 预取与画布同时到）：只替换，不叠加。
    // 画布产物比预热产物更可信（预热可能是上一次布局的键，见 invalidate 注释），
    // 已有预热条目被可见产物覆盖时以可见为准。
    if let old = entriesByKey[key] {
      removeEntry(old)
    }
    entriesByKey[key] = fresh
    appendToLRUTail(fresh)
    if prewarm {
      appendToPrewarmTail(fresh)
    }
    cachedTotalBytes += fresh.bytes
    evict(protecting: key)
    return true
  }

  /// 整表作废（外观档 / 色板变化时由宿主调用，见 TiebaFeedRowTextCanvas.invalidateCache）。
  /// **不在这里重烘** —— 调用点此刻的属性串可能还是旧色，重烘会把旧色位图存进新键。
  public func invalidate() {
    for entry in entriesByKey.values {
      entry.lruNext = nil
      entry.prewarmNext = nil
    }
    entriesByKey.removeAll(keepingCapacity: true)
    lruHead = nil
    lruTail = nil
    prewarmHead = nil
    prewarmTail = nil
    cachedTotalBytes = 0
    prewarmTotalBytes = 0
    prewarmEntryCount = 0
    // 在途预热任务无法逐个取消（epoch 恒 0）：清空去重表并推进代次，
    // 完成回调落地时凭代次丢弃，既不复占内存也不干扰新一轮预热。
    prewarmGeneration &+= 1
    prewarmInFlight.removeAll(keepingCapacity: true)
  }

  public func resetStatistics() {
    hits = 0
    misses = 0
  }

  #if DEBUG
  static func checkBitmapRelease() -> Bool {
    final class Probe {
      weak var node: Entry?
      init(_ node: Entry?) { self.node = node }
    }
    let store = TiebaFeedBitmapStore()
    let model = NSObject()
    guard let image = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
      bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage() else { return false }
    store.maxPrewarmEntries = 100
    func key(_ i: Int) -> TiebaFeedBitmapKey {
      .init(model: ObjectIdentifier(model), size: CGSize(width: CGFloat(i), height: 1),
        scale: 1, styleRaw: 0, paletteFingerprint: 0)
    }
    for count in [1, 2, 10, 100] {
      for mode in 0..<3 {
        for _ in 0..<20 {
          var nodes: [Probe] = []
          store.byteBudget = count * 4
          for i in 1...count {
            guard store.insert(image: image, key: key(i), bytes: 4, model: model,
              prewarm: mode == 1 || (mode == 2 && i.isMultiple(of: 2))) else { return false }
            nodes.append(Probe(store.entriesByKey[key(i)]))
          }
          guard nodes.count == count, nodes.allSatisfy({ $0.node != nil }) else { return false }
          weak var replaced = store.entriesByKey[key(1)]
          guard store.insert(image: image, key: key(1), bytes: 4, model: model), replaced == nil else { return false }
          nodes.append(Probe(store.entriesByKey[key(1)]))
          let before = store.evictions
          guard store.insert(image: image, key: key(count + 1), bytes: 4, model: model),
            store.evictions == before + 1, store.count == count else { return false }
          nodes.append(Probe(store.entriesByKey[key(count + 1)]))
          let generation = store.prewarmGeneration
          store.invalidate()
          guard nodes.allSatisfy({ $0.node == nil }), store.count == 0, store.totalBytes == 0 else { return false }
          store.prewarmInFlight.insert(key(1))
          _ = store.prewarmCompletions.enqueue(.init(key: key(1),
            result: .init(key: key(1), epoch: 0, image: image, bytes: 4),
            model: TiebaFeedBitmapModelToken(model), generation: generation))
          store.flushPrewarmCompletions()
          guard store.count == 0, store.prewarmInFlight.remove(key(1)) != nil else { return false }
        }
      }
    }
    return true
  }
  #endif

  // MARK: - 预取

  /// 预热一张行位图：**只进 Store，不 attach**（谁拥有 layer.contents 始终是画布）。
  ///
  /// 应在 UICollectionView 的 prefetchItemsAt（TiebaKindListView.prefetchItemsAt）旁边并行调用。
  /// job.epoch 必须是 0（纯预取、不发生取消，报告 §5.5）。
  func applyMemoryBudget() {
    let limit = effectiveBudget
    while cachedTotalBytes > limit, let victim = prewarmHead ?? lruHead {
      removeEntry(victim)
      evictions += 1
    }
  }

  public func prewarm(_ job: TiebaFeedBitmapJob, traits: UITraitCollection, model: AnyObject) {
    guard TiebaWorkBudget.allowsBitmap, job.epoch == 0,
      // 慢速跟手拖动期也允许小批量预烘（烘焙器自带可见 LIFO 绝对优先 + 高速甩动闸门），
      // 否则用户拇指拖动浏览时每一张新进入视口的卡片都必然缓存未命中，被迫在主线程现建 runs 并空窗 1–2 帧。
      // 同键去重：已在缓存 / 已在途的预热不再重复提交（列表预取回调会反复进来）。
      isCachedOrPending(job.key) == false,
      // 在途预热数量封顶：baker 预热队列只留 4 条，再多的提交只会被挤掉，白占回调。
      prewarmInFlight.count < maxPrewarmInFlight,
      totalBytes < effectiveBudget
    else { return }
    prewarmInFlight.insert(job.key)
    let key = job.key
    let generation = prewarmGeneration
    let token = TiebaFeedBitmapModelToken(model)
    let buffer = self.prewarmCompletions
    TiebaFeedBitmapBaker.shared.submit(
      job,
      traits: traits,
      epochProbe: { 0 }
    ) { [weak self] result in
      // 后台烘制线程：只把完成载荷追加进线程安全 buffer；同一批完成只在**第一条**
      // 时投递一次主线程 flush，避免每个预热项各排一个 Task @MainActor。
      let item = TiebaPrewarmCompletion(
        key: key, result: result, model: token, generation: generation
      )
      guard buffer.enqueue(item) else { return }
      Task { @MainActor [weak self] in
        self?.flushPrewarmCompletions()
      }
    }
  }

  /// 主线程：一次性提交上一批预热完成（清在途标记 + 进缓存，逐条保持原 insert 语义）。
  private func flushPrewarmCompletions() {
    let items = prewarmCompletions.drain()
    guard !items.isEmpty else { return }
    let generation = prewarmGeneration
    for item in items where item.generation == generation {
      prewarmInFlight.remove(item.key)
      if let result = item.result {
        insert(result, model: item.model.model)
      }
    }
  }

  // MARK: - 淘汰

  /// 把条目挂到两条 LRU 链尾（最近使用端）。
  private func appendToLRUTail(_ entry: Entry) {
    entry.lruPrev = lruTail
    entry.lruNext = nil
    if let tail = lruTail {
      tail.lruNext = entry
    } else {
      lruHead = entry
    }
    lruTail = entry
  }

  private func appendToPrewarmTail(_ entry: Entry) {
    entry.prewarmPrev = prewarmTail
    entry.prewarmNext = nil
    if let tail = prewarmTail {
      tail.prewarmNext = entry
    } else {
      prewarmHead = entry
    }
    prewarmTail = entry
    prewarmTotalBytes += entry.bytes
    prewarmEntryCount += 1
  }

  private func unlinkFromLRU(_ entry: Entry) {
    if let prev = entry.lruPrev {
      prev.lruNext = entry.lruNext
    } else if lruHead === entry {
      lruHead = entry.lruNext
    }
    if let next = entry.lruNext {
      next.lruPrev = entry.lruPrev
    } else if lruTail === entry {
      lruTail = entry.lruPrev
    }
    entry.lruPrev = nil
    entry.lruNext = nil
  }

  private func unlinkFromPrewarm(_ entry: Entry) {
    if let prev = entry.prewarmPrev {
      prev.prewarmNext = entry.prewarmNext
    } else if prewarmHead === entry {
      prewarmHead = entry.prewarmNext
    }
    if let next = entry.prewarmNext {
      next.prewarmPrev = entry.prewarmPrev
    } else if prewarmTail === entry {
      prewarmTail = entry.prewarmPrev
    }
    entry.prewarmPrev = nil
    entry.prewarmNext = nil
    prewarmTotalBytes -= entry.bytes
    prewarmEntryCount -= 1
  }

  /// 从表与两条链摘掉一条（O(1)），同步维护字节/条数计数。
  private func removeEntry(_ entry: Entry) {
    if entriesByKey[entry.key] === entry {
      entriesByKey.removeValue(forKey: entry.key)
    }
    unlinkFromLRU(entry)
    if entry.prewarm {
      unlinkFromPrewarm(entry)
    }
    cachedTotalBytes -= entry.bytes
  }

  /// 命中：移到全量 LRU 尾（预热条目同时移到预热子链尾）。O(1)。
  private func moveToMRUTail(_ entry: Entry) {
    if lruTail !== entry {
      unlinkFromLRU(entry)
      appendToLRUTail(entry)
    }
    if entry.prewarm, prewarmTail !== entry {
      unlinkFromPrewarm(entry)
      appendToPrewarmTail(entry)
    }
  }

  /// 均摊清扫：每 64 次插入扫一遍已释放模型的条目（不在每次 insert 的全表扫描）。
  private func sweepDeadEntries() {
    var dead: [Entry] = []
    for entry in entriesByKey.values where entry.model.value == nil {
      dead.append(entry)
    }
    for entry in dead {
      removeEntry(entry)
    }
  }

  /// 分层淘汰（P0-3）：**先淘汰预热档**（超自己的小预算/条数就清最久未用的预热），
  /// 再把总占用压回 byteBudget（整体 LRU 优先预热，绝不动刚存进来的这张）。
  /// 全流程只从链头取（O(1)/张），不再全表扫描找最旧。
  private func evict(protecting protectedKey: TiebaFeedBitmapKey) {
    insertionsSinceDeadSweep += 1
    if insertionsSinceDeadSweep >= 64 {
      insertionsSinceDeadSweep = 0
      sweepDeadEntries()
    }

    // 1. 预热档子预算 / 条数淘汰（保护刚存入的条目）。
    let prewarmCap = prewarmByteBudget
    while prewarmTotalBytes > prewarmCap || prewarmEntryCount > maxPrewarmEntries {
      guard let head = prewarmHead, head.key != protectedKey else { break }
      let dead = head.model.value == nil
      removeEntry(head)
      if !dead { evictions += 1 }
    }

    // 2. 总预算淘汰：先淘汰预热，再按整体 LRU 淘汰（绝不淘汰刚存入的条目）。
    let limit = effectiveBudget
    while cachedTotalBytes > limit, entriesByKey.count > 1 {
      guard let victim = oldestEvictable(protecting: protectedKey) else { break }
      let dead = victim.model.value == nil
      removeEntry(victim)
      if !dead { evictions += 1 }
    }
  }

  /// 最该淘汰的条目：优先预热子链头（跳过 protected），否则全量 LRU 头（跳过 protected）。
  private func oldestEvictable(protecting protectedKey: TiebaFeedBitmapKey) -> Entry? {
    // protected 是刚插入的条目（位于链尾），链头若就是它说明没有更旧的预热可退。
    if let head = prewarmHead, head.key != protectedKey {
      return head
    }
    var node = lruHead
    while let entry = node {
      if entry.key != protectedKey {
        return entry
      }
      node = entry.lruNext
    }
    return nil
  }
}
