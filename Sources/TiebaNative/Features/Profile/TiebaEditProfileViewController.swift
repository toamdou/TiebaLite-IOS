// 编辑资料（旧实现）：头像上传 + 昵称/性别/简介 +
// 保存。资料每 uid 只拉一次（头像上传等重渲染不覆写未保存的编辑）；输入值由
// 原生输入行自持，仅非编辑态才被 sections 回写（TiebaFormListView 的约定）。
//
// 2026-10-05（报告 32 §1.2）：头像上传失败不再只飘 toast —— 失败挂在头像行上就地可操作
//   （预览留图 + 分组 footer 写原因 + 行内「重试上传」+ 追加「换一张图」）。
import UIKit

final class TiebaEditProfileViewController: UIViewController, TiebaNativeScreen {
  private static let sexOptions = [
    ("0", "保密"), ("1", "男"), ("2", "女"),
  ]

  private let form = TiebaSettingsForm.makeForm()
  private let stateView = TiebaStateContentView()
  private var sessionObserver: TiebaPreferenceObservation?
  private var observedLoggedIn = false
  private var observedUid = ""
  private var uid = ""
  private var portrait = ""

  private var nickName = ""
  private var intro = ""
  private var sex = 0

  private var fetchedUid = ""
  private var failedUid = ""
  /// 拉取失败的原因。失败后本页的简介/性别停在初始默认值，静默保存会把默认值写回服务端，
  /// 所以失败必须在页面上可见（走查 D11-1）。
  private var failedProfileReason = ""
  private var loading = false
  private var saving = false
  private var uploading = false
  /// 上传失败的那张图 + 失败原因：非空 = 错误挂在头像行上就地重试
  ///（报告 31 §一-6：错误是"对象"的一部分，不是屏幕中央一闪而过的 toast）。
  private var failedPortrait: (uri: String, reason: String)?

  private var fetched = false
  private var loadTask: Task<Void, Never>?
  private var saveTask: Task<Void, Never>?
  private var uploadTask: Task<Void, Never>?
  /// 任务代际：取消旧任务后立刻发起新任务（切号）时，旧任务的 defer 不得清掉新任务状态。
  private var profileLoadSeq = 0
  private var saveSeq = 0
  private var uploadSeq = 0

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = TiebaChromeTheme.current.groupedBackground
    form.onRowPress = { [weak self] id in self?.handleRowPress(id) }
    form.onPick = { [weak self] group, value in self?.handlePick(group, value) }
    form.onTextChange = { [weak self] id, value in self?.handleTextChange(id, value) }
    stateView.isHidden = true
    stateView.isDark = TiebaChromeTheme.current.dark
    stateView.tintColor = TiebaChromeTheme.current.tint
    stateView.onButtonPress = { id in
      guard id == "login" else { return }
      TiebaNavigator.shared.navigate(.login)
    }
    view.addSubview(form)
    TiebaSettingsForm.pin(form, in: view)
    stateView.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(stateView)
    NSLayoutConstraint.activate([
      stateView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      stateView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      stateView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      stateView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
    ])
    let sessionToken = NotificationCenter.default.addObserver(
      forName: TiebaSession.didChangeNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.handleSessionChange() }
    }
    sessionObserver = TiebaPreferenceObservation(observer: sessionToken)
    let center = NotificationCenter.default
    center.addObserver(
      self,
      selector: #selector(handleKeyboardFrameChange(_:)),
      name: UIResponder.keyboardWillChangeFrameNotification,
      object: nil
    )
    center.addObserver(
      self,
      selector: #selector(handleKeyboardWillHide(_:)),
      name: UIResponder.keyboardWillHideNotification,
      object: nil
    )
    loadAccount()
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    if TiebaSession.isLoggedIn != observedLoggedIn {
      loadAccount()
      return
    }
    if !fetched, !loading { loadProfile() }
  }

  func screenThemeDidChange() {
    guard isViewLoaded else { return }
    view.backgroundColor = TiebaChromeTheme.current.groupedBackground
    stateView.isDark = TiebaChromeTheme.current.dark
    stateView.tintColor = TiebaChromeTheme.current.tint
    form.applyThemeAppearance()
    reload()
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    guard isMovingFromParent || navigationController?.isBeingDismissed == true || isBeingDismissed
    else { return }
    profileLoadSeq += 1
    saveSeq += 1
    uploadSeq += 1
    loadTask?.cancel()
    loadTask = nil
    saveTask?.cancel()
    saveTask = nil
    uploadTask?.cancel()
    uploadTask = nil
  }

  isolated deinit {
    loadTask?.cancel()
    saveTask?.cancel()
    uploadTask?.cancel()
  }

  // MARK: - 数据

  private func loadAccount() {
    let loggedIn = TiebaSession.isLoggedIn
    let account = loggedIn ? TiebaSession.currentAccount() : nil
    observedLoggedIn = loggedIn
    observedUid = account?.uid ?? ""
    guard let account else {
      showLoggedOutState()
      return
    }
    stateView.isHidden = true
    form.isHidden = false
    if account.uid != uid {
      profileLoadSeq += 1
      saveSeq += 1
      uploadSeq += 1
      loadTask?.cancel()
      loadTask = nil
      saveTask?.cancel()
      saveTask = nil
      uploadTask?.cancel()
      uploadTask = nil
      loading = false
      saving = false
      uploading = false
      intro = ""
      sex = 0
      fetched = false
      fetchedUid = ""
      failedUid = ""
      failedProfileReason = ""
      failedPortrait = nil
      uid = account.uid
      portrait = account.portrait
      nickName = account.nameShow.isEmpty ? account.name : account.nameShow
      // loadProfile() 下方会置 loading 并重建一次表单；只有 uid 为空导致它提前
      // 返回时才需要这里补一次刷新，避免进入页面连续重建两遍整张表单。
      if uid.isEmpty { reload() }
    }
    loadProfile()
  }

  /// 未登录不显示可编辑的空表单：给与其他页一致的登录引导。
  private func showLoggedOutState() {
    profileLoadSeq += 1
    saveSeq += 1
    uploadSeq += 1
    loadTask?.cancel()
    loadTask = nil
    saveTask?.cancel()
    saveTask = nil
    uploadTask?.cancel()
    uploadTask = nil
    loading = false
    saving = false
    uploading = false
    uid = ""
    portrait = ""
    nickName = ""
    intro = ""
    sex = 0
    fetched = false
    fetchedUid = ""
    failedUid = ""
    failedProfileReason = ""
    failedPortrait = nil
    form.isHidden = true
    stateView.state = .login(text: "请先登录", secondary: "登录后可编辑个人资料")
    stateView.isHidden = false
  }

  private func handleSessionChange() {
    let loggedIn = TiebaSession.isLoggedIn
    let nextUid = loggedIn ? (TiebaSession.currentAccount()?.uid ?? "") : ""
    guard loggedIn != observedLoggedIn || nextUid != observedUid else { return }
    loadAccount()
  }

  /// 资料拉取只做一次（每 uid）：失败记 failedUid 不再重试，成功记 fetchedUid。
  private func loadProfile() {
    guard !uid.isEmpty, fetchedUid != uid, failedUid != uid else { return }
    loading = true
    reload()
    let target = uid
    profileLoadSeq += 1
    let seq = profileLoadSeq
    loadTask?.cancel()
    loadTask = Task { @MainActor [weak self] in
      guard let self else { return }
      defer {
        if self.profileLoadSeq == seq {
          self.loading = false
          self.fetched = true
          self.loadTask = nil
          if self.viewIfLoaded?.window != nil { self.reload() }
        }
      }
      do {
        let detail = try await TiebaProfileAPI.profile(uid: target)
        guard !Task.isCancelled, target == self.uid, self.profileLoadSeq == seq else { return }
        self.nickName = detail.nameShow.isEmpty ? detail.name : detail.nameShow
        self.intro = detail.intro
        self.sex = detail.sex
        self.fetchedUid = target
        self.failedUid = ""
        self.failedProfileReason = ""
      } catch {
        guard !Task.isCancelled, self.profileLoadSeq == seq else { return }
        self.failedUid = target
        self.failedProfileReason = TiebaErrorCopy.message(for: error)
      }
    }
  }

  private func reload() {
    let dark = TiebaSettingsForm.isDark(in: self)
    TiebaSettingsForm.reload(form, isDark: dark)
    form.sections = buildSections(dark: dark)
  }

  private func buildSections(dark: Bool) -> [TiebaFormSection] {
    if loading {
      return [TiebaFormSection(rows: [TiebaFormRow(id: "loading", kind: .spinner, title: "")])]
    }
    let tint = TiebaChromeTheme.current.tint
    let avatarURL = TiebaSimpleRowParser.avatarURL(portrait)?.absoluteString ?? ""
    // 失败态（上传中不显示）：行内按钮变「重试上传」+ 系统红，失败原因写在本组 footer，
    // 再追加一行「换一张图」—— 一个错误给出两个就地出路，用户不必重进编辑页。
    let failure = uploading ? nil : failedPortrait
    let avatarRow = TiebaFormRow(
      id: "avatar",
      kind: .avatar,
      title: "",
      avatarURL: avatarURL,
      initials: String(nickName.prefix(1)),
      avatarSize: 64.0,
      trailingStyle: "filledButton",
      trailingTitle: uploading ? "上传中…" : (failure == nil ? "更换头像" : "重试上传"),
      trailingIcon: failure == nil ? "camera.fill" : "arrow.clockwise",
      trailingColor: TiebaFormColor.resolve(failure == nil ? TiebaFormListView.hexString(from: tint) : "systemRed"),
      trailingBusy: uploading,
      trailingDisabled: uploading
    )
    var avatarSection = TiebaFormSection(title: "头像", rows: [avatarRow])
    if let failure {
      avatarSection.footer = "头像上传失败：\(failure.reason)"
      avatarSection.rows = [
        avatarRow,
        TiebaFormRow(id: "avatarRepick", kind: .button, title: "换一张图"),
      ]
    }
    let nickRow = TiebaFormRow(
      id: "nickName",
      kind: .textField,
      title: "",
      value: nickName,
      placeholder: "昵称",
      maxLength: 30
    )
    let introRow = TiebaFormRow(
      id: "intro",
      kind: .textField,
      title: "",
      value: intro,
      placeholder: "介绍一下自己",
      maxLength: 200,
      multiline: true
    )
    let sexRows = Self.sexOptions.map { value, label in
      TiebaFormRow(id: "sex", kind: .option, title: label, value: value, selected: sex == Int(value))
    }
    let saveRow = saving
      ? TiebaFormRow(id: "saving", kind: .spinner, title: "")
      : TiebaFormRow(id: "save", kind: .button, title: "保存")
    // 资料没拉到时把"这一页的值不可信"写在页面上，并给一次重试：否则页面看起来完全正常，
    // 用户只改昵称就保存，简介/性别按默认值覆盖服务端（走查 D11-1）。
    let profileLoadFailed = !uid.isEmpty && failedUid == uid && !loading
    var nickSection = TiebaFormSection(title: "昵称", rows: [nickRow])
    if profileLoadFailed {
      nickSection.rows.append(TiebaFormRow(id: "reloadProfile", kind: .button, title: "重试加载资料"))
      nickSection.footer = "资料未能加载：\(failedProfileReason)。简介与性别仍是默认值，保存会按默认值覆盖服务端。"
    }
    return [
      avatarSection,
      nickSection,
      TiebaFormSection(title: "性别", rows: sexRows),
      TiebaFormSection(title: "个人简介", rows: [introRow]),
      TiebaFormSection(rows: [saveRow]),
    ]
  }

  // MARK: - 动作

  private func handleRowPress(_ id: String) {
    if id == "save" {
      save()
    } else if id == "avatar" {
      // 有未处理的上传失败时，这一下就是「就地重试」；否则才是选新图。
      if let failure = failedPortrait { uploadPortrait(failure.uri) } else { openPicker() }
    } else if id == "reloadProfile" {
      // 两个门都要清：failedUid 挡住 loadProfile 自身，fetched 挡住 viewWillAppear 的入口。
      failedUid = ""
      failedProfileReason = ""
      fetched = false
      loadProfile()
    } else if id == "avatarRepick" {
      openPicker()
    }
  }

  private func handlePick(_ group: String, _ value: String) {
    guard group == "sex", let next = Int(value) else { return }
    sex = next
    reload()
  }

  private func handleTextChange(_ id: String, _ value: String) {
    if id == "nickName" { nickName = value } else if id == "intro" { intro = value }
  }

  private func save() {
    guard !uid.isEmpty else {
      presentAlert("提示", "请先登录")
      return
    }
    guard !saving else { return }
    // 资料没拉到就提交 = 用本页初始默认值（简介空、性别保密）覆写服务端昵称之外的字段
    //（走查 D11-1）。先把后果讲清楚，用户选「仍然保存」才真的写。
    guard fetchedUid == uid else {
      presentUnloadedProfileConfirm()
      return
    }
    performSave()
  }

  /// 资料未加载时的保存确认：说清"简介/性别会按默认值写回"，并给"重试加载"这条正路。
  private func presentUnloadedProfileConfirm() {
    let alert = UIAlertController(
      title: "资料未加载",
      message: failedProfileReason.isEmpty
        ? "简介与性别仍是默认值，继续保存会用默认值覆盖服务端。"
        : "资料未能加载（\(failedProfileReason)），继续保存会用默认值覆盖服务端。",
      preferredStyle: .alert
    )
    alert.addAction(UIAlertAction(title: "重试加载", style: .default) { [weak self] _ in
      self?.handleRowPress("reloadProfile")
    })
    alert.addAction(UIAlertAction(title: "仍然保存", style: .destructive) { [weak self] _ in
      self?.performSave()
    })
    alert.addAction(UIAlertAction(title: "取消", style: .cancel))
    (TiebaTopViewController.find() ?? self).present(alert, animated: true)
  }

  private func performSave() {
    guard !saving else { return }
    saving = true
    reload()
    let nick = nickName.trimmingCharacters(in: .whitespacesAndNewlines)
    let bio = intro.trimmingCharacters(in: .whitespacesAndNewlines)
    let sexValue = sex
    let targetUid = uid
    saveSeq += 1
    let seq = saveSeq
    saveTask?.cancel()
    saveTask = Task { @MainActor [weak self] in
      guard let self else { return }
      defer {
        if self.saveSeq == seq {
          self.saving = false
          self.saveTask = nil
          if self.viewIfLoaded?.window != nil { self.reload() }
        }
      }
      do {
        try await TiebaSocialAPI.modifyProfile(intro: bio, sex: sexValue, nickName: nick)
        // 档案缓存立即回填：否则改造过的昵称/简介要到过期或重登才生效
        //（首页、图片水印都读这份缓存）。
        await TiebaSession.refreshProfile(uid: targetUid)
        guard !Task.isCancelled, self.saveSeq == seq else { return }
        TiebaSceneHaptics.fire("action-success")
        guard self.viewIfLoaded?.window != nil else { return }
        let alert = UIAlertController(title: "已保存", message: "个人资料已更新", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default) { _ in
          _ = TiebaNavigator.shared.goBack()
        })
        (TiebaTopViewController.find() ?? self).present(alert, animated: true)
      } catch {
        guard !Task.isCancelled, self.saveSeq == seq, self.viewIfLoaded?.window != nil else { return }
        self.presentAlert("保存失败", TiebaErrorCopy.message(for: error))
      }
    }
  }

  private func openPicker() {
    TiebaSceneHaptics.fire("sheet-present")
    TiebaPhotoPicker.presentSingleImage { [weak self] result in
      guard let self else { return }
      switch result {
      case .success(let uri):
        guard !uri.isEmpty else { return }  // 用户取消
        self.uploadPortrait(uri)
      case .failure(let error):
        TiebaSceneHaptics.fire("action-fail")
        self.presentAlert("打开相册失败", error.localizedDescription)
      }
    }
  }

  private func uploadPortrait(_ uri: String) {
    guard !uploading else { return }
    uploading = true
    reload()
    let targetUid = uid
    uploadSeq += 1
    let seq = uploadSeq
    uploadTask?.cancel()
    uploadTask = Task { @MainActor [weak self] in
      guard let self else { return }
      defer {
        if self.uploadSeq == seq {
          self.uploading = false
          self.uploadTask = nil
          if self.viewIfLoaded?.window != nil { self.reload() }
        }
      }
      do {
        let tbs = try await TiebaSession.requireTbs()
        try await TiebaSocialAPI.uploadPortrait(fileUri: uri, tbs: tbs)
        guard !Task.isCancelled, self.uploadSeq == seq, self.uid == targetUid else { return }
        self.portrait = uri
        self.failedPortrait = nil
        // 不把 Caches 临时路径写进会话档案：refreshProfile 是 fire-and-forget 且吞错，
        // 一旦落盘，系统清 Caches 后所有读账号头像的入口都加载死路径。即时预览只需本页
        // 的 portrait（下面那行 refreshProfile 成功后会写服务端值）。
        if self.viewIfLoaded?.window != nil {
          TiebaSceneHaptics.fire("action-success")
          TiebaStatusPill.shared.show(message: "头像已更新", style: .success)
        }
        // 服务端最终头像 ID 异步收敛（本地 uri 只作即时预览）。
        Task { await TiebaSession.refreshProfile(uid: targetUid) }
      } catch {
        guard !Task.isCancelled, self.uploadSeq == seq, self.uid == targetUid else { return }
        TiebaSceneHaptics.fire("action-fail")
        // 就地可操作：选中的图留在预览位（只写本页 portrait，不写会话/档案），失败原因挂到
        // 「头像」分组的 footer，行内按钮变「重试上传」并追加一行「换一张图」。
        // 不再飘 toast —— 用户在原地看着那一条失败的头像就能补救。
        self.portrait = uri
        self.failedPortrait = (uri, TiebaErrorCopy.message(for: error))
      }
    }
  }

  private func presentAlert(_ title: String, _ message: String) {
    let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: "好", style: .cancel))
    present(alert, animated: true)
  }

  // MARK: - 键盘避让

  @objc private func handleKeyboardFrameChange(_ note: Notification) {
    guard let view = viewIfLoaded, view.window != nil,
      let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
    else { return }
    let converted = view.convert(frame, from: nil)
    // 只认贴底停靠键盘；iPad 浮动/分屏键盘悬空时不抬内白。
    let docked = converted.maxY >= view.bounds.maxY - 1
      && converted.maxX > view.bounds.minX && converted.minX < view.bounds.maxX
    applyKeyboardOverlap(docked ? max(0, view.bounds.maxY - converted.minY) : 0, note: note)
  }

  @objc private func handleKeyboardWillHide(_ note: Notification) {
    guard viewIfLoaded?.window != nil else { return }
    applyKeyboardOverlap(0, note: note)
  }

  /// 把键盘遮挡折进底部安全区：表单表格自动内白/滚动条随之抬高，输入行可滚到键盘上方。
  private func applyKeyboardOverlap(_ overlap: CGFloat, note: Notification) {
    guard let view = viewIfLoaded else { return }
    let baseBottom = max(view.safeAreaInsets.bottom - additionalSafeAreaInsets.bottom, 0)
    let target = max(baseBottom, overlap)
    let extra = max(0, target - baseBottom)
    guard abs(additionalSafeAreaInsets.bottom - extra) > 0.5 else { return }
    let duration =
      (note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? 0.25
    let curve =
      (note.userInfo?[UIResponder.keyboardAnimationCurveUserInfoKey] as? UInt) ?? 7
    UIView.animate(
      withDuration: duration,
      delay: 0,
      options: [UIView.AnimationOptions(rawValue: curve << 16), .beginFromCurrentState]
    ) {
      var insets = self.additionalSafeAreaInsets
      insets.bottom = extra
      self.additionalSafeAreaInsets = insets
      view.layoutIfNeeded()
    }
  }
}
