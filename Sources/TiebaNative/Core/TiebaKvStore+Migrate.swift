// TiebaKvStore 的旧 MMKV 文件导入（自 TiebaKvStore.swift 按职责拆出，行为不变）。
// 导入调度/覆盖登记/等待者与落盘格式只读解析（LegacyMmkvFile）整段搬移；
// 跨文件被打开路径/写入路径调用的方法由 private 提升为 internal。

import Foundation
import SQLite3
import Dispatch
import os

extension TiebaKvStore {
  /// 首次导入调度（见文件头）：标记命中 / 旧文件不存在是同步快路径，全量解码
  /// 排后台。调用方须已持有 lock。
  func scheduleLegacyImportLocked(_ db: OpaquePointer) {
    guard legacyImportState == .idle else { return }
    // 稳态零成本：标记命中就结束（一次主键点查）。
    if queryStringLocked(db, key: Self.legacyImportFlagKey) != nil {
      legacyImportState = .done
      // item 5：导入早已完成但旧文件可能因崩溃/旧版本留在盘上，补一次清理（幂等）。
      discardLegacyMmkvFilesLocked(reason: "legacy import flag present")
      return
    }
    guard FileManager.default.fileExists(atPath: legacyMmkvURL.path) else {
      // 全新安装（没有旧文件）：直接落标记，免得每次启动都 stat。
      writeImportFlagLocked(db, count: 0, note: "no-legacy-file")
      legacyImportState = .done
      return
    }
    legacyImportState = .running
    // 导入窗口内（或失败后）文件会留在盘上：先打备份排除，成功后再删。
    markLegacyMmkvDirectoryExcludedFromBackup()
    let mainFile = legacyMmkvURL
    let metaFile = URL(fileURLWithPath: mainFile.path + ".crc")
    Task.detached(priority: .utility) { [weak self] in
      guard let self else { return }
      // 解码（读盘 + CRC32）与 gzip/base64 值预编码全部在锁外做；只有 upsert 事务持锁。
      // 预编码避免在全局 KV 锁内做逐条压缩（导入大值时原实现会把同步调用卡住）。
      let entries = LegacyMmkvFile.decode(mainFile: mainFile, metaFile: metaFile)
      let encodedEntries = entries.map {
        entries -> [(key: String, value: String?)] in
        entries.map { entry -> (key: String, value: String?) in
          (key: entry.key, value: entry.value.map(TiebaKvStore.encodeValue))
        }
      }
      // 用 scoped 的 withLock 而不是 lock()/unlock()：Swift 6 里 NSLock.lock() 被
      // 标成 noasync，在 Task.detached 的异步上下文直接调会编译失败。
      let result = self.lock.withLock {
        self.finishLegacyImportLocked(entries: encodedEntries)
      }
      // [B5] 锁外 resume：续体恢复后可能立刻回调本类接口，而 NSLock 不可重入。
      for waiter in result.waiters { waiter.resume() }
      if result.didImport, let encodedEntries {
        Self.notifyLegacyImportFinished(entryKeys: encodedEntries.map(\.key))
      }
    }
  }

  /// 导入任务收尾（调用方须已持 lock）：落状态、清覆盖/抑制登记、摘下等待者。
  /// 返回的等待者必须由调用方在**锁外** resume。解码失败不写标记（下次启动重试）。
  func finishLegacyImportLocked(
    entries: [(key: String, value: String?)]?
  ) -> (waiters: [CheckedContinuation<Void, Never>], didImport: Bool) {
    var didImport = false
    if let entries {
      if let failure = applyLegacyEntriesLocked(entries) {
        // 事务没提交（数据与标记都没落），保持旧文件原样，下次启动重试。
        // failure 里已区分"回滚成功"与"回滚也失败、连接已作废"。
        legacyImportState = .failed
        Self.log.error("legacy mmkv import failed: \(failure, privacy: .public)")
      } else {
        Self.log.notice("imported \(entries.count, privacy: .public) legacy mmkv entries into kv table")
        // 导入落库后清空 L1，避免导入窗口前的 miss 缓存盖住刚导入的旧数据。
        memoryCache.removeAll(keepingCapacity: true)
        memoryCacheOrder.removeAll(keepingCapacity: true)
        legacyImportState = .done
        didImport = true
        // item 5：数据与标记同事务已落库，旧 MMKV 文件不再需要（后台删除，幂等）。
        discardLegacyMmkvFilesLocked(reason: "imported \(entries.count) entries")
      }
    } else {
      // ⚠️ 解析失败不写标记：下次启动再试，绝不把「没导成功」记成「已导入」。
      Self.log.error("legacy mmkv decode failed; keeping files and retrying on next launch")
      legacyImportState = .failed
    }
    // 覆盖/抑制登记只在导入窗口内有意义：窗口结束（成功或失败）即清空。
    // 失败时本进程不再重试（下次启动重来），旧的登记留着只会占内存。
    legacyImportOverrides.removeAll()
    legacyImportSuppressedAll = false
    legacyImportSuppressedPrefixes.removeAll()
    let waiters = legacyImportWaiters
    legacyImportWaiters.removeAll()
    return (waiters, didImport)
  }

  /// 导入成功后让 UI/偏好缓存刷新：被导入的偏好键逐键广播，同时通知 App 层
  /// 重新应用启动偏好（启动早期读到的可能还是导入前的默认值）。
  private static func notifyLegacyImportFinished(entryKeys: [String]) {
    let preferencePrefix = "tiebalite_preferences:"
    let legacyPreferencesKey = "tiebalite_preferences"
    var preferenceKeys = Set<String>()
    for key in entryKeys {
      if key.hasPrefix(preferencePrefix) {
        preferenceKeys.insert(String(key.dropFirst(preferencePrefix.count)))
      } else if key == legacyPreferencesKey {
        // 旧整份 JSON：清缓存后按需重新解析即可，无法枚举内部键，发一次全量刷新
        // （key 传空串：TiebaPreferenceChange.observe(key: nil) 的订阅者也会收到）。
        preferenceKeys.insert("")
      }
    }
    DispatchQueue.main.async {
      TiebaPreferenceSnapshot.invalidateCache()
      // 旧整份 JSON 无法枚举内部键：只发一次全量刷新（空串），避免逐键与全量重复回调。
      let keys = preferenceKeys.contains("") ? [""] : preferenceKeys.sorted()
      for key in keys {
        TiebaPreferenceChange.post(key)
      }
      NotificationCenter.default.post(
        name: TiebaKvStore.legacyImportDidFinishNotification,
        object: nil
      )
    }
  }

  /// [B5] 导入窗口内的写登记（调用方须已持 lock）：后台导入 apply 时跳过这些键，
  /// 旧 MMKV 里的旧值就不会盖掉窗口内刚写的新值。
  func recordLegacyImportOverridesLocked(_ keys: [String]) {
    guard legacyImportState == .running, !keys.isEmpty else { return }
    legacyImportOverrides.formUnion(keys)
  }

  /// [B5] 导入窗口内的 clear 登记（调用方须已持 lock，且 DELETE 已成功）：
  /// 全清 = 所有旧值都不许再导；前缀清 = 该前缀的旧值不许导（清空复活防护）。
  /// 效果等价于原来"先等导入完成再清"，但不再阻塞同步调用方。
  func recordLegacyImportClearLocked(prefix: String?) {
    guard legacyImportState == .running else { return }
    if let prefix {
      legacyImportSuppressedPrefixes.append(prefix)
    } else {
      legacyImportSuppressedAll = true
      legacyImportSuppressedPrefixes.removeAll()
    }
  }

  /// 导入 apply 是否必须跳过该键（调用方须已持 lock，且处于导入事务内）。
  func shouldSkipLegacyEntryLocked(_ key: String) -> Bool {
    if legacyImportSuppressedAll { return true }
    if legacyImportOverrides.contains(key) { return true }
    return legacyImportSuppressedPrefixes.contains { key.hasPrefix($0) }
  }

  /// 顺序敏感：MMKV 是 append-only 日志，同一个键可能先写后删（或反过来），
  /// 按文件顺序 apply 才与它的内存字典一致（后写覆盖先写）。调用方须已持 lock。
  /// entries 的 value 是调用方已在锁外预编码好的存储形态（nil = 墓碑）。
  /// [B5] 导入窗口内被写方/清理动过的键跳过（见 legacyImportOverrides 与抑制登记），
  /// 保证旧值不覆盖新值、已清数据不复活。
  /// 返回 nil = 成功；否则是失败描述（回滚失败时还带连接已作废的说明）。
  func applyLegacyEntriesLocked(_ entries: [(key: String, value: String?)]) -> String? {
    guard let db = database else { return "database closed before import" }
    var skipped = 0
    for entry in entries where shouldSkipLegacyEntryLocked(entry.key) {
      skipped += 1
    }
    do {
      try inTransactionLocked(db) {
        for entry in entries where !self.shouldSkipLegacyEntryLocked(entry.key) {
          if let encoded = entry.value {
            try self.upsertEncodedLocked(db, key: entry.key, encodedValue: encoded)
          } else {
            try self.deleteLocked(db, key: entry.key)
          }
        }
        self.writeImportFlagLocked(db, count: entries.count, skipped: skipped, note: nil)
      }
      if skipped > 0 {
        Self.log.notice(
          "legacy mmkv import skipped \(skipped, privacy: .public) keys written during import"
        )
      }
      return nil
    } catch {
      return (error as? LocalizedError)?.errorDescription ?? String(describing: error)
    }
  }

  /// 标记与数据同事务写入：要么「数据 + 已导入」一起可见，要么都不可见。
  /// [B5] skipped = 导入窗口内被写方覆盖/清理掉、主动跳过的条目数（只记账）。
  func writeImportFlagLocked(
    _ db: OpaquePointer,
    count: Int,
    skipped: Int = 0,
    note: String?
  ) {
    let timestamp = Int(Date().timeIntervalSince1970 * 1000)
    var noteSuffix = note.map { ",\"note\":\"\($0)\"" } ?? ""
    if skipped > 0 {
      noteSuffix += ",\"skipped\":\(skipped)"
    }
    let value = "{\"migratedAt\":\(timestamp),\"count\":\(count)\(noteSuffix)}"
    do {
      try upsertLocked(db, key: Self.legacyImportFlagKey, value: value)
    } catch {
      // 标记写失败不是致命：下次启动导入会重跑，而 upsert/墓碑的语义保证
      // 重跑是幂等的（同值覆盖、删除重复执行结果相同）。
      Self.log.error("failed to persist legacy import flag")
    }
  }

  /// [B5] 异步等旧 MMKV 导入完成（导入时长不再阻塞 prewarm/启动；需要「导入已落库」
  /// 语义的显式调用方可用）。不在导入中则立即返回，不占锁、不阻塞。
  static func waitForLegacyImportIfNeeded() async {
    let store = shared
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      // scoped 加锁：NSLock.lock() 是 noasync API，不能在异步函数体里直接调。
      // 续体必须出锁后 resume（持锁 resume 会让恢复的调用方撞不可重入的 NSLock）。
      let needsWait = store.lock.withLock { () -> Bool in
        let running = store.legacyImportState == .running
        if running {
          store.legacyImportWaiters.append(continuation)
        }
        return running
      }
      if !needsWait {
        continuation.resume()
      }
    }
  }
}

// MMKV 落盘格式的只读解析（MMKVCore 2.4.0）
//
// 依据（删包前从旧 iOS 工程的 MMKVCore 源码逐行核对，非猜测）：
//   - MMKV_IO.cpp readActualSize/loadFromFile：数据区 = 主文件偏移 Fixed32Size(=4)
//     起、长度 = 元信息 actualSize（version >= MMKVVersionActualSize(3)；更老
//     的文件长度写在主文件头 4 字节）；
//   - MMKVMetaInfo.hpp / MMKVMetaInfo::write：.crc 文件就是 MMKVMetaInfo 的
//     memcpy 落盘：crc(0) version(4) sequence(8) iv(12..27) actualSize(28)
//     lastActualSize(32) lastCRCDigest(36)；
//   - MiniPBCoder::writeRootObject/decodeOneMap + CodedInputData：数据区 =
//     varint(容器字节数) 后跟若干「varint(keyLen) keyBytes varint(valueLen)
//     valueBytes」，valueLen == 0 是墓碑（删除）；循环读到数据区结束；
//   - MMKV::checkFileCRCValid：CRC32(zlib, 初始 0) 覆盖数据区。
private enum LegacyMmkvFile {
  /// 主文件数据区偏移（MMKV.h 的 Fixed32Size / MMKVPredef.h pbFixed32Size）。
  static let dataOffset = 4
  /// .crc（MMKVMetaInfo）里的字段偏移。
  static let metaCRCOffset = 0
  static let metaVersionOffset = 4
  static let metaActualSizeOffset = 28
  static let metaLastActualSizeOffset = 32
  static let metaLastCRCOffset = 36
  /// version >= 3 时 actualSize 才在元信息里（MMKVVersionActualSize）。
  static let versionWithMetaActualSize: UInt32 = 3
  /// 版本号上限防御：未来格式变了就宁可判失败，也不按旧布局瞎读。
  static let versionSaneLimit: UInt32 = 64

  /// 返回 nil = 无法可信解码（文件缺失/损坏/CRC 全不匹配）。调用方据此
  /// 不写导入标记。解码成功时返回顺序敏感的 entry 序列（value == nil 为墓碑）。
  static func decode(mainFile: URL, metaFile: URL) -> [(key: String, value: String?)]? {
    guard let meta = try? Data(contentsOf: metaFile), meta.count >= metaLastCRCOffset + 4,
          let main = try? Data(contentsOf: mainFile), main.count > dataOffset else { return nil }

    let version = readUInt32(meta, metaVersionOffset)
    guard version <= versionSaneLimit else { return nil }

    // 空库是合法状态（写过又全删、或从未写过）：没有条目可导，返回空序列
    // （导入方落标记）。不能当损坏——否则空库设备每次启动都重试一遍。
    // 判定与 MMKV::readActualSize 一致：v3+ 看元信息，更老的看主文件头。
    if version >= versionWithMetaActualSize {
      if readUInt32(meta, metaActualSizeOffset) == 0 { return [] }
    } else if readUInt32(main, 0) == 0 {
      return []
    }

    // 候选数据长度按 MMKV checkDataValid 的顺序：
    //   1. 元信息 actualSize（正常路径）；
    //   2. 主文件头的老式长度（降级后再升级的库）；
    //   3. lastConfirmed 快照（上次写盘中途崩溃的恢复位置）。
    var candidates: [(size: Int, crc: UInt32)] = []
    if version >= versionWithMetaActualSize {
      candidates.append((Int(readUInt32(meta, metaActualSizeOffset)), readUInt32(meta, metaCRCOffset)))
      candidates.append((Int(readUInt32(main, 0)), readUInt32(meta, metaCRCOffset)))
      candidates.append(
        (Int(readUInt32(meta, metaLastActualSizeOffset)), readUInt32(meta, metaLastCRCOffset))
      )
    } else {
      candidates.append((Int(readUInt32(main, 0)), readUInt32(meta, metaCRCOffset)))
    }

    for candidate in candidates {
      let size = candidate.size
      guard size > 0, size + dataOffset <= main.count else { continue }
      // TiebaCrc32 就是 zlib 的 crc32(初始 0)，与 MMKV::checkFileCRCValid 同算法。
      // 切片用 rebasing 包一层，不复制数据（数据区可能有几十 MB）。
      let matches = main.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Bool in
        TiebaCrc32.checksum(
          UnsafeRawBufferPointer(rebasing: raw[dataOffset ..< (dataOffset + size)])
        ) == candidate.crc
      }
      guard matches else { continue }
      return decodePayload(main, offset: dataOffset, length: size)
    }
    return nil
  }

  /// 数据区 → 有序 entry 序列。格式不符返回 nil（宁可整体失败，不导入半截）。
  static func decodePayload(_ data: Data, offset: Int, length: Int) -> [(key: String, value: String?)]? {
    var reader = VarintReader(bytes: [UInt8](data[offset..<(offset + length)]))
    // 顶层容器头：MiniPBCoder 写容器的子项总字节数，decodeOneMap 在 position=0
    // 时先 readInt32() 跳过它。
    guard reader.readVarint32() != nil else { return nil }

    var entries: [(key: String, value: String?)] = []
    while reader.remaining > 0 {
      guard let keyLength = reader.readVarint32(), keyLength > 0, keyLength <= reader.remaining,
            let keyBytes = reader.readBytes(keyLength),
            let valueLength = reader.readVarint32(), valueLength >= 0, valueLength <= reader.remaining,
            let valueBytes = reader.readBytes(valueLength) else { return nil }
      let key = String(decoding: keyBytes, as: UTF8.self)
      // 长度 0 = 墓碑：键被删过，导入时要同样从目标表删掉（不是「跳过」）。
      let value = valueLength == 0 ? nil : String(decoding: valueBytes, as: UTF8.self)
      entries.append((key, value))
    }
    return entries
  }

  static func readUInt32(_ data: Data, _ offset: Int) -> UInt32 {
    UInt32(littleEndian: data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self) })
  }

  // 这里原先有一张手写的 CRC32 查表（0xEDB88320 + init/xorout 全 1），
  // 已删除并改用 Core/Binary/TiebaCrc32（zlib crc32，同一算法、同一起始值 0）。
  // 等价性用 4004 组随机向量逐位对拍过（见 docs/uikit-migration/22-接线-crypto-binary.md）。

  /// protobuf 风格 varint（CodedInputData::readRawVarint32 同款）。
  private struct VarintReader {
    let bytes: [UInt8]
    private var index = 0

    init(bytes: [UInt8]) {
      self.bytes = bytes
    }

    var remaining: Int { bytes.count - index }

    mutating func readVarint32() -> Int? {
      var result: UInt32 = 0
      var shift: UInt32 = 0
      for _ in 0..<5 {
        guard index < bytes.count else { return nil }
        let byte = bytes[index]
        index += 1
        result |= UInt32(byte & 0x7F) << shift
        if byte & 0x80 == 0 {
          // 长度/计数不该超过 Int32 正区间；越界按坏数据拒绝。
          return result <= UInt32(Int32.max) ? Int(result) : nil
        }
        shift += 7
      }
      return nil
    }

    mutating func readBytes(_ count: Int) -> [UInt8]? {
      guard count >= 0, count <= remaining else { return nil }
      let slice = Array(bytes[index..<(index + count)])
      index += count
      return slice
    }
  }
}

