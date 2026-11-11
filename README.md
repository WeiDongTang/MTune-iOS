# NasTune · 群晖 NAS + 第三方音源双源音乐播放器（iOS / iPadOS）

原生 SwiftUI App，最低 **iOS 16**，同时适配 iPhone 与 iPad 三栏，支持 CarPlay 音频模板骨架、AirPlay、锁屏/控制中心播控。按 `ios-ui-design-spec-v2.html` v2.1 设计规格落地。

> **版本演进**：v2.2 主题切换 / 自定义源管理 / 网络引导 / 群晖三通道（第 9 节）→ v2.3 官方 LX Runtime 协议 + 在线搜索（第 10 节）→ **v2.4 系统修复：弹层点不开、mini 播放条、播放/下载失败、设置不保存、刷新与空按钮（第 11 节）**。当前交付即 v2.4。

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

### 构建状态

仓库 [`WeiDongTang/NasTune-iOS`](https://github.com/WeiDongTang/NasTune-iOS) 的 `main` 分支每次推送都会自动构建未签名 IPA，产物工件为 `NasTune-unsigned-ipa-Release` 与 `xcodebuild-log-Release`（分别保留 30 / 14 天）。

> 各版本的**具体 commit、Actions run id、IPA 大小与 SHA-256、编译诊断**统一记录在交付文档 [`build-handoff.html`](../build-handoff.html)（随每轮交付更新，不写死在仓库里，避免文档与代码反复互相触发构建）。v2.2 / v2.3 / v2.4 均已由真实 Xcode 编译通过、`0 error`、`** ARCHIVE SUCCEEDED **`、产物确认未签名。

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

`python3 scripts/verify_project.py` → **全部通过**：42 个 Swift 文件、106 个自定义类型、91 个预期类型全部命中、19 个通知名、双变体编译条件配对、`Info.plist` / CI 工作流 / 资源齐全。

> 真实编译由 GitHub Actions 的 macOS runner 完成，v2.3 已验证 `ARCHIVE SUCCEEDED`、0 error（见第 10 节与 `build-handoff.html`）。

## 10. v2.3 四项反馈修复（2026-11-11）

### 10.1 添加页无法关闭

`CustomSourceManageView` 以 sheet 呈现却没有关闭入口，用户进去后只能杀 App。已补 `@Environment(\.dismiss)` + toolbar「完成」按钮。同时修掉引导页跳转的时序竞争：`OnboardingView` 只置 `completed` 收起 `fullScreenCover`，`RootView` 收到通知后延后 0.45s 再 present 音源管理 sheet，避免同一事务里既 dismiss 又 present 导致 sheet 被吞。

### 10.2 移除残留 API Key

设置页曾保留一个「API Key」输入框，是**最初把演示地址当普通 REST API** 时的设计，改成「导入 LX 音源脚本」方案后漏删。已删除输入框、保存按钮、状态行及 `SettingsStore` 里的相关存取。

事实：卡密写在脚本 URL 的 `?key=` 里，脚本内部 `API_KEY` 常量会在请求 `/music/url` 时自己带 `X-API-Key` 头（实测 `HTTP 200` 能换到真实播放地址）。宿主运行时不再注入任何凭据，避免覆盖脚本 header。**用户只需粘贴脚本链接，不需要填 API Key。**

### 10.3 重写运行时，对齐 LX Music 官方自定义源协议（核心修复）

之前自创的 `lx.on("musicUrl", handler)` 回调协议与真实脚本不兼容，脚本初始化即抛异常 → 运行时装载 0 个脚本 → 播放必然失败。现完整实现官方宿主环境：

| 官方 API | 实现 |
|---|---|
| `EVENT_NAMES`（`inited` / `request` / `updateAlert`） | 常量对象，脚本据此注册与发事件 |
| `on(EVENT_NAMES.request, handler)` | 注册 Promise 式 handler；兼容旧式 `musicUrl` 回调 |
| `send(EVENT_NAMES.inited, {sources})` | 解析脚本声明的平台与各平台音质 |
| `request(url, options, callback)` | URLSession 实现，回调 `(err, resp{statusCode,headers,body}, body)` |
| `console` / `env` / `version` / `currentScriptInfo` | 缺失会在脚本第一行抛异常，已补齐 |
| `lx.utils`（buffer / crypto / zlib）、`btoa/atob`、`setTimeout/clearTimeout` | 基础实现，zlib 按官方说明给出明确错误 |

解析时构造 `{action:'musicUrl', source, info:{type:音质, musicInfo:{id,songmid,hash,...}}}`，用 `__lxInvoke` JS 包装统一处理 Promise 与旧式回调两种脚本。多脚本按声明平台过滤，`自动切换音源` 开启时依次尝试。装载失败原因会显示在「自定义源管理 → 状态」区。

> JSC 的 Promise microtask 依赖宿主 runloop，因此所有 JSContext/JSValue 操作统一在主线程执行，纯 Swift 状态仍由私有串行队列保护。

**验证**：用 Node 复刻这套宿主环境跑真实「聆澜音源 v8.9.3」脚本 → 初始化无异常、声明 5 个平台（kg/kw/mg/tx/wy）、`__lxInvoke` 拿到 Promise 结果并换回 `m801.music.126.net` 真实播放地址。

### 10.4 在线搜索（可配置，需纠正一个事实）

**LX Music 自定义源协议中，第三方源的 `actions` 固定为 `['musicUrl']`，脚本只负责「歌曲 ID → 播放链接」，不提供搜索、歌单、封面或歌词。** 搜索是 LX Music App 内置、走各平台自有 API 的能力，与自定义源脚本是两条独立链路。实测用户提供的 `source.shiqianjiang.cn/api` 也只有 `/music/url` 与 `/script`，`/search`、`/music/search`、`/song/info`、`/lyric` 全部 404。

因此新增 `OnlineSearchProvider` / `OnlineSearchClient`：

- 曲库元数据由**可配置的公开搜索接口**提供（默认 GD 音乐台，当前仅支持网易云），结果映射为 `TrackRef(sourceID, nativeID)`；
- 播放时仍复用用户导入的音源脚本换链接（卡密实测有效）；
- 「设置 → 在线搜索」可开关、可换接口地址；换成支持多平台的服务后五个平台都会查询；
- 搜索页 chips 现在真正参与筛选（此前被忽略），空态文案给出明确诊断。

> 该 Provider 与音源脚本相互独立，可单独关闭；仅 Sideload 变体编译（`OnlineSearchProvider.swift` 整体包在 `#if !NASTUNE_APPSTORE` 内）。

### 10.5 能力边界（如实标注）

本环境为 Linux 沙箱，无 iOS 真机/模拟器/真实群晖设备。已验证：静态自检、Node 端协议端到端换链接、GitHub Actions 真实 Xcode 编译 0 error。未验证：Swift JSC 集成在真机上的运行期行为、主题视觉、权限弹窗时机、三通道对真实 DSM 的连通性、CarPlay。装到设备上按「设置切换主题 → 导入音源 → 搜索 → 播放」顺序验收。

---

## 11. v2.4 系统性修复（2026-11-11）

基于真机反馈的一轮全页面复查，共收敛 12 类问题：**弹层点不开 / 播放条布局与交互 / 播放下载失败 / 设置不持久化 / 刷新与开关无反馈 / 空按钮与失效通知**。核心是「点不开」这类问题几乎都源于同一个 SwiftUI 机制，而不是多个独立 bug。

### 11.1 弹层点不开（自定义源管理、播放页、队列）

**根因**：`RootView` 在同一视图上叠加了 4 个 modal —— 1 个 `.fullScreenCover`（引导）+ 3 个 `.sheet(isPresented:)`（自定义源管理 / 播放页 / 队列）。SwiftUI 对同一视图的多个 `isPresented` sheet 只保证呈现其中一个，其余绑定被吞，于是表现为「设置里点不开」「点状态条不进播放页」「队列点不开」。

**修复**：引入 `RootSheet` 枚举（`Identifiable`），全视图收敛为**唯一** `.sheet(item: $activeSheet)` 路由；`player.isNowPlayingPresented` / `isQueuePresented` / 通知通过 `onChange` 映射到 `activeSheet`，`onDismiss` 统一复位所有呈现标志。`fullScreenCover`（引导）与 `sheet` 属不同呈现类型可共存，不再互相抢占。

### 11.2 底部播放条挡住 Tab 栏 / 无法点击 / 不能移动

| 问题 | 修复 |
|---|---|
| 播放条压住底部菜单栏 | `TabView.safeAreaInset(edge: .bottom)` 不把 tabBar 高度计入 inset。改为 `GeometryReader + ZStack(alignment: .bottom)`，播放条定位在 `safeAreaInsets.bottom + NT.tabBarH(49) + 8`，并给每个 Tab 页面加 `.ntBottomSpacing(reserved)` 占位 |
| 点击不进播放页 | 交互收敛进 `MiniPlayerView` 内部：`.onTapGesture` 置 `isNowPlayingPresented = true`；播放/下一首按钮改 `.buttonStyle(.borderless)`，避免被父级手势吞掉 |
| 播放条不能移动 | 内置 `DragGesture`：拖动跟手（`@GestureState`）、上滑 >50pt 展开播放页、左右滑 ±55pt 切歌 |

### 11.3 播放 / 下载失败（关键诊断修正）

**先纠正上一版结论**：脚本换来的 `http://m801.music.126.net/...` 签名直链，刚签发时裸 GET 是 **`HTTP 200 + ID3` 音频头**，可正常播放；此前测到的 `403 + HTML` 是**签名直链 TTL 到期后的旧链**，不是脚本天生不可用。真正的根因链是「直链短 TTL（约数分钟）过期 + 缓存复用旧链 + 防盗链 headers 被丢弃 + 失败被静默吞掉」。

| 环节 | 修复 |
|---|---|
| 运行时 | `LXRuntime` 支持脚本返回**纯 URL 字符串**或 **`{url, headers}` 对象**；归一化 headers、补 UA/Referer、http→https 改写 |
| 换链源 | `LXSource` 把 `resolved.headers` 真正透传进 `ResolvedPlayback`（此前误写 `[:]` 丢弃），并新增 `LinkProbe` 可用性探测（Range 取前 12 字节 + 音频魔数） |
| 兜底 | 探测失效时自动切换到公开接口 `types=url` 的实时 https 直链（GD 音乐台），128k / 320k / FLAC 三档实测均返回 `ID3` / `ID3` / `fLaC` 有效音频头 |
| 缓存 | `PlaybackResolver` 命中缓存前先探测可用性，失效即 `invalidate` 强制重解析，绝不复用过期 URL |
| 下载 | `DownloadManager` 增加 HTTP 状态 / Content-Type 诊断、403/错误页识别、失败自动重新解析直链（最多 3 次）；修正 `MetadataWriter.filename` 与 `localCopyURL` 文件名规则不一致的隐藏 bug |
| 播放失败可见化 | `PlayerEngine` 不再静默跳过失效曲目；新增 `resolution` 状态与倍速能力，播放页显示明确失败/换源提示 |

**端到端验证**：实时脚本直链 → 200 + 音频头直接播放；篡改时间戳模拟 TTL 过期 → 被魔数探测判为失效；失效后走 `types=url` 兜底 → 三档全部可播可下载。主链路正常时零额外开销。

### 11.4 设置「下载音质」等项重启后回退

**根因**：`SettingsStore` 的多个 `@Published` 属性共用 `didSet` 全量写回，容易相互覆盖；且 `UserDefaults` 未显式同步，杀进程时未落盘。

**修复**：重构为每个属性的 `didSet` 只写自己对应的 key + `synchronize()`；App 切后台 / 失活在 `NasTuneApp` 兜底 `settings.persistAll()`；`DownloadSheet` 确认下载时把本次选择的音质/落点写回默认设置；逐项复核主题、NAS 连接、通道、在线搜索开关/地址、CarPlay 等所有设置项的持久化路径。

### 11.5 自定义源刷新按钮无反应 / 自动切换源没用

| 问题 | 修复 |
|---|---|
| 刷新小圆圈点击无反应 | 增加 `refreshingID` per-row 旋转 `ProgressView`、成功/失败 banner、按 `source.id` 精确刷新，刷新后强制 `reloadCustomSources()` 重新装载 JSC 运行时 |
| 自动切换源开关没作用 | 开关 `onChange` 即时 `applySources()` 重新装载并显示「依次尝试 N 个源 / 仅用首个源」状态；编辑/启停/删除后同样即时重载 |

### 11.6 空按钮与失效通知（全页面复查）

- `NowPlayingView`：静态 `1x` 芯片改为可选倍速菜单；「查看专辑 / 复制曲目信息 / 在 NAS 中查看」补齐真实动作；收藏按钮接入持久化；音质按钮由粗暴二选一改为按档位选择。
- `OfflineView`：「重试」直接调 `DownloadManager.retry`、「重建索引」直接调 `LibraryStore.refreshDownloadsFolder`；补齐 `.ntOpenSearch` / `.ntRetryDownload` 通知的 RootView 监听者（此前只 post 无监听）。
- 全局 grep 扫描所有 `Button {}` 空实现与通知「定义/post/监听」配对，18 个通知名、13 处引用全部对齐。

### 11.7 自检与验证状态

`python3 scripts/verify_project.py` → **全部通过**：42 个 Swift 文件、109 个自定义类型（94 个预期类型全命中）、18 个通知名、5 个文件保持 `#if !NASTUNE_APPSTORE` 编译期隔离。真实编译由 GitHub Actions macOS runner 完成，结果见 `build-handoff.html`。

> 如实标注：本轮修复覆盖的是**代码与静态/协议/直链层面**的可验证问题；SwiftUI 弹层交互、播放条手势、真机 JSC 运行期行为、真实 DSM 连通性仍需在装到设备后按第 07 节清单验收，编译通过 ≠ 真机运行期无误。
