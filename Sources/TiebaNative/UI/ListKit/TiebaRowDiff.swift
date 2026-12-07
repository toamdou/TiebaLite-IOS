// TiebaLite — 行身份（TiebaRowDiff）
//
// 一行的身份 = **内容指纹**（fingerprint(of:)，与位置无关），不再是它在页里的下标。
// 两次发布之间「这一行是不是同一行」= 比一次 UInt64：列表据此走 diffable 增量更新
// （TiebaKindItem.identity），度量缓存（TiebaRowMetrics / TiebaRowStore / 页索引）也按
// 内容身份键控 —— 同身份 = 同渲染结果，复用安全。
//
// 2026-12 死代码清理：原文件的差量引擎（make / tailAppend / Change / Insertion / Update /
// selfCheck）生产调用点为 0 —— TiebaRowPageDriver.publish 自 2026-10-05 起只保留 isPrefix
// 判「纯追加」，不再白算整页差量；随删。本文件现在只负责：指纹算法 + 行条目 + 前缀判定。
//
// ── 判据：**整行**规范序列化，不是"渲染字段白名单" ──
//   TiebaRowPageDriver 是通用列表页共用的（feed / simple / post 三族，见 TiebaKindRowPage）。
//   曾经有一套只覆盖 **feed** 行渲染输入的字段白名单（TiebaRowFingerprint，已删除：生产调用
//   点为 0），它不能拿来这里用 —— message / userProfile / 搜索历史这类 simple 行的键名
//   （id / text / value / …）基本不在白名单里，那一页的每一行都会算出**同一个**指纹，
//   "有一行变了"于是会被误判成"只是追加"：页键不换 ⇒ 列表不重建 ⇒ 画面停在旧内容上。
//   可见行为被改坏，而且不报错。
//   所以这里对整行做**规范序列化**求哈希（判据与旧的"整页 NSDictionary 深比较"等价：
//   同样的"逐字段相同"），代价从"每行一次 ObjC 桥接递归比较"降到"每行一次纯算术混合"，
//   且旧行指纹可随 lastRows 缓存，不必每次重算（这是相对旧 isAppend 的真正便宜处）。
//
// ── 混合器 ──
//   本文件自带 Mixer（跨进程稳定混合：FNV-1a + splitmix64 收尾，字符串走 vendored
//   persistentHashValue），并叠自己的值域分隔 + 版本号。**不要**改用 String.hashValue /
//   Hasher（每进程随机种子，两次启动两个数）。
//
// ── 并发 ──
//   纯函数、无共享状态（只有 let 常量）⇒ nonisolated，主线程（发布路径）直接调用。

import Foundation
// [收敛] 原 import 上游 Support 模块 —— MergeLists / PersistentStringHash 已移入本模块
// （Sources/TiebaNative/Core/ 下），不再需要跨模块 import。

/// 行内容指纹 + 行身份（同一页内同内容行的唯一序号）。
public nonisolated enum TiebaRowDiff {

  // MARK: - 版本与值域

  /// 指纹算法版本：改键序规则 / 类型分档 / 混合方式都必须 +1。
  public static let version: UInt64 = 1

  /// 值域分隔：本文件的指纹与别的指纹（共用同一套 Mixer）切开，两家算法各自演进也不会撞。
  private static let domain: UInt64 = 0x5449_4542_4152_4F57  // "TIEBAROW"

  // MARK: - 混合器

  /// 64 位滚动混合器。纯算术（&^ / &*），**无 Hashable / Hasher / 随机种子**，
  /// 故跨进程、跨设备、跨架构（arm64 / x86_64）逐位一致。
  struct Mixer: Sendable {
    /// FNV-1a 64 的 offset basis。
    private var state: UInt64

    init(seed: UInt64 = 0xCBF2_9CE4_8422_2325) {
      state = seed
    }

    /// 混入一个字（键名域分隔与值都走这里）。
    @inline(__always)
    mutating func mix(_ value: UInt64) {
      state = (state ^ value) &* 0x0000_0100_0000_01B3 // FNV-1a 64 素数
    }

    /// 字符串：**必须**走 vendored `persistentHashValue`（跨进程稳定）。
    /// 它只保 56 位（127·h+b 且高 8 位被掩掉），比理想的 64 位哈希更易撞 —— 对"行身份"
    /// 够用：外面还叠了 FNV 一层 + 逐字段键名域分隔。
    @inline(__always)
    mutating func mix(_ text: String) {
      mix(text.persistentHashValue)
    }

    @inline(__always)
    mutating func mix(_ number: Int64) {
      mix(UInt64(bitPattern: number))
    }

    /// 浮点：按 IEEE-754 位型混（**不用 description** —— 那受 locale / 精度格式影响）。
    @inline(__always)
    mutating func mix(_ number: Double) {
      mix(number.bitPattern)
    }

    /// 收尾雪崩（splitmix64 的 finalizer 常量）。多项式乘法是线性的，不雪崩的话
    /// 高位差异传不到低位，截断/取模使用时会系统性撞。
    var value: UInt64 {
      var z = state
      z ^= z >> 33
      z = z &* 0xFF51_AFD7_ED55_8CCD
      z ^= z >> 33
      z = z &* 0xC4CE_B9FE_1A85_EC53
      z ^= z >> 33
      return z
    }
  }

  // MARK: - 行指纹

  /// 行字典 → 内容指纹（64 位、跨进程稳定、**与位置无关**）。
  ///
  /// 规范序列化：字典键按 UTF-8 字节序排序后逐项混（键名先混 = 域分隔），值按类型分档，
  /// 数组保序、字典递归。字符串一律走 vendored `Mixer.mix(String)` → `persistentHashValue`，
  /// **不用** `String.hashValue` / Hasher（每进程随机种子，两次启动两个数）。
  ///
  /// 与旧判据（`(row as NSDictionary).isEqual(to:)`）的对应：
  ///   - true ≡ 1、3 ≡ 3.0：NSNumber 只比值不比类型 ⇒ 同指纹（不凭空多出"变了"）；
  ///   - 缺键 ≠ NSNull、1 ≠ "1"、数组顺序敏感、字典键序不敏感 ⇒ 与旧判据一致。
  /// 唯一的方向性差异是哈希碰撞（不同内容同指纹 → 判成"没变"）：64 位下可忽略。
  public static func fingerprint(of row: [String: Any]) -> UInt64 {
    var mixer = Mixer()
    mixer.mix(domain)
    mixer.mix(version)
    // 字号世代（TiebaTypography.generation）：字号一变，**每一行**的指纹都变 ⇒
    // 全仓按「内容身份」键控的度量缓存（TiebaRowStore / TiebaSimpleRowMetrics /
    // 页索引）自动整体失配并重测。这是"字号改了但行族还停在旧档"那个坑的结构性
    // 解法：不逐个缓存去清（清漏一处就是静默旧档），而是让"字体变了"直接等于
    // "这一行是另一行内容"。世代只在字号真的变化时 +1，稳态下是常量，不影响
    // 跨页/跨屏复用命中率。
    mixer.mix(TiebaTypography.textGeneration)
    // 外观档世代（TiebaListAppearance.generation）：卡片 ↔ 扁平切换会改**每一行**的
    // 边距/圆角/底色 ⇒ 行几何全变，旧测量必须整体失配重测。与字号世代同一个槽位、
    // 同一条理由（见 TiebaListAppearance 文件头）：让"换档"直接等于"这是另一行内容"。
    mixer.mix(TiebaListAppearance.generation)
    mixValue(row, into: &mixer)
    return mixer.value
  }

  /// 值的类型档：同一次混入里当类型标签用（"1" 与 1 不能撞）。
  private enum Tag {
    static let absent: UInt64 = 1       // 键缺席（NSNull 另有一档）
    static let null: UInt64 = 2         // NSNull
    static let text: UInt64 = 3
    static let int: UInt64 = 4
    static let double: UInt64 = 5
    static let array: UInt64 = 6
    static let dictionary: UInt64 = 7
    static let other: UInt64 = 8
  }

  /// 字典：顺序无关的零分配交换混入。
  /// 每个 `(key, value)` 独立用局部 Mixer 计算并经 splitmix64 雪崩终混后，以可交换的
  /// `sum &+= h` 与 `xor ^= rotl(h, 13)` 汇总——完全独立于 Swift 字典迭代序，跨进程逐位稳定，
  /// 同时彻底消除每行嵌套字典的 `Array(dict.keys)` 堆分配与 O(K log K) UTF-8 排序。
  private static func mixDictionary(_ dict: [String: Any], into mixer: inout Mixer) {
    mixer.mix(Tag.dictionary)
    mixer.mix(UInt64(dict.count))
    var sum: UInt64 = 0
    var xor: UInt64 = 0
    for (key, value) in dict {
      var entryMixer = Mixer()
      entryMixer.mix(key)
      mixValue(value, into: &entryMixer)
      let h = entryMixer.value
      sum &+= h
      xor ^= (h << 13) | (h >> 51)
    }
    mixer.mix(sum)
    mixer.mix(xor)
  }

  private static func mixValue(_ value: Any?, into mixer: inout Mixer) {
    guard let value else {
      mixer.mix(Tag.absent)
      return
    }
    if value is NSNull {
      mixer.mix(Tag.null)
      return
    }
    if let text = value as? String {
      mixer.mix(Tag.text)
      mixer.mix(text)
      return
    }
    if let number = value as? NSNumber {
      // CFBoolean 也是 NSNumber：先按布尔判，落到 0/1 整数档（与旧 NSNumber 判据同语义）。
      if CFGetTypeID(number) == CFBooleanGetTypeID() {
        mixer.mix(Tag.int)
        mixer.mix(UInt64(number.boolValue ? 1 : 0))
        return
      }
      if !CFNumberIsFloatType(number) {
        mixer.mix(Tag.int)
        mixer.mix(number.int64Value)
        return
      }
      let double = number.doubleValue
      if double.isFinite, double == double.rounded(), abs(double) < 9.0e18 {
        mixer.mix(Tag.int)                 // 3.0 与 3 同档（同一个数在桥上整/浮表示不稳定）
        mixer.mix(Int64(double))
        return
      }
      mixer.mix(Tag.double)
      mixer.mix(double)
      return
    }
    if let array = value as? [Any] {
      mixer.mix(Tag.array)
      mixer.mix(UInt64(array.count))
      for element in array {
        mixValue(element, into: &mixer)
      }
      return
    }
    if let dict = value as? [String: Any] {
      mixDictionary(dict, into: &mixer)
      return
    }
    // 反序列化结果只可能是 String / NSNumber / NSNull / NSArray / NSDictionary，到不了这里。
    // 真出现也**不混 description**（可能含地址 / 时区，跨进程不稳定），只混类型名。
    mixer.mix(Tag.other)
    mixer.mix(String(describing: type(of: value)))
  }

  // MARK: - 行条目（带指纹的身份）

  /// 参与发布的每一行：行字典 + 预计算指纹 + 同指纹出现序号 + 它在本列表里的位置。
  ///
  /// 指纹只在 `entries(for:)` 里算一次（O(行数)），发布路径全程复用，不重复求哈希。
  public struct Entry {
    /// 行字典（与推给列表的是同一份）。
    public let row: [String: Any]
    /// 内容指纹，见 `fingerprint(of:)`。
    public let fingerprint: UInt64
    /// **同一列表内**指纹相同的行按出现顺序编号（0, 1, 2 …），只为让身份唯一：
    /// 完全相同的行是真实存在的（重复广告行 / 占位行 / 空行），diffable 的 identity
    /// 不能重复。它是"第几个同内容行"，不是下标 —— 整页平移或前插时同一行的序号不变。
    public let duplicateOrdinal: Int
    /// 本行在**它所属那次发布**里的位置。**不参与身份**（身份只看指纹 + 序号）。
    public let index: Int

    /// 身份：内容指纹 + 同指纹序号（与位置无关）。
    // [采用] 显式 Sendable：它成为 TiebaKindItem 的身份字段后要跨 diffable 传递；
    // public struct 没有隐式 Sendable 一致性（成员全是 UInt64/Int，本就可安全跨域）。
    public struct Identity: Hashable, Sendable {
      public let fingerprint: UInt64
      public let ordinal: Int
    }

    public var identity: Identity { Identity(fingerprint: fingerprint, ordinal: duplicateOrdinal) }
  }

  /// 给一页行字典算指纹（一次 O(行数)，含同指纹序号）。
  public static func entries(for rows: [[String: Any]]) -> [Entry] {
    var ordinals: [UInt64: Int] = [:]
    ordinals.reserveCapacity(rows.count)
    var result: [Entry] = []
    result.reserveCapacity(rows.count)
    for (index, row) in rows.enumerated() {
      let fingerprint = fingerprint(of: row)
      let ordinal = ordinals[fingerprint, default: 0]
      ordinals[fingerprint] = ordinal + 1
      result.append(Entry(row: row, fingerprint: fingerprint, duplicateOrdinal: ordinal, index: index))
    }
    return result
  }

  // MARK: - 行前缀判定

  /// 旧页是否逐行原样出现在新页开头（新页 = 旧页 + 尾部）= 驱动判"纯追加"的快速路径。
  ///
  /// 只比 `(指纹, 同指纹序号)`：一次 UInt64 比较，不做任何字典递归，第一处不同立即退
  /// （换数据 / 换排序在第 0 行就退）。属性是"前缀关系"而不是"整页相等"：新页可以在
  /// 旧页尾部追加，但旧页的每一行都必须逐行原样留在新页开头。
  public static func isPrefix(left: [Entry], right: [Entry]) -> Bool {
    guard left.count <= right.count else { return false }
    for index in left.indices where left[index].identity != right[index].identity {
      return false
    }
    return true
  }
}
