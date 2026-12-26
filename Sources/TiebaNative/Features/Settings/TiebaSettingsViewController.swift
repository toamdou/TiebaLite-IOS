// TiebaSettingsViewController —— 设置首页
//
// 统一中性分组：显示与阅读 / 交互体验 / 账号 / 关于。
// 全部既有入口（主题、图片与媒体、字体与布局、习惯设置、触觉反馈开关与触觉设置、
// 隐藏功能（仅解锁后可见）、一键签到、账号管理、编辑资料、屏蔽设置、关于贴吧Lite、
// 自动检测更新开关、更多设置）都保留在此页；状态副标题现读真实偏好/会话。
import UIKit

final class TiebaSettingsViewController: TiebaSettingsPageController {
  private static let preferenceKeys: [String] = [
    "lightTheme", "darkTheme", "customPrimaryColor",
    "followSystemDarkMode", "darkMode",
    "imageLoadType",
    TiebaTypography.bodySizeKey, TiebaTypography.titleSizeKey,
    TiebaTypography.uiSizeKey, TiebaTypography.followsBodyKey,
    TiebaListAppearance.key,
    "hapticFeedback",
    "hapticsSceneStyles", "hapticsWaveforms", "hapticsRealtimeStyles",
    "autoCheckUpdate",
    "cacheMaxSizeMb",
    TiebaHiddenFeature.unlockedPreferenceKey,
    TiebaHiddenFeature.legacyUserPostPreferenceKey,
  ]

  override var settingsScreenTitle: String? { "设置" }

  private var prefToken: TiebaPreferenceObservation?
  private var sessionObserver: TiebaPreferenceObservation?

  private var linkRows: [String: TiebaSettingsLinkRow] = [:]
  private var hapticFeedbackRow: TiebaSettingsToggleRow?
  private var autoCheckUpdateRow: TiebaSettingsToggleRow?
  private var interactionCard: TiebaSettingsCardView?

  override func viewDidLoad() {
    super.viewDidLoad()
    prefToken = TiebaPreferenceChange.observe(keys: Self.preferenceKeys) { [weak self] in
      self?.refreshSettingsValues()
    }
    let sessionToken = NotificationCenter.default.addObserver(
      forName: TiebaSession.didChangeNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.refreshSettingsValues() }
    }
    sessionObserver = TiebaPreferenceObservation(observer: sessionToken)
  }

  // MARK: - 内容

  override func makeSettingsContent() -> [UIView] {
    linkRows.removeAll()
    hapticFeedbackRow = nil
    autoCheckUpdateRow = nil
    interactionCard = nil

    let displayRows: [UIView] = [
      makeLinkRow(
        id: "theme",
        title: "主题",
        detail: "实时预览、深浅外观、主题色板与导航栏",
        status: themeStatus(),
        route: .settingsTheme
      ),
      makeLinkRow(
        id: "image",
        title: "图片与媒体",
        detail: "图片加载、省流量模式、图片布局、水印与视频",
        status: imageLoadStatus(),
        route: .settingsImage
      ),
      makeLinkRow(
        id: "readingLayout",
        title: "字体与布局",
        detail: "阅读字体、界面字号与列表样式",
        status: readingLayoutStatus(),
        firesPressHaptic: true,
        onTap: { [weak self] in
          self?.pushLocal(TiebaReadingLayoutSettingsViewController())
        }
      ),
    ]

    let hapticRow = TiebaSettingsToggleRow()
    hapticRow.configure(
      id: "hapticFeedback",
      title: "触觉反馈",
      detail: "点击、长按、成功 / 失败等操作反馈",
      isOn: TiebaPreferences.bool("hapticFeedback", default: true),
      tapsRowToggle: false
    )
    hapticRow.onToggle = { [weak self] value in
      self?.handleToggle(key: "hapticFeedback", value: value)
    }
    hapticFeedbackRow = hapticRow

    let autoUpdateRow = TiebaSettingsToggleRow()
    autoUpdateRow.configure(
      id: "autoCheckUpdate",
      title: "自动检测更新",
      detail: "启动时检查 GitHub 最新 Release",
      isOn: TiebaPreferences.bool("autoCheckUpdate", default: true),
      tapsRowToggle: false
    )
    autoUpdateRow.onToggle = { [weak self] value in
      self?.handleToggle(key: "autoCheckUpdate", value: value)
    }
    autoCheckUpdateRow = autoUpdateRow

    let hiddenRow = TiebaSettingsLinkRow()
    hiddenRow.firesPressHaptic = true
    hiddenRow.configure(
      title: "隐藏功能",
      detail: "查看旧回复",
      status: hiddenFeatureStatus(),
      showsChevron: true,
      enabled: TiebaHiddenFeature.isUnlocked
    )
    hiddenRow.onTap = { [weak self] in
      self?.pushLocal(TiebaHiddenFeatureViewController())
    }
    linkRows["hiddenFeature"] = hiddenRow

    let interactionRows: [UIView] = [
      makeLinkRow(
        id: "habit",
        title: "习惯设置",
        detail: "首页与列表、阅读与贴子、媒体与隐私",
        route: .settingsHabit
      ),
      hapticRow,
      makeLinkRow(
        id: "haptics",
        title: "触觉预设与微调",
        detail: "清脆 / 克制 / 关闭，或逐场景调整力度与波形",
        status: hapticsStatus(),
        route: .settingsHaptics
      ),
      hiddenRow,
      makeLinkRow(
        id: "okSign",
        title: "一键签到",
        detail: "自动签到关注的贴吧",
        route: .settingsOKSign
      ),
    ]
    let interactionCard = TiebaSettingsCardView(rows: interactionRows)
    interactionCard.setRowHidden(hiddenRow, hidden: !TiebaHiddenFeature.isUnlocked, animated: false)
    self.interactionCard = interactionCard

    let accountRows: [UIView] = [
      makeLinkRow(
        id: "account",
        title: "账号管理",
        detail: "登录账号、退出登录",
        status: TiebaSession.isLoggedIn ? "已登录" : "未登录",
        route: .account
      ),
      makeLinkRow(
        id: "editProfile",
        title: "编辑个人资料",
        detail: "头像、昵称、性别与简介",
        route: .editProfile
      ),
      makeLinkRow(
        id: "block",
        title: "屏蔽管理",
        detail: "屏蔽词、屏蔽用户与云端黑名单",
        route: .blockSettings
      ),
    ]

    let aboutRows: [UIView] = [
      makeLinkRow(
        id: "about",
        title: "关于贴吧Lite",
        detail: "版本信息、更新日志、开源许可、隐私说明与反馈",
        status: "v\(TiebaReleaseAPI.currentVersion())",
        route: .settingsAbout
      ),
      autoUpdateRow,
      makeLinkRow(
        id: "more",
        title: "更多设置",
        detail: "通知、缓存与数据、危险操作与系统应用设置",
        status: cacheStatus(),
        route: .settingsMore
      ),
    ]

    return [
      makeSettingsSection(
        title: "显示与阅读", footer: nil, card: TiebaSettingsCardView(rows: displayRows)),
      makeSettingsSection(title: "交互体验", footer: nil, card: interactionCard),
      makeSettingsSection(
        title: "账号", footer: nil, card: TiebaSettingsCardView(rows: accountRows)),
      makeSettingsSection(
        title: "关于", footer: nil, card: TiebaSettingsCardView(rows: aboutRows)),
    ]
  }

  private func makeLinkRow(
    id: String,
    title: String,
    detail: String?,
    status: String? = nil,
    route: TiebaRoute
  ) -> TiebaSettingsLinkRow {
    makeLinkRow(
      id: id, title: title, detail: detail, status: status,
      firesPressHaptic: false,
      onTap: { TiebaSettingsForm.push(route) }
    )
  }

  @discardableResult
  private func makeLinkRow(
    id: String,
    title: String,
    detail: String?,
    status: String? = nil,
    firesPressHaptic: Bool,
    onTap: @escaping () -> Void
  ) -> TiebaSettingsLinkRow {
    let row = TiebaSettingsLinkRow()
    row.firesPressHaptic = firesPressHaptic
    row.configure(title: title, detail: detail, status: status)
    row.onTap = onTap
    linkRows[id] = row
    return row
  }

  // MARK: - 状态文案

  private var isDarkNow: Bool {
    TiebaSettingsForm.isDark(in: self)
  }

  private func themeStatus() -> String {
    TiebaThemeCatalog.currentThemeLabel(dark: isDarkNow)
  }

  private func imageLoadStatus() -> String {
    TiebaImageSettingsCatalog.loadTypeLabel()
  }

  private func readingLayoutStatus() -> String {
    let body = TiebaTypography.snapshot().bodySize
    return "正文 \(TiebaSettingsStyle.sliderValueText(body))"
  }

  private func hapticsStatus() -> String {
    TiebaHapticsCatalog.presetShortLabel(TiebaHapticsCatalog.currentPreset())
  }

  private func hiddenFeatureStatus() -> String {
    TiebaHiddenFeature.legacyUserPostEnabled ? "已开启" : "已关闭"
  }

  private func cacheStatus() -> String {
    let mb = TiebaPreferences.number("cacheMaxSizeMb", default: 400)
    return "缓存 \(Int(mb.rounded())) MB"
  }

  // MARK: - 刷新

  override func refreshSettingsValues() {
    linkRows["theme"]?.setStatus(themeStatus())
    linkRows["image"]?.setStatus(imageLoadStatus())
    linkRows["readingLayout"]?.setStatus(readingLayoutStatus())
    linkRows["haptics"]?.setStatus(hapticsStatus())
    linkRows["account"]?.setStatus(TiebaSession.isLoggedIn ? "已登录" : "未登录")
    linkRows["about"]?.setStatus("v\(TiebaReleaseAPI.currentVersion())")
    linkRows["more"]?.setStatus(cacheStatus())

    hapticFeedbackRow?.setOn(
      TiebaPreferences.bool("hapticFeedback", default: true), animated: false)
    autoCheckUpdateRow?.setOn(
      TiebaPreferences.bool("autoCheckUpdate", default: true), animated: false)

    let unlocked = TiebaHiddenFeature.isUnlocked
    if let hiddenRow = linkRows["hiddenFeature"] {
      hiddenRow.setRowEnabled(unlocked)
      hiddenRow.setStatus(hiddenFeatureStatus())
      interactionCard?.setRowHidden(hiddenRow, hidden: !unlocked, animated: true)
    }
  }

  // MARK: - 开关

  private func handleToggle(key: String, value: Bool) {
    switch key {
    case "hapticFeedback":
      guard writeBool(key, value) else {
        let stored = TiebaPreferences.bool(key, default: true)
        hapticFeedbackRow?.setOn(stored, animated: true)
        return
      }
      // 写盘成功后再补发开启触觉的这一下：写盘前触觉总闸还是关的，会被闸掉。
      TiebaChrome.setHapticChromeHapticsEnabled(value)
      if value {
        TiebaHaptics.warmUp()
        TiebaSceneHaptics.fire("toggle")
      } else {
        TiebaHaptics.shutdown()
      }
    case "autoCheckUpdate":
      guard writeBool(key, value) else {
        let stored = TiebaPreferences.bool(key, default: true)
        autoCheckUpdateRow?.setOn(stored, animated: true)
        return
      }
      TiebaStatusPill.shared.show(
        message: value ? "已开启自动检测更新" : "已关闭自动检测更新", style: .success)
    default:
      break
    }
  }
}
