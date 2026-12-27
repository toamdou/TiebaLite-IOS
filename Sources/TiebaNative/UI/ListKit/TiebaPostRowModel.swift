// 从 TiebaPostRowMetrics.swift 拆出（H10 千行文件拆分）：行模型 + 显示偏好 + 屏蔽过滤 + 工具条模型。
// 纯搬运：整类型逐字搬走（不改访问级、不改一行逻辑）。

// MARK: - 显示偏好（每次整页 prepare 现读，过渡期只读共享偏好）

import UIKit
import Nuke

// MARK: - 屏蔽过滤（BlockManager.shouldBlockContent / shouldBlockUser 的原生等价）

struct TiebaPostMediaPlaceholder: Sendable {
  var icon: String
  var text: String
}

// MARK: - 帖子页内容身份

/// 楼层在两次发布之间的稳定身份：用帖子内容指纹再走 TiebaRowDiff 的跨进程混合器，
/// 不依赖 Swift Hasher（每进程随机种子）。纯追加时前缀 identity 不变，列表才能复用
/// 帧高缓存并让 diffable 只处理增量。
enum TiebaPostRowIdentity {
  nonisolated static func make(
    _ post: TiebaThreadPost,
    fingerprint: String? = nil
  ) -> TiebaRowDiff.Entry.Identity {
    let content = fingerprint ?? postFingerprint(post)
    let value = TiebaRowDiff.fingerprint(of: [
      "id": post.id,
      "content": content,
    ])
    return TiebaRowDiff.Entry.Identity(fingerprint: value, ordinal: 0)
  }

  private nonisolated static func postFingerprint(_ post: TiebaThreadPost) -> String {
    // 与行模型复用/发布同源指纹，避免身份与模型指纹两套口径（帖子内容/子楼/媒体/
    // 账号态任一变化都必须让 diffable 看见）。
    TiebaPostRowFingerprint.make(post)
  }
}

// MARK: - 行模型

final class TiebaPostRowModel: @unchecked Sendable {
  let pageKey: String
  let index: Int
  /// 进帖转场的配对来源（只有主贴卡有值；由帖子页按 threadId 传入）。
  /// 存 threadId 而不是拼好的 id：卡片与图片两条配对线都从它派生。
  let heroThreadId: String?
  let post: TiebaThreadPost
  let isMain: Bool
  let isLz: Bool
  let canDelete: Bool
  let threadAuthorId: String
  private(set) var toolbar: TiebaPostToolbarModel?

  /// 翻页只改工具栏页码时用它就地换工具栏：行高与 plan 都不变，不必整行重建 + 重测
  /// （配合 TiebaThreadViewController.rebuild 里把 pageLabel 移出 toolbarFingerprint）。
  func updateToolbar(_ next: TiebaPostToolbarModel?) {
    toolbar = next
  }
  let preferences: TiebaPostPreferences
  let blockFilter: TiebaPostBlockFilter
  let palette: TiebaFeedRowPalette
  let containerWidth: CGFloat
  let viewportHeight: CGFloat
  let measuredHeight: CGFloat
  let plan: TiebaPostRowPlan
  /// 主贴卡标题原文（回复行为空）。**必须留**：同步补测要按新宽度用同一份输入重建模型，
  /// 少了它就重建不出同一张卡（原来它只是 init 的形参、用完即弃）。
  let sourceTitle: String
  /// 楼中楼页子回复紧凑档，使用与帖子页回复相同的头像列。
  let compactReply: Bool
  /// 楼中楼页父楼是否「展开全文」（只对 role == .context 生效；默认 5 行）。
  let contextExpanded: Bool

  let avatarURL: URL?
  let nameText: String
  let metaText: String
  let levelText: String?
  /// 放不下时的退档（「Lv.5」），见 TiebaPostRowPlan 的徽标测量。
  let levelShortText: String?
  let levelColor: UIColor?
  let images: [TiebaThreadImage]
  let imagesHidden: Bool
  let videoPlaceholder: TiebaPostMediaPlaceholder?
  let forumName: String
  let showsBlockedTip: Bool
  /// 主贴卡标题（回复行为 nil）。不带前景色：颜色走 titleLabel.textColor 现取色板，
  /// 与已知主贴占位卡同一套（主题切换时两者同时变色）。
  let titleText: NSAttributedString?

  private let textBuild: TiebaPostTextBuild
  private let subPostBuilds: [TiebaPostTextBuild]
  private let cachedText: NSAttributedString?
  private let cachedSubTexts: [NSAttributedString?]

  /// 表情图到达后的"占位图 → 真图"版本（见 upgradeTexts()）。
  /// nonisolated(unsafe)+锁：写发生在主线程的表情回调，读可能来自行视图的贴模型。
  private let upgradeLock = NSLock()
  nonisolated(unsafe) private var upgraded: (text: NSAttributedString?, subs: [NSAttributedString?])?
  /// 已经嵌进富文本的表情 src 集合（正文 / 每条楼中楼分开记）：判断这次回调带来了
  /// 哪一部分的新表情，只重建真正变化的那部分。suppose body 与 sub 含同名表情，
  /// 到达时两部分都会各自判定变化并重建。
  nonisolated(unsafe) private var embeddedTextEmoticons: Set<String> = []
  nonisolated(unsafe) private var embeddedSubEmoticons: [Set<String>] = []
  /// 表情升级后重排出的 layout（按文本身份+宽度校验）：模型被再次绑定时直接贴，
  /// 避免滚回已升级楼层时又在主线程同步跑一次 CoreText。
  nonisolated(unsafe) private var upgradedContentLayout: TiebaTextNodeLayout?
  nonisolated(unsafe) private var upgradedSubPostLayouts: [TiebaTextNodeLayout?] = []

  var contentText: NSAttributedString? { upgraded?.text ?? cachedText }
  var subPostTexts: [NSAttributedString?] { upgraded?.subs ?? cachedSubTexts }

  /// 本行引用、但当前还没进富文本的表情。
  ///
  /// ⚠️ 这里不能写成"升级过就返回空"。TiebaEmoticonCache.load 对**每个 URL 各回调一次**
  /// （见它的文档注释：命中内存缓存、被别的楼层在途的 URL 也会回调），所以一行有 N 个表情
  /// 就有 N 次回调。首个回调后若把 missing 报空、同时把富文本固化，后到的表情既不会触发重建、
  /// 也不会再被请求 —— 一行 3 个表情最终只会显示第 1 个。
  /// 返回"仍未嵌入"的差集才是真话，也让重复调用 load 变成幂等（Nuke 按 URL 合并 + 内存缓存）。
  var missingEmoticons: [String] {
    let all = self.allEmoticonSources
    upgradeLock.lock()
    defer { upgradeLock.unlock() }
    var embedded = embeddedTextEmoticons
    for part in embeddedSubEmoticons { embedded.formUnion(part) }
    return all.filter { !embedded.contains($0) }
  }

  /// 本行引用的全部表情 src（不可变，锁外也能算）。
  private var allEmoticonSources: [String] {
    textBuild.missingEmoticons + subPostBuilds.flatMap(\.missingEmoticons)
  }

  /// 表情图到达后按部分重建正文 / 楼中楼（尺寸不变，行高不变）。**结果缓存回模型**。
  ///
  /// 重建条件：这一部分**确实带来了新表情**。两个极端都要避开 ——
  ///   · "首个回调即固化"：后到的表情永远进不来（原来的写法）；
  ///   · "每次回调都重建"：一行 N 个表情白重建 N−1 次正文（正文排版是列表里最贵的一笔）。
  /// 正文与每条楼中楼分别比较到达集合：只有正文表情到达时才重建正文，某条楼中楼
  /// 表情到达时只重建那一条，不连带重建整页楼中楼。
  func upgradeTexts() -> (text: NSAttributedString?, subs: [NSAttributedString?]) {
    // 纯缓存读，放锁外算，避免在持锁期间做 ImageCache 查询。
    let arrivedText = Set(
      textBuild.missingEmoticons.filter { TiebaEmoticonCache.shared.image(src: $0) != nil })
    let arrivedSubs: [Set<String>] = subPostBuilds.map { build in
      Set(build.missingEmoticons.filter { TiebaEmoticonCache.shared.image(src: $0) != nil })
    }

    upgradeLock.lock()
    defer { upgradeLock.unlock() }
    if embeddedSubEmoticons.count != subPostBuilds.count {
      embeddedSubEmoticons = Array(repeating: [], count: subPostBuilds.count)
    }
    let textChanged = arrivedText != embeddedTextEmoticons
    var changedSubs: [Int] = []
    for idx in subPostBuilds.indices where arrivedSubs[idx] != embeddedSubEmoticons[idx] {
      changedSubs.append(idx)
    }
    // 没有任何新表情可嵌：直接复用（没升级过就走原始建模型时的 cachedText/cachedSubTexts）。
    guard textChanged || !changedSubs.isEmpty else {
      if let upgraded { return upgraded }
      return (text: cachedText, subs: cachedSubTexts)
    }
    embeddedTextEmoticons = arrivedText
    for idx in changedSubs { embeddedSubEmoticons[idx] = arrivedSubs[idx] }
    var nextText = upgraded?.text ?? cachedText
    if textChanged {
      nextText = rebuiltText() ?? cachedText
    }
    var nextSubs = upgraded?.subs ?? cachedSubTexts
    if !changedSubs.isEmpty {
      if nextSubs.count < cachedSubTexts.count {
        nextSubs = cachedSubTexts
      }
      for idx in changedSubs where nextSubs.indices.contains(idx) {
        nextSubs[idx] = rebuiltSubText(at: idx) ?? cachedSubTexts[idx]
      }
    }
    let built = (text: nextText, subs: nextSubs)
    upgraded = built
    return built
  }

  /// 表情图到达后重建（尺寸不变，行高不变）。
  func rebuiltText() -> NSAttributedString? {
    TiebaPostRowText.build(
      post,
      preferences: preferences,
      blockFilter: blockFilter,
      palette: palette,
      isNestedReply: compactReply
    ).attributed
  }

  /// 表情图到达后重建单条楼中楼预览（尺寸不变、行高不变）。
  private func rebuiltSubText(at index: Int) -> NSAttributedString? {
    guard post.subPosts.indices.contains(index) else { return nil }
    let sub = post.subPosts[index]
    let content = TiebaPostRowText.buildContent(
      sub.content,
      preferences: preferences,
      blockFilter: blockFilter,
      palette: palette,
      isSubPost: true
    ).build.attributed
    return TiebaPostRowText.subPostLine(
      name: sub.displayName,
      content: content,
      palette: palette,
      scale: Double(preferences.fontScaleClamped)
    )
  }

  // MARK: - 表情升级后 layout 回存（避免复用/重配时主线程二次 CoreText）

  private func layoutMatches(
    _ layout: TiebaTextNodeLayout,
    text: NSAttributedString,
    width: CGFloat
  ) -> Bool {
    abs(layout.constrainedSize.width - width) < 0.5
      && (layout.attributedString === text || layout.attributedString?.isEqual(to: text) == true)
  }

  func layoutForContent(text: NSAttributedString, width: CGFloat) -> TiebaTextNodeLayout? {
    if let layout = plan.contentLayout, layoutMatches(layout, text: text, width: width) {
      return layout
    }
    upgradeLock.lock()
    let cached = upgradedContentLayout
    upgradeLock.unlock()
    if let layout = cached, layoutMatches(layout, text: text, width: width) {
      return layout
    }
    return nil
  }

  func layoutForSubPost(
    text: NSAttributedString,
    width: CGFloat,
    index: Int
  ) -> TiebaTextNodeLayout? {
    if plan.subPostLayouts.indices.contains(index),
      let layout = plan.subPostLayouts[index],
      layoutMatches(layout, text: text, width: width)
    {
      return layout
    }
    upgradeLock.lock()
    let cached = upgradedSubPostLayouts.indices.contains(index)
      ? upgradedSubPostLayouts[index] : nil
    upgradeLock.unlock()
    if let layout = cached, layoutMatches(layout, text: text, width: width) {
      return layout
    }
    return nil
  }

  func storeUpgradedContentLayout(_ layout: TiebaTextNodeLayout?) {
    upgradeLock.lock()
    upgradedContentLayout = layout
    upgradeLock.unlock()
  }

  func storeUpgradedSubPostLayout(_ layout: TiebaTextNodeLayout?, at index: Int) {
    upgradeLock.lock()
    if upgradedSubPostLayouts.count != subPostBuilds.count {
      upgradedSubPostLayouts = Array(repeating: nil, count: subPostBuilds.count)
    }
    if upgradedSubPostLayouts.indices.contains(index) {
      upgradedSubPostLayouts[index] = layout
    }
    upgradeLock.unlock()
  }

  /// 同一份输入换宽度重测（同步补测用）。刻意**重跑 init** 而不是按比例缩放高度：
  /// 换行/裁切/退档徽标都随宽度变化，缩放出来的高度与真实排版对不上，等于换了个假高度。
  func remeasured(containerWidth: CGFloat) -> TiebaPostRowModel {
    TiebaPostRowModel(
      pageKey: pageKey,
      index: index,
      post: post,
      isMain: isMain,
      canDelete: canDelete,
      threadAuthorId: threadAuthorId,
      toolbar: toolbar,
      preferences: preferences,
      blockFilter: blockFilter,
      palette: palette,
      forumName: forumName,
      containerWidth: containerWidth,
      viewportHeight: viewportHeight,
      title: sourceTitle,
      heroThreadId: heroThreadId,
      compactReply: compactReply,
      contextExpanded: contextExpanded
    )
  }

  /// 父楼「展开全文」：只翻转展开状态，其余输入原样重建（plan 随之按不限行重测）。
  /// 父楼模型只有一个，展开后的句柄交给 Subposts 页的 `parentModel` 替换。
  func withContextExpanded(_ expanded: Bool) -> TiebaPostRowModel {
    TiebaPostRowModel(
      pageKey: pageKey,
      index: index,
      post: post,
      isMain: isMain,
      canDelete: canDelete,
      threadAuthorId: threadAuthorId,
      toolbar: toolbar,
      preferences: preferences,
      blockFilter: blockFilter,
      palette: palette,
      forumName: forumName,
      containerWidth: containerWidth,
      viewportHeight: viewportHeight,
      title: sourceTitle,
      heroThreadId: heroThreadId,
      compactReply: compactReply,
      contextExpanded: expanded
    )
  }

  init(
    pageKey: String,
    index: Int,
    post: TiebaThreadPost,
    isMain: Bool,
    canDelete: Bool,
    threadAuthorId: String,
    toolbar: TiebaPostToolbarModel?,
    preferences: TiebaPostPreferences,
    blockFilter: TiebaPostBlockFilter,
    palette: TiebaFeedRowPalette,
    forumName: String,
    containerWidth: CGFloat,
    viewportHeight: CGFloat = 0,
    title: String = "",
    heroThreadId: String? = nil,
    compactReply: Bool = false,
    contextExpanded: Bool = false
  ) {
    self.pageKey = pageKey
    self.index = index
    self.post = post
    self.isMain = isMain
    self.sourceTitle = title
    self.compactReply = compactReply
    self.contextExpanded = contextExpanded
    self.isLz = !post.authorId.isEmpty && post.authorId != "0" && post.authorId == threadAuthorId
    self.canDelete = canDelete
    self.threadAuthorId = threadAuthorId
    self.toolbar = toolbar
    self.preferences = preferences
    self.blockFilter = blockFilter
    self.palette = palette
    self.containerWidth = TiebaLayout.quantize(containerWidth)
    self.viewportHeight = viewportHeight
    self.forumName = forumName
    self.heroThreadId = heroThreadId
    self.images = post.images
    self.imagesHidden = preferences.hideMedia
    self.videoPlaceholder = TiebaPostRowLayout.mediaPlaceholder(
      hasVideo: TiebaPostRowText.video(post) != nil,
      preferences: preferences
    )

    let build = TiebaPostRowText.build(
      post,
      preferences: preferences,
      blockFilter: blockFilter,
      palette: palette,
      isNestedReply: compactReply
    )
    self.textBuild = build
    self.showsBlockedTip = build.hasBlockedTip
    let previews = post.subPosts.prefix((isMain && toolbar == nil) || compactReply ? 0 : TiebaPostRowLayout.previewLimit)
    self.subPostBuilds = previews.map {
      TiebaPostRowText.buildContent(
        $0.content,
        preferences: preferences,
        blockFilter: blockFilter,
        palette: palette,
        isSubPost: true
      ).build
    }
    self.cachedText = build.attributed
    // 楼中楼预览每行 = 名字 + 冒号 + 正文合成一条富文本（见 TiebaPostRowText.subPostLine：
    // 两个排版引擎分行画名字/正文时首行基线对不齐、冒号还会重复）。
    let subScale = Double(preferences.fontScaleClamped)
    self.cachedSubTexts = zip(post.subPosts, subPostBuilds).map { sub, build in
      TiebaPostRowText.subPostLine(
        name: sub.displayName, content: build.attributed, palette: palette, scale: subScale)
    }
    self.avatarURL = TiebaSimpleRowParser.avatarURL(post.authorPortrait)
    let displayName = post.displayName
      .tiebaWithoutReplacementCharacters
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let baseName = displayName.isEmpty ? "吧友" : displayName
    // "显示两个用户名"必须并入测量串：否则 plan 按单用户名测宽/测高，视图再拼
    // "@作者" 就会截断或裁行（测多少画多少不变量）。
    let authorName = post.authorName
      .tiebaWithoutReplacementCharacters
      .trimmingCharacters(in: .whitespacesAndNewlines)
    self.nameText =
      preferences.showBothUsername && !authorName.isEmpty
        && authorName != baseName && authorName != displayName
      ? "\(baseName) @\(authorName)"
      : baseName
    self.levelShortText =
      preferences.showLevelBadge && post.authorLevel > 0 ? "Lv.\(post.authorLevel)" : nil
    // 头衔（User.level_name，随作者下发）：只在开关打开且徽标在时接在 Lv 后面。
    // ⚠️ 变量名不许叫 title —— 本 init 有个 title 参数（主贴卡的帖名），
    // 撞名会把卡片标题顶成头衔（2026-09-18 用户复报的"主贴卡标题变成等级标记"）。
    let levelTitle = post.authorLevelName.trimmingCharacters(in: .whitespacesAndNewlines)
    self.levelText =
      preferences.showLevelTitle && !levelTitle.isEmpty && self.levelShortText != nil
      ? "\(self.levelShortText ?? "") \(levelTitle)"
      : self.levelShortText
    self.levelColor = TiebaPostRowLayout.levelColor(post.authorLevel)
    self.metaText = TiebaPostRowLayout.metaText(
      post: post,
      isMain: isMain && toolbar != nil,
      preferences: preferences
    )
    self.likeText = post.agreeNum > 0 ? TiebaForumFormat.count(post.agreeNum) : ""
    // 标题字体/行高走独立的 preferences.titleScale；正文 build/plan 仍只读
    // fontScaleClamped。这样标题字号滑杆不会改正文/回复/楼中楼的测量。
    if isMain, !title.isEmpty {
      let titleScale = preferences.titleScaleClamped
      let titleFont = TiebaPostRowLayout.titleFont(scale: titleScale)
      self.titleText = TiebaSimpleText.makeAttributed(
        text: title,
        font: titleFont,
        lineHeight: max(ceil(titleFont.lineHeight), TiebaPostRowLayout.titleLineHeight(scale: titleScale)),
        truncating: false
      )
    } else {
      self.titleText = nil
    }
    // plan 只依赖上面这些已就位的值（自身尚未初始化完，不能把 self 传出去）。
    let plan = TiebaPostRowPlan(TiebaPostRowPlanInputs(
      containerWidth: self.containerWidth,
      viewportHeight: viewportHeight,
      canLoadImages: preferences.imageLoadType != "all_no",
      isMain: isMain,
      post: post,
      titleText: self.titleText,
      nameText: self.nameText,
      forumName: self.forumName,
      levelText: self.levelText,
      levelShortText: self.levelShortText,
      isLz: self.isLz,
      metaText: self.metaText,
      likeText: self.likeText,
      contentText: build.attributed,
      blocks: build.blocks,
      subPostTexts: self.cachedSubTexts,
      showsBlockedTip: build.hasBlockedTip,
      hairline: preferences.hairline,
      fontScale: Double(preferences.fontScaleClamped),
      images: self.images,
      imagesHidden: self.imagesHidden,
      imagesGrid: preferences.imagesGrid,
      videoPlaceholder: self.videoPlaceholder,
      toolbar: toolbar,
      contextExpanded: contextExpanded,
      compactReply: compactReply
    ))
    self.plan = plan
    self.measuredHeight = plan.rowHeight
  }

  /// 单行替换（点赞/取消只改本行状态）：页/行/配色/偏好等全部沿用旧模型，只换
  /// post。整页 publish 会把每层楼的富文本装配与 TextKit 测量全部重跑一遍。
  convenience init(replacing model: TiebaPostRowModel, post: TiebaThreadPost) {
    self.init(
      pageKey: model.pageKey,
      index: model.index,
      post: post,
      isMain: model.isMain,
      canDelete: model.canDelete,
      threadAuthorId: model.threadAuthorId,
      toolbar: model.toolbar,
      preferences: model.preferences,
      blockFilter: model.blockFilter,
      palette: model.palette,
      forumName: model.forumName,
      containerWidth: model.containerWidth,
      viewportHeight: model.viewportHeight,
      title: model.sourceTitle,
      heroThreadId: model.heroThreadId,
      compactReply: model.compactReply,
      contextExpanded: model.contextExpanded
    )
  }

  let likeText: String
}

/// 主贴行底部的回复工具栏（原 ThreadHeader 的 Reply Toolbar）。
struct TiebaPostToolbarModel: Sendable {
  var replyNum = 0
  var pageLabel: String?
  var seeLz = false
  var sort: TiebaThreadSort = .hot
}
