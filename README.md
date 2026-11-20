# MTune

> 一款可自托管的 iOS 音乐播放器：把**群晖 / 飞牛 NAS**里的音乐、以及**第三方音源**，收进同一个播放器。
> 基于 MIT 许可的开源播放器项目重构，**最低支持 iOS 16**，适配 iPad 大屏与 CarPlay。
> 当前版本 **3.3.12（build 17）**。

MTune 面向「音乐主要存在自家 NAS 里」的用户：装上就能连 NAS 播放，也能按需接入第三方音源、下载到本地。
v3.3 起默认连接一个**可选的自建后端** `https://mtune.naeeo.com`（设备注册、反馈、公告与汽水音乐解析），
采用 **fail-open** 设计：后端未部署或不可达时 App 完全正常使用、不锁死任何功能；
所有 NAS 连接信息与下载文件仍只保存在本机。

---

## ✨ 主要特性

| 能力 | 说明 |
|---|---|
| **多 NAS 服务** | 群晖 DSM、飞牛 NAS 原生音乐、OpenSubsonic / Subsonic 通用协议（含飞牛「音桥」、Navidrome、Airsonic 等），在「我的 → NAS 连接」里切换；**v3.3.4 起主页 / 精选 / 歌单三页长按标题的平台菜单里都有「NAS 曲库」入口**（未配置常显并引导连接），打开后是完整曲库页：「文件夹 / 全部歌曲」分段、按 NAS 目录逐级浏览、封面与完整元数据、连接诊断；**v3.3.5 起播放页 / 锁屏 / mini 条也能显示 NAS 封面，歌词按「本地 sidecar 优先 + 在线兜底」**；v3.3 依 primuse 真实协议修复群晖 402 与飞牛鉴权，v3.3.3 播放层按 primuse 彻底重做（详见「NAS 连接」章节与源码 `Beans/NAS/`） |
| **群晖三通道** | Audio Station（曲库/封面/歌词更全）/ WebDAV + File Station（官方 API 最稳）/ 自动探测降级；DSM 私有接口报错时自动回退 |
| **成熟通用协议** | OpenSubsonic 用标准 `u/t/s/v/c/f` 认证（MD5 token，可选明文），`ping / search3 / getArtists / getAlbum / stream / getCoverArt` 全覆盖 |
| **第三方音源** | LX Music 自定义音源脚本（仅换链）+ 可配置在线搜索 Provider；支持自定义源管理与音质选择；**v3.3.12 起从来源链接添加的音源可直接更新，重复导入同一链接自动合并** |
| **下载与管理** | 音质可选，直链 TTL 失效自动重解析；**下载完成不自动弹出分享面板**，文件统一保存到 `Documents/MTuneDownloads` 并登记到「我的 → 下载管理」；**v3.3.9 起分「正在下载 / 下载完成」两段**，批量下载关闭页面仍继续、单曲任务同样可见，已下载歌曲可点击直接离线播放；**v3.3.10 起两段列表都支持左滑删除**，点击「⋯」弹出菜单、点击行直接播放；**v3.3.11 起播放已下载歌曲支持离线歌词** |
| **完整播放体验** | 专门播放页、可拖动 mini 播放条、队列、锁屏/控制中心、倍速、收藏、CarPlay |
| **主题与外观** | 明/暗/跟随系统、动态壁纸、深色红调 UI、单音符霓虹渐变 App 图标（现代简约扁平） |
| **iPad / CarPlay** | iPad 侧边栏三栏布局、横竖屏；CarPlay 模板 |
| **隐私优先 · fail-open** | 默认连接可选的自建后端 `mtune.naeeo.com`，设备 ID 纯本地生成；**后端不可用完全无感、不影响任何功能**，播放 / 搜索 / 下载 / 本地音乐 / NAS 都不依赖后端；汽水凭证只在服务端配置 |

---

## 📦 版本与构建

| 项 | 值 |
|---|---|
| 最低系统 | **iOS 16.0**（`IPHONEOS_DEPLOYMENT_TARGET = 16.0`） |
| 编译环境 | GitHub Actions `macos-26`（低系统分支仍含 `if #available(iOS 26, *)` 的液态玻璃代码，需 iOS 26 SDK 才能编译，运行时自动降级到传统材质） |
| 产物 | **未签名 IPA**（`CODE_SIGNING_ALLOWED=NO`），需 AltStore / Sideloadly 等免费签名重签后安装 |
| Bundle ID | `cn.mtune.ios.sideload` |
| 工程 / target / scheme / 产物 | 统一为 `MTune`（`MTune.xcodeproj` / `MTune.app` / `CFBundleName=MTune` / `MTune-unsigned.ipa`） |
| 当前版本 | **3.3.12（build 17）** |

### 安装

1. 从 [Releases](https://github.com/WeiDongTang/MTune-iOS/releases/tag/mtune-unsigned-latest) 下载最新的 `MTune-unsigned.ipa`；
2. 用 AltStore / Sideloadly / 爱思助手等工具，用你自己的 Apple ID **签名**后安装到 iPhone / iPad；
3. 首次连接局域网 NAS 时，按系统提示允许「本地网络」权限。

> 每次构建把未签名 IPA **直发 GitHub Releases**；v3.3.8 起为**双轨**：固定 tag `mtune-unsigned-latest`
> 始终指向最新版，同时每次构建新建不可变的版本存档 `v<版本>-build<build>`，**历史版本不再被覆盖或删除**。
> **不额外打 zip 压缩包**、也无需再从 Actions artifact 下载；`xcodebuild.log` 仍作为构建日志 artifact 保留。
> IPA 未签名，无法直接安装；这是 Sideload 分发方式，与 App Store 无关。

---

## 🔌 NAS 连接

**两类入口，用途不同**：

| 入口 | 用途 |
|---|---|
| **主页 / 精选 / 歌单：长按标题 → 平台菜单 →「NAS 曲库」** | **看歌和播歌**（v3.3.4 起统一入口）。三个页面长按标题弹出的平台切换菜单里都有一项「NAS 曲库」（未配置显示「NAS 曲库 · 去连接」），点击打开完整曲库页：顶部「文件夹 / 全部歌曲」分段切换、按 NAS 真实目录逐级浏览（可「播放本目录」）、封面 + 完整元数据（艺人 / 专辑 / 流派 / 年份 / 码率 / 格式 / 时长）、曲库内搜索、下拉刷新、点歌播放、分页增量渲染、可折叠「连接诊断」；**未配置时曲库页内直接给出「连接你的 NAS」引导与「连接设置」按钮** |
| **「我的」→「NAS 连接」** | 纯设置：填地址 / 账号 / 密码、切换服务类型与群晖通道、修改 WebDAV 音乐根目录；曲库页右上角齿轮也可打开同一设置 |

> **v3.3.4 入口调整**：此前 NAS 曲库是「歌单」页一个可拖拽排序的板块卡片，层级深、还被夹在一堆在线歌单板块里。
> 本版移除该板块，改为在**主页 / 精选 / 歌单三个页面的长按平台菜单**里各放一个跳转入口，
> 菜单项始终可见（常显），未配置显示引导。它是「跳转打开曲库页」，**不参与平台切换**，
> 因此没有给 `SearchProvider` / `LibraryProvider` 增加 case、也不影响后端「启用平台」下发。
> 菜单项标题只读 `NASConnection.load()`（非主线程隔离），避免与 `confirmationDialog` 的并发冲突；
> 点击后由全局 `NASLibraryPresenter` 延后一拍呈现 `NASView`，绕开弹窗 dismiss 与 sheet present 的时序问题。
> 老用户已保存的板块顺序里若含旧「NAS 曲库」，`SectionOrderStore.load` 会自动剔除。
>
> 历史：v3.3.1 把完整曲库页挂到「歌单」页；v3.3.3 曲库升级——「文件夹 / 全部歌曲」分段浏览、
> `NASItem` 补全路径与元数据、封面鉴权自取缓存、「全部歌曲」分页增量渲染 + 缓存后台解码，
> 解决 iOS 17 设备「进入曲库页慢」的问题。

当前内置三种服务类型，在「我的 → NAS 连接」里切换：**群晖 DSM**（三通道）、
**飞牛 NAS 原生音乐**、**OpenSubsonic / Subsonic 通用协议**（覆盖 Navidrome、Airsonic、
飞牛「音桥」等）。曲目统一映射为 `Song.nasItem`，复用全部播放 UI。

v3.3 参考开源项目（primuse）的真实接口实现，修复了群晖与飞牛「连不上」的根因：

- **群晖 402 根因**：登录会话名改为 `AudioStation`（DSM 按会话名区分套件，用错名字访问
  `SYNO.AudioStation.*` 会被判 402）；登录改 `auth.cgi` + POST 表单，避免中文密码在 GET query
  被编码扭曲；`SYNO.API.Info` 改前缀探测 + 版本协商 + 安全路径校验；列库补 `library=all`。
  裸 IP、私有接口 402 中文提示、三通道自动降级等既有能力全部保持。
- **飞牛鉴权根因**：补齐 `deviceId`、正确解析 `userToken`、改用 `Cookie: music-token=`、
  按 Web 端规则计算 `authx` MD5 签名头、列库分页改真实的 `page/size`、补全会话失效码。
  修复前缺 Cookie 与 `authx` 签名是连不上的直接原因。

> 关于「更多来源」：primuse 支持的云盘类（115 / 123 / 百度 / 阿里云盘 / OneDrive 等）、
> 媒体服务器类（Jellyfin / Emby / Plex）、文件协议类（SMB / FTP / SFTP / NFS / S3）中，
> 云盘与 SMB/FTP/SFTP/NFS 需要 OAuth 授权或第三方原生库（iOS `URLSession` 不支持这些协议），
> 在「不破坏现有功能、不引入重型依赖」前提下无法低成本集成。本项目保留现有三种服务类型
> （其中 OpenSubsonic 已可对接 Navidrome / Airsonic / Jellyfin 的 Subsonic 插件等通用媒体源），
> 未集成的部分不提供空壳入口。详见 [`Beans/NAS/`](Beans/NAS/) 源码。

### 曲目如何接入播放

NAS 曲目挂在 `Song.nasItem` 可选字段上，复用全部播放 UI（播放页、mini 条、队列、CarPlay、锁屏），
在 `PlayerManager.loadCurrent` 最前面按 `nasItem.kind` 分发到对应客户端换取带鉴权直链，
**不新增任何 `SongSource` case**（避免引爆全工程穷举 switch）。

**v3.3.3 起按 primuse 彻底重做播放层**：不再用私有 key `AVURLAssetHTTPHeaderFieldsKey`
把 `Cookie: sid=` 注入 `AVURLAsset`（该做法在 iOS 17 的重定向 / 非标端口下不稳，是群晖
「无法播放」的直接原因）。改为新增 `NASStreamLoader`：自定义 scheme `mtunenas://` +
`AVAssetResourceLoaderDelegate` + 独立 `URLSession`（`ephemeral`、`httpCookieStorage = nil`），
自己注入鉴权头、`Range`、`Accept-Encoding: identity`，探测 `206 / Content-Range / Content-Type`
并回填 `contentInformationRequest`，识别二进制端点回 `HTTP 200 + JSON` 错误体，会话码
`105/106/107/119/150` 等失效时强制重登并重新解析直链。群晖 `stream.cgi` 的请求形状与 primuse
一致；CUE 整轨虚拟音轨 `music_v_` 改走 `method=transcode&format=mp3` + `/0.mp3` 后缀
封装。同时全面禁用 NAS 曲目的跨平台兜底——NAS 是本地 / 局域网资源，没有「换平台」语义，
`AVPlayerItem` 失败时不再误弹「当前平台无法播放，正在查找其他平台同一歌曲」去在线平台搜同名歌，
而是直接给出真实失败原因并提示检查「连接诊断」。

**v3.3.5 补齐播放页封面与歌词**：此前 `asSong()` 的封面是 `nil`，且 NAS 曲目借用 `.netease`
导致 `loadLyrics()` 拿合成 ID 去网易云查歌词必然为空；更根本的是通用图片链路（`CoverImage` /
锁屏 `MPMediaItemArtwork` / 封面取色）都是裸 URL 加载，带不了 `_sid` / Cookie / `authx` 鉴权头。
本版新增 `NASArtworkStore`：用带鉴权的 `coverRequest(for:)` 下载封面 → 转 JPEG 落
`Caches/MTuneNASArtwork/<key>.jpg` → 只对外给 `file://` URL，由 `PlayerManager.nasArtworkURL`
发布给播放页 / 锁屏 / mini 条 / 取色链路，**不改 `Song` 模型**；服务端封面缺失时
群晖按 primuse 命名规则回退读同目录封面图。

**v3.3.6 修复播放页大封面空白**：v3.3.5 后锁屏 / 通知栏 / mini 条 / 曲库列表都已正常显示 NAS 封面，
唯独全屏播放页大封面空白。根因是播放页 `displayCoverURL` 取值多了 `nasItem` 门槛（队列持久化还原后
可能失效），且大封面 `CoverImage` 叠 `matchedGeometryEffect` + `.id()` 时本地 `file://` 封面依赖的异步
图片加载器偶发漏触发。本版让播放页取值与 mini 条 / 锁屏统一、并让 `CoverImage` 对本地封面**同步直读**，
两处都带 `file://` 限定，在线歌曲封面逻辑不变。

**v3.3.7 补齐另两种播放器风格的封面**：v3.3.6 只修了「经典封面」——`ReferencePlaybackView`
（Apple Music）与 `RecordPlayerView`（唱片模式）是独立视图，各自计算 `displayCoverURL`，
仍只取 `customCovers` / `song.coverURL`，而 NAS 曲目 `coverURL` 为 `nil`。本版把两个视图的取值链
统一补上 `player.nasArtworkURL`，三种风格的大封面、歌词页小封面、模糊背景与唱片盘面一致显示；
不触碰 NAS 播放层、歌词、曲库与 Server 端。

**v3.3.8 三项**：① CI 改双轨发布，固定 `mtune-unsigned-latest` 仍指向最新版，每次构建另建不可变存档
`v3.3.8-build13`，历史版本不再被覆盖；② 新增「锁屏 / 车载歌词」四档（关闭 / 锁屏通知 / 车载 / 两者），
因 iOS 系统锁屏不开放逐字歌词、Now Playing 也不支持歌词字段，用可覆盖的本地通知与车机 AVRCP 标题字段替代，
最低系统仍 iOS 16、不含灵动岛；③ NAS 曲库首次打开即自动执行轻量通道探测（与整库扫描解耦、按连接指纹去重），
不必再手动点刷新图标。

**v3.3.9 下载与离线**：批量下载改为应用内后台队列，关闭批量下载页面仍继续下载；新建
`DownloadTaskCenter` 统一登记单曲 / 批量任务（排队中 / 下载中 / 失败 / 中断，持久化到 `tasks.json`，
重启后可手动重试），「我的 → 下载管理」分「正在下载 / 下载完成」两段，进度条与百分比收敛到前者。
单曲下载时页面浮层与歌曲行内改显「《歌名》下载中」文字，两处数据源独立，不影响下载管理里的进度条。
下载完成的歌曲点击整行直接播放本地文件（`Song.localFileURL` → `loadCurrent` 短路到 `file://`），
支持「播放全部」离线连播、真实时长与离线侧车封面；本地文件失败直接提示损坏 / 删除重下，不再误触
跨平台回退。最低系统仍 iOS 16，未引入系统级后台会话权限。

**v3.3.12 第三方音源更新**：通过链接添加的自定义音源现在可以直接在音源列表里点「更新」重新获取，
也可一键「全部更新」；远程新增的音源会自动加入，本地已有的不会被删除。更新时保留启用状态、排序位置
和你手动改过的名称；再次导入同一个链接会直接更新已添加的音源，不再产生重复条目。编辑音源时可查看或
补填来源链接，列表里也会显示来源，方便识别哪些音源可更新。

**v3.3.11 已下载歌曲歌词**：播放已下载歌曲现在会显示歌词，断网也能看，并保留翻译与逐字滚动效果。
下载时自动把歌词随音频一起保存；升级前已下载的歌在有网络时会自动补全，之后离线可用。下载管理顶部
提供「补全歌词」批量操作，单曲可「重新匹配歌词」纠正错配；音频文件内嵌歌词也能直接读取。锁屏通知歌词
与车载歌词四档对已下载歌曲同步生效。

**v3.3.10 下载管理交互**：「下载完成」列表点击歌曲右侧「⋯」按钮弹出操作菜单（播放 / 分享 / 删除），
点击歌曲其它区域直接播放，修复旧版点三点会直接播放、需长按才出菜单的问题；「正在下载」与「下载完成」
两段列表都改为标准 `List` 并支持左滑——下载完成可左滑分享 / 删除，正在下载可左滑移除，失败或中断项
还可左滑重试。App 内更新日志重新梳理，仅保留功能更新与问题修复，构建 / 发布 / 接口实现等不再出现在界面里。

歌词按用户选择的「**本地优先 + 在线兜底**」：`PlayerView` 与 `MiniPlayerView` 对 `nasItem`
短路到 `NASLyricsProvider`（独立 `nas:` 缓存键）。对照 primuse 核对后确认
**群晖 Audio Station 没有歌词 CGI**，因此群晖用 `SYNO.FileStation.List` + `Download` 读同目录同名
`.lrc` / `.ttml` / `.vtt`；飞牛接原生 `/lyric/list?trackGUID=`；OpenSubsonic 接
`getLyricsBySongId` → 回落 `getLyrics`；三者都缺才按「歌名+艺人」查在线歌词。
`NASLyricNormalizer` 负责 UTF-8 / UTF-16 / GB18030 解码与 VTT / TTML → LRC 时间轴转换，
纯文本无时间轴时不伪造时间轴。详见 [`Beans/NAS/NASMediaProvider.swift`](Beans/NAS/NASMediaProvider.swift)
与 [`NASLyricTools.swift`](Beans/NAS/NASLyricTools.swift)。

---

## 🤖 自建后端（可选）

v3.3 起，App 默认连接一个**可选的自建后端** `https://mtune.naeeo.com`（域名集中在 `Beans/MTuneBackend.swift`）。
同一域名下提供两套接口：

- `/beans/*`：设备注册、心跳、问题反馈、公告、下载授权、专属 ID、开发者接口；
- `/qishui/*`：汽水音乐解析（歌单 / 搜索 / 播放直链 / 歌词 / 评论）。

后端是独立项目，位于仓库的 **[`Server/`](Server/)** 目录：Python FastAPI + uvicorn + httpx + sqlite3，
可一键用 Docker 部署，并自带**管理后台 UI**（`/admin`，由 `ADMIN_TOKEN` 口令保护：
概览仪表盘 / 设备 / 反馈 / 公告 / 下载授权 / 专属 ID / 汽水配置 / 接口自检）。后台支持
**深色 / 浅色双主题一键切换**（本地记忆 + 跟随系统）、宽屏自适应铺满、移动端友好；设备列表展示完整
设备码并支持一键复制，可从设备行快捷授予专属 ID / 授权下载。域名已配置 SSL，SSL 在外部反代终止。

```bash
cd Server && cp .env.example .env && docker compose up -d --build
```

部署前按需编辑 `.env`（`ADMIN_TOKEN` 等配置）。服务端部署完成后，App **重启即自动连上，无需重新构建**。
> **汽水凭证只在服务端配置**（cookie / 凭证绝不进入 App）；`/qishui/*` 零 cookie 即可用。

### fail-open：后端不可用完全无感

后端是「锦上添花」，不是运行前提：

- **自动流程静默降级**：启动上报（`reportLaunch`）、心跳、反馈历史在后端未部署 / 不可达 / 返回错误时静默失败，仅记 debug 日志、不弹提示、不阻塞任何界面。
- **异常数据绝不锁死功能**：`applyServerState` 加了门禁，只有后端明确返回 `ok == true` 的合法响应才会写入本地状态，因此错误或非法响应绝不会把「下载权限」锁死、也不会把设备误判为拉黑。
- **不依赖后端的能力照常可用**：播放、搜索、下载、本地音乐、NAS 全部独立于后端。
- **用户主动操作有中性提示**：提交反馈、开发者工具在后端离线时给出「后端暂不在线」一类提示，属预期行为。

设备 ID 仍是**纯本地生成**（`userID` 为本地 UUID / Keychain，`publicID` 为本地随机 6 位数字 / UserDefaults），
全新安装、无网络时也会显示。

### 接口契约与自建文档

完整的 **[`docs/BACKEND_DEVELOPMENT_GUIDE.md`](docs/BACKEND_DEVELOPMENT_GUIDE.md)** 逐行核对自源码，
含 `/beans/*` 与 `/qishui/*` 的接口清单、请求/响应字段、`devicePayload()` 字段、`BackendResponse` 的
`CodingKeys`、multipart `attachments[]`、错误码映射、云控参数全表、数据库设计与安全合规建议。
换成自己的域名只需改 `Beans/MTuneBackend.swift` 一个文件。

---

## 🛠 从源码构建

```bash
# 需 macOS + Xcode 26（iOS 26 SDK）
brew install xcodegen
xcodegen generate                       # 由 project.yml 生成 MTune.xcodeproj
xcodebuild clean archive \
  -project MTune.xcodeproj -scheme MTune \
  -sdk iphoneos -configuration Release \
  -archivePath build/MTune.xcarchive \
  CODE_SIGNING_ALLOWED=NO
mkdir -p Payload && cp -R build/MTune.xcarchive/Products/Applications/MTune.app Payload/
zip -qry MTune-unsigned.ipa Payload
```

CI 通过 `.github/workflows/build-unsigned-ipa.yml` 自动完成以上步骤，校验
`MinimumOSVersion=16.0` 与未签名 payload 后，把 `MTune-unsigned.ipa` 发布到 GitHub Releases：
固定 tag `mtune-unsigned-latest` 更新为最新版，另新建不可变存档 tag `v<版本>-build<build>`（已存在则跳过，不覆盖历史），
不再上传 IPA artifact、也不额外打 zip；`xcodebuild.log` 仍作为 artifact 保留（工作流 `permissions: contents: write`）。

---

## 📁 文档与目录

| 文档 | 内容 |
|---|---|
| `README.md` | 本文件（项目概览 / 安装 / NAS 接入） |
| `Server/` | **自建后端**（Python FastAPI + uvicorn + httpx + sqlite3；`Dockerfile` / `docker-compose.yml` / `.env.example` / `Caddyfile` / `/admin` 管理后台；见 `Server/README.md`） |
| `docs/BACKEND_DEVELOPMENT_GUIDE.md` | **自建后端开发指南**（`/beans/*` 与 `/qishui/*` 接口契约 / 云控 / 数据库 / 安全；§5.0 含「问题反馈」去向说明） |
| `Beans/MTuneBackend.swift` | 后端域名集中配置（`origin` / `beansRoot` / `qishuiRoot`） |
| `CHANGELOG.md` | 版本变更记录 |
| `FEATURES.md` | 功能清单 |
| `VERSIONING.md` | 版本号与发版规则 |
| `THIRD_PARTY_NOTICES.md` | 第三方组件许可声明 |

---

## ⚠️ 能力边界（如实标注）

本仓库的 CI 在真实 macOS + Xcode 上编译，但开发协助环境为 Linux 沙箱，
**无 iOS 真机 / 模拟器 / 真实 NAS 设备**。

- **已验证**：GitHub Actions 真实 Xcode 编译、静态自检、未签名 payload 校验、本地化 key/value 一致性、后端域名集中配置。
- **未验证**：SwiftUI 弹层与手势在真机上的表现、主题视觉、权限弹窗时机、各类 NAS 来源对真实设备的连通性、飞牛原生 API 各固件版本字段差异、CarPlay 实机。

**编译通过 ≠ 运行期无误**。装机后请重点验证：
「我的 → NAS 连接」各服务能否登录并列库、播放与下载；反复在「我的 ↔ 搜索」间切换确认页面不再上下飘动；展开任意设置分组确认菜单即时出现；下载一首歌后确认不再自动弹分享，并在「下载管理」里完成分享与删除。

---

## 📄 许可

主体为 **MIT 许可**（完整版权与许可声明见 `LICENSE`）。
`THIRD_PARTY_NOTICES.md` 记录参考播放页 / 队列样式等第三方组件的许可声明，分发时请一并保留。

本项目为个人自用的 Sideload 分发工程，与任何 NAS 厂商、音源服务无官方关联；
使用第三方音源时请遵守所在地区的版权法规与各平台条款。
