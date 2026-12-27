// TiebaNotificationsViewController 的 数据（登录态/计数） 分片。
// 保留：登录态原子交接、切号重建页面与代际、未读计数聚焦刷新/合并/补拉。
import UIKit

extension TiebaNotificationsViewController {

  // MARK: - 登录态与计数

  func applyLoginState() {
    let accountUID = TiebaUserAPI.isLoggedIn ? TiebaMessageCaches.currentUID() : ""
    let loggedIn = !accountUID.isEmpty
    if let loadedAccountUID {
      if loadedAccountUID != accountUID {
        resetMessagePages(for: accountUID)
      }
    } else {
      loadedAccountUID = accountUID
    }
    if loggedIn {
      if current == nil {
        pager.setViewControllers(
          [pages[activeIndex]] as [UIViewController], direction: .forward, animated: false)
        current = pages[activeIndex]
      }
    } else {
      // 与私信页未登录口径统一（图标/主按钮文案由 TiebaState.login 统一装配）。
      stateView.state = .login(text: "请先登录", secondary: "登录后查看消息通知")
      // 登出清掉未读计数与分段栏徽章，避免旧账号数字残留。
      latestCounts = TiebaNotificationCounts()
      if isViewLoaded { tabBar.updateCounts(latestCounts) }
    }
    // 登录态进出同拍原子交接：incoming 先可见并布局一趟，再在同一关闭隐式动画的事务里
    // 隐 outgoing，避免容器/空态硬切造成空白帧。未登录隐藏页内分段栏，登录后回来。
    UIView.performWithoutAnimation {
      if loggedIn {
        tabBar.isHidden = false
        container.isHidden = false
        view.layoutIfNeeded()
        stateView.isHidden = true
      } else {
        stateView.isHidden = false
        view.layoutIfNeeded()
        tabBar.isHidden = true
        container.isHidden = true
      }
    }
    // 登录态会影响右栏（私信入口）→ 让宿主重新落地一次原生屏幕壳。
    (parent as? TiebaRouteHostViewController)?.syncNativeScreenChrome()
  }

  /// 切号/登出：丢弃旧账号的三页实例（数据/游标/滚动位都在实例里），重建后从当前
  /// 账号缓存与网络重新装载；在途未读计数一并作废，避免旧账号响应写入新账号基线。
  func resetMessagePages(for accountUID: String) {
    TiebaMessageCaches.discardAccounts(except: accountUID)
    loadedAccountUID = accountUID
    countsTask?.cancel()
    countsTask = nil
    countsGeneration &+= 1
    countsInFlight = false
    countsPending = false
    latestCounts = TiebaNotificationCounts()
    if isViewLoaded { tabBar.updateCounts(latestCounts) }
    structureTransitionInFlight = false
    pendingShowIndex = nil
    pages.forEach { $0.invalidateAccount() }
    let fresh = TiebaNotificationsViewController.makeMessagePages()
    pages = fresh
    let index = min(max(activeIndex, 0), fresh.count - 1)
    activeIndex = index
    current = nil
    installPager()
    selectSegment(index, animated: false)
  }

  /// 分页器给回来的是 UIViewController；区分「是不是同一页实例」而不引入强 cast。
  func isSamePage(_ lhs: UIViewController?, _ rhs: UIViewController?) -> Bool {
    guard let lhs, let rhs else { return false }
    return lhs === rhs
  }

  func reloadCurrent() {
    current?.refreshFromReselect()
  }

  /// 聚焦刷新未读计数（失败不重置基线——原 loadNotificationCounts 语义）。
  /// 在途期间的新触发合并成一次补拉，避免连续聚焦/切段时旧响应覆盖新基线。
  func refreshCounts() {
    let requestUID = TiebaMessageCaches.currentUID()
    guard TiebaUserAPI.isLoggedIn, !requestUID.isEmpty, loadedAccountUID == requestUID else { return }
    guard !countsInFlight else {
      countsPending = true
      return
    }
    countsInFlight = true
    countsPending = false
    countsGeneration &+= 1
    let generation = countsGeneration
    countsTask = Task { @MainActor [weak self] in
      defer {
        if let self, self.countsGeneration == generation {
          self.countsInFlight = false
          if self.countsPending {
            self.countsPending = false
            self.refreshCounts()
          }
        }
      }
      guard !Task.isCancelled, self?.countsGeneration == generation,
        requestUID == TiebaMessageCaches.currentUID(),
        let counts = try? await TiebaMessageAPI.counts() else { return }
      guard !Task.isCancelled, let self, self.countsGeneration == generation,
        TiebaMessageCaches.currentUID() == requestUID
      else { return }
      self.latestCounts = counts
      if self.isViewLoaded {
        self.tabBar.updateCounts(counts)
      }
      TiebaMessageAPI.markSeen(counts: counts)
    }
  }
}
