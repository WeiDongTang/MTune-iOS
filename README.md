# NasTune · 群晖 NAS + 第三方音源双源音乐播放器（iOS / iPadOS）

原生 SwiftUI App，最低 **iOS 16**，同时适配 iPhone 与 iPad 三栏，支持 CarPlay 音频模板骨架、AirPlay、锁屏/控制中心播控。按 `ios-ui-design-spec-v2.html` v2.1 设计规格落地。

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

**群晖接入**：`SYNO.API.Info` 动态探测 → File Station 自建索引（主链路，不依赖 Audio Station 私有 API）→ WebDAV 播放流 → `FileStation.Download` 降级 → 本地已下载文件兜底。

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
    ├── Design/         DesignTokens.swift（深色红调、红色只表示「正在播放」）
    ├── Models/         TrackRef / Track / PlaybackModels
    ├── Sources/        Protocols / SourceRegistry / Synology / LX / Metadata
    ├── Playback/       PlaybackResolver / AuthResourceLoader / PlayerEngine / NowPlayingCenter
    ├── Download/       DownloadResolver / MetadataWriter / DownloadManager
    ├── Store/          AppServices（组合根）/ LibraryStore / SettingsStore / KeychainStore / ArtworkCache
    ├── Views/          RootView + 5 屏 + 组件 + 下载 sheet + 队列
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

1. `macos-14` runner，选择 Xcode 15.4（找不到则取最新）；
2. `brew install xcodegen` → `xcodegen generate`；
3. `xcodebuild clean archive`（未签名）；
4. 把 `.xcarchive/Products/Applications/*.app` 打成 `Payload/` → `NasTune-unsigned.ipa`；
5. 上传 `NasTune-unsigned-ipa-*` 工件与 `xcodebuild.log`。

手动触发时可选 `Release`（Sideload 全功能）或 `AppStore`（精简）。

### 关于 GitHub 授权（重要 · 当前唯一卡点）

沙箱里实测的 GitHub 连接器 OAuth token 是**只读集成 token**（`x-oauth-scopes` 为空）：新建仓库、rename、fork、`git push`、Contents API、`git refs` 全部返回 `403 Resource not accessible by integration`。同时网络层 `github.com` 超时不通，但 **`api.github.com` / `raw.githubusercontent.com` / `codeload.github.com` 均可达**。这是 OAuth App 的授权范围限制，**不是配置错误**，无法靠改参数绕过。

因此做了两条推送通道，明早重新授权后任选一条即可：

```bash
# 方式 A（推荐）：纯 REST API，完全不走 github.com，适合当前沙箱网络
GITHUB_TOKEN=<有写权限的 PAT> python3 scripts/push_via_api.py

# 方式 B：一键脚本，先试 git push，失败自动回退到方式 A，并轮询构建结果
GITHUB_TOKEN=<有写权限的 PAT> ./scripts/push_and_build.sh
```

`push_via_api.py` 用 GitHub **Git Data API**（blobs → trees → commits → refs）直接构造提交，与 `git push` 等价且同样触发 `on: push`。做法是 `POST /git/blobs` 逐文件、`POST /git/trees`、`POST /git/commits`、`PATCH|POST /git/refs`，全部走 `api.github.com`。

PAT 要求：classic PAT 勾选 `repo` + `workflow`；或 fine-grained PAT 授予目标仓库 `Contents(read/write)` + `Actions(read/write)`。也可以直接在 WorkBuddy 里重连 GitHub 连接器（需确保授予写权限）后重跑，脚本会自动取 token。

推送成功后 Actions 自动构建，工件名为 `NasTune-unsigned-ipa-Release`；也可用 `gh run download <run-id> --repo <owner/repo>` 取回 IPA。

---

## 5. 双编译目标（合规隔离）

| 变体 | 配置 | 编译条件 | 第三方音源 |
|---|---|---|---|
| **Sideload**（默认） | `Debug` / `Release` | `NASTUNE_SIDELOAD` | 全功能：JSC 运行时、脚本运行时导入、音质可选下载、回写 NAS |
| **AppStore** | `AppStore` | `NASTUNE_APPSTORE` | **编译期彻底移除** `LXRuntime.swift` / `LXSource.swift` 及所有引用点，不是远程开关 |

App Store 2.5.2 要点：JavaScriptCore 执行脚本本身允许，但脚本必须随二进制打包或用户运行时自行导入，**绝不能在线下载执行**。本工程不内置任何 JS 资源，脚本由设置页导入后存 Keychain。密钥同样只存 Keychain，不落代码仓库。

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
