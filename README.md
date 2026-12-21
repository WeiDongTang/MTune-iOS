# MTune

一款可自托管的 iOS 音乐播放器：把群晖 / 飞牛 NAS 里的音乐，以及第三方在线音源，收进同一个播放器。

- 最低支持 iOS 16.0，适配 iPhone / iPad 与 CarPlay。
- 当前版本 **2.1.1**（build 号见 `project.yml` 的 `CURRENT_PROJECT_VERSION`，每次构建递增）。
- 基于开源项目 [Beans-Music](https://github.com/XIaodou0416/Beans-Music)（MIT）修改而来，面向「音乐主要存在自家 NAS 里」的用户：装上即可连接 NAS 播放，也可按需接入第三方音源、下载到本地。

---

## 主要特性

| 能力 | 说明 |
|---|---|
| NAS 曲库 | 群晖 DSM、飞牛 NAS 原生音乐、OpenSubsonic / Subsonic 通用协议（含飞牛「音桥」、Navidrome、Airsonic 等）。底部常驻「NAS」标签一键进入，支持「文件夹 / 全部歌曲」分段浏览、逐级目录、封面与完整元数据、曲库内搜索、下拉刷新、连接诊断 |
| 群晖三通道 | Audio Station / WebDAV + File Station / 自动探测降级；DSM 私有接口报错时自动回退 |
| 第三方音源 | 自定义音源脚本（LX Music 格式）+ 可配置在线搜索；来源链接添加的音源可直接更新，重复导入自动合并 |
| 下载与管理 | 音质可选、断点续传、分「正在下载 / 下载完成」两段、已下载歌曲离线播放与离线歌词 |
| 播放体验 | 播放页、mini 条、队列、锁屏 / 控制中心、倍速、收藏、CarPlay |
| 外观 | 明 / 暗 / 跟随系统、动态壁纸、多种播放页风格 |

---

## 安装

1. 从 [Releases](https://github.com/WeiDongTang/MTune-iOS/releases) 下载最新的 `MTune-unsigned-v<版本>-build<构建号>.ipa`；
2. 用 AltStore / Sideloadly / 爱思助手等工具，以你自己的 Apple ID 签名后安装到 iPhone / iPad；
3. 首次连接局域网 NAS 时，按系统提示允许「本地网络」权限。

产物为未签名 IPA（`CODE_SIGNING_ALLOWED=NO`），iOS 不允许直接安装，需自行签名重签后使用。这是 Sideload 分发方式，与 App Store 无关。

---

## 构建与发布

未签名 IPA 由 GitHub Actions（`macos-26` runner）在每次推送 `main` 分支时自动构建并发布到 [Releases](https://github.com/WeiDongTang/MTune-iOS/releases)。

> **⚠️ 发布采用「不可变版本存档」策略，发版钥匙是 build 号：**
>
> 每次发布用 `v<版本>-build<build号>` 作为唯一 tag（如 `v2.1.1-build16`），
> **tag 已存在就跳过、绝不覆盖**。
>
> 因此，**改动代码后如果想让新构建真正产出一个新的 ipa，必须先把 `project.yml` 里的
> `CURRENT_PROJECT_VERSION` 递增**（如 `15` → `16`），否则 build 号没变、
> 对应 tag 已存在，构建虽成功但不会生成新产物。

发版步骤：

1. 编辑 `project.yml`，递增 `targets.MTune.settings.base` 下的 `CURRENT_PROJECT_VERSION`（build 号 +1）；
   版本号 `MARKETING_VERSION` 按需修改（修 Bug +0.0.1，新功能 +0.1 清空补丁位）。
2. 提交并推送到 `main`，自动触发构建。
3. 构建完成后，在 Releases 里出现新 tag `v<版本>-build<build号>` 及 `MTune-unsigned-v<版本>-build<build号>.ipa`。

完整规则见 [`VERSIONING.md`](VERSIONING.md)。

---

## 引用与来源声明

本项目是在开源项目 **Beans-Music** 的基础上逐步修改而来，并参考、改编了以下开源项目。特此单独列出：

### 上游项目（本项目直接修改来源）

| 项目 | 仓库 | 许可 | 说明 |
|---|---|---|---|
| **Beans-Music** | https://github.com/XIaodou0416/Beans-Music | MIT | 本项目的基础代码。基于其早期兼容 iOS 15 / 16 的版本（v1.6.6 附近，原作者内部版本号记为 1.6.5.1）逐步修改而来，后续在其上新增了 NAS 曲库、第三方音源更新、下载管理、本地化等能力 |

### 作为协议 / 实现依据的项目

| 项目 | 仓库 | 许可 | 用途 |
|---|---|---|---|
| **Primuse（猿音）** | https://github.com/chenqi92/primuse | AGPL-3.0 | NAS 客户端协议与播放层实现思路：群晖 Audio Station / File Station 接口、飞牛原生音乐接口、OpenSubsonic 对接、`NASStreamLoader` 鉴权直链与 CUE 转码等，依据其逆向结论重新实现 |
| **wp_MusicApi** | https://github.com/GitHub-ZC/wp_MusicApi | 见其仓库 | QQ 音乐接口逆向结论参考 |

### 改编 UI / 交互的项目（详见 `THIRD_PARTY_NOTICES.md`）

| 项目 | 仓库 | 许可 | 用途 |
|---|---|---|---|
| **Moumusic** | https://github.com/jiajia2222/Moumusic | LGPL-3.0 | Apple Music 播放队列、搜索页交互、本地歌单导入、唱片播放模式 |
| **kumone** | https://github.com/missuo/kumone | GPL-3.0 / LGPL-3.0 | 参考播放页版式 |
| **ShipSwift** | https://github.com/signerlabs/ShipSwift | MIT | 动态壁纸 shader（分形云层、墨水、液态金属等） |
| **DuoLikeAnimation** | https://github.com/elijah-semyonov/DuoLikeAnimation | MIT | 设备倾斜液态玻璃折叠效果 |

> 上述项目各自的许可与版权声明已在 `THIRD_PARTY_NOTICES.md` 中逐项保留。分发本项目时请一并保留该文件。
> 本项目与上述项目、以及任何 NAS 厂商、音源服务均无官方关联。

---

## NAS 连接

内置三种服务类型，在「NAS」标签页右上角齿轮（或「我的 → NAS 连接」）里切换：

- **群晖 DSM**：Audio Station（曲库 / 封面 / 歌词较全）/ WebDAV + File Station（官方 API）/ 自动探测降级三通道。
- **飞牛 NAS 原生音乐**：`/music/api/v1` 网关，登录拿 token 后列库、封面、流播放。
- **OpenSubsonic / Subsonic**：标准 `u/t/s/v/c/f` 认证（MD5 token，可切明文），覆盖 Navidrome、Airsonic、飞牛「音桥」等。

NAS 曲目统一映射为 `Song.nasItem`，复用全部播放 UI；播放走自定义 `NASStreamLoader`（`AVAssetResourceLoaderDelegate`）自行注入鉴权头与 Range，不依赖私有 header 字段。群晖、飞牛的登录 / 列库 / 播放协议依据 Primuse 的一手实现重新编写，修复了常见「连不上」「无法播放」的根因。

---

## 目录结构

| 路径 | 用途 |
|---|---|
| `Beans/` | 主 App 源码（SwiftUI）、资源、本地化；NAS 模块在 `Beans/NAS/` |
| `BeansTests/` | 单元测试 |
| `Server/` | 独立后端（Python FastAPI），详见 `Server/README.md` |
| `project.yml` | XcodeGen 工程描述 |
| `CHANGELOG.md` | 版本变更记录 |
| `FEATURES.md` | 功能清单 |
| `VERSIONING.md` | 版本号与发版规则 |
| `THIRD_PARTY_NOTICES.md` | 第三方组件许可声明 |
| `LICENSE` | 本项目许可证（MIT） |

---

## 许可

本项目主体采用 **MIT 许可**（完整版权与许可声明见 `LICENSE`），与上游项目 Beans-Music 保持一致。

- 上游项目 [Beans-Music](https://github.com/XIaodou0416/Beans-Music)（MIT）的版权与许可声明保留于 `LICENSE`。
- NAS 客户端与播放层参考 Primuse（AGPL-3.0）的协议实现重新编写，Primuse 的许可声明适用于其中受保护的部分。
- UI / 交互层改编自 Moumusic（LGPL-3.0）、kumone（GPL-3.0 / LGPL-3.0）、ShipSwift（MIT）、DuoLikeAnimation（MIT）等，详见 `THIRD_PARTY_NOTICES.md`。

使用第三方音源时，请遵守所在地区的版权法规与各平台条款。
