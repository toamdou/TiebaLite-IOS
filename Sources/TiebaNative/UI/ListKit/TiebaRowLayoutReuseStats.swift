// 行列表布局「复用前缀」命中/失配计数（仅 DEBUG）
//
// 背景：perf P0-5 把 `invalidateAndRebuild()` 改成"只标强失效、不再清空 preparedInput"，
// 追加页时 TiebaRowListLayout 应吃到旧行高前缀（reuse > 0）。这份计数只回答一个问题：
// **逐页追加时前缀复用到底有没有命中**——原来清空 preparedInput 时 reuse 恒 0。
//
// 用法：
//   · 埋点在 TiebaRowListLayout.prepare() / applyFullRebuild（只读旁路，不改任何布局结果）；
//   · TiebaRowPageDriver 在首个拿到了非空统计的成功落地后打印一次（每实例一次），
//     打印即清零（takeSummary），多个 driver 不会重复播放同一批数据。
//
// 编译期：整份文件包在 `#if DEBUG` 里，Release 不参与编译 —— 布局路径零开销、
// 也不会把统计字符串塞进包体。并发：计数用 TiebaMutex 包住（进程级共享，当前全部读写
// 发生在主线程布局趟里；加锁是为了不依赖这个隐含前提，符合 Swift 6 严格并发）。

#if DEBUG
import Foundation

/// 行列表布局复用统计的唯一入口（enum 命名空间，不可实例化）。
enum TiebaRowLayoutReuseStats {
  /// 整表重建失配原因：取**第一个不成立**的纯追加判据（顺序与 applyFullRebuild 的 if 一致）。
  enum MissReason: String, CaseIterable, Sendable {
    /// 首次构建（没有上一版行高可复用）。
    case firstBuild = "first-build"
    /// 旧属性数与旧行高数组不一致（上下文不完整，按不可复用处理）。
    case attributeCountMismatch = "attr-count-mismatch"
    /// 不是纯追加（行数没增加或新行数更少）。
    case notAppend = "not-append"
    /// 行宽变了（旋转 / 分屏 / 尺寸类切换）。
    case widthChanged = "width-changed"
    /// 水平内缩变了。
    case insetChanged = "inset-changed"
    /// 页头高变了（页头换样式会让所有行 y 平移）。
    case headerChanged = "header-changed"
    /// 行宽/内缩/页头都相同，但旧行高与新行高前缀不一致（行内容变了）。
    case prefixMismatch = "prefix-mismatch"
  }

  private struct Counters {
    var fullRebuildHits = 0
    var fullRebuildMisses = 0
    var reusedRows = 0
    var preciseHits = 0
    var preciseFallbacks = 0
    var reasons: [MissReason: Int] = [:]

    var isEmpty: Bool {
      fullRebuildHits + fullRebuildMisses + preciseHits + preciseFallbacks == 0
    }
  }

  private static let counters = TiebaMutex(Counters())

  /// 整表重建一次：`reuse > 0` 记命中（并累计复用行数）；否则记失配 + 原因。
  static func recordFullRebuild(reuse: Int, missReason: MissReason?) {
    counters.withLock { counters in
      if reuse > 0 {
        counters.fullRebuildHits += 1
        counters.reusedRows += reuse
      } else {
        counters.fullRebuildMisses += 1
        if let missReason {
          counters.reasons[missReason, default: 0] += 1
        }
      }
    }
  }

  /// 行级精准重建成功一次（点名行高未变 / 局部重算尾部，未退化整表）。
  static func recordPreciseHit() {
    counters.withLock { counters in
      counters.preciseHits += 1
    }
  }

  /// 行级精准重建不成立、退化整表重建一次。
  static func recordPreciseFallback() {
    counters.withLock { counters in
      counters.preciseFallbacks += 1
    }
  }

  /// 取一份汇总并清零；一条重建都没记录过时返回 nil（不打印空表）。
  static func takeSummary() -> String? {
    counters.withLock { counters in
      guard !counters.isEmpty else { return nil }
      let reasons = MissReason.allCases.compactMap { reason -> String? in
        guard let count = counters.reasons[reason] else { return nil }
        return "\(reason.rawValue)=\(count)"
      }.joined(separator: ",")
      let summary = "prefix-hit=\(counters.fullRebuildHits) "
        + "miss=\(counters.fullRebuildMisses) "
        + "reused-rows=\(counters.reusedRows) "
        + "precise-hit=\(counters.preciseHits) "
        + "precise-fallback=\(counters.preciseFallbacks) "
        + "reasons={\(reasons)}"
      counters = Counters()
      return summary
    }
  }
}
#endif
