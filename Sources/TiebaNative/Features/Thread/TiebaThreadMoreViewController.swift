import UIKit

/// 帖子「更多」sheet（旧实现）：只读客户端只保留
/// 浏览、排序、跳页、分享；canDelete 仍随路由兼容传入，但不再生成删除入口。
///
/// 点行先收起 sheet；本页 viewDidDisappear（收起转场结束）时经 TiebaThreadMoreSignal
/// 把动作交给帖子页（旧实现事件通道的原生替身）。
final class TiebaThreadMoreViewController: UIViewController, TiebaNativeScreen {
  private let threadId: String
  private let seeLz: Bool
  private let sort: TiebaThreadSort
  private let form = TiebaFormListView(frame: .zero)
  /// 选中动作暂存：等本页 viewDidDisappear（收起转场结束）再经 signal 发出。
  private var pendingAction: TiebaThreadMoreSignal.Action?

  init(threadId: String, canDelete: Bool, seeLz: Bool, sort: TiebaThreadSort) {
    self.threadId = threadId
    self.seeLz = seeLz
    self.sort = sort
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    form.translatesAutoresizingMaskIntoConstraints = false
    form.onRowPress = { [weak self] id in self?.handleRowPress(id) }
    form.onPick = { [weak self] group, value in
      guard group == "sort" else { return }
      self?.handleSortPick(value)
    }
    view.addSubview(form)
    NSLayoutConstraint.activate([
      form.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      form.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      form.topAnchor.constraint(equalTo: view.topAnchor),
      form.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])
    applyTheme()
    // 初始 0.3 档较低，表格底部紧贴 sheet 圆角；留一点额外底部安全区，
    // 让滚到底时最后一行（分享）能完整露出，不被圆角/手势条压住。
    additionalSafeAreaInsets.bottom = 16
  }

  /// 主题变化（含跟随系统时的实时切换）：sheet 是 in-window presentation，
  /// 不走宿主的 nav chrome，底色/主色/行图标色都要在这里现取重刷。
  func screenThemeDidChange() {
    guard isViewLoaded else { return }
    applyTheme()
  }

  private func applyTheme() {
    let theme = TiebaChromeTheme.current
    view.backgroundColor = theme.groupedBackground
    view.tintColor = theme.tint
    form.isDark = theme.dark
    form.tintHex = TiebaSettingsForm.tintHex(dark: theme.dark)
    form.applyThemeAppearance()
    let next = sections()
    if next != form.sections { form.sections = next }
  }

  private func sections() -> [TiebaFormSection] {
    let browsing = [
      TiebaFormRow(
        id: "seeLz",
        kind: .link,
        title: seeLz ? "只看楼主（开启）" : "只看楼主",
        icon: seeLz ? "person.fill" : "person",
        iconTint: TiebaChromeTheme.current.tint
      ),
      TiebaFormRow(
        id: "jump",
        kind: .link,
        title: "跳转页码",
        icon: "arrow.right.to.line",
        iconTint: TiebaChromeTheme.current.tint
      ),
    ]
    // 排序 = 三档直接选（与帖子页那颗药丸同一套语义），当前档打勾；不再是"点一次换一档"。
    let sortRows = TiebaThreadSort.allCases.map { option in
      TiebaFormRow(
        id: "sort",
        kind: .option,
        title: option.title,
        value: String(option.rawValue),
        selected: option == sort
      )
    }
    let actions = [
      TiebaFormRow(
        id: "share",
        kind: .link,
        title: "分享",
        icon: "square.and.arrow.up",
        iconTint: TiebaChromeTheme.current.tint
      )
    ]
    return [
      TiebaFormSection(title: "浏览", rows: browsing),
      TiebaFormSection(title: "排序", rows: sortRows),
      TiebaFormSection(title: "分享", rows: actions),
    ]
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
    TiebaSceneHaptics.fire("press")
    switch id {
    case "seeLz": pendingAction = .seeLz
    case "jump": pendingAction = .jump
    case "share": pendingAction = .share
    default: break
    }
    TiebaNavigator.shared.dismissPresented(animated: true)
  }

  /// 排序档位（option 行的 value = TiebaThreadSort 的 rawValue）。选的就是当前档
  /// 也不必特判：收起后由帖子页按"同档不重载"处理。
  private func handleSortPick(_ value: String) {
    TiebaSceneHaptics.fire("press")
    pendingAction = .selectSort(TiebaThreadSort(rawValue: Int(value) ?? -1) ?? .hot)
    TiebaNavigator.shared.dismissPresented(animated: true)
  }
}
