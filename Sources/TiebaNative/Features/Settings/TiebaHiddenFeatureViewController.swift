// TiebaHiddenFeatureViewController —— 隐藏功能设置页（关于页版本号连点 5 次后出现）
//
// 单个开关：启用旧版 userpost 协议（`_client_version = "8.0.0"`）拉取用户历史回复/主题帖，
// 以取回新版接口隐藏或拦截的部分历史动态。表单样式与其余设置页一致
//（TiebaFormPageController + TiebaFormListView），偏好读写走 TiebaHiddenFeature。
import UIKit

final class TiebaHiddenFeatureViewController: TiebaFormPageController {
  private static let toggleRowID = TiebaHiddenFeature.legacyUserPostPreferenceKey

  /// 偏好订阅句柄：TiebaPreferenceObservation 释放即自动注销（RAII）。
  private var prefToken: TiebaPreferenceObservation?
  /// 跟随系统深浅时接收 trait 变化（本页可能是直接压栈的页面，不走宿主主题回调）。
  private var styleRegistration: UITraitChangeRegistration?
  /// 当前表单的解锁态，用于在解锁态被外部改写时重建行禁用态。
  private var lastUnlockedState = false

  override func viewDidLoad() {
    super.viewDidLoad()
    title = "隐藏功能"
    navigationItem.largeTitleDisplayMode = .never
    additionalSafeAreaInsets.bottom = 16
    lastUnlockedState = TiebaHiddenFeature.isUnlocked
    form.accessibilityIdentifier = "hiddenFeatureForm"
    prefToken = TiebaPreferenceChange.observe(
      keys: [TiebaHiddenFeature.unlockedPreferenceKey, TiebaHiddenFeature.legacyUserPostPreferenceKey]
    ) { [weak self] in
      self?.refreshDisplayedValue()
    }
    styleRegistration = registerForTraitChanges([UITraitUserInterfaceStyle.self]) {
      (controller: TiebaHiddenFeatureViewController, _) in
      controller.screenThemeDidChange()
    }
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    applySwitchAccessibility()
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    // 表重建/字号切换/复用会生成新的 UISwitch，布局后补挂语义标签。
    applySwitchAccessibility()
  }

  private func refreshDisplayedValue() {
    let unlocked = TiebaHiddenFeature.isUnlocked
    if unlocked != lastUnlockedState {
      // 解锁态变化会影响整行启用态，走 sections 重建（同结构时仅重配可见行）。
      lastUnlockedState = unlocked
      reload()
      applySwitchAccessibility()
      return
    }
    form.setValue(
      id: Self.toggleRowID,
      value: TiebaHiddenFeature.legacyUserPostEnabled ? "1" : "0")
    applySwitchAccessibility()
  }

  /// 开关本体显式声明无障碍标签/提示（VoiceOver 读行标题之外仍能明确控件语义）。
  /// 值读偏好真值而不是 cell 的瞬时控件状态，避免重配前读到旧档。
  private func applySwitchAccessibility() {
    let enabled = TiebaHiddenFeature.legacyUserPostEnabled
    for toggle in switches(in: form) {
      toggle.accessibilityLabel = "旧版历史动态接口"
      toggle.accessibilityValue = enabled ? "已开启" : "已关闭"
      toggle.accessibilityHint = "开启后使用 8.0.0 旧版协议获取用户历史回复与主题帖，可能取回被隐藏的旧动态"
    }
  }

  private func switches(in view: UIView) -> [UISwitch] {
    var result: [UISwitch] = []
    if let toggle = view as? UISwitch { result.append(toggle) }
    for subview in view.subviews {
      result.append(contentsOf: switches(in: subview))
    }
    return result
  }

  override func makeSections(dark: Bool) -> [TiebaFormSection] {
    let unlocked = TiebaHiddenFeature.isUnlocked
    let enabled = TiebaHiddenFeature.legacyUserPostEnabled
    return [
      TiebaFormSection(
        title: "历史动态",
        footer: "开启后，查看用户历史回复与主题帖时改用旧版客户端协议（8.0.0）请求 /c/u/feed/userpost，以取回部分被新版接口隐藏或拦截的历史动态。\n\n仅影响用户历史动态的拉取；若对方开启了“隐藏所有动态”，即使开启本项也可能无法获取。",
        rows: [
          TiebaFormRow(
            id: Self.toggleRowID,
            kind: .toggle,
            title: "旧版历史动态接口",
            subtitle: "使用旧版客户端协议（8.0.0）获取历史回复与主题帖",
            icon: "clock.arrow.circlepath",
            value: enabled ? "1" : "0",
            disabled: !unlocked,
            switchRowTap: true
          )
        ]
      )
    ]
  }

  override func handle(_ event: TiebaFormEvent) {
    switch event {
    case .toggle(let id, let value) where id == Self.toggleRowID:
      let wrote = TiebaHiddenFeature.setLegacyUserPostEnabled(value)
      let saved = TiebaHiddenFeature.legacyUserPostEnabled
      if !wrote || saved != value {
        // 受控开关：视图不会自行回写模型。写入失败必须强制 reapply 让开关弹回旧值。
        form.sections = makeSections(dark: formIsDark)
        applySwitchAccessibility()
        reportWriteFailure()
        return
      }
      form.setValue(id: Self.toggleRowID, value: saved ? "1" : "0")
      applySwitchAccessibility()
    default:
      break
    }
  }
}
