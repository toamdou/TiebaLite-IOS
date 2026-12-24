// TiebaOKSignViewController —— 一键签到设置（旧实现）
// 签到复用 TiebaSignService（首页同一条 msign 通道）；自动签到走
// TiebaBackgroundSync 的 BGTask 登记；进度观察走 addProgressObserver。
//
// 动效接线（见 docs/uikit-migration/22-接线-display-nodes.md）：
//   · D2-6：签到完成不再放 3 秒彩带 / 对勾浮层 —— 只给一次成功触觉 + 主 CTA 的柔和微光。
//   · 右上角「?」= 原生 UIAlertController 说明 Sheet，承载原先表尾的长免责文案；
//     首次进入自动展开一次（记进偏好），之后随时可点。
import UIKit

final class TiebaOKSignViewController: UIViewController, TiebaNativeScreen {
  private let form = TiebaSettingsForm.makeForm()
  private let service = TiebaSignService.shared
  private var observerID: UUID?
  private var resultDismissed = false
  private var isScheduled = false
  /// 上一拍是否在签到中：只抓「进行中 → 结束」这一拍（进度观察者每个吧都会回调一次，
  /// 不这样判会连给几十次成功触觉）。
  private var wasSigning = false
  /// 本次签到是否已经反馈过（取消/重试等重复回调都会落回这里去重）。
  private var didCelebrate = false
  /// 导航栏「?」按钮：既是首次引导气泡的锚点，也是随时再看的入口。
  private var helpButton: UIButton?
  /// 进度观察者合并重载：签到每完成一个吧都会回调一次，合并到一个短窗口内只重建一次表单。
  private var pendingProgressReload: DispatchWorkItem?
  /// 会话变化订阅（冷启动快照回填 / 登录 / 切号 / 登出）：登录页是上推表单，
  /// 关闭后宿主页不会收到 viewWillAppear，必须靠广播刷新登录门控与状态行。
  private var sessionObserver: TiebaPreferenceObservation?
  private var observedLoggedIn = false
  private var observedUid = ""

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = TiebaChromeTheme.current.groupedBackground
    form.onRowPress = { [weak self] id in self?.handleRowPress(id) }
    form.onToggle = { [weak self] id, value in self?.handleToggle(id, value) }
    form.onPick = { [weak self] id, value in self?.handlePick(id, value) }
    view.addSubview(form)
    TiebaSettingsForm.pin(form, in: view)
    installHelpButton()
    observerID = service.addProgressObserver { [weak self] in self?.scheduleProgressReload() }
    observedLoggedIn = TiebaUserAPI.isLoggedIn
    observedUid = TiebaBackgroundSnapshot.shared.uid
    let sessionToken = NotificationCenter.default.addObserver(
      forName: TiebaSession.didChangeNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self else { return }
        let loggedIn = !TiebaBackgroundSnapshot.shared.bduss.isEmpty
        let uid = TiebaBackgroundSnapshot.shared.uid
        guard loggedIn != self.observedLoggedIn || uid != self.observedUid else { return }
        self.observedLoggedIn = loggedIn
        self.observedUid = uid
        self.reload()
      }
    }
    sessionObserver = TiebaPreferenceObservation(observer: sessionToken)
    reload()
  }

  // 观察者要在主 actor 上摘（TiebaSignService 是 @MainActor 单例）。
  // 用 isolated deinit 而不是在 nonisolated deinit 里 assumeIsolated：
  // 前者由编译器保证 deinit 跑在主 actor 上，后者是「断言此刻已在」的绕过写法。
  isolated deinit {
    pendingProgressReload?.cancel()
    guard let observerID else { return }
    TiebaSignService.shared.removeProgressObserver(observerID)
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    // 首次进入给一次锚定引导（一次性，与站内其它引导同款记偏好）。
    if !TiebaPreferences.bool("okSignGuideShown", default: false) {
      TiebaPreferences.set("okSignGuideShown", bool: true)
      presentAboutSheet()
    }
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    isScheduled = TiebaBackgroundSync.shared.isAutoSignRegistered()
    reload()
  }

  func screenThemeDidChange() {
    guard isViewLoaded else { return }
    form.applyThemeAppearance()
    reload()
  }

  // MARK: - 数据

  /// 进度观察者高频回调合并：50ms 内的多次通知只落成一次 reload，避免每个吧完成
  /// 都整份重建 sections + 重新配置表单。
  private func scheduleProgressReload() {
    guard pendingProgressReload == nil else { return }
    let work = DispatchWorkItem { [weak self] in
      guard let self else { return }
      self.pendingProgressReload = nil
      guard self.isViewLoaded else { return }
      self.reload()
    }
    pendingProgressReload = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: work)
  }

  private func reload() {
    pendingProgressReload?.cancel()
    pendingProgressReload = nil
    view.backgroundColor = TiebaChromeTheme.current.groupedBackground
    let dark = TiebaSettingsForm.isDark(in: self)
    TiebaSettingsForm.reload(form, isDark: dark)

    let accent = TiebaSettingsForm.tintHex(dark: dark)
      ?? TiebaThemePalette.accent(themeName: "default", customPrimary: nil, isDark: dark)
    let loggedIn = TiebaUserAPI.isLoggedIn
    let isSigning = service.isSigning

    // 抓「进行中 → 结束」这一拍：有成功结果且没出错才庆祝（见属性注释）。
    if wasSigning && !isSigning {
      if service.lastError == nil, service.progressSuccess > 0, !didCelebrate {
        didCelebrate = true
        playSignSuccess()
      }
    }
    // 从其它页面发起的新一轮签到要重新展示结果（旧结果可能已被用户关闭）。
    if isSigning, !wasSigning { resultDismissed = false }
    wasSigning = isSigning
    if isSigning { didCelebrate = false }
    let autoSign = TiebaPreferences.bool("autoSign", default: false)
    let autoSignTime = TiebaPreferences.string("autoSignTime", default: "08:00")

    // 首屏 hero（D2-2）：一行「今日签到状态汇总」+ 一颗主 CTA。
    // 汇总取关注吧快照的 isSign（TiebaFollowedForums 跨天会按天作废签到位），
    // 拿不到快照（未登录 / 后台刷新中）就只显示 CTA，不再堆说明文案行。
    let snapshot = TiebaFollowedForums.currentSnapshot() ?? []
    let signedCount = snapshot.filter(\.isSign).count
    var statusRow = TiebaFormRow(
      id: "todayStatus",
      kind: .status,
      title: loggedIn ? "今日签到" : "一键签到",
      statusItems: loggedIn && snapshot.isEmpty == false
        ? [TiebaFormStatusItem(
            icon: "checkmark.circle.fill",
            text: "\(signedCount) / \(snapshot.count) 个吧",
            color: TiebaFormColor.resolve("systemGreen")
          )]
        : []
    )
    statusRow.trailingText = loggedIn
      ? (snapshot.isEmpty ? "下拉刷新关注吧列表" : nil)
      : "登录后可用"
    let heroRows: [TiebaFormRow] = [
      statusRow,
      TiebaFormRow(
        id: "manualSign",
        kind: .prominentButton,
        title: loggedIn ? "一键签到" : "请先登录",
        icon: "checkmark.circle.fill",
        override: TiebaFormColor.resolve(accent),
        buttonLarge: true
      ),
    ]
    var sections = [TiebaFormSection(title: nil, rows: heroRows)]

    if isSigning {
      let done = service.progressDone
      let total = service.progressItems.count
      var statsRow = TiebaFormRow(
        id: "signingStats",
        kind: .status,
        title: "",
        statusItems: [
          TiebaFormStatusItem(
            icon: "checkmark.circle.fill",
            text: "\(service.progressSuccess)",
            color: TiebaFormColor.resolve("systemGreen")
          ),
          TiebaFormStatusItem(
            icon: "xmark.circle",
            text: "\(service.progressFail)",
            color: TiebaFormColor.resolve("systemRed")
          ),
        ]
      )
      if service.progressExp > 0 {
        statsRow.trailingText = "+\(service.progressExp) 经验"
      }
      var rows = [
        TiebaFormRow(id: "signingText", kind: .text, title: "正在签到 \(done) / \(total)"),
        TiebaFormRow(
          id: "signingProgress",
          kind: .progress,
          progress: total > 0 ? min(Double(done) / Double(total), 1) : 0
        ),
        statsRow,
        TiebaFormRow(
          id: "cancelSign",
          kind: .prominentButton,
          title: "取消签到",
          icon: "xmark.circle.fill",
          override: TiebaFormColor.resolve("systemRed"),
          buttonStyle: "bordered"
        ),
      ]
      if service.progressItems.isEmpty {
        rows.removeAll { $0.id == "signingStats" }
      }
      sections.append(TiebaFormSection(title: "签到进度", rows: rows))
    } else if let error = service.lastError, !resultDismissed {
      sections.append(TiebaFormSection(
        title: "签到出错",
        rows: [
          TiebaFormRow(
            id: "errorTitle",
            kind: .text,
            title: "签到出错",
            override: TiebaFormColor.resolve("systemRed"),
            titleWeight: "semibold"
          ),
          TiebaFormRow(
            id: "errorText",
            kind: .text,
            title: error,
            override: TiebaFormColor.resolve("secondaryLabel"),
            textStyle: "subheadline"
          ),
          TiebaFormRow(id: "dismissResult", kind: .button, title: "关闭", icon: "xmark"),
        ]
      ))
    } else if !resultDismissed, !service.progressItems.isEmpty {
      var summary = "成功 \(service.progressSuccess) 个"
      if service.progressFail > 0 { summary += "，失败 \(service.progressFail) 个" }
      if service.progressExp > 0 { summary += "，获得 \(service.progressExp) 经验" }
      sections.append(TiebaFormSection(
        title: "签到结果",
        rows: [
          TiebaFormRow(
            id: "doneTitle",
            kind: .text,
            title: "签到完成",
            override: TiebaFormColor.resolve("systemGreen"),
            titleWeight: "semibold"
          ),
          TiebaFormRow(
            id: "doneSummary",
            kind: .text,
            title: summary,
            override: TiebaFormColor.resolve("secondaryLabel"),
            textStyle: "subheadline"
          ),
          TiebaFormRow(id: "dismissResult", kind: .button, title: "完成", icon: "checkmark"),
        ]
      ))
    }

    // 展示位只有灵动岛：通知栏那条进度横幅实测永远停在 0/N（投递后无人更新），
    // 已连同 signDisplayMode 偏好一起删除（用户 2026-09-15 报）。
    let displayRows = [
      TiebaFormRow(
        id: "liveActivitySignEnabled",
        kind: .toggle,
        title: "灵动岛实时进度",
        subtitle: "关闭后签到进度不再显示在灵动岛，后台静默完成",
        value: TiebaPreferences.bool("liveActivitySignEnabled", default: true) ? "1" : "0"
      ),
      TiebaFormRow(
        id: "signSilent",
        kind: .toggle,
        title: "静默显示",
        subtitle: "后台自动签到的完成通知不发声，横幅照常显示",
        value: TiebaPreferences.bool("signSilent", default: false) ? "1" : "0"
      ),
    ]
    var autoRows = [
      TiebaFormRow(
        id: "autoSign",
        kind: .toggle,
        title: "每日自动签到",
        subtitle: "在每天指定时间尝试后台自动签到",
        value: autoSign ? "1" : "0"
      )
    ]
    if autoSign {
      autoRows.append(TiebaFormRow(id: "autoSignTime", kind: .datePicker, title: "签到时间", value: autoSignTime))
    }
    if isScheduled {
      autoRows.append(TiebaFormRow(
        id: "scheduledHint",
        kind: .text,
        title: "将在每天 \(autoSignTime) 自动签到",
        override: TiebaFormColor.resolve("secondaryLabel"),
        textStyle: "caption"
      ))
    }
    // D2-2：常驻配置只留两组 —— 「自动签到」与「签到策略」（进度显示并入自动签到）。
    autoRows.append(contentsOf: displayRows)
    sections.append(TiebaFormSection(title: "自动签到", rows: autoRows))

    sections.append(TiebaFormSection(
      title: "签到策略",
      rows: [
        TiebaFormRow(
          id: "slowSignMode",
          kind: .toggle,
          title: "慢速模式",
          subtitle: "降低签到速度，减少被限制的风险",
          value: TiebaPreferences.bool("slowSignMode", default: false) ? "1" : "0"
        ),
        TiebaFormRow(
          id: "failAutoStop",
          kind: .toggle,
          title: "失败自动停止",
          subtitle: "遇到签到失败时立即停止",
          value: TiebaPreferences.bool("failAutoStop", default: true) ? "1" : "0"
        ),
        TiebaFormRow(
          id: "useOfficialSign",
          kind: .toggle,
          title: "使用官方批量签到",
          subtitle: "优先使用贴吧官方批量签到接口",
          value: TiebaPreferences.bool("useOfficialSign", default: true) ? "1" : "0"
        ),
      ]
    ))

    if !service.progressItems.isEmpty, !isSigning {
      sections.append(TiebaFormSection(title: "进度列表", rows: [progressSummaryRow()]))
    } else if !service.progressItems.isEmpty {
      sections.append(TiebaFormSection(
        title: "进度列表",
        rows: service.progressItems.map { item in
          var row = TiebaFormRow(id: "progress:\(item.forumId)", kind: .status, title: item.forumName)
          switch item.status {
          case "success":
            row.statusItems = [TiebaFormStatusItem(
              icon: "checkmark.circle.fill",
              text: item.exp > 0 ? "+\(item.exp)" : "",
              color: TiebaFormColor.resolve("systemGreen")
            )]
          case "failed":
            row.statusItems = [TiebaFormStatusItem(icon: "xmark.circle", text: "", color: TiebaFormColor.resolve("systemRed"))]
          case "signing":
            row.showsSpinner = true
          default:
            row.trailingText = "等待中"
          }
          return row
        }
      ))
    }

    // 内容完全一致时跳过下发（表单内部另有结构 diff，这里再省掉一次无意义 reconfigure）；
    // 进度/状态行内容变化时仍走表单的 content-only 局部重配，不整表 reload、不丢滚动位。
    if form.sections != sections {
      form.sections = sections
    }
  }

  private func progressSummaryRow() -> TiebaFormRow {
    var items = [
      TiebaFormStatusItem(
        icon: "checkmark.circle.fill",
        text: "\(service.progressSuccess)",
        color: TiebaFormColor.resolve("systemGreen")
      )
    ]
    if service.progressFail > 0 {
      items.append(TiebaFormStatusItem(
        icon: "xmark.circle",
        text: "\(service.progressFail)",
        color: TiebaFormColor.resolve("systemRed")
      ))
    }
    var row = TiebaFormRow(id: "progressSummary", kind: .status, title: "", statusItems: items)
    if service.progressExp > 0 {
      row.trailingText = "共 \(service.progressItems.count) 个吧 · +\(service.progressExp) 经验"
    }
    return row
  }

  // MARK: - 动作

  private func handleRowPress(_ id: String) {
    switch id {
    case "manualSign":
      TiebaSceneHaptics.fire("press")
      startSign()
    case "cancelSign":
      TiebaSceneHaptics.fire("press")
      service.cancel()
    case "dismissResult":
      TiebaSceneHaptics.fire("press")
      resultDismissed = true
      reload()
    default:
      break
    }
  }

  private func startSign() {
    guard TiebaUserAPI.isLoggedIn else {
      let alert = UIAlertController(title: "提示", message: "请先登录后再使用一键签到", preferredStyle: .alert)
      alert.addAction(UIAlertAction(title: "取消", style: .cancel))
      alert.addAction(UIAlertAction(title: "去登录", style: .default) { _ in
        TiebaNavigator.shared.navigate(.login)
      })
      present(alert, animated: true)
      return
    }
    guard !service.isSigning else { return }
    resultDismissed = false
    service.start(presenter: self)
    reload()
  }

  private func handleToggle(_ id: String, _ value: Bool) {
    switch id {
    case "autoSign":
      TiebaSceneHaptics.fire("toggle")
      setAutoSign(value)
    case "slowSignMode", "failAutoStop", "useOfficialSign", "signSilent":
      TiebaSceneHaptics.fire("toggle")
      TiebaPreferences.set(id, bool: value)
    case "liveActivitySignEnabled":
      TiebaSceneHaptics.fire("toggle")
      TiebaPreferences.set(id, bool: value)
      if !value { recoverStaleSignActivities() }
    default:
      break
    }
  }

  private func handlePick(_ id: String, _ value: String) {
    switch id {
    case "autoSignTime":
      let previous = TiebaPreferences.string("autoSignTime", default: "08:00")
      TiebaPreferences.set("autoSignTime", string: value)
      if TiebaPreferences.bool("autoSign", default: false) {
        if !registerAutoSign(value) {
          // 原生登记失败回滚为旧值，避免 UI 与定时任务不一致。
          TiebaPreferences.set("autoSignTime", string: previous)
          isScheduled = false
          showError("更新签到时间失败")
        } else {
          isScheduled = true
        }
      }
      reload()
    default:
      break
    }
  }

  /// 开/关自动签到：失败回滚偏好，避免 UI 与定时任务不一致。
  private func setAutoSign(_ enabled: Bool) {
    if enabled {
      let time = TiebaPreferences.string("autoSignTime", default: "08:00")
      guard registerAutoSign(time) else {
        TiebaPreferences.set("autoSign", bool: false)
        isScheduled = false
        showError("设置自动签到失败")
        reload()
        return
      }
      TiebaPreferences.set("autoSign", bool: true)
      isScheduled = true
    } else {
      TiebaPreferences.set("autoSign", bool: false)
      TiebaBackgroundSync.shared.cancelAutoSign()
      TiebaBackgroundSync.shared.cancelSignReminder()
      isScheduled = false
    }
    reload()
  }

  private func registerAutoSign(_ time: String) -> Bool {
    let parts = time.split(separator: ":").compactMap { Int($0) }
    guard parts.count == 2, (0...23).contains(parts[0]), (0...59).contains(parts[1]) else {
      return false
    }
    do {
      try TiebaBackgroundSync.shared.registerAutoSign(hour: parts[0], minute: parts[1])
      TiebaBackgroundSync.shared.scheduleSignReminder(hour: parts[0], minute: parts[1])
      return true
    } catch {
      return false
    }
  }

  private func showError(_ message: String) {
    let alert = UIAlertController(title: "错误", message: message, preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: "知道了", style: .cancel))
    present(alert, animated: true)
  }

  // MARK: - 引导气泡与成功动效

  /// 导航栏右侧「?」。用 customView 而不是 UIBarButtonItem(image:)：气泡要锚到
  /// 这颗按钮上，必须自己拿得住这个视图。
  private func installHelpButton() {
    let button = UIButton(type: .system)
    button.setImage(
      UIImage(systemName: "questionmark.circle", withConfiguration: UIImage.SymbolConfiguration(pointSize: 17)),
      for: .normal
    )
    // 44×44 命中区（bar item customView 的 HIG 最小命中尺寸）。
    button.frame = CGRect(x: 0, y: 0, width: 44, height: 44)
    button.accessibilityLabel = "一键签到说明"
    button.accessibilityHint = "查看一键签到与自动签到说明"
    button.addAction(UIAction { [weak self] _ in
      TiebaSceneHaptics.fire("press")
      self?.presentAboutSheet()
    }, for: .touchUpInside)
    navigationItem.rightBarButtonItem = UIBarButtonItem(customView: button)
    helpButton = button
  }

  /// 右上角「?」：原生说明 Sheet（承载原先表尾的长免责文案）。
  private func presentAboutSheet() {
    guard presentedViewController == nil else { return }
    let alert = UIAlertController(
      title: "关于一键签到",
      message: "一键签到会依次为您关注的每一个贴吧签到。开启「每日自动签到」后，应用会在每天指定时间通过后台任务自动完成，无需手动操作。频繁签到可能被贴吧系统临时限制，建议开启「慢速模式」降低风险；遇到失败可选择「失败自动停止」。",
      preferredStyle: .alert
    )
    alert.addAction(UIAlertAction(title: "知道了", style: .cancel))
    present(alert, animated: true)
  }

  /// 签到成功：一次成功触觉（D2-6：不再放 3 秒全屏彩带/对勾浮层；本轮 reload 由
  /// 进度观察者驱动，这里不再重入 reload）。
  private func playSignSuccess() {
    guard view.window != nil else { return }
    TiebaSceneHaptics.fire("action-success")
  }

  /// 切「通知栏」/关灵动岛时结束在场的签到 Live Activity（与旧实现同款清理）。
  private func recoverStaleSignActivities() {
    Task { @MainActor in
      await TiebaLiveActivityManager.shared.endAllInterrupted()
    }
  }
}
