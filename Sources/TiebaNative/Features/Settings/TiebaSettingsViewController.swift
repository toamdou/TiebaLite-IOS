// TiebaSettingsViewController —— 设置首页
//
// 统一中性分组：显示与阅读 / 交互体验 / 账号 / 关于。
// 全部既有入口（主题、图片与媒体、字体与布局、习惯设置、触觉反馈开关与触觉设置、
// 隐藏功能（仅解锁后可见）、一键签到、账号管理、编辑资料、屏蔽设置、关于贴吧Lite、
// 自动检测更新开关、更多设置）都保留在此页；行尾状态现读真实偏好/会话。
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
    "autoCheckUpdate", "autoSign", "autoSignTime",
    "cacheMaxSizeMb",
    TiebaHiddenFeature.unlockedPreferenceKey,
    TiebaHiddenFeature.legacyUserPostPreferenceKey,
  ]

  override var settingsScreenTitle: String? { "设置" }

  private var prefToken: TiebaPreferenceObservation?
  private var sessionObserver: TiebaPreferenceObservation?

  private var linkRows: [TiebaMenuIcon: TiebaSettingsLinkRow] = [:]
  private var hapticFeedbackRow: TiebaSettingsToggleRow?
  private var autoCheckUpdateRow: TiebaSettingsToggleRow?
  private var accountCard: TiebaSettingsCardView?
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
        id: .theme,
        title: "主题",
        status: themeStatus(),
        route: .settingsTheme
      ),
      makeLinkRow(
        id: .image,
        title: "图片与媒体",
        status: imageLoadStatus(),
        route: .settingsImage
      ),
      makeLinkRow(
        id: .readingLayout,
        title: "字体与布局",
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
      icon: .hapticFeedback,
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
      icon: .autoCheckUpdate,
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
      icon: .hiddenFeature,
      status: hiddenFeatureStatus(),
      showsChevron: true,
      enabled: TiebaHiddenFeature.isUnlocked
    )
    hiddenRow.onTap = { [weak self] in
      self?.pushLocal(TiebaHiddenFeatureViewController())
    }
    linkRows[.hiddenFeature] = hiddenRow

    let interactionRows: [UIView] = [
      makeLinkRow(
        id: .habit,
        title: "习惯设置",
        route: .settingsHabit
      ),
      hapticRow,
      makeLinkRow(
        id: .haptics,
        title: "触觉微调",
        status: hapticsStatus(),
        route: .settingsHaptics
      ),
      hiddenRow,
      makeLinkRow(
        id: .okSign,
        title: "一键签到设置",
        status: signStatus(),
        route: .settingsOKSign
      ),
    ]
    let interactionCard = TiebaSettingsCardView(rows: interactionRows)
    linkRows[.haptics]?.setRowEnabled(hapticRow.isOn)
    interactionCard.setRowHidden(hiddenRow, hidden: !TiebaHiddenFeature.isUnlocked, animated: false)
    self.interactionCard = interactionCard

    let accountRows: [UIView] = [
      makeLinkRow(
        id: .account,
        title: "账号管理",
        status: TiebaSession.isLoggedIn ? "已登录" : "未登录",
        route: .account
      ),
      makeLinkRow(
        id: .editProfile,
        title: "编辑资料",
        route: .editProfile
      ),
      makeLinkRow(
        id: .block,
        title: "屏蔽管理",
        route: .blockSettings
      ),
    ]

    let accountGroup = TiebaSettingsCardView(rows: accountRows)
    accountCard = accountGroup
    if let edit = linkRows[.editProfile] {
      accountGroup.setRowHidden(edit, hidden: !TiebaSession.isLoggedIn, animated: false)
    }

    let aboutRows: [UIView] = [
      makeLinkRow(
        id: .about,
        title: "关于贴吧 Lite",
        status: "v\(TiebaReleaseAPI.currentVersion())",
        route: .settingsAbout
      ),
      autoUpdateRow,
      makeLinkRow(
        id: .more,
        title: "更多设置",
        status: cacheStatus(),
        route: .settingsMore
      ),
    ]

    return [
      makeSettingsSection(
        title: "显示与阅读", footer: nil, card: TiebaSettingsCardView(rows: displayRows)),
      makeSettingsSection(title: "交互体验", footer: nil, card: interactionCard),
      makeSettingsSection(
        title: "账号与隐私", footer: nil, card: accountGroup),
      makeSettingsSection(
        title: "关于", footer: nil, card: TiebaSettingsCardView(rows: aboutRows)),
    ]
  }

  private func makeLinkRow(
    id: TiebaMenuIcon,
    title: String,
    status: String? = nil,
    route: TiebaRoute
  ) -> TiebaSettingsLinkRow {
    makeLinkRow(
      id: id, title: title, status: status,
      firesPressHaptic: false,
      onTap: { TiebaSettingsForm.push(route) }
    )
  }

  @discardableResult
  private func makeLinkRow(
    id: TiebaMenuIcon,
    title: String,
    status: String? = nil,
    firesPressHaptic: Bool,
    onTap: @escaping () -> Void
  ) -> TiebaSettingsLinkRow {
    let row = TiebaSettingsLinkRow()
    row.firesPressHaptic = firesPressHaptic
    row.configure(title: title, icon: id, status: status)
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
    guard TiebaPreferences.bool("hapticFeedback", default: true) else { return "已关闭" }
    return TiebaHapticsCatalog.presetShortLabel(TiebaHapticsCatalog.currentPreset())
  }

  private func signStatus() -> String {
    guard TiebaSession.isLoggedIn else { return "未登录" }
    guard TiebaPreferences.bool("autoSign", default: false) else { return "自动签到关闭" }
    let time = TiebaPreferences.string("autoSignTime", default: "08:00")
    return "每天 \(time)"
  }

  private func hiddenFeatureStatus() -> String {
    TiebaHiddenFeature.legacyUserPostEnabled ? "已开启" : "已关闭"
  }

  private func cacheStatus() -> String {
    let mb = TiebaPreferences.number("cacheMaxSizeMb", default: 400)
    return "缓存上限 \(Int(mb.rounded())) MB"
  }

  // MARK: - 刷新

  override func refreshSettingsValues() {
    linkRows[.theme]?.setStatus(themeStatus())
    linkRows[.image]?.setStatus(imageLoadStatus())
    linkRows[.readingLayout]?.setStatus(readingLayoutStatus())
    linkRows[.haptics]?.setStatus(hapticsStatus())
    linkRows[.haptics]?.setRowEnabled(TiebaPreferences.bool("hapticFeedback", default: true))
    linkRows[.okSign]?.setStatus(signStatus())
    linkRows[.account]?.setStatus(TiebaSession.isLoggedIn ? "已登录" : "未登录")
    if let edit = linkRows[.editProfile] {
      accountCard?.setRowHidden(edit, hidden: !TiebaSession.isLoggedIn, animated: false)
    }
    linkRows[.about]?.setStatus("v\(TiebaReleaseAPI.currentVersion())")
    linkRows[.more]?.setStatus(cacheStatus())

    hapticFeedbackRow?.setOn(
      TiebaPreferences.bool("hapticFeedback", default: true), animated: false)
    autoCheckUpdateRow?.setOn(
      TiebaPreferences.bool("autoCheckUpdate", default: true), animated: false)

    let unlocked = TiebaHiddenFeature.isUnlocked
    if let hiddenRow = linkRows[.hiddenFeature] {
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
