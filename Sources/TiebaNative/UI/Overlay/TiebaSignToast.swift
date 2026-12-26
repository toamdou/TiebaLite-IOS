//  签到结果的状态提示胶囊（经典中性表面 + 6pt 圆角，不再叠玻璃材质）。
//  从 Core/Networking/TiebaSignService.swift 拆出：提示视图属于 UI 层，
//  Core 只通过 TiebaAppHooks.showSignToast 请求弹一条结果提示。

import Foundation
import UIKit
import UserNotifications

private final class TiebaSignToastView: UIView {
  private static let horizontalPadding: CGFloat = 16
  private static let verticalPadding: CGFloat = 9
  private static let contentGap: CGFloat = 6
  private static let indicatorSize: CGFloat = 18
  /// 提示胶囊统一小控件圆角（Radius.micro = 6）。
  private static let cornerRadius: CGFloat = TiebaDesignSystem.Radius.micro

  /// 成功/失败只染小图标，低饱和且不整块铺色（亮暗/增强对比分别取值）。
  private static let successTint = UIColor { traits in
    if traits.accessibilityContrast == .high {
      return traits.userInterfaceStyle == .dark
        ? UIColor(red: 0.62, green: 0.86, blue: 0.70, alpha: 1)
        : UIColor(red: 0.13, green: 0.42, blue: 0.26, alpha: 1)
    }
    return traits.userInterfaceStyle == .dark
      ? UIColor(red: 0.44, green: 0.71, blue: 0.55, alpha: 1)
      : UIColor(red: 0.24, green: 0.54, blue: 0.37, alpha: 1)
  }
  private static let failureTint = UIColor { traits in
    if traits.accessibilityContrast == .high {
      return traits.userInterfaceStyle == .dark
        ? UIColor(red: 0.92, green: 0.68, blue: 0.60, alpha: 1)
        : UIColor(red: 0.48, green: 0.19, blue: 0.13, alpha: 1)
    }
    return traits.userInterfaceStyle == .dark
      ? UIColor(red: 0.82, green: 0.58, blue: 0.49, alpha: 1)
      : UIColor(red: 0.68, green: 0.35, blue: 0.28, alpha: 1)
  }

  private let iconView = UIImageView()
  private let label = UILabel()
  private var hideWorkItem: DispatchWorkItem?
  /// 每次 show 自增：迟到的隐藏 completion 若已换代（期间来了新提示）不再移除新内容。
  private var generation = 0
  private var styleRegistration: UITraitChangeRegistration?

  init() {
    super.init(frame: .zero)
    layer.cornerRadius = Self.cornerRadius
    layer.cornerCurve = .continuous
    clipsToBounds = true
    isUserInteractionEnabled = false
    isHidden = true
    alpha = 0
    // 整体作为一个可访问元素（文案 = 提示内容），子图标/文本不再重复朗读。
    isAccessibilityElement = true
    accessibilityTraits = .staticText

    backgroundColor = TiebaDesignSystem.Surface.color(.primary)
    layer.borderWidth = TiebaDesignSystem.Surface.hairline
    updateBorderColor()
    styleRegistration = registerForTraitChanges([
      UITraitUserInterfaceStyle.self,
      UITraitAccessibilityContrast.self,
    ]) { (view: TiebaSignToastView, _: UITraitCollection) in
      view.updateBorderColor()
    }

    iconView.tintColor = .label
    iconView.contentMode = .scaleAspectFit
    iconView.isAccessibilityElement = false
    iconView.translatesAutoresizingMaskIntoConstraints = false
    addSubview(iconView)

    label.textColor = .label
    // Dynamic Type：跟随系统字号档（与状态胶囊同口径）。
    label.font = TiebaSimpleText.font(
      size: TiebaDesignSystem.Typography.action, weight: .medium
    )
    label.adjustsFontForContentSizeCategory = true
    label.isAccessibilityElement = false
    label.textAlignment = .center
    // 长结果/失败文案与大字号换行显示，不截断。
    label.numberOfLines = 0
    label.lineBreakMode = .byWordWrapping
    label.preferredMaxLayoutWidth = 280
    label.translatesAutoresizingMaskIntoConstraints = false
    label.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
    label.setContentCompressionResistancePriority(.required, for: .vertical)
    addSubview(label)

    NSLayoutConstraint.activate([
      iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.horizontalPadding),
      iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
      iconView.widthAnchor.constraint(equalToConstant: Self.indicatorSize),
      iconView.heightAnchor.constraint(equalToConstant: Self.indicatorSize),

      label.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: Self.contentGap),
      label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.horizontalPadding),
      label.topAnchor.constraint(equalTo: topAnchor, constant: Self.verticalPadding),
      label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Self.verticalPadding),
      label.widthAnchor.constraint(lessThanOrEqualToConstant: 280),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  isolated deinit {
    hideWorkItem?.cancel()
  }

  private func updateBorderColor() {
    layer.borderColor = TiebaDesignSystem.Surface.borderColor()
      .resolvedColor(with: traitCollection)
      .cgColor
  }

  func show(success: Bool, text: String) {
    generation &+= 1
    let token = generation
    hideWorkItem?.cancel()
    hideWorkItem = nil
    iconView.image = UIImage(
      systemName: success ? "checkmark.circle.fill" : "exclamationmark.circle.fill"
    )
    iconView.tintColor = success ? Self.successTint : Self.failureTint
    label.text = text
    accessibilityLabel = text
    if UIAccessibility.isVoiceOverRunning {
      UIAccessibility.post(notification: .announcement, argument: text)
    }
    isHidden = false
    // 纯透明度过渡：统一走 TiebaMotionSpec（Reduce Motion 下收敛为 0.15s 交叉淡化）。
    TiebaMotionSpec.animate(
      .snappy,
      motion: {},
      fade: { [weak self] in self?.alpha = 1 }
    )
    let item = DispatchWorkItem { [weak self] in
      guard let self, self.generation == token else { return }
      self.hideWorkItem = nil
      self.hideToast()
    }
    hideWorkItem = item
    DispatchQueue.main.asyncAfter(deadline: .now() + 2.2, execute: item)
  }

  private func hideToast() {
    hideWorkItem?.cancel()
    hideWorkItem = nil
    let token = generation
    TiebaMotionSpec.animate(
      .snappy,
      motion: {},
      fade: { [weak self] in self?.alpha = 0 },
      completion: { [weak self] _ in
        guard let self, self.generation == token else { return }
        self.isHidden = true
        // 隐藏后从父视图摘掉：否则每次签到都会在 presenter.view 上留下一个隐藏的玻璃层。
        self.removeFromSuperview()
      }
    )
  }

  /// 立即移除（新提示顶替 / 宿主清理）：取消自动收起与在途动画，避免隐藏视图堆积。
  func dismissImmediately() {
    generation &+= 1
    hideWorkItem?.cancel()
    hideWorkItem = nil
    layer.removeAllAnimations()
    alpha = 0
    isHidden = true
    removeFromSuperview()
  }
}

/// 宿主可声明 Toast 需要避让的底部高度（如固定底部操作栏），避免提示盖住主按钮。
@MainActor
protocol TiebaSignToastHosting: AnyObject {
  /// 相对宿主安全区底部额外上移的距离（pt，正数向上）。
  var signToastBottomOffset: CGFloat { get }
}

/// 提示门面：TiebaNavigator 在 install 时把它接进 TiebaAppHooks.showSignToast，
/// Core 侧（TiebaSignService）只发"弹一条签到结果"，不认识任何视图类型。
@MainActor
enum TiebaSignToast {
  /// 当前在屏/在途的提示：新提示进来时先立即移除旧的，避免叠出多个隐藏浮层。
  private static weak var activeToast: TiebaSignToastView?

  /// 贴宿主视图底部居中、安全区上方 24pt（有固定底栏的宿主按 `TiebaSignToastHosting` 避让）。
  /// success = false 时图标为感叹号（失败/未登录提示不再冒充成功勾号）。
  static func show(_ text: String, success: Bool = true, on presenter: UIViewController) {
    activeToast?.dismissImmediately()
    let pill = TiebaSignToastView()
    presenter.view.addSubview(pill)
    pill.translatesAutoresizingMaskIntoConstraints = false
    let bottomOffset = (presenter as? TiebaSignToastHosting)?.signToastBottomOffset ?? 24
    NSLayoutConstraint.activate([
      pill.centerXAnchor.constraint(equalTo: presenter.view.centerXAnchor),
      pill.bottomAnchor.constraint(
        equalTo: presenter.view.safeAreaLayoutGuide.bottomAnchor,
        constant: -max(bottomOffset, 16)
      ),
      pill.leadingAnchor.constraint(greaterThanOrEqualTo: presenter.view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
      pill.trailingAnchor.constraint(lessThanOrEqualTo: presenter.view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
    ])
    activeToast = pill
    pill.show(success: success, text: text)
  }
}
