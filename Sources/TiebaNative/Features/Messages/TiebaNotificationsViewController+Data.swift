// TiebaNotificationsViewController 的 数据（登录态/计数） 分片（由 TiebaNotificationsViewController.swift 逐字拆出，行为与原实现完全一致）。
// 拆分纪律：只搬方法；跨文件访问的 private 成员已放宽为 internal。
import UIKit

extension TiebaNotificationsViewController {

  // MARK: - 登录态与计数

  func applyLoginState() {
    let loggedIn = TiebaUserAPI.isLoggedIn
    stateView.isHidden = loggedIn
    // 分段已进 titleView：未登录时隐藏它（栏中间留空），登录后自动回来。
    segmented.isHidden = !loggedIn
    container.isHidden = !loggedIn
    guard loggedIn else {
      var buttons: [TiebaStateButton] = []
      stateView.showsSpinner = false
      stateView.imageName = "bell.slash"
      stateView.text = "请先登录"
      stateView.secondaryText = "登录后查看消息通知"
      buttons.append(
        TiebaStateButton(raw: [
          "id": "login",
          "title": "登录百度账号",
          "style": "glassProminent",
          "icon": "person.crop.circle.badge.checkmark",
          "capsule": true,
        ])
      )
      stateView.buttons = buttons
      return
    }
    if current == nil {
      pager.setViewControllers(
        [pages[activeIndex]] as [UIViewController], direction: .forward, animated: false)
      current = pages[activeIndex]
    }
    // 登录态会影响右栏（私信入口）→ 让宿主重新落地一次原生屏幕壳。
    (parent as? TiebaRouteHostViewController)?.syncNativeScreenChrome()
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
    guard TiebaUserAPI.isLoggedIn else { return }
    guard !countsInFlight else {
      countsPending = true
      return
    }
    countsInFlight = true
    countsPending = false
    countsTask = Task { @MainActor [weak self] in
      defer {
        if let self {
          self.countsInFlight = false
          if self.countsPending {
            self.countsPending = false
            self.refreshCounts()
          }
        }
      }
      guard let counts = try? await TiebaMessageAPI.counts() else { return }
      guard !Task.isCancelled else { return }
      TiebaMessageAPI.markSeen(counts: counts)
    }
  }
}
