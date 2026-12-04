// TiebaHomeViewController 的 动作/交互 分片（由 TiebaHomeViewController.swift 逐字拆出，行为与原实现完全一致）。
// 拆分纪律：只搬方法/嵌套类型；跨文件访问的 private 成员已放宽为 internal。
import UIKit

extension TiebaHomeViewController {

  /// 底栏重复点击：重拉关注列表（原 TAB_RESELECT_EVENT 'index' 分支）。
  func tabReselected() {
    loadFollowedForums(force: true)
  }

  // MARK: - 最近访问（列表 section header）

  func toggleHistory() {
    historyExpanded.toggle()
    TiebaSceneHaptics.fire("toggle")
    refreshHistoryHeader()
  }

  func openForum(_ name: String) {
    guard !name.isEmpty else { return }
    TiebaNavigator.shared.navigate(.forum(name: name))
  }

  // MARK: - 动作

  func handleAvatarTap() {
    TiebaSceneHaptics.fire("press")
    TiebaUserAPI.navigateToOwnProfile()
  }

  @objc func handleSortTap() {
    guard isLoggedIn else { return }
    TiebaSceneHaptics.fire("toggle")
    sortMode = sortMode == .level ? .name : .level
    saveSortMode()
    collectionView.setContentOffset(
      CGPoint(x: 0, y: -collectionView.adjustedContentInset.top),
      animated: UIAccessibility.isReduceMotionEnabled == false
    )
    applySignButton()
    if forums.isEmpty == false {
      activeState = nil
    }
    applyList(animated: true)
  }

  /// 签到「进行中 → 结束」这一拍：成功给顶栏签到胶囊一次柔光（失败/取消/无事可做都不给）。
  func handleSignStateChange() {
    let service = TiebaSignService.shared
    let signing = service.isSigning
    // D2-6：不再放头像飞行体；只保留签到状态机自身（结束一拍给顶栏胶囊微光）。
    if !signing, wasSigning {
      flownSignForumIds.removeAll()
    }
    defer {
      wasSigning = signing
      if signing { didCelebrateSign = false }
    }
    guard wasSigning, !signing else { return }
    guard service.lastError == nil, service.progressSuccess > 0, !didCelebrateSign else { return }
    // 本页不在屏上时不撒（签到可能是从设置页发起的）：省掉一次 3 秒的全屏动画。
    guard view.window != nil else { return }
    didCelebrateSign = true
    TiebaSceneHaptics.fire("action-success")
    // D2-6：砍掉 3 秒全屏彩带 / 头像乱飞，签到成功只留顶栏签到胶囊的柔和微光。
    let glow = UIView(frame: signButton.bounds)
    glow.backgroundColor = TiebaChromeTheme.current.tint.withAlphaComponent(0.18)
    glow.layer.cornerRadius = signButton.bounds.height / 2
    glow.isUserInteractionEnabled = false
    signButton.addSubview(glow)
    UIView.animate(
      withDuration: 0.9,
      delay: 0,
      options: [.allowUserInteraction]
    ) {
      glow.alpha = 0
    } completion: { _ in
      glow.removeFromSuperview()
    }
  }

  // MARK: - B5 签到飞行体（报告 37 B3/B4/B5/B6）

  /// 把「刚签成功的吧」从它的列表行吸进顶栏签到圆钮。只在源行可见时才飞（看不见的源没有落点），
  /// 同屏最多 4 个（20 个吧连飞会糊成一片）。
  func flySignedForums(_ service: TiebaSignService) {
    guard view.window != nil else { return }
    for item in service.progressItems where item.status == "success" {
      guard !item.forumId.isEmpty, flownSignForumIds.insert(item.forumId).inserted else { continue }
      guard signFlights.count < 4, let source = visibleAvatarView(forumId: item.forumId) else { continue }
      startSignFlight(from: source)
    }
  }

  /// 某个吧当前可见行里的吧头像（不可见 = nil，不飞）。
  func visibleAvatarView(forumId: String) -> UIView? {
    for cell in collectionView.visibleCells {
      guard let indexPath = collectionView.indexPath(for: cell),
        displayedForums.indices.contains(indexPath.item),
        displayedForums[indexPath.item].forumId == forumId,
        let forumCell = cell as? TiebaHomeForumCell
      else { continue }
      return forumCell.signFlightSourceView
    }
    return nil
  }

  func startSignFlight(from source: UIView) {
    guard let window = view.window,
      let flight = TiebaFlightTransition(source: source, target: signButton, in: window)
    else { return }
    signFlights.append(flight)
    flight.onFinish = { [weak self, weak flight] in
      guard let self, let flight else { return }
      self.signFlights.removeAll { $0 === flight }
    }
    flight.start()
  }

  /// B6①：列表滚动 = 内容位移（源行跟着走，飞行体也要跟）。
  /// B6②：列表容器自身挪动 = 外部位移（"最近访问"展开/收起、字号档变化）。
  func applyListShift(_ offset: CGPoint, isExternal: Bool) {
    guard !signFlights.isEmpty, abs(offset.x) > 0.01 || abs(offset.y) > 0.01 else { return }
    for flight in signFlights {
      if isExternal {
        flight.addExternalOffset(offset)
      } else {
        flight.addContentOffset(offset)
      }
    }
  }

  @objc func handleSignTap() {
    guard isLoggedIn else {
      let alert = UIAlertController(title: "提示", message: "签到需要先登录百度账号", preferredStyle: .alert)
      alert.addAction(UIAlertAction(title: "去登录", style: .default) { _ in
        TiebaNavigator.shared.navigate(.login)
      })
      alert.addAction(UIAlertAction(title: "取消", style: .cancel))
      present(alert, animated: true)
      return
    }
    // 空列表 = 还在加载或加载失败，不能当成「全部已签到」：contains 恒 false 会把这个快捷检查
    // 变成提前 return，真实签到流程根本不启动。列表为空时放行，让服务端自己判断。
    if !forums.isEmpty, !forums.contains(where: { !$0.isSign }) {
      TiebaStatusPill.shared.show(message: "今天所有关注的吧都已签到过了", style: .info)
      return
    }
    TiebaSceneHaptics.fire("action-success")
    TiebaSignService.shared.start(presenter: self)
  }

  @objc func handleRefreshControl() {
    TiebaSceneHaptics.fire("press")
    isUserRefresh = true
    loadFollowedForums(force: true)
    loadRecentForums()
  }

  func confirmUnfollow(_ forum: TiebaForumInfo) {
    let alert = UIAlertController(
      title: "取消关注",
      message: "确定不再关注「\(forum.forumName)吧」吗？",
      preferredStyle: .alert
    )
    alert.addAction(UIAlertAction(title: "取消", style: .cancel))
    alert.addAction(UIAlertAction(title: "取消关注", style: .destructive) { [weak self] _ in
      Task { @MainActor in
        do {
          try await TiebaFollowedForums.unfollow(forumId: forum.forumId, forumName: forum.forumName)
          TiebaSceneHaptics.fire("action-success")
          self?.forums.removeAll { $0.forumId == forum.forumId }
          self?.applyList()
          self?.loadFollowedForums(force: true)
        } catch {
          TiebaSceneHaptics.fire("action-fail")
          TiebaStatusPill.shared.show(message: "取消关注失败", style: .error)
        }
      }
    })
    present(alert, animated: true)
  }
}

// MARK: - 原生搜索提交（C3）

extension TiebaHomeViewController: UISearchBarDelegate {
  func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
    let keyword = (searchBar.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    // 先收起搜索态再压页：否则回到本页时键盘 / 取消按钮还挂在栏上。
    searchController.isActive = false
    TiebaNavigator.shared.navigate(keyword.isEmpty ? .search() : .search(keyword: keyword))
  }

  func searchBarCancelButtonClicked(_ searchBar: UISearchBar) {
    searchController.isActive = false
  }
}