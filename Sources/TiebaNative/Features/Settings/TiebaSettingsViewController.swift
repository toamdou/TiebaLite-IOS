// TiebaSettingsViewController —— 设置首页（旧实现）
import UIKit

final class TiebaSettingsViewController: TiebaFormPageController {
  /// 本页两行开关的偏好键（行 id 是 /pref/… 路径，回推要显式给行 id）。
  private static let preferenceKeys = ["hapticFeedback", "autoCheckUpdate"]

  /// 偏好订阅句柄：TiebaPreferenceObservation 释放即自动注销（RAII），
  /// 页面不再在 deinit 里手写 removeObserver。
  private var prefToken: TiebaPreferenceObservation?


  override func viewDidLoad() {
    super.viewDidLoad()
    additionalSafeAreaInsets.bottom = 16
    prefToken = TiebaPreferenceChange.observe(keys: Self.preferenceKeys) { [weak self] in
      self?.refreshDisplayedToggles()
    }
  }

  /// 行 id 与偏好键逐字不同的仅这两行，回推必须显式给 row（同 handleToggle）。
  private func refreshDisplayedToggles() {
    form.setValue(
      id: "/pref/hapticFeedback",
      value: TiebaPreferences.bool("hapticFeedback", default: true) ? "1" : "0")
    form.setValue(
      id: "/pref/autoCheckUpdate",
      value: TiebaPreferences.bool("autoCheckUpdate", default: true) ? "1" : "0")
  }

  private func isDefaultTheme(dark: Bool) -> Bool {
    TiebaThemePalette.themeName(dark: dark) == "default"
  }

  private func rowTint(_ color: String, dark: Bool) -> String {
    isDefaultTheme(dark: dark) ? color : TiebaSettingsForm.tintHex(dark: dark) ?? color
  }

  /// 行首色块统一画白色符号（TiebaFormRowCell）：底色与白字至少 3:1，浅色/暗色主题
  /// 下过亮的强调色（亮绿/橙/浅色主题主色）按比例压暗，避免白色图标糊在浅底上。
  private func accessibleIconTileColor(_ raw: String) -> UIColor? {
    guard let color = TiebaFormColor.resolve(raw) else { return nil }
    var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
    guard color.getRed(&r, green: &g, blue: &b, alpha: &a) else { return color }
    var factor: CGFloat = 1
    while factor > 0.2 {
      let candidate = UIColor(red: r * factor, green: g * factor, blue: b * factor, alpha: a)
      if TiebaChromeTheme.contrastRatio(.white, candidate) >= 3 { return candidate }
      factor -= 0.05
    }
    return UIColor(red: r * 0.2, green: g * 0.2, blue: b * 0.2, alpha: a)
  }

  private func iconRow(
    _ id: String, _ title: String, _ subtitle: String, _ icon: String, _ color: String, dark: Bool
  ) -> TiebaFormRow {
    TiebaFormRow(
      id: id,
      kind: .link,
      title: title,
      subtitle: subtitle,
      icon: icon,
      iconTint: accessibleIconTileColor(rowTint(color, dark: dark))
    )
  }

  private func toggleRow(
    _ id: String, _ title: String, _ subtitle: String, _ icon: String, _ color: String,
    on: Bool, dark: Bool
  ) -> TiebaFormRow {
    TiebaFormRow(
      id: id,
      kind: .toggle,
      title: title,
      subtitle: subtitle,
      icon: icon,
      iconTint: accessibleIconTileColor(rowTint(color, dark: dark)),
      value: on ? "1" : "0",
      switchRowTap: false
    )
  }

  override func makeSections(dark: Bool) -> [TiebaFormSection] {
    let hapticFeedback = TiebaPreferences.bool("hapticFeedback", default: true)
    let autoCheckUpdate = TiebaPreferences.bool("autoCheckUpdate", default: true)

    return [
      TiebaFormSection(
        title: "外观",
        rows: [
          iconRow("/settings/theme", "个性化", "深浅色外观、字号、导航栏样式", "paintpalette.fill", "#AF52DE", dark: dark)
        ]
      ),
      TiebaFormSection(
        title: "交互与习惯",
        rows: [
          iconRow("/settings/habit", "使用习惯", "首页与列表、阅读与贴子、媒体与隐私", "slider.horizontal.3", "#8E8E93", dark: dark),
          toggleRow(
            "/pref/hapticFeedback", "振动反馈", "点击、长按、成功/失败等操作反馈",
            "iphone.radiowaves.left.and.right", "#8E8E93", on: hapticFeedback, dark: dark
          ),
          iconRow("/settings/haptics", "振动设置", "预设方案（清脆/克制/关闭）与按场景微调", "waveform", "#FF9500", dark: dark),
          iconRow("/settings/oksign", "一键签到", "自动签到关注的贴吧", "checkmark.circle", "#34C759", dark: dark),
        ]
      ),
      TiebaFormSection(
        title: "内容与流量",
        rows: [
          iconRow("/settings/image", "图片与流量", "图片加载策略、水印、清晰度与流量", "photo.on.rectangle", "#34C759", dark: dark),
          iconRow("/settings/block", "屏蔽设置", "屏蔽词、屏蔽用户、云端黑名单", "hand.raised", "#FF9500", dark: dark),
        ]
      ),
      TiebaFormSection(
        title: "账号与安全",
        rows: [
          iconRow("/settings/account", "账号管理", "登录账号、退出登录", "person.circle", "#4477E0", dark: dark)
        ]
      ),
      TiebaFormSection(
        title: "通用",
        rows: [
          toggleRow(
            "/pref/autoCheckUpdate", "自动检测更新", "启动时检查 GitHub 最新 Release（关于页可手动检查）",
            "arrow.triangle.2.circlepath", "#4477E0", on: autoCheckUpdate, dark: dark
          ),
          iconRow("/settings/more", "更多设置", "缓存与数据、外部链接、日志与关于", "ellipsis.circle", "#8E8E93", dark: dark),
        ]
      ),
    ]
  }

  // MARK: - 动作

  override func handle(_ event: TiebaFormEvent) {
    switch event {
    case .press(let id):
      // 行 id 仍是 /settings/… 字符串（它是表格行的身份），在这里换成类型化路由。
      switch id {
      case "/settings/theme":
        TiebaSettingsForm.push(.settingsTheme)
      case "/settings/habit":
        TiebaSettingsForm.push(.settingsHabit)
      case "/settings/haptics":
        TiebaSettingsForm.push(.settingsHaptics)
      case "/settings/oksign":
        TiebaSettingsForm.push(.settingsOKSign)
      case "/settings/image":
        TiebaSettingsForm.push(.settingsImage)
      case "/settings/block":
        TiebaSettingsForm.push(.blockSettings)
      case "/settings/account":
        TiebaSettingsForm.push(.account)
      case "/settings/more":
        TiebaSettingsForm.push(.settingsMore)
      default:
        break
      }
    case .toggle(let id, let value):
      handleToggle(id, value)
    default:
      break
    }
  }

  /// ⚠️ 行 id 是 /pref/… 路径，偏好键在斜杠后：写入时显式给 row（不能按 id 同名落库）。
  private func handleToggle(_ id: String, _ value: Bool) {
    switch id {
    case "/pref/hapticFeedback":
      guard write("hapticFeedback", bool: value, row: id) else { return }
      TiebaChrome.setHapticChromeHapticsEnabled(value)
      if value {
        TiebaHaptics.warmUp()
        // 这一发必须留在页面层：写盘前触觉是关着的，cell 层那一发会被偏好闸掉，
        // 写盘后补发才是「开启触觉时立刻能感到一下」。
        TiebaSceneHaptics.fire("toggle")
      } else {
        TiebaHaptics.shutdown()
      }
    case "/pref/autoCheckUpdate":
      guard write("autoCheckUpdate", bool: value, row: id) else { return }
      // 触觉由行内控件层统一发，页面层不补发（同帧双发手感发糊）。
      TiebaStatusPill.shared.show(message: value ? "已开启自动检测更新" : "已关闭自动检测更新", style: .success)
    default:
      break
    }
  }
}
