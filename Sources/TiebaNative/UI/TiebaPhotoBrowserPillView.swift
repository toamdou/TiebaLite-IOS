//  查看器/列表共用的胶囊文本件（页码、提示）。
//  从 UI/Media/TiebaPhotoBrowserChrome.swift 拆出：UI/Components 的设置页也要用它。

import JXPhotoBrowser
import Nuke
import UIKit

final class TiebaPhotoBrowserPillView: UIView {
  private static let horizontalPadding: CGFloat = 16
  private static let verticalPadding: CGFloat = 9
  private static let contentGap: CGFloat = 6
  private static let indicatorSize: CGFloat = 18
  private static let progressHeight: CGFloat = 3
  /// 文案最大宽：保证整颗胶囊（含图标/内边距）在最窄 iPhone（375pt × 82% ≈ 307pt）
  /// 内也放得下，避免实际宽度被压缩后按旧宽度算出的多行高度偏矮。
  private static let maxTextWidth: CGFloat = 240
  /// 提示胶囊圆角：统一小控件档 6pt（不再用卡片圆角/胶囊）。
  private static let cornerRadius: CGFloat = TiebaDesignSystem.Radius.micro

  /// 单层深色半透明底（查看器/列表悬浮提示；2026-12 规范移除玻璃材质与阴影）。
  private let backgroundView = UIView()

  /// 进度回调合并到 ~30Hz（最新值覆盖旧值），避免每个网络进度事件都触发布局/图层更新。
  private static let progressFlushInterval: CFTimeInterval = 1.0 / 30.0

  /// [接线 UI/Nodes/TiebaStatusNode] 改前这里是两个控件：UIActivityIndicatorView 转圈 +
  /// 一张静态结果图（checkmark.circle.fill / exclamationmark.circle.fill）。进度只有底部那条
  /// 3pt 线性条，转圈与结果之间也没有过渡。
  /// 改后合成一个状态指示器：进行中是**确定进度环**（有 fraction 就画弧、没有就不确定转圈），
  /// 结果态是 0→1 的勾选描边（失败走 icon 态）。尺寸槽仍是 18pt，布局不变。
  private let statusNode = TiebaStatusNode(foregroundColor: .white)
  private let label = UILabel()
  private let progressTrack = UIView()
  private let progressFill = UIView()
  private var progressFraction: Double?
  private var hideWorkItem: DispatchWorkItem?
  /// 收起并真正隐藏后回调（临时 Toast 借它从父视图摘除，避免隐藏视图堆积）。
  var onHidden: (() -> Void)?
  /// 每次 show / showResult / hide 自增：迟到的计时器或淡出 completion 若已换代
  /// 就作废，避免旧任务隐藏/清掉新内容。
  private var generation = 0

  // 进度合并 / 文案百分比状态。
  private var pendingProgress: Double?
  private var progressFlushWorkItem: DispatchWorkItem?
  private var lastProgressFlushTime: CFTimeInterval = 0
  private var progressBaseText: String?
  private var displayedPercent: Int?

  init() {
    super.init(frame: .zero)
    backgroundView.backgroundColor = TiebaMediaVisual.overlaySurfaceStrong
    backgroundView.isUserInteractionEnabled = false
    backgroundView.layer.cornerRadius = Self.cornerRadius
    backgroundView.layer.cornerCurve = .continuous
    backgroundView.clipsToBounds = true
    addSubview(backgroundView)
    layer.cornerRadius = Self.cornerRadius
    layer.cornerCurve = .continuous
    isUserInteractionEnabled = false
    isHidden = true
    alpha = 0
    // 整体作为一个可访问元素（文案/百分比 = 提示内容），子图标/文本不再重复朗读。
    isAccessibilityElement = true
    accessibilityTraits = .staticText

    statusNode.isHidden = true
    addSubview(statusNode)

    label.textColor = TiebaMediaVisual.glyph
    label.isAccessibilityElement = false
    // Dynamic Type：与 TiebaStatusPill 同口径（UIFontMetrics 缩放 + 标签自动跟随字号档）。
    // 等宽数字：胶囊文案含"正在保存… 45%"这类进度读数和页码（"3 / 12"），等宽数字
    // 让逐帧变化的数字不抖动（tabular 会保留 Dynamic Type 的字体度量，不改变字号）。
    label.font = TiebaFont.tabular(
      TiebaSimpleText.font(size: TiebaDesignSystem.Typography.action, weight: .medium)
    )
    label.adjustsFontForContentSizeCategory = true
    label.numberOfLines = 0
    label.textAlignment = .center
    label.lineBreakMode = .byWordWrapping
    addSubview(label)

    progressTrack.backgroundColor = TiebaMediaVisual.progressTrack
    progressTrack.layer.cornerRadius = Self.progressHeight / 2
    progressTrack.clipsToBounds = true
    progressTrack.isHidden = true
    progressTrack.addSubview(progressFill)
    progressFill.backgroundColor = TiebaMediaVisual.progressFill
    addSubview(progressTrack)
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  isolated deinit {
    progressFlushWorkItem?.cancel()
    hideWorkItem?.cancel()
  }

  override var intrinsicContentSize: CGSize {
    let labelSize = label.sizeThatFits(
      CGSize(width: Self.maxTextWidth, height: CGFloat.greatestFiniteMagnitude)
    )
    var width = Self.horizontalPadding * 2 + min(labelSize.width, Self.maxTextWidth)
    if !statusNode.isHidden {
      width += Self.indicatorSize + Self.contentGap
    }
    let progressExtra: CGFloat = progressFraction != nil ? Self.progressHeight + 2 : 0
    return CGSize(
      width: ceil(width),
      height: max(labelSize.height, Self.indicatorSize) + Self.verticalPadding * 2 + progressExtra
    )
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    backgroundView.frame = bounds
    let progressExtra = progressFraction != nil ? Self.progressHeight + 2 : 0
    var x = Self.horizontalPadding
    let contentHeight = max(bounds.height - Self.verticalPadding * 2 - progressExtra, 0)
    let indicatorY = Self.verticalPadding + (contentHeight - Self.indicatorSize) / 2
    if !statusNode.isHidden {
      statusNode.frame = CGRect(x: x, y: indicatorY, width: Self.indicatorSize, height: Self.indicatorSize)
      x += Self.indicatorSize + Self.contentGap
    }
    label.frame = CGRect(
      x: x,
      y: Self.verticalPadding,
      width: max(bounds.width - x - Self.horizontalPadding, 0),
      height: contentHeight
    )
    guard progressFraction != nil else { return }
    let track = CGRect(
      x: Self.horizontalPadding,
      y: bounds.height - Self.verticalPadding - Self.progressHeight,
      width: max(bounds.width - Self.horizontalPadding * 2, 0),
      height: Self.progressHeight
    )
    progressTrack.frame = track
    progressFill.frame = CGRect(
      x: 0,
      y: 0,
      width: track.width * CGFloat(min(max(progressFraction ?? 0, 0), 1)),
      height: track.height
    )
  }

  /// 进行中态。progress = nil 时不显示进度条。
  func show(text: String, progress: Double?) {
    generation &+= 1
    statusNode.setVisibilitySuspended(false)
    hideWorkItem?.cancel()
    hideWorkItem = nil
    cancelPendingProgressFlush()
    progressBaseText = text
    displayedPercent = nil
    label.text = text
    accessibilityLabel = text
    statusNode.isHidden = false
    // nil = 不确定进度（准备分享这类拿不到 fraction 的阶段）→ 自己转圈。
    let clampedProgress = progress.flatMap { $0.isFinite ? min(max($0, 0), 1) : nil }
    if let clampedProgress {
      let percent = min(100, max(0, Int((clampedProgress * 100).rounded(.down))))
      displayedPercent = percent
      let displayText = "\(text) \(percent)%"
      label.text = displayText
      accessibilityLabel = displayText
    }
    statusNode.setState(.progress(
      value: clampedProgress.map { CGFloat($0) },
      cancelEnabled: false,
      appearance: nil,
      animateRotation: !TiebaReduceMotion.isEnabled
    ))
    progressFraction = clampedProgress
    progressTrack.isHidden = (clampedProgress == nil)
    lastProgressFlushTime = 0
    isHidden = false
    setNeedsLayout()
    invalidateIntrinsicContentSize()
    playEntrance()
  }

  private func playEntrance() {
    // 结果替换进度时沿用当前显示状态，打断旧的淡出。
    layer.removeAnimation(forKey: "opacity")
    UIView.performWithoutAnimation { self.alpha = 1 }
  }

  /// 进度更新：高频回调先合并到 ~30Hz（最新值覆盖），真正落 UI 时只在整数百分比
  /// 变化时改文案/失效布局，进度条宽度直接写 progressFill 帧，不整块 setNeedsLayout。
  func update(progress: Double) {
    guard progressBaseText != nil, progress.isFinite else { return }
    let clamped = min(max(progress, 0), 1)
    pendingProgress = clamped
    let now = CACurrentMediaTime()
    let elapsed = now - lastProgressFlushTime
    if elapsed >= Self.progressFlushInterval {
      flushPendingProgress()
    } else {
      scheduleProgressFlush(after: Self.progressFlushInterval - elapsed)
    }
  }

  private func scheduleProgressFlush(after delay: CFTimeInterval) {
    guard progressFlushWorkItem == nil else { return }
    let token = generation
    let item = DispatchWorkItem { [weak self] in
      guard let self, self.generation == token else { return }
      self.progressFlushWorkItem = nil
      self.flushPendingProgress()
    }
    progressFlushWorkItem = item
    DispatchQueue.main.asyncAfter(deadline: .now() + max(delay, 0), execute: item)
  }

  private func cancelPendingProgressFlush() {
    progressFlushWorkItem?.cancel()
    progressFlushWorkItem = nil
    pendingProgress = nil
  }

  private func flushPendingProgress() {
    guard let value = pendingProgress else { return }
    pendingProgress = nil
    progressFlushWorkItem?.cancel()
    progressFlushWorkItem = nil
    lastProgressFlushTime = CACurrentMediaTime()
    applyProgress(value)
  }

  private func applyProgress(_ value: Double) {
    let clamped = min(max(value, 0), 1)
    progressFraction = clamped
    var needsLayout = false
    if progressTrack.isHidden {
      progressTrack.isHidden = false
      needsLayout = true
    }
    let percent = min(100, max(0, Int((clamped * 100).rounded(.down))))
    if percent != displayedPercent {
      displayedPercent = percent
      if let base = progressBaseText {
        let text = "\(base) \(percent)%"
        if label.text != text {
          label.text = text
          needsLayout = true
        }
        accessibilityLabel = text
      }
    }
    // 环与底部线性条同一个值；进度快路径只更新环图层，不重建 Context/过渡。
    statusNode.updateProgress(
      CGFloat(clamped),
      cancelEnabled: false,
      appearance: nil,
      animateRotation: !TiebaReduceMotion.isEnabled)
    if needsLayout {
      setNeedsLayout()
      invalidateIntrinsicContentSize()
      layoutIfNeeded()
    }
    if progressTrack.bounds.width > 0 {
      let width = progressTrack.bounds.width * CGFloat(clamped)
      if abs(progressFill.frame.width - width) > 0.25
        || progressFill.frame.height != progressTrack.bounds.height
      {
        progressFill.frame = CGRect(
          x: 0,
          y: 0,
          width: width,
          height: progressTrack.bounds.height
        )
      }
    } else {
      setNeedsLayout()
    }
  }

  /// 结果态：图标 + 文案，2.2s 后自动淡出（旧查看器 2200ms）。
  func showResult(success: Bool, text: String) {
    generation &+= 1
    statusNode.setVisibilitySuspended(false)
    let token = generation
    hideWorkItem?.cancel()
    hideWorkItem = nil
    cancelPendingProgressFlush()
    progressBaseText = nil
    displayedPercent = nil
    // 成功 = 0→1 的勾选描边（TiebaStatusCheckContext 在 init 里就起描边）；失败 = 感叹号图标。
    statusNode.setState(success
      ? .check(appearance: nil)
      : .icon(.systemImage("exclamationmark.circle.fill")))
    statusNode.isHidden = false
    label.text = text
    accessibilityLabel = text
    progressFraction = nil
    progressTrack.isHidden = true
    isHidden = false
    setNeedsLayout()
    invalidateIntrinsicContentSize()
    playEntrance()
    if UIAccessibility.isVoiceOverRunning {
      UIAccessibility.post(notification: .announcement, argument: text)
    }
    let item = DispatchWorkItem { [weak self] in
      guard let self, self.generation == token else { return }
      self.hideWorkItem = nil
      self.hide()
    }
    hideWorkItem = item
    DispatchQueue.main.asyncAfter(deadline: .now() + 2.2, execute: item)
  }

  func hide() {
    progressBaseText = nil
    generation &+= 1
    let token = generation
    hideWorkItem?.cancel()
    hideWorkItem = nil
    cancelPendingProgressFlush()
    TiebaMotionSpec.animate(
      .snappy,
      motion: {},
      fade: { [weak self] in self?.alpha = 0 },
      completion: { [weak self] _ in
        guard let self, self.generation == token else { return }
        self.isHidden = true
        // 淡出完成后挂起状态节点：停掉进度环自转/不确定相位等无限 CA 动画与共享显示链路。
        self.statusNode.setVisibilitySuspended(true)
        self.onHidden?()
      }
    )
  }
}
