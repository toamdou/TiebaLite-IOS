// TiebaLite — TiebaKindListContentView 分片：刷新 / 页头页脚 / 状态视图 / 无障碍 / 入口动画
//
// 由 TiebaKindListView.swift 按职责拆分；成员逐字搬运，行为不变。

import os
import UIKit
import Nuke

extension TiebaKindListContentView {
  /// 让位请求：行还没落地就挂起（列表保持隐藏），等 `setPage` 落地再执行。
  /// 页记录是后台测量的产物——**数据到手 ≠ 行能画**，提前让位就是页头/页脚先画出来、
  /// 正文空白（吧页吧名片、楼中楼"只显示没有更多了"都是它）。各页 showList 一律走这里。
  func revealWhenReady(_ reveal: @escaping () -> Void) {
    guard hasRows else {
      pendingReveal = reveal
      return
    }
    pendingReveal = nil
    reveal()
  }
  /// 当前页是否已有可画的行（页记录已落地且行数 > 0，或有实际高度的滚动头可画）。
  /// 楼中楼的父楼头在首包落地前高度为 0：不能把它当成可画内容提前撤掉骨架。
  private var hasRows: Bool {
    if itemCount > 0 { return true }
    guard let header = headerContentView else { return false }
    let width = itemWidth > 0 ? itemWidth : max(collectionView.bounds.width, bounds.width)
    return header.headerHeight(forWidth: width) > 0
  }

  /// 页记录落地 → 补上被推迟的让位。
  func flushPendingReveal() {
    guard hasRows, let reveal = pendingReveal else { return }
    pendingReveal = nil
    reveal()
  }

  /// Dynamic Type 改变时 spec 字典通常等值，didSet 会拒绝重建；页头高度/字号却必须
  /// 重测。调用方显式触发一次重建，避免 AX 字号下页头压到导航栏。
  func refreshHeaderForContentSizeChange() {
    guard headerSpec != nil || customHeaderView != nil else { return }
    rebuildHeader()
  }

  /// 只刷新某一行的工具栏（翻页时页码变了、行高没变）：走可见 cell，不重测也不重配整行；
  /// 不可见的行下次配置时会从已就地更新的模型里拿到新页码。
  public func refreshToolbar(index: Int) {
    for case let cell as TiebaKindListPostCell in collectionView.visibleCells where cell.rowIndex == index {
      cell.refreshToolbar()
    }
  }

  public func endRefreshing() {
    guard refreshControl.isRefreshing else { return }
    refreshControl.endRefreshing()
    // 程序化 beginRefreshing 把 offset 压到刷新位（比静止位更低）——收尾时若
    // 还停在那儿（用户没在手拖），滚回静止位；用户主动下拉时交给橡皮筋自己回。
    if !collectionView.isDragging, !collectionView.isDecelerating,
       collectionView.contentOffset.y < -collectionView.adjustedContentInset.top - 0.5 {
      withoutScrollCallbacks {
        collectionView.setContentOffset(
          CGPoint(x: 0, y: -collectionView.adjustedContentInset.top),
          animated: true
        )
      }
    }
  }

  /// 程序化展示顶部刷新动画（底栏重按已在顶部时刷新用）：先起转再滚出可见位
  /// ——UIRefreshControl 只在 contentOffset 拉过阈值时可见，光 beginRefreshing
  /// 不滚是看不见的。收尾由数据侧 endRefreshing() 负责（reload 的 defer）。
  public func beginRefreshing() {
    guard !refreshControl.isRefreshing else { return }
    refreshControl.beginRefreshing()
    let reveal = max(refreshControl.bounds.height, 44)
    withoutScrollCallbacks {
      collectionView.setContentOffset(
        CGPoint(x: 0, y: -collectionView.adjustedContentInset.top - reveal),
        animated: true
      )
    }
  }

  /// 首屏入场只在上屏、非滚动/甩动、非 Reduce Motion、非低电量时启动；
  /// 其他情况保持终态，不创建一次性 CAAnimation。
  /// M-B ①：再加一层装饰闸门（甩动中/收尾残速时也不播），与模板/页头装饰同一套口径。
  func interruptEntrance() {
    entrancePending = false
    for cell in collectionView.visibleCells { TiebaEntrance.cancel(on: cell) }
  }

  var canPlayEntranceAnimation: Bool {
    entrancePending && entranceAnimationEnabled && !isTouchInteractionActive
      && window != nil && TiebaMotionWiring.allowsDecorativeMotion
  }

  // MARK: - 外观/无障碍批量刷新

  /// [Alpha 混合] 按当前外观档重设容器底色与不透明声明（幂等，不触发测量）。
  func applyFlatSurface() {
    let flat = TiebaListAppearance.isFlat
    let override = pageBackgroundOverride
    let opaque = flat || override != nil
    let background: UIColor? = override ?? (flat ? TiebaListAppearance.pageBackground : .clear)
    isOpaque = opaque
    backgroundColor = background
    collectionView.isOpaque = opaque
    collectionView.backgroundColor = background
  }

  /// 外观档切换后：重刷容器与在屏行的不透明声明（行视图按 cell 内容层直接查找）。
  func refreshVisibleRowsSurface() {
    applyFlatSurface()
    for cell in collectionView.visibleCells {
      for case let row as TiebaFeedRowView in cell.contentView.subviews {
        row.refreshFlatSurface()
      }
      for case let row as TiebaPostRowView in cell.contentView.subviews {
        row.refreshFlatSurface()
      }
    }
  }

  /// VoiceOver 开关后：通知在屏行按新开关状态重排队内无障碍元素。
  func refreshVisibleRowsAccessibilityLayout() {
    for cell in collectionView.visibleCells {
      for case let row as TiebaFeedRowView in cell.contentView.subviews {
        row.refreshAccessibilityLayoutForVoiceOverChange()
      }
      for case let row as TiebaPostRowView in cell.contentView.subviews {
        row.refreshForVoiceOverStatusChange()
      }
    }
  }
  // MARK: 滚动头（top boundary supplementary item）

  /// 页头项高 = 页头在**内容列宽**下的自适应高（顶部内白由 contentInset.top 承担）。
  /// 页头与行共用同一列（左缘 = horizontalInset、宽 = itemWidth），量多少就画多少；
  /// 0 = 不挂页头。缓存按宽度键控：宽度变化（旋转/分屏）时由 layoutSubviews 的 invalidate 重算。
  func headerTotalHeight(width: CGFloat) -> CGFloat {
    guard let headerContentView else { return 0 }
    if let cache = headerHeightCache, cache.width == width {
      return cache.height
    }
    // 内白已由 contentInset.top 承担，页头项高 = 页头自身的自适应高。
    let height = headerContentView.headerHeight(forWidth: width)
    headerHeightCache = (width, height)
    return height
  }

  /// spec 变化 → 重建页头视图（spec 等值时不会走到这里，见 headerSpec.didSet）。
  func rebuildHeader() {
    headerContentView?.removeFromSuperview()
    headerContentView =
      customHeaderView ?? headerSpec.flatMap { TiebaKindListHeaderFactory.make(spec: $0) }
    headerContentView?.onAction = { [weak self] action, payload in
      self?.handleHeaderAction(action, payload)
    }
    headerContentView?.applyPalette(palette)
    headerHeightCache = nil
    geometryInvalidations.invalidate()
    updateVisibleHeader()
  }

  /// 在屏 host 重新接管页头（spec/insets/主题变化时；高度变化由 invalidateLayout
  /// 重跑 section provider 完成）。
  func updateVisibleHeader() {
    visibleHeaderHostView?.configure(content: headerContentView)
  }

  /// 页头动作转事件（动作已类型化，payload 原样透传：只承载视图测量几何）。
  private func handleHeaderAction(_ action: TiebaKindListHeaderAction, _ payload: [String: Any]) {
    onListEvent?(.headerAction(action: action, payload: payload))
  }

  /// spec 等值比较（旧布局系统每次 commit 都可能给新字典；引用比较会重建视图）。
  static func specEquals(_ lhs: [String: Any]?, _ rhs: [String: Any]?) -> Bool {
    switch (lhs, rhs) {
    case (nil, nil):
      return true
    case let (lhs?, rhs?):
      return NSDictionary(dictionary: lhs).isEqual(to: rhs)
    default:
      return false
    }
  }

  // MARK: 事件

  /// 列表→详情已知吧信息快照（旧卡片实现的 setThreadSnapshot）：帖子页首帧就能画出
  /// 右上角吧名/吧头像（当前进帖正文仍展示骨架屏，见 TiebaThreadViewController）。
  private func writeThreadSnapshot(row: TiebaFeedRowModel, at indexPath: IndexPath) {
    TiebaThreadSnapshots.set(TiebaThreadSnapshot(row: row))
  }

  func handleTap(at indexPath: IndexPath, point: CGPoint) {
    guard !pageKey.isEmpty else { return }
    let index = indexPath.item
    // 信息流行：命中区域按行模型 layoutPlan 判定（几何单一来源 = TiebaFeedRowInteraction），
    // 真实图片点击 → 原生查看器直开（不发事件）。
    if kind(at: index, pageKey: pageKey) == .feed {
      guard let row = feedModel(at: index) else {
        onListEvent?(.rowTap(index: index, region: "card", actionIndex: nil))
        return
      }
      let hit = TiebaFeedRowInteraction.tapRegion(for: point, row: row)
      // 快照只在**这一次点击会进帖**时写：图/头像等分支不 push 帖子页，而快照没有失效点，
      // 写进去之后从通知/历史/搜索打开同帖会被 peek 命中——源卡已回收就配对失败走慢兜底，
      // 卡还活着则图片从屏下的旧卡位置飞入。
      if hit.region == "card" { writeThreadSnapshot(row: row, at: indexPath) }
      if hit.region == "media", !row.media.isEmpty {
        if let cell = collectionView.cellForItem(at: indexPath) as? TiebaKindListFeedCell,
           let media = cell.mediaHit(at: point),
           presentPhotoBrowser(row: row, media: media, at: indexPath) {
          return
        }
        // 媒体区里没真点到图（首图左边的空白、末图之后的余量、格间空隙）→ 按整卡
        // 处理（进帖）。**不能报 region=media**：各页那一支是给视频 poster 用的
        // 「有图就 return」，报 media 会变成点了没反应（用户报的空白区行为反过来
        // 也说明这里必须落到卡）。
        // 媒体区空白 → 这一下同样进帖，快照按同一判据补写。
        writeThreadSnapshot(row: row, at: indexPath)
        onListEvent?(.rowTap(index: index, region: "card", actionIndex: nil))
        return
      }
      onListEvent?(.rowTap(index: index, region: hit.region, actionIndex: hit.actionIndex))
      return
    }
    // 简单行：命中区域由行视图给出（"avatar" = 作者点击区，其余 = 整卡）。
    let cell = collectionView.cellForItem(at: indexPath) as? TiebaKindListViewCell
    let region = cell?.hitRegion(at: point) ?? "card"
    onListEvent?(.rowTap(index: index, region: region, actionIndex: nil))
  }

  /// 行内菜单（右上角「更多」的 ActionSheet；行视图自弹，选中项只回传）。
  func handleRowMenuAction(_ action: String, at indexPath: IndexPath) {
    onListEvent?(.menuAction(index: indexPath.item, action: action))
  }

  /// 不感兴趣退场：先让该行播折叠动画（数据保持在位），动画结束（真 completion，
  /// Reduce Motion 同步回调）后删数据。行已滚出/被复用 → 直接回调。
  func collapseRowThen(atIndex index: Int, remove: @escaping () -> Void) {
    let indexPath = IndexPath(item: index, section: 0)
    guard TiebaMotionWiring.allowsDecorativeMotion, !pageKey.isEmpty,
          let item = dataSource.itemIdentifier(for: indexPath), item.pageKey == pageKey,
          let cell = collectionView.cellForItem(at: indexPath) as? TiebaKindListFeedCell
    else {
      remove()
      return
    }
    // 04-08 + 04-09：折叠只收**本行**高度（`TiebaApparentHeight`：顶边不动、下方行不位移），
    // 于是 280ms 里下面留出一段空白，动画结束真正 `remove` 时下方整体上跳一次 ——
    // 观感上"折叠"被拆成了两段。
    //
    // 修法：给下方可见行加一条**同曲线、同时长**的纯合成位移（`transform.translation.y`）。
    // 为什么不用逐帧回调改 frame：`UIViewPropertyAnimator` 的 block 只在开始设终值，
    // 中间帧由 Core Animation 插值，我们拿不到每帧回调；而两条同参数动画天然同步。
    // transform 不参与布局，所以既不会触发重排，也不会污染 cell 复用的 frame。
    let shiftDistance = cell.bounds.height
    let followers = visibleCellsBelow(indexPath)
    animateCollapseShift(followers, distance: shiftDistance)
    cell.playCollapse { [weak self] in
      // 此刻真布局已经把这一行删掉、下方行自然落位；把合成位移撤掉不会看到跳。
      self?.clearCollapseShift(followers)
      remove()
    }
  }

  /// 折叠行下方（item 更大）的可见 cell。
  private func visibleCellsBelow(_ indexPath: IndexPath) -> [UICollectionViewCell] {
    collectionView.visibleCells.filter { cell in
      guard let path = collectionView.indexPath(for: cell) else { return false }
      return path.item > indexPath.item
    }
  }

  /// 给下方行挂一条与折叠同参数的位移动画（0 → -distance，easeOut，fillMode forwards）。
  private func animateCollapseShift(_ cells: [UICollectionViewCell], distance: CGFloat) {
    guard distance > 0 else { return }
    let duration = TiebaFeedRowView.collapseDuration
    for cell in cells {
      cell.layer.removeAnimation(forKey: "collapseShift")
      let shift = CABasicAnimation(keyPath: "transform.translation.y")
      shift.fromValue = 0
      shift.toValue = -distance
      shift.duration = duration
      // 与 `playCollapseAnimation` 的 `.easeOut` 同一条曲线，两条动画才不会"错拍"。
      shift.timingFunction = CAMediaTimingFunction(name: .easeOut)
      shift.fillMode = .forwards
      shift.isRemovedOnCompletion = false
      cell.layer.add(shift, forKey: "collapseShift")
    }
  }

  private func clearCollapseShift(_ cells: [UICollectionViewCell]) {
    for cell in cells {
      cell.layer.removeAnimation(forKey: "collapseShift")
    }
  }

  /// 图片长按菜单（保存照片 / 分享照片）事件外传（水印偏好/相册权限/toast 由
  /// 调用方执行）。url/originURL 缺媒体或对应字段时传 nil。
  func handleMediaMenuAction(_ action: String, mediaIndex: Int, at indexPath: IndexPath) {
    var url: String?
    var originURL: String?
    if let row = feedModel(at: indexPath.item), mediaIndex >= 0, mediaIndex < row.media.count {
      let media = row.media[mediaIndex]
      url = media.url?.absoluteString
      originURL = media.originURL?.absoluteString
    }
    onListEvent?(.mediaAction(
      index: indexPath.item,
      mediaIndex: mediaIndex,
      action: action,
      url: url,
      originURL: originURL
    ))
  }

  // MARK: 查看器退出重算（几何只读查询；行不可见/未挂载 → nil 走框架 Fade）

  func shareAnchor(row: Int, in host: UIView) -> CGRect? {
    let path = IndexPath(item: row, section: 0)
    guard let window, window === host.window, !pageKey.isEmpty,
          dataSource.itemIdentifier(for: path)?.pageKey == pageKey,
          let cell = collectionView.cellForItem(at: path) else { return nil }
    let visible = cell.convert(cell.bounds, to: host)
      .intersection(collectionView.convert(collectionView.bounds, to: host)).intersection(host.bounds)
    return visible.isEmpty ? nil : visible
  }

  /// feed 行：行内第 mediaIndex 张图的窗口矩形；行已滚出/被复用/该图滑出图片带 → nil。
  func feedMediaWindowRect(rowIndex: Int, mediaIndex: Int) -> CGRect? {
    let indexPath = IndexPath(item: rowIndex, section: 0)
    guard TiebaMotionWiring.allowsDecorativeMotion, !pageKey.isEmpty,
          let item = dataSource.itemIdentifier(for: indexPath), item.pageKey == pageKey,
          let cell = collectionView.cellForItem(at: indexPath) as? TiebaKindListFeedCell
    else { return nil }
    return cell.mediaWindowRect(atMediaIndex: mediaIndex)
  }

  /// post 行：第 imageIndex 张图的窗口矩形；同上，拿不到 → nil。
  func postImageWindowRect(rowIndex: Int, imageIndex: Int) -> CGRect? {
    let indexPath = IndexPath(item: rowIndex, section: 0)
    guard !pageKey.isEmpty,
          let item = dataSource.itemIdentifier(for: indexPath), item.pageKey == pageKey,
          let cell = collectionView.cellForItem(at: indexPath) as? TiebaKindListPostCell
    else { return nil }
    return cell.imageWindowRect(at: imageIndex)
  }

  /// post 行：第 imageIndex 张图当前已加载的位图（查看器转场权威源，免全窗扫描）。
  func postImage(rowIndex: Int, imageIndex: Int) -> UIImage? {
    let indexPath = IndexPath(item: rowIndex, section: 0)
    guard !pageKey.isEmpty,
          let item = dataSource.itemIdentifier(for: indexPath), item.pageKey == pageKey,
          let cell = collectionView.cellForItem(at: indexPath) as? TiebaKindListPostCell
    else { return nil }
    return cell.image(at: imageIndex)
  }

  /// 图片长按「点预览进大图」：只受理仍在本页/在屏的 feed 行，几何用该格当前
  /// 窗口矩形（mediaWindowRect，与点图/退出重算同一份换算）；拿不到（行已复用、
  /// 图滑出视口）就不开——不另造几何。入口与点图完全相同（presentPhotoBrowser）。
  func openViewerFromPreview(at indexPath: IndexPath, mediaIndex: Int) {
    let index = indexPath.item
    guard !pageKey.isEmpty,
          kind(at: index, pageKey: pageKey) == .feed,
          let item = dataSource.itemIdentifier(for: indexPath), item.pageKey == pageKey,
          let row = feedModel(at: index),
          let cell = collectionView.cellForItem(at: indexPath) as? TiebaKindListFeedCell,
          let windowRect = cell.mediaWindowRect(atMediaIndex: mediaIndex)
    else { return }
    _ = presentPhotoBrowser(row: row, media: (index: mediaIndex, windowRect: windowRect), at: indexPath)
  }

  /// 图片点击 → 原生查看器（TiebaPhotoBrowser）直开：items/transition 全原生
  /// 构建，不发 rowTap。
  /// 揭示移位（useViewerSourceReveal 的原生等价）在展示转场完成回调里滚动列表，
  /// transition 用移位后矩形；打开期间暂停 Nuke 预取，关闭事件恢复。
  private func presentPhotoBrowser(
    row: TiebaFeedRowModel,
    media: (index: Int, windowRect: CGRect),
    at indexPath: IndexPath
  ) -> Bool {
    guard let plan = TiebaFeedRowInteraction.browserPlan(
      row: row,
      tappedMediaIndex: media.index,
      windowRect: media.windowRect,
      in: window,
      contentOffset: collectionView.contentOffset.y,
      contentSize: collectionView.contentSize,
      adjustedContentInset: collectionView.adjustedContentInset
    ) else {
      return false
    }
    // 关闭出口是本次 present 的私有 onClose（会话同一时刻只有一个；未受理即永不
    // 回调，无全局订阅可放回）：关闭后恢复"查看器打开期间暂停预取"的状态。
    // 闭包只带 Sendable 值（Int 数组/下标/位移），不把非 Sendable 的 plan 带进主机回调。
    let mediaIndexes = plan.mediaIndexes
    let rowIndex = indexPath.item
    let scrollDelta = plan.scrollDelta
    // 揭示移位：等查看器展示转场真正完成（onPresented；Reduce Motion 直显也会回）
    // 再滚动——此刻 Modal 已盖住列表，滚动不可见，也不会干扰 Zoom 转场。
    let onPresented: @MainActor @Sendable () -> Void = { [weak self] in
      guard let self, self.isBrowserPresented, let scrollDelta else { return }
      // 揭示移位是程序性滚动：不掐回调时它会惊动 reachEnd（可能在查看器打开期间
      // 误发一次"加载更多"）与浮动栏。
      self.withoutScrollCallbacks {
        self.collectionView.setContentOffset(
          CGPoint(x: 0, y: self.collectionView.contentOffset.y + scrollDelta),
          animated: true
        )
      }
    }
    let presented = TiebaPhotoBrowser.present(
      items: plan.items,
      initialIndex: plan.initialIndex,
      transition: plan.transition,
      // 被点那一格已加载的图：权威转场源（plan 给的矩形本来就是这一格的窗口矩形）。
      sourceImage: (collectionView.cellForItem(at: indexPath) as? TiebaKindListFeedCell)?
        .mediaImage(atMediaIndex: media.index),
      sourceFrameProvider: { [weak self] pageIndex in
        // 页号 → 行内 media 下标（url 为 nil 被过滤时会错位）→ 当前可见矩形。
        guard let self, mediaIndexes.indices.contains(pageIndex) else { return nil }
        return self.feedMediaWindowRect(
          rowIndex: rowIndex,
          mediaIndex: mediaIndexes[pageIndex]
        )
      },
      // 圆角与媒体格配置同源；传入后免掉转场起手对整个 window 的圆角扫描。
      sourceCornerRadius: TiebaFeedRowLayout.cardMediaCornerRadius,
      onClose: { [weak self] in
        self?.isBrowserPresented = false
        self?.updatePrefetcherPause()
      },
      onPresented: onPresented
    )
    if presented {
      isBrowserPresented = true
      updatePrefetcherPause()
    }
    return presented
  }

  func handleFooterTap() {
    guard footerState == .retry, let onListEvent else { return }
    TiebaSceneHaptics.fire("press")
    onListEvent(.footerTap)
  }

  func updateVisibleFooter() {
    guard let footer = visibleFooterView else { return }
    footer.configure(state: footerState, palette: palette) { [weak self] in
      self?.handleFooterTap()
    }
  }

  @objc func handleRefreshControl() {
    onListEvent?(.refreshRequested)
  }
  /// 发布快照时即排程清理，即使没收到 willDisplay 也不把入场带到下一次滚动。
  func endEntranceBatch() {
    DispatchQueue.main.async { [weak self] in
      self?.entrancePending = false
    }
  }
  /// 拖尾侧滑（**系统自带**，替代手写 TiebaSwipeActionView）：手势/物理/揭示
  /// 动画全由 UIKit 负责，本方法只按调用方下发的配置组装动作。
  /// 视觉映射（删除动作的原参数）：
  ///   actionBackgroundColor #FF3B30 → UIContextualAction.backgroundColor；
  ///   symbol trash 17 semibold → UIImage(systemName:, pointSize:)；
  ///   title 删除 → UIContextualAction.title。
  /// ⚠️ 与手写版的差异（系统不可配置，已报告）：动作条为整行高、无 4/16pt 外边距
  /// 与 16pt 连续圆角；图标与标题由系统纵向堆叠。
  public func collectionView(
    _ collectionView: UICollectionView,
    trailingSwipeActionsConfigurationForItemAt indexPath: IndexPath
  ) -> UISwipeActionsConfiguration? {
    guard !swipeActions.isEmpty else { return nil }
    var actions: [UIContextualAction] = []
    for spec in swipeActions {
      guard let actionId = spec["action"] as? String, !actionId.isEmpty else { continue }
      let destructive = (spec["destructive"] as? Bool) ?? false
      let action = UIContextualAction(
        style: destructive ? .destructive : .normal,
        title: spec["title"] as? String
      ) { [weak self] _, _, completion in
        guard let self else {
          completion(false)
          return
        }
        self.onListEvent?(.swipeAction(index: indexPath.item, action: actionId))
        // 数据变更由调用方执行，系统只负责收拢动作条。
        completion(true)
      }
      if let icon = spec["icon"] as? String, !icon.isEmpty {
        action.image = UIImage(
          systemName: icon,
          withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)
        )
      }
      if let raw = spec["backgroundColor"] as? String, let color = tiebaColor(from: raw) {
        action.backgroundColor = color
      }
      actions.append(action)
    }
    guard !actions.isEmpty else { return nil }
    let configuration = UISwipeActionsConfiguration(actions: actions)
    configuration.performsFirstActionWithFullSwipe = true
    return configuration
  }
}
