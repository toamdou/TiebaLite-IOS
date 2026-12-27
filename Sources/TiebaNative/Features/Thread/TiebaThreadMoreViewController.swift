import UIKit

/// 帖子「更多」sheet（只读客户端：只保留现有真实动作，不新增未接线入口）。
///
/// 统一视觉：TiebaSheetChrome（标题 / 简短说明 / 分组操作列表 / 固定底部取消），
/// 16pt 圆角与抓手由路由表 `/thread/[id]/more` 的 sheet 配置提供。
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
  private var chrome: TiebaSheetChromeView?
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
    view.backgroundColor = TiebaSheetChrome.surfaceColor

    let chrome = TiebaSheetChromeView(
      title: "更多操作",
      subtitle: "",
      cancelTitle: "取消"
    )
    chrome.translatesAutoresizingMaskIntoConstraints = false
    chrome.onCancel = { [weak self] in self?.handleCancel() }
    view.addSubview(chrome)
    NSLayoutConstraint.activate([
      chrome.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      chrome.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      chrome.topAnchor.constraint(equalTo: view.topAnchor),
      chrome.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])
    self.chrome = chrome

    chrome.addSection(title: "常用", rows: [
      TiebaSheetActionRow(configuration: TiebaSheetRowConfiguration(
        title: "复制链接", iconName: "link"
      )) { [weak self] in self?.handleRowPress("copyLink") },
      TiebaSheetActionRow(configuration: TiebaSheetRowConfiguration(
        title: "分享", iconName: "square.and.arrow.up"
      )) { [weak self] in self?.handleRowPress("share") },
    ])
    let browsing: [TiebaSheetActionRow] = [
      TiebaSheetActionRow(
        configuration: TiebaSheetRowConfiguration(
          title: "只看楼主",
          iconName: seeLz ? "person.fill" : "person",
          showsCheckmark: true,
          isSelected: seeLz
        )
      ) { [weak self] in self?.handleRowPress("seeLz") },
      TiebaSheetActionRow(
        configuration: TiebaSheetRowConfiguration(
          title: "跳页",
          iconName: "arrow.right.to.line"
        )
      ) { [weak self] in self?.handleRowPress("jump") },
    ]
    chrome.addSection(title: "浏览", rows: browsing)

    // 排序 = 三档直接选（与帖子页排序语义一致），当前档打勾；点选后立即收起并投递动作。
    let sortRows = TiebaThreadSort.allCases.map { option in
      TiebaSheetActionRow(
        configuration: TiebaSheetRowConfiguration(
          title: option.title,
          showsCheckmark: true,
          isSelected: option == sort
        )
      ) { [weak self] in self?.handleSortPick(option) }
    }
    chrome.addSection(title: "排序", rows: sortRows)

    // 初始 0.3 档较低，底部再留一点安全区，让固定取消栏离 sheet 圆角有余量。
    additionalSafeAreaInsets.bottom = TiebaDesignSystem.Space.s
  }

  /// 主题变化（含跟随系统时的实时切换）：sheet 是 in-window presentation，
  /// 不走宿主的 nav chrome，底色/主色/行图标色都要在这里重刷。
  func screenThemeDidChange() {
    guard isViewLoaded else { return }
    view.backgroundColor = TiebaSheetChrome.surfaceColor
    chrome?.applyTheme()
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
