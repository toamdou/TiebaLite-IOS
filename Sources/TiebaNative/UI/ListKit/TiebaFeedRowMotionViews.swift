// 从 TiebaFeedRowView.swift 拆出（H10 千行文件拆分）：主类之前的独立类型（整类型逐字搬运，仅下列声明放宽访问级）。
// 主类留在原文件：它的扩展要用到类内 private，同文件才合法。
// 后续按类型再拆（H10 续）：可访问元素 / 菜单钮 / 角标 / 媒体单元 / 操作栏 / 静态文字画布
// 已迁到 Motion/ 目录，本文件只留跨类型共用的辅助（取图、弹簧令牌、触觉 id、角标底色）。

import UIKit
import Nuke
import NukeExtensions


// 语义色板在 TiebaRowMetrics.swift 的 TiebaFeedRowPalette：默认值与本节旧
// 静态常量逐一相同，上层经 TiebaListView 的 themeColors 入参下发实际主题
// （非默认主题的 primary/chip/onChip 由此生效；行视图不再是"只有默认蓝"）。

// MARK: - 行内图片加载（Nuke 共享管线）

private final class TiebaFeedRetryButton: UIButton {}

extension TiebaFeedRowModel {
  func mediaMaxPixel(at index: Int? = nil, scale: CGFloat) -> CGFloat {
    if let index {
      let size = plan.mediaItemFrames[index].size
      return max(size.width, size.height) * scale
    }
    return max(bodyColumnWidth, singleMediaHeight ?? 0) * scale
  }
}

extension TiebaFeedRowMediaItemView {
  var feedRetryButton: UIButton? { subviews.last { $0 is TiebaFeedRetryButton } as? UIButton }

  private func represents(_ url: URL, in row: TiebaFeedRowView) -> Bool {
    guard let model = row.model, !model.disableImages, !model.showsVideoPoster,
          !isHidden, isDescendant(of: row) else { return false }
    if self === row.singleMediaView { return model.media.first?.url == url }
    guard let index = row.stripItems.firstIndex(where: { $0 === self }),
          model.media.indices.contains(index) else { return false }
    return model.media[index].url == url
  }

  fileprivate func showFeedRetry(url: URL, maxPixel: CGFloat) {
    var ancestor = superview
    while let view = ancestor, !(view is TiebaFeedRowView) { ancestor = view.superview }
    guard let row = ancestor as? TiebaFeedRowView, represents(url, in: row) else { return }
    feedRetryButton?.removeFromSuperview()
    let button = TiebaFeedRetryButton(frame: bounds)
    button.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    button.backgroundColor = .secondarySystemBackground
    button.layer.cornerRadius = TiebaFeedRowLayout.cardMediaCornerRadius
    button.setTitle("点按重试", for: .normal)
    button.setTitleColor(.label, for: .normal)
    button.setTitleColor(.secondaryLabel, for: .highlighted)
    button.titleLabel?.font = .preferredFont(forTextStyle: .footnote)
    button.titleLabel?.adjustsFontSizeToFitWidth = true
    button.accessibilityLabel = "图片加载失败，重试"
    button.addAction(UIAction { [weak self, weak row, weak button] _ in
      guard let self, let button, button.superview === self, let row,
            self.represents(url, in: row) else { return }
      button.removeFromSuperview()
      row.updateAccessibilityElements()
      self.load(url: url, maxPixel: maxPixel)
    }, for: .touchUpInside)
    addSubview(button)
    row.updateAccessibilityElements()
  }
}

/// 行内图片统一入口：Nuke 管线（Referer + 内存/磁盘缓存 + 同 URL 合并）按目标
/// 像素下采样（fit inside，长边 ≤ maxPixel）。复用/换行必须 cancelRequest(for:)
///（任务关联在视图上，取消后回调不再投递；重复 load 也会先取消旧任务）。
// 访问级 private → internal（H10 拆分，Lead 裁决 B）：主类 `TiebaFeedRowView` 也调它装图，
// 拆分后跨文件 private 不可见。本条不在最初清点的 8 处里 —— `@MainActor` 写在 `private` 前，首轮扫描漏了。
@MainActor func tiebaLoadRowImage(
  url: URL?,
  maxPixel: CGFloat,
  into imageView: UIImageView,
  isFeedMedia: Bool = false,
  completion: (@MainActor @Sendable (Bool) -> Void)? = nil
) {
  let request = url.map { url -> ImageRequest in
    if isFeedMedia { return TiebaNuke.listRequest(url: url, maxPixel: maxPixel, mode: .fit) }
    return ImageRequest(url: TiebaNuke.secureURL(url))
  }
  loadImage(
    with: request,
    options: isFeedMedia ? TiebaNuke.options(processor: nil) : TiebaNuke.options(maxPixel: maxPixel, mode: .fit),
    into: imageView
  ) { [weak imageView] result in
    if case .success = result {
      completion?(true)
    } else {
      completion?(false)
      if let url, let media = imageView?.superview as? TiebaFeedRowMediaItemView {
        media.showFeedRetry(url: url, maxPixel: maxPixel)
      }
    }
  }
}

nonisolated enum TiebaFeedRowMotion {
  static let collapseDuration: CFTimeInterval = 0.24
}

// MARK: - 行内触觉

/// 行内触觉全部走全仓唯一的场景表 / 播放器（TiebaSceneHaptics / TiebaHaptics）：
/// 行内不再自建 CHHapticEngine（否则设置页的「长按弹出大图 / 点赞蓄力」档位失效）。
/// 点赞蓄力的播放器 id 与设置页 hapticsRealtimeStyles 的键同名。
// 访问级 private → internal（H10 拆分，Lead 裁决 B）：enum 被留在 TiebaFeedRowView.swift 的主类 TiebaFeedRowView 引用，
// 拆分后跨文件 private 不可见；只放宽这一处，其余成员访问级不动。
enum TiebaFeedRowHapticIds {
  /// 点赞蓄力连续播放器（旧实现 likeCharge；档位读 hapticsRealtimeStyles）。
  static let likeCharge = "likeCharge"
  /// 旧实现 CHARGE_INTENSITY / CHARGE_SHARPNESS 常量。
  static let chargeIntensity = 0.3
  static let chargeSharpness = 0.25
}

// MARK: - 深色小角标（长图 / GIF / 计数）

/// 角标底色常量：旧实现媒体页的 rgba(0,0,0,0.55) 与 11pt semibold 白字，
/// 明暗主题同值（不随主题 token 走）。
/// 共用方：Motion/TiebaFeedRowBadgeView.swift（角标底色）与 TiebaFeedRowView（信息流计数条）。
// 访问级 private → internal（H10 拆分，Lead 裁决 B）：let 被留在 TiebaFeedRowView.swift 的主类 TiebaFeedRowView 引用，
// 拆分后跨文件 private 不可见；只放宽这一处，其余成员访问级不动。
let tiebaBadgeBackground = UIColor.black.withAlphaComponent(0.55)
