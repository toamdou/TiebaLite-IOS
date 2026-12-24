// 发现流「不感兴趣」原因面板（S3 千行拆分：从 TiebaExploreFeedViewController.swift 逐字搬出，纯搬运）。
// 职责：多选原因 sheet（系统 insetGrouped + checkmark 附件 + 提交按钮，detent = medium）；
//       原为同文件内的独立控制器，按成员边界整体搬到独立文件（类内 private 保持 private）。

import UIKit

// MARK: - 不感兴趣原因面板

/// 多选原因 sheet（原 FeedContent 的 BottomSheet）：系统 insetGrouped 列表 +
/// checkmark 附件 + 提交按钮，detent = medium。
final class TiebaDislikeSheetViewController: UIViewController {
  private struct Reason {
    let id: String
    let title: String
  }

  /// 对齐 Kotlin DislikeReason；接口未透出 dislikeResource 时的兜底列表。
  private static let reasons: [Reason] = [
    Reason(id: "1", title: "内容质量差"),
    Reason(id: "2", title: "标题党"),
    Reason(id: "3", title: "重复推荐"),
    Reason(id: "4", title: "内容不适"),
    Reason(id: "5", title: "广告太多"),
    Reason(id: TiebaDislikeSheetViewController.forumReasonId, title: "不想看这个吧"),
  ]

  /// 「不想看这个吧」的服务端理由 id：卡片菜单的「屏蔽吧」一键提交它
  /// （上面那条文案与这里必须同指一个 id，服务端按它停止推荐这个吧）。
  static let forumReasonId = "7"

  private let onSubmit: (String) -> Void
  private let table = UITableView(frame: .zero, style: .insetGrouped)
  private let header = UILabel()
  private let submitButton = UIButton(type: .system)
  private var selected: Set<String> = []
  private var submitted = false
  private var traitRegistration: UITraitChangeRegistration?

  init(onSubmit: @escaping (String) -> Void) {
    self.onSubmit = onSubmit
    super.init(nibName: nil, bundle: nil)
    modalPresentationStyle = .pageSheet
    if let sheet = sheetPresentationController {
      sheet.detents = [.medium()]
      sheet.prefersGrabberVisible = true
      sheet.preferredCornerRadius = 28
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = TiebaListAppearance.pageBackground
    table.dataSource = self
    table.delegate = self
    table.backgroundColor = .clear
    table.register(UITableViewCell.self, forCellReuseIdentifier: "reason")
    // 降级：.prominentGlass() 是 iOS 26 起；17 退回经典 filled（标题/图标/胶囊逐值不变）。
    var config: UIButton.Configuration =
      if #available(iOS 26.0, *) { .prominentGlass() } else { .filled() }
    config.title = "提交"
    config.image = UIImage(systemName: "hand.thumbsdown.fill")
    config.imagePadding = 8
    config.cornerStyle = .capsule
    config.buttonSize = .large
    submitButton.configuration = config
    submitButton.addAction(UIAction { [weak self] _ in
      guard let self, !submitted else { return }
      submitted = true
      submitButton.isEnabled = false
      TiebaSceneHaptics.fire("action-success")
      onSubmit(selected.isEmpty ? "1" : selected.sorted().joined(separator: ","))
      dismiss(animated: true)
    }, for: .touchUpInside)
    header.text = "我们会减少这类内容的推荐"
    header.font = TiebaSimpleText.uiFont(style: .footnote)
    header.adjustsFontForContentSizeCategory = true
    header.numberOfLines = 0
    header.textColor = TiebaExploreSurface.readableSecondary
    header.textAlignment = .center
    header.frame = CGRect(x: 0, y: 0, width: 0, height: 44)
    table.tableHeaderView = header
    for subview in [table, submitButton] as [UIView] {
      subview.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(subview)
    }
    NSLayoutConstraint.activate([
      // 横屏刘海/分屏下左右让位安全区（竖屏/表单 sheet 安全区为 0，保持铺满）。
      table.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
      table.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
      table.topAnchor.constraint(equalTo: view.topAnchor),
      table.bottomAnchor.constraint(equalTo: submitButton.topAnchor, constant: -8),
      submitButton.leadingAnchor.constraint(
        equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 20),
      submitButton.trailingAnchor.constraint(
        equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -20),
      submitButton.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
      submitButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
    ])
    title = "不感兴趣"
    applyTheme()
    // 独立 sheet（不在路由壳的 live host 树里）：系统深浅切换 / Dynamic Type 换档时自己兜底重刷。
    traitRegistration = registerForTraitChanges([
      UITraitUserInterfaceStyle.self,
      UITraitPreferredContentSizeCategory.self,
    ]) {
      (vc: TiebaDislikeSheetViewController, _: UITraitCollection) in
      DispatchQueue.main.async { [weak vc] in
        guard let vc else { return }
        vc.applyTheme()
        vc.sizeHeaderToFit()
      }
    }
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    sizeHeaderToFit()
  }

  /// tableHeaderView 不走 Auto Layout 自适应高度：按当前表宽实测多行高度，
  /// 旋转/分屏或 Dynamic Type 放大后重算，避免固定高度裁掉换行文案。
  private func sizeHeaderToFit() {
    guard table.tableHeaderView === header else { return }
    let width = table.bounds.width > 0 ? table.bounds.width : view.bounds.width
    guard width > 0 else { return }
    header.preferredMaxLayoutWidth = width
    let fitted = header.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
    let height = max(44, ceil(fitted.height) + 16)
    guard abs(header.frame.width - width) > 0.5 || abs(header.frame.height - height) > 0.5 else {
      return
    }
    header.frame = CGRect(x: 0, y: 0, width: width, height: height)
    table.tableHeaderView = header
  }

  private func applyTheme() {
    guard isViewLoaded else { return }
    view.backgroundColor = TiebaListAppearance.pageBackground
    view.tintColor = TiebaChromeTheme.current.tint
    table.reloadData()
  }
}

extension TiebaDislikeSheetViewController: UITableViewDataSource, UITableViewDelegate {
  func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
    Self.reasons.count
  }

  func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell = tableView.dequeueReusableCell(withIdentifier: "reason", for: indexPath)
    let reason = Self.reasons[indexPath.row]
    var content = cell.defaultContentConfiguration()
    content.text = reason.title
    cell.contentConfiguration = content
    let isSelected = selected.contains(reason.id)
    cell.accessoryType = isSelected ? .checkmark : .none
    var traits = cell.accessibilityTraits
    if isSelected {
      traits.insert(.selected)
    } else {
      traits.remove(.selected)
    }
    cell.accessibilityTraits = traits
    cell.tintColor = TiebaChromeTheme.current.tint
    return cell
  }

  func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tableView.deselectRow(at: indexPath, animated: false)
    let reason = Self.reasons[indexPath.row]
    if !selected.insert(reason.id).inserted { selected.remove(reason.id) }
    TiebaSceneHaptics.fire("toggle")
    tableView.reloadRows(at: [indexPath], with: .none)
  }
}
