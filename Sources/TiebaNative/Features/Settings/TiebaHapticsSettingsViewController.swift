// TiebaHapticsSettingsViewController —— 触觉反馈
//
// 顶层：「预设方案」单选组（清脆 / 克制 / 关闭，已微调时多出「自定义」档）+
// 「按场景微调」二级入口；完整保留 TiebaHapticsCatalog 的场景表、三张覆盖表、
// 预设识别/写入顺序（styles → realtime → waveforms，不短路）、试听触觉与 Toast。
// 二级页仍保留全部 11 个场景 ×（力度、波形）+ 2 个实时触觉选择器；逐行重复的
// 长说明收敛到分节 footer（说明不丢），底部「恢复默认」走统一危险确认弹层。
import UIKit

// MARK: - 场景目录（顶层与二级页共用一份，避免两份读法漂移）

enum TiebaHapticsCatalog {
  struct Scene {
    let scene: String
    let label: String
    let group: String
  }

  static let scenes: [Scene] = [
    Scene(scene: "press", label: "轻按", group: "action"),
    Scene(scene: "like", label: "点赞", group: "action"),
    Scene(scene: "favorite", label: "收藏", group: "action"),
    Scene(scene: "destructive", label: "破坏性确认", group: "action"),
    Scene(scene: "sheet-present", label: "浮层展开", group: "action"),
    Scene(scene: "long-press", label: "长按菜单", group: "action"),
    Scene(scene: "toggle", label: "开关切换", group: "signal"),
    Scene(scene: "segment", label: "页面切换", group: "signal"),
    Scene(scene: "action-success", label: "操作成功", group: "signal"),
    Scene(scene: "action-warning", label: "操作警示", group: "signal"),
    Scene(scene: "action-fail", label: "操作失败", group: "signal"),
  ]

  static let sceneStyles: [(value: String, label: String)] = [
    ("default", "跟随默认"), ("off", "关闭"), ("light", "●○○ 轻"), ("medium", "●●○ 中"), ("heavy", "●●● 强"),
  ]
  static let waveforms: [(value: String, label: String)] = [
    ("default", "内置波形"), ("single", "单次"), ("double", "双脉冲"), ("rising", "渐强三连"), ("soft", "轻柔"),
  ]
  static let realtimeLevels: [(value: String, label: String)] = [
    ("off", "关闭"), ("light", "●○○ 轻"), ("medium", "●●○ 适中"), ("strong", "●●● 强"),
  ]
  static let realtimeEffects: [(id: String, label: String)] = [
    ("imageLiftPop", "长按弹出大图"), ("likeCharge", "点赞蓄力"),
  ]

  /// 三张覆盖表的键（在屏时被别处改写要即时回推）。
  static let preferenceKeys = ["hapticFeedback", "hapticsSceneStyles", "hapticsWaveforms", "hapticsRealtimeStyles"]
  static var enabled: Bool { TiebaPreferences.bool("hapticFeedback", default: true) }

  /// 覆盖表解析：坏 JSON/非对象 → 空表（与消费侧同一宽容度）。
  /// 存量值是「JSON 字符串的 JSON 字面量」（外层多一层引号），先经 string(_:) 解码。
  static func overrides(_ key: String) -> [String: String] {
    guard let raw = TiebaPreferenceSnapshot.string(key),
      let data = raw.data(using: .utf8),
      let object = try? JSONSerialization.jsonObject(with: data),
      let table = object as? [String: Any]
    else { return [:] }
    var result: [String: String] = [:]
    for (key, value) in table {
      if let text = value as? String { result[key] = text }
    }
    return result
  }

  static func write(_ key: String, _ table: [String: String]) -> Bool {
    guard let data = try? JSONSerialization.data(withJSONObject: table, options: [.sortedKeys]),
      let text = String(data: data, encoding: .utf8)
    else { return false }
    return TiebaPreferences.set(key, string: text)
  }

  static func safe(
    _ raw: String?, _ choices: [(value: String, label: String)], fallback: String = "default"
  ) -> String {
    guard let raw, choices.contains(where: { $0.value == raw }) else { return fallback }
    return raw
  }

  // MARK: - 预设识别（顶层页 / 设置首页共用）

  /// 预设识别：三表全空 = 清脆（全用系统内置 AHAP）；全 off = 关闭；
  /// 全 light = 克制；其余（用户动过某一项）= 自定义。
  static func currentPreset() -> String {
    let styles = overrides("hapticsSceneStyles")
    let waveforms = overrides("hapticsWaveforms")
    let realtime = overrides("hapticsRealtimeStyles")
    if styles.isEmpty, waveforms.isEmpty, realtime.isEmpty { return "crisp" }
    let scenes = TiebaHapticsCatalog.scenes
    func allScenes(_ value: String) -> Bool {
      scenes.allSatisfy { styles[$0.scene] == value }
    }
    if waveforms.isEmpty {
      let realtimeEffects = TiebaHapticsCatalog.realtimeEffects
      func allRealtime(_ value: String) -> Bool {
        realtimeEffects.allSatisfy { realtime[$0.id] == value }
      }
      if allScenes("off"), allRealtime("off") { return "off" }
      if allScenes("light"), allRealtime("light") { return "gentle" }
    }
    return "custom"
  }

  static func presetShortLabel(_ preset: String) -> String {
    switch preset {
    case "crisp": return "清脆"
    case "gentle": return "克制"
    case "off": return "关闭"
    case "custom": return "自定义"
    default: return preset
    }
  }

  static func presetOptions(showsCustom: Bool) -> [(value: String, label: String)] {
    var choices: [(value: String, label: String)] = [
      ("crisp", "清脆"), ("gentle", "克制"), ("off", "关闭"),
    ]
    if showsCustom {
      choices.append(("custom", "自定义"))
    }
    return choices
  }

  static func presetDetail(_ preset: String) -> String? {
    switch preset {
    case "crisp": return "恢复各场景的默认力度和波形"
    case "gentle": return "所有场景与实时触觉整体调轻一档"
    case "off": return "关闭场景和手势触觉，保留首页总开关状态"
    case "custom": return "已在「按场景微调」中修改过力度、波形或实时触觉"
    default: return nil
    }
  }

  static func makeTables(
    for preset: String
  ) -> (styles: [String: String], waveforms: [String: String], realtime: [String: String]) {
    let scenes = TiebaHapticsCatalog.scenes
    switch preset {
    case "crisp":
      return ([:], [:], [:])
    case "gentle":
      return (
        Dictionary(uniqueKeysWithValues: scenes.map { ($0.scene, "light") }),
        [:],
        Dictionary(uniqueKeysWithValues: TiebaHapticsCatalog.realtimeEffects.map { ($0.id, "light") })
      )
    case "off":
      return (
        Dictionary(uniqueKeysWithValues: scenes.map { ($0.scene, "off") }),
        [:],
        Dictionary(uniqueKeysWithValues: TiebaHapticsCatalog.realtimeEffects.map { ($0.id, "off") })
      )
    default:
      return ([:], [:], [:])
    }
  }
}

// MARK: - 顶层：预设方案

final class TiebaHapticsSettingsViewController: TiebaSettingsPageController {
  override var settingsScreenTitle: String? { "触觉反馈" }

  private var prefToken: TiebaPreferenceObservation?
  private var showsCustomPresetOption = false
  private var isApplyingPreset = false
  private var presetGroup: TiebaSettingsChoiceGroupView?
  private var sceneLink: TiebaSettingsLinkRow?

  override func viewDidLoad() {
    super.viewDidLoad()
    prefToken = TiebaPreferenceChange.observe(keys: TiebaHapticsCatalog.preferenceKeys) {
      [weak self] in
      guard let self, !self.isApplyingPreset else { return }
      self.refreshDisplayedValues()
    }
  }

  override func makeSettingsContent() -> [UIView] {
    presetGroup = nil
    let preset = TiebaHapticsCatalog.currentPreset()
    let showsCustom = preset == "custom"
    showsCustomPresetOption = showsCustom
    let options = TiebaHapticsCatalog.presetOptions(showsCustom: showsCustom).map { item in
      TiebaSettingsChoiceGroupView.Option(
        value: item.value,
        title: item.label,
        detail: TiebaHapticsCatalog.presetDetail(item.value)
      )
    }
    let group = TiebaSettingsChoiceGroupView(
      options: options, selectedValue: preset, fieldTitle: "触觉风格")
    group.onSelect = { [weak self] value in self?.applyPreset(value) }
    presetGroup = group

    let presetCard = TiebaSettingsCardView(rows: [group])
    let presetSection = makeSettingsSection(
      title: "预设方案",
      footer: "切换预设会覆盖已有的微调。关闭设置首页的触觉反馈后，预设和微调都会停用。",
      card: presetCard
    )

    let link = TiebaSettingsLinkRow()
    link.configure(
      title: "按场景微调",
      detail: "逐场景调整力度与波形、实时触觉档位",
      showsChevron: true
    )
    sceneLink = link
    group.setRowEnabled(TiebaHapticsCatalog.enabled)
    link.setRowEnabled(TiebaHapticsCatalog.enabled)
    link.onTap = { [weak self] in
      self?.pushLocal(TiebaHapticsSceneSettingsViewController())
    }
    let advancedSection = makeSettingsSection(
      title: "高级",
      footer: nil,
      card: TiebaSettingsCardView(rows: [link])
    )
    return [presetSection, advancedSection]
  }

  private func refreshDisplayedValues() {
    presetGroup?.setRowEnabled(TiebaHapticsCatalog.enabled)
    sceneLink?.setRowEnabled(TiebaHapticsCatalog.enabled)
    let preset = TiebaHapticsCatalog.currentPreset()
    if (preset == "custom") != showsCustomPresetOption {
      reloadSettingsContent(preservingOffset: true)
    } else {
      presetGroup?.setSelected(preset, animated: true)
    }
  }

  private func applyPreset(_ preset: String) {
    guard TiebaHapticsCatalog.enabled else { return }
    guard ["crisp", "gentle", "off"].contains(preset) else { return }
    let tables = TiebaHapticsCatalog.makeTables(for: preset)
    isApplyingPreset = true
    // 三张表都要写：不能短路（&& 会在第一处失败后跳过其余写入）。
    let styles = TiebaHapticsCatalog.write("hapticsSceneStyles", tables.styles)
    let realtime = TiebaHapticsCatalog.write("hapticsRealtimeStyles", tables.realtime)
    let waveforms = TiebaHapticsCatalog.write("hapticsWaveforms", tables.waveforms)
    isApplyingPreset = false
    guard styles, realtime, waveforms else {
      reportWriteFailure()
      refreshDisplayedValues()
      return
    }
    reloadSettingsContent(preservingOffset: true)
    if preset != "off" { TiebaSceneHaptics.fire("toggle") }
  }
}

// MARK: - 二级：按场景微调

final class TiebaHapticsSceneSettingsViewController: TiebaSettingsPageController {
  override var settingsScreenTitle: String? { "按场景微调" }

  private var prefToken: TiebaPreferenceObservation?
  private var pickerRows: [String: TiebaSettingsPickerRow] = [:]
  private var resetAction: TiebaSettingsActionRow?

  override func viewDidLoad() {
    super.viewDidLoad()
    prefToken = TiebaPreferenceChange.observe(keys: TiebaHapticsCatalog.preferenceKeys) {
      [weak self] in
      self?.refreshDisplayedValues()
    }
  }

  override func makeSettingsContent() -> [UIView] {
    pickerRows.removeAll()
    let styles = TiebaHapticsCatalog.overrides("hapticsSceneStyles")
    let waveforms = TiebaHapticsCatalog.overrides("hapticsWaveforms")
    let realtime = TiebaHapticsCatalog.overrides("hapticsRealtimeStyles")

    let actionSection = makeSettingsSection(
      title: "操作反馈",
      footer: "圆点越多，力度越强。力度关闭时暂停该场景的波形，重新开启后沿用原选择。",
      card: TiebaSettingsCardView(
        rows: sceneRows("action", styles: styles, waveforms: waveforms))
    )

    let signalSection = makeSettingsSection(
      title: "切换与结果通知",
      footer: nil,
      card: TiebaSettingsCardView(
        rows: sceneRows("signal", styles: styles, waveforms: waveforms))
    )

    let realtimeRows = TiebaHapticsCatalog.realtimeEffects.map { effect -> TiebaSettingsPickerRow in
      let id = "realtime:\(effect.id)"
      let value = TiebaHapticsCatalog.safe(
        realtime[effect.id], TiebaHapticsCatalog.realtimeLevels, fallback: "medium")
      let row = TiebaSettingsPickerRow()
      row.configure(
        id: id,
        title: effect.label,
        detail: "只在对应手势进行时生效，档位越高反馈越强",
        options: TiebaHapticsCatalog.realtimeLevels,
        selectedValue: value
      )
      row.onPick = { [weak self] picked in self?.handlePick(id, picked) }
      pickerRows[id] = row
      return row
    }
    let realtimeSection = makeSettingsSection(
      title: "实时触觉（手势跟随）",
      footer: "按档位调整对应手势的实时触觉：长按弹出大图与点赞蓄力。只在对应手势进行时生效；信息流滚动等高频场景刻意未加入。",
      card: TiebaSettingsCardView(rows: realtimeRows)
    )

    let resetRow = TiebaSettingsActionRow()
    resetRow.configure(title: "恢复默认", detail: nil, style: .destructive, showsChevron: false)
    resetRow.onTap = { [weak self] in self?.confirmReset() }
    let resetSection = makeSettingsSection(
      title: "重置",
      footer: "恢复默认会清除所有场景的自定义覆盖（不影响总开关「触觉反馈」）。",
      card: TiebaSettingsCardView(rows: [resetRow])
    )

    resetAction = resetRow
    updateDependencies(styles)
    return [actionSection, signalSection, realtimeSection, resetSection]
  }

  private func updateDependencies(_ styles: [String: String]) {
    let enabled = TiebaHapticsCatalog.enabled
    resetAction?.setRowEnabled(enabled)
    for (id, row) in pickerRows {
      let muted = id.hasPrefix("waveform:") && styles[String(id.dropFirst("waveform:".count))] == "off"
      row.setRowEnabled(enabled && !muted)
    }
  }

  private func sceneRows(
    _ group: String, styles: [String: String], waveforms: [String: String]
  ) -> [TiebaSettingsPickerRow] {
    TiebaHapticsCatalog.scenes.filter { $0.group == group }.flatMap { meta -> [TiebaSettingsPickerRow] in
      let strengthID = "strength:\(meta.scene)"
      let strength = TiebaSettingsPickerRow()
      strength.configure(
        id: strengthID,
        title: "\(meta.label) · 力度",
        detail: nil,
        options: TiebaHapticsCatalog.sceneStyles,
        selectedValue: TiebaHapticsCatalog.safe(
          styles[meta.scene], TiebaHapticsCatalog.sceneStyles)
      )
      strength.onPick = { [weak self] picked in self?.handlePick(strengthID, picked) }
      pickerRows[strengthID] = strength

      let waveformID = "waveform:\(meta.scene)"
      let waveform = TiebaSettingsPickerRow()
      waveform.configure(
        id: waveformID,
        title: "\(meta.label) · 波形",
        detail: nil,
        options: TiebaHapticsCatalog.waveforms,
        selectedValue: TiebaHapticsCatalog.safe(
          waveforms[meta.scene], TiebaHapticsCatalog.waveforms)
      )
      waveform.onPick = { [weak self] picked in self?.handlePick(waveformID, picked) }
      pickerRows[waveformID] = waveform
      return [strength, waveform]
    }
  }

  /// 覆盖表变更后就地回推全部选择器的选中档（清洗规则与 makeSettingsContent 共用
  /// overrides/safe）；本页行结构固定，不整表重建。
  private func refreshDisplayedValues() {
    let styles = TiebaHapticsCatalog.overrides("hapticsSceneStyles")
    let waveforms = TiebaHapticsCatalog.overrides("hapticsWaveforms")
    let realtime = TiebaHapticsCatalog.overrides("hapticsRealtimeStyles")
    updateDependencies(styles)
    for meta in TiebaHapticsCatalog.scenes {
      pickerRows["strength:\(meta.scene)"]?.setValue(
        TiebaHapticsCatalog.safe(styles[meta.scene], TiebaHapticsCatalog.sceneStyles))
      pickerRows["waveform:\(meta.scene)"]?.setValue(
        TiebaHapticsCatalog.safe(waveforms[meta.scene], TiebaHapticsCatalog.waveforms))
    }
    for effect in TiebaHapticsCatalog.realtimeEffects {
      pickerRows["realtime:\(effect.id)"]?.setValue(
        TiebaHapticsCatalog.safe(
          realtime[effect.id], TiebaHapticsCatalog.realtimeLevels, fallback: "medium"))
    }
  }

  private func handlePick(_ id: String, _ value: String) {
    guard TiebaHapticsCatalog.enabled else { return }
    let separator = id.firstIndex(of: ":")
    let prefix = separator.map { String(id[id.startIndex..<$0]) } ?? id
    let key = separator.map { String(id[id.index(after: $0)...]) } ?? ""
    switch prefix {
    case "strength":
      guard TiebaHapticsCatalog.scenes.contains(where: { $0.scene == key }),
        TiebaHapticsCatalog.sceneStyles.contains(where: { $0.value == value })
      else { return }
      var table = TiebaHapticsCatalog.overrides("hapticsSceneStyles")
      // 「跟随默认」= 删键，表保持最小（与旧实现一致）。
      if value == "default" { table.removeValue(forKey: key) } else { table[key] = value }
      guard TiebaHapticsCatalog.write("hapticsSceneStyles", table) else {
        reportWriteFailure()
        return
      }
    case "waveform":
      guard TiebaHapticsCatalog.overrides("hapticsSceneStyles")[key] != "off" else { return }
      guard TiebaHapticsCatalog.scenes.contains(where: { $0.scene == key }),
        TiebaHapticsCatalog.waveforms.contains(where: { $0.value == value })
      else { return }
      var table = TiebaHapticsCatalog.overrides("hapticsWaveforms")
      if value == "default" { table.removeValue(forKey: key) } else { table[key] = value }
      guard TiebaHapticsCatalog.write("hapticsWaveforms", table) else {
        reportWriteFailure()
        return
      }
    case "realtime":
      guard TiebaHapticsCatalog.realtimeEffects.contains(where: { $0.id == key }),
        TiebaHapticsCatalog.realtimeLevels.contains(where: { $0.value == value })
      else { return }
      var table = TiebaHapticsCatalog.overrides("hapticsRealtimeStyles")
      // 「适中」= 默认档：删键保持「清脆 = 三表全空」的预设识别语义。
      if value == "medium" { table.removeValue(forKey: key) } else { table[key] = value }
      guard TiebaHapticsCatalog.write("hapticsRealtimeStyles", table) else {
        reportWriteFailure()
        return
      }
    default:
      return
    }
    // 写入成功才回推选中值 + 回放试听（写失败时选择器保持旧档）。
    pickerRows[id]?.setValue(value)
    if prefix == "realtime" {
      TiebaSceneHaptics.fire("toggle")
    } else {
      TiebaSceneHaptics.fire(key)
    }
  }

  private func confirmReset() {
    presentSettingsConfirm(
      title: "恢复默认触觉设置",
      message: "将清除所有场景的自定义力度与波形覆盖，恢复为内置默认（不影响总开关「触觉反馈」）。",
      confirmLabel: "恢复默认",
      destructive: true
    ) { [weak self] in
      self?.resetAll()
    }
  }

  private func resetAll() {
    guard TiebaHapticsCatalog.enabled else { return }
    // 三张表都要写：不能短路（&& 会在第一处失败后跳过其余写入）。
    let styles = TiebaPreferences.set("hapticsSceneStyles", string: "{}")
    let realtime = TiebaPreferences.set("hapticsRealtimeStyles", string: "{}")
    let waveforms = TiebaPreferences.set("hapticsWaveforms", string: "{}")
    guard styles, realtime, waveforms else {
      reportWriteFailure()
      return
    }
    TiebaSceneHaptics.fire("action-success")
    TiebaToast.show("已恢复默认触觉设置", success: true)
    reloadSettingsContent(preservingOffset: true)
  }
}
