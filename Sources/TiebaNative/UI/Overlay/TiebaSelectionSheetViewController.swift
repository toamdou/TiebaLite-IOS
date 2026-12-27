// TiebaSelectionSheetViewController —— 统一紧凑选择 sheet（排序 / 分类 / 单选项）。
//
// 结构：标题 / 简短说明（可选） / 带当前项勾选的紧凑操作列表 / 固定底部取消。
// 交互：点选任意一项立即触发回调并收起（与既有分类选择 sheet 语义一致，不重复触发）。
// 视觉：复用 TiebaSheetChrome —— 16pt 圆角 + 抓手 + 中性表面 + 轻分隔线，无玻璃/灰块。
// 适配：Dynamic Type（自动增高/滚动，detents medium + large）、暗色、增强对比、
//       VoiceOver（行 = button + selected 特征，标题 header）、iPad 内容列 ≤ 420。

import UIKit

@MainActor
final class TiebaSelectionSheetViewController: UIViewController, UISheetPresentationControllerDelegate {
  func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
    guard !didSelect else { return }
    didSelect = true
    onCancel?()
  }
  struct Option: Equatable {
    let id: String
    let title: String
    let iconName: String?

    init(id: String, title: String, iconName: String? = nil) {
      self.id = id
      self.title = title
      self.iconName = iconName
    }
  }

  private let sheetTitle: String
  private let message: String?
  private let options: [Option]
  private let selectedId: String?
  private let cancelTitle: String
  private let onSelect: (String) -> Void
  private let onCancel: (() -> Void)?
  private var chrome: TiebaSheetChromeView?
  private var didSelect = false

  init(
    title: String,
    message: String? = nil,
    options: [Option],
    selectedId: String? = nil,
    cancelTitle: String = "取消",
    onSelect: @escaping (String) -> Void,
    onCancel: (() -> Void)? = nil
  ) {
    self.sheetTitle = title
    self.message = message
    self.options = options
    self.selectedId = selectedId
    self.cancelTitle = cancelTitle
    self.onSelect = onSelect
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

  /// 便捷入口：配置好统一呈现并 present。返回控制器便于测试/外部管理。
  @discardableResult
  static func present(
    title: String,
    message: String? = nil,
    options: [Option],
    selectedId: String? = nil,
    cancelTitle: String = "取消",
    from presenter: UIViewController,
    onSelect: @escaping (String) -> Void,
    onCancel: (() -> Void)? = nil
  ) -> TiebaSelectionSheetViewController {
    let controller = TiebaSelectionSheetViewController(
      title: title,
      message: message,
      options: options,
      selectedId: selectedId,
      cancelTitle: cancelTitle,
      onSelect: onSelect,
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

    let rows = options.map { option in
      TiebaSheetActionRow(
        configuration: TiebaSheetRowConfiguration(
          title: option.title,
          iconName: option.iconName,
          showsCheckmark: true,
          isSelected: option.id == selectedId
        )
      ) { [weak self] in
        self?.handleSelect(option.id)
      }
    }
    chrome.addSection(title: nil, rows: rows)
  }

  private func handleSelect(_ id: String) {
    guard !didSelect else { return }
    didSelect = true
    if selectedId != id { TiebaSceneHaptics.fire("toggle") }
    let handler = onSelect
    dismiss(animated: true) { handler(id) }
  }

  private func handleCancel() {
    guard !didSelect else { return }
    didSelect = true
    onCancel?()
    dismiss(animated: true)
  }
}
