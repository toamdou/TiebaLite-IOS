import UIKit

/// 帖子「更多」sheet（只读客户端：只保留现有真实动作，不新增未接线入口）。
///
/// 现有动作映射（全部来自 `TiebaThreadMoreSignal.Action`，不丢/不加）：
///   · 浏览：只看楼主（.seeLz）、跳转页码（.jump）
///   · 排序：热门 / 正序 / 倒序（.selectSort，当前档勾选）
///   · 常用：复制链接、分享
/// 旧实现里 `canDelete` 仅随路由兼容传入，只读客户端从未生成编辑/删除/反馈入口；
/// 因此「内容管理 / 内容反馈」分组没有真实动作可映射，不造假项（canDelete 保留构造参数）。
///
/// 点行先收起 sheet；本页 viewDidDisappear（收起转场结束）时经 TiebaThreadMoreSignal
/// 把动作交给帖子页（旧实现事件通道的原生替身）。取消/下滑不投递任何动作。
final class TiebaThreadMoreViewController: UIViewController, TiebaNativeScreen {
  private let threadId: String
  /// 兼容路由参数保留；只读客户端没有删除动作，不生成删除入口。
  private let canDelete: Bool
  private let seeLz: Bool
  private let sort: TiebaThreadSort
  private let sorting = UISegmentedControl(items: TiebaThreadSort.allCases.map(\.title))
  /// 选中动作暂存：等本页 viewDidDisappear（收起转场结束）再经 signal 发出。
  private var pendingAction: TiebaThreadMoreSignal.Action?
  private var isDismissing = false

  init(threadId: String, canDelete: Bool, seeLz: Bool, sort: TiebaThreadSort) {
    self.threadId = threadId
    self.canDelete = canDelete
    self.seeLz = seeLz
    self.sort = sort
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    screenThemeDidChange()
    let title = UILabel()
    title.text = "帖子操作"
    title.font = .preferredFont(forTextStyle: .headline)
    title.adjustsFontForContentSizeCategory = true
    title.accessibilityTraits = .header
    let cancel = UIButton(configuration: .tinted(), primaryAction: UIAction(title: "取消") { [weak self] _ in
      self?.handleCancel()
    })
    cancel.configuration?.cornerStyle = .capsule
    cancel.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    cancel.setContentHuggingPriority(.required, for: .horizontal)
    let heading = UIStackView(arrangedSubviews: [title, cancel])
    heading.alignment = .center
    heading.spacing = 12

    func tile(_ label: String, _ symbol: String, _ id: String, selected: Bool = false) -> UIButton {
      var config = UIButton.Configuration.filled()
      config.title = label
      config.image = UIImage(systemName: symbol)
      config.imagePadding = 8
      config.cornerStyle = .large
      config.baseBackgroundColor = selected ? view.tintColor : .secondarySystemGroupedBackground
      config.baseForegroundColor = selected ? .white : .label
      config.titleAlignment = .center
      config.contentInsets = .init(top: 12, leading: 6, bottom: 12, trailing: 6)
      let button = UIButton(configuration: config)
      button.addAction(UIAction { [weak self] _ in self?.handleRowPress(id) }, for: .touchUpInside)
      if selected { button.accessibilityTraits.insert(.selected) }
      button.heightAnchor.constraint(greaterThanOrEqualToConstant: 60).isActive = true
      return button
    }
    let rows = [
      UIStackView(arrangedSubviews: [tile("只看楼主", seeLz ? "person.fill.checkmark" : "person", "seeLz", selected: seeLz), tile("跳页", "arrow.right.to.line", "jump")]),
      UIStackView(arrangedSubviews: [tile("复制链接", "link", "copyLink"), tile("分享", "square.and.arrow.up", "share")]),
    ]
    for row in rows {
      row.spacing = 10
      row.distribution = .fillEqually
    }
    sorting.selectedSegmentIndex = TiebaThreadSort.allCases.firstIndex(of: sort) ?? UISegmentedControl.noSegment
    sorting.accessibilityLabel = "回复排序"
    sorting.addAction(UIAction { [weak self] _ in
      guard let self, TiebaThreadSort.allCases.indices.contains(self.sorting.selectedSegmentIndex) else { return }
      self.handleSortPick(TiebaThreadSort.allCases[self.sorting.selectedSegmentIndex])
    }, for: .valueChanged)
    let stack = UIStackView(arrangedSubviews: [sorting] + rows)
    stack.axis = .vertical
    stack.spacing = 10
    stack.setCustomSpacing(18, after: sorting)
    let scroll = UIScrollView()
    view.addSubview(heading)
    view.addSubview(scroll)
    scroll.addSubview(stack)
    for element in [heading, scroll, stack] { element.translatesAutoresizingMaskIntoConstraints = false }
    let safe = view.safeAreaLayoutGuide
    let fill = heading.widthAnchor.constraint(equalTo: safe.widthAnchor, constant: -40)
    fill.priority = .defaultHigh
    NSLayoutConstraint.activate([
      heading.topAnchor.constraint(equalTo: safe.topAnchor, constant: 18),
      heading.centerXAnchor.constraint(equalTo: safe.centerXAnchor), fill,
      heading.widthAnchor.constraint(lessThanOrEqualToConstant: 520),
      scroll.leadingAnchor.constraint(equalTo: heading.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: heading.trailingAnchor),
      scroll.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: 16),
      scroll.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
      stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
      stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
      stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
      stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -16),
    ])
    func updateRows() {
      for row in rows { row.axis = row.traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? .vertical : .horizontal }
    }
    updateRows()
    registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (_: UIViewController, _: UITraitCollection) in updateRows() }
  }

  func screenThemeDidChange() {
    guard isViewLoaded else { return }
    view.backgroundColor = TiebaSheetChrome.surfaceColor
    view.tintColor = TiebaChromeTheme.current.tint
  }

  /// 收起转场已结束（viewDidDisappear 在 dismiss 动画完成后才到）才把动作交给
  /// 帖子页：接收侧收到即可直接 present（新窗口不会被收起中的转场静默拒绝）。
  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    guard let action = pendingAction else { return }
    pendingAction = nil
    TiebaThreadMoreSignal.shared.post(threadId: threadId, action: action)
  }

  private func handleRowPress(_ id: String) {
    guard !isDismissing, pendingAction == nil else { return }
    let action: TiebaThreadMoreSignal.Action
    switch id {
    case "seeLz": action = .seeLz
    case "jump": action = .jump
    case "copyLink": action = .copyLink
    case "share": action = .share
    default: return
    }
    isDismissing = true
    pendingAction = action
    dismissSheet()
  }

  /// 仅在选择变化时投递，触觉由接收页在接受操作后统一处理。
  private func handleSortPick(_ option: TiebaThreadSort) {
    guard !isDismissing, pendingAction == nil else { return }
    isDismissing = true
    if option != sort { pendingAction = .selectSort(option) }
    dismissSheet()
  }

  private func handleCancel() {
    guard !isDismissing else { return }
    isDismissing = true
    dismissSheet()
  }

  private func dismissSheet() {
    TiebaNavigator.shared.dismissPresented(animated: true)
  }
}
