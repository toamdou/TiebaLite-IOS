// TiebaLite — TiebaKindListContentView 分片：布局 / 几何失效 / 尺寸 / 滚动代理
//
// 由 TiebaKindListView.swift 按职责拆分；成员逐字搬运，行为不变。

import os
import UIKit
import Nuke

extension TiebaKindListContentView: UICollectionViewDelegate {

  public func collectionView(
    _ collectionView: UICollectionView,
    didEndDisplayingSupplementaryView view: UICollectionReusableView,
    forElementOfKind elementKind: String,
    at indexPath: IndexPath
  ) {
    // 页脚滚出视口后清掉弱引用：否则 updateVisibleFooter 会改到已回收的旧 footer。
    if elementKind == TiebaKindFooterView.elementKind, visibleFooterView === view {
      visibleFooterView = nil
    }
  }

  /// 在"不惊动 didScroll 回调"的前提下改滚动位置。
  func withoutScrollCallbacks(_ body: () -> Void) {
    let previous = ignoreDidScroll
    ignoreDidScroll = true
    body()
    ignoreDidScroll = previous
  }

  /// 行左右内缩（= 旧实现 contentContainerStyle.paddingHorizontal）。声明值只是**下限**：
  /// 容器宽超出 TiebaLayout.maxContentWidth 时多出的宽度平分到左右、整列居中；读回值即
  /// 生效值（行宽契约 = 列表宽 − 2×本值，host 在布局趟读到的必须是新列宽）。
  public var horizontalInset: CGFloat {
    get { TiebaLayout.columnInset(for: bounds.width, minimum: declaredHorizontalInset) }
    set {
      guard newValue != declaredHorizontalInset else { return }
      declaredHorizontalInset = newValue
      // 列宽由 getter 现算、布局趟（makeGeometry）现取；合并后的失效仍早于当帧的
      // CA commit，所以宿主在布局趟读到的必然是新列宽。
      geometryInvalidations.invalidate()
    }
  }

  /// 按当前几何失效布局（**入队**：同一 runloop 内的多处失效合并成一次）。行高/行数
  /// 变化都走这里：布局是拉取式的（TiebaRowListLayout），下一次布局趟会用新的帧高数组
  /// 重建**受影响的部分**，纯追加时前缀行的属性原样留用。
  /// 旧实现是组合布局的 `.custom` 组帧=构建期快照，必须整只换 layout 对象（= 整页属性
  /// 重建 + 可见 cell 全量重配，且正好落在"滚到底加载下一页"那一刻）。
  /// 语义不变：强失效要的是"属性一定重建"，而合并后的那一次仍早于当帧 CA commit，
  /// setPage 返回后的那一帧拿到的就是新几何。
  func refreshGeometry() {
    if isTouchInteractionActive {
      // 翻页/追加页的行高已在后台测量完成；滚动期不能像主题/表头类失效那样顺延到
      // 减速停稳（否则新行要等 ~1s 滚停后才出现）。这里只做属性数组重建并同步落一趟
      // 布局，锚点补偿保留当前可见行位置，不打断滚动。
      applyGeometryInvalidation(rebuild: true)
      return
    }
    geometryInvalidations.invalidateAndRebuild()
  }

  /// 事务队真正执行的那一次（一次数据变更 = 一次）。强失效是弱失效的超集：
  /// 同一批里出现过强请求就整批按强失效走。
  func applyGeometryInvalidation(rebuild: Bool) {
    geometryInvalidationCount += 1
    performGeometryInvalidation(rebuild: rebuild)
  }

  /// 行级精准失效：只重测点名的行，其余行沿用帧高缓存里的旧高度；布局侧
  /// （TiebaRowListLayout）按点名集合做局部重建 —— 点名行变高时只把**其后**的行 y 顺移。
  ///
  /// 精确路径要求「其余行高度逐位未变 + 行数/行宽/页头不变」，任一不满足都退化为整表
  /// 强失效：宁可多算一遍，也不能让某一行顶着旧 y 错位。
  func applyGeometryInvalidation(items: [IndexPath], rebuild: Bool) {
    geometryInvalidationCount += 1
    // 与整表路径同口径：几何变了，触底闸门要按新内容尺寸重算。
    reachEndGateDirty = true
    guard let layout = collectionView.collectionViewLayout as? TiebaRowListLayout,
          currentPage != nil
    else {
      performGeometryInvalidation(rebuild: true)
      return
    }
    let rowCount = min(itemCount, currentItemCount)
    let validItems = items.filter { $0.section == 0 && $0.item >= 0 && $0.item < rowCount }
    guard !validItems.isEmpty else {
      performGeometryInvalidation(rebuild: rebuild)
      return
    }
    if rebuild, !remeasureRowsForPreciseInvalidation(at: validItems) {
      frameHeightCache = nil
      performGeometryInvalidation(rebuild: true)
      return
    }
    // 锚点：被点名行若在视口上方且变高，整屏内容会位移，重建后要补回 contentOffset。
    let anchor = scrollAnchorSnapshot()
    let context = UICollectionViewLayoutInvalidationContext()
    context.invalidateItems(at: validItems)
    layout.invalidateLayout(with: context)
    // UIKit 的布局是下一趟才 prepare；先手动 prepare 一趟，锚点补偿才能读到点名行变高
    // 后的新 y（否则读到的是旧属性，delta 恒 0，补偿形同虚设）。
    layout.prepare()
    // 行级失效不会重算 contentSize：补一次无上下文失效并同步布局，
    // 让 contentSize / 可见 cell frame 立即跟上（否则展开/收起后底部行滚不到）。
    layout.invalidateLayout()
    collectionView.setNeedsLayout()
    collectionView.layoutIfNeeded()
    if let anchor { restoreScrollAnchor(anchor) }
  }

  /// 把点名行的**新高度**写回帧高缓存并置权威。返回 false = 精确路径不成立（没有可对照
  /// 的帧高缓存 / 宽度不符 / 点名行无法同步实测）。
  ///
  /// 必须同步测量：紧接着的 `prepare()` 就会用缓存里的高度拼几何，缓存若还是旧高度，
  /// 重建出来的仍是旧 frame —— 行级失效就白做了。
  func remeasureRowsForPreciseInvalidation(at items: [IndexPath]) -> Bool {
    guard let cache = frameHeightCache,
          cache.pageKey == pageKey,
          cache.width == itemWidth,
          cache.heights.count == currentItemCount,
          cache.authoritative.count == currentItemCount
    else { return false }
    var heights = cache.heights
    var authoritative = cache.authoritative
    for indexPath in Set(items).sorted() where indexPath.item < heights.count {
      let row = frameHeight(at: indexPath.item, width: itemWidth, syncRemeasure: true)
      guard row.authoritative else { return false }
      heights[indexPath.item] = row.height
      authoritative[indexPath.item] = true
    }
    frameHeightCache = (pageKey, itemWidth, heights, authoritative)
    return true
  }

  /// 真正执行几何失效（整表；强失效是弱失效的超集）。
  private func performGeometryInvalidation(rebuild: Bool) {
    reachEndGateDirty = true
    // 重建会重算全部 frame：上方行高修正会让可见内容整体位移，
    // 用首个可见行 minY 的前后差值补回 contentOffset（取不到则不动）。
    let anchor = rebuild ? scrollAnchorSnapshot() : nil
    if rebuild, let layout = collectionView.collectionViewLayout as? TiebaRowListLayout {
      layout.invalidateAndRebuild()
    } else {
      collectionView.collectionViewLayout.invalidateLayout()
    }
    // 同步跑一趟集合视图布局，刷新 contentSize 与可见 cell 尺寸，再按锚点补偿滚动位置。
    collectionView.setNeedsLayout()
    collectionView.layoutIfNeeded()
    if let anchor {
      restoreScrollAnchor(anchor)
    }
  }

  /// 视口锚点：优先记下「首个可见行的内容身份 + 相对视口顶部的偏移」，
  /// 窗口裁剪/翻页导致行下标左移时仍能锚回同一条内容；身份已消失时退回 (index, minY)。
  func scrollAnchorSnapshot() -> TiebaListContentAnchor? {
    captureContentScrollAnchor()
  }

  func captureContentScrollAnchor() -> TiebaListContentAnchor? {
    guard collectionView.window != nil else { return nil }
    if preservesTopOnHeaderInsertion && isAtTop { return nil }
    let visible = collectionView.indexPathsForVisibleItems
    guard let first = visible.min(by: { $0.item < $1.item }) else { return nil }
    guard
      let attributes = collectionView.collectionViewLayout.layoutAttributesForItem(at: first)
    else { return nil }
    let identity: TiebaRowDiff.Entry.Identity? =
      currentIdentities.count == itemCount && currentIdentities.indices.contains(first.item)
      ? currentIdentities[first.item] : nil
    // currentIdentities 尚未就绪时退回位置锚点，以零身份占位（不会命中身份匹配分支）。
    let resolvedIdentity = identity ?? TiebaRowDiff.Entry.Identity(fingerprint: 0, ordinal: -1)
    var anchor = TiebaListContentAnchor(
      identity: resolvedIdentity,
      offsetFromViewportTop: attributes.frame.minY - collectionView.contentOffset.y,
      fallbackIndex: first.item,
      fallbackMinY: attributes.frame.minY
    )
    let top = collectionView.contentOffset.y + collectionView.adjustedContentInset.top
    if top > attributes.frame.minY, currentPage?.kind(at: first.item) == .post,
      let post = postModel(at: first.item), !post.post.id.isEmpty {
      anchor.readingLine = post.plan.readingLine(at: top - attributes.frame.minY, postID: post.post.id)
    }
    anchorSequence &+= 1
    anchor.sequence = anchorSequence
    anchor.dragGeneration = dragGeneration
    for index in [first.item, first.item + 1, first.item - 1] where currentIdentities.indices.contains(index) {
      guard let frame = collectionView.collectionViewLayout.layoutAttributesForItem(
        at: IndexPath(item: index, section: 0))?.frame else { continue }
      anchor.candidates.append(.init(identity: currentIdentities[index], stableID: anchorID(at: index),
                                     offset: frame.minY - collectionView.contentOffset.y))
    }
    return anchor
  }

  private func anchorID(at index: Int) -> String? {
    switch currentPage?.kind(at: index) {
    case .post:
      guard let id = postModel(at: index)?.post.id, !id.isEmpty else { return nil }
      return "post-" + id
    case .feed:
      guard currentIdentities.indices.contains(index), let sub = subIndex(at: index) else { return nil }
      return TiebaRowMetrics.shared.anchorID(pageKey: pageKey, width: itemWidth, index: sub,
                                             identity: currentIdentities[index])
    default: return nil
    }
  }

  /// 重建/裁剪后把锚点内容拉回重建前的屏内位置。
  ///
  /// `contentOffset` 的写入必须包在 `withoutScrollCallbacks` 里：否则会触发一次虚假
  /// `didScroll`，下游（吸合/上拉加载/埋点）会把它当成用户滚动。
  func restoreScrollAnchor(_ anchor: TiebaListContentAnchor) {
    restoreContentScrollAnchor(anchor)
  }

  func restoreContentScrollAnchor(_ anchor: TiebaListContentAnchor) {
    guard collectionView.window != nil, !collectionView.isTracking,
      !collectionView.isDragging, !collectionView.isDecelerating else { return }
    let inset = collectionView.adjustedContentInset
    let minimum = -inset.top
    let maximum = max(minimum, collectionView.contentSize.height - collectionView.bounds.height + inset.bottom)
    if anchor.sequence > 0 {
      guard anchor.dragGeneration == dragGeneration, anchor.sequence > restoredAnchorSequence else { return }
      restoredAnchorSequence = anchor.sequence
    }
    var offset = anchor.offsetFromViewportTop
    var targetIndex = anchor.identity.ordinal >= 0 ? currentIdentities.firstIndex(of: anchor.identity) : nil
    for candidate in anchor.candidates where targetIndex == nil {
      targetIndex = currentIdentities.firstIndex(of: candidate.identity)
      if targetIndex == nil, let id = candidate.stableID {
        targetIndex = currentIdentities.indices.first { anchorID(at: $0) == id }
      }
      if targetIndex != nil { offset = candidate.offset }
    }
    if let index = targetIndex, index < currentItemCount {
      guard
        let attributes = collectionView.collectionViewLayout.layoutAttributesForItem(
          at: IndexPath(item: index, section: 0)
        )
      else { return }
      if let line = anchor.readingLine, currentPage?.kind(at: index) == .post,
        let post = postModel(at: index), post.post.id == line.postID {
        if let result = post.plan.restoredLineY(line) {
          offset = inset.top + (result.approximate ? 0 : line.offset) - result.y
          if result.approximate {
            TiebaStatusPill.shared.show(message: "正文有变动，已定位到附近段落", style: .info)
          }
        }
      }
      let targetOffset = min(maximum, max(minimum, attributes.frame.minY - offset))
      guard abs(collectionView.contentOffset.y - targetOffset) > 0.5 else { return }
      withoutScrollCallbacks {
        collectionView.contentOffset.y = targetOffset
      }
      return
    }
    guard anchor.candidates.isEmpty else { return }
    // 身份已被裁掉/替换：按兜底行的新旧 y 差值平移，保持视口稳定。
    guard anchor.fallbackIndex >= 0, anchor.fallbackIndex < currentItemCount else { return }
    guard
      let attributes = collectionView.collectionViewLayout.layoutAttributesForItem(
        at: IndexPath(item: anchor.fallbackIndex, section: 0)
      )
    else { return }
    let delta = attributes.frame.minY - anchor.fallbackMinY
    guard abs(delta) > 0.5 else { return }
    withoutScrollCallbacks {
      collectionView.contentOffset.y = min(maximum, max(minimum, collectionView.contentOffset.y + delta))
    }
  }

  /// 滚动头高度变化（展开父楼 / 换字号 / 主题重建）后：按新高度重建几何，
  /// 并把首个可见行锚回原屏幕位置，避免内容整体跳动。
  func invalidateHeaderHeightPreservingAnchor() {
    headerHeightCache = nil
    reachEndGateDirty = true
    let wasAtTop = isAtTop
    guard let layout = collectionView.collectionViewLayout as? TiebaRowListLayout else {
      collectionView.collectionViewLayout.invalidateLayout()
      return
    }
    // 顶部展开/收起页头时保持内容顶锚定（页头自然向下生长），不要为了钉住首行把页头顶出屏。
    let anchor = (isTouchInteractionActive || wasAtTop) ? nil : scrollAnchorSnapshot()
    layout.invalidateLayout()
    layout.prepare()
    if wasAtTop {
      withoutScrollCallbacks {
        collectionView.setContentOffset(
          CGPoint(x: 0, y: -collectionView.adjustedContentInset.top), animated: false
        )
      }
    } else if let anchor {
      restoreScrollAnchor(anchor)
    }
  }

  public func scrollToTop(animated: Bool) {
    withoutScrollCallbacks {
      collectionView.setContentOffset(
        CGPoint(x: 0, y: -collectionView.adjustedContentInset.top),
        animated: animated
      )
    }
  }

  /// 是否已在顶部：回顶刷新据此判定"没有滚动动画可等"（否则刷新永不发生）。
  var isAtTop: Bool {
    collectionView.contentOffset.y <= -collectionView.adjustedContentInset.top + 0.5
  }

  /// 触摸/拖拽/惯性窗口：主线程 TextKit 补测、几何失效、入场动画的让位口径。
  /// **不再用于预取闸门**（P0-1：旧口径 dragging/decelerating 就 stopPrefetching，
  /// 滚动期预取几乎永远执行不到，预取命中率归零）。
  var isTouchInteractionActive: Bool {
    collectionView.isDragging || collectionView.isDecelerating || collectionView.isTracking
  }

  /// 触摸/滚动窗口内不做几何重建：记下"停稳后要补"的标志。
  func runOrDeferGeometryInvalidation(rebuild: Bool, _ action: () -> Void) {
    if isTouchInteractionActive {
      deferredGeometryInvalidationPending = true
      deferredGeometryNeedsRebuild = deferredGeometryNeedsRebuild || rebuild
      return
    }
    action()
  }

  func applyContentInset() {
    // 顶部内白**必须是真实的 contentInset.top**（不是内容内白）：`UIRefreshControl`
    // 的静止位挂在"内容顶"上方，而内容顶由 inset.top 决定——inset.top = 0 时内容顶
    // 贴着滚动视图顶（屏幕最上沿），下拉刷新动画就出现在灵动岛那一带被压扁
    //（用户 2026-09-17 报"应该在吧卡片上方"）。给了真实 inset 之后内容顶落在栏下，
    // 刷新动画出现在卡片上方、也在栏下。
    // 代价：下拉要拉过 inset 这一段才看得到 spinner（系统标准行为，Apple 自家列表同款）。
    collectionView.contentInset = UIEdgeInsets(
      top: max(contentInsetTop, 0),
      left: 0,
      bottom: contentInsetBottom,
      right: 0
    )
    // 底栏浮层/安全区变化会改 contentInset.bottom ⇒ 触底阈值必须重算（缓存里含 inset.bottom）。
    reachEndGateDirty = true
  }

  // MARK: 尺寸

  /// 单行宽 = TiebaLayout.quantize(集合视图宽 − 2×horizontalInset)；内缩已含居中留白，
  /// 故等价于 min(宽 − 2×声明内缩, maxContentWidth)。调用方推页时的 containerWidth 必须
  /// 按**同一式**算（= 列表宽 − 2×horizontalInset；各度量族的宽度闸门靠它命中）。
  var itemWidth: CGFloat {
    TiebaLayout.quantize(max(collectionView.bounds.width - horizontalInset * 2, 0))
  }

  /// 行高：**只来自真实测量**（假高度兜底已全部删除）。三条路径依次是：
  ///   ① 当前宽度已测 → 直接用；
  ///   ② 内容在、只是没在新宽度下测过（内容键含宽度 ⇒ 换宽后必然如此）→ **同步补测**一次
  ///      并写回内容键存储。这就是原来那两个假高度想绕过去的窗口，现在它不存在了；
  ///   ③ 连源都不在（页记录/模型确实没有）→ 用这一行**上一次的真实高度**顶住这一帧，
  ///      并触发缺页重推。一次都没测过的行走不到这里：页记录是测量完成后才发布的。
  ///   ④ [N3] 源在、只是不在同步窗口内（换宽度后的不可见行）→ 同样用 rememberedHeights
  ///      顶住，**不触发缺页重推**（数据没缺，只是还没按新宽度测）：等后台重推落地或滚进
  ///      可见窗口时再实测。
  ///
  /// - Parameter syncRemeasure: 这一行是否允许当场同步补测（= 在可见窗口内，见
  ///   syncRemeasureWindow）。换宽度后的首个布局趟只对窗口内补测，避免整页 TextKit 排版。
  /// - Returns: 高度 + 该高度是否为"当前宽度下的实测值"（帧高缓存据此判断能否复用）。
  private func frameHeight(
    at index: Int, width: CGFloat, syncRemeasure: Bool
  ) -> (height: CGFloat, authoritative: Bool) {
    // 阶梯只写一遍；三族的差异（怎么取已测模型 / 怎么补测 / 缺页通知闸门）全在
    // TiebaRowFamily 里（见 TiebaRowFamily.swift）。
    let family = TiebaRowFamily(kind(at: index, pageKey: pageKey))
    var height: CGFloat
    var authoritative = true
    if let measured = family.measuredHeight(in: self, at: index, width: width) {
      height = measured
    } else if syncRemeasure,
      let remeasured = family.ensureHeight(in: self, at: index, width: width)
    {
      height = remeasured
    } else if let remembered = rememberedHeights[index] {
      authoritative = false
      height = remembered
    } else {
      if family.notifiesOnMissing(in: self) { notifyPageDataMissing() }
      authoritative = false
      height = 0
    }
    if height > 0 {
      rememberedHeights[index] = height
    } else {
      // 残留分支：连"上一次真实高度"都没有（这一行从未测过）。按上面的契约它不该出现
      // （页记录是测量完成后才发布的）——这里仍然不编高度，但**不再 trap**：
      // 默认构建就是 Debug（.bazelrc: build --compilation_mode=dbg），assertionFailure 在
      // 那种包里会直接闪退，而触发条件（页记录/度量被整页 LRU 挤掉、宿主已离窗）恰好落在
      // "看完帖子返回上一级"这一拍 —— 用户报的偶发闪退与它同形。改为一律记 os_log 错误：
      // 开发期照样看得见（日志 + 0 高留白），但不再把用户的浏览打断；同分支上面的
      // notifyPageDataMissing() 会让宿主重推一次自愈。
      Self.log.error("frameHeight 无源：index=\(index, privacy: .public) kind=\(String(describing: self.kind(at: index, pageKey: self.pageKey)), privacy: .public) pageKey=\(self.pageKey, privacy: .private)")
    }
    // ItemSeparatorComponent 等价：行间距加在非末行（末行后不留空带）。
    if index < itemCount - 1 {
      height += separatorHeight
    }
    return (height, authoritative)
  }

  /// 同步补测窗口 = 可见行 ± 缓冲（N3）。可见 cell 为空（首帧还没有 cell）时取顶部一小段：
  /// 那一趟正是"首屏要立刻画准"的时刻。
  private func syncRemeasureWindow(count: Int) -> ClosedRange<Int> {
    guard count > 0 else { return 0...0 }
    let visible = collectionView.indexPathsForVisibleItems
      .map(\.item)
      .filter { $0 >= 0 && $0 < count }
    guard let low = visible.min(), let high = visible.max() else {
      return 0...min(count - 1, 8)
    }
    let buffer = Self.syncRemeasureBuffer
    let lower = max(low - buffer, 0)
    let upper = min(high + buffer, count - 1)
    return lower...max(lower, upper)
  }

  /// 整页帧高：按 (pageKey, itemWidth, 行数) 缓存 + 权威位图。
  /// 纯追加只补尾部；滚动中绝不进主线程 TextKit 补测，并只重测可见窗口里不权威的槽位。
  private func frameHeights(width: CGFloat, count: Int) -> [CGFloat] {
    guard count > 0 else { return [] }
    let allowsSync = !isTouchInteractionActive

    if let cache = frameHeightCache,
       cache.pageKey == pageKey,
       cache.width == width,
       cache.heights.count == count,
       cache.authoritative.count == count
    {
      if allowsSync == false {
        // 只有确实存在非权威槽位时才去取可见窗口（indexPathsForVisibleItems 有分配）。
        if cache.authoritative.contains(false) {
          let window = syncRemeasureWindow(count: count)
          if window.contains(where: { $0 < cache.authoritative.count && cache.authoritative[$0] == false }) {
            needsPostScrollVisibleRemeasure = true
          }
        }
        return cache.heights
      }
      if cache.authoritative.contains(false) == false {
        return cache.heights
      }
      let window = syncRemeasureWindow(count: count)
      if window.allSatisfy({ cache.authoritative[$0] }) {
        return cache.heights
      }
      var heights = cache.heights
      var authoritative = cache.authoritative
      for index in window where authoritative[index] == false {
        let row = frameHeight(at: index, width: width, syncRemeasure: true)
        heights[index] = row.height
        authoritative[index] = row.authoritative
      }
      frameHeightCache = (pageKey, width, heights, authoritative)
      return heights
    }

    // 缓存未命中 / 行数追加 / 换宽：此时才需要可见窗口（并据此决定哪些行允许同步补测）。
    let window = syncRemeasureWindow(count: count)
    var heights: [CGFloat] = []
    var authoritative: [Bool] = []
    var start = 0
    if let cache = frameHeightCache,
       cache.pageKey == pageKey,
       cache.width == width,
       cache.heights.count < count,
       cache.authoritative.count == cache.heights.count
    {
      heights = cache.heights
      authoritative = cache.authoritative
      start = heights.count
    }
    heights.reserveCapacity(count)
    authoritative.reserveCapacity(count)

    if allowsSync, start > 0 {
      for index in window where index < start && authoritative[index] == false {
        let row = frameHeight(at: index, width: width, syncRemeasure: true)
        heights[index] = row.height
        authoritative[index] = row.authoritative
      }
    }

    for index in start..<count {
      let maySync = allowsSync && window.contains(index)
      let row = frameHeight(at: index, width: width, syncRemeasure: maySync)
      heights.append(row.height)
      authoritative.append(row.authoritative)
    }
    frameHeightCache = (pageKey, width, heights, authoritative)
    if allowsSync == false,
       window.contains(where: { $0 < authoritative.count && authoritative[$0] == false }) {
      needsPostScrollVisibleRemeasure = true
    }
    return heights
  }

  // MARK: 布局（拉取式 TiebaRowListLayout）

  func makeLayout() -> TiebaRowListLayout {
    let layout = TiebaRowListLayout()
    // 几何来源是闭包（现取）而非快照：prepare 时读到的行数与数据源一致，追加后
    // 只重建新增尾部的属性，前缀行留用。
    layout.geometryProvider = { [weak self] in
      guard let self else { return TiebaRowListLayoutInput() }
      return self.makeGeometry()
    }
    return layout
  }

  /// 行数与数据源同源（`numberOfItems` 在无 section 时会抛，先判段数）。
  var currentItemCount: Int {
    collectionView.numberOfSections > 0 ? collectionView.numberOfItems(inSection: 0) : 0
  }

  private func makeGeometry() -> TiebaRowListLayoutInput {
    let width = itemWidth
    let count = currentItemCount
    let containerWidth = collectionView.bounds.width
    // 数据源尚无 section（首屏骨架/空态切换窗口）时不能产出页头/页脚 supplementary：
    // UIKit 会按 section 0 校验 layout attributes，索引不存在时轻则告警、老系统直接抛异常。
    guard width > 0, containerWidth > 0, collectionView.numberOfSections > 0 else {
      return TiebaRowListLayoutInput()
    }
    // 行宽来源与 itemWidth / frameHeight 完全同一处（collectionView.bounds.width）
    // ——两边算法必须逐位一致，否则高度查询的宽度闸门拒绝命中：新宽度下查不到行高，
    // 只有可见窗口能当场同步补测，窗口外先沿用上一次的真实高度（不再是假高度）。
    var input = TiebaRowListLayoutInput()
    if count > 0 {
      input.heights = frameHeights(width: width, count: count)
    }
    input.itemWidth = width
    input.horizontalInset = horizontalInset
    input.containerWidth = containerWidth
    // 页头在内容顶（随内容滚走，不吸附）；内白由滚动视图 contentInset.top 承担。
    // 页头按内容列宽测量（与 TiebaRowListLayout 落帧的宽同源），画的宽度就是量的宽度。
    input.headerHeight = headerTotalHeight(width: width)
    input.footerHeight = TiebaKindFooterView.height(for: footerState)
    if input.heights.isEmpty, input.headerHeight <= 0, input.footerHeight <= 0 {
      return TiebaRowListLayoutInput()
    }
    return input
  }

  public func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
    dragGeneration &+= 1
    interruptEntrance()
    guard ignoreDidScroll == false else { return }
    lastScrollSampleTime = 0
    lastScrollSampleOffsetY = scrollView.contentOffset.y
    smoothedScrollVelocityY = 0
    lastFlingEvaluationTime = 0
    updateScrollGate(dragging: true, decelerating: false)
    // P0-1：拖拽开始不再无条件 stopPrefetching —— 是否暂停交给高速甩动闸门
    // （sampleScrollVelocity → setFlinging）。慢速跟手拖拽期仍允许 flush 预取。
    deliverOnScroll(scrollView, force: true)
    updateReachEnd()
  }

  public func scrollViewDidScroll(_ scrollView: UIScrollView) {
    guard ignoreDidScroll == false else { return }
    sampleScrollVelocity(scrollView)
    updateScrollGateFromScrollView(scrollView)
    updateReachEndDuringScroll(scrollView)
    deliverOnScroll(scrollView, force: false)
    prewarmAheadDuringScroll(scrollView)
  }

  public func scrollViewWillEndDragging(
    _ scrollView: UIScrollView,
    withVelocity velocity: CGPoint,
    targetContentOffset: UnsafeMutablePointer<CGPoint>
  ) {
    contentOffsetWillCommit?(scrollView, &targetContentOffset.pointee)
    applyEdgeSnap(scrollView, target: &targetContentOffset.pointee)
    setFlinging(abs(velocity.y) > Self.flingVelocityThreshold)
  }

  public func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
    if decelerate {
      updateScrollGate(dragging: false, decelerating: true)
    } else {
      finishScrollInteraction()
    }
  }

  public func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
    finishScrollInteraction()
  }

  public func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
    finishScrollInteraction()
    onScrollAnimationEnd?()
  }

  /// 页脚长大后把视口抬到新底部（只在原本贴底/停在旧底部时累积，见 footerState didSet）。
  func revealPendingFooterIfNeeded() {
    let delta = pendingFooterRevealDelta
    pendingFooterRevealDelta = 0
    guard delta > 0, footerState != .hidden else { return }
    collectionView.layoutIfNeeded()
    withoutScrollCallbacks {
      collectionView.contentOffset.y += delta
    }
  }

  private func finishScrollInteraction() {
    updateScrollGate(dragging: false, decelerating: false)
    lastScrollSampleTime = 0
    smoothedScrollVelocityY = 0
    setFlinging(false)
    if pendingFooterRevealDelta > 0 { revealPendingFooterIfNeeded() }
    if ignoreDidScroll == false {
      deliverOnScroll(collectionView, force: true)
      updateReachEnd()
    }
    if tiebaIsOnScreen {
      prefetchVisibleWindow()
    }
    // 视频/GIF 事件驱动自动播放等「滚动停稳」信号（替代轮询）。
    NotificationCenter.default.post(name: .tiebaScrollDidSettle, object: collectionView)
    scheduleScrollSettleWork()
  }

  /// 松手落点的 8pt 边缘吸合。外部 contentOffsetWillCommit 先执行；这里只做
  /// 顶部/底部的补充收口，不改变其可修改 target 的契约。
  private func applyEdgeSnap(_ scrollView: UIScrollView, target: inout CGPoint) {
    let top = -scrollView.adjustedContentInset.top
    let bottom = max(
      top,
      scrollView.contentSize.height + scrollView.adjustedContentInset.bottom - scrollView.bounds.height
    )
    let snap: CGFloat = 8
    if target.y >= top, target.y - top <= snap {
      target.y = top
      return
    }
    if target.y <= bottom, bottom - target.y <= snap {
      target.y = bottom
    }
  }

  private func sampleScrollVelocity(_ scrollView: UIScrollView) {
    let now = CACurrentMediaTime()
    let y = scrollView.contentOffset.y
    if lastScrollSampleTime > 0 {
      let dt = now - lastScrollSampleTime
      if dt > 0.0001 {
        let instant = (y - lastScrollSampleOffsetY) / CGFloat(dt)
        smoothedScrollVelocityY = smoothedScrollVelocityY * 0.7 + instant * 0.3
      }
      let moving = scrollView.isDragging || scrollView.isDecelerating
      let crossed = isFlinging == false
        && abs(smoothedScrollVelocityY) > Self.flingVelocityThreshold
      if now - lastFlingEvaluationTime >= 0.08 || crossed {
        setFlinging(moving && abs(smoothedScrollVelocityY) > Self.flingVelocityThreshold)
        lastFlingEvaluationTime = now
      }
    } else {
      smoothedScrollVelocityY = 0
    }
    lastScrollSampleTime = now
    lastScrollSampleOffsetY = y
  }

  private func updateScrollGateFromScrollView(_ scrollView: UIScrollView) {
    // 每次偏移变化先记活动时间：程序化 setContentOffset(animated:) 期间 isDragging /
    // isDecelerating 都为 false，不记的话画布会回落主线程同步排版。
    TiebaFeedScrollGate.shared.noteScrollActivity()
    TiebaGIFVisibilityCenter.shared.noteScrollActivity(in: scrollView, isFast: isFlinging)
    let dragging = scrollView.isDragging
    let decelerating = scrollView.isDecelerating
    guard dragging != lastGateDragging || decelerating != lastGateDecelerating else { return }
    updateScrollGate(dragging: dragging, decelerating: decelerating)
  }

  private func updateScrollGate(dragging: Bool, decelerating: Bool) {
    guard dragging != lastGateDragging || decelerating != lastGateDecelerating else { return }
    lastGateDragging = dragging
    lastGateDecelerating = decelerating
    TiebaFeedScrollGate.shared.update(isDragging: dragging, isDecelerating: decelerating)
    // M-B ①：拖动/减速状态 + 已有的平滑速度一起喂给装饰闸门（手指仍按着时也能判高速）。
    TiebaMotionWiring.updateScrollGate(
      isDragging: dragging,
      isDecelerating: decelerating,
      velocityY: smoothedScrollVelocityY,
      viewport: collectionView
    )
    // P0-1：不再在 dragging/decelerating 时停预取（旧行为让滚动期预取形同虚设）。
    // 只有高速甩动才暂停/停止，见 isScrollInteractionActive 与 setFlinging。
  }

  private func setFlinging(_ value: Bool) {
    guard value != isFlinging else { return }
    isFlinging = value
    TiebaGIFVisibilityCenter.shared.noteScrollActivity(in: collectionView, isFast: value)
    // M-B ①：列表的甩动判定是唯一真源，同步给装饰动画闸门（骨架 shimmer / 数字滚轮等
    // 在高速滚动期让位）。只做一次布尔转发，不在滚动回调里做任何布局/动画。
    TiebaMotionWiring.setFlinging(value)
    // 甩动期暂停**非可见预热**的位图烘焙调度（可见 cell 的烘焙不受影响；预热条目留在
    // FIFO 队列里，停止甩动时 setFlinging(false) 立刻恢复）。与上面装饰闸门同源，
    // 不另设第二套速度判据。
    TiebaFeedBitmapBaker.shared.setFlingsPaused(value)
    if value {
      // 高速甩动：暂停在途预取，别让「预取 → 建任务/解码」的同步头段抢主线程；
      // 闸门落下（setFlinging(false)）后立刻补一轮可见窗预取。
      prefetcher.stopPrefetching()
      return
    }
    prefetchVisibleWindow()
  }

  /// 120Hz 同步直通滚动回调：UIKit 本身每帧只回调一次 scrollViewDidScroll；
  /// 此前按 1/60s 节流并把奇数帧延迟到 DispatchQueue.main.async，在 120Hz ProMotion 屏上
  /// 会让吧页 JXPagingView 的 listScrollCallback 隔帧漏锁、异步回弹，直接引发肉眼可见的 60Hz 抖动。
  private func deliverOnScroll(_ scrollView: UIScrollView, force: Bool) {
    guard ignoreDidScroll == false else { return }
    let y = scrollView.contentOffset.y
    guard force || lastOnScrollOffsetY != y else { return }
    lastOnScrollOffsetY = y
    onScroll?(scrollView)
  }

  private func scheduleScrollSettleWork() {
    guard scrollSettleWorkScheduled == false else { return }
    scrollSettleWorkScheduled = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.scrollSettleWorkScheduled = false
      guard self.isTouchInteractionActive == false else { return }
      if self.deferredGeometryInvalidationPending {
        self.deferredGeometryInvalidationPending = false
        let rebuild = self.deferredGeometryNeedsRebuild
        self.deferredGeometryNeedsRebuild = false
        if rebuild {
          self.geometryInvalidations.invalidateAndRebuild()
        } else {
          self.geometryInvalidations.invalidate()
        }
      }
      if self.needsPostScrollVisibleRemeasure {
        self.needsPostScrollVisibleRemeasure = false
        self.geometryInvalidations.invalidateAndRebuild()
      }
      self.schedulePrefetchFlush()
    }
  }
}

private extension TiebaPostRowPlan {
  // 纯文使用整段布局，图文混排使用各块的局部坐标。图片停留位置沿用行锚点。
  func readingBlock(_ index: Int) -> (CGRect, TiebaTextNodeLayout)? {
    if paragraphs.indices.contains(index) {
      return (paragraphs[index].frame, paragraphs[index].layout)
    }
    if index == 0, paragraphs.isEmpty, let textFrame, let contentLayout {
      return (textFrame, contentLayout)
    }
    return nil
  }

  func readingLine(at top: CGFloat, postID: String) -> TiebaListContentAnchor.ReadingLine? {
    let index = paragraphs.firstIndex { $0.frame.maxY > top } ?? 0
    guard let (frame, layout) = readingBlock(index), frame.minY <= top, top < frame.maxY,
      let text = layout.attributedString?.string,
      let line = layout.lines.first(where: { frame.minY + $0.frame.minY + $0.descent > top }),
      let range = line.range, range.length > 0 else { return nil }
    let y = frame.minY + line.frame.minY - line.frame.height + line.descent
    return .init(postID: postID, block: index, text: text, character: range.location, offset: y - top)
  }

  func restoredLineY(_ saved: TiebaListContentAnchor.ReadingLine) -> (y: CGFloat, approximate: Bool)? {
    guard let match = TiebaReadingPosition.locate(
      text: saved.text, character: saved.character, block: saved.block,
      count: max(1, paragraphs.count), source: { readingBlock($0)?.1.attributedString?.string }),
      let (frame, layout) = readingBlock(match.block),
      let line = layout.lines.first(where: { line in
        guard let range = line.range else { return false }
        return NSLocationInRange(match.character, range)
      }) else { return nil }
    return (frame.minY + line.frame.minY - line.frame.height + line.descent, match.approximate)
  }
}
