# NasTune

> 基于 MIT 许可的开源播放器项目重构的 iOS 音乐播放器，**最低支持 iOS 16**，适配 iPad 与 CarPlay。当前版本 **3.0.1（build 2）**.
> 目标：播放**群晖 NAS 中的音乐**与**第三方音源**，并保留原项目已验证的播放、下载、主题与 CarPlay 能力。

## 版本与构建

| 项 | 值 |
|---|---|
| 最低系统 | **iOS 16.0**（`IPHONEOS_DEPLOYMENT_TARGET = 16.0`） |
| 编译环境 | GitHub Actions `macos-26`（需 iOS 26 SDK 才能编译 `GlassEffectContainer` 等符号） |
| 运行时降级 | 全部高版本 API 写成 `if #available(iOS 26) { 液态玻璃 } else { 传统材质 }`，低系统自动回退 |
| 产物 | 未签名 IPA（`CODE_SIGNING_ALLOWED=NO`），需 AltStore / Sideloadly 免费签名重签后安装 |
| Bundle ID | `cn.nastune.ios.sideload` |
| 工程 / target / scheme / 产物名 | 统一为 `NasTune`（`NasTune.xcodeproj` / `NasTune.app` / `CFBundleName=NasTune`） |
| 当前版本 | **3.0.1（build 2）** |

## v3.0.1 变更：统一内部命名与文档清理

1. 工程名、target、scheme、`.app` 目录、`CFBundleName`、可执行文件统一为 `NasTune`；GitHub Actions 的产物路径校验同步更新。
2. 清理用户可见文案、配置备份文件名、IPA 下载文件名、文件共享可见的缓存目录名中残留的开源工程名。
3. 重写 `CHANGELOG.md` / `FEATURES.md` / `VERSIONING.md` / `说明.md`，删除与「最低 iOS 16」矛盾的「要求 iOS 26+」等过期说明。
4. 删除两个未被工程引用的残留扩展源码目录；修正本文档抖动周期的表述。

## v3.0 变更：清理原项目残留

1. 删除「我的」页 **交流群 / 自愿赞助 / 点我有惊喜** 三个入口，以及赞助二维码、收款码、赞助名单、彩蛋动画与原项目二维码图片资源；设置里「隐藏自愿赞助」开关一并移除，不留死开关。
2. **ID 是本地生成的**：`DeviceIdentity.publicID` 是随机 6 位数字，存 Keychain + UserDefaults；`userID` 是本地 UUID。但原项目 `DeviceReporter` 会把设备信息上报到自有后端，且后端可改写 ID、拉黑设备、解锁下载、下发公告，并维持 60 秒心跳 —— 本轮已把这类后端依赖**全部停用**。
3. 停用清单：设备上报/心跳、云控 `config.json`、更新检查 `update.json`、赞助名单 `sponsors.json`、反馈与开发者工具的在线请求。所有原项目后端地址已从源码移除，替换为 RFC 2606 保留域名 `backend.invalid`；`UpdateChecker` 模块内已无任何 `URLSession` 调用。
4. **下载权限默认解锁**：后端失效后，`beans.downloadFeatureUnlocked` 通过 `UserDefaults.register(defaults:)` 默认置 `true`，避免下载按钮集体失效。
5. **修复首页 / 搜索页首次打开时周期性上下抖动**（见下节）。
6. 全局清理原项目品牌名、作者仓库链接、原作者免责措辞、内置 1.x 更新日志；本地化 key/value 同步替换，保证 `beansLocalized` 查找命中。

## 抖动修复说明

把录屏按 10fps 抽成 54 帧做帧间互相关：整页内容呈 **−18 ~ +1 px 的周期性锯齿位移，复位间隔 15 帧 → 周期约 1.5 秒**，全程重复约 3.6 次，第二次打开不抖——典型的 SwiftUI 视图反复重建导致入场动画重播。因果链：

- 启动时并发多个后端请求，回包后**批量写 `@AppStorage` 键** → 视图反复重建；
- `SectionEntrance` / `SongCell` 的入场动画带 `offset(y:)`，重建时 `@State` 复位并重播 → 布局位移；
- `RootView` 的隐式 spring 动画把布局变化放大。

修复：停用后端消除写入风暴；入场动画改为**不改变布局的渐显**且加 `guard` 幂等；禁用根视图两处会改变整体布局的隐式动画。

## 后端与隐私

**默认不连接任何原作者服务器。**

- `DeviceReporter.backendEnabled = false` 是总开关，所有网络出口统一走 `performRequest` 闸门；后续自建后端时改回 `true` 并替换 `apiEndpoint` 即可恢复设备/反馈/授权能力。
- `RemoteControlStore.refreshIfNeeded` 与 `UpdateChecker` 的检查/拉取方法改为空实现或本地返回。
- 唯一保留的可配置入口是汽水音乐音源代理：默认值为保留域名。如需自建后端，把地址写入 `UserDefaults` 的 `beans.qishui.apiBaseURL`（后续可加设置页输入框）。
- 用户 ID 仍为纯本地生成，不再上报、不再被远程改写。

## 群晖接入

设置 → 音源与音质 → **群晖 NAS 连接与曲库**。支持 **Audio Station（默认）/ WebDAV + File Station / 自动** 三通道可切换与降级。

群晖曲目以 `Song.nasItem` 可选字段复用全部播放 UI（播放页、mini 条、队列、CarPlay、锁屏），在 `PlayerManager.loadCurrent` 最前面拦截换取带鉴权直链，**不改动任何 `SongSource` 穷举分支**（那是 44 处 switch 的改动面）。鉴权头通过 `AVURLAssetHTTPHeaderFieldsKey` 透传给 `AVURLAsset`。

## 能力边界（如实标注）

本环境为 Linux 沙箱，无 iOS 真机 / 模拟器 / 真实群晖设备。

- **已验证**：GitHub Actions 真实 Xcode 编译、静态自检、视频帧间位移量化、本地化 key/value 一致性、源码内后端地址清零。
- **未验证**：SwiftUI 弹层与手势在真机上的表现、Swift JSC 运行期行为、主题视觉、权限弹窗时机、三通道对真实 DSM 的连通性、CarPlay。

**编译通过 ≠ 运行期无误**。装机后请按交付文档的验收清单逐项测试（尤其 UI 交互与群晖连通性）。

## 许可

主体为 MIT 许可（完整版权与许可声明见 `LICENSE`）。`THIRD_PARTY_NOTICES.md` 记录参考播放页样式等第三方组件的许可声明，分发时请一并保留。
