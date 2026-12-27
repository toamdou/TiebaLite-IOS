// 语音/视频播放的音频会话。默认的 soloAmbient 会被静音拨片掐掉、锁屏即停，
// 播放前必须切到 .playback；播完注销并把被抢占的音乐交还。
import AVFoundation
import Foundation
import UIKit

@MainActor
enum TiebaAudioSession {
  private struct Handle {
    let isPlaying: () -> Bool
    let pause: () -> Void
    let resume: () -> Void
  }

  private static var handles: [String: Handle] = [:]
  /// 因系统打断而暂停的播放器：打断结束且系统给 shouldResume 才续播。
  private static var interruptedIds: [String] = []
  private static var observersInstalled = false

  // 打开查看器后，中断结束通知不能重新启动被覆盖的列表媒体。
  static func cancelInterruptedPlayback() {
    interruptedIds.removeAll()
  }

  /// 播放前对齐一次。视频 PiP 会把 mode 改成 .moviePlayback（同一 category），
  /// 所以不能只配一次就记 flag。
  static func activate() {
    installObserversIfNeeded()
    // 新起播优先，稍后到达的中断结束通知不能抢回播放权。
    interruptedIds.removeAll()
    let session = AVAudioSession.sharedInstance()
    if session.category != .playback || session.mode != .default {
      try? session.setCategory(.playback, mode: .default)
    }
    try? session.setActive(true)
  }

  /// 无在播播放器时注销会话；notifyOthersOnDeactivation 让被抢占的音乐恢复。
  static func deactivateIfIdle() {
    guard !handles.values.contains(where: { $0.isPlaying() }) else { return }
    try? AVAudioSession.sharedInstance().setActive(
      false,
      options: [.notifyOthersOnDeactivation]
    )
  }

  static func register(
    id: String,
    isPlaying: @escaping () -> Bool,
    pause: @escaping () -> Void,
    resume: @escaping () -> Void
  ) {
    guard !id.isEmpty else { return }
    // 两类宿主均在销毁时注销。视频仅初始化时注册，空闲不能视为已销毁。
    interruptedIds.removeAll { $0 == id }
    handles[id] = Handle(isPlaying: isPlaying, pause: pause, resume: resume)
  }

  static func unregister(id: String) {
    guard !id.isEmpty else { return }
    handles[id] = nil
    interruptedIds.removeAll { $0 == id }
  }

  private static func installObserversIfNeeded() {
    guard !observersInstalled else { return }
    observersInstalled = true
    let center = NotificationCenter.default

    // 来电/Siri/其它 App 抢占：暂停并记录，结束后按系统建议续播。
    center.addObserver(
      forName: AVAudioSession.interruptionNotification,
      object: AVAudioSession.sharedInstance(),
      queue: .main
    ) { note in
      // Notification 非 Sendable：先取出 Sendable 的原始值再进主 actor 区域。
      let rawType = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
      let rawOptions = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
      MainActor.assumeIsolated {
        guard let rawType,
              let type = AVAudioSession.InterruptionType(rawValue: rawType) else { return }
        switch type {
        case .began:
          let playing = handles.filter { $0.value.isPlaying() }
          guard !playing.isEmpty else { return }
          interruptedIds = Array(playing.keys)
          for handle in playing.values { handle.pause() }
        case .ended:
          let shouldResume = AVAudioSession.InterruptionOptions(rawValue: rawOptions)
            .contains(.shouldResume)
          let ids = interruptedIds
          interruptedIds = []
          guard shouldResume, UIApplication.shared.applicationState == .active,
                !handles.values.contains(where: { $0.isPlaying() }) else { return }
          for id in ids {
            // 注册 ID 属于播放实例。由实例用自己的媒体 key 校验可见性。
            guard let handle = handles[id] else { continue }
            handle.resume()
            if handles.values.contains(where: { $0.isPlaying() }) { break }
          }
        @unknown default:
          break
        }
      }
    }

    // 后台不续播语音：没有锁屏控制入口的后台音频只会持续占着音频硬件耗电。
    center.addObserver(
      forName: UIApplication.didEnterBackgroundNotification,
      object: nil,
      queue: .main
    ) { _ in
      MainActor.assumeIsolated {
        interruptedIds.removeAll()
        let playing = handles.values.filter { $0.isPlaying() }
        for handle in playing { handle.pause() }
      }
    }

    // 拔耳机 → 暂停（继续播就变外放）。
    center.addObserver(
      forName: AVAudioSession.routeChangeNotification,
      object: AVAudioSession.sharedInstance(),
      queue: .main
    ) { note in
      let rawReason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
      MainActor.assumeIsolated {
        guard let rawReason,
              AVAudioSession.RouteChangeReason(rawValue: rawReason) == .oldDeviceUnavailable else {
          return
        }
        // 耳机拔出时，系统中断前暂停的语音也不能自动转外放。
        interruptedIds.removeAll()
        let playing = handles.values.filter { $0.isPlaying() }
        for handle in playing { handle.pause() }
      }
    }
  }
}
