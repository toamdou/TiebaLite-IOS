"""核对 00–10 的范围与 82 项静态证据。不会改写验收表或给交互打通过标记。"""
from pathlib import Path
import re
from design_review import ROOT, cases

# 行号随版本漂移，按符号查找。冒号前为默认入口以外的 Swift 文件简称。
RULES = """
P0-01 normalized(body)==normalized(titleText)
P0-02 titleText PostRowPlan+Geometry:titleFrame
P0-03 singleMediaHeight
P0-04 applySafeArea
P0-05 isLongImage
P0-06 layoutOrderedBody PostRowView+Action:updateReadingOrder
P0-07 indexedContent
P0-08 gridMetrics stripHeight
P0-09 presentImageBrowser PhotoBrowserSession:sourceFrameProvider
P0-10 validated
P0-11 stripPrefetchRange PostPreferences:imageLoadType
P0-12 sanitized
P0-13 layoutPollCard layoutOrderedBody
P0-14 restoreReadingPosition PostListPageController:anchorRestorer
P0-15 expandParentContext LocalDraftEditor:save
P0-16 syncScrollView lastNotifiedPageIndex
P0-17 compactVoiceOverThreshold
P0-18 beginSingle markSigned
P0-19 syncAccount unconfirmed
P0-20 textStyle
P0-21 pinToBottom
P0-22 cancelImageWork
P1-01 cancelTracking accessibilityCustomActions
P1-02 updateWidth ReadingPosition:locate
P1-03 undoDeletion
P1-04 installIdentityBackground
P1-05 rankText
P1-06 save failedPhoto
E-01 合成作品
E-02 forumAvatarZoom
E-03 TiebaIdentityMaterial
M01 visible/(lineHeight*0.5)
M02 pinToBottom NavigationShell:syncContentScrollView
M03 trackedContentScrollView
M04 reduceTransparencyStatusDidChangeNotification
M05 revision requested
M06 clampedToExtent
C01 onTrackingChanged
C02 toggleCollect FavoriteChanges:pending
C03 mergePending
C04 signBatch unconfirmed
C05 sliderChanged initialValue
C06 markedTextRange SearchViewController+Data:Task.isCancelled
C07 contextMenuInteraction
C08 keyCommands
C09 retryButton
C10 AudioPillView:commitScrub InlineVideoView:scheduleAutoplayIfNeeded
A01 cancel
A02 scrollsToTop accessibilityElementsHidden
A03 expandParentContext
A04 allowsDecorations
A05 generation==token
A06 setEnabled
T01 blocksPop
T02 syncFavoriteChange
T03 rememberVisibleSources sourceFrameProvider
T04 transitionSource
T05 accessibilityElementsHidden
T06 adjustedContentInset
T07 isDragging KindListView+Layout:dragGeneration
T08 popoverPresentationController
T09 updateAccessibilityElements
X01 FollowedForums:dayKey ForumViewController+Action:beginSingle
X02 HomeViewController+Part:accessibilityCustomActions
X03 SignService:needsVerification SignService:unconfirmed
X04 ForumHeaderView:compactVoiceOverThreshold
X05 FeedRowInteraction:metaAuthorFrame FeedRowView+Accessibility:metaAuthorFrame
X06 ExploreViewController:scrollsToTop
X07 FeedRowModel+Typed:!summary.truncated
X08 NavigationShell:trackedContentScrollView PostListPageController:syncContentScrollView
X09 PostRowPlan+Inline:edgeToEdgeImage
X10 KindListView+Layout:restoredLineY ReadingPosition:approximate
X11 ThreadViewController:anchor.restore() SubpostsViewController:expandParentContext
X12 KindListView:speakScreenStatusDidChangeNotification PostRowView+Action:updateReadingOrder
X13 InlineVideoView:isVideoAutoplayEnabled GIFPlayer+Pause:animatedImagesEnabled MediaVisibilityPolicy:startThreshold
X14 GIFPlayer+Pause:reasons ThreadMediaCoordinator:modalSuspended
X15 IdentityBackgroundView:retries IdentityBackgroundView:recent.removeFirst()
X16 FavoriteChanges:finish ThreadViewController+Action:syncFavoriteChange
X17 PhotoBrowserSession:sourceFrameProvider PhotoBrowserOverlay:accessibilityElementsHidden
X18 SearchViewController+Data:markedTextRange SettingsRows:initialValue
X19 WebViewController:handleGoBack ThreadStoreViewController:sessionGeneration
X20 IdentityBackgroundView:plain MetricWindows:maximumPeakBytes
"""
DOCS = ROOT.parent / 'TiebaLite-设计研究'
def audit():
    docs = {}
    for i in range(11):
        path, = DOCS.glob(f'{i:02}-*.md')
        docs[i] = path.read_text()
        assert docs[i].strip().startswith('#'), path
    rows = {r[0]: r[3] for r in cases(DOCS)}
    extra = re.findall(r'^\|(X\d\d)\s*·', docs[10], re.M)
    assert len(extra) == 20 and len(set(extra)) == 20
    files = {p.stem[5:]: p for p in (ROOT/'Sources/TiebaNative').rglob('Tieba*.swift')}
    seen, missing = set(), []
    for line in RULES.strip().splitlines():
        key, *rules = line.split()
        assert key not in seen and rules
        seen.add(key)
        for rule in rules:
            name, sep, token = rule.partition(':')
            path = files.get(name) if sep else ROOT/rows[key]
            if not path or not path.is_file() or (token if sep else name) not in re.sub(r'\s+', '', path.read_text()):
                missing.append((key,rule))
    assert seen == rows.keys() | set(extra), seen ^ (rows.keys() | set(extra))
    if missing:
        raise SystemExit(f'需复核的代码入口 {missing}')
    print(f'{len(docs)} 份文档，{len(seen)} 项代码入口齐全。未执行界面验收。')

if __name__ == '__main__':
    audit()
