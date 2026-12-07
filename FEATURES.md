# MTune 功能清单

> 基于开源项目 [Beans-Music](https://github.com/XIaodou0416/Beans-Music)（MIT）修改而来，并参考 Primuse、Moumusic 等开源项目；最低运行系统 **iOS 16.0**；当前版本 **2.1.1（build 1）**。以下为当前工程实际具备的能力。

## 一、NAS 连接（群晖 / 飞牛 / 通用协议）

1. **多种服务类型**（「我的 → NAS 连接」切换）：
   - 群晖 DSM：三通道 **Audio Station**（音乐库 / 封面 / 歌词）/ **WebDAV + File Station**（官方 API）/ **自动**探测降级。
   - 飞牛 NAS 原生音乐：`/music/api/v1` 网关，SHA256 密码 + `deviceId` 登录拿 `userToken`，后续请求带 `Cookie: music-token=` 与飞牛 Web 端 `authx` MD5 签名头，曲库 / 封面 / 流播放（非公开接口，防御式字段解析）。
   - OpenSubsonic / Subsonic：标准 `u/t/s/v/c/f` 认证（MD5 token，可切明文），`ping / search3 / getArtists / getAlbum / stream / getCoverArt`；兼容飞牛「音桥」、Navidrome、Airsonic 等。
   - **v3.3 连接修复（依据 primuse 一手源码）**：群晖登录会话名改为 `AudioStation` 修复 402、
     `auth.cgi` + POST 表单登录、API 前缀探测 + 版本协商 + `library=all`；飞牛补 `deviceId`/`userToken`/
     `music-token` Cookie/`authx` 签名/`page·size` 分页。现有三通道与 Subsonic 能力保持不变。
2. **402 修复**：登录接口错误与业务接口错误分离，DSM 官方错误码中文映射；私有接口 `402` 给出「权限被拒绝 → 改用 WebDAV / OpenSubsonic」建议。
3. 地址容错：裸 IP 自动补 `http://`、去尾部斜杠；端口 / 路径自动探测、多通道降级；会话型直链（token / `_sid`）切歌重新解析。
4. NAS 曲目映射为统一 `Song` 模型（`Song.nasItem`），复用全部播放 UI、队列与收藏，不改动音源穷举分支。
   **v3.3.3 起播放走 `NASStreamLoader`**（自定义 scheme + `AVAssetResourceLoaderDelegate`），
   由 App 自己用 `URLSession` 注入鉴权头与 Range，不再依赖 `AVURLAssetHTTPHeaderFieldsKey`；
   同时处理会话失效重登、CUE 整轨转码、二进制端点回 JSON 错误体，并全面禁用 NAS 曲目的跨平台回退。
5. 局域网访问：Local Network 权限说明、Bonjour 服务发现、全局网络状态提示。
6. **曲库浏览入口（v3.3.1）**：「歌单」页新增「NAS 曲库」分区（卡片摘要：状态 / 服务类型 / 通道 / 曲目数），
   点击进入完整曲库页 —— 列表、曲库内搜索、下拉刷新、点歌播放；以 sheet 模态呈现并显式注入 `PlayerManager`。
   修复「能登录却找不到歌曲」：曲库页此前已实现但从未挂到任何入口。
7. **列库诊断（v3.3.1）**：曲库页常驻可折叠「连接诊断」，显示服务类型、脱敏地址（仅 scheme+host+port）、
   当前通道、扫描范围、本次读取首数、耗时、扫描时间、数据来源（实时 / 缓存）与原始错误；
   曲库为空时按服务类型给出可操作提示（改音乐根目录 / 切通道 / 检查套件权限 / 重扫 / 连接设置）。
   诊断不含账号、密码或任何会话凭据。
8. **曲库浏览升级（v3.3.3）**：顶部「文件夹 / 全部歌曲」分段。文件夹视图按 NAS 真实目录逐级导航
   （无路径的服务按「艺人 / 专辑」生成虚拟目录），支持「播放本目录」；搜索时自动平铺匹配结果。
   曲目行展示**封面**（按各服务鉴权头加载并做内存缓存）与完整元数据（艺人 / 专辑 / 流派 / 年份 /
   容器 / 码率 / 采样率 / 时长）。大曲库改为分页增量渲染，缓存解码移至后台线程，改善 iOS 17 进入曲库页的流畅度。
   `NASItem` 新增字段全部可选并兼容旧缓存，`stableSongID` 保持不变。
9. **曲库入口调整（v3.3.4）**：移除「歌单」页那个可拖拽排序的 NAS 板块卡片，改为在
   **主页 / 精选 / 歌单三个页面长按标题弹出的平台菜单**里各放一个「NAS 曲库」跳转项（常显，
   未配置时标题显示「去连接」，曲库页内自带连接引导）。菜单项是打开曲库页的跳转入口，
   **不切换平台 source**、不修改 `SearchProvider` / `LibraryProvider` 枚举；
   由全局 `NASLibraryPresenter` 统一呈现 `NASView`（延后一拍绕开弹窗时序冲突）；
   旧板块排序由 `SectionOrderStore` 自动清理。「我的 → NAS 连接」设置入口保留。
10. **播放页封面与歌词（v3.3.5）**：NAS 曲目在播放页 / 锁屏 / mini 条显示封面，封面取色同步生效。
    `NASArtworkStore` 用带鉴权的 `coverRequest(for:)` 下载封面后转 JPEG 落 `Caches/MTuneNASArtwork`，
    对外只给 `file://` URL，`PlayerManager.nasArtworkURL` 发布给各播放界面 —— **不改 `Song` 模型、
    不改持久化**；服务端封面缺失时，群晖按 primuse 命名规则回退读同目录封面图。
11. **NAS 歌词「本地优先 + 在线兜底」（v3.3.5）**：播放页与 mini 条歌词对 `nasItem` 短路到
    `NASLyricsProvider`（独立 `nas:` 缓存键）。群晖 Audio Station 无歌词 CGI，按 primuse 用
    `SYNO.FileStation.List` + `Download` 读同目录同名 `.lrc` / `.ttml` / `.vtt`；飞牛接原生 `/lyric/list`；
    OpenSubsonic 接 `getLyricsBySongId` → `getLyrics`；都缺才按「歌名+艺人」查在线歌词。
    `NASLyricNormalizer` 处理 UTF-8 / UTF-16 / GB18030 解码与 VTT / TTML → LRC 时间轴转换。
12. **播放页大封面修复（v3.3.6）**：v3.3.5 后锁屏 / 通知栏 / mini 条 / 曲库列表的 NAS 封面均正常，
    唯独全屏播放页大封面空白。根因：播放页 `displayCoverURL` 取值带 `nasItem` 门槛（持久化还原后可能失效），
    且大封面 `CoverImage` 叠加 `matchedGeometryEffect` + `.id()` 时本地 `file://` 封面依赖的异步图片加载器
    偶发漏触发。修复为：`displayCoverURL` 统一取 `player.nasArtworkURL`（与 mini 条 / 锁屏一致），
    `CoverImage` 对 `file://` 封面改用 `cachedImage(for:)` **同步直读**；两处均带 `file://` 限定，
    在线歌曲封面逻辑不变。模糊背景与封面取色本就支持本地文件，无需改动。
13. **三种播放器风格 NAS 封面统一（v3.3.7）**：`ReferencePlaybackView`（Apple Music）与
    `RecordPlayerView`（唱片模式）是独立视图，此前各自只取 `customCovers` / `song.coverURL`，
    拿不到仅由 `player.nasArtworkURL` 下发的 NAS 本地封面。现与经典封面统一为
    `customCovers.url(for: song) ?? player.nasArtworkURL ?? song?.coverURL`，
    大封面 / 歌词页小封面 / 模糊背景 / 唱片盘面一并生效；在线歌曲不受影响。

14. **锁屏 / 车载歌词四档输出（v3.3.8）**：iOS 系统锁屏不开放逐字歌词、Now Playing 字典也不支持歌词字段，
    故在「我的 → 播放设置」提供四档：关闭 / 锁屏通知歌词（单条可覆盖通知逐行显示）/ 车载歌词
    （当前行写入 Now Playing 标题供 AVRCP 车机读取）/ 通知+车载。新增 `LyricOutputCenter` 把歌词从播放页
    View 提升到共享层，由时间观察器逐行驱动，仅行变化才输出。最低系统仍 iOS 16，不含灵动岛（需 Widget Extension + iOS 16.1）。
15. **NAS 曲库自动通道探测（v3.3.8）**：`NASService.probeChannelIfNeeded()` 按连接指纹缓存 + 在途去重，
    只跑轻量探测不拉全库；进入曲库页无条件执行，缓存命中也能立刻显示真实通道，不必再手动点刷新；
    `forceRefresh` 死参数同步修复。
16. **CI 双轨发布（v3.3.8）**：固定入口 `mtune-unsigned-latest` + 不可变版本存档 `v<版本>-build<build>`，
    历史 IPA 不再被 `--clobber` 覆盖删除。

## 二、第三方音源

6. LX Music 自定义音源脚本：JSC 运行时实现官方 `musicUrl` 协议，支持防盗链头透传。
7. 自定义源管理：粘贴文本 / 远程链接 / 本地文件三种导入方式，可编辑、启用、排序、检测与删除。
   **音源更新（v3.3.12）**：带来源链接的音源支持单个「更新」与「全部更新」，重新拉取后按名称增量合并；
   保留启用状态、排序与自定义名称，远程新增的追加、本地多余的保留；再次导入同一链接自动识别为更新，
   不再产生重复条目。编辑页可查看 / 补填来源链接，列表行显示来源域名。
8. 在线搜索 Provider（可配置、可关闭；默认 GD 音乐台），与音源脚本相互独立。
9. 内置网易云 / QQ 音乐 / 酷狗 / 哔哩哔哩等目录、搜索与歌单接口。
10. 音质选择、短 TTL 签名直链失效探测与自动重解析、播放失败可见化。
11. **汽水音乐解析**：默认经自建后端 `/qishui/*`（`https://mtune.naeeo.com/qishui`）解析歌单 / 搜索 / 播放直链 / 歌词 / 评论，
    9 个接口统一响应 `{code:0,message,data,trace_id}`，零 cookie 即可用；凭证只在服务端配置、绝不进 App。

## 三、播放核心

12. 播放 / 暂停 / 上下曲 / 进度拖动 / 循环模式 / 倍速（0.5x ~ 2.0x）。
13. 播放队列（查看 / 跳转 / 删除 / 清空 / 插队）、锁屏与控制中心、后台播放。
14. 歌词：逐行滚动、翻译、点击跳转、字号 / 配色 / 发光 / 3D 倾斜自定义。
15. 均衡器、睡眠定时、独占音量、AirPlay。

## 四、下载与离线

16. 多档音质下载（128k / 320k / FLAC），可保存到本机或回写群晖。
17. **下载任务中心（v3.3.9）**：`DownloadTaskCenter` 统一登记单曲 / 批量任务（排队中 / 下载中 /
    成功 / 失败 / 已中断），含来源、进度、失败原因；清单持久化到 `tasks.json`，重启把在途任务标
    「已中断」供手动重试，失败项支持单条与批量重试；批量下载改为应用内后台队列，**关闭批量下载页不中断**。
    保留 HTTP 状态与音频魔数校验、直链失效自动重解析与音质降级。
18. **下载管理页**（「我的 → 下载管理」，v3.3.9 分两段）：文件统一存 `Documents/MTuneDownloads`，
    目录扫描 + 索引合并；**「正在下载」** 显示排队 / 进度条 / 百分比 / 来源 / 失败原因与重试，
    **「下载完成」** 逐首分享 / 删除、一键清空、总占用统计；**下载完成不自动弹出系统分享面板**。
    页面上的单曲下载提示简化为「《歌名》下载中」，真实进度只在这里看。
    **离线播放（v3.3.9）**：点击整行直接播本地文件、`播放全部` 组成离线队列，自动读真实时长、
    下载时落盘的侧车封面断网可用；`Song.localFileURL` 让 `loadCurrent` 短路到 `file://`，
    不触网、不做 VIP / 跨平台回退。
    **交互（v3.3.10）**：两段列表改为标准 `List`，均支持左滑删除；下载完成另可左滑分享，正在下载
    另可左滑重试 / 移除。点击「⋯」按钮弹出操作菜单，点击歌曲其它区域直接播放。
    **离线歌词（v3.3.11）**：下载时把完整歌词（含翻译 / 逐字）随音频落盘，播放已下载歌曲优先读本地，
    断网可用；无歌词时依次尝试音频内嵌歌词、有网自动在线匹配并回写。下载管理提供「补全歌词」与单曲
    「重新匹配歌词」，锁屏通知 / 车载歌词四档同步生效。
19. 配置备份与恢复（导出 / 导入 JSON）。

## 五、界面与适配

20. iPhone / iPad 大屏适配、深色与浅色主题、多套主题色、自定义壁纸与字体。
21. 播放器布局与进度条样式自定义、动态封面取色。
22. 首次引导、免责确认、版本更新说明弹窗。
23. CarPlay 模板场景、Widget / 快捷指令相关能力（按系统版本可用）。

## 六、自建后端（可选）与 fail-open

24. **自建后端 `Server/`**：Python FastAPI + uvicorn + httpx + sqlite3，`docker compose up -d --build` 一键部署；
    提供 `Dockerfile` / `docker-compose.yml` / `.env.example` / `Caddyfile` / `README.md`。
25. **管理后台 `/admin`**：低饱和专业配色，**深色 / 浅色双主题一键切换**（本地记忆 + 跟随系统 + 防闪烁），
    宽屏流式自适应铺满、多断点、移动端友好；由 `ADMIN_TOKEN` 口令保护，含概览仪表盘 / 设备 / 反馈 / 公告 /
    下载授权 / 专属 ID / 汽水配置 / 接口自检。设备列表展示完整设备码 + 一键复制，可从设备行快捷授予
    专属 ID / 授权下载（自动带入设备码）。
26. **同域名两套接口**：`https://mtune.naeeo.com`（已配置 SSL，SSL 在外部反代终止）下
    `/beans/*`（设备注册 / 心跳 / 问题反馈 / 公告 / 下载授权 / 专属 ID / 开发者接口）与 `/qishui/*`（汽水音乐解析）共存；
    域名集中在 `Beans/MTuneBackend.swift`，换成自己的域名只需改这一个文件。
27. **后端 fail-open**：`backendEnabled = true`，服务端部署好后 App 重启即自动连上、无需重新构建；
    后端未部署 / 不可达 / 返回错误或非法数据时 App 完全正常使用、不崩溃、不锁死功能——
    自动流程（启动上报、心跳、反馈历史）静默失败（仅 debug 日志），只有 `ok == true` 的合法响应才写入本地状态
    （`applyServerState` 门禁），异常数据绝不锁死下载权限或把设备误判为拉黑；
    播放 / 搜索 / 下载 / 本地音乐 / NAS 都不依赖后端；提交反馈 / 开发者工具在离线时给「后端暂不在线」类中性提示。

## 说明

- NAS 入口：**「歌单」→「NAS 曲库」**（v3.3.1 起，看歌 / 播歌 / 连接诊断）与**「我的」→「NAS 连接」**（纯设置）。v3.3 依 primuse 真实协议修复群晖 402 与飞牛鉴权；云盘类 / SMB·FTP·SFTP·NFS 等因需 OAuth 或原生库，在「不破坏现有功能」前提下未集成，不提供空壳入口，以 `Beans/NAS/` 源码为准。
- 设置搜索框固定在「我的」标题正下方；「问题反馈」v3.3 起提交到自建后端 `/beans/feedback`，后端离线时给中性提示、不影响使用。
- 未签名 IPA 双轨发布到 GitHub Releases：固定 tag `mtune-unsigned-latest` 指向最新版，另按 `v<版本>-build<build>` 建立不可变历史存档（v3.3.8 起不再覆盖已发行版本），不额外打 zip。
- 高版本视觉效果（液态玻璃）通过 `if #available(iOS 26, *)` 在支持的设备上启用，**iOS 16 自动回退到传统材质**。
- 编译需 iOS 26 SDK（用于解析 `GlassEffectContainer` 等符号），这与「运行最低 iOS 16」并不矛盾：SDK 版本决定编译期可见符号，部署目标决定可安装的最低系统。
- 原项目运营功能（交流群、赞助、彩蛋、远程云控、检查更新）已全部移除；v3.3 起接入可选的自建后端（`/beans/*` 与 `/qishui/*`），后端不可用完全无感。
