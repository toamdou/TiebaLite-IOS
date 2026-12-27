// TiebaThemeSettingsViewController —— 主题
//
// 顶部实时预览当前主题 → 浅色 / 深色 / 跟随系统三模式（各带真实 mini 预览）→
// 浅色/深色主题色板（保留旧 lightThemes / darkThemes 全部值与标签）→ 条件出现的
// 自定义主色 → 导航栏主色调（含状态栏深色字体）与入场动效。
// 阅读字号与列表样式拆分到「字体与布局」页（TiebaReadingLayoutSettingsViewController）。
import UIKit

// MARK: - 主题目录（主题页 / 设置首页共用一份白名单与标签）

enum TiebaThemeCatalog {
  static let lightThemes: [(value: String, label: String)] = [
    ("default", "默认"), ("tieba", "贴吧蓝"), ("blue", "系统蓝"), ("black", "经典黑"),
    ("pink", "粉色"), ("red", "红色"), ("purple", "紫色"), ("custom", "自定义"),
  ]
  static let darkThemes: [(value: String, label: String)] = [
    ("default", "默认"), ("dark", "暗夜"), ("blue_dark", "暗夜蓝"),
    ("grey_dark", "暗夜灰"), ("amoled_dark", "纯黑"),
  ]

  static func normalizedCustomPrimary(_ raw: String) -> String? {
    let upper = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    guard upper.count == 7, upper.hasPrefix("#") else { return nil }
    let digits = upper.dropFirst()
    guard digits.allSatisfy({ $0.isASCII && $0.isHexDigit }),
      UInt32(digits, radix: 16) != nil
    else { return nil }
    return upper
  }

  static func sanitizedCustomPrimary(_ raw: String) -> String {
    normalizedCustomPrimary(raw) ?? TiebaThemePalette.defaultCustomPrimary
  }

  static func themeLabel(_ value: String, isDark: Bool) -> String {
    let table = isDark ? darkThemes : lightThemes
    return table.first(where: { $0.value == value })?.label ?? value
  }

  static func currentThemeValue(dark: Bool) -> String {
    let table = dark ? darkThemes : lightThemes
    return TiebaPreferences.string(
      dark ? "darkTheme" : "lightTheme",
      allowed: table.map(\.value),
      default: "default"
    )
  }

  static func currentThemeLabel(dark: Bool) -> String {
    themeLabel(currentThemeValue(dark: dark), isDark: dark)
  }
}

final class TiebaThemeSettingsViewController: TiebaSettingsPageController {
  private static let preferenceKeys: [String] = [
    "lightTheme", "darkTheme", "customPrimaryColor",
    "followSystemDarkMode", "darkMode",
    "toolbarPrimaryColor", "statusBarFontDark", "entranceAnimation",
  ]

  override var settingsScreenTitle: String? { "主题" }

  private var prefToken: TiebaPreferenceObservation?
  private var chromeGlassRefresh: DispatchWorkItem?
  private var isBatchUpdating = false

  private var previewView: TiebaThemePreviewView?
  private var lightModeCard: TiebaThemeModeCard?
  private var darkModeCard: TiebaThemeModeCard?
  private var systemModeCard: TiebaThemeModeCard?
  private var lightGrid: TiebaThemePaletteGridView?
  private var darkGrid: TiebaThemePaletteGridView?
  private var customColorRow: TiebaSettingsColorRow?
  private var colorDraft: (base: String, hex: String)?

  override var keyCommands: [UIKeyCommand]? {
    guard colorDraft != nil, presentedViewController == nil else { return super.keyCommands }
    return [UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(discardColor))]
  }

  @objc private func discardColor() {
    guard presentedViewController == nil else { return }
    customColorRow?.cancelColor()
  }

  override func accessibilityPerformEscape() -> Bool {
    guard colorDraft != nil, presentedViewController == nil else { return super.accessibilityPerformEscape() }
    discardColor()
    return true
  }
  private var customPrimarySection: UIView?
  private var toolbarCard: TiebaSettingsCardView?
  private var toolbarRow: TiebaSettingsToggleRow?
  private var statusBarRow: TiebaSettingsToggleRow?
  private var entranceRow: TiebaSettingsToggleRow?

  isolated deinit {
    chromeGlassRefresh?.cancel()
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    prefToken = TiebaPreferenceChange.observe(keys: Self.preferenceKeys) { [weak self] in
      guard let self, !self.isBatchUpdating else { return }
      self.refreshDisplayedValues()
    }
  }

  // MARK: - 内容

  override func makeSettingsContent() -> [UIView] {
    previewView = nil
    lightModeCard = nil
    darkModeCard = nil
    systemModeCard = nil
    lightGrid = nil
    darkGrid = nil
    customColorRow = nil
    customPrimarySection = nil
    toolbarCard = nil
    toolbarRow = nil
    statusBarRow = nil
    entranceRow = nil

    let lightTheme = TiebaThemeCatalog.currentThemeValue(dark: false)
    let darkTheme = TiebaThemeCatalog.currentThemeValue(dark: true)
    let customPrimary = TiebaThemeCatalog.sanitizedCustomPrimary(
      TiebaPreferences.string("customPrimaryColor", default: TiebaThemePalette.defaultCustomPrimary))
    let toolbarPrimary = TiebaPreferences.bool("toolbarPrimaryColor", default: false)
    let statusBarFontDark = TiebaPreferences.bool("statusBarFontDark", default: false)
    let entranceAnimation = TiebaPreferences.bool("entranceAnimation", default: true)

    let preview = TiebaThemePreviewView()
    previewView = preview
    let previewSection = makeSettingsSection(
      title: "实时预览",
      footer: nil,
      card: preview
    )

    let lightModeCard = makeModeCard(.light, title: "浅色")
    let darkModeCard = makeModeCard(.dark, title: "深色")
    let systemModeCard = makeModeCard(.system, title: "跟随系统")
    let modeRow = TiebaSettingsAdaptiveCardRow()
    modeRow.addArrangedSubview(lightModeCard)
    modeRow.addArrangedSubview(darkModeCard)
    modeRow.addArrangedSubview(systemModeCard)
    let modeSection = makeSettingsSection(
      title: "外观",
      footer: "「跟随系统」随系统浅色 / 深色自动切换；选择浅色或深色即退出跟随并固定外观。",
      card: modeRow
    )

    let columns = traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? 1 : 2
    let lightGrid = TiebaThemePaletteGridView(
      items: TiebaThemeCatalog.lightThemes,
      selected: lightTheme,
      isDarkPalette: false,
      customPrimary: customPrimary,
      columns: columns
    )
    lightGrid.onSelect = { [weak self] value in self?.selectTheme(value, isDark: false) }
    self.lightGrid = lightGrid
    let darkGrid = TiebaThemePaletteGridView(
      items: TiebaThemeCatalog.darkThemes,
      selected: darkTheme,
      isDarkPalette: true,
      customPrimary: customPrimary,
      columns: columns
    )
    darkGrid.onSelect = { [weak self] value in self?.selectTheme(value, isDark: true) }
    self.darkGrid = darkGrid
    let paletteStack = UIStackView()
    paletteStack.axis = .vertical
    paletteStack.spacing = TiebaDesignSystem.Space.s
    paletteStack.alignment = .fill
    paletteStack.addArrangedSubview(makeSettingsFieldLabel("浅色主题"))
    paletteStack.addArrangedSubview(lightGrid)
    paletteStack.setCustomSpacing(TiebaDesignSystem.Space.m, after: lightGrid)
    paletteStack.addArrangedSubview(makeSettingsFieldLabel("深色主题"))
    paletteStack.addArrangedSubview(darkGrid)
    let paletteSection = makeSettingsSection(
      title: "主题色板",
      footer: "浅色和深色可分别选色。跟随系统时，应用会自动切换到对应的配色。",
      card: paletteStack
    )

    let showsCustom = lightTheme == "custom" || darkTheme == "custom"
    let colorRow = TiebaSettingsColorRow()
    colorRow.configure(
      title: "自定义主色",
      detail: "选色后可预览，点“应用主色”保存，取消可恢复原色。",
      hex: customPrimary
    )
    colorRow.onColorChange = { [weak self] hex in self?.handleColor(hex) }
    colorRow.onColorPreview = { [weak self] hex in
      let saved = TiebaThemeCatalog.sanitizedCustomPrimary(
        TiebaPreferences.string("customPrimaryColor", default: TiebaThemePalette.defaultCustomPrimary))
      self?.colorDraft = hex == saved ? nil : (saved, hex)
      self?.previewColors(hex, lightTheme: TiebaThemeCatalog.currentThemeValue(dark: false),
                          darkTheme: TiebaThemeCatalog.currentThemeValue(dark: true))
    }
    customColorRow = colorRow
    let colorCard = TiebaSettingsCardView(rows: [colorRow])
    let customSection = makeSettingsSection(
      title: nil,
      footer: "颜色归一为 #RRGGBB 大写；仅当浅色或深色主题选择「自定义」时生效。",
      card: colorCard
    )
    customSection.isHidden = !showsCustom
    customPrimarySection = customSection

    let toolbarRow = TiebaSettingsToggleRow()
    toolbarRow.configure(
      id: "toolbarPrimaryColor",
      title: "导航栏使用主色调",
      detail: "将导航栏标题与图标着色为主色调，并联动状态栏样式",
      isOn: toolbarPrimary
    )
    toolbarRow.onToggle = { [weak self] value in
      self?.handleToggle(key: "toolbarPrimaryColor", value: value, row: toolbarRow, fallback: false)
    }
    let statusRow = TiebaSettingsToggleRow()
    statusRow.configure(
      id: "statusBarFontDark",
      title: "状态栏深色字体",
      detail: "导航栏使用主色调时，状态栏文字与图标改为深色",
      isOn: statusBarFontDark
    )
    statusRow.onToggle = { [weak self] value in
      self?.handleToggle(key: "statusBarFontDark", value: value, row: statusRow, fallback: false)
    }
    let toolbarCard = TiebaSettingsCardView(rows: [toolbarRow, statusRow])
    toolbarCard.setRowHidden(statusRow, hidden: !toolbarPrimary, animated: false)
    self.toolbarCard = toolbarCard
    self.toolbarRow = toolbarRow
    self.statusBarRow = statusRow
    let toolbarSection = makeSettingsSection(
      title: "导航栏",
      footer: "导航栏与状态栏样式联动；关闭主色调时导航栏使用主题正文色。",
      card: toolbarCard
    )

    let entranceRow = TiebaSettingsToggleRow()
    entranceRow.configure(
      id: "entranceAnimation",
      title: "入场动画",
      detail: "信息流与帖内首屏的级联渐入",
      isOn: entranceAnimation
    )
    entranceRow.onToggle = { [weak self] value in
      self?.handleToggle(key: "entranceAnimation", value: value, row: entranceRow, fallback: true)
    }
    self.entranceRow = entranceRow
    let entranceSection = makeSettingsSection(
      title: "动效",
      footer: "入场动画：信息流与帖内首屏的级联渐入。系统「减弱动态效果」开启时自动停用。",
      card: TiebaSettingsCardView(rows: [entranceRow])
    )

    // 初次构建即把选中态/预览同步到当前状态（避免默认参数与写入值漂移）。
    refreshDisplayedValues()

    return [
      previewSection, modeSection, paletteSection, customSection, toolbarSection, entranceSection,
    ]
  }

  private func makeModeCard(
    _ mode: TiebaThemeModeCard.Mode, title: String
  ) -> TiebaThemeModeCard {
    let card = TiebaThemeModeCard(mode: mode, title: title)
    card.onTap = { [weak self] in self?.selectMode(mode) }
    switch mode {
    case .light: lightModeCard = card
    case .dark: darkModeCard = card
    case .system: systemModeCard = card
    }
    return card
  }

  // MARK: - 状态刷新

  private var currentMode: TiebaThemeModeCard.Mode {
    let follow = TiebaPreferences.bool("followSystemDarkMode", default: true)
    if follow { return .system }
    return TiebaPreferences.bool("darkMode", default: false) ? .dark : .light
  }

  override func refreshSettingsValues() {
    refreshDisplayedValues()
  }

  private func previewColors(_ hex: String, lightTheme: String, darkTheme: String) {
    previewView?.draftPrimary = colorDraft?.hex
    let light = TiebaThemeMiniStyle(isDark: false, themeName: lightTheme, customPrimary: hex)
    let dark = TiebaThemeMiniStyle(isDark: true, themeName: darkTheme, customPrimary: hex)
    for card in [lightModeCard, darkModeCard, systemModeCard].compactMap({ $0 }) {
      card.configurePreview(light: light, dark: dark)
    }
    lightGrid?.updateCustomPrimary(hex)
    darkGrid?.updateCustomPrimary(hex)
  }

  private func refreshDisplayedValues() {
    let lightTheme = TiebaThemeCatalog.currentThemeValue(dark: false)
    let darkTheme = TiebaThemeCatalog.currentThemeValue(dark: true)
    let customPrimary = TiebaThemeCatalog.sanitizedCustomPrimary(
      TiebaPreferences.string("customPrimaryColor", default: TiebaThemePalette.defaultCustomPrimary))
    let follow = TiebaPreferences.bool("followSystemDarkMode", default: true)
    let darkMode = TiebaPreferences.bool("darkMode", default: false)
    let toolbarPrimary = TiebaPreferences.bool("toolbarPrimaryColor", default: false)
    let statusBarFontDark = TiebaPreferences.bool("statusBarFontDark", default: false)
    let entranceAnimation = TiebaPreferences.bool("entranceAnimation", default: true)

    let mode: TiebaThemeModeCard.Mode = follow ? .system : (darkMode ? .dark : .light)
    lightModeCard?.setSelected(mode == .light, animated: true)
    darkModeCard?.setSelected(mode == .dark, animated: true)
    systemModeCard?.setSelected(mode == .system, animated: true)

    let showsCustom = lightTheme == "custom" || darkTheme == "custom"
    if !showsCustom || colorDraft?.base != customPrimary { colorDraft = nil }
    previewColors(colorDraft?.hex ?? customPrimary, lightTheme: lightTheme, darkTheme: darkTheme)
    lightGrid?.setSelected(lightTheme, animated: true)
    darkGrid?.setSelected(darkTheme, animated: true)

    customColorRow?.setColor(customPrimary, preview: colorDraft?.hex)
    if let customPrimarySection {
      TiebaSettingsReveal.setHidden(
        customPrimarySection, hidden: !showsCustom, in: contentStack, animated: true)
    }

    toolbarRow?.setOn(toolbarPrimary, animated: false)
    statusBarRow?.setOn(statusBarFontDark, animated: false)
    if let statusBarRow {
      toolbarCard?.setRowHidden(statusBarRow, hidden: !toolbarPrimary, animated: true)
    }
    entranceRow?.setOn(entranceAnimation, animated: false)
    previewView?.applySettingsAppearance()
  }

  // MARK: - 动作

  private func selectMode(_ target: TiebaThemeModeCard.Mode) {
    let current = currentMode
    guard target != current else { return }
    isBatchUpdating = true
    var changed = false
    var ok = true
    switch target {
    case .light:
      if writeBool("followSystemDarkMode", false) { changed = true } else { ok = false }
      if ok {
        if writeBool("darkMode", false) { changed = true } else { ok = false }
      }
    case .dark:
      if writeBool("followSystemDarkMode", false) { changed = true } else { ok = false }
      if ok {
        if writeBool("darkMode", true) { changed = true } else { ok = false }
      }
    case .system:
      if writeBool("followSystemDarkMode", true) { changed = true } else { ok = false }
    }
    if !ok, changed, current == .system {
      writeBool("followSystemDarkMode", true)
    }
    isBatchUpdating = false
    if ok { TiebaSceneHaptics.fire("toggle") }
    refreshDisplayedValues()
    if changed { applyChrome() }
  }

  private func selectTheme(_ value: String, isDark: Bool) {
    let table = isDark ? TiebaThemeCatalog.darkThemes : TiebaThemeCatalog.lightThemes
    guard table.contains(where: { $0.value == value }) else { return }
    let key = isDark ? "darkTheme" : "lightTheme"
    let current = TiebaPreferences.string(key, allowed: table.map(\.value), default: "default")
    guard value != current else { return }
    guard writeString(key, value) else {
      refreshDisplayedValues()
      return
    }
    TiebaSceneHaptics.fire("toggle")
    applyChrome()
  }

  private func handleToggle(
    key: String, value: Bool, row: TiebaSettingsToggleRow, fallback: Bool
  ) {
    guard writeBool(key, value) else {
      row.setOn(TiebaPreferences.bool(key, default: fallback), animated: true)
      return
    }
    if key == "entranceAnimation" { return }
    applyChrome()
  }

  /// 系统取色器回调恒为 #RRGGBB；归一为大写后落库（坏值静默丢弃）。
  private func handleColor(_ value: String) {
    colorDraft = nil
    guard let upper = TiebaThemeCatalog.normalizedCustomPrimary(value) else {
      refreshDisplayedValues()
      return
    }
    guard writeString("customPrimaryColor", upper) else {
      refreshDisplayedValues()
      return
    }
    refreshDisplayedValues()
    applyChrome()
  }

  /// 当前应应用的深浅档：手动档读偏好；跟随系统档读系统场景的 appearance
  ///（不能用 view.traitCollection——窗口上可能还留着上一次手动档的 override，
  /// 切回「跟随系统」的同一拍会误算成旧档）。
  private func appliedDark() -> Bool {
    if TiebaPreferences.bool("followSystemDarkMode", default: true) {
      let systemStyle = view.window?.windowScene?.traitCollection.userInterfaceStyle
        ?? traitCollection.userInterfaceStyle
      return systemStyle == .dark
    }
    return TiebaPreferences.bool("darkMode", default: false)
  }

  private func applyChrome() {
    let dark = appliedDark()
    let themeName = TiebaThemePalette.themeName(dark: dark)
    let accent = TiebaThemePalette.accent(
      themeName: themeName,
      customPrimary: TiebaPreferenceSnapshot.string("customPrimaryColor"),
      isDark: dark
    )
    TiebaSettingsForm.applyTheme(dark: dark, accentHex: accent)
    // 跟随模式必须下发 nil：具体值会锁死窗口 trait，之后系统深浅切换应用不再跟。
    TiebaChrome.setChromeDarkMode(
      TiebaPreferences.bool("followSystemDarkMode", default: true) ? nil : dark
    )
    // 整树重扫挪到开关 0.25s 动画之后；连续切换只保留最后一次。
    chromeGlassRefresh?.cancel()
    let item = DispatchWorkItem {
      _ = TiebaChrome.forceNavBarLiquidGlass()
    }
    chromeGlassRefresh = item
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: item)
    applySettingsAppearanceRecursively()
  }
}
