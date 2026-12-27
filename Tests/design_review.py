"""从设计稿生成逐场景验收记录。源文件存在不代表界面验收通过。"""
import argparse
import csv
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
GROUPS = {
    'P0-': ['TiebaFeedRowModel+Typed'] * 2 + ['TiebaFeedRowLayout+Geometry',
        'TiebaPhotoBrowserSession', 'TiebaPhotoBrowserTypes', 'TiebaPostRowPlan+Inline',
        'TiebaPostRowText', 'TiebaFeedRowLayout+Geometry', 'TiebaPostListPageController',
        'TiebaMediaDimensions', 'TiebaKindListView+Prefetch', 'TiebaFeedAPI+Filter',
        'TiebaPostRowPlan+Inline', 'TiebaThreadViewController', 'TiebaSubpostsViewController',
        'TiebaExploreViewController', 'TiebaForumHeaderView', 'TiebaForumViewController+Action',
        'TiebaSignService', 'TiebaDesignSystem', 'TiebaReadingToolbar', 'TiebaForumCommon'],
    'P1-': ['TiebaHomeViewController+Part', 'TiebaRowPageDriver', 'TiebaHistoryViewController',
        'TiebaProfileUI', 'TiebaHotListComponents', 'TiebaLocalDraftEditor'],
    'E-': [None, 'TiebaNavigator', 'TiebaIdentityBackgroundView'],
    'M': ['TiebaForumHeaderView', 'TiebaReadingToolbar', 'TiebaNavigationShell'] +
        ['TiebaIdentityBackgroundView'] * 3,
    'C': ['TiebaHomeViewController+Part', 'TiebaThreadViewController+Action',
        'TiebaExploreFeedViewController+Action', 'TiebaSignService', 'TiebaSettingsRows',
        'TiebaSearchInputView', 'TiebaPostRowView+Action', 'TiebaSheetChrome',
        'TiebaStateContentView', 'TiebaPostRowView+Layout'],
    'A': ['TiebaEntrance', 'TiebaExploreViewController', 'TiebaSubpostsViewController',
        'TiebaReduceMotion', 'TiebaStatusPill', 'TiebaSceneHaptics'],
    'T': ['TiebaInteractivePopGuard', 'TiebaThreadViewController', 'TiebaPhotoBrowserSession',
        'TiebaPhotoBrowserSession', 'TiebaPhotoBrowserOverlay', 'TiebaInteractivePopGuard',
        'TiebaThreadViewController', 'TiebaShareSheet', 'TiebaFeedRowView+Accessibility'],
}

# 仅记录应在模拟器中复核的风险。留空实测字段，避免把代码入口误作运行证据。
CHECKS = {
    'P0-': [
        '标题去重与真实正文', '无标题换行、混排和旁白', '横竖图比例与详情对应',
        '截图两端及安全区', '长图起点与全景缩放', '分段测量、复制、旁白和查看器图序',
        '重复原图与首图去重', '横排、网格与末张访问', '失效图片过滤与返回锚点',
        '无尺寸及旧缓存首屏稳定性', '禁图、省流、压暗和原图切换', '来源删除、屏蔽与缺作者的旧缓存',
        '混排播放与投票刷新', '历史和消息定位及工具栏避让', '父楼交接与本地回复草稿，缺少回复提交接口',
        '横滑取消、连续切换和返回位置', '吧名交接、背景与悬浮按钮', '关注签到互斥、缺失数据和账号隔离',
        '弱网重试与换号中断', '最窄窗口、最大字号和辅助功能', '末楼滚出工具栏与明暗切换', '刷新排序后旧回调隔离'],
    'P1-': ['关注行的长按与签到热区', '旋转分屏后的段落锚点', '历史与失效收藏的撤销恢复',
            '资料编辑、登录及消息错误恢复，私信传输受限', '缺失排名、重复页与数据不足',
            '仅有本地图文草稿，缺少发帖、回复和附件上传、取消及单项重试接口'],
    'E-': ['仅合成样稿，客户端关闭，缺少作品标记和遮挡实测', 'Zoom 默认关闭，需验证离屏和手势取消',
           '需对照默认材质与 -TiebaIdentityMaterial C'],
    'M': ['交接阈值慢拖和唯一焦点', '极端底色下工具栏可读性', '切换标签后的账号与材质恢复',
          '运行中切换对比度与透明度', '迟到头像与缓存缺失', '窗口变化与背景覆盖范围'],
    'C': ['触摸移出与滚动取消', '服务端确认、慢网回滚与单次触觉', '重复卡片同步和计数宽度',
          '部分失败重试、未执行和未确认区分', '主题取消、字号示例与开关回退', '中文输入与乱序响应',
          '长按菜单互斥', '弹层中断、键盘与焦点恢复', '缓存、冷载和局部重试', '倍速复用、音频互斥、投票与 GIF 停止'],
    'A': ['冷载甩动与骨架退出', '反向拖动后的落页与滚动源', '父楼展开收起的阅读位置',
          '运行中更改运动与功耗设置', '提示计时器交错', '触觉关闭与自定义档位'],
    'T': ['多进度取消返回', '快速进退与收藏请求去重', '翻页后原图离屏的回退', '长图与全景转场构图',
          '缩放、关闭中断与玻璃恢复', '横滑首末边界及显式返回', '用户滚动后取消迟到定位',
          '分栏、弹窗锚点、指针和外接键盘', '旁白和开关控制的完整任务路径'],
}


def cases(folder):
    files = {p.stem: p.relative_to(ROOT).as_posix() for p in (ROOT / 'Sources/TiebaNative').rglob('*.swift')}
    targets = {f'{group}{n:02}': name for group, names in GROUPS.items() for n, name in enumerate(names, 1)}
    checks = {f'{group}{n:02}': note for group, notes in CHECKS.items() for n, note in enumerate(notes, 1)}
    if checks.keys() != targets.keys():
        raise ValueError(checks.keys() ^ targets.keys())
    seen = set()
    for prefix in ['03-', '06-']:
        doc, = folder.glob(prefix + '*.md')
        for line in doc.read_text().splitlines():
            fields = [v.strip() for v in line.strip('|').split('|')]
            if not re.fullmatch(r'(P[01]-|E-|[MCAT])\d\d', fields[0]):
                continue
            key, task, expected = fields
            if key in seen:
                raise ValueError(key)
            seen.add(key)
            name = targets[key]
            status = {'P1-06': '本地草稿已接入，缺少服务端发布链路', 'E-01': '未开放，缺少作品标记与对照证据',
                      'E-02': '实验默认关闭', 'E-03': '静态柔焦可选，待对照'}.get(key, '待运行验证')
            yield [key, task, expected, files[name] if name else 'Tests/DesignReview.html', status] + [''] * 7 + ['未验收 · ' + checks[key]]
    if seen != set(targets) or len(seen) != 62:
        raise ValueError(set(targets) ^ seen)


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--docs', type=Path, default=ROOT.parent / 'TiebaLite-设计研究')
    parser.add_argument('--out', type=Path, required=True)
    parser.add_argument('--fill-empty', action='store_true', help='仅补充没有结论和实测记录的已有项目')
    args = parser.parse_args()
    rows = list(cases(args.docs))
    if args.fill_empty:
        original = args.out.read_bytes()
        header, *existing = csv.reader(original.decode('utf-8-sig').splitlines(keepends=True))
        if len(existing) != len(rows) or len(header) != 13:
            raise ValueError('原清单结构已变化')
        for i, (old, new) in enumerate(zip(existing, rows)):
            if len(old) != 13 or old[:3] != new[:3]:
                raise ValueError(old[0])
            if any(old[5:]):
                rows[i] = old
            else:
                new[3] = old[3] or new[3]
                if old[4] != '缺少发布与草稿链路':
                    new[4] = old[4]
        if args.out.read_bytes() != original:
            raise ValueError('清单有并发编辑')
    with args.out.open('w' if args.fill_empty else 'x', encoding='utf-8-sig', newline='') as f:
        writer = csv.writer(f, lineterminator='\n')
        writer.writerow(header if args.fill_empty else ['编号', '操作', '预期', '代码检查入口', '初始状态', '设备和系统', '版本',
                         '偏好和环境', '对照条件', '完成路径', '取消路径', '异常及性能实测', '结论'])
        writer.writerows(rows)
    print(len(rows), 'cases')
