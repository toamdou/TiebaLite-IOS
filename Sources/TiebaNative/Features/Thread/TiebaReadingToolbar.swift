import UIKit

/// 交给系统决定栏高、分组和材质。点赞使用一个按钮，确保图标和计数同时可见。
class TiebaReadingToolbar: UIToolbar {
  private let like = UIButton(type: .system)
  let moreButton = UIBarButtonItem(image: UIImage(systemName: "ellipsis"), style: .plain, target: nil, action: nil)

  func installItems(target: AnyObject, action: Selector, bookmark: UIBarButtonItem? = nil) {
    like.addTarget(target, action: action, for: .touchUpInside)
    let hitHeight = like.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
    hitHeight.priority = .defaultHigh
    NSLayoutConstraint.activate([like.widthAnchor.constraint(greaterThanOrEqualToConstant: 98), hitHeight])
    moreButton.accessibilityLabel = "更多操作"
    var actions = [UIBarButtonItem(customView: like)]
    if let bookmark { actions.append(bookmark) }
    actions.append(UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil))
    actions.append(moreButton)
    items = actions
  }

  func updateLike(_ selected: Bool, count: Int, palette: TiebaFeedRowPalette) {
    var config = UIButton.Configuration.plain()
    config.image = UIImage(systemName: selected ? "heart.fill" : "heart")
    config.title = count > 0 ? TiebaForumFormat.count(count) : nil
    config.imagePadding = 4
    config.titleLineBreakMode = .byTruncatingTail
    config.baseForegroundColor = selected ? palette.liked : nil
    like.configuration = config
    like.accessibilityLabel = selected ? "取消点赞" : "点赞"
    like.accessibilityValue = String(max(0, count))
    like.accessibilityTraits = selected ? [.button, .selected] : .button
  }

  func pinToBottom(of host: UIView) {
    translatesAutoresizingMaskIntoConstraints = false
    host.addSubview(self)
    let safe = host.safeAreaLayoutGuide
    let width = widthAnchor.constraint(equalTo: safe.widthAnchor)
    width.priority = UILayoutPriority(999)
    NSLayoutConstraint.activate([
      width, widthAnchor.constraint(lessThanOrEqualToConstant: TiebaLayout.maxContentWidth),
      centerXAnchor.constraint(equalTo: safe.centerXAnchor),
      bottomAnchor.constraint(equalTo: safe.bottomAnchor),
    ])
  }
}
