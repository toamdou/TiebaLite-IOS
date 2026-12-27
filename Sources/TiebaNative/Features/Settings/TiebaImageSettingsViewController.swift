// TiebaImageSettingsViewController —— 图片与媒体
//
// 保留全部既有图片 / 媒体 / 视频 / 省流量 / 清晰度 / 水印 / 暗化偏好键与默认值：
//   imageLoadType（smart_origin / all_origin / all_no）
//   dataSaverMode（origin / high / lite）
//   imageWatermark（none / username / forum_name）、imageWatermarkEnabled
//   imageDarkenWhenNight、videoAutoplay
// 并在本页呈现 imageGridLayout（与「习惯设置 → 媒体与隐私」读写同 key，含横排 / 网格
// 缩略预览）。单选组带逐项准确说明，布局用缩略卡，开关用轻量行。
import UIKit

enum TiebaImageSettingsCatalog {
  static let loadTypes: [(value: String, label: String)] = [
    ("smart_origin", "智能省流量"), ("all_origin", "始终高质量"), ("all_no", "始终无图"),
  ]
  static let loadTypeDetails: [String: String] = [
    "smart_origin": "列表与帖子里的图片使用压缩图源；点开大图时按「省流量模式」加载。",
    "all_origin": "列表与帖子里的图片直接加载原图源，更清晰，但更费流量。",
    "all_no": "列表与帖子里的图片不加载也不显示（保留占位），最省流量；不影响文字内容。",
  ]
  static let dataSaver: [(value: String, label: String)] = [
    ("origin", "原图（最清晰，费流量）"),
    ("high", "高清（默认，省流量）"),
    ("lite", "省流（最省流量）"),
  ]
  static let dataSaverDetails: [String: String] = [
    "origin": "点开大图时直接请求原图地址，画质最清晰、流量消耗最高。",
    "high": "点开大图时加载服务端下发的压缩图源，兼顾清晰度与流量。",
    "lite": "点开大图时使用压缩图源，优先减少流量消耗（当前与「高清」同一图源档）。",
  ]
  static let watermarks: [(value: String, label: String)] = [
    ("none", "不添加"), ("username", "用户名"), ("forum_name", "吧名"),
  ]
  static let watermarkDetails: [String: String] = [
    "none": "保存或分享图片时不叠加文字水印。",
    "username": "使用当前登录账号的昵称作为水印；未登录时水印为空。",
    "forum_name": "使用当前贴吧名称作为水印；没有吧名时不添加。",
  ]

  static func loadTypeValue() -> String {
    TiebaPreferences.string(
      "imageLoadType", allowed: loadTypes.map(\.value), default: "smart_origin")
  }

  static func dataSaverValue() -> String {
    TiebaPreferences.string("dataSaverMode", allowed: dataSaver.map(\.value), default: "high")
  }

  static func watermarkValue() -> String {
    TiebaPreferences.string("imageWatermark", allowed: watermarks.map(\.value), default: "none")
  }

  static func loadTypeLabel() -> String {
    let value = loadTypeValue()
    return loadTypes.first(where: { $0.value == value })?.label ?? "智能省流量"
  }
}

final class TiebaImageSettingsViewController: TiebaSettingsPageController {
  private static let preferenceKeys: [String] = [
    "imageLoadType", "dataSaverMode", "imageGridLayout",
    "imageWatermark", "imageWatermarkEnabled",
    "imageDarkenWhenNight", "videoAutoplay",
    "immersiveThreadMedia", "forumAvatarZoom", "staticIdentityBlur",
  ]

  override var settingsScreenTitle: String? { "图片与媒体" }

  private var prefToken: TiebaPreferenceObservation?

  private var loadGroup: TiebaSettingsChoiceGroupView?
  private var dataSaverGroup: TiebaSettingsChoiceGroupView?
  private var layoutSelector: TiebaImageLayoutSelectorView?
  private var watermarkGroup: TiebaSettingsChoiceGroupView?
  private var watermarkToggle: TiebaSettingsToggleRow?
  private var darkenToggle: TiebaSettingsToggleRow?
  private var appearanceToggles: [String: TiebaSettingsToggleRow] = [:]
  private var autoplayToggle: TiebaSettingsToggleRow?

  override func viewDidLoad() {
    super.viewDidLoad()
    prefToken = TiebaPreferenceChange.observe(keys: Self.preferenceKeys) { [weak self] in
      self?.refreshSettingsValues()
    }
  }

  // MARK: - 内容

  override func makeSettingsContent() -> [UIView] {
    loadGroup = nil
    dataSaverGroup = nil
    layoutSelector = nil
    watermarkGroup = nil
    watermarkToggle = nil
    darkenToggle = nil
    autoplayToggle = nil

    let loadGroup = makeChoiceGroup(
      fieldTitle: "图片加载方式",
      table: TiebaImageSettingsCatalog.loadTypes,
      details: TiebaImageSettingsCatalog.loadTypeDetails,
      selected: TiebaImageSettingsCatalog.loadTypeValue()
    ) { [weak self] value in
      self?.selectString(
        key: "imageLoadType",
        value: value,
        allowed: TiebaImageSettingsCatalog.loadTypes.map(\.value)
      )
    }
    self.loadGroup = loadGroup

    let dataSaverGroup = makeChoiceGroup(
      fieldTitle: "省流量模式（大图清晰度）",
      table: TiebaImageSettingsCatalog.dataSaver,
      details: TiebaImageSettingsCatalog.dataSaverDetails,
      selected: TiebaImageSettingsCatalog.dataSaverValue()
    ) { [weak self] value in
      self?.selectString(
        key: "dataSaverMode",
        value: value,
        allowed: TiebaImageSettingsCatalog.dataSaver.map(\.value)
      )
    }
    self.dataSaverGroup = dataSaverGroup

    let loadSection = makeSettingsSection(
      title: "图片加载",
      footer: "适用于列表和帖子中的图片。",
      card: TiebaSettingsCardView(rows: [loadGroup])
    )
    let saverSection = makeSettingsSection(
      title: "省流量",
      footer: "仅影响点开大图时的流量消耗。",
      card: TiebaSettingsCardView(rows: [dataSaverGroup])
    )

    let layoutSelector = TiebaImageLayoutSelectorView()
    layoutSelector.setSelected(
      grid: TiebaPreferences.bool("imageGridLayout", default: false), animated: false)
    layoutSelector.onSelect = { [weak self] isGrid in
      self?.selectLayout(isGrid: isGrid)
    }
    self.layoutSelector = layoutSelector
    let layoutSection = makeSettingsSection(
      title: "图片布局",
      footer: "仅影响多图内容的排列（动态流等帖子卡的媒体区与帖子 / 楼中楼的多图块）；单图与视频不受影响。",
      card: layoutSelector
    )

    let watermarkGroup = makeChoiceGroup(
      fieldTitle: "水印样式",
      table: TiebaImageSettingsCatalog.watermarks,
      details: TiebaImageSettingsCatalog.watermarkDetails,
      selected: TiebaImageSettingsCatalog.watermarkValue()
    ) { [weak self] value in
      self?.selectString(
        key: "imageWatermark",
        value: value,
        allowed: TiebaImageSettingsCatalog.watermarks.map(\.value)
      )
    }
    self.watermarkGroup = watermarkGroup

    let watermarkToggle = makeToggle(
      id: "imageWatermarkEnabled",
      title: "图片右下角水印",
      detail: "保存或分享图片时，在右下角叠加所选水印文案",
      fallback: false
    )
    self.watermarkToggle = watermarkToggle
    let watermarkSection = makeSettingsSection(
      title: "图片水印",
      footer: "水印仅在保存或分享图片时叠加到导出图片上，不改变浏览时看到的原图。",
      card: TiebaSettingsCardView(rows: [watermarkGroup, watermarkToggle])
    )

    let darkenToggle = makeToggle(
      id: "imageDarkenWhenNight",
      title: "暗色模式下暗化图片",
      detail: "暗色主题下将图片透明度降到 60%，降低夜间观看亮度",
      fallback: false
    )
    self.darkenToggle = darkenToggle
    let displaySection = makeSettingsSection(
      title: "显示",
      footer: nil,
      card: TiebaSettingsCardView(rows: [darkenToggle])
    )

    let autoplayToggle = makeToggle(
      id: "videoAutoplay",
      title: "帖内视频自动播放",
      detail: "滚入视野静音自动开播、滚出自动收起；关闭后点按播放",
      fallback: false
    )
    self.autoplayToggle = autoplayToggle
    let videoSection = makeSettingsSection(
      title: "视频",
      footer: "使用蜂窝网络时也会自动播放，可能增加流量消耗。",
      card: TiebaSettingsCardView(rows: [autoplayToggle])
    )

    let options = [
      ("immersiveThreadMedia", "沉浸式帖子", "首楼图片通边展示，开头的图集可横滑。长图只显示预览，点开看完整图片。"),
      ("forumAvatarZoom", "吧头像缩放转场", "从关注列表进吧时，从吧头像展开。开启减少动态效果时使用普通转场。"),
      ("staticIdentityBlur", "静态柔焦背景", "用已加载的头像生成柔焦背景。关闭后使用系统材质。")
    ]
    let rows = options.map { id, title, detail in
      let row = makeToggle(id: id, title: title, detail: detail, fallback: true)
      appearanceToggles[id] = row
      return row
    }
    let appearance = makeSettingsSection(title: "阅读与转场", footer: "多图网格和无图模式优先。", card: TiebaSettingsCardView(rows: rows))
    return [layoutSection, appearance, loadSection, saverSection, watermarkSection, displaySection, videoSection]
  }

  private func makeChoiceGroup(
    fieldTitle: String,
    table: [(value: String, label: String)],
    details: [String: String],
    selected: String,
    onSelect: @escaping (String) -> Void
  ) -> TiebaSettingsChoiceGroupView {
    let options = table.map { item in
      TiebaSettingsChoiceGroupView.Option(
        value: item.value,
        title: item.label,
        detail: details[item.value]
      )
    }
    let group = TiebaSettingsChoiceGroupView(
      options: options, selectedValue: selected, fieldTitle: fieldTitle)
    group.onSelect = onSelect
    return group
  }

  private func makeToggle(
    id: String, title: String, detail: String, fallback: Bool
  ) -> TiebaSettingsToggleRow {
    let row = TiebaSettingsToggleRow()
    row.configure(
      id: id,
      title: title,
      detail: detail,
      isOn: TiebaPreferences.bool(id, default: fallback)
    )
    row.onToggle = { [weak self, weak row] value in
      guard let self, let row else { return }
      guard self.writeBool(id, value) else {
        row.setOn(TiebaPreferences.bool(id, default: fallback), animated: true)
        return
      }
    }
    return row
  }

  // MARK: - 刷新

  override func refreshSettingsValues() {
    for (id, row) in appearanceToggles {
      row.setOn(TiebaPreferences.bool(id, default: id != "staticIdentityBlur"), animated: false)
    }
    loadGroup?.setSelected(TiebaImageSettingsCatalog.loadTypeValue(), animated: true)
    dataSaverGroup?.setSelected(TiebaImageSettingsCatalog.dataSaverValue(), animated: true)
    watermarkGroup?.setSelected(TiebaImageSettingsCatalog.watermarkValue(), animated: true)
    layoutSelector?.setSelected(
      grid: TiebaPreferences.bool("imageGridLayout", default: false), animated: true)
    watermarkToggle?.setOn(
      TiebaPreferences.bool("imageWatermarkEnabled", default: false), animated: false)
    darkenToggle?.setOn(
      TiebaPreferences.bool("imageDarkenWhenNight", default: false), animated: false)
    autoplayToggle?.setOn(
      TiebaPreferences.bool("videoAutoplay", default: false), animated: false)
  }

  // MARK: - 动作

  private func selectString(key: String, value: String, allowed: [String]) {
    guard allowed.contains(value) else { return }
    TiebaSceneHaptics.fire("toggle")
    guard writeString(key, value) else {
      refreshSettingsValues()
      return
    }
  }

  private func selectLayout(isGrid: Bool) {
    TiebaSceneHaptics.fire("toggle")
    guard writeBool("imageGridLayout", isGrid) else {
      refreshSettingsValues()
      return
    }
  }
}
