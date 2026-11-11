# NasTune · 群晖 NAS + 第三方音源双源音乐播放器（iOS / iPadOS）

原生 SwiftUI App，最低 **iOS 16**，同时适配 iPhone 与 iPad 三栏，支持 CarPlay 音频模板骨架、AirPlay、锁屏/控制中心播控。按 `ios-ui-design-spec-v2.html` v2.1 设计规格落地。

> **v2.2（2026-11-11）四项修复**：① 主题模式切换生效（动态明暗双色板）；② 新增独立「自定义源管理」页（多源 / URL 导入 / GitHub 转 raw / 本地多选 / 自动切换音源）；③ 首次启动引导 + 本地网络权限主动触发 + 全局网络状态；④ 群晖连接改为 **自动 / WebDAV / Audio Station 三通道可切换**。详见第 9 节。

> **能力边界**：本仓库在 Linux 沙箱生成，**没有 Xcode / iOS SDK / 签名证书**，因此交付的是可编译的工程源码与 CI 配置；真实编译、签名、真机与车机验证需在你的 Mac 或 GitHub Actions 的 macOS runner 上执行。CI 产出的是**未签名 IPA**，装真机前需用 AltStore / Sideloadly / Xcode 免费签名重签。

---

## 1. 架构速览

两类音源本质不同（群晖是稳定自有文件；第三方是元数据与播放链分离、直链有 TTL、密钥会过期），因此**不在数据源层硬拼，而是分三层逐级归一**：

| 层 | 实现 | 文件 |
|---|---|---|
| 曲目引用 | 队列只存 `TrackRef(sourceID + nativeID)` + `Capabilities/Rights`，可混排但不假装能力相同 | `Models/TrackRef.swift` |
| 解析（关键） | `PlaybackResolver` 播放前一刻才解析，带短 TTL 缓存、失败重试、换源兜底、降音质、提前预取 1–2 首 | `Playback/PlaybackResolver.swift` |
| 播放引擎 | `AVAssetResourceLoader` 统一注入 Basic Auth / Referer，让 WebDAV FLAC、第三方直链、离线文件都变成同一种 `AVPlayerItem` | `Playback/AuthResourceLoader.swift`、`PlayerEngine.swift` |
| UI | 按能力标签决定可下载/可导出/可回写；第三方挂掉只跳过自己，群晖链路不受影响 | `Views/Components/Components.swift` |

**群晖接入（v2.2 三通道可切换）**：`SYNO.API.Info` 动态探测 → 按设置选择通道：
- `自动`（默认）：先探测 `SYNO.AudioStation.Song`，可用则整套走 Audio Station，失败自动降级 WebDAV + File Station；
- `WebDAV + File Station`：播放流走 WebDAV（原生 Range），索引走 File Station 自建；
- `Audio Station`：列库 `Song.list`、播放 `Stream.stream`、封面 `Cover.getsongcover`、歌词 `Lyrics.getlyrics`，**无需开启 WebDAV**。

设置页展示「当前生效通道」与降级原因；上传归档始终走官方 `SYNO.FileStation.Upload`，与播放通道解耦。

**下载与回写**：两类音源均可下载、音质可选（按 `MUSIC_QUALITY` 动态渲染，自研 JSC 运行时不受洛雪 4 档白名单限制）；落点可选 App 沙盒或直接回写群晖（`SYNO.FileStation.Upload` / WebDAV PUT）。上传后重扫目录让 App 自建索引立即可见，绕开 Audio Station 不自动重建索引的坑。详见 `docs/` 与设计规格 §12。

---

## 2. 目录结构

```
NasTune-iOS/
├── project.yml                        # XcodeGen 工程描述（单一真相源，替代手写 pbxproj）
├── .github/workflows/
│   └── build-unsigned-ipa.yml         # GitHub Actions：macOS runner → 未签名 IPA 工件
├── scripts/
│   ├── build_unsigned.sh              # 本地 Mac 一键生成工程 + 归档 + 打 IPA
│   ├── push_and_build.sh              # 一键推送 GitHub 并盯构建结果
│   └── verify_project.py              # 无 Xcode 环境下的静态自检
├── docs/
│   ├── CarPlay-Scene-Manifest.example.plist
│   └── example-source-script.js       # 音源脚本示例（不进 bundle）
└── NasTune/
    ├── App/            NasTuneApp.swift / AppDelegate.swift（后台音频 + 远程播控）
    ├── Design/         DesignTokens.swift（v2.2 动态明暗双色板；红色只表示「正在播放」）
    ├── Models/         TrackRef / Track / PlaybackModels
    ├── Sources/        Protocols / SourceRegistry / Synology（含 SynologyTransport）/ LX（含 CustomSourceStore）/ Metadata
    ├── Playback/       PlaybackResolver / AuthResourceLoader / PlayerEngine / NowPlayingCenter
    ├── Download/       DownloadResolver / MetadataWriter / DownloadManager
    ├── Store/          AppServices（组合根）/ LibraryStore / SettingsStore / KeychainStore / ArtworkCache / NetworkMonitor
    ├── Views/          RootView + 5 屏 + 组件 + 下载 sheet + 队列 + CustomSourceManageView + OnboardingView
    ├── CarPlay/        CarPlaySceneDelegate.swift（系统模板，≤2 层）
    ├── Config/         Info.plist
    └── Assets.xcassets/ AppIcon
```

---

## 3. 本地构建（Mac）

```bash
brew install xcodegen
./scripts/build_unsigned.sh            # 默认 Release = Sideload 全功能
./scripts/build_unsigned.sh AppStore   # 精简版
```

脚本会 `xcodegen generate` → `xcodebuild archive`（`CODE_SIGNING_ALLOWED=NO`）→ 手动 `zip` 成 `build/NasTune-unsigned.ipa`。

也可以打开生成的 `NasTune.xcodeproj` 用 Xcode 直接运行到模拟器（模拟器不需要签名）。

静态自检（任意平台，无需 Xcode）：

```bash
python3 scripts/verify_project.py
```

---

## 4. GitHub Actions 构建

推送到 `main` 或手动 `workflow_dispatch` 即触发 `.github/workflows/build-unsigned-ipa.yml`：

1. `macos-latest` runner（当前 macOS 26 / arm64 / Xcode 27），沿用 runner 默认 Xcode；
2. `brew install xcodegen` → `xcodegen generate`；
3. `xcodebuild clean archive`（`CODE_SIGNING_ALLOWED=NO`，未签名）；
4. 把 `.xcarchive/Products/Applications/*.app` 打成 `Payload/` → `NasTune-unsigned.ipa`；
5. 上传 `NasTune-unsigned-ipa-*` 工件与 `xcodebuild.log`。

> **注意**：`macos-14` 镜像已于 **2026-11-02** 被 GitHub 正式退役。使用该标签的 job 不会被分配 runner（`runner_id=0`、0 steps）并在数秒内被 `cancelled`，很容易被误判为并发取消。自检脚本已加反向护栏。

手动触发时可选 `Release`（Sideload 全功能）或 `AppStore`（精简）。

### 构建状态（2026-11-11 已验证）

仓库 [`WeiDongTang/NasTune-iOS`](https://github.com/WeiDongTang/NasTune-iOS) 已推送并成功构建：最终 run [`42936758911`](https://github.com/WeiDongTang/NasTune-iOS/actions/runs/42936758911) → **`ARCHIVE SUCCEEDED`，0 error**，产物 `NasTune-unsigned-ipa-Release`（约 443 KB），已核验无 `_CodeSignature`、无 `embedded.mobileprovision`。剩余 6 个 warning 均为无害项：5 个是刻意为兼容 iOS 16 而使用的同步 AVFoundation API deprecation，1 个是 AppIntents 元数据工具提示。

### 关于 GitHub 授权

沙箱里的 GitHub 连接器 OAuth token 是**只读集成 token**（`x-oauth-scopes` 为空）：建仓、rename、fork、`git push`、Contents API、`git refs` 全部 `403 Resource not accessible by integration`。网络层 `github.com` 不通，但 **`api.github.com` 可达**。这是 OAuth App 的授权范围限制，不是配置错误。

解决办法是使用有写权限的 PAT，两条推送通道任选：

```bash
# 方式 A（推荐）：纯 REST API，完全不走 github.com，适合当前沙箱网络
GITHUB_TOKEN=<有写权限的 PAT> python3 scripts/push_via_api.py

# 方式 B：一键脚本，先试 git push，失败自动回退到方式 A，并轮询构建结果
GITHUB_TOKEN=<有写权限的 PAT> ./scripts/push_and_build.sh
```

`push_via_api.py` 用 GitHub **Git Data API**（blobs → trees → commits → refs）直接构造提交，与 `git push` 等价且同样触发 `on: push`。脚本会自动处理**新建空仓库**的场景：空仓库读 ref / 创建 blob 会返回 `409 Git Repository is empty`，此时先用 Contents API 放一个占位 README 激活 git 对象库，再走正常提交（占位文件随后被真实 README 覆盖）。

PAT 要求：classic PAT 勾选 `repo` + `workflow`（`workflow` 用于推送 `.github/workflows`）；或 fine-grained PAT 授予目标仓库 `Contents(read/write)` + `Actions(read/write)`，但细粒度 PAT 无账户级建仓权限，需先手动建空仓库并设 `NASTUNE_REPO`。

推送成功后 Actions 自动构建，工件名为 `NasTune-unsigned-ipa-Release`；也可用 `gh run download <run-id> --repo <owner/repo>` 取回 IPA。**令牌等同账号密码，用完请及时在 [Tokens 设置页](https://github.com/settings/tokens) 撤销。**

---

## 5. 双编译目标（合规隔离）

| 变体 | 配置 | 编译条件 | 第三方音源 |
|---|---|---|---|
| **Sideload**（默认） | `Debug` / `Release` | `NASTUNE_SIDELOAD` | 全功能：JSC 运行时、自定义源管理（本地 / URL 导入）、音质可选下载、回写 NAS |
| **AppStore** | `AppStore` | `NASTUNE_APPSTORE` | **编译期彻底移除** `LXRuntime` / `LXSource` / `CustomSourceStore` / `CustomSourceManageView` 及所有引用点，不是远程开关 |

App Store 2.5.2 要点：JavaScriptCore 执行脚本本身允许，但脚本必须随二进制打包或用户运行时自行导入，**绝不能在线下载执行**。因此「从 URL 导入脚本」**只在 Sideload 变体编译**（当前交付的未签名 IPA 即此变体），上架变体整块移除，不存在合规问题。脚本只存 App 沙盒（`Application Support/NasTune/custom-sources.json`），不进代码仓库、不随二进制打包。密钥同样只存 Keychain。

第三方内容下载并持久化到自有 NAS 存在版权风险，默认关闭、需首次显式确认、不支持分享再分发；群晖自有文件下载无此问题。

---

## 6. CarPlay

- `NasTune/CarPlay/CarPlaySceneDelegate.swift` 已按系统模板（`CPListTemplate` / `CPNowPlayingTemplate`）写好，层级 ≤2，只放播控与短列表，无密钥输入/下载/导出/拖拽排序。
- 锁屏、控制中心、AirPlay、CarPlay、Siri 统一读写 `MPNowPlayingInfoCenter` + `MPRemoteCommandCenter`（`AppDelegate.swift`）。
- **启用前置**（默认未满足，故本类只是编译占位）：
  1. Apple 审批的 `com.apple.developer.carplay-audio` entitlement（约 1–2 周，免费 Personal Team 不可用）；
  2. Info.plist 增加 `CPTemplateApplicationSceneSessionRoleApplication` 场景配置，片段见 `docs/CarPlay-Scene-Manifest.example.plist`；
  3. 付费开发者账号签名。
- **CarPlay 模拟器不需要 entitlement**，可全程先开发验证。

---

## 7. 设计与技术约束

- 最低 iOS 16：`NavigationStack` / `NavigationSplitView` 本就是 iOS 16 引入；不使用 SwiftData、`@Observable`、`ContentUnavailableView`、`inspector`、`symbolEffect`、`scrollTargetBehavior`、`toolbarTitleDisplayMode` 等 iOS 17 API（空状态自建、持久化用 UserDefaults + Keychain + Codable、`AVAudioSession` 与传统 AVFoundation 同步 API）。
- 红色只表示「此刻正在播放」；来源角标用实心/虚线区分，能力状态靠线型、透明度、删除线、图标、文案，不依赖颜色。
- 第三方源整体不可用时使用**非阻塞顶部横幅**，不弹窗、不中断群晖播放。
- `Info.plist` 为未签名/自签场景开了 `NSAllowsArbitraryLoads`（群晖自签证书 / HTTP WebDAV）；**App Store 版必须改为具体域名例外**。
- 零第三方依赖，无 CocoaPods / SPM 包，CI 只需 Xcode + XcodeGen。

---

## 8. 仍待拍板（不阻塞开发）

1. 回写群晖是否按设计规格 §12.6 分期（默认：一期本机下载 + 音质 + 元数据，回写列一期后半/二期；只搁置「Audio Station 自动重建索引」）。
2. 回写目录与独立可写账号策略（默认 `/music/下载`、`overwrite=false`）。
3. 版权确认交互强弱（默认首次勾选 + 设置里可关闭）。
4. 付费开发者账号 + CarPlay entitlement 是否提前并行申请。
5. iOS 16 是否锁定（可随时上调 17 砍掉兼容代码）。

---

## 9. v2.2 四项修复说明（2026-11-11）

### 9.1 主题模式切换生效

| 根因 | 修复 |
|---|---|
| `NasTuneApp.swift` 在 `WindowGroup` 写死 `.preferredColorScheme(.dark)`，覆盖设置项 | 移除入口硬编码，只保留 `RootView` 一处由 `settings.themeMode` 驱动 |
| `DesignTokens.swift` 全部颜色是硬编码深色值，浅色模式下界面不变 | 改为 `UIColor(dynamicProvider:)` + `Color(uiColor:)` 封装的**动态色**，深/浅两套色板封进同一个 `Color` 常量 |

保持了所有 `NT.xxx` 为 `static let`，**10 个视图文件的调用点一行未改**。`NowPlayingView` 里散落的 `Color.white/black` 与 `AirPlayButton.tintColor` 一并换成动态色，浅色模式不再出现「白字压浅底」。「跟随系统 / 深色 / 浅色」三档即时生效。

### 9.2 「自定义源管理」独立页

按参考图分区重做（借鉴交互路线，非像素级复刻）：

- **已导入源**：卡片显示状态点、名称、`v` 版本号、蓝色 `URL` 标记、启用状态；右侧刷新 / 编辑 / 删除；左滑启用·停用。
- **添加新源**：`输入脚本 URL（支持 GitHub）` 输入框 + `从 URL 导入` / `本地文件`（多选 `.js`）两个按钮。
- **自动切换音源**：开关绑定 `SettingsStore.autoSwitchSource`，开启后 `LXRuntime` 依次尝试所有已启用脚本，坏脚本 12s 超时不影响后续源。
- GitHub `blob` / `raw` 链接自动转 `raw.githubusercontent.com`；`gist.github.com` 自动补 `/raw`。
- 从脚本头注释解析 `@name` / `@version`；旧版 Keychain 单一脚本自动迁移为第一个源。
- 编辑弹窗支持改名与「补绑一次 URL」（绑定后即可刷新）。
- 增删改/停用后立即调用 `AppServices.reloadCustomSources` 重新装载 JSC，无需重启。

> 合规边界：`LXRuntime` / `LXSource` / `CustomSourceStore` / `CustomSourceManageView` 四个文件整体包在 `#if !NASTUNE_APPSTORE` 内，上架变体编译期彻底移除。

### 9.3 网络引导与状态

**先纠正机制**：iOS **没有**「首次启动统一申请网络权限」的弹窗。公网访问（第三方音源、脚本 URL）不需要授权；只有访问局域网地址（群晖 NAS 内网 IP）时系统才弹「本地网络」权限。所以「先添加第三方音源没提示」是符合 iOS 机制的正确行为。

落地内容：

| 能力 | 实现 |
|---|---|
| 首次启动引导 | `OnboardingView`（`fullScreenCover`，`@AppStorage` 只显示一次），说明两类网络用途与权限差异，提供「去连接 NAS / 去添加自定义音源」快速入口；设置页可重看 |
| 主动触发本地网络权限 | `LocalNetworkProbe` 用一次轻量 Bonjour 浏览把弹窗提前到引导阶段（配套 `Info.plist` 的 `NSBonjourServices` + `NSLocalNetworkUsageDescription`） |
| 全局网络状态 | `NetworkMonitor`（`NWPathMonitor`）持续反馈可达性 / 仅蜂窝 / 低数据模式；无网络或仅蜂窝时顶部非阻塞横幅给出明确文案，而不是空白页 |

### 9.4 群晖三通道

新增 `SynologyTransport.swift`（`SynologyTransportMode` / `AudioStationSong`），`SynologyClient` 增加 `resolveTransport()` / `probeAudioStation()` / `listAudioStationSongs()` / `audioStationStreamURL()` / `audioStationCoverURL()` / `audioStationLyrics()`，`SynologyLibrary` 与 `SynologySource` 按生效通道分流。

| 通道 | 列库 | 播放 | 前提 |
|---|---|---|---|
| 自动（默认） | 优先 Audio Station，失败降级 | 对应通道 | 最省心 |
| WebDAV + File Station | File Station 递归自建索引 | WebDAV 原生 Range | 不需套件；上传后重扫立即可见 |
| Audio Station | `SYNO.AudioStation.Song.list` | `Stream.stream`（带 `_sid`，短 TTL） | 需安装启用套件；元数据/封面/歌词更全 |

> Audio Station 属**非官方未公开接口**，DSM 升级后可能变化，且新增文件需手动重建索引。设置页展示当前生效通道与降级原因，可一键重新探测。
>
> 顺带修正一个真实 bug：旧 `downloadURL(for:)` 把 `/music` 前缀重复拼成了 `/music/music/xxx.flac`，现直接使用 File Station 返回的完整 path。

### 9.5 自检状态

`python3 scripts/verify_project.py` → **全部通过**：41 个 Swift 文件、102 个自定义类型、89 个预期类型全部命中、19 个通知名、双变体编译条件配对、`Info.plist` / CI 工作流 / 资源齐全。

> 真实编译仍需 macOS + Xcode。上一轮验证过 `ARCHIVE SUCCEEDED`；本轮改动后需重新推送并跑一次 GitHub Actions 才能确认 0 error（PAT 已按建议撤销，重新构建需再次授权）。
