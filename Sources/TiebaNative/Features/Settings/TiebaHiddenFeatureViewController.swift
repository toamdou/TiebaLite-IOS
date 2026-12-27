// TiebaHiddenFeatureViewController —— 隐藏功能（关于页版本号连点 5 次解锁后出现）
//
// 单个开关：启用旧版 userpost 协议（`_client_version = "8.0.0"`）拉取用户历史回复 /
// 主题帖，以取回新版接口隐藏或拦截的部分历史动态。完整保留主线程最新文案「查看旧回复」、
// 全部解码/写入/失败回弹逻辑、VoiceOver 语义与 `hiddenFeatureForm` 标识；仅换统一中性视觉。
import UIKit

final class TiebaHiddenFeatureViewController: TiebaSettingsPageController {
  private static let toggleRowID = TiebaHiddenFeature.legacyUserPostPreferenceKey

  private static let toggleHint =
    "使用 8.0.0 旧版协议获取用户历史回复与主题帖，开启后他人主页也会显示回复分段，可能取回被隐藏的旧动态"

  override var settingsScreenTitle: String? { "隐藏功能" }

  private var prefToken: TiebaPreferenceObservation?
  private var lastUnlockedState = false
  private var toggleRow: TiebaSettingsToggleRow?

  override func viewDidLoad() {
    super.viewDidLoad()
    lastUnlockedState = TiebaHiddenFeature.isUnlocked
    // 沿用旧实现的表单标识，供 UI 自动化定位本页。
    scrollView.accessibilityIdentifier = "hiddenFeatureForm"
    view.accessibilityIdentifier = "hiddenFeatureForm"
    prefToken = TiebaPreferenceChange.observe(
      keys: [TiebaHiddenFeature.unlockedPreferenceKey, TiebaHiddenFeature.legacyUserPostPreferenceKey]
    ) { [weak self] in
      self?.refreshDisplayedValue()
    }
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    applySwitchAccessibility()
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    applySwitchAccessibility()
  }

  // MARK: - 内容

  override func makeSettingsContent() -> [UIView] {
    toggleRow = nil
    let unlocked = TiebaHiddenFeature.isUnlocked
    let enabled = TiebaHiddenFeature.legacyUserPostEnabled
    let row = TiebaSettingsToggleRow()
    row.configure(
      id: Self.toggleRowID,
      title: "查看旧回复",
      detail: "旧版历史动态接口：使用 8.0.0 协议获取历史回复与主题帖，并在他人主页显示「回复」分段",
      isOn: enabled,
      enabled: unlocked,
      tapsRowToggle: true
    )
    row.onToggle = { [weak self] value in
      self?.handleToggle(value)
    }
    toggleRow = row
    applySwitchAccessibility()
    return [
      makeSettingsSection(
        title: "历史动态",
        footer: "开启后，应用会通过旧版接口加载历史回复和主题帖，并在他人主页显示「回复」。若对方隐藏了所有动态，仍可能看不到相关内容。关闭后，只有自己的主页显示「回复」。",
        card: TiebaSettingsCardView(rows: [row])
      )
    ]
  }

  private func refreshDisplayedValue() {
    let unlocked = TiebaHiddenFeature.isUnlocked
    if unlocked != lastUnlockedState {
      lastUnlockedState = unlocked
      toggleRow?.setRowEnabled(unlocked)
      toggleRow?.setOn(TiebaHiddenFeature.legacyUserPostEnabled, animated: false)
      applySwitchAccessibility()
      return
    }
    toggleRow?.setOn(TiebaHiddenFeature.legacyUserPostEnabled, animated: false)
    applySwitchAccessibility()
  }

  private func handleToggle(_ value: Bool) {
    let wrote = TiebaHiddenFeature.setLegacyUserPostEnabled(value)
    let saved = TiebaHiddenFeature.legacyUserPostEnabled
    if !wrote || saved != value {
      // 受控开关：写入失败必须强制弹回旧值。
      toggleRow?.setOn(saved, animated: !TiebaReduceMotion.isEnabled)
      applySwitchAccessibility()
      reportWriteFailure()
      return
    }
    toggleRow?.setOn(saved, animated: false)
    applySwitchAccessibility()
  }

  /// 开关本体显式声明无障碍标签 / 提示；状态读偏好真值而不是瞬时控件状态。
  private func applySwitchAccessibility() {
    let enabled = TiebaHiddenFeature.legacyUserPostEnabled
    toggleRow?.applySwitchAccessibility(
      label: "查看旧回复",
      value: enabled ? "已开启" : "已关闭",
      hint: Self.toggleHint
    )
  }
}
