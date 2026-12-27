import UIKit

/// 「找不到页面」。
///
/// 第一个走 `TiebaNativeRouteTable` 的原生页面：纯 UIKit、无第三方框架依赖。
/// 页面本体就是这个类——过渡期由 TiebaRouteHostViewController 套一层壳，
/// 终局那层壳删掉时它一行都不用改。
///
/// 排版用系统的 `UIContentUnavailableConfiguration`（iOS 17+）而不是自绘竖排
/// 堆栈：旧页面是 SwiftUI 的 `ContentUnavailableView`，两者是同一套系统排版。
/// 颜色与按钮走统一设计 token：分组页面底 + 品牌实心主操作（圆角 6、14pt semibold、
/// 对比安全前景），不再叠液态玻璃/胶囊，并随主题、深浅、增强对比、Dynamic Type 刷新。
public final class TiebaNotFoundViewController: UIViewController, TiebaNativeScreen {
  private var traitRegistration: UITraitChangeRegistration?

  public override func viewDidLoad() {
    super.viewDidLoad()
    traitRegistration = registerForTraitChanges([
      UITraitPreferredContentSizeCategory.self,
      UITraitUserInterfaceStyle.self,
      UITraitAccessibilityContrast.self,
    ]) { (controller: TiebaNotFoundViewController, _: UITraitCollection) in
      controller.applyAppearance()
    }
    applyAppearance()
  }

  /// 应用主题切换（导航壳 refreshScreenTheme 回调）时重落颜色与按钮前景。
  public func screenThemeDidChange() {
    guard isViewLoaded else { return }
    applyAppearance()
  }

  private func applyAppearance() {
    let theme = TiebaChromeTheme.current
    view.backgroundColor = theme.groupedBackground

    var config = UIContentUnavailableConfiguration.empty()
    let symbol = UIImage(systemName: "link.badge.minus") == nil ? "link" : "link.badge.minus"
    config.image = TiebaSymbols.stateImage(symbol, tint: .systemOrange)
    config.text = "页面不存在"
    config.secondaryText = "你访问的链接可能已失效或不存在"
    config.textProperties.color = .label
    config.secondaryTextProperties.color = theme.metadataLabel

    // 主操作：品牌实心底 + 对比安全前景 + 小按钮圆角（Radius.micro=6），
    // 不再用 `.prominentGlass()` + `.capsule` 的玻璃胶囊堆叠。
    let buttonTitle = "返回首页"
    var button: UIButton.Configuration = .filled()
    button.title = buttonTitle
    if let image = UIImage(systemName: "house") {
      button.image = image
      button.imagePadding = TiebaDesignSystem.Space.xs
    }
    button.cornerStyle = .fixed
    button.background.cornerRadius = TiebaDesignSystem.Radius.micro
    button.background.backgroundColor = theme.tint
    button.baseForegroundColor = theme.onTint
    button.contentInsets = NSDirectionalEdgeInsets(
      top: TiebaDesignSystem.Space.s,
      leading: TiebaDesignSystem.Space.m,
      bottom: TiebaDesignSystem.Space.s,
      trailing: TiebaDesignSystem.Space.m
    )
    let actionFont = TiebaTypography.uiFont(.action, weight: .semibold)
    button.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer {
      incoming in
      var outgoing = incoming
      outgoing.font = actionFont
      return outgoing
    }
    config.button = button
    config.buttonProperties.primaryAction = UIAction { _ in
      TiebaSceneHaptics.fire("press")
      // ⚠️ 不能 replace('/')：原生路由表按路径段解析，'/' 没有对应条目，会再次
      // 落回本页（无限套娃）。先 pop 掉本页（iPad 上 selectTab 不会清当前 tab
      // 的栈，否则切回该 tab 还会看到本页），再回 tab 0 首页。
      let navigator = TiebaNavigator.shared
      if navigator.canGoBack {
        _ = navigator.goBack()
      }
      navigator.selectTab(0)
    }
    contentUnavailableConfiguration = config
  }
}
