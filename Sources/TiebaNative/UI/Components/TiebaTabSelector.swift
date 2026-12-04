// 标签选择器（**原生外观**）：几何、标题排版、选中块、点击命中、无障碍全部交还
// UISegmentedControl 自己画，本类只做三件事：
//   ① 把系统选中块 / 标题颜色映射到调用方自定义的观感（公开 API：selectedSegmentTintColor
//      + setTitleTextAttributes）；
//   ② 给系统默认标题换一档**可缩放**的系统字体（跟随 Dynamic Type 与 App 内界面字号）；
//   ③ 保留"手势驱动"的进度入口：把横滑分页的连续 position 折成系统选中的离散项。
//
// 2026-10 审查 P0（原实现的问题，已全部删除）：
//   · `selectedSegmentTintColor = .clear` + 四态 setTitleTextAttributes(clear) 把系统自绘的
//     标题与选中块全设透明，再叠一层**自绘 indicator**与**每项两份 UILabel**做交叉淡化——
//     等于把系统控件掏空再手绘一套：
//       - 自绘的选中底在浅色下是纯白、深色下是 white@0.16（硬编码，不跟系统材质走），
//         在彩色导航区/深色底上要么发灰要么发白，和原生分段控件观感完全不一样；
//       - 每项两份 UILabel 共 2N 个视图，配上 layoutSubviews 里每趟 bringSubviewToFront，
//         转场/滚动时是额外布局与图层开销，还会盖住系统自带的点击命中区域；
//       - 固定 13pt 字体（TiebaSimpleText.font(size:13)）不随系统 Dynamic Type 缩放，
//         本身就违反全仓"字号必须走可缩放字体"的约定。
//   · 新代码 / iOS 26+ 调用方**直接用原生 UISegmentedControl**（系统已能做分段控件的
//     正确观感与动画）；本类只作为既有调用方在 iOS 17–25 上的回退壳（为兼容保留的
//     `indicatorColor` 等旧属性名，语义已改为"自定义系统选中块/标题颜色"）。
//
// 本类**不碰任何私有子视图层级**，只使用公开 API。
import UIKit

/// iOS 26+ 一律用**原生 `UISegmentedControl`**：系统已能给出正确的分段观感（液态玻璃、
/// 选中块、按压反馈）与动画，新代码不要再用本类。本类只作为既有调用方在 **iOS 17–25**
/// 上的回退壳：不自绘任何选中块/指示器/标题，只把颜色与可缩放字体映射到系统 API。
/// 外部 API（`select(_:animated:)` / `switchPosition` / `slideDuration` / `indicatorColor`
/// 等）保持不变，调用方无需按系统版本分支。
final class TiebaTabSelector: UISegmentedControl {
  /// 连续位置：i = 第 i 项完全选中，i+0.5 = i 与 i+1 各半。
  /// 原生控件只能展示离散选中项，这里只在跨越中点时同步 `selectedSegmentIndex`；
  /// 属性保留是给调用方（横滑分页回灌进度）的既有协议。
  private(set) var switchPosition: CGFloat = 0
  /// 点选后滑到目标项的时长（**兼容保留**：自绘指示器已删，原生控件的选中切换
  /// 由系统直接落定；保留该属性只为既有调用方（TiebaForumHeaderView:791 按
  /// Reduce Motion 写 0/常规时长）继续编译，写入不再驱动任何自绘动画）。
  var slideDuration: Double = 0.25
  /// 选中项回调（系统 .valueChanged 之后）。
  var onSelect: ((Int) -> Void)?

  /// 自定义系统选中块颜色（旧名 indicatorColor 为兼容调用方保留）。
  /// nil = 用系统默认（随系统色调与材质走，推荐）。
  var indicatorColor: UIColor? = nil {
    didSet { selectedSegmentTintColor = indicatorColor }
  }
  /// 自定义选中标题颜色。nil = 系统默认。
  var selectedTextColor: UIColor? = nil {
    didSet { applyTitleAttributes() }
  }
  /// 自定义未选中标题颜色。nil = 系统默认。
  var normalTextColor: UIColor? = nil {
    didSet { applyTitleAttributes() }
  }

  init(items: [String]) {
    super.init(items: items)
    // 原生选中块/标题颜色由下方属性映射；系统默认字体换成可缩放系统字体。
    applyTitleAttributes()
    addTarget(self, action: #selector(handleValueChanged), for: .valueChanged)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// 系统可缩放字体：footnote（13pt 基准）× 系统 Dynamic Type × App 内界面字号。
  /// 只在标题颜色/字号需要变化时调用（init 与 trait 变化各一次，不在布局里刷）。
  private func applyTitleAttributes() {
    let font = TiebaSimpleText.uiFont(style: .footnote, weight: .medium)
    var normal: [NSAttributedString.Key: Any] = [.font: font]
    var selected: [NSAttributedString.Key: Any] = [.font: font]
    if let normalTextColor { normal[.foregroundColor] = normalTextColor }
    if let selectedTextColor { selected[.foregroundColor] = selectedTextColor }
    setTitleTextAttributes(normal, for: .normal)
    setTitleTextAttributes(normal, for: .highlighted)
    setTitleTextAttributes(selected, for: .selected)
    setTitleTextAttributes(selected, for: [.selected, .highlighted])
    selectedSegmentTintColor = indicatorColor
  }

  // Dynamic Type / 深浅色变化时刷新标题字体与颜色（系统不会替自定义属性重算）。
  override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
    super.traitCollectionDidChange(previousTraitCollection)
    guard
      traitCollection.preferredContentSizeCategory
        != previousTraitCollection?.preferredContentSizeCategory
    else { return }
    applyTitleAttributes()
  }

  // MARK: - 对外

  /// 程序化选中。`animated` 参数为兼容保留：原生 UISegmentedControl 的选中切换由系统
  /// 直接落定，没有"指示器滑过去"的中间态可播（自绘指示器已删）。
  func select(_ index: Int, animated: Bool) {
    guard index >= 0, index < numberOfSegments else { return }
    switchPosition = CGFloat(index)
    if selectedSegmentIndex != index { selectedSegmentIndex = index }
  }

  /// 手势驱动：把「页面切换进度」直接灌进来。
  /// 原生控件只在跨过相邻项中点时改变选中项（正好是横滑分页翻页的手感），
  /// 不再做连续矩形插值（自绘指示器已删）。
  func setSwitchPosition(_ position: CGFloat, isDragging: Bool) {
    switchPosition = min(max(position, 0), CGFloat(max(numberOfSegments - 1, 0)))
    let rounded = Int(switchPosition.rounded())
    if rounded != selectedSegmentIndex {
      selectedSegmentIndex = rounded
    }
  }

  @objc private func handleValueChanged() {
    let index = selectedSegmentIndex
    guard index >= 0, index < numberOfSegments else { return }
    switchPosition = CGFloat(index)
    onSelect?(index)
  }
}
