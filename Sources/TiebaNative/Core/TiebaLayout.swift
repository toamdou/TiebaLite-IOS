// TiebaLite — 布局量化（TiebaLayout）
//
// 行宽 0.5pt 量化契约：各度量族与集合布局必须逐位一致，否则宽度闸门拒绝命中、
// 新宽度下查不到行高（只有可见窗口能当场同步补测）。全仓唯一实现，任何文件都不要
// 再抄公式（0.5pt 抖动不换页）。
//
// 内容列对齐：iPhone / 横屏 / iPad 分栏共用同一条 16pt 页面边距与最大 700pt 居中列
// （`horizontalContentInset` / `columnInset` / `centeredContentFrame`）。各列表的
// horizontalInset 必须从这里取；shell 宿主只负责把内容让进 safeArea（iPad 侧边栏
// 展开时 safeArea 已含侧栏宽度），两者配合保证各端左边线一致。
// 底部遮挡：Tab Bar / 浮动操作条 / Toast 的最后一条内容安全留白统一走
// `bottomContentInset` / `scrollBottomInset`，不在各页再写魔法数。

import CoreGraphics
import UIKit

public nonisolated enum TiebaLayout {
  /// 行宽量化（也叫 itemWidth / containerWidth 的量化口径）。
  public static func quantize(_ width: CGFloat) -> CGFloat {
    (width * 2).rounded() / 2
  }

  /// 内容列最大宽度。iPad 横竖屏下容器宽到 1000pt+，正文行宽跟着拉满会变成
  /// 一句 60 个汉字（眼睛跟不住、图片也被拉成大板），所以超过这条线的宽度
  /// 平分给左右外边距，整列居中——各列表的 horizontalInset 按此推导。
  public static let maxContentWidth: CGFloat = 700

  /// 语义别名：与 `maxContentWidth` 同值（规范区间 680–700）。
  public static let contentMaxWidth: CGFloat = maxContentWidth

  /// 页面左右边距（= 16pt 网格；全屏唯一对齐线）。
  public static let pageMargin: CGFloat = TiebaDesignSystem.Space.m

  /// 内容列最大宽度的旧名兼容别名。
  public static let contentColumnMaxWidth: CGFloat = maxContentWidth

  /// 底部浮动条（toast 胶囊 / 帖子页浮动胶囊）的最大宽度：按内容自撑的条
  /// 若仍以视图宽定上限，iPad 上会拉成 700pt+ 的长条。胶囊自身 intrinsic 上限
  /// 356（文案 300 + 内白 32 + 指示器 24），取 360 让最长文案完整。
  public static let floatingMaxWidth: CGFloat = 360

  /// 模态弹窗（更新弹窗等）最大宽度：iPad 上已窄于可读宽度，不拉成长条。
  public static let modalMaxWidth: CGFloat = 420

  /// 居中列的水平内缩：容器宽超出 maxContentWidth 时把差额平分到两侧。
  ///
  /// 全仓唯一实现。行列表与骨架屏必须用同一个值，否则首帧（骨架）与数据落地
  /// （真实行）的列宽不一致——用户报的"进帖卡片先放大到全屏再闪回正确位置"
  /// 就是 Hero 目标卡挂在骨架里、按全宽算了一次。`minimum` = 调用方声明的下限。
  public static func columnInset(for containerWidth: CGFloat, minimum: CGFloat = 0) -> CGFloat {
    max(minimum, (containerWidth - maxContentWidth) / 2)
  }

  /// 页面内容左右内缩：至少 16pt 页面边距，宽屏时按最大 700pt 居中列推导。
  /// 页面 / 列表 / 骨架统一读这个值，保证 iPhone 横屏、iPad 分栏中线一致。
  public static func horizontalContentInset(
    for containerWidth: CGFloat,
    pageMargin: CGFloat = TiebaLayout.pageMargin
  ) -> CGFloat {
    columnInset(for: containerWidth, minimum: pageMargin)
  }

  /// 内容列实际可用宽度（容器宽 − 两侧内缩；下限 0）。
  public static func contentColumnWidth(
    for containerWidth: CGFloat,
    pageMargin: CGFloat = TiebaLayout.pageMargin
  ) -> CGFloat {
    max(containerWidth - horizontalContentInset(for: containerWidth, pageMargin: pageMargin) * 2, 0)
  }

  /// 居中内容列在给定 bounds 中的 frame（只缩水平方向，垂直保持原 bounds）。
  public static func centeredContentFrame(
    in bounds: CGRect,
    maxWidth: CGFloat = TiebaLayout.maxContentWidth,
    pageMargin: CGFloat = TiebaLayout.pageMargin
  ) -> CGRect {
    let width = max(min(bounds.width, maxWidth), 0)
    let inset = max(pageMargin, (bounds.width - width) / 2)
    return CGRect(
      x: bounds.minX + inset,
      y: bounds.minY,
      width: max(bounds.width - inset * 2, 0),
      height: bounds.height
    )
  }

  // MARK: - 安全区 / 底部遮挡留白

  /// 列表底部内容留白：保证最后一条内容不被 Tab Bar、悬浮操作栏或 home indicator 遮挡。
  /// - Parameters:
  ///   - safeAreaBottom: 视图/滚动视图底部安全区（已含系统 Tab Bar 占位时不要再重复传入）。
  ///   - accessoryHeight: 额外悬浮操作栏 / 浮动胶囊高度（0 = 无）。
  ///   - spacing: 末条之后的内容呼吸留白，默认页面级 24pt。
  public static func bottomContentInset(
    safeAreaBottom: CGFloat,
    accessoryHeight: CGFloat = 0,
    spacing: CGFloat = TiebaDesignSystem.Space.l
  ) -> CGFloat {
    max(safeAreaBottom, 0) + max(accessoryHeight, 0) + max(spacing, 0)
  }

  /// 未自动折进安全区的额外底部留白（`contentInsetAdjustmentBehavior = .automatic` 时
  /// 的 `contentInset.bottom` 增量）：只加悬浮操作栏 + 呼吸留白，不与系统安全区重复叠加。
  public static func extraBottomInset(
    accessoryHeight: CGFloat = 0,
    spacing: CGFloat = TiebaDesignSystem.Space.l
  ) -> CGFloat {
    max(accessoryHeight, 0) + max(spacing, 0)
  }

  /// 视图级底部留白（safeAreaInsets.bottom + 额外操作栏 + 呼吸留白）。
  @MainActor
  public static func bottomContentInset(
    for view: UIView,
    accessoryHeight: CGFloat = 0,
    spacing: CGFloat = TiebaDesignSystem.Space.l
  ) -> CGFloat {
    bottomContentInset(
      safeAreaBottom: view.safeAreaInsets.bottom,
      accessoryHeight: accessoryHeight,
      spacing: spacing
    )
  }

  /// 滚动视图底部内容留白（按 scrollView 自身安全区 + 额外悬浮操作栏计算）。
  /// 适用于 `contentInsetAdjustmentBehavior = .never`、自己管理内白的滚动容器。
  @MainActor
  public static func scrollBottomInset(
    for scrollView: UIScrollView,
    accessoryHeight: CGFloat = 0,
    spacing: CGFloat = TiebaDesignSystem.Space.l
  ) -> CGFloat {
    bottomContentInset(
      safeAreaBottom: scrollView.safeAreaInsets.bottom,
      accessoryHeight: accessoryHeight,
      spacing: spacing
    )
  }

  /// 把计算好的底部留白落到滚动视图（contentInset 与滚动条内白同步，幂等写入）。
  /// 调用方按需在 `viewSafeAreaInsetsDidChange` / `viewDidLayoutSubviews` 重算。
  @MainActor
  @discardableResult
  public static func applyBottomContentInset(
    to scrollView: UIScrollView,
    accessoryHeight: CGFloat = 0,
    spacing: CGFloat = TiebaDesignSystem.Space.l
  ) -> CGFloat {
    let inset = scrollBottomInset(for: scrollView, accessoryHeight: accessoryHeight, spacing: spacing)
    if abs(scrollView.contentInset.bottom - inset) > 0.5 {
      scrollView.contentInset.bottom = inset
    }
    if abs(scrollView.verticalScrollIndicatorInsets.bottom - inset) > 0.5 {
      scrollView.verticalScrollIndicatorInsets.bottom = inset
    }
    return inset
  }

  /// Tab Bar 实际重叠 + 安全区 + 可选悬浮操作栏 + 呼吸留白的底部总留白。
  /// iOS 26 悬浮底栏可能超出系统安全区，按 tabBar frame 与页面底边真实重叠补足，
  /// 避免最后一条内容被底栏或浮动条压住。
  @MainActor
  public static func bottomOverlayInset(
    in view: UIView,
    tabBarController: UITabBarController?,
    accessoryHeight: CGFloat = 0,
    spacing: CGFloat = TiebaDesignSystem.Space.l
  ) -> CGFloat {
    let safeBottom = max(view.safeAreaInsets.bottom, 0)
    var tabOverlap: CGFloat = 0
    if let tabBar = tabBarController?.tabBar, tabBar.window != nil, !tabBar.isHidden {
      let frame = tabBar.convert(tabBar.bounds, to: view)
      if frame.height > 0 {
        tabOverlap = max(0, view.bounds.maxY - frame.minY)
      }
    }
    let base = max(safeBottom, tabOverlap)
    return base + max(accessoryHeight, 0) + max(spacing, 0)
  }
}
