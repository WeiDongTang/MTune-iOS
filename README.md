# NasTune

> 一款可自托管的 iOS 音乐播放器：把**群晖 / 飞牛 NAS**里的音乐、以及**第三方音源**，收进同一个播放器。
> 基于 MIT 许可的开源播放器项目重构，**最低支持 iOS 16**，适配 iPad 大屏与 CarPlay。
> 当前版本 **3.2.0（build 4）**。

NasTune 面向「音乐主要存在自家 NAS 里」的用户：它不依赖任何在线账号或作者服务器，
所有连接信息只保存在本机；装上就能连 NAS 播放，也能按需接入第三方音源、下载到本地。

---

## ✨ 主要特性

| 能力 | 说明 |
|---|---|
| **多 NAS 服务** | 群晖 DSM、飞牛 NAS 原生音乐、OpenSubsonic / Subsonic 通用协议（含飞牛「音桥」、Navidrome、Airsonic 等），在「我的 → NAS 连接」里切换 |
| **群晖三通道** | Audio Station（曲库/封面/歌词更全）/ WebDAV + File Station（官方 API 最稳）/ 自动探测降级；DSM 私有接口报错时自动回退 |
| **成熟通用协议** | OpenSubsonic 用标准 `u/t/s/v/c/f` 认证（MD5 token，可选明文），`ping / search3 / getArtists / getAlbum / stream / getCoverArt` 全覆盖 |
| **第三方音源** | LX Music 自定义音源脚本（仅换链）+ 可配置在线搜索 Provider；支持自定义源管理与音质选择 |
| **下载与管理** | 音质可选，直链 TTL 失效自动重解析；「我的 → 下载管理」可查看 / 分享 / 删除已下载歌曲、一键清空 |
| **完整播放体验** | 专门播放页、可拖动 mini 播放条、队列、锁屏/控制中心、倍速、收藏、CarPlay |
| **主题与外观** | 明/暗/跟随系统、动态壁纸、深色红调 UI、单音符霓虹渐变 App 图标（现代简约扁平） |
| **iPad / CarPlay** | iPad 侧边栏三栏布局、横竖屏；CarPlay 模板 |
| **隐私优先** | 所有后端默认停用，不连任何作者服务器；设备 ID 纯本地生成；自建后端为可选 |

---

## 📦 版本与构建

| 项 | 值 |
|---|---|
| 最低系统 | **iOS 16.0**（`IPHONEOS_DEPLOYMENT_TARGET = 16.0`） |
| 编译环境 | GitHub Actions `macos-26`（低系统分支仍含 `if #available(iOS 26, *)` 的液态玻璃代码，需 iOS 26 SDK 才能编译，运行时自动降级到传统材质） |
| 产物 | **未签名 IPA**（`CODE_SIGNING_ALLOWED=NO`），需 AltStore / Sideloadly 等免费签名重签后安装 |
| Bundle ID | `cn.nastune.ios.sideload` |
| 工程 / target / scheme / 产物 | 统一为 `NasTune`（`NasTune.xcodeproj` / `NasTune.app` / `CFBundleName=NasTune`） |
| 当前版本 | **3.2.0（build 4）** |

### 安装

1. 在 [Actions](https://github.com/WeiDongTang/NasTune-iOS/actions) 最新成功的工作流里下载 `NasTune-unsigned.ipa`；
2. 用 AltStore / Sideloadly / 爱思助手等工具，用你自己的 Apple ID **签名**后安装到 iPhone / iPad；
3. 首次连接局域网 NAS 时，按系统提示允许「本地网络」权限。

> IPA 未签名，无法直接安装；这是 Sideload 分发方式，与 App Store 无关。

---

## 🔌 NAS 连接（v3.1 重点）

入口：**「我的」→「NAS 连接」**（右上角设置图标已取消，设置项已平铺进「我的」页）。

### 三种服务类型

| 服务类型 | 适用场景 | 地址示例 | 备注 |
|---|---|---|---|
| **群晖 DSM** | 已有群晖、装了 Audio Station 或开了 WebDAV | `https://nas.example.com:5001` | 三通道可切换；私有接口返回 402 时改用 WebDAV 或通用协议 |
| **飞牛 NAS（原生音乐）** | 飞牛 fnOS 自带「音乐」应用 | `http://192.168.1.10`（端口 5666） | 非公开接口，字段做容错解析；失败请用下方通用协议 |
| **OpenSubsonic / Subsonic** | 飞牛「音桥」、Navidrome、Airsonic 等 | `http://192.168.1.10:14040` + 路径 `/rest` | **最稳定、元数据最全**，推荐；默认 MD5 token 认证 |

### 为什么加入通用协议

群晖 `SYNO.AudioStation.*` 是**非公开私有 Web API**：部分 DSM 版本 / 账号权限下，
`song.cgi` 会返回 `402 Permission denied`（表现为「登录失败」，但同一账号用其他音乐 App 完全正常）。
v3.1 做了两件事：

1. **修复误报**：登录接口错误与业务接口错误分开处理，`402` 会给出「权限被拒绝 → 建议改用 WebDAV / OpenSubsonic」的中文说明，不再笼统报「登录失败」；地址支持裸 IP（自动补 `http://`）。
2. **换用成熟协议**：新增标准 OpenSubsonic / Subsonic 客户端，彻底绕开私有接口；飞牛也可通过其「音桥」以通用协议接入。

### 曲目如何接入播放

NAS 曲目挂在 `Song.nasItem` 可选字段上，复用全部播放 UI（播放页、mini 条、队列、CarPlay、锁屏），
在 `PlayerManager.loadCurrent` 最前面按 `nasItem.kind` 分发到对应客户端换取带鉴权直链，
**不新增任何 `SongSource` case**（避免引爆全工程 44 处穷举 switch）。
鉴权头 / token 通过 `AVURLAssetHTTPHeaderFieldsKey` 或 URL query 透传给 `AVURLAsset`。

---

## 🔒 后端与隐私

**默认不连接任何原作者服务器。**

- `DeviceReporter.backendEnabled = false` 是总开关，所有网络出口统一走 `performRequest` 闸门；
  原项目后端地址已全部替换为 RFC 2606 保留域名 `backend.invalid`（永不解析）。
- **设备 ID 是本地生成的**：`userID` 为本地 UUID（Keychain），`publicID` 为本地随机 6 位数字（UserDefaults），
  全新安装、无网络时也会显示。原项目后端历史上**可以**远程改写 ID、下发专属 ID 隐藏配色、封禁播放、
  解锁下载、推送公告——这些能力现已全部停用，但代码结构与字段契约完整保留。
- 云控 `RemoteControlStore.refreshIfNeeded`、`UpdateChecker` 均为空实现 / 本地返回，无 `URLSession` 调用。
- 下载权限默认解锁，避免后端停用后下载按钮失效。

### 想自建后端？

仓库内提供完整的 **[`docs/BACKEND_DEVELOPMENT_GUIDE.md`](docs/BACKEND_DEVELOPMENT_GUIDE.md)**（另有 HTML 可视化版）：
逐行核对自源码的**接口清单、请求/响应字段、鉴权、云控参数全表、数据库设计、启用改动清单、安全与合规建议**，
可直接交给其他 AI / 开发者据此编写配套后台。

---

## 🛠 从源码构建

```bash
# 需 macOS + Xcode 26（iOS 26 SDK）
brew install xcodegen
xcodegen generate                       # 由 project.yml 生成 NasTune.xcodeproj
xcodebuild clean archive \
  -project NasTune.xcodeproj -scheme NasTune \
  -sdk iphoneos -configuration Release \
  -archivePath build/NasTune.xcarchive \
  CODE_SIGNING_ALLOWED=NO
mkdir -p Payload && cp -R build/NasTune.xcarchive/Products/Applications/NasTune.app Payload/
zip -qry NasTune-unsigned.ipa Payload
```

CI 通过 `.github/workflows/build-unsigned-ipa.yml` 自动完成以上步骤，并校验
`MinimumOSVersion=16.0` 与未签名 payload。

---

## 📁 文档

| 文档 | 内容 |
|---|---|
| `README.md` | 本文件（项目概览 / 安装 / NAS 接入） |
| `docs/BACKEND_DEVELOPMENT_GUIDE.md` | **自建后端开发指南**（接口契约 / 云控 / 数据库 / 安全；§5.0 含「问题反馈」去向说明） |
| `CHANGELOG.md` | 版本变更记录 |
| `FEATURES.md` | 功能清单 |
| `VERSIONING.md` | 版本号与发版规则 |
| `THIRD_PARTY_NOTICES.md` | 第三方组件许可声明 |

---

## ⚠️ 能力边界（如实标注）

本仓库的 CI 在真实 macOS + Xcode 上编译，但开发协助环境为 Linux 沙箱，
**无 iOS 真机 / 模拟器 / 真实 NAS 设备**。

- **已验证**：GitHub Actions 真实 Xcode 编译、静态自检、未签名 payload 校验、本地化 key/value 一致性、源码内后端地址清零。
- **未验证**：SwiftUI 弹层与手势在真机上的表现、主题视觉、权限弹窗时机、三种 NAS 服务对真实设备的连通性、飞牛原生 API 各固件版本字段差异、CarPlay 实机。

**编译通过 ≠ 运行期无误**。装机后请重点验证：
「我的 → NAS 连接」各服务类型能否登录并列库、播放与下载；反复在「我的 ↔ 搜索」间切换确认页面不再上下飘动；展开任意设置分组确认菜单即时出现；下载一首歌后在「下载管理」里分享与删除。

---

## 📄 许可

主体为 **MIT 许可**（完整版权与许可声明见 `LICENSE`）。
`THIRD_PARTY_NOTICES.md` 记录参考播放页 / 队列样式等第三方组件的许可声明，分发时请一并保留。

本项目为个人自用的 Sideload 分发工程，与任何 NAS 厂商、音源服务无官方关联；
使用第三方音源时请遵守所在地区的版权法规与各平台条款。
