// TiebaLite — 信息流行在原生列表里的命中判定 / 查看器转场（共享实现）
//
// 来由（2026-09-13，旧列表组件拆除第 4 批）：这套逻辑（tapRegion /
// browserContextTitle / presentPhotoBrowser 的 items+transition 构造 /
// 揭示移位 revealPlan）原本是 TiebaListView 的 private 实现；那个列表拆除后
// 本文件是**唯一来源**（纯函数 + 纯几何，无状态、不依赖旧框架）。
//
// 语义逐条对齐旧实现的查看器揭示逻辑：
//   · 命中优先级：banner → avatar → chip → showMore → action → media → quote → card；
//   · 图片点击由列表**原生直开**查看器（TiebaPhotoBrowser），不经上层、不发 rowTap；
//     视频 poster（无 media 数组）不上报图片命中 → 继续走 rowTap 给上层；
//   · 揭示移位：源图被顶栏（safeAreaTop + NAV_BAR_H）或屏底遮挡时，先算出列表
//     需要滚动的量与移位后的矩形；transition 用移位后矩形（退出飞回已就位处）。

import UIKit

// MARK: - 查看器展示计划

/// 图片点击 → 查看器所需的全部入参（items / initialIndex / transition / 揭示移位）。
/// items/transition 是值类型（TiebaPhotoItem/TiebaPhotoTransition）：查看器 present
/// 的入参形态，不再有字典编组。
struct TiebaFeedRowBrowserPlan {
  let items: [TiebaPhotoItem]
  let initialIndex: Int
  /// viewer 页号 → 行内 media 下标（url 为 nil 的条目会被过滤，两者会错位）。
  let mediaIndexes: [Int]
  let transition: TiebaPhotoTransition
  /// 非 nil = 查看器展示动画后列表要滚动的量（正 = 内容上移）。
  let scrollDelta: CGFloat?
}

// MARK: - 交互几何

@MainActor
enum TiebaFeedRowInteraction {
  /// 顶栏遮挡判据的高度：对齐旧实现的 NAV_BAR_H（66）。
  static let revealNavBarHeight: CGFloat = 66

  /// 命中区域判定：具体区域先判，卡片兜底。媒体区只到这里（"media"），
  /// 带内序号由 cell 的 mediaHit 另行取得。
  static func tapRegion(
    for point: CGPoint,
    row: TiebaFeedRowModel
  ) -> (region: String, actionIndex: Int?) {
    let plan = row.plan
    if row.isTopBanner {
      return ("banner", nil)
    }
    let identityRegion = row.isForumIdentity || (!row.geometry.scene.isExplore && row.hasAuthorLink)
      ? "avatar" : "card"
    if let frame = plan.avatarFrame,
      frame.insetBy(dx: min(0, (frame.width - 44) / 2), dy: min(0, (frame.height - 44) / 2)).contains(point) {
      return (identityRegion, nil)
    }
    // 名称与头像始终打开同一身份。
    if let frame = plan.displayNameFrame, frame.contains(point) {
      return (identityRegion, nil)
    }
    if row.metaAuthorFrame?.contains(point) == true { return ("author", nil) }
    if let frame = plan.chipFrame, frame.insetBy(dx: 0, dy: min(0, (frame.height - 44) / 2)).contains(point) {
      return ("chip", nil)
    }
    if let frame = plan.showMoreFrame, frame.contains(point) {
      return ("showMore", nil)
    }
    for (index, frame) in plan.actionButtonFrames.enumerated() where frame.contains(point) {
      return ("action", index)
    }
    if let frame = plan.mediaFrame, frame.contains(point) {
      return (row.showsVideoPoster ? "card" : "media", nil)
    }
    // 转发引用卡：独立命中区，各页 rowTap 里跳原帖（不占整卡语义）。
    if let frame = plan.quoteFrame, frame.contains(point) {
      return ("quote", nil)
    }
    return ("card", nil)
  }

  /// 顶栏上下文标题 = 帖子标题；无标题回落摘要前 30 字（旧查看器同语义）。
  static func browserContextTitle(for row: TiebaFeedRowModel) -> String? {
    let title = row.titleText.trimmingCharacters(in: .whitespacesAndNewlines)
    if !title.isEmpty { return title }
    let abstract = row.abstractText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !abstract.isEmpty else { return nil }
    return String(abstract.prefix(30))
  }

  /// 图片命中 → 查看器展示计划。
  ///
  /// - items：行模型 media 数组值类型直构（url = 动图档 animatedURL ?? 显示档——
  ///   GIF 点开即播，静图两档近似；thumbUrl = 显示档，已缓存可垫图；
  ///   originUrl = 原图档）；
  /// - mediaIndexes：viewer 页号 → 行内 media 下标（退出时重算源图矩形用）；
  /// - transition：被点图片的窗口矩形（mediaHit 已换算）+ 垫图 + 顶栏上下文标题；
  /// - 揭示移位：源图被顶栏/屏底遮挡时给出 scrollDelta（调用方在展示动画后滚动）。
  /// - Returns: nil = 未受理（无 URL / 下标越界 / 无宿主窗口）。
  static func browserPlan(
    row: TiebaFeedRowModel,
    tappedMediaIndex: Int,
    windowRect: CGRect,
    in window: UIWindow?,
    contentOffset: CGFloat,
    contentSize: CGSize,
    adjustedContentInset: UIEdgeInsets
  ) -> TiebaFeedRowBrowserPlan? {
    guard tappedMediaIndex >= 0, tappedMediaIndex < row.media.count,
          row.media[tappedMediaIndex].url != nil else { return nil }
    var items: [TiebaPhotoItem] = []
    var mediaIndexes: [Int] = []
    var initialIndex = 0
    for (offset, entry) in row.media.enumerated() {
      guard let url = entry.url else { continue }
      if offset == tappedMediaIndex { initialIndex = items.count }
      mediaIndexes.append(offset)
      items.append(
        TiebaPhotoItem(
          url: entry.animatedURL ?? url,
          thumbUrl: url,
          originUrl: entry.originURL,
          // 显式带上动图档（url 已经优先取它，这里让查看器的探测意图与档位一致；
          // 与 url 相同时 init 会归一成 nil，行为不变）。
          animatedUrl: entry.animatedURL,
          isLong: entry.isLong,
          width: entry.width,
          height: entry.height,
          canViewOriginal: entry.showOriginalBtn
        )
      )
    }
    guard !items.isEmpty else { return nil }

    let reveal = revealPlan(
      for: windowRect,
      in: window,
      contentOffset: contentOffset,
      contentSize: contentSize,
      adjustedContentInset: adjustedContentInset
    )
    return TiebaFeedRowBrowserPlan(
      items: items,
      initialIndex: initialIndex,
      mediaIndexes: mediaIndexes,
      transition: TiebaPhotoTransition(
        frame: reveal.frame,
        contextTitle: browserContextTitle(for: row)
      ),
      scrollDelta: reveal.scrollDelta
    )
  }

  /// 揭示移位计划：源图被顶栏（safeAreaTop + NAV_BAR_H）或屏底
  /// （safeAreaBottom + 16pt 内的安全区）遮挡时，算出列表需要滚动的量与
  /// 移位后的矩形；未遮挡 → scrollDelta = nil（不滚动，矩形原样）。
  /// 几何与旧实现 guardTop/guardBottom 同源。
  static func revealPlan(
    for windowRect: CGRect,
    in window: UIWindow?,
    contentOffset: CGFloat,
    contentSize: CGSize,
    adjustedContentInset: UIEdgeInsets
  ) -> (frame: CGRect, scrollDelta: CGFloat?) {
    guard let window else { return (windowRect, nil) }
    let insets = window.safeAreaInsets
    let guardTop = insets.top + revealNavBarHeight
    let guardBottom = window.bounds.height - max(insets.bottom, 16)
    let clipTop = windowRect.minY < guardTop
    let clipBottom = windowRect.maxY > guardBottom
    guard clipTop || clipBottom else { return (windowRect, nil) }
    // 目标位移：正 = 内容上移（下一屏），与滚动方向一致。
    let desired = clipTop
      ? windowRect.minY - guardTop
      : windowRect.maxY - guardBottom
    let minOffset = -adjustedContentInset.top
    let maxOffset = max(
      contentSize.height + adjustedContentInset.bottom - window.bounds.height,
      minOffset
    )
    let targetOffset = min(max(contentOffset + desired, minOffset), maxOffset)
    let actual = targetOffset - contentOffset
    guard abs(actual) > 0.5 else { return (windowRect, nil) }
    return (windowRect.offsetBy(dx: 0, dy: -actual), actual)
  }
}
