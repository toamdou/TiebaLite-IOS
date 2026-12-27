// 发现流「不感兴趣」原因面板（原 S3 千行拆分独立控制器）。
//
// 统一视觉：TiebaSheetChrome（16pt 圆角 + 抓手 + 中性表面 + 轻分隔线，无 insetGrouped
// 灰块、无 .prominentGlass()）。结构：标题 / 简短说明 / 多选原因行（即时勾选） /
// 固定底部主按钮「提交」+ 取消。
//
// 业务契约（与改前逐字一致）：
//   · 原因 id 对齐 Kotlin DislikeReason 兜底表（1/2/3/4/5/7），不伪造服务端没有的 id；
//     「不想看这个用户」没有对应的 dislike reason id，不在此面板内假发，屏蔽作者走独立入口；
//   · 「不想看这个吧」= forumReasonId "7"（卡片菜单一键屏蔽吧也提交同一个 id）；
//   · 多选，提交 selected.sorted().joined(separator: ",")；一个都没选时提交 "1"；
//   · 防重复提交：submitted 闸 + 主按钮进入提交中态；提交中/提交后忽略再次点选与取消；
//   · 取消/下滑直接关闭，不回调 onSubmit；网络失败提示仍由调用方页面负责。

import UIKit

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
  private let chromeTitle = "为什么不想看这条内容"
  private let chromeSubtitle: String
  private var chrome: TiebaSheetChromeView?
  private var rowsById: [String: TiebaSheetRowControl] = [:]
  private var submitButton: TiebaSheetPrimaryButton?
  private var selected: Set<String> = []
  private var submitted = false
  private var cancelled = false

  init(summary: String = "", onSubmit: @escaping (String) -> Void) {
    let text = summary.trimmingCharacters(in: .whitespacesAndNewlines)
    let preview = text.isEmpty ? "" : "「\(text.prefix(32))\(text.count > 32 ? "…" : "")」\n"
    chromeSubtitle = preview + "原因可多选。减少推荐不会屏蔽作者。"
    self.onSubmit = onSubmit
    super.init(nibName: nil, bundle: nil)
    // 默认保持原有中等高度（紧凑），内容超高或大字号时可上拉 large + 列表自身滚动。
    TiebaSheetChrome.configureSheetPresentation(
      for: self,
      detents: [.medium(), .large()],
      selectedDetentIdentifier: .medium
    )
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = TiebaSheetChrome.surfaceColor
    title = chromeTitle

    let chrome = TiebaSheetChromeView(
      title: chromeTitle,
      subtitle: chromeSubtitle,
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

    let submit = TiebaSheetPrimaryButton(title: "减少此类推荐", iconName: "hand.thumbsdown.fill")
    submit.onTap = { [weak self] in self?.handleSubmit() }
    chrome.setPrimaryButton(submit)
    submitButton = submit

    let rows = Self.reasons.map { reason in
      TiebaSheetActionRow(
        configuration: TiebaSheetRowConfiguration(
          title: reason.title,
          showsCheckmark: true,
          isSelected: false
        )
      ) { [weak self] in
        self?.toggle(reason.id)
      }
    }
    let controls = chrome.addSection(title: nil, rows: rows)
    for (index, control) in controls.enumerated() where index < Self.reasons.count {
      rowsById[Self.reasons[index].id] = control
    }
  }

  private func toggle(_ id: String) {
    guard !submitted else { return }
    selected.toggle(id)
    rowsById[id]?.setRowSelected(selected.contains(id))
    TiebaSceneHaptics.fire("toggle")
  }

  private func handleSubmit() {
    guard !submitted else { return }
    submitted = true
    submitButton?.setBusy(true, title: "提交中…")
    chrome?.setCancelEnabled(false)
    TiebaSceneHaptics.fire("action-success")
    // 保持既有提交格式：未选任何原因时默认 "1"，多选按 id 升序字符串拼接。
    let ids = selected.isEmpty ? "1" : selected.sorted().joined(separator: ",")
    onSubmit(ids)
    dismiss(animated: true)
  }

  private func handleCancel() {
    guard !submitted, !cancelled else { return }
    cancelled = true
    dismiss(animated: true)
  }
}
