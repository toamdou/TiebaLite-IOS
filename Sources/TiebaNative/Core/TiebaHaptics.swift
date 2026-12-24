// 触觉引擎 + 场景映射表——直接吃 AHAP（Apple Haptic Audio Pattern）字典。
//
// 场景表就是 AHAP 字典，经 CHHapticPattern(dictionary:) 原生解析。旧版有一层
// "事件/参数曲线中间表示"把表逐条重建成 CHHapticEvent——那是旧跨层实现的产物
//（表在旧实现侧，跨层要编解码），该实现已删除，转译层随之删除。
//
// 线程：所有操作收束到主线程（CHHapticEngine / UIFeedbackGenerator 都该在主线程用）。
// 状态类型 TiebaHapticState 标了 @MainActor：主线程纪律由编译器守，不需要锁，
// 也不再靠 nonisolated(unsafe) 的口头约定。
//
// 总开关（偏好 hapticFeedback）的真相源在本文件：TiebaHaptics.isEnabled /
// setEnabled(_:)。TiebaChrome 的 chrome 按压只是转发（含它的临时静音窗口），
// 全 App 不再有第二份 enabled 状态。
import CoreHaptics
import Foundation
import UIKit

/// 场景条目：与旧实现场景表的条目结构同构。impact/selection/notification
/// 目前没有场景在用（11 个场景全是 pattern），但契约里有这几个分支，保留实现
/// ——将来加"任务成功用系统 success 通知"这类场景时无需再动引擎层。
enum TiebaHapticSceneEntry {
  case pattern(TiebaHapticPattern)
  case impact(String)
  case selection
  case notification(String)
}

/// AHAP 字典构造。时间参数仍按**毫秒**书写（与旧实现契约一致），进字典时 /1000
/// 转秒；强度/锋利度就是 AHAP 参数原值，不再经中间表示。
///
/// 两级结构：`event(...)` 出**事件本体**（EventType/Time/EventParameters），
/// `pattern(...)` 把一串本体包成 `{Event: 本体}` 定义并加上 Version，成为整条
/// pattern——即 TiebaHapticSceneEntry.pattern 持有的那个字典。
private enum Ahap {
  /// 瞬态（t）**事件本体**：即时的单点触觉。
  static func transient(at timeMs: Double, intensity: Double, sharpness: Double) -> [CHHapticPattern.Key: Any] {
    event(.hapticTransient, at: timeMs, durationMs: 0, intensity: intensity, sharpness: sharpness)
  }

  /// 连续段（c）**事件本体**：有持续时间的纹理。
  static func continuous(
    at timeMs: Double,
    durationMs: Double,
    intensity: Double,
    sharpness: Double
  ) -> [CHHapticPattern.Key: Any] {
    event(.hapticContinuous, at: timeMs, durationMs: durationMs, intensity: intensity, sharpness: sharpness)
  }

  /// 一整条 pattern（AHAP 顶层：Version + Pattern）。
  ///
  /// ⚠️ Pattern 数组的元素必须是**事件定义** `{Event: 事件本体}`（CHHapticPatternKey
  /// Event 文档："Indicates the beginning of a haptic event definition"）。直接放
  /// 事件本体，CHHapticPattern(dictionary:) 抛 -4814 InvalidPatternDictionary，
  /// 而 playPattern 把错误吞掉 ⇒ **整张场景表静默失效、全 App 一处都不振**
  /// （2026-09-17 实测确证；旧实现走 tickle 的类型化 events 接口，原生改手写
  /// AHAP 字典时丢了这层包装，属迁移期丢的能力）。
  static func pattern(_ events: [[CHHapticPattern.Key: Any]]) -> [CHHapticPattern.Key: Any] {
    [.version: 1.0, .pattern: events.map { body in [CHHapticPattern.Key.event: body] }]
  }

  private static func event(
    _ type: CHHapticEvent.EventType,
    at timeMs: Double,
    durationMs: Double,
    intensity: Double,
    sharpness: Double
  ) -> [CHHapticPattern.Key: Any] {
    var definition: [CHHapticPattern.Key: Any] = [
      .eventType: type.rawValue,
      .time: timeMs / 1000,
      .eventParameters: [
        parameter(.hapticIntensity, intensity),
        parameter(.hapticSharpness, sharpness),
      ],
    ]
    // 只给连续段写时长（瞬态忽略 EventDuration）。
    if type == .hapticContinuous { definition[.eventDuration] = durationMs / 1000 }
    return definition
  }

  private static func parameter(
    _ id: CHHapticEvent.ParameterID,
    _ value: Double
  ) -> [CHHapticPattern.Key: Any] {
    [.parameterID: id.rawValue, .parameterValue: value]
  }
}

/// 一条已算好指纹的 AHAP pattern：指纹只在建表/首次解析时算一次，播放路径不再
/// 每次 JSON 序列化整个字典。
struct TiebaHapticPattern {
  let ahap: [CHHapticPattern.Key: Any]
  let key: String

  init(_ ahap: [CHHapticPattern.Key: Any]) {
    self.ahap = ahap
    self.key = tiebaHapticPatternKey(ahap)
  }
}

/// 场景解析结果（带缓存后的 pattern 指纹）。
enum TiebaHapticResolvedScene {
  case pattern(TiebaHapticPattern)
  case impact(String)
  case selection
  case notification(String)
}

/// 弱引用宿主盒子（静态缓存 feedbackHostView 用；避免强持有窗口）。
final class TiebaWeakViewBox {
  weak var view: UIView?
}

/// pattern 指纹：AHAP 字典转 JSON 兼容形状（键取 rawValue，数组逐层递归）后
/// 按 key 排序序列化——同一 pattern 每次得到同一字符串。只用于缓存去重。
private func tiebaHapticPatternKey(_ ahap: [CHHapticPattern.Key: Any]) -> String {
  guard
    let data = try? JSONSerialization.data(
      withJSONObject: tiebaHapticJSONCompatible(ahap),
      options: [.sortedKeys]
    )
  else { return "" }
  return String(decoding: data, as: UTF8.self)
}

/// [CHHapticPattern.Key: Any] → JSONSerialization 能吃的形状（String 键 + 基础类型）。
private func tiebaHapticJSONCompatible(_ value: Any) -> Any {
  if let dictionary = value as? [CHHapticPattern.Key: Any] {
    var out: [String: Any] = [:]
    for (key, entry) in dictionary { out[key.rawValue] = tiebaHapticJSONCompatible(entry) }
    return out
  }
  if let array = value as? [Any] {
    return array.map(tiebaHapticJSONCompatible)
  }
  return value
}

/// 引擎与播放器状态。@MainActor：只允许主线程访问（所有入口经 onMain 收束，
/// 引擎自身的回调也经 onMain 回来），隔离由编译器守，不再靠 nonisolated(unsafe)
/// 的口头约定。
@MainActor
enum TiebaHapticState {
  /// 触觉总闸（偏好 hapticFeedback；启动与设置页经 TiebaHaptics.setEnabled 同步）。
  /// 真相源在引擎层：读方（TiebaSceneHaptics / chrome 按压）全走
  /// TiebaHaptics.isEnabled，chrome 文件不再持有一份 enabled。
  static var enabled = true
  static var engine: CHHapticEngine?
  /// pattern 播放器缓存（键=AHAP 字典的规范化序列化）：press 这类高频场景避免
  /// 每次重建 CHHapticPattern。播放器绑定在引擎上，引擎重建时必须清空
  /// （见 rebuildEngine）。
  static var patternPlayers: [String: CHHapticAdvancedPatternPlayer] = [:]
  static var continuousPlayers: [String: CHHapticAdvancedPatternPlayer] = [:]
  /// 连续播放器构造参数：引擎重建后按此恢复（旧实现同名机制，点赞蓄力跨前后台不丢）。
  static var continuousConfigs: [String: (intensity: Double, sharpness: Double)] = [:]
  /// 场景解析缓存（键 = scene|style|waveform）：缩放后的 AHAP 与指纹只算一次。
  static var resolvedSceneCache: [String: TiebaHapticResolvedScene] = [:]
  /// feedbackHostView 弱缓存 + 反馈生成器缓存（按 style/type 复用；宿主变化时重建）。
  static var feedbackHostBox = TiebaWeakViewBox()
  static var feedbackGeneratorsHostBox = TiebaWeakViewBox()
  static var impactGenerators: [String: UIImpactFeedbackGenerator] = [:]
  static var notificationGenerators: [String: UINotificationFeedbackGenerator] = [:]
  static var selectionGenerator: UISelectionFeedbackGenerator?
  /// 引擎异步重建调度状态（合并 warmUp / reset / stopped 的重复请求）。
  static var engineRebuildScheduled = false
  static var engineRebuildForce = false
  static var engineRebuildToken: UInt64 = 0
}

/// 触觉操作入口（日志与门控集中在这里，便于被 fireScene 复用）。
enum TiebaHaptics {
  // MARK: - 总开关（引擎层唯一真相源）

  /// 触觉总开关当前值（同步读：触觉是热路径，不做线程跳转）。
  /// @MainActor：状态本身在主线程域，读它的地方本来也都在主线程（fireScene 等
  /// 入口经 onMain 收束后的闭包体）。
  @MainActor static var isEnabled: Bool { TiebaHapticState.enabled }

  /// 设置总开关（偏好 hapticFeedback 下发；chrome 的临时静音窗口也走它）。
  /// 保持非隔离签名（设置页/启动段在非隔离上下文里调它），写入经 onMain 收在主线程。
  static func setEnabled(_ enabled: Bool) { onMain { TiebaHapticState.enabled = enabled } }

  // MARK: - 系统预设（Light/Medium/Heavy/Rigid/Soft 与 Success/Warning/Error）

  static func impact(style: String) {
    onMain {
      guard isEnabled else { return }
      performImpact(style: style)
    }
  }

  static func notify(type: String) {
    onMain {
      guard isEnabled else { return }
      performNotify(type: type)
    }
  }

  static func selection() {
    onMain {
      guard isEnabled else { return }
      performSelection()
    }
  }

  // MARK: - AHAP

  /// 直传一条 AHAP pattern（场景表之外的临时波形）。
  ///
  /// 标 `@MainActor` 而不是走 `onMain`：pattern 字典的值是 `Any`，不是 Sendable，
  /// 塞进 `@Sendable` 的主线程闭包就是"把非 Sendable 值送过隔离边界"——编译器会拦。
  /// 这里把契约写在签名上（调用方必须在主线程），而不是靠一次跳板绕过检查。
  @MainActor
  static func play(ahap: [CHHapticPattern.Key: Any]) {
    guard isEnabled else { return }
    playPattern(key: tiebaHapticPatternKey(ahap)) { ahap }
  }

  /// 场景触觉：style/waveform 是用户覆盖档位（null=默认）。映射表与解析
  /// 规则完整搬自旧实现的场景解析逻辑，参数不许"顺手优化"。
  static func fireScene(scene: String, style: String?, waveform: String?) {
    onMain {
      guard isEnabled else { return }
      guard let entry = resolveScene(scene: scene, style: style, waveform: waveform) else {
        return
      }
      switch entry {
      case .pattern(let pattern):
        playPattern(pattern)
      case .impact(let style):
        performImpact(style: style)
      case .selection:
        performSelection()
      case .notification(let type):
        performNotify(type: type)
      }
    }
  }

  /// 单次瞬态（强度/锋利度由调用方按偏好解析，见 TiebaSceneHaptics.playImageLift）。
  static func playTransient(intensity: Double, sharpness: Double) {
    onMain {
      guard isEnabled else { return }
      // 直接用数值构造指纹键，避免每次播放都对临时 AHAP 字典做 JSON 序列化。
      let key = "transient:\(Int((intensity * 1000).rounded())):\(Int((sharpness * 1000).rounded()))"
      playPattern(key: key) {
        Ahap.pattern([Ahap.transient(at: 0, intensity: intensity, sharpness: sharpness)])
      }
    }
  }


  // MARK: - 引擎生命周期

  /// 预热引擎（App 回前台 / 总开关打开时调用）。原生 observer 与旧实现的
  /// 生命周期回调都会调：已预热则直接返回——重复 rebuild 会停掉刚建好的引擎并清空播放器缓存。
  /// 预热不要求同步完成：派到下一拍主队列执行，避免启动/回前台时阻塞当前调用栈。
  static func warmUp() {
    onMain {
      guard TiebaHapticState.engine == nil else { return }
      scheduleEngineRebuild()
    }
  }

  /// 销毁引擎（App 进后台 / 总开关关闭时调用）：省电，且防止后台震动。
  static func shutdown() {
    onMain {
      destroyEngineNow()
    }
  }

  // MARK: - 连续播放器（实时手势跟随：点赞蓄力）

  static func createContinuousPlayer(
    playerId: String,
    initialIntensity: Double,
    initialSharpness: Double
  ) {
    onMain {
      // 与旧实现一致：创建不门控总开关，只落配置；引擎未就绪时等预热时恢复
      // （旧实现的 rtCreatePlayer 同样不门控，纪律是"stop 一定不门控、create/start
      // 不制造半空手势"）。
      TiebaHapticState.continuousConfigs[playerId] = (
        intensity: initialIntensity,
        sharpness: initialSharpness
      )
      createContinuousPlayerNow(
        playerId: playerId,
        intensity: initialIntensity,
        sharpness: initialSharpness
      )
    }
  }

  static func startContinuousPlayer(playerId: String) {
    onMain {
      guard isEnabled else { return }
      guard let player = TiebaHapticState.continuousPlayers[playerId] else { return }
      try? player.start(atTime: CHHapticTimeImmediate)
    }
  }

  static func stopContinuousPlayer(playerId: String) {
    onMain {
      guard let player = TiebaHapticState.continuousPlayers[playerId] else { return }
      try? player.stop(atTime: CHHapticTimeImmediate)
    }
  }

  // MARK: - 场景映射表（替旧实现的 HAPTICS_MAP）

  /// AHAP 字典的键类型不是 Sendable（值是 Any），但两张表**静态初始化时一次性
  /// 建好、此后只读**（没有任何注册/追加路径），与 TiebaRouteTable.entries 同一条
  /// 不变量——nonisolated(unsafe) 只声明"没有隔离保护"，不是可写共享状态。
  /// 全部为瞬态组合（仅 like/sheet-present/long-press 带连续段），无参数曲线
  /// （本仓纪律：需要瞬态与带曲线的连续段并存时分两次调用）。
  nonisolated(unsafe) private static let sceneTable: [String: TiebaHapticSceneEntry] = [
    // 清脆轻点（对应旧 Light 手感）
    "press": .pattern(TiebaHapticPattern(Ahap.pattern([Ahap.transient(at: 0, intensity: 0.7, sharpness: 0.6)]))),
    // 锋利小 click（selection 质感）
    "toggle": .pattern(TiebaHapticPattern(Ahap.pattern([Ahap.transient(at: 0, intensity: 0.5, sharpness: 1.0)]))),
    "segment": .pattern(TiebaHapticPattern(Ahap.pattern([Ahap.transient(at: 0, intensity: 0.55, sharpness: 0.85)]))),
    // 点赞 pop：重击 + 70ms 短嗡尾（情绪峰值，明显重于按压）
    "like": .pattern(TiebaHapticPattern(Ahap.pattern([
      Ahap.transient(at: 0, intensity: 1.0, sharpness: 0.8),
      Ahap.continuous(at: 0, durationMs: 70, intensity: 0.4, sharpness: 0.35),
    ]))),
    // 收藏：双击确认节奏
    "favorite": .pattern(TiebaHapticPattern(Ahap.pattern([
      Ahap.transient(at: 0, intensity: 0.7, sharpness: 0.45),
      Ahap.transient(at: 90, intensity: 1.0, sharpness: 0.35),
    ]))),
    // 浮层展开：柔和短纹理
    "sheet-present": .pattern(TiebaHapticPattern(Ahap.pattern([Ahap.continuous(at: 0, durationMs: 90, intensity: 0.3, sharpness: 0.25)]))),
    // 长按菜单开启：低锋利度软提示
    "long-press": .pattern(TiebaHapticPattern(Ahap.pattern([Ahap.continuous(at: 0, durationMs: 60, intensity: 0.3, sharpness: 0.2)]))),
    // 破坏性确认：沉闷重击两拍（警示节奏）
    "destructive": .pattern(TiebaHapticPattern(Ahap.pattern([
      Ahap.transient(at: 0, intensity: 1.0, sharpness: 0.25),
      Ahap.transient(at: 130, intensity: 1.0, sharpness: 0.2),
    ]))),
    // 成功：上行三连（渐强渐锐，积极收尾）
    "action-success": .pattern(TiebaHapticPattern(Ahap.pattern([
      Ahap.transient(at: 0, intensity: 0.55, sharpness: 0.5),
      Ahap.transient(at: 80, intensity: 0.75, sharpness: 0.75),
      Ahap.transient(at: 160, intensity: 1.0, sharpness: 1.0),
    ]))),
    // 警示：先锐后钝的双拍
    "action-warning": .pattern(TiebaHapticPattern(Ahap.pattern([
      Ahap.transient(at: 0, intensity: 0.9, sharpness: 0.9),
      Ahap.transient(at: 120, intensity: 0.9, sharpness: 0.3),
    ]))),
    // 失败：下行（重击落空感）
    "action-fail": .pattern(TiebaHapticPattern(Ahap.pattern([
      Ahap.transient(at: 0, intensity: 1.0, sharpness: 0.9),
      Ahap.transient(at: 110, intensity: 0.7, sharpness: 0.35),
    ]))),
  ]

  /// 波形预设（替旧实现的 WAVEFORM_PRESETS）：纯瞬态组合，替换内置波形后仍会被
  /// 力度档位缩放叠加（与内置波形走同一条缩放路径）。
  nonisolated(unsafe) private static let waveformTable: [String: TiebaHapticPattern] = [
    // 只振一下：单次清脆轻点（用户诉求「选择只震动一次」的通用解）
    "single": TiebaHapticPattern(Ahap.pattern([Ahap.transient(at: 0, intensity: 0.7, sharpness: 0.6)])),
    // 双脉冲：两下快而轻（确认节奏，比内置多拍模式收敛）
    "double": TiebaHapticPattern(Ahap.pattern([
      Ahap.transient(at: 0, intensity: 0.7, sharpness: 0.6),
      Ahap.transient(at: 90, intensity: 0.55, sharpness: 0.45),
    ])),
    // 渐强三连：上行渐锐（积极收尾，但比 action-success 内置轻）
    "rising": TiebaHapticPattern(Ahap.pattern([
      Ahap.transient(at: 0, intensity: 0.45, sharpness: 0.4),
      Ahap.transient(at: 80, intensity: 0.7, sharpness: 0.7),
      Ahap.transient(at: 160, intensity: 1.0, sharpness: 1.0),
    ])),
    // 轻柔：单次低强度柔冲击（不想被打扰的场合）
    "soft": TiebaHapticPattern(Ahap.pattern([Ahap.transient(at: 0, intensity: 0.3, sharpness: 0.25)])),
  ]

  /// 力度档位 → 全事件 intensity 缩放系数（上限钳在 1）。
  private static let styleScale: [String: Double] = ["light": 0.6, "medium": 0.8, "heavy": 1]

  /// 解析场景 → 最终条目；nil = 静音（用户选 off）。规则逐条对齐旧实现的
  /// 场景解析逻辑：
  ///   1. 波形覆盖只作用于 pattern，且先于力度缩放（波形替换 events，
  ///      力度再在当前 events 上叠加）。
  ///   2. default / 未知档位 / 旧档位 rigid·soft（对 AHAP 模式无意义）→ 内置
  ///      映射，但波形覆盖仍然生效；未知档位不做缩放。
  ///   3. off → 静音；其余档位按系数缩放 intensity。
  @MainActor
  private static func resolveScene(
    scene: String,
    style: String?,
    waveform: String?
  ) -> TiebaHapticResolvedScene? {
    let requestedStyle = style ?? "default"
    let requestedWaveform = waveform ?? "default"
    let cacheKey = "\(scene)|\(requestedStyle)|\(requestedWaveform)"
    if let cached = TiebaHapticState.resolvedSceneCache[cacheKey] {
      return cached
    }
    guard let base = sceneTable[scene] else { return nil }

    var wavePattern: TiebaHapticPattern?
    if case .pattern = base, let waveform, waveform != "default" {
      wavePattern = waveformTable[waveform]
    }

    let resolved: TiebaHapticResolvedScene?
    if requestedStyle == "default" || requestedStyle == "rigid" || requestedStyle == "soft" {
      if let wavePattern {
        resolved = .pattern(wavePattern)
      } else {
        resolved = makeResolvedScene(base)
      }
    } else if requestedStyle == "off" {
      resolved = nil
    } else if case .pattern(let basePattern) = base {
      let pattern = wavePattern ?? basePattern
      if let factor = styleScale[requestedStyle] {
        resolved = .pattern(TiebaHapticPattern(scalingIntensity(pattern.ahap, factor: factor)))
      } else {
        resolved = .pattern(pattern)
      }
    } else {
      resolved = makeResolvedScene(base)
    }
    if let resolved {
      TiebaHapticState.resolvedSceneCache[cacheKey] = resolved
    }
    return resolved
  }

  @MainActor
  private static func makeResolvedScene(_ entry: TiebaHapticSceneEntry) -> TiebaHapticResolvedScene {
    switch entry {
    case .pattern(let pattern):
      return .pattern(pattern)
    case .impact(let style):
      return .impact(style)
    case .selection:
      return .selection
    case .notification(let type):
      return .notification(type)
    }
  }

  /// 力度档位缩放：只动 intensity（sharpness 不变），下限 0.05/上限 1
  /// ——与旧实现的力度缩放规则逐字一致。值取 NSNumber 读法：表里写 0.7 或 1
  /// 都能命中（Double / Int 字面量都会自动转成 NSNumber）。
  private static func scalingIntensity(
    _ pattern: [CHHapticPattern.Key: Any],
    factor: Double
  ) -> [CHHapticPattern.Key: Any] {
    guard let definitions = pattern[.pattern] as? [[CHHapticPattern.Key: Any]] else { return pattern }
    var copy = pattern
    // 逐条拆 {Event: 本体} 定义、缩放再包回：包装丢了整条 pattern 就废（同样静默）。
    copy[.pattern] = definitions.map { definition -> [CHHapticPattern.Key: Any] in
      guard
        let body = definition[.event] as? [CHHapticPattern.Key: Any],
        let parameters = body[.eventParameters] as? [[CHHapticPattern.Key: Any]]
      else { return definition }
      var scaledBody = body
      scaledBody[.eventParameters] = parameters.map { parameter -> [CHHapticPattern.Key: Any] in
        guard
          (parameter[.parameterID] as? String) == CHHapticEvent.ParameterID.hapticIntensity.rawValue,
          let value = parameter[.parameterValue] as? NSNumber
        else { return parameter }
        var scaled = parameter
        scaled[.parameterValue] = max(0.05, min(1, value.doubleValue * factor))
        return scaled
      }
      return [CHHapticPattern.Key.event: scaledBody]
    }
    return copy
  }

  // MARK: - 引擎实现

  /// 创建并启动引擎（幂等：已有引擎先停重建，与旧实现的引擎重建
  /// 行为一致）。重建后 pattern 缓存清空、连续播放器按配置恢复。
  @MainActor
  private static func rebuildEngine() {
    let state = TiebaHapticState.self
    // 同步重建会作废已排队的异步重建。
    state.engineRebuildScheduled = false
    state.engineRebuildForce = false
    state.engineRebuildToken &+= 1
    state.engine?.stop(completionHandler: nil)
    state.engine = nil
    // 播放器绑定在旧引擎上：不清缓存会复用"死播放器"，start 静默失败
    // ——旧实现重建引擎时只恢复连续播放器、pattern 缓存留着，重启后场景触觉
    // 全哑；这里一并清掉（迁移时修掉的包内缺陷）。
    state.patternPlayers.removeAll()
    state.continuousPlayers.removeAll()
    guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else { return }
    guard let engine = try? CHHapticEngine() else { return }
    // 只播触觉、不播音频：降低触觉延迟（旧实现同设置）。
    engine.playsHapticsOnly = true
    // 系统打断/引擎复位后 CoreHaptics 要求显式重启：不重启则此后全静音，
    // 直到下次前后台切换（旧实现靠系统回调自恢复，保留该行为）。
    // 回调线程由系统决定：重建碰的是 @MainActor 状态，统一经 onMain 收束；
    // 走异步合并调度，避免在系统回调/主线程上同步重建引擎。
    engine.resetHandler = {
      onMain { TiebaHaptics.scheduleEngineRebuild(force: true) }
    }
    // 引擎被停机（音频打断/系统回收）时也重建：只挂 resetHandler 的话，
    // 停机后播放器 start 会静默失败，此后所有触觉一直哑到下次前后台。
    engine.stoppedHandler = { _ in
      onMain { TiebaHaptics.scheduleEngineRebuild(force: true) }
    }
    do {
      try engine.start()
    } catch {
      return
    }
    state.engine = engine
    // 连续播放器按配置恢复；枚举期间只读 configs，写入的是 continuousPlayers。
    for (playerId, config) in state.continuousConfigs {
      createContinuousPlayerNow(
        playerId: playerId,
        intensity: config.intensity,
        sharpness: config.sharpness
      )
    }
  }

  /// 合并后的异步重建：同一时刻最多排队一次；`force` 用于系统复位/停机回调
  /// （此时旧 engine 可能仍非 nil，但已不可用）。
  @MainActor
  private static func scheduleEngineRebuild(force: Bool = false) {
    let state = TiebaHapticState.self
    if !force, state.engine != nil { return }
    state.engineRebuildForce = state.engineRebuildForce || force
    guard !state.engineRebuildScheduled else { return }
    state.engineRebuildScheduled = true
    state.engineRebuildToken &+= 1
    let token = state.engineRebuildToken
    DispatchQueue.main.async {
      MainActor.assumeIsolated {
        let state = TiebaHapticState.self
        guard state.engineRebuildScheduled, state.engineRebuildToken == token else { return }
        state.engineRebuildScheduled = false
        let pendingForce = state.engineRebuildForce
        state.engineRebuildForce = false
        if pendingForce || state.engine == nil {
          TiebaHaptics.rebuildEngine()
        }
      }
    }
  }

  /// 销毁引擎与其上的全部播放器；continuousConfigs 保留（下次预热时恢复）。
  @MainActor
  private static func destroyEngineNow() {
    let state = TiebaHapticState.self
    state.engineRebuildScheduled = false
    state.engineRebuildForce = false
    state.engineRebuildToken &+= 1
    for player in state.patternPlayers.values {
      try? player.stop(atTime: CHHapticTimeImmediate)
    }
    for player in state.continuousPlayers.values {
      try? player.stop(atTime: CHHapticTimeImmediate)
    }
    state.engine?.stop(completionHandler: nil)
    state.engine = nil
    state.patternPlayers.removeAll()
    state.continuousPlayers.removeAll()
  }

  /// 播放一条已缓存指纹的 AHAP pattern。播放器按指纹缓存复用（press 这类高频场景）。
  @MainActor
  private static func playPattern(_ pattern: TiebaHapticPattern) {
    playPattern(key: pattern.key) { pattern.ahap }
  }

  /// 播放一条 AHAP pattern（按给定指纹缓存；只在缓存未命中时才构造/解析字典）。
  @MainActor
  private static func playPattern(key: String, makeAhap: () -> [CHHapticPattern.Key: Any]) {
    let state = TiebaHapticState.self
    // 懒建：预热（AppState active）与首个触觉之间存在竞态，引擎没起来时
    // 就地补建，避免"启动后第一次按压没振"（旧实现在引擎未初始化时静默丢弃）。
    // 仅冷启动首个触觉会走到这里；预热/系统复位路径已改为异步合并重建。
    if state.engine == nil {
      rebuildEngine()
    }
    guard let engine = state.engine else { return }

    if let cached = state.patternPlayers[key] {
      try? cached.start(atTime: CHHapticTimeImmediate)
      return
    }
    let ahap = makeAhap()
    guard let events = ahap[.pattern] as? [[CHHapticPattern.Key: Any]], !events.isEmpty else {
      return
    }
    do {
      let pattern = try CHHapticPattern(dictionary: ahap)
      let player = try engine.makeAdvancedPlayer(with: pattern)
      state.patternPlayers[key] = player
      try player.start(atTime: CHHapticTimeImmediate)
    } catch {
      // 触觉尽力而为：设备不支持/引擎异常时不影响 UI（旧实现同样是 catch + 忽略）。
    }
  }

  /// 建一个 30 秒连续底噪播放器（旧实现 duration: 30000——CoreHaptics 单位是秒，
  /// 即 8 小时余；点赞蓄力靠 stop 收尾，不靠时长自然结束）。
  @MainActor
  private static func createContinuousPlayerNow(
    playerId: String,
    intensity: Double,
    sharpness: Double
  ) {
    let state = TiebaHapticState.self
    guard let engine = state.engine else { return }
    if let existing = state.continuousPlayers[playerId] {
      try? existing.stop(atTime: CHHapticTimeImmediate)
      state.continuousPlayers.removeValue(forKey: playerId)
    }
    let event = CHHapticEvent(
      eventType: .hapticContinuous,
      parameters: [
        CHHapticEventParameter(parameterID: .hapticIntensity, value: Float(intensity)),
        CHHapticEventParameter(parameterID: .hapticSharpness, value: Float(sharpness)),
      ],
      relativeTime: 0,
      duration: 30000
    )
    do {
      let pattern = try CHHapticPattern(events: [event], parameters: [])
      state.continuousPlayers[playerId] = try engine.makeAdvancedPlayer(with: pattern)
    } catch {
      // 尽力而为（旧实现同：创建失败只打日志）。
    }
  }

  // MARK: - 系统预设实现（无门控/无线程跳转，调用方已完成）

  /// 反馈生成器的宿主 view：无 view 的 init 已标待废弃
  ///（UIFeedbackGenerator.h:21 / UIImpactFeedbackGenerator.h:38），替代形要求绑定
  /// 一个 view（iOS 17.5+）。取前台活跃场景的 keyWindow；无窗口（后台/启动中）没有可
  /// 归属的 UI 上下文，直接不发（<17.5 的经典 init 不需要 host，但门控照旧）。
  /// 弱缓存上次宿主，避免每次触觉都扫 connectedScenes。
  /// @MainActor 依据：入口全经 onMain 收束，恒在主线程（不再是"非隔离函数里
  /// assumeIsolated 假装主线程"）。
  @MainActor
  private static func currentFeedbackHostView() -> UIView? {
    let state = TiebaHapticState.self
    if let cached = state.feedbackHostBox.view,
       cached.window != nil,
       cached.window?.windowScene?.activationState == .foregroundActive {
      return cached
    }
    // 宿主已离屏/释放：一并清掉绑定在旧宿主上的反馈生成器，避免缓存继续持有旧窗口。
    state.feedbackHostBox.view = nil
    state.feedbackGeneratorsHostBox.view = nil
    state.impactGenerators.removeAll(keepingCapacity: true)
    state.notificationGenerators.removeAll(keepingCapacity: true)
    state.selectionGenerator = nil
    let host = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .first { $0.activationState == .foregroundActive }?
      .keyWindow
    state.feedbackHostBox.view = host
    return host
  }

  /// 反馈生成器绑定在 host 上；宿主窗口变化时整体清空缓存并重建。
  @MainActor
  private static func prepareFeedbackGeneratorsHost(_ host: UIView) {
    let state = TiebaHapticState.self
    guard state.feedbackGeneratorsHostBox.view !== host else { return }
    state.feedbackGeneratorsHostBox.view = host
    state.impactGenerators.removeAll(keepingCapacity: true)
    state.notificationGenerators.removeAll(keepingCapacity: true)
    state.selectionGenerator = nil
  }

  @MainActor
  private static func performImpact(style: String) {
    let feedbackStyle: UIImpactFeedbackGenerator.FeedbackStyle
    let key: String
    switch style {
    case "heavy": feedbackStyle = .heavy; key = "heavy"
    case "medium": feedbackStyle = .medium; key = "medium"
    case "rigid": feedbackStyle = .rigid; key = "rigid"
    case "soft": feedbackStyle = .soft; key = "soft"
    default: feedbackStyle = .light; key = "light"
    }
    guard let host = currentFeedbackHostView() else { return }
    prepareFeedbackGeneratorsHost(host)
    let state = TiebaHapticState.self
    let generator: UIImpactFeedbackGenerator
    if let cached = state.impactGenerators[key] {
      generator = cached
    } else {
      // iOS 17.5+ 绑 view；17.0–17.4 用经典 init(style:)（同样先 prepare 再触发）。
      if #available(iOS 17.5, *) {
        generator = UIImpactFeedbackGenerator(style: feedbackStyle, view: host)
      } else {
        generator = UIImpactFeedbackGenerator(style: feedbackStyle)
      }
      state.impactGenerators[key] = generator
    }
    generator.prepare()
    generator.impactOccurred()
  }

  @MainActor
  private static func performNotify(type: String) {
    let feedbackType: UINotificationFeedbackGenerator.FeedbackType
    switch type {
    case "success": feedbackType = .success
    case "warning": feedbackType = .warning
    case "error": feedbackType = .error
    default: return // 未知通知类型不反馈（枚举约束内不会发生）
    }
    guard let host = currentFeedbackHostView() else { return }
    prepareFeedbackGeneratorsHost(host)
    let state = TiebaHapticState.self
    let generator: UINotificationFeedbackGenerator
    if let cached = state.notificationGenerators[type] {
      generator = cached
    } else {
      // iOS 17.5+ 绑 view；17.0–17.4 用经典 init()（同样先 prepare 再触发）。
      if #available(iOS 17.5, *) {
        generator = UINotificationFeedbackGenerator(view: host)
      } else {
        generator = UINotificationFeedbackGenerator()
      }
      state.notificationGenerators[type] = generator
    }
    generator.prepare()
    generator.notificationOccurred(feedbackType)
  }

  @MainActor
  private static func performSelection() {
    guard let host = currentFeedbackHostView() else { return }
    prepareFeedbackGeneratorsHost(host)
    let state = TiebaHapticState.self
    let generator: UISelectionFeedbackGenerator
    if let cached = state.selectionGenerator {
      generator = cached
    } else {
      // iOS 17.5+ 绑 view；17.0–17.4 用经典 init()（同样先 prepare 再触发）。
      if #available(iOS 17.5, *) {
        generator = UISelectionFeedbackGenerator(view: host)
      } else {
        generator = UISelectionFeedbackGenerator()
      }
      state.selectionGenerator = generator
    }
    generator.prepare()
    generator.selectionChanged()
  }
}
