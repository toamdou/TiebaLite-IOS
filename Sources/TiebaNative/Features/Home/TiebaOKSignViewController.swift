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

  private lazy var helpBarButtonItem: UIBarButtonItem = {
    let item = UIBarButtonItem(image: UIImage(systemName: "questionmark.circle"),
      primaryAction: UIAction { [weak self] _ in
        TiebaSceneHaptics.fire("press")
        self?.presentAboutSheet()
      })
    item.accessibilityLabel = "一键签到说明"
    return item
  }()

  // MARK: - 状态

  private var observerID: UUID?
  private var resultDismissed = false
  private var isProgressExpanded = false
  private var isScheduled = false
  /// 上一拍是否在签到中：只抓「进行中 → 结束」这一拍（进度观察者每个吧都会回调一次，
  /// 不这样判会连给几十次成功触觉）。
  private var wasSigning = false
  /// 进度观察者合并重载：签到每完成一个吧都会回调一次，合并到一个短窗口内只更新一次界面。
  private var pendingProgressReload: DispatchWorkItem?
  /// 会话变化订阅（冷启动快照回填 / 登录 / 切号 / 登出）：登录页是上推表单，
  /// 关闭后宿主页不会收到 viewWillAppear，必须靠广播刷新登录门控与状态行。
  private var sessionObserver: TiebaPreferenceObservation?
  private var observedLoggedIn = false
  private var observedUid = ""

  // MARK: - TiebaNativeScreen / Toast 宿主

  var screenTitle: String? { "一键签到" }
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
        self.bottomBar.actionButton.cancelTracking(with: nil)
        self.service.syncAccount()
        self.wasSigning = false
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

    contentStack.addArrangedSubview(makeSection(title: "签到进度与结果", card: resultCard))

    // 签到范围
    scopeCard.stack.addArrangedSubview(scopeRow)
    contentStack.addArrangedSubview(makeSection(title: "签到范围", card: scopeCard))

    // 签到时间
    timeCard.stack.addArrangedSubview(autoSignRow)
    timeCard.stack.addArrangedSubview(makeSeparator())
    timeCard.stack.addArrangedSubview(timeRow)
    contentStack.addArrangedSubview(makeSection(title: "自动签到", card: timeCard))

    // 签到策略
    for (index, spec) in strategySpecs.enumerated() {
      let row = TiebaOKSignToggleRow()
      strategyRows[spec.id] = row
      strategyCard.stack.addArrangedSubview(row)
      if index < strategySpecs.count - 1 {
        strategyCard.stack.addArrangedSubview(makeSeparator())
      }
    }
    contentStack.addArrangedSubview(makeSection(title: "签到策略与通知", card: strategyCard))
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
      self?.startSign(retry: true)
    }
    resultCard.onToggleProgressList = { [weak self] in
      guard let self else { return }
      self.isProgressExpanded.toggle()
      self.reload()
    }
    bottomBar.actionButton.addAction(UIAction { [weak self] _ in
      guard let self else { return }
      guard self.observedUid == TiebaBackgroundSnapshot.shared.uid,
        self.observedLoggedIn == TiebaUserAPI.isLoggedIn else { return }
      guard self.wasSigning == self.service.isSigning else { self.reload(); return }
      if self.service.isSigning {
        self.service.cancel()
        self.reload()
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
      if self.wasSigning && self.service.isSigning && !self.service.cancelRequested {
        self.updateResult(loggedIn: TiebaUserAPI.isLoggedIn, snapshot: nil)
      } else {
        self.reload()
      }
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

    // 从其它页面发起的新一轮签到要重新展示结果（旧结果可能已被用户关闭）。
    if isSigning, !wasSigning {
      resultDismissed = false
      isProgressExpanded = false
    }
    wasSigning = isSigning


    let autoSign = TiebaPreferences.bool("autoSign", default: false)
    let autoSignTime = TiebaPreferences.string("autoSignTime", default: "08:00")
    let snapshot = TiebaFollowedForums.freshSnapshot()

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
      timeSubtitle = "每天 \(TiebaOKSignTimeRow.displayTime(autoSignTime)) 尝试后台签到"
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

    updateResult(loggedIn: loggedIn, snapshot: snapshot)

    // 固定底部操作区
    bottomBar.actionButton.isEnabled = !isSigning || !service.cancelRequested
    if isSigning {
      bottomBar.actionButton.configure(title: service.cancelRequested ? "正在取消" : "取消签到", icon: nil, style: .cancel)
      bottomBar.actionButton.accessibilityHint = "结束当前签到，已完成的贴吧不受影响"
    } else if loggedIn {
      bottomBar.actionButton.configure(title: "一键签到", icon: "checkmark.seal.fill", style: .primary)
      bottomBar.actionButton.accessibilityHint = "为所有尚未签到的关注贴吧签到"
    } else {
      bottomBar.actionButton.configure(title: "请先登录", icon: nil, style: .primary)
      bottomBar.actionButton.accessibilityHint = "登录后可使用一键签到"
    }
  }

  private func updateResult(loggedIn: Bool, snapshot: [TiebaForumInfo]?) {
    let isSigning = service.isSigning
    // 最近一次状态 / 结果（逐吧进度只属于进行中或未关闭结果，不残留到空/已关闭态）
    let entries = service.progressItems.map {
      var status = $0.status
      if !isSigning {
        if status == "pending" { status = "skipped" }
        if status == "signing" { status = "unconfirmed" }
      }
      return TiebaOKSignProgressEntry(
        forumId: $0.forumId,
        forumName: $0.forumName,
        status: status,
        exp: $0.exp
      )
    }
    let disclosureTitle: String? = entries.isEmpty ? nil : (isSigning ? "逐吧进度" : "签到明细") + "（\(entries.count) 个吧）"
    resultCard.apply(
      makeResultState(
        loggedIn: loggedIn,
        snapshot: snapshot,
        entries: entries,
        disclosureTitle: disclosureTitle
      )
    )
  }

  private func makeResultState(
    loggedIn: Bool,
    snapshot: [TiebaForumInfo]?,
    entries: [TiebaOKSignProgressEntry],
    disclosureTitle: String?
  ) -> TiebaOKSignResultState {
    let isSigning = service.isSigning
    if isSigning {
      // 间隔期不把上一条已处理的吧显示成正在签到。
      let currentForum = service.progressItems.first { $0.status == "signing" }?.forumName
      let total = service.progressItems.count
      let done = service.progressDone
      let progress = total > 0
        ? min(max(Double(done) / Double(total), 0), 1)
        : 0
      return TiebaOKSignResultState(
        phase: .signing,
        title: service.cancelRequested ? "正在取消签到" : "正在签到",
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
    if loggedIn, service.progressDay == TiebaFollowedForums.today(), !resultDismissed, let outcome = resolvedOutcome() {
      let copy = outcome.copy
      var phase: TiebaOKSignResultState.Phase
      let progress: Double
      switch outcome {
      case .noTargets:
        phase = .noTargets
        progress = 1
      case .completed:
        phase = service.progressFail > 0 ? .failed : .completed
        progress = Double(service.progressDone) / Double(max(1, service.progressItems.count))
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
      let skipped = entries.filter { $0.status == "skipped" }.count
      let unconfirmed = entries.filter { $0.status == "unconfirmed" }.count
      var lines = copy.lines
      if phase == .cancelled, service.progressDone == 0, unconfirmed > 0 {
        lines.removeAll()
      }
      if phase == .failed, let reason = service.lastError, !lines.contains(reason) {
        lines.append("失败原因：\(reason)")
      }
      if skipped > 0 { lines.append("\(skipped) 个吧未执行") }
      if skipped > 0, unconfirmed + service.progressFail > 0 {
        lines.append("重试只核对失败和未确认的吧。未执行的吧可稍后用一键签到继续。")
      }
      if unconfirmed > 0 {
        lines.append("\(unconfirmed) 个吧的签到结果未确认")
        if phase == .completed { phase = .failed }
      }
      if phase == .noTargets, snapshot?.isEmpty == true {
        lines[0] = "暂无关注的贴吧"
      }
      let title = phase == .failed && service.progressFail > 0
        ? "\(service.progressFail) 个吧未签成功"
        : (phase == .failed && unconfirmed > 0 ? "部分签到结果未确认" : copy.title)
      return TiebaOKSignResultState(
        phase: phase,
        title: title,
        lines: lines,
        currentForum: nil,
        done: service.progressDone,
        total: service.progressItems.count,
        success: service.progressSuccess,
        fail: service.progressFail,
        exp: service.progressExp,
        progress: progress,
        canDismiss: true,
        canRetry: phase == .failed || phase == .interrupted
          || (phase == .cancelled && (entries.isEmpty || skipped + unconfirmed + service.progressFail > 0)),
        isProgressExpanded: isProgressExpanded,
        disclosureTitle: disclosureTitle,
        progressEntries: entries
      )
    }

    // 空 / 未登录 / 无结果：保持页面上下文，给出真实的今日快照状态。
    let idleTitle: String
    let total = loggedIn ? snapshot?.count ?? 0 : 0
    let signed = loggedIn ? snapshot?.filter(\.isSign).count ?? 0 : 0
    if !loggedIn {
      idleTitle = "登录后查看今日签到状态"
    } else if let snapshot {
      if snapshot.isEmpty {
        idleTitle = "暂无关注的贴吧"
      } else {
        idleTitle = signed == total ? "今日已全签" : "今日已签到 \(signed) / \(total) 个吧"
      }
    } else {
      idleTitle = "尚未获取关注贴吧"
    }
    return TiebaOKSignResultState(
      phase: .idle,
      title: idleTitle,
      lines: [],
      currentForum: nil,
      done: signed,
      total: total,
      success: signed,
      fail: 0,
      exp: 0,
      progress: total > 0 ? Double(signed) / Double(total) : 0,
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

  private func startSign(retry: Bool = false) {
    guard TiebaUserAPI.isLoggedIn else {
      let alert = UIAlertController(title: "提示", message: "请先登录后再使用一键签到", preferredStyle: .alert)
      alert.addAction(UIAlertAction(title: "取消", style: .cancel))
      alert.addAction(UIAlertAction(title: "去登录", style: .default) { _ in
        TiebaNavigator.shared.navigate(.login)
      })
      present(alert, animated: true)
      return
    }
    guard !service.isSigning, observedUid == TiebaBackgroundSnapshot.shared.uid else { return }
    if retry, service.progressDay != TiebaFollowedForums.today() { reload(); return }
    resultDismissed = false
    service.start(presenter: self, retryIDs: retry ? service.retryIDs : nil)
    reload()
    if service.isSigning {
      scrollView.setContentOffset(CGPoint(x: 0, y: -scrollView.adjustedContentInset.top), animated: !TiebaReduceMotion.isEnabled)
    }
  }

  private func handleToggle(_ id: String, _ value: Bool) {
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

  // MARK: - 说明弹窗

  /// 原生说明弹窗（承载原先表尾的长免责文案）。
  private func presentAboutSheet() {
    guard presentedViewController == nil else { return }
    let alert = UIAlertController(
      title: "关于一键签到",
      message: "一键签到会依次为您关注的每一个贴吧签到。开启「每日自动签到」后，系统会根据后台运行条件尝试执行签到，无需手动操作。频繁签到可能被贴吧系统临时限制，建议开启「慢速模式」降低风险；遇到失败可选择「失败自动停止」。",
      preferredStyle: .alert
    )
    alert.addAction(UIAlertAction(title: "知道了", style: .cancel))
    present(alert, animated: true)
  }

  /// 关灵动岛时结束在场的签到 Live Activity（与旧实现同款清理）。
  private func recoverStaleSignActivities() {
    Task { @MainActor in
      await TiebaLiveActivityManager.shared.endAllInterrupted()
    }
  }
}
