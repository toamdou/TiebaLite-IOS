// TiebaOKSignViewController —— 一键签到设置（设置页视觉重构）
//
// 保留全部既有能力与真实偏好键：
//   · 手动一键签到 / 取消 / 重试（复用 TiebaSignService 的 msign / 单吧 sign 通道），
//     进度观察者 50ms 合并、完成触觉、结果关闭与逐吧进度折叠列表；
//   · 每日自动签到 + 时间（BGTask 登记 / 失败回滚 / 提醒重排，与冷启动重排同一契约）；
//   · 失败自动停止 / 慢速模式 / 官方批量通道 / 灵动岛实时进度 / 静默通知；
//   · 登录守卫 / 会话变化刷新 / 首次进入说明弹窗 / 右上角帮助；
//   · 灵动岛关闭时的残留活动清理（endAllInterrupted）。
//
// 持久化模型保持“即时写盘 + 立即刷新后台调度”（无中间态），因此不做假“保存”按钮：
// 修改即时生效；页面底部固定操作区承载主 CTA / 取消，并明确提示“设置修改即时生效”。
import UIKit

final class TiebaOKSignViewController: UIViewController, TiebaNativeScreen, TiebaSignToastHosting {
  private let service = TiebaSignService.shared

  // MARK: - 页面骨架

  private let scrollView = UIScrollView()
  private let contentContainer = UIView()
  private let contentStack = UIStackView()
  private let titleLabel = TiebaOKSignTypography.makeLabel(
    font: TiebaOKSignTypography.text(22, .semibold),
    color: TiebaOKSignTheme.label
  )
  private let headerSubtitleLabel = TiebaOKSignTypography.makeLabel(
    font: TiebaOKSignTypography.text(13, .regular),
    color: TiebaOKSignTheme.secondaryLabel
  )
  private let scopeCard = TiebaOKSignCardView()
  private let scopeRow = TiebaOKSignScopeRow()
  private let timeCard = TiebaOKSignCardView()
  private let autoSignRow = TiebaOKSignToggleRow()
  private let timeRow = TiebaOKSignTimeRow()
  private let strategyCard = TiebaOKSignCardView()
  private let resultCard = TiebaOKSignResultCardView()
  private let bottomBar = TiebaOKSignBottomBar()
  private var strategyRows: [String: TiebaOKSignToggleRow] = [:]
  private let strategySpecs: [(id: String, title: String, subtitle: String)] = [
    ("failAutoStop", "失败自动停止", "遇到签到失败时立即停止"),
    ("slowSignMode", "慢速模式", "降低签到速度，减少被限制的风险"),
    ("useOfficialSign", "使用官方批量签到", "优先使用贴吧官方批量签到接口"),
    ("liveActivitySignEnabled", "灵动岛实时进度", "关闭后签到进度不再显示在灵动岛，后台静默完成"),
    ("signSilent", "静默显示", "后台自动签到的完成通知不发声，横幅照常显示"),
  ]

  private lazy var helpButton: UIButton = {
    let button = UIButton(type: .system)
    button.setImage(
      UIImage(
        systemName: "questionmark.circle",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 17)
      ),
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
    return button
  }()

  /// 复用一个 bar item，避免导航壳每次同步都因新 item 实例重建 customView。
  private lazy var helpBarButtonItem = UIBarButtonItem(customView: helpButton)

  // MARK: - 状态

  private var observerID: UUID?
  private var resultDismissed = false
  private var isProgressExpanded = false
  private var isScheduled = false
  /// 上一拍是否在签到中：只抓「进行中 → 结束」这一拍（进度观察者每个吧都会回调一次，
  /// 不这样判会连给几十次成功触觉）。
  private var wasSigning = false
  /// 本次签到是否已经反馈过（取消/重试等重复回调都会落回这里去重）。
  private var didCelebrate = false
  /// 进度观察者合并重载：签到每完成一个吧都会回调一次，合并到一个短窗口内只更新一次界面。
  private var pendingProgressReload: DispatchWorkItem?
  /// 会话变化订阅（冷启动快照回填 / 登录 / 切号 / 登出）：登录页是上推表单，
  /// 关闭后宿主页不会收到 viewWillAppear，必须靠广播刷新登录门控与状态行。
  private var sessionObserver: TiebaPreferenceObservation?
  private var observedLoggedIn = false
  private var observedUid = ""

  // MARK: - TiebaNativeScreen / Toast 宿主

  var screenTitle: String? { "" }
  var screenRightBarItems: [UIBarButtonItem]? {
    [helpBarButtonItem]
  }

  func screenPrimaryScrollView() -> UIScrollView? { scrollView }

  func screenThemeDidChange() {
    guard isViewLoaded else { return }
    reload()
  }

  /// 固定底栏占用高度：Toast 贴在其上方，避免盖住主按钮。
  var signToastBottomOffset: CGFloat {
    guard isViewLoaded else { return 96 }
    let height = bottomBar.bounds.height
    guard height > 0 else { return 96 }
    return max(24, height - view.safeAreaInsets.bottom + 12)
  }

  // MARK: - 生命周期

  override func viewDidLoad() {
    super.viewDidLoad()
    setupViews()
    wireActions()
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
        // 登录 / 登出 / 切号后不保留上一账号的签到结果与逐吧列表。
        self.resultDismissed = true
        self.isProgressExpanded = false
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
    // 首次进入给一次一次性说明弹窗（与站内其它引导同款记偏好）。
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

  // MARK: - 视图装配

  private func setupViews() {
    view.backgroundColor = TiebaOKSignTheme.pageBackground
    additionalSafeAreaInsets.bottom = 0
    view.addSubview(scrollView)
    view.addSubview(bottomBar)
    scrollView.translatesAutoresizingMaskIntoConstraints = false
    scrollView.alwaysBounceVertical = true
    scrollView.showsVerticalScrollIndicator = true
    scrollView.contentInsetAdjustmentBehavior = .automatic
    scrollView.keyboardDismissMode = .onDrag
    NSLayoutConstraint.activate([
      scrollView.topAnchor.constraint(equalTo: view.topAnchor),
      scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      scrollView.bottomAnchor.constraint(equalTo: bottomBar.topAnchor),
      bottomBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      bottomBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      bottomBar.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])

    contentContainer.translatesAutoresizingMaskIntoConstraints = false
    scrollView.addSubview(contentContainer)
    contentStack.translatesAutoresizingMaskIntoConstraints = false
    contentStack.axis = .vertical
    contentStack.alignment = .fill
    contentStack.spacing = 24
    contentContainer.addSubview(contentStack)

    let fillWidth = contentStack.widthAnchor.constraint(
      equalTo: contentContainer.widthAnchor, constant: -32
    )
    fillWidth.priority = UILayoutPriority(999)
    NSLayoutConstraint.activate([
      contentContainer.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
      contentContainer.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
      contentContainer.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
      contentContainer.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
      contentContainer.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
      contentStack.topAnchor.constraint(equalTo: contentContainer.topAnchor, constant: 12),
      contentStack.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor, constant: -28),
      contentStack.centerXAnchor.constraint(equalTo: contentContainer.centerXAnchor),
      contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: contentContainer.leadingAnchor, constant: 16),
      contentStack.trailingAnchor.constraint(lessThanOrEqualTo: contentContainer.trailingAnchor, constant: -16),
      contentStack.widthAnchor.constraint(lessThanOrEqualToConstant: TiebaLayout.maxContentWidth),
      fillWidth,
    ])

    // 页头
    titleLabel.text = "一键签到"
    headerSubtitleLabel.text = "全部关注贴吧的签到设置与进度"
    let headerStack = UIStackView(arrangedSubviews: [titleLabel, headerSubtitleLabel])
    headerStack.axis = .vertical
    headerStack.alignment = .fill
    headerStack.spacing = 4
    contentStack.addArrangedSubview(headerStack)
    contentStack.setCustomSpacing(18, after: headerStack)

    // 签到范围
    scopeCard.stack.addArrangedSubview(scopeRow)
    contentStack.addArrangedSubview(makeSection(title: "签到范围", card: scopeCard))

    // 签到时间
    timeCard.stack.addArrangedSubview(autoSignRow)
    timeCard.stack.addArrangedSubview(makeSeparator())
    timeCard.stack.addArrangedSubview(timeRow)
    contentStack.addArrangedSubview(makeSection(title: "签到时间", card: timeCard))

    // 签到策略
    for (index, spec) in strategySpecs.enumerated() {
      let row = TiebaOKSignToggleRow()
      strategyRows[spec.id] = row
      strategyCard.stack.addArrangedSubview(row)
      if index < strategySpecs.count - 1 {
        strategyCard.stack.addArrangedSubview(makeSeparator())
      }
    }
    contentStack.addArrangedSubview(makeSection(title: "失败重试与签到策略", card: strategyCard))

    // 最近一次签到状态 / 结果
    contentStack.addArrangedSubview(makeSection(title: "最近一次签到", card: resultCard))
  }

  private func makeSection(title: String, card: UIView) -> UIStackView {
    let header = TiebaOKSignSectionHeaderView()
    header.text = title
    let stack = UIStackView(arrangedSubviews: [header, card])
    stack.axis = .vertical
    stack.alignment = .fill
    stack.spacing = 8
    return stack
  }

  private func makeSeparator() -> UIView {
    let container = UIView()
    container.translatesAutoresizingMaskIntoConstraints = false
    let line = TiebaOKSignHairlineView()
    container.addSubview(line)
    NSLayoutConstraint.activate([
      line.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
      line.trailingAnchor.constraint(equalTo: container.trailingAnchor),
      line.topAnchor.constraint(equalTo: container.topAnchor),
      line.bottomAnchor.constraint(equalTo: container.bottomAnchor),
    ])
    return container
  }

  private func wireActions() {
    autoSignRow.onToggle = { [weak self] value in
      self?.handleToggle("autoSign", value)
    }
    timeRow.onPick = { [weak self] value in
      self?.handlePick("autoSignTime", value)
    }
    for (id, row) in strategyRows {
      row.onToggle = { [weak self] value in
        self?.handleToggle(id, value)
      }
    }
    resultCard.onDismiss = { [weak self] in
      self?.resultDismissed = true
      self?.isProgressExpanded = false
      self?.reload()
    }
    resultCard.onRetry = { [weak self] in
      self?.startSign()
    }
    resultCard.onToggleProgressList = { [weak self] in
      guard let self else { return }
      self.isProgressExpanded.toggle()
      self.reload()
    }
    bottomBar.actionButton.addAction(UIAction { [weak self] _ in
      guard let self else { return }
      TiebaSceneHaptics.fire("press")
      if self.service.isSigning {
        self.service.cancel()
      } else {
        self.startSign()
      }
    }, for: .touchUpInside)
  }

  // MARK: - 数据刷新

  /// 进度观察者高频回调合并：50ms 内的多次通知只落成一次刷新，避免每个吧完成
  /// 都整份重建/重排页面。刷新只做就地文本/数字更新，不重建视图层级。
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
    guard isViewLoaded else { return }

    view.backgroundColor = TiebaOKSignTheme.pageBackground
    scopeCard.applyTheme()
    timeCard.applyTheme()
    strategyCard.applyTheme()
    resultCard.applyTheme()
    bottomBar.applyTheme()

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
    if isSigning, !wasSigning {
      resultDismissed = false
      isProgressExpanded = false
    }
    wasSigning = isSigning
    if isSigning { didCelebrate = false }

    let autoSign = TiebaPreferences.bool("autoSign", default: false)
    let autoSignTime = TiebaPreferences.string("autoSignTime", default: "08:00")
    let snapshot = TiebaFollowedForums.currentSnapshot()

    // 签到范围（真实数量 / 状态）
    let scopeText: String
    if !loggedIn {
      scopeText = "登录后查看关注的贴吧与今日签到状态"
    } else if let snapshot {
      if snapshot.isEmpty {
        scopeText = "当前没有关注的贴吧"
      } else {
        let signed = snapshot.filter(\.isSign).count
        scopeText = "共 \(snapshot.count) 个吧 · 今日已签 \(signed) / \(snapshot.count)"
      }
    } else {
      scopeText = "尚未读取关注贴吧列表，可在首页下拉刷新后查看"
    }
    scopeRow.configure(title: "全部关注贴吧", subtitle: scopeText)

    // 签到时间
    autoSignRow.configure(
      title: "每日自动签到",
      subtitle: "在每天指定时间尝试后台自动签到",
      value: autoSign
    )
    let timeSubtitle: String
    if !autoSign {
      timeSubtitle = "开启每日自动签到后可调整时间"
    } else if isScheduled {
      timeSubtitle = "将在每天 \(autoSignTime) 自动签到"
    } else {
      timeSubtitle = "已开启，系统将按设定时间尝试后台签到"
    }
    timeRow.configure(
      title: "签到时间",
      subtitle: timeSubtitle,
      time: autoSignTime,
      enabled: autoSign
    )

    // 签到策略（全部沿用原有偏好键与默认值）
    let boolValues: [String: Bool] = [
      "failAutoStop": TiebaPreferences.bool("failAutoStop", default: true),
      "slowSignMode": TiebaPreferences.bool("slowSignMode", default: false),
      "useOfficialSign": TiebaPreferences.bool("useOfficialSign", default: true),
      "liveActivitySignEnabled": TiebaPreferences.bool("liveActivitySignEnabled", default: true),
      "signSilent": TiebaPreferences.bool("signSilent", default: false),
    ]
    for spec in strategySpecs {
      strategyRows[spec.id]?.configure(
        title: spec.title,
        subtitle: spec.subtitle,
        value: boolValues[spec.id] ?? false
      )
    }

    // 最近一次状态 / 结果（逐吧进度只属于进行中或未关闭结果，不残留到空/已关闭态）
    let entries = service.progressItems.map {
      let status = (!isSigning && $0.status == "pending") ? "skipped" : $0.status
      return TiebaOKSignProgressEntry(
        forumId: $0.forumId,
        forumName: $0.forumName,
        status: status,
        exp: $0.exp
      )
    }
    let disclosureTitle: String? = entries.isEmpty ? nil : "逐吧进度（\(entries.count) 个吧）"
    resultCard.apply(
      makeResultState(
        loggedIn: loggedIn,
        snapshot: snapshot,
        entries: entries,
        disclosureTitle: disclosureTitle
      )
    )

    // 固定底部操作区
    if isSigning {
      bottomBar.actionButton.configure(title: "取消签到", icon: nil, style: .cancel)
      bottomBar.actionButton.accessibilityHint = "结束当前签到，已完成的贴吧不受影响"
    } else if loggedIn {
      bottomBar.actionButton.configure(title: "一键签到", icon: nil, style: .primary)
      bottomBar.actionButton.accessibilityHint = "为所有尚未签到的关注贴吧签到"
    } else {
      bottomBar.actionButton.configure(title: "请先登录", icon: nil, style: .primary)
      bottomBar.actionButton.accessibilityHint = "登录后可使用一键签到"
    }
  }

  private func makeResultState(
    loggedIn: Bool,
    snapshot: [TiebaForumInfo]?,
    entries: [TiebaOKSignProgressEntry],
    disclosureTitle: String?
  ) -> TiebaOKSignResultState {
    let isSigning = service.isSigning
    if isSigning {
      // 与 Live Activity 同一取值顺序：正在签到的吧优先，等待间隔时回落到最近处理过的吧。
      let currentForum = service.progressItems.first { $0.status == "signing" }?.forumName
        ?? service.progressItems.last { $0.status != "pending" }?.forumName
      let total = service.progressItems.count
      let done = service.progressDone
      let progress = total > 0
        ? min(max(Double(done) / Double(total), 0), 1)
        : 0
      return TiebaOKSignResultState(
        phase: .signing,
        title: "正在签到",
        lines: [],
        currentForum: currentForum,
        done: done,
        total: total,
        success: service.progressSuccess,
        fail: service.progressFail,
        exp: service.progressExp,
        progress: progress,
        canDismiss: false,
        canRetry: false,
        isProgressExpanded: isProgressExpanded,
        disclosureTitle: disclosureTitle,
        progressEntries: entries
      )
    }

    // 结束结果：已登录且未关闭时展示最近一次结果；错误由服务写入 outcome（旧字段兜底）。
    // 登出/切号后不展示上一账号的逐吧结果，避免残留数据串号。
    if loggedIn, !resultDismissed, let outcome = resolvedOutcome() {
      let copy = outcome.copy
      let phase: TiebaOKSignResultState.Phase
      let progress: Double
      switch outcome {
      case .noTargets:
        phase = .noTargets
        progress = 1
      case .completed:
        phase = .completed
        progress = 1
      case .cancelled(_, _, _, let done, let total):
        phase = .cancelled
        progress = total > 0 ? min(max(Double(done) / Double(total), 0), 1) : 0
      case .failed:
        phase = .failed
        let total = max(service.progressItems.count, 1)
        progress = min(max(Double(service.progressDone) / Double(total), 0), 1)
      case .interrupted:
        phase = .interrupted
        progress = 0
      }
      return TiebaOKSignResultState(
        phase: phase,
        title: copy.title,
        lines: copy.lines,
        currentForum: nil,
        done: service.progressDone,
        total: service.progressItems.count,
        success: service.progressSuccess,
        fail: service.progressFail,
        exp: service.progressExp,
        progress: progress,
        canDismiss: true,
        canRetry: phase == .failed,
        isProgressExpanded: isProgressExpanded,
        disclosureTitle: disclosureTitle,
        progressEntries: entries
      )
    }

    // 空 / 未登录 / 无结果：保持页面上下文，给出真实的今日快照状态。
    let idleTitle: String
    if !loggedIn {
      idleTitle = "登录后查看今日签到状态"
    } else if let snapshot {
      if snapshot.isEmpty {
        idleTitle = "暂无关注的贴吧"
      } else {
        let signed = snapshot.filter(\.isSign).count
        idleTitle = "今日已签到 \(signed) / \(snapshot.count) 个吧"
      }
    } else {
      idleTitle = "尚未获取关注贴吧"
    }
    return TiebaOKSignResultState(
      phase: .idle,
      title: idleTitle,
      lines: [],
      currentForum: nil,
      done: 0,
      total: snapshot?.count ?? 0,
      success: 0,
      fail: 0,
      exp: 0,
      progress: 0,
      canDismiss: false,
      canRetry: false,
      isProgressExpanded: false,
      disclosureTitle: nil,
      progressEntries: []
    )
  }

  private func resolvedOutcome() -> TiebaSignOutcome? {
    if let outcome = service.lastOutcome { return outcome }
    if let message = service.lastError {
      return .failed(
        message: message,
        success: service.progressSuccess,
        fail: service.progressFail,
        exp: service.progressExp
      )
    }
    return nil
  }

  // MARK: - 动作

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
    TiebaSceneHaptics.fire("toggle")
    switch id {
    case "autoSign":
      setAutoSign(value)
    case "slowSignMode", "failAutoStop", "useOfficialSign", "signSilent":
      guard TiebaPreferences.set(id, bool: value) else {
        showError("保存设置失败")
        reload()
        return
      }
      reload()
    case "liveActivitySignEnabled":
      guard TiebaPreferences.set(id, bool: value) else {
        showError("保存设置失败")
        reload()
        return
      }
      if !value { recoverStaleSignActivities() }
      reload()
    default:
      break
    }
  }

  private func handlePick(_ id: String, _ value: String) {
    switch id {
    case "autoSignTime":
      let previous = TiebaPreferences.string("autoSignTime", default: "08:00")
      guard TiebaPreferences.set("autoSignTime", string: value) else {
        showError("更新签到时间失败")
        reload()
        return
      }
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

  // MARK: - 说明弹窗与成功触觉

  /// 原生说明弹窗（承载原先表尾的长免责文案）。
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

  /// 签到成功：一次成功触觉（不放彩带 / 对勾浮层；进度观察者驱动刷新）。
  private func playSignSuccess() {
    guard view.window != nil else { return }
    TiebaSceneHaptics.fire("action-success")
  }

  /// 关灵动岛时结束在场的签到 Live Activity（与旧实现同款清理）。
  private func recoverStaleSignActivities() {
    Task { @MainActor in
      await TiebaLiveActivityManager.shared.endAllInterrupted()
    }
  }
}
