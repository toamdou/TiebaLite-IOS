// 行列表布局（拉取式）：几何由宿主现取，数据变化只需 invalidateLayout()。
//
// 组合布局的 .custom 组帧是**构建期快照**，行数/行高一变就只能整只换布局对象
//（= 整页属性重建 + 可见 cell 全量重配，且正好落在"滚到底加载下一页"那一刻）。
// 拉取式只在可见区间上取属性，追加时前缀行的属性原样留用——每加载一页只花
// "新增行"的代价。做法与 IGListCollectionViewLayout 同源（按需给尺寸，不做快照）。

import UIKit

/// 布局输入：单一 section；行左缘 = horizontalInset、宽 = itemWidth、高 = heights[i]；
/// 页头在内容顶、页脚在最后一行之后，两者都随内容滚走（不吸附）且**与行同列**
///（左缘 = horizontalInset、宽 = itemWidth；页头高按同一宽度测量）。
struct TiebaRowListLayoutInput: Equatable {
  var heights: [CGFloat] = []
  var itemWidth: CGFloat = 0
  var horizontalInset: CGFloat = 0
  var containerWidth: CGFloat = 0
  var headerHeight: CGFloat = 0
  var footerHeight: CGFloat = 0

  /// 无内容（行数为 0 且无页头/页脚，或宽度未就位）= 不挂页头页脚（与旧组合布局的空 section 同口径）。
  var isEmpty: Bool {
    (heights.isEmpty && headerHeight <= 0 && footerHeight <= 0)
      || itemWidth <= 0 || containerWidth <= 0
  }
}

/// 拉取式布局。几何来源是闭包（宿主现取）而非快照：UIKit 在取属性前必先
/// `prepare()`，所以行数刚变、快照还没 apply 完时读到的也是新行数，不会出现
/// "属性比数据源少一行"（旧组合布局的 section provider 靠的也是同一时序）。
final class TiebaRowListLayout: UICollectionViewLayout {
  /// 几何来源。宿主用 `[weak self]` 闭包赋值，避免布局 → 宿主成环。
  var geometryProvider: (() -> TiebaRowListLayoutInput)?

  /// 属性缓存（下标 = 行号）：只在 prepare 里建，滚动路径不再分配。
  private var itemAttributes: [UICollectionViewLayoutAttributes] = []
  private var headerAttributes: UICollectionViewLayoutAttributes?
  private var footerAttributes: UICollectionViewLayoutAttributes?
  /// 最后一行之后的 y（= 页脚位置）；追加时它同时是"已建属性的前缀高之和"。
  private var itemsBottom: CGFloat = 0
  /// prepare 用过的输入：等值时直接返回（页脚/主题变更会重复失效）。
  private var preparedInput = TiebaRowListLayoutInput()
  /// 强失效标志：为 true 时下一趟 `prepare()` 无视"输入等值"短路、必定重建。
  /// 只清标志不丢 `preparedInput`，这样重建仍能吃到旧行高前缀（见 invalidateAndRebuild）。
  private var needsRebuild = false
  /// 行级失效上下文里点名的行（= `UICollectionViewLayoutInvalidationContext
  /// .invalidatedItemIndexPaths`，由 `invalidateLayout(with:)` 收集）。`prepare()` 消费
  /// 一次即清空；空集合 = 走整表重建路径（与原行为一致）。
  private var pendingInvalidatedItems: Set<IndexPath> = []
  /// 只重建页脚（触底加载当帧出现 spinner）：不重算行属性。
  private var footerNeedsRebuild = false

  /// 强失效：下一次布局趟的 `prepare()` 必然重建（即使几何与上次逐位相同）。
  ///
  /// 与裸 `invalidateLayout()` 的区别只在"几何恰好没变"这一种情形：那时裸失效会被
  /// `guard input != preparedInput` 短路、留下按旧行数建的属性。`needsRebuild` 让重建
  /// 一定发生。不直接调 prepare()——UIKit 在取属性前必调它，自己提前调只会在数据源
  /// 尚未稳定的窗口里读行数。
  ///
  /// [perf P0-5] **不再清空 `preparedInput`**：清空会让 `prepare()` 丢掉"上一版行高"
  /// 这个前缀复用依据，追加页时纯追加判据永远不成立（reuse 恒 0 = 0..<N 全量重建，
  /// 正好落在"滚到底加载下一页"那一刻）。现在强失效只标记"下一趟必须重建"：重建时
  /// 仍先按"旧行高前缀 + 新尾部"判纯追加，追加页只给新增行造属性；行宽/内缩/页头高变化
  /// 或任一前缀行行高变化时判据不成立，自动退回全量重建——与改动前语义一致。
  func invalidateAndRebuild() {
    needsRebuild = true
    invalidateLayout()
  }

  /// 仅页脚高度变化（.more ↔ .loading/.retry/.none）：下一次 prepare 只更新页脚属性与
  /// contentSize，行属性原地保留，供滚动中即时显示加载动画。
  func invalidateFooter() {
    footerNeedsRebuild = true
    invalidateLayout()
  }

  /// 行级（精准）失效：UIKit 把「只点名了部分行」的上下文交给布局时，收集点名行，
  /// 由 `prepare()` 做"点名行变高 → 其后行顺移"的局部重建（见 applyPreciseRebuild）。
  ///
  /// 整表失效（reloadData / 行数变化 / 无上下文的 `invalidateLayout()`）覆盖所有行，
  /// 点名集合作废——避免上一批行级请求泄漏到下一次整表重建。
  /// 默认实现会把上下文转给 collection view 触发下一布局趟，故必须 `super`。
  override func invalidateLayout(with context: UICollectionViewLayoutInvalidationContext) {
    if context.invalidateEverything || context.invalidateDataSourceCounts {
      pendingInvalidatedItems.removeAll()
      footerNeedsRebuild = false
    } else if let items = context.invalidatedItemIndexPaths, !items.isEmpty {
      pendingInvalidatedItems.formUnion(items)
    }
    super.invalidateLayout(with: context)
  }

  override func prepare() {
    super.prepare()
    let input = geometryProvider?() ?? TiebaRowListLayoutInput()
    let forceRebuild = needsRebuild
    let footerOnly = footerNeedsRebuild
    footerNeedsRebuild = false
    // 点名集合是一次性的：这一趟要么用掉，要么降级整表重建后作废。
    let pendingItems = pendingInvalidatedItems
    pendingInvalidatedItems.removeAll()
    needsRebuild = false
    if footerOnly, !forceRebuild, pendingItems.isEmpty,
       !preparedInput.isEmpty,
       itemAttributes.count == input.heights.count,
       input.heights == preparedInput.heights,
       input.itemWidth == preparedInput.itemWidth,
       input.horizontalInset == preparedInput.horizontalInset,
       input.containerWidth == preparedInput.containerWidth,
       input.headerHeight == preparedInput.headerHeight
    {
      preparedInput = input
      rebuildSupplementaryViews(input: input)
      return
    }
    if forceRebuild || pendingItems.isEmpty {
      applyFullRebuild(input: input, forceRebuild: forceRebuild)
    } else if !applyPreciseRebuild(input: input, pendingItems: pendingItems) {
      // 条件不成立（行数/行宽变了、点名外的行高也变了…）：退化为整表重建。
      // 宁可多算一遍，也不能让后续行沿用旧 y 造成错位。
      #if DEBUG
      TiebaRowLayoutReuseStats.recordPreciseFallback()
      #endif
      applyFullRebuild(input: input, forceRebuild: false)
    } else {
      #if DEBUG
      TiebaRowLayoutReuseStats.recordPreciseHit()
      #endif
    }
  }

  /// 整表重建：纯追加时吃旧行高前缀，否则 0..<count 全建。语义与改造前逐位一致。
  private func applyFullRebuild(input: TiebaRowListLayoutInput, forceRebuild: Bool) {
    guard forceRebuild || input != preparedInput else { return }
    let previous = preparedInput
    preparedInput = input

    guard !input.isEmpty else {
      itemAttributes = []
      itemsBottom = 0
      headerAttributes = nil
      footerAttributes = nil
      return
    }
    let heights = input.heights
    let count = heights.count
    // 只改页脚/容器宽（行高、行宽、缩进、页头高逐位未变）：结构属性仍可整段留用，
    // 只重建 supplementary 与 contentSize（.more ↔ .loading 不再 O(N) 造属性）。
    if !forceRebuild,
      !previous.isEmpty,
      itemAttributes.count == count,
      previous.heights == heights,
      previous.itemWidth == input.itemWidth,
      previous.horizontalInset == input.horizontalInset,
      previous.headerHeight == input.headerHeight
    {
      rebuildSupplementaryViews(input: input)
      return
    }
    // 纯追加（行宽/内缩/页头高不变 且 旧行高逐位未变）：前缀行的属性对象留用，
    // 只给新增尾部造属性——这是相对"整页重建"省下的那一笔。
    let reuse: Int
    if itemAttributes.count == previous.heights.count,
       previous.heights.count < count,
       previous.itemWidth == input.itemWidth,
       previous.horizontalInset == input.horizontalInset,
       previous.headerHeight == input.headerHeight,
       Self.isPrefix(previous.heights, of: heights) {
      reuse = previous.heights.count
    } else {
      reuse = 0
    }
    #if DEBUG
    // 只读旁路：记录这一趟整表重建是否吃到前缀（以及失配原因），不影响下面的重建逻辑。
    TiebaRowLayoutReuseStats.recordFullRebuild(
      reuse: reuse,
      missReason: reuse == 0
        ? Self.prefixMissReason(previous: previous, input: input, attributeCount: itemAttributes.count)
        : nil
    )
    #endif
    if reuse == 0 {
      itemAttributes = []
      itemsBottom = input.headerHeight
    }
    itemAttributes.reserveCapacity(count)
    var y = itemsBottom
    for index in reuse..<count {
      itemAttributes.append(makeItemAttributes(index: index, y: y, input: input))
      y += heights[index]
    }
    itemsBottom = y
    rebuildSupplementaryViews(input: input)
  }

  /// 行级精准重建：只有**被点名的行**行高可能变化，其余行高逐位未变。
  ///
  /// 行宽/内缩/页头高不变时前缀行的 frame 不受影响，原属性对象沿用；点名行变高会
  /// 平移它后面的每一行（行 y 是连续累加的），所以从**首个点名且变高的行**起把尾部
  /// 整段重算——不是整表，但也不会让后面的行顶着旧 y 错位。
  ///
  /// - Returns: false = 精确路径不成立（行数/行宽/页头变了、点名外的行高也变了），
  ///   由调用方退化整表重建。
  private func applyPreciseRebuild(
    input: TiebaRowListLayoutInput,
    pendingItems: Set<IndexPath>
  ) -> Bool {
    let previous = preparedInput
    guard !input.isEmpty,
          !previous.isEmpty,
          input.heights.count == previous.heights.count,
          itemAttributes.count == previous.heights.count,
          input.itemWidth == previous.itemWidth,
          input.horizontalInset == previous.horizontalInset,
          input.headerHeight == previous.headerHeight
    else { return false }
    // 没被点名的行高变了 = 失效上下文不完整（点名漏了行）：沿用会错位，必须整表重建。
    var firstAffected = Int.max
    for index in input.heights.indices where input.heights[index] != previous.heights[index] {
      guard pendingItems.contains(IndexPath(item: index, section: 0)) else { return false }
      firstAffected = min(firstAffected, index)
    }
    preparedInput = input
    if firstAffected == Int.max {
      // 点名行高度逐位未变：行 y 不变，只让内容尺寸/页脚跟随新输入。
      rebuildSupplementaryViews(input: input)
      return true
    }
    rebuildAttributes(from: firstAffected, input: input)
    return true
  }

  /// 从 `firstAffected` 起重算属性：[0, firstAffected) 的前缀属性对象原样留用，
  /// 尾部整段重造（点名行高度变化会让其后所有行的 y 平移）。
  private func rebuildAttributes(from firstAffected: Int, input: TiebaRowListLayoutInput) {
    let heights = input.heights
    let count = heights.count
    itemAttributes.removeSubrange(firstAffected..<itemAttributes.count)
    var y: CGFloat = firstAffected == 0
      ? input.headerHeight
      : itemAttributes[firstAffected - 1].frame.maxY
    itemAttributes.reserveCapacity(count)
    for index in firstAffected..<count {
      itemAttributes.append(makeItemAttributes(index: index, y: y, input: input))
      y += heights[index]
    }
    itemsBottom = y
    rebuildSupplementaryViews(input: input)
  }

  private func makeItemAttributes(
    index: Int,
    y: CGFloat,
    input: TiebaRowListLayoutInput
  ) -> UICollectionViewLayoutAttributes {
    let attributes = UICollectionViewLayoutAttributes(
      forCellWith: IndexPath(item: index, section: 0)
    )
    attributes.frame = CGRect(
      x: input.horizontalInset,
      y: y,
      width: input.itemWidth,
      height: input.heights[index]
    )
    return attributes
  }

  /// 页头在内容顶、页脚在最后一行之后；高为 0 则不挂对应 supplementary。
  private func rebuildSupplementaryViews(input: TiebaRowListLayoutInput) {
    headerAttributes = nil
    footerAttributes = nil
    // 宿主数据源必须已有 section 0，否则任何 supplementary 属性都是非法 index path。
    guard (collectionView?.numberOfSections ?? 0) > 0 else { return }
    if input.headerHeight > 0 {
      let header = UICollectionViewLayoutAttributes(
        forSupplementaryViewOfKind: UICollectionView.elementKindSectionHeader,
        with: IndexPath(item: 0, section: 0)
      )
      header.frame = CGRect(
        x: input.horizontalInset,
        y: 0,
        width: input.itemWidth,
        height: input.headerHeight
      )
      headerAttributes = header
    }
    if input.footerHeight > 0 {
      let footer = UICollectionViewLayoutAttributes(
        forSupplementaryViewOfKind: UICollectionView.elementKindSectionFooter,
        with: IndexPath(item: 0, section: 0)
      )
      footer.frame = CGRect(
        x: input.horizontalInset,
        y: itemsBottom,
        width: input.itemWidth,
        height: input.footerHeight
      )
      footerAttributes = footer
    }
  }

  override var collectionViewContentSize: CGSize {
    guard !preparedIsEmpty else { return .zero }
    return CGSize(
      width: preparedInput.containerWidth,
      height: itemsBottom + preparedInput.footerHeight
    )
  }

  override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
    guard indexPath.section == 0, itemAttributes.indices.contains(indexPath.item) else { return nil }
    return itemAttributes[indexPath.item]
  }

  override func layoutAttributesForSupplementaryView(
    ofKind elementKind: String,
    at indexPath: IndexPath
  ) -> UICollectionViewLayoutAttributes? {
    switch elementKind {
    case UICollectionView.elementKindSectionHeader:
      return headerAttributes
    case UICollectionView.elementKindSectionFooter:
      return footerAttributes
    default:
      return nil
    }
  }

  override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
    var result: [UICollectionViewLayoutAttributes] = []
    if let headerAttributes, headerAttributes.frame.intersects(rect) {
      result.append(headerAttributes)
    }
    if !itemAttributes.isEmpty {
      // 二分找首个 frame.maxY > rect.minY 的行，再顺次收到 rect.maxY 之下。
      var low = 0
      var high = itemAttributes.count - 1
      while low < high {
        let mid = (low + high) / 2
        if itemAttributes[mid].frame.maxY <= rect.minY {
          low = mid + 1
        } else {
          high = mid
        }
      }
      if low < itemAttributes.count,
        itemAttributes[low].frame.maxY > rect.minY,
        itemAttributes[low].frame.minY < rect.maxY
      {
        var index = low
        while index < itemAttributes.count, itemAttributes[index].frame.minY < rect.maxY {
          result.append(itemAttributes[index])
          index += 1
        }
      }
    }
    if let footerAttributes, footerAttributes.frame.intersects(rect) {
      result.append(footerAttributes)
    }
    return result
  }

  private var preparedIsEmpty: Bool { itemAttributes.isEmpty && headerAttributes == nil && footerAttributes == nil }

  /// `prefix` 是否逐位等于 `array` 的前缀（纯追加判据，同 TiebaRowPageDriver.isAppend 的用法）。
  private static func isPrefix(_ prefix: [CGFloat], of array: [CGFloat]) -> Bool {
    guard prefix.count <= array.count else { return false }
    for index in prefix.indices where prefix[index] != array[index] {
      return false
    }
    return true
  }

  #if DEBUG
  /// 整表重建失配原因（判据顺序与 `applyFullRebuild` 的纯追加 if 严格一致）。
  /// 只在 `reuse == 0` 时调用，纯诊断用途，不参与任何布局决定。
  private static func prefixMissReason(
    previous: TiebaRowListLayoutInput,
    input: TiebaRowListLayoutInput,
    attributeCount: Int
  ) -> TiebaRowLayoutReuseStats.MissReason {
    if previous.heights.isEmpty { return .firstBuild }
    if attributeCount != previous.heights.count { return .attributeCountMismatch }
    if previous.heights.count >= input.heights.count { return .notAppend }
    if previous.itemWidth != input.itemWidth { return .widthChanged }
    if previous.horizontalInset != input.horizontalInset { return .insetChanged }
    if previous.headerHeight != input.headerHeight { return .headerChanged }
    return .prefixMismatch
  }
  #endif
}
