import CoreGraphics
import Foundation

/// 纯逻辑回归自检入口（Foundation-only，使用仓内自研 selfCheck 框架，不依赖 XCTest）。
@main
enum CoreLogicSelfCheckMain {
  static func main() {
    let suite = TiebaSelfCheckSuite(name: "CoreLogic")
    suite.test("北京时间跨日，前后台缓存沿用各自键格式") { check in
      let midnight = Date(timeIntervalSince1970: 16 * 3600)
      check.equal(TiebaSignReceipts.day(midnight.addingTimeInterval(-1)), "1970-01-01")
      check.equal(TiebaSignReceipts.day(midnight), "1970-01-02")
      check.equal(TiebaSignReceipts.day(midnight, compact: true), "1970102")
    }
    suite.test("签到缺失回执保留，未知吧及重复回执不计数") { check in
      var receipts = TiebaSignReceipts(["1", "2", "3", "1", "0", ""])
      check.isNil(receipts.accept(id: "2", code: ""))
      check.isNil(receipts.accept(id: "4", code: "0"))
      check.equal(receipts.accept(id: "1", code: "1101"), 1101)
      check.isNil(receipts.accept(id: "1", code: "0"))
      check.equal(receipts.accept(id: "3", code: "0"), 0)
      check.equal(receipts.pending, Set(["2"]))
    }
    suite.test("长图仅限高预览，横图按宽高比显示") { check in
      check.equal(TiebaMediaDimensions.previewHeight(width: 390, aspect: 0.1, long: false, viewport: 900), 260)
      check.equal(TiebaMediaDimensions.previewHeight(width: 390, aspect: 0, long: true, viewport: 500), 170)
      check.equal(TiebaMediaDimensions.previewHeight(width: 390, aspect: 2, long: false, viewport: 900), 195)
    }
    suite.test("同键页面晚到任务无权覆盖已提交的快照") { check in
      MainActor.assumeIsolated {
        var page = 0
        let old = TiebaPageBatch()
        let new = TiebaPageBatch()
        TiebaPageBatch.$current.withValue(old) { TiebaPageBatch.stage { page = 1 } }
        TiebaPageBatch.$current.withValue(new) { TiebaPageBatch.stage { page = 2 } }
        check.equal(page, 0)
        new.commit(ifCurrent: true)
        old.commit(ifCurrent: false)
        old.commit(ifCurrent: true)
        check.equal(page, 2)
      }
    }
    suite.test("GIF 同地址同长度首尾相同但中间内容改变时缓存分离") { check in
      var data = Data(repeating: 7, count: 128)
      let key = TiebaAnimationResourceKey(identity: "gif", bytes: data)
      let dict = [key: 1]
      check.equal(dict[TiebaAnimationResourceKey(identity: "gif", bytes: data)], 1)
      data[64] = 0
      check.isNil(dict[TiebaAnimationResourceKey(identity: "gif", bytes: data)])
    }
    suite.test("共享预热名额响应前台积压和降档") { check in
      check.equal(TiebaWorkAdmission.decide(blocked: true, reduced: false, visible: 0, active: 0), .policy)
      check.equal(TiebaWorkAdmission.decide(blocked: false, reduced: false, visible: 2, active: 0), .foreground)
      check.equal(TiebaWorkAdmission.decide(blocked: false, reduced: true, visible: 0, active: 1), .capacity)
      check.equal(TiebaWorkAdmission.decide(blocked: false, reduced: false, visible: 0, active: 2), .admitted)
      check.equal(TiebaWorkAdmission.decide(blocked: false, reduced: false, visible: 0, active: 3), .capacity)
    }
    runMediaSize(suite)
    suite.test("通边图按目标屏幕像素和所选 CDN 版本判断") { check in
      func fits(_ width: Double, _ path: String = "photo.jpg", scale: Double = 3) -> Bool {
        TiebaMediaDimensions.covers(width: width, points: 390, scale: scale, url: "https://example.org/" + path)
      }
      check.expect(!fits(500) && !fits(780) && fits(1170))
      check.expect(fits(780, scale: 2) && !fits(0) && !fits(.nan))
      check.expect(!fits(1170, "a.jpg?w=640") && !fits(1170, "a.GIF?x=1"))
    }
    runURLQueryValue(suite)
    runEmoji(suite)
    runTransliteration(suite)
    runAdaptiveThrottle(suite)
    runPersistentHash(suite)
    runLRUCache(suite)
    runO1LRUCache(suite)
    runVisibilityPolicy(suite)
    suite.test("X13 自动播放跨越启动和暂停边界，反向滚动保留滞回") { check in
      let samples: [CGFloat] = [0, 0.01, 0.2, 0.5, 0.51, 0.5, 0.2, 0.19, 0, 0.19, 0.2, 0.5, 0.51]
      let expected: [TiebaMediaVisibilityPolicy.Action] = [.release, .staticOnly, .prepare, .prepare,
        .play, .play, .play, .staticOnly, .release, .staticOnly, .prepare, .prepare, .play]
      var state = TiebaMediaVisibilityPolicy.Action.release
      for (sample, next) in zip(samples, expected) {
        state = TiebaMediaVisibilityPolicy.action(for: sample, previous: state)
        check.equal(state, next)
      }
    }
    runThermalPolicy(suite)
    runMemoryBudget(suite)
    suite.test("MetricKit 只汇总不重叠的时间窗，缺失值不填零") { check in
      var windows = TiebaMetricWindows()
      for (start, end) in [(0, 2), (2, 6), (4, 8)] {
        windows.insert(.init(start: Date(timeIntervalSince1970: Double(start)),
          end: Date(timeIntervalSince1970: Double(end)), version: "1", mixedVersions: false,
          cpuSeconds: 2, gpuSeconds: nil, peakBytes: nil, hitchRatio: nil, hitchUnit: nil))
        if end == 6 { check.equal(windows.cumulativeSeconds(\.cpuSeconds), 4) }
      }
      check.expect(windows.cumulativeSeconds(\.cpuSeconds) == nil)
      check.expect(windows.cumulativeSeconds(\.gpuSeconds) == nil)
    }
    suite.test("MetricKit 重复窗口去重，峰值不相加，缺测与零分开") { check in
      var windows = TiebaMetricWindows()
      for i in [0, 1, 0] {
        windows.insert(.init(start: Date(timeIntervalSince1970: Double(i)),
          end: Date(timeIntervalSince1970: Double(i + 1)), version: "1", mixedVersions: false,
          cpuSeconds: i == 0 ? nil : 0, gpuSeconds: nil, peakBytes: i == 0 ? 100 : 130,
          hitchRatio: nil, hitchUnit: nil))
      }
      check.equal(windows.samples.count, 2)
      check.equal(windows.maximumPeakBytes, 130)
      check.expect(windows.samples.first?.cpuSeconds == nil)
      check.equal(windows.samples.last?.cpuSeconds, 0)
    }
    suite.test("长文插入前文后按 UTF-16 恢复原句") { check in
      let match = TiebaReadingPosition.locate(text: "旧\n😀原句", character: 4, block: 0,
        count: 1, source: { _ in "新增\n旧\n😀原句" })
      check.equal(match, .init(block: 0, character: 7, approximate: false))
    }
    suite.test("重复段落优先选邻近块") { check in
      let match = TiebaReadingPosition.locate(text: "原句", character: 1, block: 2,
        count: 3, source: { ["原句", "原句", "其他"][$0] })
      check.equal(match, .init(block: 1, character: 1, approximate: false))
    }
    suite.test("原段删除回到邻段，无正文时不恢复") { check in
      let match = TiebaReadingPosition.locate(text: "甲\n乙\n丙", character: 2, block: 0,
        count: 1, source: { _ in "甲\n丙" })
      check.equal(match, .init(block: 0, character: 2, approximate: true))
      check.isNil(TiebaReadingPosition.locate(text: "甲", character: 0, block: 0,
        count: 0, source: { _ in nil }))
    }
    runQuickTap(suite)
    exit(suite.finish())
  }

  private static func runMediaSize(_ suite: TiebaSelfCheckSuite) {
    suite.test("媒体尺寸只有宽高同时有效才成立") { check in
      for invalid in [0.0, -1, .nan, .infinity, 100_001] {
        for size in [
          TiebaMediaDimensions.validated(invalid, 900),
          TiebaMediaDimensions.validated(900, invalid),
        ] {
          check.equal(size.width, 0)
          check.equal(size.height, 0)
        }
      }
      let square = TiebaMediaDimensions.validated(300, 300)
      check.equal(square.width, 300)
      check.equal(square.height, 300)
      let long = TiebaMediaDimensions.validated(1080, 5400)
      check.equal(long.height / long.width, 5)
    }
  }

  // MARK: - URL 查询值转义集合

  private static func runURLQueryValue(_ suite: TiebaSelfCheckSuite) {
    suite.test("URL 查询值转义集合排除分隔符") { check in
      let allowed = CharacterSet.tiebaURLQueryValueAllowed
      check.expect(!allowed.contains(":"))
      check.expect(!allowed.contains("#"))
      check.expect(!allowed.contains("["))
      check.expect(!allowed.contains("]"))
      check.expect(!allowed.contains("@"))
      check.expect(!allowed.contains("&"))
      check.expect(!allowed.contains("="))
      check.expect(allowed.contains("a"))
      // urlQueryAllowed 不含 CJK（必须百分号编码），这是有意的基线。
      check.expect(!allowed.contains("中"))
    }
  }

  // MARK: - Emoji 判定

  private static func runEmoji(_ suite: TiebaSelfCheckSuite) {
    suite.test("单个 Emoji 判定") { check in
      check.expect("😀".isSingleEmoji)
      check.expect(!"a😀".isSingleEmoji)
      check.expect(!"ab".isSingleEmoji)
    }

    suite.test("Emoji 包含判定与变体选择符剥离") { check in
      check.expect("a😀b".containsEmoji)
      check.expect(!"abc".containsEmoji)
      // strippedEmoji 只负责去掉变体选择符 U+FE0F（其余组合交由 emojis 枚举）。
      check.equal("❤️".strippedEmoji, "❤")
    }
  }

  // MARK: - 转写/搜索折叠

  private static func runTransliteration(_ suite: TiebaSelfCheckSuite) {
    suite.test("转写 stripped") { check in
      check.equal(TiebaTransliteration.stripped("café"), "cafe")
      check.equal(TiebaTransliteration.stripped("hello"), "hello")
    }

    suite.test("搜索折叠转小写并去除重音") { check in
      check.equal(TiebaTransliteration.searchFolded("Tieba"), "tieba")
      check.equal(TiebaTransliteration.searchFolded("Café"), "cafe")
    }
  }

  // MARK: - 自适应节流

  private static func runAdaptiveThrottle(_ suite: TiebaSelfCheckSuite) {
    suite.test("自适应节流首次放行随后节流") { check in
      var throttle = TiebaAdaptiveThrottle(
        minInterval: 0.1, intervalIncrement: 0.05, maxInterval: 0.3)
      check.expect(throttle.shouldPass(now: 0))
      check.expect(!throttle.shouldPass(now: 0.05))
      check.expect(throttle.shouldPass(now: 0.2))
    }

    suite.test("自适应节流非活跃状态使用最大间隔") { check in
      var throttle = TiebaAdaptiveThrottle(
        minInterval: 0.1, intervalIncrement: 0.05, maxInterval: 0.3)
      check.expect(throttle.shouldPass(now: 0))
      check.expect(!throttle.shouldPass(now: 0.2, inactive: true))
      check.expect(throttle.shouldPass(now: 0.31, inactive: true))
    }
  }

  // MARK: - 稳定字符串哈希

  private static func runPersistentHash(_ suite: TiebaSelfCheckSuite) {
    suite.test("稳定字符串哈希同值一致且可区分") { check in
      check.equal("hello".persistentHashValue, "hello".persistentHashValue)
      check.notEqual("hello".persistentHashValue, "hellp".persistentHashValue)
      check.notEqual("".persistentHashValue, "a".persistentHashValue)
    }
  }

  // MARK: - 通用 LRU 缓存

  private static func runLRUCache(_ suite: TiebaSelfCheckSuite) {
    suite.test("LRU 淘汰最久未使用项") { check in
      var cache = TiebaLRUCache<String, Int>(maxEntries: 2)
      cache.insert(1, forKey: "a")
      cache.insert(2, forKey: "b")
      // 访问 a 后 b 变成最久未使用；再写入 c 应淘汰 b。
      check.equal(cache.value(forKey: "a"), 1)
      cache.insert(3, forKey: "c")
      check.equal(cache.count, 2)
      check.isNil(cache.peek("b"))
      check.equal(cache.peek("a"), 1)
      check.equal(cache.peek("c"), 3)
      check.equal(cache.order, ["a", "c"])
    }

    suite.test("LRU 覆盖写入刷新顺序") { check in
      var cache = TiebaLRUCache<String, Int>(maxEntries: 2)
      cache.insert(1, forKey: "a")
      cache.insert(2, forKey: "b")
      cache.insert(10, forKey: "a")
      cache.insert(3, forKey: "c")
      check.isNil(cache.peek("b"))
      check.equal(cache.peek("a"), 10)
      check.equal(cache.order, ["a", "c"])
    }

    suite.test("LRU 更新已有项保持顺序且未命中为 no-op") { check in
      var cache = TiebaLRUCache<String, Int>(maxEntries: 2)
      cache.insert(1, forKey: "a")
      cache.insert(2, forKey: "b")
      check.expect(cache.updateExisting(forKey: "a") { $0 += 4 })
      check.equal(cache.peek("a"), 5)
      check.equal(cache.order, ["a", "b"])
      check.expect(!cache.updateExisting(forKey: "missing") { $0 += 1 })
      check.equal(cache.count, 2)
    }

    suite.test("LRU 按条件删除保持存储与顺序一致") { check in
      var cache = TiebaLRUCache<String, Int>(maxEntries: 4)
      cache.insert(1, forKey: "uid1/a")
      cache.insert(2, forKey: "uid1/b")
      cache.insert(3, forKey: "uid2/a")
      cache.removeEntries { $0.hasPrefix("uid1/") }
      check.equal(cache.count, 1)
      check.equal(cache.order, ["uid2/a"])
      check.isNil(cache.peek("uid1/a"))
      cache.removeAll()
      check.expect(cache.isEmpty)
      check.expect(cache.order.isEmpty)
    }

    suite.test("LRU 容量至少为 1") { check in
      var cache = TiebaLRUCache<String, Int>(maxEntries: 0)
      check.equal(cache.maxEntries, 1)
      cache.insert(1, forKey: "a")
      cache.insert(2, forKey: "b")
      check.equal(cache.order, ["b"])
      check.isNil(cache.peek("a"))
    }
  }

  // MARK: - O(1) 高频 LRU（行/页缓存核心）

  private static func runO1LRUCache(_ suite: TiebaSelfCheckSuite) {
    suite.test("O(1) LRU 读写刷新与淘汰均摊 O(1)") { check in
      let cache = TiebaO1LRUCache<String, Int>(maxCount: 2)
      _ = cache.insert(1, forKey: "a")
      _ = cache.insert(2, forKey: "b")
      check.equal(cache.value(forKey: "a"), 1)
      let displaced = cache.insert(3, forKey: "c")
      check.equal(displaced.map(\.key), ["b"])
      check.equal(cache.peek("b"), nil)
      check.equal(cache.peek("a"), 1)
      check.equal(cache.peek("c"), 3)
      check.equal(cache.count, 2)
    }

    suite.test("O(1) LRU pin 保护在显条目且允许暂时超限") { check in
      let cache = TiebaO1LRUCache<String, Int>(maxCount: 2)
      cache.pin("visible")
      _ = cache.insert(10, forKey: "visible")
      _ = cache.insert(20, forKey: "old1")
      _ = cache.insert(30, forKey: "old2")
      check.equal(cache.pinnedCount, 1)
      check.expect(cache.isPinned("visible"))
      check.equal(cache.peek("visible"), 10)
      check.equal(cache.peek("old1"), nil)
      check.equal(cache.peek("old2"), 30)
      // unpin 后回到 MRU 端，再超限才会被淘汰。
      cache.unpin("visible")
      let evicted = cache.insert(40, forKey: "new")
      check.equal(evicted.map(\.key), ["old2"])
      check.equal(cache.peek("visible"), 10)
    }

    suite.test("O(1) LRU 支持成本预算、覆盖返回值与保留 pin 清空") { check in
      let cache = TiebaO1LRUCache<String, Int>(maxCount: 10, maxCost: 5)
      _ = cache.insert(1, forKey: "a", cost: 3)
      let overwritten = cache.insert(2, forKey: "a", cost: 2)
      check.equal(overwritten.map(\.key), ["a"])
      check.equal(overwritten.map(\.value), [1])
      _ = cache.insert(3, forKey: "b", cost: 3)
      check.equal(cache.totalCost, 5)
      check.equal(cache.peek("a"), 2)
      check.equal(cache.peek("b"), 3)
      cache.pin("a")
      let kept = cache.removeAll(keepingPins: true)
      check.equal(kept.count, 2)
      check.expect(cache.isEmpty)
      check.expect(cache.isPinned("a"))
      _ = cache.insert(9, forKey: "a")
      check.equal(cache.peek("a"), 9)
      check.equal(cache.pinnedCount, 1)
    }

    suite.test("O(1) LRU setPinnedKeys 批量换窗与裁剪") { check in
      let cache = TiebaO1LRUCache<Int, String>(maxCount: 4)
      for i in 0..<4 { _ = cache.insert("v\(i)", forKey: i) }
      cache.setPinnedKeys([0, 1])
      let evicted = cache.trim(toCount: 1)
      check.equal(evicted.map(\.key).sorted(), [2, 3])
      check.equal(cache.count, 2)
      check.equal(cache.peek(0), "v0")
      check.equal(cache.peek(1), "v1")
      cache.setPinnedKeys([2])
      check.equal(cache.pinnedCount, 0)
    }
  }

  // MARK: - 媒体真实可见比例与滞回

  private static func runVisibilityPolicy(_ suite: TiebaSelfCheckSuite) {
    suite.test("媒体可见比例按真实比例分档") { check in
      check.equal(TiebaMediaVisibilityPolicy.action(for: 0, previous: .release), .release)
      check.equal(TiebaMediaVisibilityPolicy.action(for: 0.005, previous: .release), .release)
      check.equal(TiebaMediaVisibilityPolicy.action(for: 0.1, previous: .release), .staticOnly)
      check.equal(TiebaMediaVisibilityPolicy.action(for: 0.2, previous: .release), .prepare)
      check.equal(TiebaMediaVisibilityPolicy.action(for: 0.5, previous: .release), .prepare)
      check.equal(TiebaMediaVisibilityPolicy.action(for: 0.51, previous: .release), .play)
      check.equal(TiebaMediaVisibilityPolicy.action(for: -CGFloat.infinity, previous: .play), .release)
    }

    suite.test("媒体可见比例滞回：播放中 20%~50% 维持播放") { check in
      check.equal(TiebaMediaVisibilityPolicy.action(for: 0.35, previous: .play), .play)
      check.equal(TiebaMediaVisibilityPolicy.action(for: 0.2, previous: .play), .play)
      check.equal(TiebaMediaVisibilityPolicy.action(for: 0.19, previous: .play), .staticOnly)
      check.equal(TiebaMediaVisibilityPolicy.action(for: 0.3, previous: .staticOnly), .prepare)
    }
  }

  // MARK: - 热状态分级与滞回

  private static func runThermalPolicy(_ suite: TiebaSelfCheckSuite) {
    suite.test("热状态在长时间稳定后突变，重复通知不重置等待，抖动重新计时") { check in
      var state = TiebaThermalObservation(initial: .nominal)
      check.equal(state.update(.serious, at: 1000), .nominal)
      check.equal(state.update(.serious, at: 1001), .nominal)
      check.equal(state.update(.serious, at: 1002), .serious)
      check.equal(state.update(.nominal, at: 2000), .serious)
      check.equal(state.update(.serious, at: 2008), .serious)
      check.equal(state.update(.nominal, at: 2009), .serious)
      check.equal(state.update(.nominal, at: 2018), .serious)
      check.equal(state.update(.nominal, at: 2019), .nominal)
      check.equal(state.update(.critical, at: 2020), .critical)
    }
    suite.test("热状态滞回：serious 需持续、critical 立即、恢复需持续") { check in
      let engaged = TiebaThermalPolicy.transition(
        from: .nominal, observed: .serious, now: 1.0, lastChangeAt: 0)
      check.equal(engaged.level, .nominal)
      check.expect(!engaged.changed)
      let afterDelay = TiebaThermalPolicy.transition(
        from: .nominal, observed: .serious, now: 2.0, lastChangeAt: 0)
      check.equal(afterDelay.level, .serious)
      check.expect(afterDelay.changed)
      let recoveredEarly = TiebaThermalPolicy.transition(
        from: .serious, observed: .nominal, now: 5.0, lastChangeAt: 2.0)
      check.equal(recoveredEarly.level, .serious)
      let recovered = TiebaThermalPolicy.transition(
        from: .serious, observed: .nominal, now: 12.0, lastChangeAt: 2.0)
      check.equal(recovered.level, .nominal)
      let critical = TiebaThermalPolicy.transition(
        from: .nominal, observed: .critical, now: 0.1, lastChangeAt: 0)
      check.equal(critical.level, .critical)
    }

    suite.test("热状态动作表：用户请求始终正常、严重热态暂停非关键任务") { check in
      let nominal = TiebaThermalPolicy.actions(for: .nominal)
      check.equal(nominal.userInitiatedRequest, .normal)
      check.equal(nominal.imagePrefetch, .normal)
      let serious = TiebaThermalPolicy.actions(for: .serious, lowPowerMode: true)
      check.equal(serious.userInitiatedRequest, .normal)
      check.equal(serious.imagePrefetch, .paused)
      check.equal(serious.videoAutoplay, .paused)
      check.equal(serious.skeletonShimmer, .paused)
      let fair = TiebaThermalPolicy.actions(for: .fair)
      check.equal(fair.imagePrefetch, .reduced)
      check.equal(fair.threadPreheat, .reduced)
      check.equal(fair.userInitiatedRequest, .normal)
    }
  }

  // MARK: - 动态内存预算

  private static func runMemoryBudget(_ suite: TiebaSelfCheckSuite) {
    suite.test("预算响应阅读、图片、后台、高分辨率与可见行数") { check in
      func budget(_ scene: TiebaMemoryBudget.Scene, pixels: Int = 0, rows: Int = 0) -> TiebaMemoryBudget {
        TiebaMemoryBudget.compute(physicalMemoryBytes: 4 * 1024 * 1024 * 1024,
          processorCount: 6, thermal: .nominal, scene: scene, screenPixels: pixels, visibleContentCount: rows)
      }
      let list = budget(.list)
      check.expect(budget(.background).staticImageBytes < budget(.reading).staticImageBytes)
      check.expect(budget(.reading).staticImageBytes < list.staticImageBytes)
      check.expect(budget(.photoViewer).staticImageBytes >= list.staticImageBytes)
      check.expect(budget(.list, pixels: 3_000_001).feedBitmapBytes < list.feedBitmapBytes)
      check.expect(budget(.list, rows: 20).layoutModelBytes > list.layoutModelBytes)
    }
    suite.test("设备内存档按物理内存与核数取较小档") { check in
      check.equal(TiebaMemoryBudget.tier(physicalMemoryBytes: 2 * 1024 * 1024 * 1024, processorCount: 8), .low)
      check.equal(TiebaMemoryBudget.tier(physicalMemoryBytes: 4 * 1024 * 1024 * 1024, processorCount: 6), .mid)
      check.equal(TiebaMemoryBudget.tier(physicalMemoryBytes: 8 * 1024 * 1024 * 1024, processorCount: 8), .high)
      check.equal(TiebaMemoryBudget.tier(physicalMemoryBytes: 8 * 1024 * 1024 * 1024, processorCount: 4), .low)
    }

    suite.test("内存预算初始档与审计一致并按热态/压力收缩") { check in
      let low = TiebaMemoryBudget.compute(
        physicalMemoryBytes: 2 * 1024 * 1024 * 1024, processorCount: 4, thermal: .nominal)
      check.equal(low.staticImageBytes, TiebaMemoryBudget.mib(32))
      check.equal(low.gifFrameBytes, TiebaMemoryBudget.mib(12))
      check.equal(low.feedBitmapBytes, TiebaMemoryBudget.mib(8))
      check.equal(low.rawPageCacheBytes, TiebaMemoryBudget.mib(4))
      let high = TiebaMemoryBudget.compute(
        physicalMemoryBytes: 8 * 1024 * 1024 * 1024, processorCount: 8, thermal: .nominal)
      check.equal(high.staticImageBytes, TiebaMemoryBudget.mib(80))
      check.equal(high.gifFrameBytes, TiebaMemoryBudget.mib(32))
      let constrained = TiebaMemoryBudget.compute(
        physicalMemoryBytes: 8 * 1024 * 1024 * 1024, processorCount: 8,
        thermal: .critical, memoryPressure: true, lowPowerMode: true)
      check.expect(constrained.staticImageBytes < high.staticImageBytes)
      check.expect(constrained.staticImageBytes >= TiebaMemoryBudget.mib(8))
      check.expect(constrained.pressureFactor >= 0.25)
    }
  }

  // MARK: - 轻量单击判定

  private static func runQuickTap(_ suite: TiebaSelfCheckSuite) {
    suite.test("轻量单击在时间与位移阈值内触发") { check in
      var policy = TiebaQuickTapPolicy()
      check.equal(policy.began(at: CGPoint(x: 10, y: 10), time: 1.0), .pending)
      check.equal(policy.moved(to: CGPoint(x: 16, y: 17)), .pending)
      check.equal(policy.ended(at: CGPoint(x: 16, y: 17), time: 1.15), .fire)
      check.expect(!policy.isTracking)
    }

    suite.test("轻量单击拒绝长按与位移") { check in
      var hold = TiebaQuickTapPolicy()
      _ = hold.began(at: .zero, time: 1.0)
      check.equal(hold.ended(at: .zero, time: 1.151), .fail)

      var move = TiebaQuickTapPolicy()
      _ = move.began(at: .zero, time: 1.0)
      check.equal(move.moved(to: CGPoint(x: 11, y: 0)), .fail)
      check.equal(move.ended(at: .zero, time: 1.05), .fail)
    }

    suite.test("即使回调漏报抬手位移仍拒绝触发") { check in
      var policy = TiebaQuickTapPolicy()
      _ = policy.began(at: .zero, time: 0)
      check.equal(policy.ended(at: CGPoint(x: 12, y: 0), time: 0.05), .fail)
    }

    suite.test("轻量单击取消与重置停止跟踪") { check in
      var policy = TiebaQuickTapPolicy()
      check.equal(policy.ended(at: .zero, time: 0), .fail)
      _ = policy.began(at: .zero, time: 0)
      check.equal(policy.cancelled(), .fail)
      check.expect(!policy.isTracking)
      _ = policy.began(at: .zero, time: 0)
      _ = policy.began(at: .zero, time: 0)
      policy.reset()
      check.expect(!policy.isTracking)
      check.equal(policy.moved(to: CGPoint(x: 100, y: 100)), .pending)
      check.equal(policy.cancelled(), .pending)
    }
  }
}
