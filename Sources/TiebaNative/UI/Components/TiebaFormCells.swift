// TiebaFormCells —— 表单行 cell 家族
//
// 由 TiebaFormListView.swift 拆出（单文件 >1000 行 → 拆分，逐字搬运，未改一行逻辑）。
// 拆分纪律见 docs/uikit-migration/35-铁律-自检配方.md §4。

import Foundation
import UIKit

final class TiebaFormRowCell: UITableViewCell {
  static let reuseID = "TiebaFormRowCell"

  /// 系统表单行的最小行高（与 SwiftUI List 行一致；系统对分组行也是 44 起）。
  static let minimumHeight: CGFloat = 44

  /// (symbol|色) → 合成图。主 actor 隔离（cell 只在主线程配置），滚动时不重绘。
  /// 行首色块位图缓存。fileprivate：同文件的 TiebaFormListView 在外观档变化时要作废它
  ///（缓存键含解析后的色值，trait 翻转后旧键永不再命中）。
  /// 放宽为 internal：拆分后 TiebaFormListView（另一文件）在外观档变化时要作废它——
  /// 这是本类型唯一被跨文件引用的成员，故只放宽这一处（35 号文档 §4 的纪律）。
  static var iconCache: [String: UIImage] = [:]

  /// 清空行首色块位图缓存（内存告警 / 外观档变化）。任意线程可调：
  /// 主线程同步清，后台线程回主 actor 再清（缓存读写都在主线程）。
  nonisolated static func clearCaches() {
    if Thread.isMainThread {
      MainActor.assumeIsolated {
        TiebaFormRowCell.iconCache.removeAll(keepingCapacity: false)
      }
    } else {
      Task { @MainActor in
        TiebaFormRowCell.iconCache.removeAll(keepingCapacity: false)
      }
    }
  }

  private let toggle = UISwitch()
  /// picker 行的系统菜单按钮：**铺满整行**（点行内任意处都弹菜单，与系统设置一致），
  /// 箭头靠配置右对齐画在尾随边。
  /// ⚠️ 不再当 `accessoryView`：真机上它被画到了行首、半掩在卡片圆角外，命中区
  /// 也跟着跑偏 —— 整页 picker 都点不动（用户实证）。覆盖层的 frame 由我们说了算。
  private let pickerMenuButton = UIButton(type: .system)
  /// 取色行的系统色井（自带色环外观与取色浮层，点击回调 .valueChanged）
  private let colorWell = UIColorWell()

  private var onToggle: ((Bool) -> Void)?
  private var onPick: ((String) -> Void)?
  private var onMenuPick: ((String) -> Void)?
  private var onColorChange: ((String) -> Void)?
  /// 模型值（受控回弹的落点）
  private var modelToggleValue = false
  /// apply 算好的分隔线内缩（nil = 不动，保持系统默认）。系统会在布局时重置
  /// separatorInset，所以留到 layoutSubviews 重申一次——不再翻视图树量 label。
  private var resolvedSeparatorInset: UIEdgeInsets?
  /// picker 行右侧值区占用的内容尾随留白（写入 contentConfiguration 的
  /// directionalLayoutMargins.trailing），让系统标题/副标题在值区左侧换行，
  /// 不依赖手写多行 label 量高；layoutSubviews 再据此把覆盖按钮钉在值区。
  private var pickerReservedTrailing: CGFloat = 0
  private var pickerTitleLineHeight: CGFloat = 0
  private var pickerTitleTopInset: CGFloat = 0
  private var pickerHasSubtitle = false
  private var pickerValueTrailingInset: CGFloat = 16
  private var pickerValueGap: CGFloat = 12

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    selectionStyle = .none
    backgroundColor = .secondarySystemGroupedBackground
    contentView.backgroundColor = .clear

    toggle.addTarget(self, action: #selector(toggleChanged), for: .valueChanged)
    // 菜单展开触觉只在这里注册**一次**：apply() 会在 cell 复用时反复调用，历史上
    // 每次再 addAction 一遍 ⇒ 一个 cell 被复用 N 次后开一次菜单响 N 声（用户实证的
    // "复用时反复叠加触觉" bug）。这条与行内容无关，绑在 cell 生命周期上最稳。
    pickerMenuButton.addAction(
      UIAction { _ in TiebaSceneHaptics.fire("sheet-present") },
      for: .menuActionTriggered
    )
    colorWell.supportsAlpha = false
    colorWell.addTarget(self, action: #selector(colorWellChanged), for: .valueChanged)
    wirePressFeedback(colorWell)

    // 行高的下限由系统给（内容配置自带行度量），这里只兜底 44（与系统表单一致，
    // Dynamic Type 放大时内容更高、自然被撑开）。
    let minHeight = contentView.heightAnchor.constraint(greaterThanOrEqualToConstant: Self.minimumHeight)
    minHeight.priority = .required
    minHeight.isActive = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// picker 行把菜单按钮铺满 contentView（幂等：同一 cell 复用多次只挂一次）。
  private func attachPickerOverlay() {
    guard pickerMenuButton.superview !== contentView else { return }
    pickerMenuButton.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(pickerMenuButton)
    NSLayoutConstraint.activate([
      pickerMenuButton.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
      pickerMenuButton.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
      pickerMenuButton.topAnchor.constraint(equalTo: contentView.topAnchor),
      pickerMenuButton.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
    ])
  }

  /// 配置一行（上下文见 TiebaFormCellContext）。
  func apply(_ row: TiebaFormRow, context: TiebaFormCellContext) {
    self.onToggle = context.onToggle
    self.onPick = context.onPick
    self.onMenuPick = context.onMenuPick
    self.onColorChange = context.onColorChange
    let tint = context.tint
    let explicitTint = context.explicitTint

    // ── 复用重置 ──
    accessoryView = nil
    accessoryType = .none
    selectionStyle = .none
    accessibilityTraits.remove(.selected)
    toggle.isHidden = true
    toggle.isEnabled = true
    if row.kind == .picker {
      var pickerConfig = UIButton.Configuration.plain()
      pickerConfig.image = TiebaSymbols.image("chevron.up.chevron.down", pointSize: 13, weight: .medium)
      pickerConfig.imagePlacement = .trailing
      pickerConfig.imagePadding = 6
      pickerConfig.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 16)
      pickerMenuButton.configuration = pickerConfig
      pickerMenuButton.contentHorizontalAlignment = .trailing
      pickerMenuButton.showsMenuAsPrimaryAction = true
    }
    pickerMenuButton.isHidden = true
    pickerMenuButton.isEnabled = true
    pickerReservedTrailing = 0
    pickerTitleLineHeight = 0
    pickerTitleTopInset = 0
    pickerHasSubtitle = false
    pickerValueTrailingInset = 16
    pickerValueGap = 12
    colorWell.isHidden = true
    resolvedSeparatorInset = nil
    var hasImage = false

    let disabledColor = UIColor.tertiaryLabel
    let emphasized: UIColor = row.destructive ? .systemRed : (row.override ?? tint)

    // ── 内容配置（系统行度量）──
    var config: UIListContentConfiguration
    switch row.kind {
    case .picker:
      // 有副标题时必须走 .subtitleCell()：.valueCell() 没有次行，subtitle 会被静默丢弃
      //（旧实现就是如此，设置页 picker 的说明行凭空消失）。
      config = (row.subtitle?.isEmpty == false) ? .subtitleCell() : .valueCell()
    case .link, .toggle, .menu:
      config = .subtitleCell()  // 标题 + 次行说明
    default:
      config = .cell()
    }

    if let icon = row.icon, row.kind != .hero {
      if let iconTint = row.iconTint {
        // 动态色按当前 trait 解析后再进位图缓存键：未解析时 getRed 失败会落成
        // 同一个 "#000000" 键，深浅色/两个动态 token 之间会互相命中错图。
        let resolvedTint = (row.disabled ? UIColor.systemGray3 : iconTint)
          .resolvedColor(with: traitCollection)
        config.image = Self.squareIconImage(symbol: icon, color: resolvedTint)
        // 图标槽统一 29×29（与系统设置一致；旧 30×30 是"看着差不多"的调参残留）。
        config.imageProperties.maximumSize = CGSize(width: 29, height: 29)
        config.imageProperties.reservedLayoutSize = CGSize(width: 29, height: 29)
      } else {
        // 裸符号（Toggle/Picker/Button 的 systemImage）：随主色染色。
        config.image = UIImage(
          systemName: icon,
          withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .regular)
        )
        config.imageProperties.tintColor = row.disabled ? disabledColor : emphasized
        config.imageProperties.maximumSize = CGSize(width: 29, height: 29)
        // 图槽宽度固定 29：与色块行同宽 ⇒ 同组内文字左边缘对齐（不再锯齿状），
        // 分隔线对齐也可直接算，不靠翻视图树量实际 label。
        config.imageProperties.reservedLayoutSize = CGSize(width: 29, height: 29)
      }
      hasImage = true
    }

    let resolvedTitleFont = row.resolvedTitleWeight == .regular
      ? row.font
      : UIFont.tiebaFormFont(row.font, weight: row.resolvedTitleWeight)
    config.text = row.title
    // 标题字体 = **界面级字号**，全种类统一。
    // ⚠️ 这里不能只在 row.kind == .text 时设：其余种类（toggle / link / menu / picker…）
    // 拿到的是 UIListContentConfiguration 的**系统默认字体**，只跟系统 Dynamic Type、
    // 不跟应用内界面字号 —— 用户实测「界面字号调大后，深色模式 / 跟随系统外观 这些
    // 行的标题不变大」。row.font 缺省就是 uiFont(.body)，应用倍率 1.0 时与系统默认
    // 逐像素相同，所以这是一处纯增量。
    config.textProperties.font = resolvedTitleFont
    config.textProperties.color = row.disabled
      ? disabledColor
      : (row.kind == .button || row.kind == .confirm ? emphasized : .label)
    config.textProperties.numberOfLines = 0

    // 副标题：ListItem 的 supportingText / Toggle 的子 Text / Button 的说明。
    if row.kind == .link || row.kind == .toggle || row.kind == .button || row.kind == .confirm
      || row.kind == .menu || row.kind == .picker {
      // 副标题 = footnote(13) + secondaryLabel，**最多 2 行**（iOS 27 高密度目标规范）：
      // 旧实现是 .body(17) —— 与主标题同号，设置页被撑成一面灰黑文字墙，行高也失控。
      config.secondaryTextProperties.font = TiebaSimpleText.uiFont(style: .footnote)
      config.secondaryTextProperties.color = row.disabled ? disabledColor : .secondaryLabel
      config.secondaryTextProperties.numberOfLines = 2
      config.secondaryText = row.subtitle
    }
    if row.kind == .text {
      // 颜色规则与 SwiftUI 的 foregroundStyle 一致：调用方给了就用调用方的，
      // 否则 .label（要次级灰时下发 secondaryLabel token）。
      config.textProperties.color = row.override ?? .label
    }

    // 分隔线对齐文字（跳过图标）：图槽宽由 imageProperties.reservedLayoutSize 固定，
    // 文字起点 = 内容左内边距 + 图槽宽 + imageToTextPadding，直接算，不翻视图树。
    // 无图标行也必须显式写回：cell 复用时残留上一行（带图标）的 separatorInset
    // 不会自己恢复，分隔线会缩进到图标槽右侧、与无图标行的文字错位。
    let margins = config.directionalLayoutMargins
    let imageSlot = hasImage
      ? config.imageProperties.reservedLayoutSize.width + config.imageToTextPadding
      : 0
    let titleStart = margins.leading + imageSlot
    resolvedSeparatorInset = UIEdgeInsets(
      top: 0,
      left: titleStart,
      bottom: 0,
      right: 0
    )

    // picker：用内容配置的尾随留白给右侧「当前值 + 箭头」让位，系统标题/副标题
    // 自然在值区左侧换行并由系统计算行高；覆盖按钮再把值画进这块留白里。
    if row.kind == .picker, !row.options.isEmpty {
      let selectedLabel = row.options.first { $0.value == row.value }?.label ?? row.value ?? ""
      let valueFont = row.font
      let valueWidth = ceil(
        (selectedLabel as NSString).size(withAttributes: [.font: valueFont]).width)
      let chevronImage = TiebaSymbols.image(
        "chevron.up.chevron.down", pointSize: 13, weight: .medium)
      let chevronBlock = ceil(chevronImage?.size.width ?? 14) + 6
      // 6pt 余量覆盖按钮内部 titlePadding / 符号宽取整，避免刚好差 1pt 把
      // 两字值（"热门"/"关注"）直接截成一个省略号。
      let naturalReserved = 16 + chevronBlock + valueWidth + 12 + 6
      let rowWidth =
        context.rowWidth > 0
        ? context.rowWidth
        : (bounds.width > 0 ? bounds.width : (window?.bounds.width ?? UIScreen.main.bounds.width))
      let titleWidth = ceil(
        (row.title as NSString).size(withAttributes: [.font: resolvedTitleFont]).width)
      let titleFitReserved = rowWidth - titleStart - titleWidth - 8
      let minValueShare = rowWidth * 0.40
      let reserved = min(naturalReserved, max(minValueShare, titleFitReserved))
      config.directionalLayoutMargins.trailing = reserved

      pickerReservedTrailing = reserved
      pickerTitleLineHeight = resolvedTitleFont.lineHeight
      pickerTitleTopInset = margins.top
      pickerHasSubtitle = row.subtitle?.isEmpty == false
      pickerValueTrailingInset = 16
      pickerValueGap = 12
    }

    contentConfiguration = config

    // ── 附件 / 行形态 ──
    switch row.kind {
    case .link:
      // 恢复披露箭头：.link 是"还能点进去"的行，没有箭头用户看不出可点（旧实现
      // accessoryType = .none，设置页的二级入口看起来是死行）。
      accessoryType = row.disabled ? .none : .disclosureIndicator
      selectionStyle = row.disabled ? .none : .default

    case .toggle:
      toggle.isHidden = false
      modelToggleValue = row.value == "1" || row.value?.lowercased() == "true"
      toggle.isOn = modelToggleValue
      toggle.isEnabled = !row.disabled && !row.switchDisabled
      // 「默认」主题（explicitTint = false）不写 onTintColor：UISwitch 出厂就是
      // 系统绿，与设置页现状（默认主题下开关为绿）一致。
      toggle.onTintColor = (explicitTint && !row.disabled) ? (row.override ?? tint) : nil
      toggle.accessibilityLabel = row.title
      accessoryView = toggle
      // 行内任意处可拨开关（switchRowTap）时给系统按压高亮：按下即见反馈，与其余
      // 可点行一致（系统高亮天然"不闪"）；不可拨/禁用行保持无高亮，避免给出
      // 错误的可点暗示（flipToggle 的可拨条件正是 !row.disabled && !row.switchDisabled）。
      // 高亮是系统合成，不叠加我们的缩放动画；开关本体的拨动动画也不重复加。
      selectionStyle = (row.disabled || row.switchDisabled || !row.switchRowTap) ? .none : .default

    case .picker:
      // 整行可点：按钮铺满 contentView（自带弹菜单），并**自己画**「选中项文字 + 箭头」。
      // ⚠️ 值文本不能走 content 的 secondaryText：它是原始 value（"default"/"1"），
      // 菜单里却是 label（"默认"/"标准"），两者对不上（用户实证）；而且 secondaryText
      // 固定贴尾随边，会和覆盖层的箭头叠在一起。
      selectionStyle = .none
      if !row.options.isEmpty {
        attachPickerOverlay()
        pickerMenuButton.isHidden = false
        pickerMenuButton.isEnabled = !row.disabled
        pickerMenuButton.menu = buildMenu(row: row)
        let selectedLabel = row.options.first { $0.value == row.value }?.label ?? row.value
        let valueFont = row.font
        var buttonConfig = pickerMenuButton.configuration ?? .plain()
        buttonConfig.title = selectedLabel
        buttonConfig.titleLineBreakMode = .byTruncatingTail
        buttonConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer {
          incoming in
          var updated = incoming
          updated.font = valueFont
          return updated
        }
        buttonConfig.contentInsets = NSDirectionalEdgeInsets(
          top: 0, leading: 0, bottom: 0, trailing: pickerValueTrailingInset)
        buttonConfig.baseForegroundColor = row.disabled
          ? .tertiaryLabel
          : (explicitTint ? emphasized : .secondaryLabel)
        pickerMenuButton.configuration = buttonConfig
        // 覆盖层按钮盖住了行内容：VoiceOver 必须能听到「标题 + 当前值」。
        pickerMenuButton.accessibilityLabel = row.title
        pickerMenuButton.accessibilityValue = selectedLabel
        pickerMenuButton.accessibilityHint = "选择\(row.title)"
        contentView.bringSubviewToFront(pickerMenuButton)
        updatePickerButtonLayout(forWidth: bounds.width)
      }

    case .button, .confirm:
      selectionStyle = row.disabled ? .none : .default

    case .option:
      // Picker(.inline) 的一档：标题 + 系统打勾（accessoryType，行不是按钮形态）。
      accessoryType = row.selected ? .checkmark : .none
      selectionStyle = row.disabled ? .none : .default
      if row.selected {
        accessibilityTraits.insert(.selected)
      } else {
        accessibilityTraits.remove(.selected)
      }

    case .menu:
      // 行尾 ellipsis UIMenu（account 每行「移除账号」）；行本体可点（切换账号）。
      // 选中态（当前账号）用系统打勾放在 ellipsis 之前（accessoryView 里横排）。
      accessoryView = menuAccessory(row: row)
      selectionStyle = row.disabled ? .none : .default
      if row.selected {
        accessibilityTraits.insert(.selected)
      } else {
        accessibilityTraits.remove(.selected)
      }

    case .text:
      selectionStyle = .none

    case .slider:
      // 无级滑杆行：附件/形态全部由 TiebaFormSliderCell 自己实现（本 cell 不参与）。
      selectionStyle = .none

    case .color:
      // 系统 UIColorWell：色井外观 + 点击弹取色器，都是系统给的（原来是自绘色环
      // + 表单持有取色器 delegate 回传，那套整体删掉）。
      colorWell.isHidden = false
      colorWell.isEnabled = !row.disabled
      colorWell.accessibilityLabel = row.title
      colorWell.selectedColor = row.value.flatMap { TiebaFormColor.hex($0) } ?? .systemBlue
      accessoryView = colorWell
      selectionStyle = .none

    case .hero, .textField, .segmented, .avatar, .prominentButton, .progress, .status,
      .spinner, .datePicker, .empty:
      // 这些种类走各自的专用 cell（见 TiebaFormCellRegistry.reuseID(for:)），
      // 不会落到本 cell；列在这里只为穷尽 switch。
      break
    }
  }

  /// RowIcon 形态图标：30x30 圆角色块 + 15pt semibold 白色系统符号。
  /// 用系统绘图 API 合成（不引资源、不画贝塞尔字形），按 (symbol|色) 缓存。
  private static func squareIconImage(symbol: String, color: UIColor) -> UIImage? {
    let key = symbol + "|" + TiebaFormListView.hexString(from: color)
    if let cached = iconCache[key] { return cached }
    // 29×29 + 连续曲率 7pt squircle（iOS 27 设置页图标口径）。UIBezierPath 只有
    // 圆弧圆角，画不出 continuous；用一层带 cornerCurve 的 CALayer 渲染底片。
    let size = CGSize(width: 29, height: 29)
    let tile = UIView(frame: CGRect(origin: .zero, size: size))
    tile.backgroundColor = color
    tile.layer.cornerRadius = 7
    tile.layer.cornerCurve = .continuous
    tile.layer.masksToBounds = true
    let renderer = UIGraphicsImageRenderer(size: size)
    let image = renderer.image { context in
      tile.layer.render(in: context.cgContext)
      guard let glyph = UIImage(
        systemName: symbol,
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
      )?.withTintColor(.white, renderingMode: .alwaysOriginal) else { return }
      glyph.draw(at: CGPoint(
        x: (size.width - glyph.size.width) / 2,
        y: (size.height - glyph.size.height) / 2
      ))
    }
    // 键含解析后的颜色（换肤/实时取色可不断产生新组合），按上限兜底防常驻增长。
    if iconCache.count >= 256 {
      iconCache.removeAll(keepingCapacity: true)
    }
    iconCache[key] = image
    return image
  }

  private func buildMenu(row: TiebaFormRow) -> UIMenu {
    let actions = row.options.map { option in
      UIAction(
        title: option.label,
        state: option.value == row.value ? .on : .off,
        handler: { [weak self] _ in self?.onPick?(option.value) }
      )
    }
    // .singleSelection：单选菜单（系统保证同时只有一个 on 项 + 画打勾）。
    return UIMenu(title: row.title, options: .singleSelection, children: actions)
  }

  /// menu 行的行尾附件：可选打勾（当前账号）+ 行尾 ellipsis 菜单按钮。
  /// ellipsis 的形态对应迁移前的 `Menu(label:"", systemImage:"ellipsis",
  /// labelStyle: iconOnly, buttonStyle: plain)`：一个纯图标按钮，着色跟主色。
  private func menuAccessory(row: TiebaFormRow) -> UIView {
    let stack = UIStackView()
    stack.axis = .horizontal
    stack.alignment = .center
    stack.spacing = 8

    if row.selected {
      let check = UIImageView(image: UIImage(
        systemName: "checkmark",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
      ))
      check.tintColor = row.trailingColor ?? .systemGreen
      stack.addArrangedSubview(check)
    }

    let button = UIButton(type: .system)
    button.setImage(
      UIImage(
        systemName: "ellipsis",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .regular)
      ),
      for: .normal
    )
    button.tintColor = row.disabled ? .tertiaryLabel : (row.override ?? .tintColor)
    button.accessibilityLabel = row.title.isEmpty ? "更多操作" : "更多操作，\(row.title)"
    button.isEnabled = !row.disabled && !row.menuItems.isEmpty
    if button.isEnabled {
      button.showsMenuAsPrimaryAction = true
      button.menu = buildMenuItemMenu(row: row)
      button.addAction(
        UIAction { _ in TiebaSceneHaptics.fire("sheet-present") },
        for: .menuActionTriggered
      )
      // 行尾 ellipsis 是纯图标按钮（约 30×17 命中区），液态按压反馈直接落在它自身上。
      wirePressFeedback(button)
    }
    // 纯图标按钮的命中区：图标本身约 17pt，给到 44 的行高（不改变布局宽度）。
    button.widthAnchor.constraint(greaterThanOrEqualToConstant: 30).isActive = true
    button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    stack.addArrangedSubview(button)

    stack.translatesAutoresizingMaskIntoConstraints = true
    let size = stack.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
    stack.frame = CGRect(origin: .zero, size: size)
    return stack
  }

  private func buildMenuItemMenu(row: TiebaFormRow) -> UIMenu {
    let actions = row.menuItems.map { item in
      UIAction(
        title: item.title,
        image: item.icon.flatMap { UIImage(systemName: $0) },
        attributes: item.destructive ? .destructive : [],
        handler: { [weak self] _ in self?.onMenuPick?(item.id) }
      )
    }
    return UIMenu(children: actions)
  }

  @objc private func toggleChanged() {
    TiebaSceneHaptics.fire("toggle")
    // 不做"先拨回模型值、等回推"：那会让一次点击连播两段动画（弹回 → 再弹过去），
    // 用户实证"开关动画非常差、完全不顺滑"。新值直接交给调用方，写库成功由
    // setValue 就地确认（值相同不重播动画）；写失败由写库侧拨回真实档位
    //（TiebaFormPageController 的失败分支）——那时的一次回弹才是语义本身。
    onToggle?(toggle.isOn)
  }

  /// 供 didSelectRow 使用：点行内任意处 = 拨一次开关（SwiftUI 开关行的行为）。
  func flipToggle() {
    guard !toggle.isHidden, toggle.isEnabled else { return }
    toggle.setOn(!toggle.isOn, animated: true)
    toggleChanged()
  }

  // MARK: - 液态按压反馈（附件控件）

  /// 按下收窄、松手回弹（与 TiebaForumHeaderView 的药丸/分段同一范式）。
  /// 只动控件的 layer.transform（合成层，不改布局/命中区）；事件面含拖出/取消，
  /// 避免按压态残留。是否动画由 TiebaMotionWiring 的滚动闸门与
  /// TiebaLiquidAnimation 内部的 Reduce Motion 兜底共同决定。
  private func wirePressFeedback(_ control: UIControl) {
    for event in [UIControl.Event.touchDown, .touchDragEnter] {
      control.addTarget(self, action: #selector(handlePressDown(_:)), for: event)
    }
    for event in [
      UIControl.Event.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit,
      .primaryActionTriggered,
    ] {
      control.addTarget(self, action: #selector(handlePressUp(_:)), for: event)
    }
  }

  @objc private func handlePressDown(_ control: UIControl) {
    TiebaLiquidAnimation.press(
      control, isPressed: true, animated: TiebaMotionWiring.isPressFeedbackAnimated)
  }

  @objc private func handlePressUp(_ control: UIControl) {
    TiebaLiquidAnimation.press(
      control, isPressed: false, animated: TiebaMotionWiring.isPressFeedbackAnimated)
  }

  /// 系统会在布局阶段重置 separatorInset，这里把 apply 算好的值重申一次
  /// （值由内容配置的度量算出，不做视图树递归；无图标行不动，保持系统默认）。
  override func layoutSubviews() {
    super.layoutSubviews()
    if let inset = resolvedSeparatorInset, separatorInset != inset {
      separatorInset = inset
    }
    updatePickerButtonLayout(forWidth: bounds.width)
  }

  /// picker 覆盖按钮：首边让到系统标题列右侧（留 12pt 缝），底边按标题首行中心
  /// 对齐（有副标题时系统标题顶对齐；无副标题时标题垂直居中）。
  private func updatePickerButtonLayout(forWidth width: CGFloat) {
    guard !pickerMenuButton.isHidden, width > 0,
      let config = pickerMenuButton.configuration
    else { return }
    let leading = max(0, width - pickerReservedTrailing + pickerValueGap)
    let targetCenterY: CGFloat
    if pickerHasSubtitle {
      targetCenterY = pickerTitleTopInset + pickerTitleLineHeight / 2
    } else {
      targetCenterY = bounds.height / 2
    }
    let bottom = max(0, bounds.height - 2 * targetCenterY)
    if abs(config.contentInsets.leading - leading) > 0.5
      || abs(config.contentInsets.bottom - bottom) > 0.5
      || abs(config.contentInsets.trailing - pickerValueTrailingInset) > 0.5
    {
      var updated = config
      updated.contentInsets = NSDirectionalEdgeInsets(
        top: 0, leading: leading, bottom: bottom, trailing: pickerValueTrailingInset)
      pickerMenuButton.configuration = updated
    }
  }

  @objc private func colorWellChanged() {
    guard let color = colorWell.selectedColor else { return }
    TiebaSceneHaptics.fire("toggle")
    onColorChange?(TiebaFormListView.hexString(from: color))
  }
}

// MARK: - hero cell（关于页首块：图标 + 名称 + 版本）

final class TiebaFormHeroCell: UITableViewCell {
  static let reuseID = "TiebaFormHeroCell"

  /// Bundle 相对路径 → 图。滚动期反复读盘/解码的分配省掉（同图在同页多次出现）。
  private static var imageCache: [String: UIImage] = [:]

  /// 清空 hero 图缓存（内存告警用）。任意线程可调：主线程同步清，后台线程回主 actor。
  nonisolated static func clearCaches() {
    if Thread.isMainThread {
      MainActor.assumeIsolated {
        TiebaFormHeroCell.imageCache.removeAll(keepingCapacity: false)
      }
    } else {
      Task { @MainActor in
        TiebaFormHeroCell.imageCache.removeAll(keepingCapacity: false)
      }
    }
  }

  private let stack = UIStackView()
  private let heroImage = UIImageView()
  private let titleLabel = UILabel()
  private let subtitleLabel = UILabel()

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    selectionStyle = .none
    backgroundColor = .secondarySystemGroupedBackground
    contentView.backgroundColor = .clear

    stack.axis = .vertical
    stack.alignment = .center
    // VStack spacing Spacing.xs(4) + padding vertical Spacing.lg(16)
    stack.spacing = 4
    stack.translatesAutoresizingMaskIntoConstraints = false

    heroImage.contentMode = .scaleAspectFill
    heroImage.clipsToBounds = true
    // 旧实现是 { width: 64, height: 64, borderRadius: 14 }（未声明 borderCurve
    // → 圆形圆角），保持一致，不要补 continuous。
    heroImage.layer.cornerRadius = 14
    heroImage.translatesAutoresizingMaskIntoConstraints = false

    titleLabel.textAlignment = .center
    titleLabel.numberOfLines = 0
    subtitleLabel.textAlignment = .center
    subtitleLabel.numberOfLines = 0

    stack.addArrangedSubview(heroImage)
    stack.addArrangedSubview(titleLabel)
    stack.addArrangedSubview(subtitleLabel)
    contentView.addSubview(stack)

    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
      stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
      stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 16),
      stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -16),
      heroImage.widthAnchor.constraint(equalToConstant: 64),
      heroImage.heightAnchor.constraint(equalToConstant: 64),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func apply(_ row: TiebaFormRow) {
    heroImage.isHidden = row.imageName == nil
    if let name = row.imageName {
      // 打包图（Bundle 相对路径，如 "AboutIcon.png"）：与旧实现
      // 引用的同一张图（同 md5），走 Bundle
      // 直读，不进打包器/网络（开发档也必须能显示，见旧实现关于页的缺口注释）。
      if let cached = Self.imageCache[name] {
        heroImage.image = cached
      } else if let image = UIImage(contentsOfFile: Bundle.main.bundlePath + "/" + name) {
        Self.imageCache[name] = image
        heroImage.image = image
      } else {
        heroImage.image = nil
      }
    }
    titleLabel.text = row.title
    titleLabel.font = row.font
    titleLabel.textColor = .label
    subtitleLabel.text = row.subtitle
    // 等宽数字：关于页副标题是「v1.2.3 (456)」这类版本号/构建号，数字列宽固定后
    // 版本切换不左右跳；只换数字宽度，字族/字号/界面字号缩放链保持原样。
    subtitleLabel.font = TiebaFont.tabular(TiebaSimpleText.uiFont(style: .subheadline))
    subtitleLabel.textColor = .secondaryLabel
  }
}

// MARK: - 缓存清理入口

/// 表单 cell 家族位图缓存的统一清理入口（供 AppBootstrap 内存告警钩子调用；任意线程可调）。
enum TiebaFormCellCaches {
  nonisolated static func clearCaches() {
    TiebaFormRowCell.clearCaches()
    TiebaFormHeroCell.clearCaches()
  }
}

// MARK: - 系统符号小工具

/// SF Symbol → 配置好的 UIImage（cell 内共用；无效名返回 nil，UIKit 画占位不崩）。
enum TiebaFormSymbol {
  static func image(_ name: String?, pointSize: CGFloat, weight: UIImage.SymbolWeight = .regular) -> UIImage? {
    guard let name, !name.isEmpty else { return nil }
    return UIImage(
      systemName: name,
      withConfiguration: UIImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
    )
  }
}

// MARK: - 输入行（textField：UITextField / UITextView）

/// TextField 行。单行走 UITextField（placeholder/return 收键盘），多行走
/// UITextView（SwiftUI `TextField(axis: .vertical)`：内容增高、行随内容长）。
/// 受控语义：值由调用方下发（value）；每次编辑只上报 onTextChange。
/// 行高：多行按内容自撑（isScrollEnabled = false + 内容尺寸变化时刷一次表），
/// 与 SwiftUI 竖直输入框在 Form 里"随输入长高"的行为一致。
