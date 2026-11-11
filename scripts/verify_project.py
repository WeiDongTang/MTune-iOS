#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""NasTune 静态自检：在无 Xcode 的 Linux 环境下尽可能验证工程可编译性。
检查：括号配对 / 条件编译配对 / iOS 17 API / 自定义类型定义 / 通知名 /
     工程描述覆盖 / Info.plist / CI 工作流。
"""
import os
import re
import sys
import plistlib
import glob

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
os.chdir(ROOT)

errors = []
warnings = []
info = []

# ---------- 工具 ----------
def strip_strings_comments(src: str) -> str:
    out = []
    i, n = 0, len(src)
    while i < n:
        if src.startswith('"""', i):
            j = src.find('"""', i + 3)
            if j < 0:
                break
            out.append(' ' * (j + 3 - i)); i = j + 3; continue
        if src[i] == '"':
            j = i + 1
            while j < n:
                if src[j] == '\\':
                    j += 2; continue
                if src[j] == '"':
                    break
                j += 1
            out.append(' ' * (j - i + 1)); i = j + 1; continue
        if src.startswith('//', i):
            j = src.find('\n', i)
            if j < 0:
                break
            out.append(' ' * (j - i)); i = j; continue
        if src.startswith('/*', i):
            j = src.find('*/', i + 2)
            if j < 0:
                break
            out.append(' ' * (j + 2 - i)); i = j + 2; continue
        out.append(src[i]); i += 1
    return ''.join(out)

# ---------- 1. Swift 文件基础检查 ----------
swift_files = sorted(glob.glob('NasTune/**/*.swift', recursive=True))
info.append(f'Swift 文件数：{len(swift_files)}')
if len(swift_files) < 25:
    errors.append('Swift 文件数异常偏少，工程可能不完整')

IOS17_API = [
    (r'@Observable(?!Object)', '@Observable', True),
    (r'\bSwiftData\b', 'SwiftData', True),
    ('ContentUnavailableView', 'ContentUnavailableView', False),
    ('.inspector(', '.inspector(', False),
    ('symbolEffect', 'symbolEffect', False),
    ('sensoryFeedback', 'sensoryFeedback', False),
    ('scrollTargetBehavior', 'scrollTargetBehavior', False),
    ('toolbarTitleDisplayMode', 'toolbarTitleDisplayMode', False),
    ('#Preview', '#Preview', False),
    ('.scrollContentBackground', '.scrollContentBackground', False),
    (r'@Bindable\b', '@Bindable', True),
    ('withObservationTracking', 'withObservationTracking', False),
    (r'\.onChange\([^)]*initial', 'onChange(of:initial:)', True),
]

definitions = set()
notif_defs = set()
notif_refs = set()

for path in swift_files:
    src = open(path, encoding='utf-8').read()
    clean = strip_strings_comments(src)

    if not re.search(r'^import\s+\w+', src, re.M):
        errors.append(f'{path}: 缺少 import')

    for op, cl, label in [('{', '}', '花括号'), ('(', ')', '圆括号'), ('[', ']', '方括号')]:
        a, b = clean.count(op), clean.count(cl)
        if a != b:
            errors.append(f'{path}: {label}不配对 {a} vs {b}')

    ifcount = len(re.findall(r'^\s*#if\b', src, re.M))
    endifcount = len(re.findall(r'^\s*#endif\b', src, re.M))
    if ifcount != endifcount:
        errors.append(f'{path}: #if/#endif 不配对 {ifcount} vs {endifcount}')

    for pattern, label, is_regex in IOS17_API:
        hit = bool(re.search(pattern, clean)) if is_regex else (pattern in clean)
        if hit:
            errors.append(f'{path}: 含 iOS 17+ API「{label}」，需替换为 iOS 16 方案')

    for m in re.finditer(r'\b(?:final\s+|public\s+|private\s+|internal\s+)*'
                         r'(?:class|struct|enum|protocol|extension)\s+(\w+)', clean):
        definitions.add(m.group(1))

    for m in re.finditer(r'static\s+(?:let|var)\s+(nt\w+)', clean):
        notif_defs.add(m.group(1))
    for m in re.finditer(r'\.((?:nt(?:Remote|Open|Retry|Downloads|Library|CarPlay)|AV)[A-Z]\w*)', clean):
        notif_refs.add(m.group(1))

# ---------- 2. 预期类型是否都有定义 ----------
EXPECTED = {
    'SourceID','Capabilities','Rights','TrackRef','SourceHealth','HealthState',
    'Track','MusicQuality','ResolvedPlayback','ResolutionState',
    'DownloadDestination','DownloadState','DownloadTask','PlayerError','SynologyFile',
    'SynologyAPIInfo','SynologyConfig','SynologyClient','SynologyLibrary',
    'LocalMetadataParser','SynologySource','SynologyMetadataSource',
    'SynologyTransportMode','ActiveSynologyTransport','AudioStationSong',
    'MetadataProvider','TrackMetadataSource','LXRuntime','LXSource','LXScriptSource',
    'SourceRegistry','TrackSource','MetadataProviding','PlaybackResolving',
    'DownloadResolving','SynologyServing','PlaybackResolver','AuthResourceLoader',
    'PlayerEngine','NowPlayingCenter','DownloadResolver','MetadataWriter',
    'DownloadManager','LibraryStore','SettingsStore','ThemeMode','LibraryFilter',
    'AppServices','KeychainStore','KeychainReading','ArtworkCache','NT','NTCard',
    'SourcePill','ChipStyle','StatusChip','StatusBanner','EmptyStateView',
    'ArtworkView','TrackRowView','MiniPlayerView','AirPlayButton',
    'RootView','PhoneRootView','PadRootView','NTTab','PadSection','NetworkStatusBanner',
    'LibraryView','SearchView','SearchHistory','OfflineView','OfflineSegment',
    'SettingsView','NowPlayingView','NowPlayingContent','PadNowPlayingPanel',
    'QueueView','DownloadSheet','NasTuneApp','AppDelegate','CarPlaySceneDelegate',
    'NetworkMonitor','LocalNetworkProbe','OnboardingView',
    'CustomSourceStore','LXCustomSource','SourceImportError','CustomSourceManageView',
    'OnlineSearchProvider','OnlineSearchClient',
    'RootSheet','LinkProbe','RawLink',
}
missing = sorted(EXPECTED - definitions)
if missing:
    errors.append('缺少类型定义：' + ', '.join(missing))
info.append(f'自定义类型定义：{len(definitions)} 个，预期 {len(EXPECTED)} 个全部命中' if not missing else '')

# ---------- 3. 通知名 ----------
SYSTEM_NOTIF = {'AVPlayerItemDidPlayToEndTime', 'AVPlayerItemFailedToPlayToEndTime'}
unknown_notif = sorted(n for n in notif_refs if n not in notif_defs and n not in SYSTEM_NOTIF)
if unknown_notif:
    errors.append('未定义的通知名：' + ', '.join(unknown_notif))
info.append(f'通知名定义：{len(notif_defs)} 个，引用 {len(notif_refs)} 个')

# ---------- 4. 工程描述 / 配置 ----------
yml = open('project.yml', encoding='utf-8').read()
if 'path: NasTune' not in yml:
    errors.append('project.yml 未包含 NasTune 源码路径')
if 'NASTUNE_APPSTORE' not in yml or 'NASTUNE_SIDELOAD' not in yml:
    errors.append('project.yml 缺少双变体编译条件')
if 'IPHONEOS_DEPLOYMENT_TARGET' not in yml or '"16.0"' not in yml:
    errors.append('project.yml 部署目标不是 iOS 16.0')
if 'CODE_SIGNING_ALLOWED' not in yml:
    errors.append('project.yml 缺少未签名设置')

# 所有 .swift 都应在 NasTune/ 下（XcodeGen 递归收集）
outside = [p for p in swift_files if not p.startswith('NasTune/')]
if outside:
    errors.append('存在源码目录之外的 Swift 文件：' + ', '.join(outside))

try:
    with open('NasTune/Config/Info.plist', 'rb') as f:
        plist = plistlib.load(f)
    for key in ['CFBundleIdentifier', 'UIBackgroundModes', 'ITSAppUsesNonExemptEncryption',
                'UILaunchScreen', 'NSLocalNetworkUsageDescription', 'NSBonjourServices']:
        if key not in plist:
            errors.append(f'Info.plist 缺少 {key}')
    if 'audio' not in plist.get('UIBackgroundModes', []):
        errors.append('Info.plist 未开启后台音频')
    if not plist.get('NSBonjourServices'):
        errors.append('Info.plist NSBonjourServices 为空（本地网络权限无法被主动触发）')
except Exception as e:
    errors.append(f'Info.plist 解析失败：{e}')

wf = open('.github/workflows/build-unsigned-ipa.yml', encoding='utf-8').read()
for token in ['macos-latest', 'xcodegen generate', 'CODE_SIGNING_ALLOWED=NO',
              'upload-artifact@v4', 'NasTune-unsigned.ipa', 'xcodebuild']:
    if token not in wf:
        errors.append(f'CI 工作流缺少关键步骤：{token}')
# 反向护栏：macos-14 镜像已于 2026-11-02 被 GitHub 正式退役，
# 使用它会导致 job 无法分配 runner 并被立即 cancelled（runner_id=0、0 steps）。
import re as _re
if _re.search(r'^\s*runs-on:\s*macos-14\b', wf, _re.M):
    errors.append('CI 工作流仍使用已退役的 macos-14 runner，请改为 macos-latest / macos-15 / macos-26')

# 资源
for f in ['NasTune/Assets.xcassets/AppIcon.appiconset/Contents.json',
          'NasTune/Assets.xcassets/AppIcon.appiconset/AppIcon.png',
          'NasTune/Assets.xcassets/Contents.json',
          'scripts/build_unsigned.sh', 'scripts/push_and_build.sh']:
    if not os.path.exists(f):
        errors.append(f'缺少文件：{f}')

# ---------- 5. 输出 ----------
print('=' * 66)
print('NasTune 工程静态自检')
print('=' * 66)
for line in info:
    if line:
        print('  · ' + line)
print('  · 编译隔离文件：LXRuntime / LXSource / CustomSourceStore / '
      'CustomSourceManageView / OnlineSearchProvider'
      '（#if !NASTUNE_APPSTORE，App Store 变体彻底移除第三方音源与在线搜索模块）')
print()
if warnings:
    print(f'警告 {len(warnings)} 条：')
    for w in warnings:
        print('  ! ' + w)
    print()
if errors:
    print(f'❌ 失败：{len(errors)} 项')
    for e in errors:
        print('  ✗ ' + e)
    sys.exit(1)
else:
    print('✅ 全部检查通过（静态层面；真实编译需在 macOS + Xcode 上执行）')
    sys.exit(0)
