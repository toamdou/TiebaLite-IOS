// TiebaLite — 列表内容滚动锚点（TiebaListContentAnchor）
//
// 窗口裁剪（帖子页/楼中楼/吧页保留最新 N 行）会删除前部旧行：行下标不再与内容
// 一一对应，按 (index, minY) 记下的旧锚点会把阅读位置锚到另一行上。这里改用
// **内容身份**（TiebaRowDiff.Entry.Identity）定位锚点行，并记录它相对视口顶部的
// 屏内偏移。指纹变化时按业务 ID 或邻居恢复。仅无内容身份的旧调用使用位置回退。
//
// 捕获/还原由 TiebaKindListContentView 提供（见 TiebaKindListView+Layout.swift）。

import CoreGraphics

/// 列表可见内容的稳定锚点。
///
/// - `identity`: 捕获时锚点行的内容身份（优先取 `TiebaKindListContentView.currentIdentities`）。
/// - `offsetFromViewportTop`: 锚点行 `frame.minY` 相对视口顶部（`contentOffset.y`）的偏移；
///   还原时让同一身份行保持这个屏内位置。
/// - `fallbackIndex` / `fallbackMinY`: 身份消失时的兜底——原来的行下标与该行当时的
///   布局 `minY`（内容坐标），还原时按新布局同下标行 `minY` 的差值平移。
public struct TiebaListContentAnchor: Equatable, Sendable {
  struct Candidate: Equatable, Sendable {
    let identity: TiebaRowDiff.Entry.Identity
    let stableID: String?
    let offset: CGFloat
  }
  // CoreText 的行范围按 UTF-16 计。保留原文以区分重排和内容替换。
  struct ReadingLine: Equatable, Sendable {
    let postID: String
    let block: Int
    let text: String
    let character: Int
    let offset: CGFloat
  }
  var readingLine: ReadingLine?
  var candidates: [Candidate] = []
  var dragGeneration: UInt64 = 0
  var sequence: UInt64 = 0
  public let identity: TiebaRowDiff.Entry.Identity
  public let offsetFromViewportTop: CGFloat
  public internal(set) var fallbackIndex: Int
  public let fallbackMinY: CGFloat

  public init(
    identity: TiebaRowDiff.Entry.Identity,
    offsetFromViewportTop: CGFloat,
    fallbackIndex: Int,
    fallbackMinY: CGFloat
  ) {
    self.identity = identity
    self.offsetFromViewportTop = offsetFromViewportTop
    self.fallbackIndex = fallbackIndex
    self.fallbackMinY = fallbackMinY
  }
}
