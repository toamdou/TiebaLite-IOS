// TiebaReadingLayoutSettingsViewController —— 字体与布局
//
// 从原个性化页拆出的「阅读字号 / 列表样式」：完整保留三档字号滑杆（12…24 / 14…34 /
// 12…24，步长 0.1，默认 17 / 22 / 17）、0.1 量化、80ms 前沿+尾沿节流、fontScale 旧键
// 镜像、跟随开关首次关闭落当前界面字号、0.35s 静默后整页重排、实时示例字体与标题行
// TiebaPostRowLayout.titleFont 口径、列表设计风格白名单与触觉。
import UIKit

final class TiebaReadingLayoutSettingsViewController: TiebaSettingsPageController {
  private static let bodySizeRow = TiebaTypography.bodySizeKey
  private static let titleSizeRow = TiebaTypography.titleSizeKey
  private static let uiSizeRow = TiebaTypography.uiSizeKey
  private static let followsRow = TiebaTypography.followsBodyKey
  private static let bodySample = "第一束光越过山脊，云海变成了金色。\n回复：拍得真好，几点到的山顶？"
  private static let metaSample = "摄影吧 · 12 分钟前 · 8 回复"

  private static let preferenceKeys: [String] = [
    TiebaTypography.bodySizeKey, TiebaTypography.titleSizeKey,
    TiebaTypography.uiSizeKey, TiebaTypography.followsBodyKey,
    TiebaListAppearance.key,
    // 旧键照旧观察：正文滑杆会同步镜像写回它（兼容未改造的读取方）。
    TiebaTypography.legacyScaleKey,
  ]

  override var settingsScreenTitle: String? { "字体与布局" }

  private var prefToken: TiebaPreferenceObservation?
  private var typographyRefresh: DispatchWorkItem?
  private var lastTypographySlideAt: CFAbsoluteTime = 0
  private var isSliderTracking = false
  private var needsRevertAfterTracking = false

  private var pendingSlide: (id: String, value: Double)?
  private var slideWriteScheduled = false
  private var lastSlideWriteAt: CFAbsoluteTime = 0

  private var bodyRow: TiebaSettingsSliderRow?
  private var titleRow: TiebaSettingsSliderRow?
  private var uiRow: TiebaSettingsSliderRow?
  private var followsRow: TiebaSettingsToggleRow?
  private var card: TiebaSettingsCardView?
  private var appearanceRow: TiebaSettingsPickerRow?

  isolated deinit {
    typographyRefresh?.cancel()
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    prefToken = TiebaPreferenceChange.observe(keys: Self.preferenceKeys) { [weak self] in
      self?.refreshDisplayedValues()
    }
  }

  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    // 节流窗口（80ms）内离开页面时把最后一格落库，避免拖完立刻返回丢设置。
    commitPendingSlide()
    typographyRefresh?.cancel()
    typographyRefresh = nil
    isSliderTracking = false
  }

  // MARK: - 内容

  private static func genericPreviewFont(_ value: Double) -> UIFont {
    // 示例字号 = 滑杆当前值这么多 pt：size 已经是要显示的字号，scale 再乘一遍会二次增长。
    TiebaSimpleText.scaledFont(size: CGFloat(value), weight: .regular, scale: 1)
  }

  override func makeSettingsContent() -> [UIView] {
    bodyRow = nil
    titleRow = nil
    uiRow = nil
    followsRow = nil
    card = nil
    appearanceRow = nil

    let typography = TiebaTypography.snapshot()
    let follows = typography.followsBody

    let bodyRow = TiebaSettingsSliderRow()
    bodyRow.configure(
      id: Self.bodySizeRow,
      title: "正文字号",
      value: typography.bodySize,
      minValue: TiebaTypography.sizeRange.lowerBound,
      maxValue: TiebaTypography.sizeRange.upperBound,
      step: TiebaTypography.sizeStep,
      defaultValue: TiebaTypography.defaultBodySize,
      previewText: Self.bodySample,
      previewFont: Self.genericPreviewFont
    )
    bodyRow.previewMetadata = follows ? Self.metaSample : nil
    bodyRow.onSlide = { [weak self] value in
      self?.handleSlide(Self.bodySizeRow, value: value)
    }
    bodyRow.onTrackingChanged = { [weak self] tracking in
      self?.handleTracking(Self.bodySizeRow, tracking: tracking)
    }
    self.bodyRow = bodyRow

    let titleRow = TiebaSettingsSliderRow()
    titleRow.configure(
      id: Self.titleSizeRow,
      title: "帖子标题字号",
      value: typography.titleSize,
      minValue: TiebaTypography.titleSizeRange.lowerBound,
      maxValue: TiebaTypography.titleSizeRange.upperBound,
      step: TiebaTypography.sizeStep,
      defaultValue: TiebaTypography.defaultTitleSize,
      previewText: "在山顶等到了一场日出",
      previewFont: { value in
        // 复用真实主贴标题的同一入口：base 22 / medium / UIFontMetrics 文本档一致。
        TiebaPostRowLayout.titleFont(scale: CGFloat(value / TiebaTypography.titleReferenceSize))
      }
    )
    titleRow.onSlide = { [weak self] value in
      self?.handleSlide(Self.titleSizeRow, value: value)
    }
    titleRow.onTrackingChanged = { [weak self] tracking in
      self?.handleTracking(Self.titleSizeRow, tracking: tracking)
    }
    self.titleRow = titleRow

    let uiRow = TiebaSettingsSliderRow()
    uiRow.configure(
      id: Self.uiSizeRow,
      title: "界面字号",
      value: typography.uiSize,
      minValue: TiebaTypography.sizeRange.lowerBound,
      maxValue: TiebaTypography.sizeRange.upperBound,
      step: TiebaTypography.sizeStep,
      defaultValue: TiebaTypography.defaultUISize,
      previewText: "全部回复",
      previewFont: Self.genericPreviewFont
    )
    uiRow.previewMetadata = Self.metaSample
    uiRow.onSlide = { [weak self] value in
      self?.handleSlide(Self.uiSizeRow, value: value)
    }
    uiRow.onTrackingChanged = { [weak self] tracking in
      self?.handleTracking(Self.uiSizeRow, tracking: tracking)
    }
    self.uiRow = uiRow

    let followsRow = TiebaSettingsToggleRow()
    followsRow.configure(
      id: Self.followsRow,
      title: "界面字号跟随正文字号",
      detail: "开启后界面字号与正文字号一致，界面字号调节杆收起",
      isOn: follows
    )
    followsRow.onToggle = { [weak self] value in
      self?.handleFollowsToggle(value)
    }
    self.followsRow = followsRow

    let card = TiebaSettingsCardView(rows: [titleRow, bodyRow, followsRow, uiRow])
    card.setRowHidden(uiRow, hidden: follows, animated: false)
    self.card = card

    let readingSection = makeSettingsSection(
      title: "阅读字号",
      footer: "拖动滑块可实时预览。正文字号也用于回复和楼中楼，帖子标题字号仅影响详情页。",
      card: card
    )

    let appearanceRow = TiebaSettingsPickerRow()
    appearanceRow.configure(
      id: TiebaListAppearance.key,
      title: "设计风格",
      detail: "扁平样式连续显示帖子，卡片样式用间距区分每篇帖子。",
      options: TiebaListAppearance.Style.allCases.map {
        (value: $0.rawValue, label: $0.title)
      },
      selectedValue: TiebaListAppearance.style().rawValue
    )
    appearanceRow.onPick = { [weak self] value in
      self?.handleStylePick(value)
    }
    self.appearanceRow = appearanceRow
    let appearanceSection = makeSettingsSection(
      title: "列表样式",
      footer: nil,
      card: TiebaSettingsCardView(rows: [appearanceRow])
    )

    return [readingSection, appearanceSection, makeStylePreviews()]
  }

  private var previewButtons: [TiebaListAppearance.Style: UIButton] = [:]

  private func makeStylePreviews() -> UIView {
    let options = TiebaSettingsAdaptiveCardRow()
    options.spacing = TiebaDesignSystem.Space.ms
    previewButtons.removeAll()
    for style in TiebaListAppearance.Style.allCases {
      let button = UIButton(type: .system)
      let rows = UIStackView()
      rows.axis = .vertical
      rows.spacing = style == .flat ? 0 : 6
      rows.isUserInteractionEnabled = false
      rows.translatesAutoresizingMaskIntoConstraints = false
      rows.layer.cornerRadius = TiebaDesignSystem.Radius.media
      rows.clipsToBounds = true
      for (index, color) in [UIColor.systemTeal, .systemIndigo].enumerated() {
        let row = UIStackView()
        row.alignment = .center
        row.spacing = 8
        row.backgroundColor = TiebaChromeTheme.current.cardSurface
        row.layer.cornerRadius = style == .flat ? 0 : TiebaDesignSystem.Radius.media
        row.isLayoutMarginsRelativeArrangement = true
        row.directionalLayoutMargins = .init(top: 10, leading: 10, bottom: 10, trailing: 10)
        let icon = UIImageView(image: UIImage(systemName: "person.crop.circle.fill"))
        icon.tintColor = color
        icon.contentMode = .scaleAspectFit
        icon.widthAnchor.constraint(equalToConstant: 22).isActive = true
        row.addArrangedSubview(icon)
        let lines = UIStackView()
        lines.axis = .vertical
        lines.spacing = 2
        lines.alignment = .leading
        let title = index == 0 ? "山顶的日出" : "周末去徒步"
        let meta = index == 0 ? "摄影吧 · 8 回复" : "旅行吧 · 5 回复"
        for (text, isTitle) in [(title, true), (meta, false)] {
          let line = UILabel()
          line.text = text
          line.font = .systemFont(ofSize: isTitle ? 11 : 9, weight: isTitle ? .semibold : .regular)
          line.textColor = isTitle ? TiebaSettingsStyle.label : TiebaSettingsStyle.metadata
          line.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
          lines.addArrangedSubview(line)
        }
        row.addArrangedSubview(lines)
        rows.addArrangedSubview(row)
      }
      button.addSubview(rows)
      button.setTitle(style.title, for: .normal)
      button.setImage(UIImage(systemName: "checkmark.circle.fill"), for: .selected)
      button.contentVerticalAlignment = .bottom
      button.accessibilityLabel = style.title + "列表"
      button.isPointerInteractionEnabled = true
      button.addAction(UIAction { [weak self] _ in self?.handleStylePick(style.rawValue) }, for: .primaryActionTriggered)
      NSLayoutConstraint.activate([
        rows.leadingAnchor.constraint(equalTo: button.leadingAnchor),
        rows.trailingAnchor.constraint(equalTo: button.trailingAnchor),
        rows.topAnchor.constraint(equalTo: button.topAnchor),
        rows.bottomAnchor.constraint(equalTo: button.bottomAnchor, constant: -36),
        button.heightAnchor.constraint(equalToConstant: 142),
      ])
      previewButtons[style] = button
      options.addArrangedSubview(button)
    }
    updateStylePreview()
    return options
  }

  private func updateStylePreview() {
    let selected = TiebaListAppearance.style()
    for (style, button) in previewButtons {
      button.isSelected = style == selected
      button.tintColor = style == selected ? TiebaChromeTheme.current.selectedForeground : .secondaryLabel
    }
  }

  // MARK: - 偏好回推

  override func refreshSettingsValues() {
    refreshDisplayedValues()
  }

  private func refreshDisplayedValues() {
    let typography = TiebaTypography.snapshot()
    let follows = typography.followsBody
    bodyRow?.setValue(typography.bodySize, animated: false)
    titleRow?.setValue(typography.titleSize, animated: false)
    uiRow?.setValue(typography.uiSize, animated: false)
    bodyRow?.previewMetadata = follows ? Self.metaSample : nil
    followsRow?.setOn(follows, animated: false)
    if let uiRow {
      card?.setRowHidden(uiRow, hidden: follows, animated: true)
    }
    appearanceRow?.setValue(TiebaListAppearance.style().rawValue)
    updateStylePreview()
  }

  // MARK: - 动作

  private func handleFollowsToggle(_ value: Bool) {
    guard writeBool(Self.followsRow, value) else {
      followsRow?.setOn(TiebaPreferences.bool(Self.followsRow, default: true), animated: true)
      return
    }
    if value {
      if let uiRow {
        card?.setRowHidden(uiRow, hidden: true, animated: true)
      }
    } else {
      // 首次关闭跟随：界面字号没有历史值就取当前生效档（= 正文字号）作初值。
      if TiebaPreferenceSnapshot.number(TiebaTypography.uiSizeKey) == nil {
        guard writeNumber(TiebaTypography.uiSizeKey, TiebaTypography.snapshot().bodySize) else {
          writeBool(Self.followsRow, true)
          refreshDisplayedValues()
          return
        }
      }
      if let uiRow {
        card?.setRowHidden(uiRow, hidden: false, animated: true)
      }
    }
    scheduleTypographyRefresh()
  }

  private func handleStylePick(_ value: String) {
    guard let style = TiebaListAppearance.Style(rawValue: value) else { return }
    TiebaSceneHaptics.fire("toggle")
    guard writeString(TiebaListAppearance.key, style.rawValue) else {
      refreshDisplayedValues()
      return
    }
    appearanceRow?.setValue(style.rawValue)
    updateStylePreview()
  }

  // MARK: - 无级滑杆（前沿 + 尾沿 80ms 节流）

  private func handleTracking(_ id: String, tracking: Bool) {
    isSliderTracking = tracking
    guard !tracking else { return }
    if needsRevertAfterTracking {
      needsRevertAfterTracking = false
      refreshDisplayedValues()
    }
  }

  private func handleSlide(_ id: String, value: Double) {
    if let pending = pendingSlide, pending.id != id {
      commitPendingSlide()
    }
    pendingSlide = (id, value)
    let now = CFAbsoluteTimeGetCurrent()
    if now - lastSlideWriteAt >= 0.08 {
      commitPendingSlide()
    } else if !slideWriteScheduled {
      slideWriteScheduled = true
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
        self?.slideWriteScheduled = false
        self?.commitPendingSlide()
      }
    }
    scheduleTypographyRefresh()
  }

  private func commitPendingSlide() {
    guard let pending = pendingSlide else { return }
    pendingSlide = nil
    lastSlideWriteAt = CFAbsoluteTimeGetCurrent()
    switch pending.id {
    case Self.bodySizeRow:
      let size = TiebaTypography.quantize(pending.value)
      guard writeNumber(Self.bodySizeRow, size) else {
        markSlideWriteFailed()
        return
      }
      // 兼容镜像：旧键 fontScale（倍率）同步写回，尚未改造的读取方仍拿到正确字号。
      _ = TiebaPreferences.set(
        TiebaTypography.legacyScaleKey, number: size / TiebaTypography.referenceSize)
    case Self.titleSizeRow:
      guard writeNumber(Self.titleSizeRow, TiebaTypography.quantizeTitleSize(pending.value))
      else {
        markSlideWriteFailed()
        return
      }
    case Self.uiSizeRow:
      guard writeNumber(Self.uiSizeRow, TiebaTypography.quantize(pending.value)) else {
        markSlideWriteFailed()
        return
      }
    default:
      break
    }
  }

  private func markSlideWriteFailed() {
    if isSliderTracking {
      needsRevertAfterTracking = true
    } else {
      refreshDisplayedValues()
    }
  }

  /// 字号落库后延迟整页重排（保留滚动位置）：拖动中不重建滑杆本身，等松手并静默
  /// 0.35s 后再按新字号重排整页（Reduce Motion 无关，只是布局刷新）。
  private func scheduleTypographyRefresh() {
    lastTypographySlideAt = CFAbsoluteTimeGetCurrent()
    guard typographyRefresh == nil else { return }
    scheduleTypographyRefreshWork(after: 0.35)
  }

  private func scheduleTypographyRefreshWork(after delay: TimeInterval) {
    let item = DispatchWorkItem { [weak self] in
      guard let self else { return }
      let elapsed = CFAbsoluteTimeGetCurrent() - self.lastTypographySlideAt
      if elapsed < 0.35 {
        self.scheduleTypographyRefreshWork(after: 0.35 - elapsed)
        return
      }
      if self.isSliderTracking {
        self.scheduleTypographyRefreshWork(after: 0.1)
        return
      }
      self.typographyRefresh = nil
      let focusedID = [self.bodyRow, self.titleRow, self.uiRow].compactMap { $0 }
        .first(where: { $0.hasAccessibilityFocus })?.rowID
      self.reloadSettingsContent(preservingOffset: true)
      self.view.setNeedsLayout()
      if let focusedID, self.view.window != nil, self.presentedViewController == nil {
        [self.bodyRow, self.titleRow, self.uiRow].compactMap { $0 }
          .first(where: { $0.rowID == focusedID })?.focusSlider()
      }
    }
    typographyRefresh = item
    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
  }
}
