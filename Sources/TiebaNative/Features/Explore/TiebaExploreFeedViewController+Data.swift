// 发现流控制器 · 数据面（S3 千行拆分：从 TiebaExploreFeedViewController.swift 逐字搬出，纯搬运）。
// 职责：首屏/翻页拉取（reload / loadMore / fetch / FetchResult / seedItems）、
//       行发布（rowSignature / publishFresh / publishInPlace / makeRows / contentSizeDidChange）。
// 状态仍声明在主文件（extension 不能存属性）；类内 private 因跨文件访问放宽为 internal。

import UIKit

extension TiebaExploreFeedViewController {
  // MARK: - 数据

  func reload() {
    guard !isLoading else {
      cancelPendingTopAnchorRefresh()
      list.endRefreshing()
      return
    }
    if segment == .concern, !isLoggedIn {
      cancelPendingTopAnchorRefresh()
      list.endRefreshing()
      showState(.login(text: "请先登录", secondary: "登录后查看关注动态"), animated: true)
      return
    }
    // 换代：此后回包的翻页都属于旧代，必须整包作废（见 loadMore 的代际守卫）。
    loadGeneration += 1
    isLoading = true
    if items.isEmpty { showState(.loading) }
    Task { @MainActor in
      defer {
        isLoading = false
        isUserRefresh = false
        list.endRefreshing()
      }
      do {
        let result = try await fetch(page: 1)
        pageTag = result.pageTag
        items = result.items
        hasMore = result.hasMore
        page = 2
        lastLoadedAt = Date()
        isLoadingMore = false
        // 首屏成功即写 SWR 快照（下次冷启动首帧就有内容，且是新鲜的——旧实现
        // 只读不写，读到的是几个月前的死数据）。
        TiebaFeedAPI.saveSnapshot(items, segment: segment.rawValue)
        publishFresh()
        if items.isEmpty {
          cancelPendingTopAnchorRefresh()
          showState(emptyState, animated: true)
        } else {
          list.footerState = hasMore ? .more : .none
          showList()
        }
        if isUserRefresh { TiebaSceneHaptics.fire("action-success") }
      } catch {
        cancelPendingTopAnchorRefresh()
        if items.isEmpty {
          showState(.error(message: error.localizedDescription), animated: true)
        } else {
          TiebaStatusPill.shared.show(message: "加载失败", style: .error)
        }
        if isUserRefresh { TiebaSceneHaptics.fire("action-fail") }
      }
    }
  }

  func loadMore() {
    guard hasMore, !isLoading, !isLoadingMore, page > 1 else { return }
    isLoadingMore = true
    list.footerState = .loading
    // 发起时的数据代际：回包落地前若 reload 已换代（下拉刷新/重按顶部重拉首屏），
    // 这一页旧 items / 游标 / hasMore 全部作废，不得拼到新首屏之后。
    let generation = loadGeneration
    Task { @MainActor in
      // [用户口径 2026-10-06] 正常态（.more）不显示「加载更多」药丸（触底即自动加载，
      // 见 TiebaKindFooterState）；只有这次翻页失败才留一颗可点的「重试」。
      var didFail = false
      defer {
        isLoadingMore = false
        if generation == loadGeneration {
          list.footerState = didFail ? .retry : (hasMore ? .more : .none)
        } else {
          // 换代后本页留下的 loading 页脚不能滞留：按新代现状归位（reload 成功会再覆写）。
          list.footerState = hasMore ? .more : .none
        }
      }
      do {
        let result = try await fetch(page: page)
        guard generation == loadGeneration else { return }
        page += 1
        // 游标必须跟着翻页走：userLike 是 pageTag 游标分页，fetch 按 page == 1 ? "" : pageTag
        // 组请求体——只回写首屏那一份游标，第 3 页起会永远重发第 2 页的游标（走查 D9-1）。
        // 推荐段不用游标（按 page 翻页），原样赋值无副作用。
        pageTag = result.pageTag
        hasMore = result.hasMore
        items.append(contentsOf: result.items)
        publishFresh()
      } catch {
        guard generation == loadGeneration else { return }
        didFail = true
        TiebaStatusPill.shared.show(message: "加载失败", style: .error)
      }
    }
  }

  struct FetchResult {
    var items: [[String: Any]] = []
    var hasMore = false
    var pageTag = ""
  }

  func fetch(page: Int) async throws -> FetchResult {
    let filterAds = TiebaPreferenceSnapshot.bool("filterAdThreads", default: true)
    let loadType = page == 1 ? 1 : 2
    var result = FetchResult()
    switch segment {
    case .personalized:
      let page1 = try await TiebaFeedAPI.personalized(loadType: loadType, page: page)
      result.items = TiebaFeedFilter.visible(page1.items, filterAds: filterAds)
      result.hasMore = page1.hasMore
    case .concern:
      guard isLoggedIn else { return result }
      let page1 = try await TiebaFeedAPI.userLike(
        pageTag: page == 1 ? "" : pageTag,
        loadType: loadType
      )
      result.items = TiebaFeedFilter.visible(page1.items, filterAds: filterAds)
      result.hasMore = page1.hasMore
      result.pageTag = page1.pageTag
    }
    // 行下标必须与 items 一一对应：丢掉没有 threadInfo 的项。
    result.items = result.items.filter { $0["threadInfo"] is [String: Any] }
    return result
  }

  /// 首屏 seed：分段自己的 SWR 快照（推荐/关注各一份、按账号键控；写入侧见
  /// reload 的 page=1 成功分支）。空/过期/解析失败即无 seed。
  func seedItems() -> [[String: Any]]? {
    let snapshot = TiebaFeedAPI.cachedSnapshot(segment: segment.rawValue)
    guard !snapshot.isEmpty else { return nil }
    let filtered = TiebaFeedFilter.visible(
      snapshot,
      filterAds: TiebaPreferenceSnapshot.bool("filterAdThreads", default: true)
    ).filter { $0["threadInfo"] is [String: Any] }
    return filtered.isEmpty ? nil : filtered
  }

  // MARK: - 发布

  /// 行指纹只含影响测量的偏好（宽度由 driver 自己看守，不再入指纹）。
  func rowSignature() -> String {
    let options = TiebaFeedRowBuilder.Options.current()
    return "\(options.fontScale)#\(options.hideMedia)#\(options.showIpLocation)"
      + "#\(options.showBothUsername)#\(options.timestampStyle)#\(expandedIds.count)"
  }

  func republishIfPreferencesChanged() {
    guard !items.isEmpty, rowSignature() != lastRowSignature else { return }
    publishFresh()
  }

  /// 换新页键（数据/展开态变了，整页重测），并记下当时的行指纹。
  /// 系统字形/字号实时改变：重建行模型（含 UIFontMetrics 字号）并重推当前页。
  func contentSizeDidChange() {
    guard isViewLoaded else { return }
    TiebaTypography.invalidateForSystemContentSizeCategoryChange()
    publishFresh()
  }

  func publishFresh() {
    lastRowSignature = rowSignature()
    driver.publish(fresh: true, makeRows: { [weak self] in self?.makeRows() ?? [] })
  }

  /// 同页原地重测（点赞态/展开长文，不跳滚动位置）。
  /// 同步指纹：展开态也计入 rowSignature，不同步的话「展开→离开再回来」会被误判成偏好变更
  /// 而走 fresh 发布（换页键 → 整页销毁重建，位图与图片全部重贴）。
  /// 放宽为 internal：同模块的 TiebaTopicViewController 复用这一份"原地重推"实现
  ///（话题页与动态页的行模型同构），跨文件调用 private 编不过。
  func publishInPlace() {
    lastRowSignature = rowSignature()
    driver.publish(fresh: false, makeRows: { [weak self] in self?.makeRows() ?? [] })
  }

  func makeRows() -> [[String: Any]] {
    var options = TiebaFeedRowBuilder.Options.current()
    options.closeMenuOptions = ["dislike", "block", "block-forum", "copy-title"]
    options.imageContextMenu = true
    // 卡片长按菜单（分享帖子/复制帖子内容/不感兴趣/屏蔽作者）：四个动作的接线就在
    // 本页 handleMenuAction —— 行字典开关与页面处理必须同生同灭（见 TiebaFeedRowModel）。
    options.cardContextMenu = true
    return items.map { item in
      guard let thread = item["threadInfo"] as? [String: Any] else { return [:] }
      let id = TiebaSimpleRowParser.string(thread["id"]) ?? ""
      return TiebaFeedRowBuilder.make(
        thread: thread,
        options: options,
        expanded: expandedIds.contains(id)
      )
    }
  }
}
