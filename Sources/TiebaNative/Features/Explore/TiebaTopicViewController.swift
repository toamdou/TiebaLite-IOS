// 话题详情（旧实现）：数据 TiebaTopicAPI，列表 = TiebaKindListContentView
// 的 feed 行（与信息流卡片同一份 TiebaRowMetrics/TiebaFeedRowView），页头走 headerSpec
// （相关吧胶囊），点赞/分享/屏蔽作者/长文展开全在原生。
import UIKit

final class TiebaTopicViewController: UIViewController, TiebaNativeScreen {
  var screenTitle: String? { topicName }

  private let topicId: String
  private let topicName: String

  private let list = TiebaKindListContentView()
  /// 整页发布驱动（页键 = topic-<id>-<seq>）：测量在后台，旧实现后到不覆盖新页。
  private lazy var driver = TiebaRowPageDriver(list: list, keyPrefix: "topic-\(topicId)")
  private let stateView = TiebaStateContentView()
  /// 空结果时列表 section 无行、不挂 boundary item，页头改由这份独立宿主承载。
  private let stateHeaderHost = UIView()
  private var stateHeader: (any TiebaKindListHeaderView)?
  private var stateHeaderHeight: NSLayoutConstraint?
  /// 空态页头宽 = 内容列宽（与列表页头同列同宽，量多少画多少）。
  private var stateHeaderWidth: NSLayoutConstraint?
  /// Dynamic Type 变化 → 重测页头/列表行（行高按字号测量，必须整页重推）。
  private var contentSizeRegistration: UITraitChangeRegistration?
  /// 偏好观察（RAII：持有即订阅、释放即注销）：字号/隐藏图片/显示 IP 嵌在每行字典里，
  /// 设置页改完立即重测，不再等下一次 viewWillAppear。
  private var preferenceObservation: TiebaPreferenceObservation?
  /// 上次已排预热的可见区间（滚动回调会高频重复同一段，用它收紧触发条件）。
  private var lastWarmupRange: (start: Int, end: Int)?

  /// mapProtoThread 输出（行字典来源；点赞/屏蔽直接改这份）。
  private var threads: [[String: Any]] = []
  /// 上次发布时的行指纹（偏好变化才重推；与发现页同款）。
  private var lastRowSignature = ""
  private var detail: TiebaTopicDetail?
  private var expandedIds: Set<String> = []
  private var likeMirror: [String: Bool] = [:]
  private var page = 1
  private var hasMore = false
  private var isLoading = false
  private var isLoadingMore = false
  private var isUserRefresh = false

  init(topicId: String, name: String) {
    self.topicId = topicId
    self.topicName = name.isEmpty ? "话题" : name
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .systemBackground
    applyPalette()
    list.onListEvent = { [weak self] event in self?.handleEvent(event) }
    list.isHidden = true
    stateView.isDark = TiebaChromeTheme.current.dark
    stateView.onButtonPress = { [weak self] _ in self?.reload() }
    // 与吧页/ExploreFeed 同口径：骨架顶部留 8pt，不再贴着导航栏画。
    stateView.skeletonInsets = UIEdgeInsets(top: 8, left: 0, bottom: 24, right: 0)
    stateView.isHidden = true
    // D2-5：空/错态改为可穿透的覆盖层，列表不再整体隐藏（下拉刷新保留）。
    stateView.isUserInteractionEnabled = false
    stateHeaderHost.isHidden = true
    for subview in [list, stateHeaderHost, stateView] as [UIView] {
      subview.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(subview)
    }
    let headerHeight = stateHeaderHost.heightAnchor.constraint(equalToConstant: 0)
    stateHeaderHeight = headerHeight
    // 空态页头与列表里的页头同列：宿主居中且等于内容列宽（宽随布局趟改写）。
    let headerWidth = stateHeaderHost.widthAnchor.constraint(equalToConstant: 0)
    stateHeaderWidth = headerWidth
    NSLayoutConstraint.activate([
      list.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      list.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      list.topAnchor.constraint(equalTo: view.topAnchor),
      list.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      stateHeaderHost.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      // 改前症状：空态页头顶边钉 view.topAnchor，而推入页从屏幕最顶开始、导航栏浮在上面 ⇒
      // 话题名片（40pt 图标徽章 + 24pt 名称 + 简介）上半部被状态栏与玻璃导航栏遮住；
      // 加载态宿主高度归 0 后骨架同样从 y=0 起画。
      // 改后行为：与吧页（TiebaForumViewController）、用户主页同一口径，页头从安全区下方起画。
      stateHeaderHost.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      headerWidth,
      headerHeight,
      stateView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      stateView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      stateView.topAnchor.constraint(equalTo: stateHeaderHost.bottomAnchor),
      stateView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])
    // Dynamic Type：页头（名称/简介/相关吧）与行高都按字号测量，trait 变了一律重推。
    contentSizeRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
    ]) { (controller: TiebaTopicViewController, _: UITraitCollection) in
      controller.applyPalette()
      TiebaTypography.invalidateForSystemContentSizeCategoryChange()
      if let detail = controller.detail {
        controller.list.headerSpec = controller.headerSpec(for: detail)
      }
      controller.stateHeader?.invalidateIntrinsicContentSize()
      controller.stateHeader?.setNeedsLayout()
      controller.view.setNeedsLayout()
      guard !controller.threads.isEmpty else { return }
      controller.lastRowSignature = controller.rowSignature()
      controller.driver.publish(
        fresh: true, makeRows: { [weak controller] in controller?.makeRows() ?? [] })
    }
    // 偏好广播订阅：隐藏媒体/显示 IP/图片网格/字号任一变 → 页头重排；行指纹变了
    // 再整页重推（与 viewWillAppear 同一判据），不用等用户离开再回来。
    // 这个闭包本身就在主 actor 隔离域里（非 Sendable 闭包继承外层隔离），广播又是
    // queue: .main 投递，不需要 assumeIsolated 断言。
    preferenceObservation = TiebaPreferenceChange.observe(keys: [
      "hideMedia", "showIpLocation", "imageGridLayout",
      TiebaTypography.bodySizeKey, TiebaTypography.uiSizeKey,
    ]) { [weak self] in
      guard let self else { return }
      if let detail = self.detail {
        self.list.headerSpec = self.headerSpec(for: detail)
      }
      guard !self.threads.isEmpty, self.rowSignature() != self.lastRowSignature else { return }
      self.lastRowSignature = self.rowSignature()
      self.driver.publish(fresh: true, makeRows: { [weak self] in self?.makeRows() ?? [] })
    }
    reload()
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    applyInsets()
    // 行宽契约 = 列表宽 − 2×horizontalInset（内缩含内容列居中留白）。
    let columnWidth = list.bounds.width - list.horizontalInset * 2
    driver.updateWidth(columnWidth)
    if let stateHeader, columnWidth > 0 {
      if let stateHeaderWidth, abs(stateHeaderWidth.constant - columnWidth) > 0.5 {
        stateHeaderWidth.constant = columnWidth
      }
      let height = stateHeader.headerHeight(forWidth: columnWidth)
      if let stateHeaderHeight, abs(stateHeaderHeight.constant - height) > 0.5 {
        stateHeaderHeight.constant = height
        view.layoutIfNeeded()
      }
    }
  }

  override func viewSafeAreaInsetsDidChange() {
    super.viewSafeAreaInsetsDidChange()
    applyInsets()
  }

  /// 列表自带 refreshControl 且 contentInsetAdjustmentBehavior = .never：顶部内白自补。
  private func applyInsets() {
    list.contentInsetTop = view.safeAreaInsets.top
    list.contentInsetBottom = view.safeAreaInsets.bottom + 24
  }

  /// 主色跟导航壳的主题（自定义主题的强调色与底栏一致；其余为默认语义色）。
  /// 主题变化（含跟随系统时的实时切换）→ 重取主题重刷自绘色（页面底色/列表色板/页头）。
  func screenThemeDidChange() {
    applyPalette()
  }

  private func applyPalette() {
    // D2-5：统一走 Discover 色板（中性灰阶 + 唯一强调色，对比 ≥4.5:1）；
    // 原先只改 base.primary 会让话题页与同一壳内的动态页色阶不一致（原 bug：漏调 palette()）。
    var palette = TiebaSimpleRowPalette.default
    palette.base = TiebaExploreSurface.palette()
    list.palette = palette
  }

  // MARK: - 数据

  /// 行指纹只含影响测量的偏好（与发现页同款；宽度由 driver 自己看守，不入指纹）。
  private func rowSignature() -> String {
    let hideMedia = TiebaPreferenceSnapshot.bool("hideMedia", default: false)
    let showIp = TiebaPreferenceSnapshot.bool("showIpLocation", default: true)
    // 字号进指纹（两级体系：读正文级当前倍率，不读旧 fontScale 键）。
    let fontScale = TiebaTypography.snapshot().bodyScale
    return "\(fontScale)#\(hideMedia)#\(showIp)#\(expandedIds.count)"
  }

  /// 同页原地重测（「显示更多」展开长文，不跳滚动位置）。
  /// ⚠️ 发现页（TiebaExploreFeedViewController）有一份同名实现、并被放宽为 internal，
  /// 但两页**没有继承关系**，跨类调不到 —— 所以本页保留自己这一份（各 3 行，逻辑同构）。
  private func publishInPlace() {
    lastRowSignature = rowSignature()
    driver.publish(fresh: false, makeRows: { [weak self] in self?.makeRows() ?? [] })
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    // 偏好（字号/隐藏图片/IP 显示）嵌在每行字典里、测量与渲染都吃这份快照：本页此前
    // 没有任何复现钩子（发现页有 handleFocus），从设置页改完回来会停在旧档。
    // 指纹变了才整页重测（fresh: true）。
    guard !threads.isEmpty, rowSignature() != lastRowSignature else { return }
    lastRowSignature = rowSignature()
    driver.publish(fresh: true, makeRows: { [weak self] in self?.makeRows() ?? [] })
  }

  @objc private func reload() {
    guard !isLoading else {
      list.endRefreshing()
      return
    }
    guard !topicId.isEmpty else {
      list.endRefreshing()
      showError("缺少话题 ID")
      return
    }
    isLoading = true
    if threads.isEmpty { showState(.loading) }
    Task { @MainActor in
      defer {
        isLoading = false
        isUserRefresh = false
        list.endRefreshing()
      }
      do {
        let result = try await TiebaTopicAPI.detail(topicId: topicId, topicName: topicName, page: 1)
        detail = result
        threads = visibleThreads(result.threads)
        hasMore = result.hasMore
        page = 2
        isLoadingMore = false
        list.headerSpec = headerSpec(for: result)
        driver.publish(fresh: true, makeRows: { [weak self] in self?.makeRows() ?? [] })
        lastRowSignature = rowSignature()
        if threads.isEmpty {
          showEmpty()
        } else {
          list.footerState = hasMore ? .more : .none
          showList()
        }
        if isUserRefresh { TiebaSceneHaptics.fire("toggle") }
      } catch {
        if threads.isEmpty {
          showError(error.localizedDescription)
        } else {
          TiebaStatusPill.shared.show(message: "加载失败", style: .error)
        }
      }
    }
  }

  private func loadMore() {
    guard hasMore, !isLoading, !isLoadingMore, page > 1 else { return }
    isLoadingMore = true
    list.footerState = .loading
    Task { @MainActor in
      var didFail = false
      defer {
        isLoadingMore = false
        // 三态统一（与吧页/发现页同口径）：成功还有下一页 = .more，翻到头 = .none，
        // 这次失败 = .retry（页脚那颗药丸只在失败态出现，点它重试）。
        list.footerState = didFail ? .retry : (hasMore ? .more : .none)
      }
      do {
        let result = try await TiebaTopicAPI.detail(topicId: topicId, topicName: topicName, page: page)
        page += 1
        hasMore = result.hasMore
        threads.append(contentsOf: visibleThreads(result.threads))
        driver.publish(fresh: true, makeRows: { [weak self] in self?.makeRows() ?? [] })
      } catch {
        didFail = true
        TiebaStatusPill.shared.show(message: "加载失败", style: .error)
      }
    }
  }

  private func makeRows() -> [[String: Any]] {
    let hideMedia = TiebaPreferenceSnapshot.bool("hideMedia", default: false)
    let showIp = TiebaPreferenceSnapshot.bool("showIpLocation", default: true)
    let fontScale = TiebaTypography.snapshot().bodyScale
    return threads.map { thread in
      var row = thread
      row["kind"] = TiebaKindRowKind.feed.rawValue
      // 话题页按发帖时间排序；长文展开态由本页持有（原生行无行内状态）。
      row["timeType"] = "create"
      row["expanded"] = expandedIds.contains(TiebaSimpleRowParser.string(thread["id"]) ?? "")
      row["hideMedia"] = hideMedia
      row["showIpLocation"] = showIp
      row["fontScale"] = fontScale
      // 旧实现的卡片未传 closeMenuOptions → 默认只有「屏蔽作者」。
      row["closeMenuOptions"] = ["block"]
      // 正文列与头像左对齐（与动态流/搜索同一档；偏好 cardContentFlush 是总开关）
      row["flushContent"] = true
      return row
    }
  }

  private func headerSpec(for detail: TiebaTopicDetail) -> [String: Any] {
    guard detail.hasInfo else {
      return ["kind": "topicCentered", "title": "#\(topicName)#"]
    }
    var spec: [String: Any] = ["kind": "topic", "title": "#\(topicName)#"]
    if let discuss = detail.discussNum { spec["discuss"] = discuss }
    if let desc = detail.desc { spec["desc"] = desc }
    if !detail.forums.isEmpty {
      spec["forums"] = detail.forums.map { ["name": $0.name, "avatar": $0.avatar] }
    }
    return spec
  }

  // MARK: - 状态

  /// 只有"已拿到话题信息但没有帖子"的空态才画页头（与旧实现 ListHeaderComponent +
  /// EmptyState 同形；列表 0 行时不挂 boundary item）。
  private func showState(_ state: TiebaState) {
    stateView.state = state
    stateView.isHidden = false
    stateView.isUserInteractionEnabled = false
    // D2-5：不清空列表的可见性（覆盖层可穿透），保留话题页下拉刷新。
    list.isHidden = false
    if case .empty = state, detail?.hasInfo == true {
      installStateHeader()
      stateHeaderHost.isHidden = false
    } else {
      clearStateHeader()
    }
  }

  private func showEmpty() {
    showState(.empty(image: "text.bubble", text: "暂无讨论", secondary: "这个话题下还没有内容"))
  }

  private func showError(_ message: String) {
    showState(.error(message: message, image: "exclamationmark.triangle"))
  }

  private func showList() {
    // 数据到手 ≠ 行能画：整页测量在后台跑，提前让位就是状态视图先消失、正文空白。
    list.revealWhenReady { [weak self] in
      self?.stateView.isHidden = true
      self?.list.isHidden = false
      self?.clearStateHeader()
    }
  }

  private func installStateHeader() {
    guard let detail else { return }
    if stateHeader == nil, let header = TiebaKindListHeaderFactory.make(spec: headerSpec(for: detail)) {
      header.onAction = { [weak self] action, _ in
        self?.handleHeaderAction(action)
      }
      header.translatesAutoresizingMaskIntoConstraints = false
      stateHeaderHost.addSubview(header)
      NSLayoutConstraint.activate([
        header.leadingAnchor.constraint(equalTo: stateHeaderHost.leadingAnchor),
        header.trailingAnchor.constraint(equalTo: stateHeaderHost.trailingAnchor),
        header.topAnchor.constraint(equalTo: stateHeaderHost.topAnchor),
        header.bottomAnchor.constraint(equalTo: stateHeaderHost.bottomAnchor),
      ])
      stateHeader = header
      view.setNeedsLayout()
    }
    stateHeader?.applyPalette(list.palette)
  }

  private func clearStateHeader() {
    stateHeaderHost.isHidden = true
    guard stateHeader != nil else { return }
    stateHeader?.removeFromSuperview()
    stateHeader = nil
    stateHeaderHeight?.constant = 0
  }

  // MARK: - 事件

  private func handleEvent(_ event: TiebaKindListEvent) {
    switch event {
    case .rowTap(let index, let region, let actionIndex):
      handleRowTap(index: index, region: region, actionIndex: actionIndex)
    case .menuAction(let index, let action):
      handleMenuAction(index: index, action: action)
    case .headerAction(let action, _):
      handleHeaderAction(action)
    case .reachEnd, .footerTap:
      loadMore()
    case .visibleRangeChange(let start, let end, _):
      scheduleWarmup(start: start, end: end)
    case .refreshRequested:
      isUserRefresh = true
      reload()
    default:
      break
    }
  }

  // MARK: - 预热（可见行）

  /// 可视区预热：进帖首屏图片/首楼提前拉（与吧页同口径）。
  /// 滚动回调会高频重复同一段：起点移动 ≥3 行或终点扩大 ≥6 行才重新排一次；
  /// TiebaThreadWarmup 自身还有 320ms 合并 + 每轮 2 个上限，这里只去重调用。
  private func scheduleWarmup(start: Int, end: Int) {
    guard !threads.isEmpty else { return }
    if let last = lastWarmupRange {
      let moved = abs(start - last.start)
      let grew = end - last.end
      if moved < 3, grew < 6 { return }
    }
    let lower = max(0, min(start, threads.count))
    let upper = max(lower, min(end, threads.count))
    guard lower < upper else { return }
    let ids = threads[lower..<upper].compactMap { value($0, "id").isEmpty ? nil : value($0, "id") }
    guard !ids.isEmpty else { return }
    lastWarmupRange = (start, end)
    TiebaThreadWarmup.schedule(ids)
  }

  /// 页头动作（本页页头 = TiebaTopicHeaderAction）。
  private func handleHeaderAction(_ action: TiebaKindListHeaderAction) {
    guard case .topic(.forum(let name)) = action, !name.isEmpty else { return }
    TiebaSceneHaptics.fire("press")
    TiebaNavigator.shared.navigate(.forum(name: name))
  }

  private func handleRowTap(index: Int, region: String, actionIndex: Int?) {
    guard threads.indices.contains(index) else { return }
    switch region {
    case "avatar":
      let uid = value(index, "authorId")
      guard !uid.isEmpty else { return }
      TiebaSceneHaptics.fire("press")
      TiebaNavigator.shared.navigate(.user(uid: uid))
    case "chip":
      let forumName = value(index, "forumName")
      guard !forumName.isEmpty else { return }
      TiebaSceneHaptics.fire("press")
      TiebaNavigator.shared.navigate(.forum(name: forumName))
    case "showMore":
      let id = value(index, "id")
      guard !id.isEmpty, expandedIds.insert(id).inserted else { return }
      TiebaSceneHaptics.fire("toggle")
      publishInPlace()
    case "action":
      switch actionIndex {
      case 0: openThread(index)
      case 1: shareThread(index)
      case 2: toggleLike(index)
      default: break
      }
    case "media":
      // 真图点击已由原生查看器直开；到这里的只有视频 poster（进帖）。
      guard !hasImageMedia(index) else { return }
      openThread(index)
    case "quote":
      // 转发引用卡 → 原帖；老数据缺 tid 退回整卡进帖。
      if let quoteId = TiebaFeedRowInteraction.quotedThreadId(in: threads[index]) {
        TiebaSceneHaptics.fire("press")
        TiebaNavigator.shared.navigate(.thread(id: quoteId))
      } else {
        openThread(index)
      }
    default:
      openThread(index)
    }
  }

  private func handleMenuAction(index: Int, action: String) {
    guard threads.indices.contains(index) else { return }
    switch action {
    case "copy-title":
      let title = value(index, "title")
      guard !title.isEmpty else { return }
      TiebaClipboard.setString(title)
    case "block":
      blockAuthor(index)
    default:
      break
    }
  }

  // MARK: - 动作

  private func openThread(_ index: Int) {
    let id = value(index, "id")
    guard !id.isEmpty else { return }
    TiebaSceneHaptics.fire("press")
    TiebaNavigator.shared.navigate(.thread(id: id))
  }

  private func shareThread(_ index: Int) {
    let id = value(index, "id")
    guard !id.isEmpty else { return }
    TiebaSceneHaptics.fire("press")
    let url = "https://tieba.baidu.com/p/\(id)"
    let title = value(index, "title")
    let text = title.isEmpty ? url : "\(title)\n\(url)"
    TiebaShareSheet.present(text: text, from: self)
  }

  /// 点赞：乐观翻转 + 失败回滚（与旧实现的点赞动作同一竞态策略，镜像表防连点）。
  private func toggleLike(_ index: Int) {
    let id = value(index, "id")
    guard !id.isEmpty else { return }
    guard !TiebaBackgroundSnapshot.shared.bduss.isEmpty else {
      TiebaNavigator.shared.navigate(.login)
      return
    }
    let latest = likeMirror[id] ?? (TiebaSimpleRowParser.bool(threads[index]["hasAgree"]) ?? false)
    let next = !latest
    likeMirror[id] = next
    TiebaSceneHaptics.fire("like")
    applyLike(index, next)

    let threadId = value(index, "threadId")
    let firstPostId = value(index, "firstPostId")
    Task { @MainActor in
      do {
        try await TiebaThreadActionAPI.setAgree(
          threadId: threadId.isEmpty ? id : threadId,
          postId: firstPostId.isEmpty ? id : firstPostId,
          agree: next
        )
        TiebaSceneHaptics.fire("action-success")
        TiebaStatusPill.shared.show(
          message: next ? "点赞成功" : "已取消点赞", style: .success)
      } catch {
        // 「已经点过赞了」= 目标态已达成（幂等翻转）：保持乐观态不回滚。
        if let vmError = error as? TiebaViewModelError, vmError.message.contains("点过赞") {
          TiebaSceneHaptics.fire("action-success")
          TiebaStatusPill.shared.show(
            message: next ? "点赞成功" : "已取消点赞", style: .success)
          return
        }
        TiebaSceneHaptics.fire("action-fail")
        likeMirror[id] = latest
        if let current = threads.firstIndex(where: { TiebaSimpleRowParser.string($0["id"]) == id }) {
          applyLike(current, latest)
        }
        TiebaStatusPill.shared.show(message: "点赞失败，请稍后重试", style: .error)
      }
    }
  }

  private func applyLike(_ index: Int, _ liked: Bool) {
    guard threads.indices.contains(index) else { return }
    threads[index]["hasAgree"] = liked
    let count = TiebaSimpleRowParser.double(threads[index]["zanNum"]) ?? 0
    threads[index]["zanNum"] = max(0, count + (liked ? 1 : -1))
    driver.publish(fresh: false, makeRows: { [weak self] in self?.makeRows() ?? [] })
  }

  /// 屏蔽作者：走屏蔽存储的逐 uid 键（同键同形状，顺带按 uid 去重）。
  private func blockAuthor(_ index: Int) {
    let uid = value(index, "authorId")
    guard !uid.isEmpty else { return }
    let name = value(index, "authorNameShow").isEmpty
      ? value(index, "authorName")
      : value(index, "authorNameShow")
    let user = TiebaBlockedUser(
      id: String(Int(Date().timeIntervalSince1970 * 1000)),
      uid: uid,
      username: name.isEmpty ? nil : name
    )
    do {
      try TiebaBlockStore.add(user: user)
    } catch {
      TiebaSceneHaptics.fire("action-fail")
      return
    }
    TiebaSceneHaptics.fire("action-success")
    threads.removeAll { value($0, "authorId") == uid }
    if threads.isEmpty {
      showEmpty()
    } else {
      driver.publish(fresh: true, makeRows: { [weak self] in self?.makeRows() ?? [] })
    }
  }

  /// 拉黑/屏蔽词过滤（审计 B8）：话题列表落地前过 TiebaPostBlockFilter。
  /// 屏蔽作者只删本地行不够——重新拉取/翻页时同一批内容会复活，必须在落地处过滤。
  private func visibleThreads(_ threads: [[String: Any]]) -> [[String: Any]] {
    let filter = TiebaPostBlockFilter.load()
    guard !filter.isEmpty || !filter.users.isEmpty else { return threads }
    return threads.filter { thread in
      if !filter.isEmpty {
        let title = value(thread, "title")
        let abstract = value(thread, "abstract")
        if filter.isContentBlocked("\(title) \(abstract)") { return false }
      }
      if !filter.users.isEmpty {
        let name = value(thread, "authorNameShow").isEmpty
          ? value(thread, "authorName")
          : value(thread, "authorNameShow")
        if filter.isUserBlocked(uid: value(thread, "authorId"), name: name) { return false }
      }
      return true
    }
  }

  // MARK: - 取值

  private func value(_ index: Int, _ key: String) -> String {
    guard threads.indices.contains(index) else { return "" }
    return value(threads[index], key)
  }

  private func value(_ thread: [String: Any], _ key: String) -> String {
    TiebaSimpleRowParser.string(thread[key]) ?? ""
  }

  private func hasImageMedia(_ index: Int) -> Bool {
    guard threads.indices.contains(index) else { return false }
    let media = threads[index]["mediaList"] as? [[String: Any]] ?? []
    return media.contains { ($0["type"] as? String ?? "image") == "image" }
  }
}
