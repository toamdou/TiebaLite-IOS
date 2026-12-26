import ActivityKit
import CoreGraphics
import Foundation
import SwiftUI
import UIKit
import WidgetKit

@available(iOS 16.1, *)
struct LiveActivityKitLiveActivity: Widget {
  var body: some WidgetConfiguration {
    ActivityConfiguration(for: TiebaLiveActivityKitAttributes.self) { context in
      TiebaLiveActivityLockScreenView(state: context.state)
        .activityBackgroundTint(Color.black.opacity(0.35))
        .activitySystemActionForegroundColor(.white)
    } dynamicIsland: { context in
      let p = LiveActivityPresentation(state: context.state)
      return DynamicIsland {
        // 展开态：顶部左上 = 标题 + 当前吧（长吧名截断）；右上 = 唯一进度数字。
        // 底部 = 成功/失败计数 + 进度条 + 经验次级信息（完成态则是剩余结果行）。
        DynamicIslandExpandedRegion(.leading) {
          VStack(alignment: .leading, spacing: 1) {
            Text(p.isSigning ? "一键签到" : p.title)
              .font(.headline)
              .lineLimit(1)
              .minimumScaleFactor(0.8)
            if p.isSigning {
              Text(p.expandedForumLine)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
            } else {
              Text(p.terminalSubtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .minimumScaleFactor(0.85)
            }
          }
          .padding(.horizontal, 4)
        }

        DynamicIslandExpandedRegion(.trailing) {
          if p.isSigning {
            Text(p.expandedProgressLine)
              .font(.title3.weight(.semibold))
              .monospacedDigit()
              .lineLimit(1)
              .minimumScaleFactor(0.62)
              .layoutPriority(1)
              .padding(.horizontal, 4)
          } else {
            Image(systemName: p.statusSymbol)
              .font(.system(size: 18, weight: .semibold))
              .foregroundStyle(p.statusSymbolColor)
              .padding(.horizontal, 4)
          }
        }

        DynamicIslandExpandedRegion(.bottom) {
          if p.isSigning || !p.terminalExtraLines.isEmpty || p.showsExpandedProgressBar {
            VStack(alignment: .leading, spacing: 5) {
              if p.isSigning {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                  Text("成功 \(p.success)")
                  Text("失败 \(p.fail)")
                  Spacer(minLength: 0)
                }
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                TiebaLiveActivityProgressBar(
                  progress: p.progress,
                  tint: p.progressTint,
                  track: Color.primary.opacity(0.18)
                )
                if let exp = p.signingExpLine {
                  Text(exp)
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                }
              } else {
                ForEach(Array(p.terminalExtraLines.enumerated()), id: \.offset) { _, line in
                  Text(line)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)
                }
                if p.showsExpandedProgressBar {
                  TiebaLiveActivityProgressBar(
                    progress: p.ringProgress,
                    tint: p.progressTint,
                    track: Color.primary.opacity(0.18)
                  )
                }
              }
            }
            // 底部区横跨全宽，左右两端正好落在系统圆角裁剪区——内缩最关键。
            .padding(.horizontal, 12)
          }
        }
      } compactLeading: {
        HStack(spacing: 4) {
          LiveActivityKitTheme.appIcon(size: 16)
          Text("签到")
            .font(.caption2.weight(.medium))
            .foregroundStyle(.primary)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
        }
        .dynamicTypeSize(.xSmall ... .large)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("签到")
      } compactTrailing: {
        TiebaProgressRing(
          progress: p.ringProgress,
          tint: p.progressTint,
          track: Color.primary.opacity(0.20),
          size: 16,
          lineWidth: 2.5
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("签到进度")
        .accessibilityValue("\(Int((p.ringProgress * 100).rounded()))%")
      } minimal: {
        TiebaProgressRing(
          progress: p.ringProgress,
          tint: p.progressTint,
          track: Color.primary.opacity(0.20),
          size: 18,
          lineWidth: 2.6
        )
        .accessibilityLabel("签到")
      }
      .keylineTint(p.keylineTint)
    }
  }
}

@available(iOS 16.1, *)
private struct TiebaLiveActivityLockScreenView: View {
  let state: TiebaLiveActivityKitAttributes.ContentState

  var body: some View {
    let p = LiveActivityPresentation(state: state)
    VStack(alignment: .leading, spacing: 6) {
      if p.isSigning {
        Text("签到")
          .font(.headline)
          .foregroundStyle(.white)
          .lineLimit(1)
          .minimumScaleFactor(0.85)
        Text(p.lockScreenTotalLine)
          .font(.subheadline)
          .foregroundStyle(.white.opacity(0.78))
          .lineLimit(2)
        Text(p.lockScreenProgressLine)
          .font(.title3.weight(.semibold))
          .monospacedDigit()
          .foregroundStyle(.white)
          .lineLimit(1)
          .minimumScaleFactor(0.8)
        Text(p.signingCountsLine)
          .font(.caption)
          .monospacedDigit()
          .foregroundStyle(.white.opacity(0.78))
          .lineLimit(1)
          .minimumScaleFactor(0.8)
        TiebaLiveActivityProgressBar(
          progress: p.progress,
          tint: p.progressTint,
          track: Color.white.opacity(0.22)
        )
        if let exp = p.signingExpLine {
          Text(exp)
            .font(.caption2)
            .monospacedDigit()
            .foregroundStyle(.white.opacity(0.62))
            .lineLimit(1)
        }
      } else {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          Text(p.title)
            .font(.headline)
            .foregroundStyle(.white)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
          Spacer(minLength: 8)
          Image(systemName: p.statusSymbol)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(p.statusSymbolColor)
        }
        ForEach(Array(p.terminalLines.enumerated()), id: \.offset) { index, line in
          if index == 0 {
            Text(line)
              .font(.subheadline)
              .monospacedDigit()
              .foregroundStyle(.white.opacity(0.88))
              .lineLimit(2)
              .fixedSize(horizontal: false, vertical: true)
          } else {
            Text(line)
              .font(.caption)
              .monospacedDigit()
              .foregroundStyle(.white.opacity(0.72))
              .lineLimit(2)
              .fixedSize(horizontal: false, vertical: true)
          }
        }
        if p.showsLockScreenProgressBar {
          TiebaLiveActivityProgressBar(
            progress: p.ringProgress,
            tint: p.progressTint,
            track: Color.white.opacity(0.22)
          )
        }
      }
    }
    .padding(16)
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

// MARK: - 进度条 / 进度环

private struct TiebaLiveActivityProgressBar: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  let progress: Double
  let tint: Color
  let track: Color

  var body: some View {
    GeometryReader { proxy in
      let ratio = LiveActivityKitTheme.clamp(progress)
      ZStack(alignment: .leading) {
        Capsule().fill(track)
        Capsule()
          .fill(tint)
          .frame(width: max(0, proxy.size.width * ratio))
      }
    }
    .frame(height: 5)
    .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: LiveActivityKitTheme.clamp(progress))
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("签到进度")
    .accessibilityValue("\(Int((LiveActivityKitTheme.clamp(progress) * 100).rounded()))%")
  }
}

private struct TiebaProgressRing: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  let progress: Double
  let tint: Color
  let track: Color
  let size: CGFloat
  let lineWidth: CGFloat

  var body: some View {
    let ratio = LiveActivityKitTheme.clamp(progress)
    ZStack {
      Circle()
        .stroke(track, style: StrokeStyle(lineWidth: lineWidth))
      Circle()
        .trim(from: 0, to: ratio)
        .stroke(tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
        .rotationEffect(.degrees(-90))
    }
    .frame(width: size, height: size)
    .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: ratio)
  }
}

// MARK: - 状态投影（文案/数字与 Core TiebaSignCopy 保持一致）

private enum LiveActivityPhase: String {
  case signing
  case completed
  case noTargets
  case cancelled
  case failed
  case interrupted

  var isTerminal: Bool { self != .signing }
}

private struct LiveActivityPresentation {
  let phase: LiveActivityPhase
  let title: String
  let rawSubtitle: String
  let rawBody: String
  let currentForum: String
  let done: Int
  let total: Int
  let success: Int
  let fail: Int
  let exp: Int
  let growth: Bool
  let progress: Double

  init(state: TiebaLiveActivityKitAttributes.ContentState) {
    let extra = state.extra ?? [:]
    let parsedPair = Self.parsePair(state.status)
    let parsedCounts = Self.parseLegacyCounts(state: state)
    let rawDone = Self.intValue(extra["done"])
      ?? parsedPair?.0
      ?? Self.intValue(extra["success"]).flatMap { s in
        Self.intValue(extra["fail"]).map { s + $0 }
      }
      ?? (parsedCounts.success + parsedCounts.fail)
    let rawTotal = Self.intValue(extra["total"]) ?? parsedPair?.1 ?? 0
    let rawSuccess = Self.intValue(extra["success"]) ?? parsedCounts.success
    let rawFail = Self.intValue(extra["fail"]) ?? parsedCounts.fail
    let rawExp = Self.intValue(extra["exp"]) ?? parsedCounts.exp
    let doneValue = max(rawDone, 0)
    let totalValue = max(rawTotal, 0)
    let successValue = max(rawSuccess, 0)
    let failValue = max(rawFail, 0)
    let expValue = max(rawExp, 0)
    let growthValue = extra["growth"] == "1"
    var resolvedPhase = Self.resolvePhase(state: state, extra: extra)
    // 旧版「无需签到」也写成「签到完成 + 全 0」，extra 无 phase：识别为无目标态。
    if resolvedPhase == .completed,
      extra["phase"] == nil,
      doneValue == 0, successValue == 0, failValue == 0, expValue == 0
    {
      resolvedPhase = .noTargets
    }
    let rawProgress: Double
    if let stateProgress = state.progress, stateProgress.isFinite {
      rawProgress = LiveActivityKitTheme.clamp(stateProgress)
    } else if resolvedPhase == .signing, totalValue > 0 {
      rawProgress = LiveActivityKitTheme.clamp(Double(doneValue) / Double(totalValue))
    } else if resolvedPhase.isTerminal {
      rawProgress = (resolvedPhase == .completed || resolvedPhase == .noTargets) ? 1 : 0
    } else {
      rawProgress = 0
    }
    let forum = state.currentForum
      ?? extra["currentForum"]
      ?? Self.parseCurrentForum(state.subtitle)
    let trimmedTitle = state.title.trimmingCharacters(in: .whitespacesAndNewlines)
    let trimmedSubtitle = state.subtitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let trimmedBody = state.body?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

    phase = resolvedPhase
    let defaultTitle = Self.defaultTitle(for: resolvedPhase)
    if resolvedPhase == .noTargets, extra["phase"] == nil, trimmedTitle.contains("完成") {
      title = defaultTitle
    } else {
      title = trimmedTitle.isEmpty ? defaultTitle : trimmedTitle
    }
    rawSubtitle = trimmedSubtitle
    rawBody = trimmedBody
    currentForum = forum?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    done = doneValue
    total = totalValue
    success = successValue
    fail = failValue
    exp = expValue
    growth = growthValue
    progress = rawProgress
  }

  // MARK: 阶段 / 通用文案

  var isSigning: Bool { phase == .signing }

  var ringProgress: Double {
    switch phase {
    case .signing:
      return LiveActivityKitTheme.clamp(progress)
    case .completed, .noTargets:
      return 1
    case .cancelled, .failed:
      return LiveActivityKitTheme.clamp(progress)
    case .interrupted:
      return 0
    }
  }

  var progressTint: Color {
    switch phase {
    case .signing:
      return LiveActivityKitTheme.brandBlue
    case .completed, .noTargets:
      return LiveActivityKitTheme.successGreen
    case .cancelled, .failed, .interrupted:
      return LiveActivityKitTheme.neutral
    }
  }

  var keylineTint: Color { progressTint }

  var statusSymbol: String {
    switch phase {
    case .signing, .completed, .noTargets:
      return "checkmark.circle.fill"
    case .cancelled:
      return "xmark.circle.fill"
    case .failed:
      return "exclamationmark.circle.fill"
    case .interrupted:
      return "pause.circle.fill"
    }
  }

  var statusSymbolColor: Color {
    switch phase {
    case .completed, .noTargets:
      return LiveActivityKitTheme.successGreen
    case .signing:
      return LiveActivityKitTheme.brandBlue
    case .failed:
      return LiveActivityKitTheme.warningMuted
    case .cancelled, .interrupted:
      return LiveActivityKitTheme.neutral
    }
  }

  var expandedProgressLine: String {
    total > 0 ? "已完成 \(done) / \(total)" : "准备中"
  }

  var expandedForumLine: String {
    guard !currentForum.isEmpty else { return "正在准备签到" }
    return "正在签到 \(LiveActivityKitTheme.forumDisplay(currentForum))"
  }

  var lockScreenTotalLine: String {
    total > 0 ? "正在处理 \(total) 个贴吧" : "正在准备签到"
  }

  /// 锁屏大号进度数字：真实 done / total（与展开态「已完成 d / t」同一来源）。
  var lockScreenProgressLine: String {
    total > 0 ? "\(done) / \(total)" : "准备中"
  }

  var signingCountsLine: String {
    "成功 \(success) · 失败 \(fail)"
  }

  var signingExpLine: String? {
    exp > 0 ? "今日获得 \(exp) 经验" : nil
  }

  // MARK: 完成 / 异常态文案（与 Core TiebaSignCopy 同源）

  var successLine: String? {
    switch phase {
    case .completed:
      return "成功 \(success) 个吧"
    case .cancelled, .failed:
      return success > 0 ? "成功 \(success) 个吧" : nil
    case .signing, .noTargets, .interrupted:
      return nil
    }
  }

  var failLine: String? {
    guard fail > 0 else { return nil }
    switch phase {
    case .completed, .cancelled, .failed:
      return "失败 \(fail) 个"
    case .signing, .noTargets, .interrupted:
      return nil
    }
  }

  var expLine: String? {
    guard exp > 0 else { return nil }
    switch phase {
    case .completed, .cancelled, .failed:
      return "今日获得 \(exp) 经验"
    case .signing, .noTargets, .interrupted:
      return nil
    }
  }

  var growthLine: String? {
    guard growth else { return nil }
    switch phase {
    case .completed, .noTargets:
      return "成长签到成功"
    case .signing, .cancelled, .failed, .interrupted:
      return nil
    }
  }

  var terminalLines: [String] {
    switch phase {
    case .signing:
      return []
    case .completed:
      return [successLine, failLine, expLine, growthLine].compactMap { $0 }
    case .noTargets:
      var lines = ["今天关注的吧都已签到"]
      if growth { lines.append("成长签到成功") }
      return lines
    case .cancelled:
      if done == 0 { return ["已取消，未开始签到"] }
      return [successLine, failLine, expLine].compactMap { $0 }
    case .failed:
      let message = rawSubtitle.isEmpty ? (rawBody.isEmpty ? "签到请求未完成" : rawBody) : rawSubtitle
      return [message, successLine, failLine, expLine].compactMap { $0 }
    case .interrupted:
      return ["签到进程已停止"]
    }
  }

  var terminalSubtitle: String {
    switch phase {
    case .signing:
      return expandedForumLine
    case .completed, .noTargets, .cancelled, .failed, .interrupted:
      return terminalLines.first ?? defaultSubtitle
    }
  }

  var terminalExtraLines: [String] {
    guard !terminalLines.isEmpty else { return [] }
    return Array(terminalLines.dropFirst())
  }

  var showsExpandedProgressBar: Bool {
    switch phase {
    case .completed, .noTargets:
      return true
    case .cancelled, .failed:
      return ringProgress > 0
    case .signing:
      return true
    case .interrupted:
      return false
    }
  }

  var showsLockScreenProgressBar: Bool {
    showsExpandedProgressBar
  }

  private var defaultTitle: String {
    Self.defaultTitle(for: phase)
  }

  private var defaultSubtitle: String {
    switch phase {
    case .signing: return "正在准备签到"
    case .completed: return "签到完成"
    case .noTargets: return "今天关注的吧都已签到"
    case .cancelled: return "已取消，未开始签到"
    case .failed: return "签到请求未完成"
    case .interrupted: return "签到进程已停止"
    }
  }

  // MARK: 解析

  private static func resolvePhase(
    state: TiebaLiveActivityKitAttributes.ContentState,
    extra: [String: String]
  ) -> LiveActivityPhase {
    if let raw = extra["phase"], let phase = LiveActivityPhase(rawValue: raw) {
      return phase
    }
    let title = state.title
    let status = state.status ?? ""
    if title.contains("中断") || status == "中断" || status == "interrupted" {
      return .interrupted
    }
    if title.contains("无需") || status == "noTargets" {
      return .noTargets
    }
    if title.contains("取消") || status == "cancelled" {
      return .cancelled
    }
    if title.contains("失败") || status == "failed" {
      return .failed
    }
    if title.contains("完成") || status == "完成" || status == "completed" {
      return .completed
    }
    if state.imageName == "xmark.circle.fill", state.progress == nil || state.progress == 0,
      state.subtitle?.contains("停止") == true
    {
      return .interrupted
    }
    return .signing
  }

  private static func defaultTitle(for phase: LiveActivityPhase) -> String {
    switch phase {
    case .signing: return "一键签到"
    case .completed: return "签到完成"
    case .noTargets: return "无需签到"
    case .cancelled: return "签到已取消"
    case .failed: return "签到失败"
    case .interrupted: return "签到已中断"
    }
  }

  private static func intValue(_ raw: String?) -> Int? {
    guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
      return nil
    }
    if let value = Int(raw) { return value }
    return extractInts(raw).first
  }

  private static func parsePair(_ text: String?) -> (Int, Int)? {
    guard let text else { return nil }
    let values = extractInts(text)
    guard values.count >= 2 else { return nil }
    return (values[0], values[1])
  }

  private static func parseLegacyCounts(
    state: TiebaLiveActivityKitAttributes.ContentState
  ) -> (success: Int, fail: Int, exp: Int) {
    let text = [state.subtitle, state.body].compactMap { $0 }.joined(separator: " ")
    let success = number(after: "成功", in: text) ?? number(after: "已签到", in: text) ?? 0
    let fail = number(after: "失败", in: text) ?? 0
    let exp = number(after: "获得", in: text) ?? number(after: "经验", in: text) ?? 0
    return (success, fail, exp)
  }

  private static func parseCurrentForum(_ subtitle: String?) -> String? {
    guard let subtitle = subtitle?.trimmingCharacters(in: .whitespacesAndNewlines),
      subtitle.hasPrefix("正在签到")
    else { return nil }
    let name = subtitle.dropFirst("正在签到".count)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return name.isEmpty ? nil : name
  }

  private static func number(after keyword: String, in text: String) -> Int? {
    guard let range = text.range(of: keyword) else { return nil }
    var digits = ""
    var started = false
    for ch in text[range.upperBound...] {
      if ch.isNumber {
        digits.append(ch)
        started = true
      } else if started {
        break
      } else if ch == " " || ch == "　" {
        continue
      } else {
        break
      }
    }
    return Int(digits)
  }

  private static func extractInts(_ text: String) -> [Int] {
    var values: [Int] = []
    var current = ""
    for ch in text {
      if ch.isNumber {
        current.append(ch)
      } else if !current.isEmpty {
        if let value = Int(current) { values.append(value) }
        current = ""
      }
    }
    if !current.isEmpty, let value = Int(current) { values.append(value) }
    return values
  }
}

// MARK: - 主题（低饱和 / 中性，不依赖图片背景）

enum LiveActivityKitTheme {
  /// 品牌蓝（与 App 内 #1A62D6 同色相；深色岛/锁屏均有足够对比）。
  static let brandBlue = Color(red: 0.102, green: 0.384, blue: 0.839)
  /// 低饱和成功绿：完成态仅用于进度环/进度条与小图标，不铺满整岛。
  static let successGreen = Color(red: 0.435, green: 0.710, blue: 0.545)
  /// 低饱和警示（仅失败小图标；不把整岛染红）。
  static let warningMuted = Color(red: 0.80, green: 0.56, blue: 0.47)
  /// 取消/中断/失败的中性灰。
  static let neutral = Color(white: 0.62)

  /// App 图标（widget bundle 内嵌 AppIcon.png 资源；缺失时回退 SF Symbol）。
  /// 紧凑态左侧 + 兜底共用，与主屏图标视觉一致，不引入旧图。
  @ViewBuilder
  static func appIcon(size: CGFloat) -> some View {
    if let image = UIImage(named: "AppIcon") ?? UIImage(named: "AppIcon.png") {
      Image(uiImage: image)
        .resizable()
        .scaledToFit()
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
    } else {
      Image(systemName: "checkmark.circle.fill")
        .font(.system(size: size, weight: .semibold))
        .foregroundStyle(brandBlue)
        .frame(width: size, height: size)
    }
  }

  static func clamp(_ value: Double) -> Double {
    guard value.isFinite else { return 0 }
    return min(max(value, 0), 1)
  }

  static func forumDisplay(_ raw: String) -> String {
    let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty else { return "" }
    return name.hasSuffix("吧") ? name : "\(name)吧"
  }
}
