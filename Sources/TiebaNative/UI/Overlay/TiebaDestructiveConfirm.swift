// TiebaDestructiveConfirm —— 统一危险/删除/屏蔽确认弹层。
//
// 结构：标题 / 简短说明 / 危险确认行（低饱和红，位于操作列表底部） / 固定底部中性取消。
// 视觉：复用 TiebaSheetChrome（16pt 圆角、抓手、中性 elevated 表面、无玻璃/阴影）。
// 语义：确认/取消回调各最多触发一次；点确认时播放 "destructive" 场景触觉；
//       下滑/点取消不触发确认；登录/权限等业务守卫留在调用方，不在此处猜测。
// iPad：system pageSheet 居中、内容列 ≤ 420；不依赖 popover 锚点（不会因缺锚点崩溃）。

import UIKit

@MainActor
final class TiebaDestructiveConfirmViewController: UIViewController, UISheetPresentationControllerDelegate {
  func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
    guard !didFinish else { return }
    didFinish = true
    onCancel?()
  }
  private let confirmTitleText: String
  private let messageText: String?
  private let confirmActionTitle: String
  private let cancelActionTitle: String
  private let onConfirm: () -> Void
  private let onCancel: (() -> Void)?
  private var chrome: TiebaSheetChromeView?
  private var confirmRow: TiebaSheetRowControl?
  private var didFinish = false

  init(
    title: String,
    message: String? = nil,
    confirmTitle: String,
    cancelTitle: String = "取消",
    onConfirm: @escaping () -> Void,
    onCancel: (() -> Void)? = nil
  ) {
    self.confirmTitleText = title
    self.messageText = message
    self.confirmActionTitle = confirmTitle
    self.cancelActionTitle = cancelTitle
    self.onConfirm = onConfirm
    self.onCancel = onCancel
    super.init(nibName: nil, bundle: nil)
    TiebaSheetChrome.configureSheetPresentation(
      for: self,
      detents: TiebaSheetChrome.compactDetents,
      selectedDetentIdentifier: TiebaSheetChrome.compactDetentIdentifier
    )
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = TiebaSheetChrome.surfaceColor
    title = confirmTitleText

    let chrome = TiebaSheetChromeView(
      title: confirmTitleText,
      subtitle: messageText,
      cancelTitle: cancelActionTitle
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

    let rows = chrome.addSection(
      title: nil,
      rows: [
        TiebaSheetActionRow(
          configuration: TiebaSheetRowConfiguration(
            title: confirmActionTitle,
            isDestructive: true
          )
        ) { [weak self] in
          self?.handleConfirm()
        }
      ]
    )
    confirmRow = rows.first
  }

  private func handleConfirm() {
    guard !didFinish else { return }
    didFinish = true
    disableActions()
    TiebaSceneHaptics.fire("destructive")
    let handler = onConfirm
    dismiss(animated: true) {
      handler()
    }
  }

  private func handleCancel() {
    guard !didFinish else { return }
    didFinish = true
    disableActions()
    let handler = onCancel
    dismiss(animated: true) {
      handler?()
    }
  }

  private func disableActions() {
    chrome?.setCancelEnabled(false)
    confirmRow?.isEnabled = false
  }
}

/// 确认弹层门面：一行调用统一呈现。
@MainActor
enum TiebaDestructiveConfirm {
  /// - Parameters:
  ///   - title: 标题（如「移除屏蔽项」「解除云端黑名单」）。
  ///   - message: 简短说明（可为 nil；不写长段落）。
  ///   - confirmTitle: 危险确认按钮文案（如「删除」「解除」）。
  ///   - cancelTitle: 中性取消文案（默认「取消」）。
  ///   - presenter: 呈现宿主（保留调用方原有登录/权限守卫）。
  ///   - onConfirm: 确认后回调（仅一次；在收起动画完成后调用）。
  ///   - onCancel: 点底部取消后回调（可选；确认不会触发；下滑关闭不触发）。
  /// - Returns: 已呈现的确认控制器。
  @discardableResult
  static func present(
    title: String,
    message: String? = nil,
    confirmTitle: String,
    cancelTitle: String = "取消",
    from presenter: UIViewController,
    onConfirm: @escaping () -> Void,
    onCancel: (() -> Void)? = nil
  ) -> TiebaDestructiveConfirmViewController {
    let controller = TiebaDestructiveConfirmViewController(
      title: title,
      message: message,
      confirmTitle: confirmTitle,
      cancelTitle: cancelTitle,
      onConfirm: onConfirm,
      onCancel: onCancel
    )
    presenter.present(controller, animated: true)
    return controller
  }
}
