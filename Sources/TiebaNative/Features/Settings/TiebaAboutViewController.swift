// TiebaAboutViewController —— 「关于」页（旧实现）
//
// 整屏原生：视图 = TiebaFormListView（plain UIView，系统表单行），数据与动作全在
// 本类里（视图逻辑全在原生）。页面结构走 TiebaFormListView，
// 这里直接挂**纯视图本体**，不需要额外的跨平台适配层。
//
// 布局与文案逐字对齐旧实现：
//   区块 1：hero 行（打包图 AboutIcon.png + 应用名 + Version x）
//   区块 2「更新」：检查更新按钮 / 结果文字行（发现新版本… | 已是最新版本）/
//                  失败文字行（检查失败：…）/ 条件出现的 Release 页面按钮
//   区块 3「仓库与致谢」：5 个仓库按钮
// 两段 footer 文案与 5 个按钮的标题/图标/URL 全部照搬（见下方常量）。
//
// 行为对齐：
//   - 触觉：每次按钮动作前 hapticForScene('press')（检查更新 / 仓库 / 打开 Release）；
//   - 检查更新：原生 GitHub 拉取（TiebaUpdateService），点完**总是**弹结果弹窗
//     （原 handleCheck 的 finally setDialogVisible(true)）；
//   - 「检查更新」按钮在检查中显示「正在检查…」且连点复用同一次请求；
//   - 结果状态跨页面存续（服务是单例，与旧实现全局 store 语义一致）；
//   - 表单染色的「默认主题不染色」规则：从原生 KV 现读 lightTheme/darkTheme，
//     主题名为 default 时不下发 tint（行图标五彩、按钮走系统蓝）——与
//     旧实现的表单染色取色逐字同义；主色取导航壳的 themeTint（= colors.primary）。
import QuartzCore
import UIKit

final class TiebaAboutViewController: UIViewController {
  // 仓库链：本应用（纯原生）← Kotlin 版（fork）← Kotlin 原版（真正原创）
  private static let repoApp = "https://github.com/toamdou/TiebaLite-IOS"
  private static let repoKotlinFork = "https://github.com/zcc10086/TiebaLite"
  private static let repoKotlinOriginal = "https://github.com/HuanCheng65/TiebaLite"
  private static let repoAiotieba = "https://github.com/Starry-OvO/aiotieba"
  private static let repoTbclient = "https://github.com/n0099/tbclient.protobuf"

  private static let updateFooter = "更新源为 GitHub 仓库（toamdou/TiebaLite-IOS）的 Releases。可在「设置 → 通用 → 自动检测更新」开启启动时自动检查。"
  private static let reposFooter = "本应用为纯原生（Swift / UIKit）实现；Kotlin 版（zcc10086/TiebaLite）fork 自 Kotlin 原版（HuanCheng65/TiebaLite），API 协议与交互均以其为参照；协议字段定义参考 aiotieba 项目与 n0099/tbclient.protobuf（贴吧客户端 protobuf 定义合集）。"

  private let service = TiebaUpdateService.shared
  private let form = TiebaFormListView(frame: .zero)
  private var observerToken: UUID?
  /// 主题类键：外观（染色/深浅）就地重算；本页行结构不随主题变，不整表重建。
  private static let appearanceKeys = ["lightTheme", "darkTheme", "customPrimaryColor"]
  /// 偏好订阅句柄：TiebaPreferenceObservation 释放即自动注销（RAII），页面不再手写 removeObserver。
  private var prefToken: TiebaPreferenceObservation?
  /// 隐藏功能解锁/开关变更时刷新区块行（含模态返回时行状态同步）。
  private var hiddenFeaturePrefToken: TiebaPreferenceObservation?
  private var styleRegistration: UITraitChangeRegistration?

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
    additionalSafeAreaInsets.bottom = 16
    view.backgroundColor = TiebaChromeTheme.current.groupedBackground
    form.translatesAutoresizingMaskIntoConstraints = false
    form.onRowPress = { [weak self] id in self?.handleRowPress(id) }
    let versionTap = UITapGestureRecognizer(target: self, action: #selector(handleVersionTap(_:)))
    versionTap.numberOfTapsRequired = 1
    // 不吞掉正常行点击/滚动；仅在落点位于版本号文字上时由 delegate 放行。
    versionTap.cancelsTouchesInView = false
    versionTap.delaysTouchesEnded = false
    versionTap.delegate = self
    form.addGestureRecognizer(versionTap)
    view.addSubview(form)
    NSLayoutConstraint.activate([
      form.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      form.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      form.topAnchor.constraint(equalTo: view.topAnchor),
      form.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])
    reloadSections()
    // 在屏时主题/主色被别处改写就地重染表单（原来只有出现时现读）。
    prefToken = TiebaPreferenceChange.observe(keys: Self.appearanceKeys) { [weak self] in
      self?.refreshAppearance()
    }
    hiddenFeaturePrefToken = TiebaPreferenceChange.observe(
      keys: [TiebaHiddenFeature.unlockedPreferenceKey, TiebaHiddenFeature.legacyUserPostPreferenceKey]
    ) { [weak self] in
      guard let self, self.viewIfLoaded?.window != nil else { return }
      self.reloadSections()
    }
    // 跟随系统时深浅由本页显式下发（form.isDark 会锁死表单自身 trait），
    // 系统切档后不重算会停在上一档（导航壳只重刷自己）。
    styleRegistration = registerForTraitChanges([UITraitUserInterfaceStyle.self]) {
      (controller: TiebaAboutViewController, _) in
      controller.refreshAppearance()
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
    // 此时 hero 行已在 window 中：VoiceOver 自定义操作确保挂到可见的版本号标签上。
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
    // 这句不是"现读偏好"：更新结果的文本行随服务状态增删（结构性），且服务观察者
    // 在离开时会被移除，回到本页必须重挂 + 用最新状态重建一次；外观重算见 refreshAppearance。
    reloadSections()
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

  // MARK: - 数据

  private func reloadSections() {
    view.backgroundColor = TiebaChromeTheme.current.groupedBackground
    form.tintHex = Self.formTintHex()
    form.isDark = TiebaChromeTheme.current.dark
    form.sections = buildSections()
  }

  /// 外观就地重算（行结构不随主题变，不重刷 sections）：深浅/主色从偏好 + 当前
  /// trait 现算 —— 导航壳的 themeTint 要等 applyTheme 重下发，广播回调里读可能读到旧值。
  private func refreshAppearance() {
    let dark = TiebaSettingsForm.isDark(in: self)
    view.backgroundColor = TiebaChromeTheme.current.groupedBackground
    form.tintHex = Self.formTintHex(dark: dark)
    form.isDark = dark
  }

  /// 旧实现表单染色取色的原生同义实现：「默认」主题不染色（nil）；其余主题下发
  /// 导航壳的 themeTint（= colors.primary）。主题名按当前深浅取 lightTheme/darkTheme
  /// （深浅用导航壳收到的 dark，即旧实现的 isDark，避免被宿主强制 trait 影响判断）。
  /// 下发前按卡片底收成 ≥4.5:1 的可读前景，避免暗色自定义主题下按钮/链接对比不足。
  private static func formTintHex(dark: Bool? = nil) -> String? {
    let isDark = dark ?? TiebaChromeTheme.current.dark
    let themeName =
      TiebaPreferenceSnapshot.string(isDark ? "darkTheme" : "lightTheme") ?? "default"
    guard themeName != "default" else { return nil }
    guard let raw = TiebaSettingsForm.tintHex(dark: isDark),
      let base = TiebaFormColor.resolve(raw)
    else { return TiebaFormListView.hexString(from: TiebaChromeTheme.current.tint) }
    let traits = UITraitCollection(userInterfaceStyle: isDark ? .dark : .light)
    let tint = base.resolvedColor(with: traits)
    let card = UIColor.secondarySystemGroupedBackground.resolvedColor(with: traits)
    return TiebaFormListView.hexString(
      from: TiebaChromeTheme.accessibleForeground(from: tint, on: card))
  }

  private func buildSections() -> [TiebaFormSection] {
    let status = service.status
    let release = service.release
    let checking = status == .checking

    var updateRows = [
      TiebaFormRow(
        id: "checkUpdate",
        kind: .button,
        title: checking ? "正在检查…" : "检查更新",
        icon: "arrow.triangle.2.circlepath"
      )
    ]
    if status == .done, let release {
      updateRows.append(TiebaFormRow(
        id: "updateResult",
        kind: .text,
        title: service.hasUpdate
          ? "发现新版本 v\(release.version)（当前 v\(service.currentVersion)）"
          : "已是最新版本（v\(service.currentVersion)）",
        textStyle: "subheadline"
      ))
    }
    if status == .error {
      // 旧实现传的是 colors.textSecondary（rgba 串）：原生表单解析不了 rgba，
      // 回落到 .label——这里用等价的系统语义 token，恢复旧实现的次级灰。
      updateRows.append(TiebaFormRow(
        id: "updateError",
        kind: .text,
        title: "检查失败：\(service.error ?? "网络异常")",
        override: TiebaAccessibleColors.metadata,
        textStyle: "footnote"
      ))
    }
    if release != nil {
      updateRows.append(TiebaFormRow(
        id: "openRelease",
        kind: .button,
        title: "在浏览器中打开 Release 页面",
        icon: "safari"
      ))
    }

    let repoButtons: [(id: String, title: String, icon: String)] = [
      ("repoApp", "本应用 · toamdou/TiebaLite-IOS", "iphone"),
      ("repoKotlinFork", "Kotlin 版 · zcc10086/TiebaLite", "arrow.triangle.branch"),
      ("repoKotlinOriginal", "Kotlin 原版 · HuanCheng65/TiebaLite", "crown.fill"),
      ("repoAiotieba", "aiotieba · Starry-OvO/aiotieba", "network"),
      ("repoTbclient", "tbclient.protobuf · n0099", "curlybraces"),
    ]

    let heroRows = [
      TiebaFormRow(
        id: "hero",
        kind: .hero,
        title: "贴吧Lite",
        subtitle: "Version \(TiebaReleaseAPI.currentVersion())",
        textStyle: "title",
        // 随包分发的松散图（原读 expo.icon 里的源图，而 .icon 文档只被 actool 编进
        // Assets.car、源文件不进包 ⇒ 那条路径一直取不到图，hero 行是空的）。
        imageName: "AboutIcon.png"
      )
    ]
    var sections = [
      TiebaFormSection(rows: heroRows),
    ]
    if TiebaHiddenFeature.isUnlocked {
      let legacyOn = TiebaHiddenFeature.legacyUserPostEnabled
      // 解锁行独立成组：与居中 hero 行同组时会继承一条起点不一致的分隔线。
      sections.append(TiebaFormSection(rows: [
        TiebaFormRow(
          id: "hiddenFeature",
          kind: .link,
          title: "隐藏功能",
          subtitle: legacyOn ? "旧版历史动态接口：已开启" : "旧版历史动态接口：已关闭",
          icon: "clock.arrow.circlepath"
        )
      ]))
    }
    sections.append(
      TiebaFormSection(
        title: "更新",
        footer: Self.updateFooter,
        rows: updateRows
      ))
    sections.append(
      TiebaFormSection(
        title: "仓库与致谢",
        footer: Self.reposFooter,
        rows: repoButtons.map { item in
          TiebaFormRow(
            id: item.id,
            kind: .button,
            title: item.title,
            icon: item.icon
          )
        }
      ))
    return sections
  }

  // MARK: - 动作

  /// 行点击的 press 触觉由表单层统一发（didSelectRowAt），这里不再重复补发。
  private func handleRowPress(_ id: String) {
    switch id {
    case "hiddenFeature":
      openHiddenFeature()
    case "checkUpdate":
      handleCheck()
    case "openRelease":
      // 原：openRelease(release?.url || RELEASES_PAGE_URL)，强制系统浏览器。
      TiebaLinkOpener.openExternal(service.release?.url ?? TiebaReleaseAPI.releasesPage)
    case "repoApp":
      openRepo(Self.repoApp)
    case "repoKotlinFork":
      openRepo(Self.repoKotlinFork)
    case "repoKotlinOriginal":
      openRepo(Self.repoKotlinOriginal)
    case "repoAiotieba":
      openRepo(Self.repoAiotieba)
    case "repoTbclient":
      openRepo(Self.repoTbclient)
    default:
      break
    }
  }

  /// 点「检查更新」= 拉一次最新 Release，然后弹窗展示版本与更新日志
  ///（原 handleCheck：await check() 之后**无条件** setDialogVisible(true)）。
  private func handleCheck() {
    Task { @MainActor [weak self] in
      await self?.service.check()
      guard let self, self.viewIfLoaded?.window != nil else { return }
      self.presentResultDialog()
    }
  }

  private func openRepo(_ url: String) {
    TiebaLinkOpener.open(url)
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
    // 解锁偏好变更会经 hiddenFeaturePrefToken 观察者触发一次 reloadSections，
    // 这里不再重复重载整表。
    let message = "隐藏功能已解锁"
    TiebaToast.show(message, success: true)
    announce(message)
  }

  private func announce(_ message: String) {
    if UIAccessibility.isVoiceOverRunning {
      UIAccessibility.post(notification: .announcement, argument: message)
    }
  }

  /// VoiceOver 下无法完成「连点版本号 5 次」手势：给版本号文字挂自定义操作作为等价入口。
  private func configureVersionAccessibility() {
    guard let label = versionLabel(in: form) else { return }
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

  /// 命中区：当前可见的 hero 版本号文字（「Version x」）外扩到至少 44pt，方便连续点按。
  private func isVersionLabelHit(_ point: CGPoint) -> Bool {
    guard let label = versionLabel(in: form) else { return false }
    let slackX = max(8, (44 - label.bounds.width) / 2)
    let slackY = max(6, (44 - label.bounds.height) / 2)
    let rect = label.convert(label.bounds, to: form).insetBy(dx: -slackX, dy: -slackY)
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
    return isVersionLabelHit(touch.location(in: form))
  }

  func gestureRecognizer(
    _ gestureRecognizer: UIGestureRecognizer,
    shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
  ) -> Bool {
    // 允许与表格滚动/单元格触摸并存：本手势仅在版本号文字上生效且不取消触摸。
    true
  }
}
