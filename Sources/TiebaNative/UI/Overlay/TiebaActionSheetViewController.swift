// TiebaActionSheetViewController —— 统一自绘操作菜单弹层（替代 UIAlertController.actionSheet）。
//
// 统一结构：标题 / 简短说明（可选） / 操作行列表 / 固定底部取消；
// 普通操作中性色，危险操作低饱和红并自动归到列表底部；
// 视觉复用 TiebaSheetChrome（16pt 圆角 + 抓手 + 中性表面 + 轻分隔线，无玻璃/阴影）。
//
// 语义：点任意操作后收起，收起动画结束再回调（避免在转场中 present 撞车）；
//       点取消/下滑不触发任何操作回调；每个操作仅触发一次。
// iPad：pageSheet 居中、内容列 ≤ 420，不依赖 popover 锚点。

import UIKit

@MainActor
final class TiebaActionSheetViewController: UIViewController, UISheetPresentationControllerDelegate {
  func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
    guard !finished else { return }
    finished = true
    onCancel?()
  }
  struct Action {
    let title: String
    let iconName: String?
    let isDestructive: Bool
    let onSelect: () -> Void

    init(
      title: String,
      iconName: String? = nil,
      isDestructive: Bool = false,
      onSelect: @escaping () -> Void
    ) {
      self.title = title
      self.iconName = iconName
      self.isDestructive = isDestructive
      self.onSelect = onSelect
    }
  }

  private let sheetTitle: String
  private let message: String?
  private let actions: [Action]
  private let cancelTitle: String
  private let onCancel: (() -> Void)?
  private var chrome: TiebaSheetChromeView?
  private var finished = false

  init(
    title: String,
    message: String? = nil,
    actions: [Action],
    cancelTitle: String = "取消",
    onCancel: (() -> Void)? = nil
  ) {
    self.sheetTitle = title
    self.message = message
    self.actions = actions
    self.cancelTitle = cancelTitle
    self.onCancel = onCancel
    super.init(nibName: nil, bundle: nil)
    TiebaSheetChrome.configureSheetPresentation(
      for: self,
      detents: [.medium(), .large()],
      selectedDetentIdentifier: .medium
    )
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// 便捷入口：统一呈现。返回控制器便于调用方管理/测试。
  @discardableResult
  static func present(
    title: String,
    message: String? = nil,
    actions: [Action],
    cancelTitle: String = "取消",
    from presenter: UIViewController,
    onCancel: (() -> Void)? = nil
  ) -> TiebaActionSheetViewController {
    let controller = TiebaActionSheetViewController(
      title: title,
      message: message,
      actions: actions,
      cancelTitle: cancelTitle,
      onCancel: onCancel
    )
    presenter.present(controller, animated: true)
    return controller
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = TiebaSheetChrome.surfaceColor
    title = sheetTitle

    let chrome = TiebaSheetChromeView(
      title: sheetTitle,
      subtitle: message,
      cancelTitle: cancelTitle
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

    // 危险操作统一放列表底部（普通操作保持调用方传入顺序）。
    let ordered = actions.filter { !$0.isDestructive } + actions.filter { $0.isDestructive }
    let rows = ordered.map { action in
      TiebaSheetActionRow(
        configuration: TiebaSheetRowConfiguration(
          title: action.title,
          iconName: action.iconName,
          isDestructive: action.isDestructive
        )
      ) { [weak self] in
        self?.handleSelect(action)
      }
    }
    chrome.addSection(title: nil, rows: rows)
  }

  private func handleSelect(_ action: Action) {
    guard !finished else { return }
    finished = true
    chrome?.setCancelEnabled(false)
    let handler = action.onSelect
    dismiss(animated: true) {
      handler()
    }
  }

  private func handleCancel() {
    guard !finished else { return }
    finished = true
    let handler = onCancel
    dismiss(animated: true) {
      handler?()
    }
  }
}
