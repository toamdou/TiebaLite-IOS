// TiebaHapticsSettingsViewController —— 振动设置（旧实现）
//
// [2026-10 审查 P1] 22 行平铺 → 顶层只留「预设方案」+「按场景微调」二级页。
// 理由（style.txt 183-192 设置与表单）：设置项一屏 22 行选择器等于把"可调参数"
// 当成了"主界面"；多数用户只需要"清脆 / 克制 / 关闭"三档之一，逐场景微调是少数
// 需求，收进二级页。数据结构/白名单清洗与写盘逻辑一字未改（逐场景两档：力度、
// 波形 + 实时触觉档），只是换了呈现层级。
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
    ("default", "跟随默认"), ("off", "关闭"), ("light", "轻"), ("medium", "中"), ("heavy", "强"),
  ]
  static let waveforms: [(value: String, label: String)] = [
    ("default", "内置波形"), ("single", "单次"), ("double", "双脉冲"), ("rising", "渐强三连"), ("soft", "轻柔"),
  ]
  static let realtimeLevels: [(value: String, label: String)] = [
    ("off", "关闭"), ("light", "轻"), ("medium", "适中"), ("strong", "强"),
  ]
  static let realtimeEffects: [(id: String, label: String)] = [
    ("imageLiftPop", "长按弹出大图"), ("likeCharge", "点赞蓄力"),
  ]

  /// 三张覆盖表的键（在屏时被别处改写要即时回推）。
  static let preferenceKeys = ["hapticsSceneStyles", "hapticsWaveforms", "hapticsRealtimeStyles"]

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
}

// MARK: - 顶层：预设方案

final class TiebaHapticsSettingsViewController: TiebaFormPageController {
  /// 偏好订阅句柄：TiebaPreferenceObservation 释放即自动注销（RAII），
  /// 页面不再在 deinit 里手写 removeObserver。
  private var prefToken: TiebaPreferenceObservation?
  /// 当前表单的「自定义」选项是否存在：pref 回调按需 reload 才能同步增删选项。
  private var showsCustomPresetOption = false


  override func viewDidLoad() {
    super.viewDidLoad()
    additionalSafeAreaInsets.bottom = 16
    prefToken = TiebaPreferenceChange.observe(keys: TiebaHapticsCatalog.preferenceKeys) {
      [weak self] in
      self?.refreshDisplayedValues()
    }
  }

  private func refreshDisplayedValues() {
    let preset = currentPreset()
    if (preset == "custom") != showsCustomPresetOption {
      reload()
    } else {
      form.setValue(id: "hapticPreset", value: preset)
    }
  }

  // MARK: - 预设

  /// 预设识别：三表全空 = 清脆（全用系统内置 AHAP）；全 off = 关闭；
  /// 全 light = 克制；其余（用户动过某一项）= 自定义。
  private func currentPreset() -> String {
    let styles = TiebaHapticsCatalog.overrides("hapticsSceneStyles")
    let waveforms = TiebaHapticsCatalog.overrides("hapticsWaveforms")
    let realtime = TiebaHapticsCatalog.overrides("hapticsRealtimeStyles")
    if styles.isEmpty, waveforms.isEmpty, realtime.isEmpty { return "crisp" }
    let scenes = TiebaHapticsCatalog.scenes
    func allScenes(_ value: String) -> Bool {
      scenes.allSatisfy { styles[$0.scene] == value }
    }
    // 只有三张覆盖表都完整落在同一档才算预设：漏判波形/实时触觉会把
    // 「自定义」误显示成预设，预设菜单里也就不会再出现「自定义」档。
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

  private func presetOptions(showsCustom: Bool) -> [TiebaFormOption] {
    var choices: [(value: String, label: String)] = [
      ("crisp", "清脆（系统内置触觉）"),
      ("gentle", "克制（整体轻一档）"),
      ("off", "关闭（场景静音，不影响总开关）"),
    ]
    if showsCustom {
      choices.append(("custom", "自定义（已按场景微调）"))
    }
    return options(choices)
  }

  private func makeTables(for preset: String) -> (styles: [String: String], waveforms: [String: String], realtime: [String: String]) {
    let scenes = TiebaHapticsCatalog.scenes
    switch preset {
    case "crisp":
      // 「跟随默认」= 删键，表保持最小（与旧实现一致）。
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

  private func applyPreset(_ preset: String) {
    guard ["crisp", "gentle", "off"].contains(preset) else { return }
    let tables = makeTables(for: preset)
    // 三张表都要写：不能短路（&& 会在第一处失败后跳过其余写入）。
    let styles = TiebaHapticsCatalog.write("hapticsSceneStyles", tables.styles)
    let realtime = TiebaHapticsCatalog.write("hapticsRealtimeStyles", tables.realtime)
    let waveforms = TiebaHapticsCatalog.write("hapticsWaveforms", tables.waveforms)
    guard styles, realtime, waveforms else {
      reportWriteFailure()
      return
    }
    // 预设菜单选项随 currentPreset 增删「自定义」档，必须重刷 sections 才能更新菜单。
    reload()
    if preset != "off" { TiebaSceneHaptics.fire("toggle") }
  }

  // MARK: - 页面

  override func makeSections(dark: Bool) -> [TiebaFormSection] {
    let preset = currentPreset()
    let showsCustom = preset == "custom"
    showsCustomPresetOption = showsCustom
    return [
      TiebaFormSection(
        title: "预设方案",
        footer: "「清脆」恢复系统内置触觉；「克制」把所有场景、实时触觉整体调轻一档；「关闭」只静音场景覆盖，总开关「振动反馈」仍在设置首页。选择后立即回放一次以便试听。",
        rows: [
          pickerRow(
            "hapticPreset", "触觉风格",
            icon: "iphone.radiowaves.left.and.right",
            value: preset,
            options: presetOptions(showsCustom: showsCustom),
            subtitle: "选择后立即回放一次试听；「关闭」只静音场景覆盖，不动总开关"
          )
        ]
      ),
      TiebaFormSection(
        title: "高级",
        rows: [
          TiebaFormRow(
            id: "openSceneDetail",
            kind: .link,
            title: "按场景微调",
            subtitle: "逐场景调整力度与波形、实时触觉档位",
            icon: "slider.horizontal.3"
          )
        ]
      ),
    ]
  }

  private func pickerRow(
    _ id: String, _ title: String, icon: String? = nil, value: String,
    options: [TiebaFormOption], subtitle: String? = nil
  ) -> TiebaFormRow {
    TiebaFormRow(
      id: id, kind: .picker, title: title, subtitle: subtitle, icon: icon,
      value: value, options: options)
  }

  override func handle(_ event: TiebaFormEvent) {
    switch event {
    case .pick(let id, let value):
      if id == "hapticPreset" { applyPreset(value) }
    case .press(let id):
      if id == "openSceneDetail" {
        push(TiebaHapticsSceneSettingsViewController())
      }
    default:
      break
    }
  }

  /// 压栈二级页：设置页群都在同一个导航栈里（宿主由路由注入），直接 push 即可；
  /// 万一将来以模态方式呈现（栈为空），包一层导航控制器保证有返回入口。
  private func push(_ detail: UIViewController) {
    if let nav = navigationController {
      nav.pushViewController(detail, animated: true)
    } else {
      present(UINavigationController(rootViewController: detail), animated: true)
    }
  }
}

// MARK: - 二级：按场景微调（原 22 行平铺内容）

final class TiebaHapticsSceneSettingsViewController: TiebaFormPageController {
  /// 偏好订阅句柄：TiebaPreferenceObservation 释放即自动注销（RAII）。
  private var prefToken: TiebaPreferenceObservation?

  override func viewDidLoad() {
    super.viewDidLoad()
    title = "按场景微调"
    navigationItem.largeTitleDisplayMode = .never
    additionalSafeAreaInsets.bottom = 16
    prefToken = TiebaPreferenceChange.observe(keys: TiebaHapticsCatalog.preferenceKeys) {
      [weak self] in
      self?.refreshDisplayedValues()
    }
  }

  /// 覆盖表变更后就地回推全部选择器的选中档（清洗规则与 makeSections 共用
  /// overrides/safe，不维护第二份读法）；本页行结构固定，不整表重建。
  private func refreshDisplayedValues() {
    let styles = TiebaHapticsCatalog.overrides("hapticsSceneStyles")
    let waveforms = TiebaHapticsCatalog.overrides("hapticsWaveforms")
    let realtime = TiebaHapticsCatalog.overrides("hapticsRealtimeStyles")
    for meta in TiebaHapticsCatalog.scenes {
      form.setValue(
        id: "strength:\(meta.scene)",
        value: TiebaHapticsCatalog.safe(styles[meta.scene], TiebaHapticsCatalog.sceneStyles))
      form.setValue(
        id: "waveform:\(meta.scene)",
        value: TiebaHapticsCatalog.safe(waveforms[meta.scene], TiebaHapticsCatalog.waveforms))
    }
    for effect in TiebaHapticsCatalog.realtimeEffects {
      form.setValue(
        id: "realtime:\(effect.id)",
        value: TiebaHapticsCatalog.safe(
          realtime[effect.id], TiebaHapticsCatalog.realtimeLevels, fallback: "medium"))
    }
  }

  private func pickerRow(
    _ id: String, _ title: String, icon: String? = nil, value: String,
    options: [(value: String, label: String)], subtitle: String? = nil
  ) -> TiebaFormRow {
    TiebaFormRow(
      id: id,
      kind: .picker,
      title: title,
      subtitle: subtitle,
      icon: icon,
      value: value,
      options: self.options(options)
    )
  }

  private func sceneRows(
    _ group: String, styles: [String: String], waveforms: [String: String]
  ) -> [TiebaFormRow] {
    TiebaHapticsCatalog.scenes.filter { $0.group == group }.flatMap { meta -> [TiebaFormRow] in
      [
        pickerRow(
          "strength:\(meta.scene)", "\(meta.label) · 力度",
          value: TiebaHapticsCatalog.safe(styles[meta.scene], TiebaHapticsCatalog.sceneStyles),
          options: TiebaHapticsCatalog.sceneStyles,
          subtitle: "「跟随默认」用内置 AHAP；「关闭」静音该场景；轻/中/强为整体浓淡缩放"),
        pickerRow(
          "waveform:\(meta.scene)", "\(meta.label) · 波形",
          value: TiebaHapticsCatalog.safe(waveforms[meta.scene], TiebaHapticsCatalog.waveforms),
          options: TiebaHapticsCatalog.waveforms,
          subtitle: "改变触觉节奏，与力度档位叠加生效"),
      ]
    }
  }

  override func makeSections(dark: Bool) -> [TiebaFormSection] {
    let styles = TiebaHapticsCatalog.overrides("hapticsSceneStyles")
    let waveforms = TiebaHapticsCatalog.overrides("hapticsWaveforms")
    let realtime = TiebaHapticsCatalog.overrides("hapticsRealtimeStyles")

    return [
      TiebaFormSection(
        title: "操作反馈",
        footer: "力度：「跟随默认」使用应用内置 AHAP 模式；「关闭」静音该场景；轻/中/强为整体浓淡缩放。波形：改变触觉节奏（内置波形/单次/双脉冲/渐强三连/轻柔），与力度叠加生效。选择后立即回放一次以便试听。",
        rows: sceneRows("action", styles: styles, waveforms: waveforms)
      ),
      TiebaFormSection(
        title: "切换与结果通知",
        rows: sceneRows("signal", styles: styles, waveforms: waveforms)
      ),
      TiebaFormSection(
        title: "实时触觉（手势跟随）",
        footer: "按档位调整对应手势的实时触觉：长按弹出大图与点赞蓄力。只在对应手势进行时生效；信息流滚动等高频场景刻意未加入。",
        rows: TiebaHapticsCatalog.realtimeEffects.map { effect in
          pickerRow(
            "realtime:\(effect.id)", effect.label,
            value: TiebaHapticsCatalog.safe(
              realtime[effect.id], TiebaHapticsCatalog.realtimeLevels, fallback: "medium"),
            options: TiebaHapticsCatalog.realtimeLevels,
            subtitle: "只在对应手势进行时生效，档位越高反馈越强")
        }
      ),
      TiebaFormSection(
        footer: "恢复默认会清除所有场景的自定义覆盖（不影响总开关「振动反馈」）。",
        rows: [
          TiebaFormRow(
            id: "resetAll",
            kind: .confirm,
            title: "恢复默认",
            icon: "arrow.counterclockwise",
            destructive: true,
            confirmTitle: "恢复默认触觉设置",
            confirmMessage: "将清除所有场景的自定义力度与波形覆盖，恢复为内置默认（不影响总开关「振动反馈」）。",
            confirmLabel: "恢复默认"
          )
        ]
      ),
    ]
  }

  // MARK: - 动作

  override func handle(_ event: TiebaFormEvent) {
    switch event {
    case .pick(let id, let value):
      handlePick(id, value)
    case .confirm(let id):
      if id == "resetAll" { resetAll() }
    default:
      break
    }
  }

  private func handlePick(_ id: String, _ value: String) {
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
      guard TiebaHapticsCatalog.write("hapticsSceneStyles", table) else { reportWriteFailure(); return }
    case "waveform":
      guard TiebaHapticsCatalog.scenes.contains(where: { $0.scene == key }),
        TiebaHapticsCatalog.waveforms.contains(where: { $0.value == value })
      else { return }
      var table = TiebaHapticsCatalog.overrides("hapticsWaveforms")
      if value == "default" { table.removeValue(forKey: key) } else { table[key] = value }
      guard TiebaHapticsCatalog.write("hapticsWaveforms", table) else { reportWriteFailure(); return }
    case "realtime":
      guard TiebaHapticsCatalog.realtimeEffects.contains(where: { $0.id == key }),
        TiebaHapticsCatalog.realtimeLevels.contains(where: { $0.value == value })
      else { return }
      var table = TiebaHapticsCatalog.overrides("hapticsRealtimeStyles")
      // 「适中」= 默认档：删键保持「清脆 = 三表全空」的预设识别语义。
      if value == "medium" { table.removeValue(forKey: key) } else { table[key] = value }
      guard TiebaHapticsCatalog.write("hapticsRealtimeStyles", table) else { reportWriteFailure(); return }
    default:
      return
    }
    // 写入成功才回推选中值 + 回放试听（写失败时选择器保持旧档）。
    form.setValue(id: id, value: value)
    if prefix == "realtime" {
      TiebaSceneHaptics.fire("toggle")
    } else {
      TiebaSceneHaptics.fire(key)
    }
  }

  private func resetAll() {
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
    reload()
  }
}
