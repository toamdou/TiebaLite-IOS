// TiebaAboutViewController —— 关于
//
// 结构：单一 App 图标 Hero（AboutIcon.png + 贴吧Lite）→ 应用信息卡（版本号 / 更新日志 /
// 开源许可 / 隐私说明 / 反馈问题）→ 解锁后出现的隐藏功能入口（副标题「查看旧回复：
// 已开启 / 已关闭」）→ 更新检查（结果文案 / 错误 / Release 链接）。仓库致谢与 GPL-3.0
// 链接在「开源许可」页；隐私清单说明在「隐私说明」页（均为本地二级页）。
// 行为完整保留：真实版本号、检查更新结果弹窗、更新服务观察者生命周期、版本号连点 5 次
// （相邻间隔 ≤ 2 秒）解锁、VoiceOver 自定义操作「解锁隐藏功能」、Toast 文案与
// DEBUG TIEBA_UI_TEST_OPEN_HIDDEN 自动进入隐藏功能页。
import QuartzCore
import UIKit

final class TiebaAboutViewController: TiebaSettingsPageController {
  private static let repoApp = "https://github.com/toamdou/TiebaLite-IOS"
  private static let issuesURL = "https://github.com/toamdou/TiebaLite-IOS/issues"

  private static let updateFooter = "更新源为 GitHub 仓库（toamdou/TiebaLite-IOS）的 Releases。可在「设置 → 关于 → 自动检测更新」开启启动时自动检查。"
  private static let reposFooter = "本应用为纯原生（Swift / UIKit）实现；Kotlin 版（zcc10086/TiebaLite）fork 自 Kotlin 原版（HuanCheng65/TiebaLite），API 协议与交互均以其为参照；协议字段定义参考 aiotieba 项目与 n0099/tbclient.protobuf（贴吧客户端 protobuf 定义合集）。"
  fileprivate static let licensesURL = "https://github.com/toamdou/TiebaLite-IOS/blob/main/LICENSE"
  fileprivate static let privacyManifestURL = "https://github.com/toamdou/TiebaLite-IOS/blob/main/TiebaLite/PrivacyInfo.xcprivacy"
  fileprivate static let repoEntries: [(title: String, url: String)] = [
    ("本应用 · toamdou/TiebaLite-IOS", repoApp),
    ("Kotlin 版 · zcc10086/TiebaLite", "https://github.com/zcc10086/TiebaLite"),
    ("Kotlin 原版 · HuanCheng65/TiebaLite", "https://github.com/HuanCheng65/TiebaLite"),
    ("aiotieba · Starry-OvO/aiotieba", "https://github.com/Starry-OvO/aiotieba"),
    ("tbclient.protobuf · n0099", "https://github.com/n0099/tbclient.protobuf"),
  ]
  fileprivate static var licensesReposFooter: String { reposFooter }

  override var settingsScreenTitle: String? { "关于" }

  private let service = TiebaUpdateService.shared
  private var observerToken: UUID?
  private static let appearanceKeys = ["lightTheme", "darkTheme", "customPrimaryColor"]
  private var prefToken: TiebaPreferenceObservation?
  private var hiddenFeaturePrefToken: TiebaPreferenceObservation?

  private var versionRow: TiebaSettingsStaticValueRow?
  private var hiddenFeatureRow: TiebaSettingsLinkRow?
  private var hiddenSection: UIView?
  private var lastHiddenUnlocked = false

  isolated deinit {
    if let observerToken {
      TiebaUpdateService.shared.removeObserver(observerToken)
    }
  }

  // 隐藏功能解锁：连点「Version x」5 次（相邻两次间隔不超过 2 秒），解锁前无可见提示。
  private static let unlockTapCount = 5
  private static let unlockTapMaxInterval: CFTimeInterval = 2.0
  private var unlockTapCount = 0
  private var lastUnlockTapTime: CFTimeInterval = 0

  override func viewDidLoad() {
    super.viewDidLoad()
    let versionTap = UITapGestureRecognizer(target: self, action: #selector(handleVersionTap(_:)))
    versionTap.numberOfTapsRequired = 1
    // 不吞掉正常行点击/滚动；仅在落点位于版本号文字上时由 delegate 放行。
    versionTap.cancelsTouchesInView = false
    versionTap.delaysTouchesEnded = false
    versionTap.delegate = self
    scrollView.addGestureRecognizer(versionTap)

    // 在屏时主题/主色被别处改写就地重算外观。
    prefToken = TiebaPreferenceChange.observe(keys: Self.appearanceKeys) { [weak self] in
      self?.screenThemeDidChange()
    }
    hiddenFeaturePrefToken = TiebaPreferenceChange.observe(
      keys: [TiebaHiddenFeature.unlockedPreferenceKey, TiebaHiddenFeature.legacyUserPostPreferenceKey]
    ) { [weak self] in
      guard let self, self.viewIfLoaded?.window != nil else { return }
      self.refreshHiddenFeatureState(animated: true)
    }
  }

  #if DEBUG
  private var didAutoOpenHidden = false

  /// 无头验证：解锁后自动进入隐藏功能页（DEBUG 专用，不影响正常交互）。
  /// 启动直达 settings/about 时本页压栈转场可能尚未落定，同步再 push 会被导航栈
  /// 忽略（停在关于页）；因此延后到当前转场结束后的下一轮 runloop 再压栈，
  /// 若目标页仍未入栈则短暂重试，成功后不再重复。
  private func autoOpenHiddenFeatureIfNeeded(attempt: Int = 0) {
    guard ProcessInfo.processInfo.environment["TIEBA_UI_TEST_OPEN_HIDDEN"] == "1" else { return }
    guard let nav = navigationController else {
      retryAutoOpenHiddenFeature(attempt: attempt)
      return
    }
    if nav.viewControllers.contains(where: { $0 is TiebaHiddenFeatureViewController }) { return }
    guard viewIfLoaded?.window != nil else { return }
    let top = nav.topViewController
    let aboutOnTop = top === self || top === parent
    if nav.transitionCoordinator != nil || !aboutOnTop {
      retryAutoOpenHiddenFeature(attempt: attempt)
      return
    }
    openHiddenFeature()
    // push 若仍被系统丢弃，稍后按同一入口补压一次（已成功时上面的 contains 早退）。
    retryAutoOpenHiddenFeature(attempt: attempt, delay: 0.2)
  }

  private func retryAutoOpenHiddenFeature(attempt: Int, delay: TimeInterval = 0.1) {
    guard attempt < 30 else { return }
    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
      self?.autoOpenHiddenFeatureIfNeeded(attempt: attempt + 1)
    }
  }
  #endif

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    // 此时版本号行已在 window 中：VoiceOver 自定义操作确保挂到可见的版本号标签上。
    configureVersionAccessibility()
    #if DEBUG
    if ProcessInfo.processInfo.environment["TIEBA_UI_TEST_OPEN_HIDDEN"] == "1",
      !didAutoOpenHidden
    {
      didAutoOpenHidden = true
      // 先让当前压栈转场落定（下一轮 runloop），再由 helper 等转场空档并补压。
      DispatchQueue.main.async { [weak self] in
        self?.autoOpenHiddenFeatureIfNeeded()
      }
    }
    #endif
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    configureVersionAccessibility()
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    // 更新结果的文本行随服务状态增删（结构性），且服务观察者在离开时会被移除，
    // 回到本页必须重挂 + 用最新状态重建一次。
    if let observerToken {
      service.removeObserver(observerToken)
      self.observerToken = nil
    }
    observerToken = service.addObserver { [weak self] in self?.reloadSections() }
  }

  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    if let observerToken {
      service.removeObserver(observerToken)
      self.observerToken = nil
    }
    resetUnlockTaps()
  }

  // MARK: - 内容

  override func refreshSettingsValues() {
    reloadSections()
  }

  private func reloadSections() {
    reloadSettingsContent(preservingOffset: true)
  }

  override func reloadSettingsContent(preservingOffset: Bool = true) {
    super.reloadSettingsContent(preservingOffset: preservingOffset)
    configureVersionAccessibility()
  }

  override func makeSettingsContent() -> [UIView] {
    versionRow = nil
    hiddenFeatureRow = nil
    hiddenSection = nil

    let hero = TiebaSettingsHeroView()
    let heroSection = makeSettingsSection(title: nil, footer: nil, card: hero)

    let versionValue = "Version \(TiebaReleaseAPI.currentVersion())"
    let versionRow = TiebaSettingsStaticValueRow()
    versionRow.configure(title: "版本号", value: versionValue)
    versionRow.titleLabel.isAccessibilityElement = false
    versionRow.valueLabel.isAccessibilityElement = true
    versionRow.valueLabel.accessibilityLabel = "版本号"
    versionRow.valueLabel.accessibilityValue = versionValue
    versionRow.valueLabel.accessibilityTraits = .staticText
    self.versionRow = versionRow

    let changelogRow = TiebaSettingsLinkRow()
    changelogRow.configure(
      title: "更新日志",
      detail: "在浏览器中查看 GitHub Releases 更新记录",
      showsChevron: true
    )
    changelogRow.onTap = {
      TiebaLinkOpener.openExternal(TiebaReleaseAPI.releasesPage)
    }

    let licensesRow = TiebaSettingsLinkRow()
    licensesRow.configure(
      title: "开源许可",
      detail: "GPL-3.0 许可证与开源项目致谢",
      showsChevron: true
    )
    licensesRow.onTap = { [weak self] in
      self?.pushLocal(TiebaOpenSourceLicensesViewController())
    }

    let privacyRow = TiebaSettingsLinkRow()
    privacyRow.configure(
      title: "隐私说明",
      detail: "隐私清单与本地数据使用说明",
      showsChevron: true
    )
    privacyRow.onTap = { [weak self] in
      self?.pushLocal(TiebaPrivacyStatementViewController())
    }

    let feedbackRow = TiebaSettingsLinkRow()
    feedbackRow.configure(
      title: "反馈问题",
      detail: "在 GitHub Issues 反馈问题与建议",
      showsChevron: true
    )
    feedbackRow.onTap = {
      TiebaLinkOpener.open(Self.issuesURL)
    }

    let infoSection = makeSettingsSection(
      title: "许可与隐私",
      footer: nil,
      card: TiebaSettingsCardView(rows: [licensesRow, privacyRow])
    )
    let feedbackSection = makeSettingsSection(
      title: "反馈", footer: nil, card: TiebaSettingsCardView(rows: [feedbackRow])
    )

    let unlocked = TiebaHiddenFeature.isUnlocked
    lastHiddenUnlocked = unlocked
    let hiddenRow = TiebaSettingsLinkRow()
    hiddenRow.configure(
      title: "隐藏功能",
      detail: hiddenSubtitle(unlocked: unlocked),
      showsChevron: true
    )
    hiddenRow.onTap = { [weak self] in self?.openHiddenFeature() }
    hiddenFeatureRow = hiddenRow
    let hiddenCard = TiebaSettingsCardView(rows: [hiddenRow])
    let hiddenSection = makeSettingsSection(title: nil, footer: nil, card: hiddenCard)
    hiddenSection.isHidden = !unlocked
    self.hiddenSection = hiddenSection

    let status = service.status
    let release = service.release
    let checking = status == .checking
    var updateRows: [UIView] = [versionRow, changelogRow]
    let checkRow = TiebaSettingsActionRow()
    checkRow.configure(
      title: checking ? "正在检查…" : "检查更新",
      detail: nil,
      style: .brand,
      showsChevron: false
    )
    checkRow.setRowEnabled(!checking)
    checkRow.onTap = { [weak self] in self?.handleCheck() }
    updateRows.append(checkRow)
    if status == .done, let release {
      let resultRow = TiebaSettingsTextRow()
      resultRow.configure(
        text: service.hasUpdate
          ? "发现新版本 v\(release.version)（当前 v\(service.currentVersion)）"
          : "已是最新版本（v\(service.currentVersion)）",
        style: .primary
      )
      updateRows.append(resultRow)
    }
    if status == .error {
      let errorRow = TiebaSettingsTextRow()
      errorRow.configure(
        text: "检查失败：\(service.error ?? "网络异常")",
        style: .secondary
      )
      updateRows.append(errorRow)
    }
    if release != nil {
      let openReleaseRow = TiebaSettingsActionRow()
      openReleaseRow.configure(
        title: "在浏览器中打开 Release 页面",
        detail: nil,
        style: .brand,
        showsChevron: false
      )
      openReleaseRow.onTap = { [weak self] in
        TiebaLinkOpener.openExternal(
          self?.service.release?.url ?? TiebaReleaseAPI.releasesPage)
      }
      updateRows.append(openReleaseRow)
    }
    let updateSection = makeSettingsSection(
      title: "版本与更新",
      footer: Self.updateFooter,
      card: TiebaSettingsCardView(rows: updateRows)
    )

    return [heroSection, updateSection, infoSection, feedbackSection, hiddenSection]
  }

  private func hiddenSubtitle(unlocked: Bool) -> String {
    guard unlocked else { return "" }
    return TiebaHiddenFeature.legacyUserPostEnabled ? "查看旧回复：已开启" : "查看旧回复：已关闭"
  }

  private func refreshHiddenFeatureState(animated: Bool) {
    let unlocked = TiebaHiddenFeature.isUnlocked
    hiddenFeatureRow?.setDetail(hiddenSubtitle(unlocked: unlocked))
    if let hiddenSection {
      if lastHiddenUnlocked != unlocked {
        lastHiddenUnlocked = unlocked
        TiebaSettingsReveal.setHidden(
          hiddenSection, hidden: !unlocked, in: contentStack, animated: animated)
      } else {
        hiddenSection.isHidden = !unlocked
      }
    }
    configureVersionAccessibility()
  }

  // MARK: - 动作

  private func handleCheck() {
    Task { @MainActor [weak self] in
      await self?.service.check()
      guard let self, self.viewIfLoaded?.window != nil else { return }
      self.presentResultDialog()
    }
  }

  private func openHiddenFeature() {
    let detail = TiebaHiddenFeatureViewController()
    if let nav = navigationController {
      nav.pushViewController(detail, animated: true)
    } else {
      let nav = UINavigationController(rootViewController: detail)
      let theme = TiebaChromeTheme.current
      nav.navigationBar.tintColor = theme.navTint
      nav.view.backgroundColor = theme.background
      present(nav, animated: true)
    }
  }

  // MARK: - 隐藏功能解锁（连点版本号 5 次）

  @objc private func handleVersionTap(_ gesture: UITapGestureRecognizer) {
    guard !TiebaHiddenFeature.isUnlocked else { return }
    let now = CACurrentMediaTime()
    if now - lastUnlockTapTime > Self.unlockTapMaxInterval {
      unlockTapCount = 0
    }
    lastUnlockTapTime = now
    unlockTapCount += 1
    guard unlockTapCount >= Self.unlockTapCount else { return }
    performUnlock()
  }

  private func performUnlock() {
    resetUnlockTaps()
    guard TiebaHiddenFeature.unlock(), TiebaHiddenFeature.isUnlocked else {
      TiebaSceneHaptics.fire("action-fail")
      let message = "解锁失败，请重试"
      TiebaToast.show(message, success: false)
      announce(message)
      return
    }
    TiebaSceneHaptics.fire("action-success")
    let message = "隐藏功能已解锁"
    TiebaToast.show(message, success: true)
    announce(message)
    refreshHiddenFeatureState(animated: true)
    configureVersionAccessibility()
  }

  private func announce(_ message: String) {
    if UIAccessibility.isVoiceOverRunning {
      UIAccessibility.post(notification: .announcement, argument: message)
    }
  }

  /// VoiceOver 下无法完成「连点版本号 5 次」手势：给版本号文字挂自定义操作作为等价入口。
  private func configureVersionAccessibility() {
    guard let label = versionLabel(in: scrollView) else { return }
    if TiebaHiddenFeature.isUnlocked {
      if label.accessibilityCustomActions != nil { label.accessibilityCustomActions = nil }
      return
    }
    guard label.accessibilityCustomActions == nil else { return }
    label.accessibilityCustomActions = [
      UIAccessibilityCustomAction(name: "解锁隐藏功能") { [weak self] _ in
        guard let self else { return false }
        self.performUnlock()
        return true
      }
    ]
  }

  private func resetUnlockTaps() {
    unlockTapCount = 0
    lastUnlockTapTime = 0
  }

  /// 命中区：当前可见的版本号文字（「Version x」）外扩到至少 44pt，方便连续点按。
  private func isVersionLabelHit(_ point: CGPoint) -> Bool {
    guard let label = versionLabel(in: scrollView) else { return false }
    let slackX = max(TiebaDesignSystem.Space.s, (44 - label.bounds.width) / 2)
    let slackY = max(TiebaDesignSystem.Space.xs, (44 - label.bounds.height) / 2)
    let rect = label.convert(label.bounds, to: scrollView).insetBy(dx: -slackX, dy: -slackY)
    return rect.contains(point)
  }

  private func versionLabel(in view: UIView) -> UILabel? {
    if let label = view as? UILabel, !label.isHidden, label.window != nil,
      let text = label.text, text.hasPrefix("Version ")
    {
      return label
    }
    for subview in view.subviews {
      if let found = versionLabel(in: subview) { return found }
    }
    return nil
  }

  private func presentResultDialog() {
    // 连点两次时第一次的请求仍在飞：第二次的 check() 早退，这里立刻弹
    // 「正在检查更新…」，结果落地时弹窗内部自行刷新（订阅服务状态）。
    guard presentedViewController == nil else { return }
    present(TiebaUpdateDialogViewController(), animated: true)
  }
}

extension TiebaAboutViewController: UIGestureRecognizerDelegate {
  func gestureRecognizer(
    _ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch
  ) -> Bool {
    guard !TiebaHiddenFeature.isUnlocked else { return false }
    return isVersionLabelHit(touch.location(in: scrollView))
  }

  func gestureRecognizer(
    _ gestureRecognizer: UIGestureRecognizer,
    shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
  ) -> Bool {
    // 允许与滚动/单元格触摸并存：本手势仅在版本号文字上生效且不取消触摸。
    true
  }
}

// MARK: - 开源许可（本地二级页）

final class TiebaOpenSourceLicensesViewController: TiebaSettingsPageController {
  override var settingsScreenTitle: String? { "开源许可" }

  override func makeSettingsContent() -> [UIView] {
    let licenseRow = TiebaSettingsLinkRow()
    licenseRow.configure(
      title: "GPL-3.0 许可证全文",
      detail: "在浏览器中查看仓库 LICENSE",
      showsChevron: true
    )
    licenseRow.onTap = {
      TiebaLinkOpener.open(TiebaAboutViewController.licensesURL)
    }
    let licenseSection = makeSettingsSection(
      title: "许可证",
      footer: "本应用以 GNU General Public License v3.0 发布；完整条款见仓库 LICENSE 文件。",
      card: TiebaSettingsCardView(rows: [licenseRow])
    )

    let repoRows: [UIView] = TiebaAboutViewController.repoEntries.map { item in
      let row = TiebaSettingsLinkRow()
      row.configure(title: item.title, detail: nil, showsChevron: true)
      row.onTap = { TiebaLinkOpener.open(item.url) }
      return row
    }
    let reposSection = makeSettingsSection(
      title: "仓库与致谢",
      footer: TiebaAboutViewController.licensesReposFooter,
      card: TiebaSettingsCardView(rows: repoRows)
    )
    return [licenseSection, reposSection]
  }
}

// MARK: - 隐私说明（本地二级页，依据随包 PrivacyInfo.xcprivacy）

final class TiebaPrivacyStatementViewController: TiebaSettingsPageController {
  override var settingsScreenTitle: String? { "隐私说明" }

  override func makeSettingsContent() -> [UIView] {
    let statementLabel = UILabel()
    statementLabel.numberOfLines = 0
    statementLabel.font = TiebaSettingsStyle.detailFont()
    statementLabel.textColor = TiebaSettingsStyle.metadata
    statementLabel.text = """
      本应用不跟踪用户，也不收集任何数据。

      应用隐私清单（PrivacyInfo.xcprivacy）声明：
      · NSPrivacyTracking：否
      · NSPrivacyCollectedDataTypes：空
      """
    let statementSection = makeSettingsSection(
      title: "数据收集与跟踪",
      footer: "以下内容依据随应用打包的 PrivacyInfo.xcprivacy 整理。",
      card: TiebaSettingsCardView(content: statementLabel, padding: TiebaDesignSystem.Space.m)
    )

    let apiTexts = [
      "UserDefaults（CA92.1）：仅用于在本机保存应用偏好设置与界面状态。",
      "文件时间戳（C617.1、0A2A.1、3B52.1）：用于读取本地缓存与临时文件的时间信息（如缓存清理与展示）。",
      "系统启动时间（35F9.1）：用于计算应用内耗时、节流与刷新时间间隔。",
      "磁盘空间（E174.1、85F4.1）：用于检查可用存储空间并管理图片缓存。",
    ]
    let apiRows: [UIView] = apiTexts.map { text in
      let row = TiebaSettingsTextRow()
      row.configure(text: text, style: .primary)
      return row
    }
    let apiSection = makeSettingsSection(
      title: "访问的 API 与用途",
      footer: "以上均为隐私清单声明的「所需原因 API」，仅用于应用自身功能，不用于跨 App 跟踪或广告。",
      card: TiebaSettingsCardView(rows: apiRows)
    )

    let manifestRow = TiebaSettingsLinkRow()
    manifestRow.configure(
      title: "查看完整隐私清单（GitHub）",
      detail: "TiebaLite/PrivacyInfo.xcprivacy",
      showsChevron: true
    )
    manifestRow.onTap = {
      TiebaLinkOpener.open(TiebaAboutViewController.privacyManifestURL)
    }
    let manifestSection = makeSettingsSection(
      title: "完整隐私清单",
      footer: "页面内容如与清单不一致，以随应用打包的 PrivacyInfo.xcprivacy 为准。",
      card: TiebaSettingsCardView(rows: [manifestRow])
    )

    return [statementSection, apiSection, manifestSection]
  }
}
