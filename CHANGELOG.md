# MTune 更新日志

## 2.1.1 (build 15)（2026-12-21）

**本版主题**：修复缓存写入竞态导致的 NAS 播放失败，新增缓存列表管理。

### build 15 变更

- **修复 NAS 基本无法播放**（缓存功能引入的三个竞态）：
  1. AVPlayer 的 0-0 探测请求此前也会创建缓存写入器，其初始化会删掉并发数据请求正在写的缓存文件——现在探测请求不落盘；
  2. 缓存写入器关闭用同步等待阻塞了资源加载队列（AVPlayer 所有请求共用），导致播放卡死、看门狗超时——改为异步串行；
  3. 同一曲目并发请求时两个写入器互删文件——现在同 key 同时只允许一个写入器。
- **缓存列表管理页**：设置 → 缓存管理 → 「查看缓存列表」。按 NAS / 在线分段查看已缓存歌曲（标题 / 歌手 / 大小 / 时间），左滑删除单条，点击行直接播放缓存文件，右上角可清空。
- **缓存占用统计修复**：统计此前因写入竞态文件被删而恒为 0，随竞态修复一并恢复准确。
- **设置页开关间距**：「缓存 NAS 歌曲」与「缓存在线歌曲」两个开关加行间距，不再紧贴。
- **NAS 播放队列上下文修复**：在文件夹 / 根页面点歌时，队列 = 当前目录的歌曲；此前在根页面点歌会把整库塞进队列。

## 2.1.1 (build 14)（2026-12-21）

**本版主题**：NAS 与在线歌曲「播放即缓存」——首次播放边下边存，再次播放读本地缓存，零流量。

### build 14 变更

- **播放即缓存**：NAS 曲库与第三方在线音源都接入缓存加载器。首次播放时边下载边写入本地缓存文件，写满标记「完整」；再次播放同一首歌时命中缓存直接读本地文件，不再消耗流量。
- **缓存质量 = 播放质量**：缓存的就是实际喂给播放器的字节流，播放什么音质就缓存什么音质，无需单独配置。
- **独立开关**：NAS 歌曲缓存、在线歌曲缓存两个开关独立控制，可随时切换。
- **缓存上限可选**：1 GB / 5 GB / 10 GB / 不限制（默认未设置=不限制）。超出上限按最近访问时间（LRU）淘汰最旧。
- **缓存管理设置**：「我的」页新增「缓存管理」分区，含两个开关、上限选择、占用显示、一键清理。
- 说明：在线源直链带时效 token，缓存命中后直接读本地，绕过 token 失效问题；若歌曲源站下架/换源，命中的是旧缓存，属播放即缓存的天然属性。

## 2.1.1 (build 13)（2026-12-13）

**本版主题**：根页面与文件夹子页完全同构，消除左右边距等所有视觉差异。

### build 13 变更

- 此前根页面用手写 ScrollView 卡片，行的左右内边距与原生 List(.insetGrouped) 不一致，文件夹名称贴边、位置与子页错位。
- 现根页面改用与子文件夹页（NASFolderPage）完全相同的原生 `List(.insetGrouped)`，系统统一管理行的左右边距、分隔线、箭头位置，两页视觉完全一致。
- 顶部控制区（搜索 + 分段 + 状态）作为列表第一个 Section 随内容一起滚动，下拉刷新整体联动保持不变。

## 2.1.1 (build 12)（2026-12-13）

**本版主题**：修复根页面文件夹行的蓝色链接样式，与文件夹子页完全一致。

### build 12 变更

- 根页面在 ScrollView 里使用 NavigationLink，文件夹名称与箭头被默认染成链接蓝；文件夹子页在 List 里则显示主色，两页不一致。
- 现给文件夹行显式指定主色（名称 + 箭头），根页面与子页视觉完全统一。

## 2.1.1 (build 11)（2026-12-13）

**本版主题**：NAS 曲库根页面与文件夹子页 UI 统一 + 滚动卡顿优化。

### build 11 变更

- **UI 统一**：根页面的内容区改回与点进文件夹后的子页一致的 insetGrouped 分组卡片样式（圆角卡片 + 行分隔线），两页视觉完全统一；顶部控制区（搜索 + 分段 + 状态）保持紧凑排布不变。
- **卡顿修复**：NAS 封面图的 JPEG/PNG 解码从主线程移到后台线程（`Task.detached`），滚动 862 首曲库逐张加载封面时不再掉帧。
- **逻辑优化**：曲库页工具栏新增「播放全部」按钮，一键播放整个 NAS 曲库，无需先切「全部歌曲」再点第一首。

## 2.1.1 (build 10)（2026-12-13）

**本版主题**：NAS 曲库页视觉重排——顶部控制区收为一个紧凑整体，内容区改扁平列表。

### build 10 变更

- **修复 build 9 的间距问题**：搜索框 / 分段 / 状态胶囊各自占一个 insetGrouped Section，段间卡片间距把顶部撑到近半屏，看起来「没变化」。
- 现改为 `ScrollView + LazyVStack` 整体重排：顶部控制区（搜索框 + 分段 + 状态）垂直间距收敛到 10pt，紧贴内容区。
- 内容区改为扁平列表（行 + 分隔线），去掉卡片分组；「加载更多」改为品牌色文字按钮。
- 状态胶囊一行紧凑显示通道与说明，点击弹「连接详情」的逻辑不变。

## 2.1.1 (build 9)（2026-12-13）

**本版主题**：NAS 曲库页整体重排——消除下拉刷新时「搜索框跟随、下面却固定」的割裂。

### build 9 变更

- **NAS 曲库页统一滚动布局**：此前用系统 `.searchable`（下拉时跟随导航栏收缩）+ `safeAreaInset` 固定头部（分段控件、通道状态固定不动），两套滚动行为不一致，下拉刷新时出现「搜索框跟着走、下面却钉住」的割裂。
- 现改为**单一滚动内容区**：自定义搜索栏（`NASSearchBar`）+ 浏览方式分段 + 通道状态胶囊（`NASStatusPill`）全部作为列表首部元素，随列表一起滚动，下拉刷新时整体联动。
- 连接状态收为一行紧凑胶囊，点击弹出「连接详情」；分段控件「文件夹 / 全部歌曲」与搜索逻辑不变。
- 移除系统 `.searchable` 与固定头部 `safeAreaInset`，改用自定义搜索栏作为列表首元素。

## 2.1.1 (build 8)（2026-12-13）

**本版主题**：NAS 播放改为流式逐块交付——修复外网/弱网「整首缓冲完才出声」导致的播放超时。

### build 8 变更

- **根因修复**：`NASStreamLoader` 此前用 `URLSession.data(for:)` 把**整个音频响应体缓冲完**才交给播放器。内网带宽高无感知；手机流量下载整首 FLAC（几十 MB）要十几秒以上，表现为「点击后一直没反应」后报「请求已发出但服务端未返回数据」。
- 现改为 `URLSessionDataDelegate` **流式逐块接收、逐块交付**：播放器拿到开头几块数据即出声（primuse「边下边解」同款思路），不再等整首下载完。
- 附带简化：响应头里的总长度 / MIME / Range 支持情况直接随首个数据请求回填，去掉了独立的 0-0 探测请求（此前探测在服务端不认 Range 时同样会整首缓冲）。
- 适用所有 NAS 通道（群晖 Audio Station / WebDAV / 飞牛 / OpenSubsonic）。

## 2.1.1 (build 7)（2026-12-13）

**本版主题**：NAS 外网播放失败的分层诊断——精确定位「没发请求」还是「请求无响应」。

### build 7 变更

- **播放失败分层诊断**：看门狗现在区分三种情况给出精确提示——播放器未发起请求（播放器层）、请求已发出但服务端无响应（取流端点层，列曲库正常时通常指向 Audio Station 转码/取流权限）、连接超时。不再一句笼统的「连接超时」。
- 目标：确认「列曲库正常、播放超时」时到底是 5001 的 stream.cgi 取流不通，还是别的环节。

## 2.1.1 (build 6)（2026-12-13）

**本版主题**：修复 NAS 换网络后播放失效——播放前先验证会话（primuse 同款机制）。

### build 6 变更

- **NAS 播放前先验会话**：群晖 DSM 的 `_sid` 绑定登录来源 IP，内网登录后切到手机流量，旧 `_sid` 直接交给播放器只会「点击后没反应」。现在构造播放直链前先用一次轻量请求确认会话有效，失效立即重登（新网络拿新 `_sid`）再播放。
- **失败提示保留具体原因**：NAS 曲目播放失败时直接显示真实错误（会话失效 150 / 无法连接 / 连接超时），不再被通用文案「音源请求超时」吞掉。
- 说明：build 5 的存档 tag 已被占用（对应的是缺「保留具体原因」修复的中间版本），本版以 build 6 发布。

## 2.1.1 (build 5)（2026-12-08）

**本版主题**：NAS 外网播放失败不再「无反应」——补全错误提示与连接诊断。

### build 5 变更

- NAS 播放失败加错误提示：外网仅映射 5001（Audio Station）而 WebDAV 5006 未映射、或群晖会话绑定源 IP 导致换网络后直链失效时，此前表现为「点击后一直没反应、无任何提示」。现在补上两类兜底：
  - **启动看门狗**：NAS 曲目建立播放器后 12 秒内既没进入 readyToPlay 也没 failed（AVPlayer 停在 unknown、resourceLoader 迟迟不发起请求），主动判定失败并弹出具体原因，不再无声卡死。
  - **连接错误透传**：底层 `URLError`（连接超时 / 无法连接 / 网络中断）统一转成友好文案，明确提示「检查外网端口映射（Audio Station 5001 / WebDAV 5006）与 DDNS 解析」。
  - **stall 提示补充**：长时间未响应分支此前只弹笼统的「播放地址长时间未响应」，现在携带 `lastError` 的具体错误码与原因。

## 2.1.1 (build 4)（2026-12-08）

**本版主题**：NAS 媒体库页面重构 + 底栏图标视觉统一。

### build 4 变更

- 底栏图标统一化：六枚 Tab 图标全部改用 SF Symbols，三种样式（Apple Music / SF Symbols / 圆润）各自成体系、粗细与大小协调一致；NAS 图标在三种样式下各有差异化外观，切换样式时随其他图标一起变化（此前 NAS 图标仅两套、且 Apple Music 样式下混用图片资产导致风格脱节）。
- 流畅度优化：播放队列页面改用懒加载列表，长队列滚动与增删不再整页卡顿；避免一次性全量实例化所有行。

### build 3 变更

- 检查更新增加 10 秒超时，失败时提示改为「可前往 GitHub 查看最新版本」并附「前往更新页」按钮，不再误报网络错误。
- 更新日志清理：移除 3.x.x 历史条目，App 内更新日志只保留 2.x 版本。

### build 2 变更

- 接入仓库更新日志：App 内「检查新版本」「更新日志」改为直接读取 GitHub Releases，实时同步仓库最新版本与更新内容。

### 新增功能

- NAS 媒体库页面重构：「文件夹 / 全部歌曲」分段控件与连接状态**固定在顶部**，下拉刷新只滚动内容列表，头部不再跟随滚动。
- 连接状态收为一行紧凑胶囊（通道 + 提示），点击弹出「连接详情」sheet（通道横幅 + 完整诊断 + 最近错误），不再常驻列表顶部占位。
- NAS 连接详情 sheet 默认展开诊断明细，支持 medium/large 两档高度。
- 「曲库为空」页新增「连接详情」快捷按钮。

### 修复内容

- 修复底部标签栏 NAS 图标与其他图标大小明显不一致：所有 SF Symbol 图标统一按固定包围盒缩放（iOS 26 原生 TabBar / 旧系统胶囊底栏 / iPad 侧栏三处同步修正），选中态实心变体保留。
- 修复 NAS 页面下拉刷新时「文件夹/全部歌曲」分段控件跟随滚动的问题。
- 修复 App 内「更新日志」停留在 3.3.12：补充 2.0.0 / 2.1.0 / 2.1.1 条目。

### 工程改进

- `NASView` 重写头部布局：`safeAreaInset` 固定分段控件与状态胶囊；文件夹子页面与「全部歌曲」列表只保留内容 Section；状态视图重组为 `NASStatusPill` + `NASDiagnosticsSheet`（原 `NASStatusSection` 移除）。

### 升级说明

- 本版基于 v2.1.0，如遇问题可回退到 `v2.1.0-build1` / `v2.0.0-build1` / `v3.3.12-build17` 存档。

---

## 2.1.0 (build 1)（2026-12-07）

**本版主题**：NAS 媒体库入口固定化，改为底部常驻 Tab，无需再长按菜单进入。

### 新增功能

- NAS 媒体库从「长按标题 → 平台菜单 → 二级跳转」的弹窗式入口，改为底部第 6 个常驻 Tab「NAS」，一键直达。
- NAS Tab 仅在已配置 NAS 连接时显示；未配置时自动隐藏，不占用底栏位置。
- 「我的」→「底部栏显示」设置页新增 NAS Tab 显示开关，可手动控制 NAS Tab 显隐。

### 修复内容

- 无（本版为交互优化，不涉及缺陷修复）。

### 工程改进

- `RootTab` 枚举新增 `.nas` case（标题「NAS」、图标 `externaldrive` 系列），底栏顺序为
  主页 / 精选 / 歌单 / NAS / 我的 / 搜索。
- `BeansTabVisibility` 新增 `nas` 字段，纳入统一的 Tab 可见性开关机制。
- `RootView` 接入 `NASService.shared` 观察，NAS 连接配置变化时动态刷新 Tab 显示，
  清除连接后自动回退选中页。
- 移除原「长按平台菜单 → NAS 曲库」跳转入口（DiscoverView / LibraryView /
  PlaylistSquareView / RootView 四处）及 `NASLibraryPresenter` / `NASLibraryMenu`
  相关代码（`NASLibraryEntry.swift` 已删除）。
- `NASView` 移除 sheet 呈现专用的「完成」关闭按钮，改为常驻 Tab 页面。

### 升级说明

- 本版基于 v2.0.0 重构代码，新增 NAS 固定入口；如遇问题可回退到 `v2.0.0-build1` 或
  `v3.3.12-build17` 存档。

---

## 2.0.0 (build 1)（2026-12-07）

**本版主题**：代码架构重构，零行为改变。功能与 3.3.12 完全一致，仅内部工程结构优化。

### 新增功能

- 无（本版为纯重构，不引入新功能，行为与 v3.3.12 保持一致）。

### 修复内容

- 无（本版为纯重构，不涉及缺陷修复）。

### 工程改进

- 拆分三个超大 SwiftUI 视图文件，降低单文件复杂度，提升可维护性：
  - `PlayerView.swift`：7286 行 → 5505 行，拆出进度条/旋转、歌词区、设置面板、分享组件；
  - `ProfileView.swift`：5325 行 → 4741 行，拆出均衡器、系统选择器；
  - `DiscoverView.swift`：3342 行 → 2467 行，拆出榜单详情组、共享 Sheet 背景。
- 新增 8 个职责单一的文件（`PlayerSeekBar.swift`、`PlayerLyricsSection.swift`、
  `PlayerSettingsSheet.swift`、`PlayerShareComponents.swift`、`ProfileEqualizerView.swift`、
  `ProfilePickers.swift`、`DiscoverChartDetailViews.swift`、`BeansProfileSheetBackground.swift`）。
- 将跨文件引用的 `private` 类型改为 `internal`（`OfficialPlaylistMode`、`LyricCenterPreferenceKey`、
  `LegacyLayoutSlider`、`OfficialPlaylistPickerSheet`），消除 Swift 文件级可见性导致的编译问题。
- 发布策略调整：每个版本独立发布、永久保留，Release 正文自动附带本版本更新内容。

### 升级说明

- 本版功能与 v3.3.12 完全一致，可作为原 3.3.12 的替代版本；如遇问题可随时回退到 `v3.3.12-build17` 存档。

---

## 3.3.12 (build 17)（2026-11-20）

**本版主题**：通过链接添加的第三方音源支持就地更新。最低系统仍 iOS 16.0，Server 端无需重新部署，
后端接口零改动。

### 一、根因

`ThirdPartySource` 模型从 v3.3.x 起就保存了导入来源 `sourceURL`（`UnblockSourceStore.swift`），
`ThirdPartySourceImportParser.fetch(url:)` 也会把链接写进每条导入的音源；但这个字段**从未被读取过**：

- 音源管理页 `SourceRow` 只有「编辑 / 检测 / 上移 / 下移 / 删除」，没有任何更新入口；
- `ThirdPartySourceManagerSheet.finishImport` 每次导入都重新生成 `UUID` 再 `append`，
  因此重新粘贴同一个链接只会**新增一条重复音源**，不会覆盖已有条目；
- 结果只能「删掉旧的 → 重新导入」，且排序位置、启用状态、手动改过的名称 / 参数全部丢失。

结论：**不是配置问题，是缺少「重新拉取 → 就地合并」这条链路**。

### 二、更新引擎

新增 `Beans/ThirdPartySourceUpdater.swift`，把 `sourceURL` 用起来：

- `update(sourceURL:)`：复用 `ThirdPartySourceImportParser.fetch(url:)` 重新拉取，
  再调用纯函数 `merge(remote:sourceURL:into:)` 增量合并，最后一次性写回 `store.sources`。
- `updateAll()`：收集所有不重复的来源链接，串行拉取；单个链接失败只记录失败原因，不中断其它链接。
- `hasExistingSources(for:in:)`：供导入路径判断同链接是否已有音源。

`ThirdPartySource` 新增 `originName: String?`（导入时的原始名称），带 `CodingKeys`、
`decodeIfPresent` / `encodeIfPresent` 与 `init` 默认值，旧 `UserDefaults` 缓存无缝兼容。
它是更新时的**稳定匹配键**：即便用户在编辑页改过音源名称，也能对应到远程同一条。

### 三、合并策略（按用户选择的四项）

| 场景 | 行为 |
|---|---|
| 远程与本地同名（或 `originName` 相同） | 就地覆盖内容字段，保留 `id`、启用状态、列表位置；只有明确「未改过名」时才跟随远程改名 |
| 远程新增、本地没有 | 追加到列表末尾，不删除本地任何条目 |
| 本地多出来、远程已移除 | 保留，不删除 |
| 单链接只对应单条音源，且本地改过名 | 保守兜底按同一条处理，避免产生重复 |
| 旧缓存没有 `originName` | 第一次更新时写回该字段并保守保留本地名称，之后走稳定匹配 |

`hasSameRemoteContent(as:)` 逐字段比较来自远程的内容（不含 `id` / `enabled` / `originName` /
`sourceURL`），用于区分「已更新」与「无变化」，避免无意义刷新；即使内容无变化也写回 `originName`
以修补旧缓存。

### 四、界面与导入路径

- `SourceRow`：仅有来源链接的音源行显示「更新」按钮（`arrow.triangle.2.circlepath`），
  更新中显示进度；行内增加来源域名一行，便于识别哪些可更新。
- 音源列表头部新增「全部更新」按钮，仅在存在可更新音源时出现；与单条更新互斥，避免并发写冲突。
- `finishImport` 改为按来源链接分组走同一套 `merge`：带链接的增量合并（首次导入自然等同于新增），
  不带链接的（粘贴 / 本地文件）仍按普通新增。**再次导入同一链接会提示「已更新 N 个音源」，不再产生重复条目**。
- `ThirdPartySourceDraft` 保留 `originName`，避免编辑保存后丢失匹配键；编辑页新增
  「来源链接」输入框，可为粘贴导入的音源补填链接，之后也能更新。
- 结果汇总（更新 / 新增 / 无变化 / 失败链接数）统一显示在页面顶部状态栏；
  全部更新时失败链接的具体原因一并列出。

### 五、边界

- 本次文案沿用该页面既有的 `beansLocalized` 内联双语机制，未新增 `Localizable.strings` 键。
- 更新是手动触发的端侧联网行为，不自动轮询、不经过自建后端；链接不可达时提示失败且不影响已有音源。
- 远程链接返回内容的格式识别仍由 `ThirdPartySourceImportParser` 负责，本版未改动解析规则。

## 3.3.11 (build 16)（2026-11-15）

**本版主题**：已下载歌曲播放时补上完整歌词链路（离线可看）。最低系统仍 iOS 16.0，Server 端无需重新部署。

### 一、根因

v3.3.9 的离线播放用 `DownloadedTrack.asSong()` 构造 `Song`：`source: .netease`、`id = djb2(文件名)` 是虚构哈希、`nasItem == nil`、只有 `localFileURL`。歌词层因此把它当成一首网易云歌曲：`PlayerView.loadLyrics()` 与 `MiniPlayerView.loadMiniLyrics()` 都按 `netease:<假ID>` 去在线查，必然返回空；而 v3.3.9 下载流程只落了封面侧车 `.jpg`、**没有落歌词**，`DownloadedTrack` 也没保存原始平台标识，所以联网也补不了。`LyricOutputCenter` 的锁屏通知 / 车载歌词四档因 `setLyrics` 从未被调用，对已下载歌曲同样无输出。结论：**不是显示 bug，是歌词数据链路整个缺失，联网与离线都没有歌词**。

### 二、歌词侧车（完整结构）

新增 `Beans/DownloadedLyricStore.swift`，在下载目录写同名侧车 `<音频同名>.mtunelyric.json`，结构与 `LyricsCache` 一致：`lyric / translation / wordTiming / wordFormat / savedAt / sourceTag`。因此离线播放能保留**翻译歌词与逐字时间轴**（网易云 YRC、QQ QRC、酷狗 KRC），体验与在线播放一致。侧车随文件长期存在、删除歌曲时一并清理，不受 14 天缓存淘汰影响。

- 下载成功时由 `DownloadManager` 异步调用 `DownloadedLyricStore.attach(for:song:)`，按原始在线 `Song` 的真实平台标识分派各歌词 API（与 `PlayerView.loadLyrics()` 口径一致），优先命中 `LyricsCache` 避免重复请求；后台执行、失败静默，**不阻塞批量队列的下一首**。
- `DownloadedTrack` 新增 `originSongData`（原始 Song 的 JSON，带默认值 + `decodeIfPresent`，旧 `index.json` 无缝兼容），供「重新匹配歌词」按真实 ID 精确抓取。
- `Song` 新增 `localLyricURL: URL?`（`init` 默认值、`CodingKeys`、`decodeIfPresent` / `encodeIfPresent`、`init(json:)` 兼容）；`DownloadedTrack.localLyricURL` 以同名侧车是否存在为准。

### 三、播放链路短路与三级兜底

`PlayerView.loadLyrics()` 与 `MiniPlayerView.loadMiniLyrics()` 在**最前面**对 `song.localFileURL != nil` 短路到独立离线链路，在线歌曲逻辑零影响：

1. **本地侧车**：`DownloadedLyricPayload.parsedLines` 还原翻译 / 逐字 → `lyrics` → `LyricOutputCenter.setLyrics`，锁屏通知与车载歌词四档自动生效；
2. **音频内嵌歌词**：`AVURLAsset.load(.metadata)` 读 `id3/USLT`、`itsk/©lyr`、`id3/SYLT`；含 LRC 时间轴直接显示，纯文本无时间轴时合成单行显示全文（不伪造逐行时间轴）；命中后落侧车，下次直接命中；
3. **有网自动补**：`backfill(forAudio:...)` 优先用 `originSongData` 精确抓，旧记录按「歌名 + 艺人」走 `NASOnlineLyricFallback`（网易云搜索 → 酷狗兜底），成功后**回写侧车**，升级前已下载的歌一次联网后也永久离线可看。在途去重 + 会话内失败去重，播放页与 mini 条同时触发也只补一次。

### 四、下载管理新增歌词操作

- 顶部「补全歌词」按钮：对缺侧车的曲目串行补全，显示 `已完成/总数` 进度，避免并发抢网络；
- 单曲「重新匹配歌词」（右侧「⋯」菜单 + 左滑并列入口）：`force: true` 跳过旧侧车与 `LyricsCache` 重新联网，用于纠正自动匹配的错配；
- `delete` / `deleteAll` 清理歌词侧车；中英各新增 7 个文案键。

## 3.3.10 (build 15)（2026-11-13）

**本版三件事**：修复下载完成列表点击「⋯」直接播放的交互 bug；「正在下载 / 下载完成」两段列表都补上标准左滑删除等操作；重新梳理 App 内更新日志，只保留功能更新与问题修复。最低系统仍 iOS 16.0，Server 端无需重新部署。

### 一、修复「⋯」按钮点击直接播放

`DownloadLibraryView.trackRow` 旧实现把 `.contentShape(Rectangle())` 与 `.onTapGesture { play(track) }` 加在最外层 `HStack` 上，覆盖到了右侧 `Menu` 的 label。SwiftUI 手势竞争下，普通点击三点被整行 tap 抢走变成播放，只有长按才轮到 Menu 弹出。

改为把「点击播放」收敛到左侧信息区的 `Button`（`.buttonStyle(.plain)` + `contentShape(Rectangle())`），右侧 `Menu` 独立成兄弟视图：

| 点击位置 | 行为 |
|---|---|
| 歌曲行左侧（封面 / 歌名 / 信息 / 空白） | 直接播放本地文件 |
| 右侧「⋯」按钮 | 弹出操作菜单（播放 / 分享 / 删除） |

菜单三项保留不变；菜单内与左滑里的「分享」「删除」文案一并改走本地化键。

### 二、两段列表左滑操作

`.swipeActions` 只在 `List` 行内生效，而 v3.3.9 两个列表都是 `ScrollView + LazyVStack`，因此旧版加滑动操作也不会出现。按项目里 `LocalMusicSection` / `QueueView` 的既有写法统一改为 `List`：

- `.listStyle(.plain)` + `.beansScrollContentBackgroundHidden()` + `.beansScrollIndicatorsHidden()`；
- 每行 `.listRowBackground(Color.clear)` / `.listRowSeparator(.hidden)` / `.listRowInsets(rowInsets)`，保留原 `BeansGlass` 圆角卡片与 16pt 左右留白；
- `summaryBar`、失败重试横幅、底部留白作为普通行一并处理。

新增操作（均 `allowsFullSwipe: false`，避免误删文件）：

| 分段 | 左滑操作 |
|---|---|
| 下载完成 | 分享（`Color.beansAmber`）、删除（destructive） |
| 正在下载 | 失败 / 中断时多一个「重试」；移除任务（destructive） |

右侧原有的「⋯」菜单、行内重试 / 移除按钮保持不变，左滑是并列的快捷入口。中英各新增 4 个文案键（`download.swipe.delete / share / remove`、`download.deleted`）。

### 三、重新梳理 App 内更新日志

`UpdateChecker.fetchLatest()` 抛错、`fetchHistory()` 返回空，远程日志链路早已停用，App 内「更新日志 / 更新说明」显示的全部是 `Beans/Changelog.swift` 里的 `ChangelogStore.logs`。旧文案混入了大量与 App 功能无关的内容：CI 双轨发布 / `--clobber` / GitHub Releases / 未签名 IPA、primuse / SYNO / sidecar / `file://` / `localFileURL` / 会话错误码等实现细节、「根因是…」「仅改…」「不改动…」「顺带修掉死参数」等分析与改动范围声明、开源来源 / Docker 部署 / 开发指南等。

按「只保留 App 本身功能更新与变更」重写全部 13 条历史记录，并新增 v3.3.10，共 14 条；保留 `VersionLog` 结构与全部版本号。构建、发布、接口实现等信息仍完整保留在仓库 `CHANGELOG.md`，仅不进入 App 界面。顺带修正 `fetchRemoteLatest` 上方一句已过时的注释。

## 3.3.9 (build 14)（2026-11-13）

**本版三件事**：批量下载改为应用内后台队列；下载管理分「正在下载 / 下载完成」两段并把进度收敛到前者；下载完成的歌曲点击直接播放本地文件，实现真正的离线播放。单曲下载时页面上的进度条改为「《歌名》下载中」文字提示。最低系统仍 iOS 16.0，未新增系统级后台会话权限或 Widget Extension，Server 端无需重新部署。

### 一、批量下载后台化 + 统一任务中心

旧实现里 `BatchDownloadSheet.onDisappear` 会调用 `downloader.cancel()`，关闭页面即中断；进行中进度只存在于 `DownloadManager.songProgress`（全局浮层与歌曲行内），批量队列里排队中的歌完全不显示。

按用户选择的「**应用内后台队列**」落地（不引入 `URLSessionConfiguration.background`，因此无需 AppDelegate、无需新 entitlements、iOS 16 不变）：

| 改动 | 说明 |
|---|---|
| 关闭页面不中断 | 移除 `onDisappear` 的 `cancel()`；任务由单例 `BatchDownloadManager.shared` 持有，页面销毁不影响 |
| 新建 `DownloadTaskCenter` | 统一任务表：排队中 / 下载中 / 成功 / 失败 / 已中断，含来源（批量 / 单曲）、进度、失败原因、完成文件名 |
| 单曲也能看到 | `SongCell` 与播放页的单曲下载走同一入口，默认 `origin: .single` 自动登记 |
| 批量整批登记 | `start()` 先把整批歌登记为「排队中」，逐首转「下载中」 |
| 持久化 | 任务清单落 `Documents/MTuneDownloads/tasks.json`；App 重启把在途任务标「已中断」供手动重试，**不自动偷偷重下** |
| 失败保留 | 失败 / 中断任务留在列表，支持单条重试与「全部重试」，串行执行避免抢占网络 |

诚实边界：这是**应用内**后台队列，App 前台或正在播放音乐时会持续下载；锁屏 / 切到别的 App 期间由系统按 URLSession 默认行为续传、回前台自动继续，**不保证 App 被系统彻底终止后仍完成**。系统级后台会话需新增 AppDelegate 与 background URLSession，本版按用户选择未纳入。

### 二、下载管理分两段 + 进度条收敛

「我的 → 下载管理」新增分段切换：

- **正在下载**：排队中 / 下载中 / 失败 / 已中断任务，保留完整进度条与百分比、状态、来源、失败原因、单条重试 / 移除、批量重试；
- **下载完成**：原有 `DownloadLibraryStore`（目录扫描 + 索引合并），逐首分享 / 删除、一键清空、总占用统计。

单曲下载时页面上的进度条按用户要求改为纯文字「《歌名》下载中」：全局浮层 `ToastView` 与 `SongCell` 行内两处都去掉 `ProgressView` 与百分比，**真实进度统一收敛到「正在下载」页**。两处数据源相互独立（页面提示读 `DownloadManager.songProgress`，下载管理读 `DownloadTaskCenter`），简化页面提示不会影响下载管理里的进度条。

### 三、离线播放

`Song` 新增可选字段 `localFileURL`（`decodeIfPresent`，旧收藏 / 队列缓存兼容），`identityKey` 对本地文件用 `local-<文件名>` 避免与在线同名歌撞车。

| 能力 | 实现 |
|---|---|
| 点击直接播 | 下载完成页整行点击或菜单「播放」→ `DownloadedTrack.asSong()` → `player.play(songs:)`；`loadCurrent()` 最前面短路到 `file://`，不解析任何在线地址、不做 VIP / 跨平台判定 |
| 播放全部 | 「下载完成」顶部「播放全部」把全部已下载曲目组成播放队列，可上一首 / 下一首连续离线听 |
| 真实时长 | 下载记录 `duration` 为 0，`loadLocalPlayback` 异步读 `AVURLAsset.load(.duration)` 补全进度分母并刷新锁屏时长 |
| 离线封面 | 下载成功时异步把在线封面转 JPEG 落 `<同名>.jpg` 侧车文件，`DownloadedTrack.coverFileName` 记录；`file://` 复用 v3.3.6 本地封面同步直读链路，断网也能显示 |
| 失败不误导 | 本地文件加载失败直接提示文件损坏 / 删除重下，`attemptCrossPlatformFallbackIfNeeded` 与 item 失败链都加 `localFileURL` 短路，杜绝「正在查找其它平台同一歌曲」 |

若下载时歌曲没有封面 URL，离线播放回落占位图（本版未读取音频内嵌 artwork，封面完全依赖下载时落盘的侧车文件）；歌词缓存按用户选择未纳入本版，离线播放仍可正常出声。

### 四、其它

- 中英本地化新增 21 个下载管理文案键（`zh-Hans` / `en`）。
- 保留批量下载页「取消下载」按钮（用户主动取消），取消时剩余排队任务标为可重试。

## 3.3.8 (build 13)（2026-11-12）

**本版三件事**：CI 改为双轨发布（历史版本不再被覆盖）、新增锁屏 / 车载歌词四档输出、NAS 曲库首次打开自动执行通道探测。最低系统仍 iOS 16.0，未新增 Widget Extension，Server 端无需重新部署。

### 一、CI 双轨发布：历史版本不再被覆盖

用户确认「固定 Release `mtune-unsigned-latest` 保留，但不要再替换之前发行的版本」。旧工作流每次构建都 `gh release upload ... --clobber` 并用 `gh release edit` 改写标题/说明，同名 IPA 被替换，历史版本无法找回。

改为两条轨道（`.github/workflows/build-unsigned-ipa.yml`）：

| 轨道 | tag | 行为 |
|---|---|---|
| 固定入口 | `mtune-unsigned-latest` | 仍 `--clobber` 更新为最新版，明确只作「最新」镜像，不承担历史归档 |
| 版本存档 | `v<版本>-build<build>`（如 `v3.3.8-build13`） | 每次构建新建**不可变** Release，asset `MTune-unsigned-v<版本>-build<build>.ipa`；tag 已存在则跳过，**绝不 --clobber 覆盖** |

存档 Release 的说明里写明版本 / commit / run / SHA-256。`UpdateChecker` 的 GitHub 更新检查早已停用、不发网络请求，改发布方式不影响 App 内更新。

### 二、锁屏 / 车载歌词四档输出

用户希望 App 内的歌词能输出到锁屏与蓝牙 / 车机。先核对 Apple 官方能力边界：

- `MPNowPlayingInfoCenter.nowPlayingInfo` 支持的 `MPMediaItem` 属性子集里**没有歌词字段**（设置 `MPMediaItemPropertyLyrics` 无效）；
- iOS 系统锁屏「正在播放」界面**不向第三方开放逐字歌词渲染**（Apple Music 用私有接口）；
- 蓝牙 / 车机只能拿到标题、艺人等 AVRCP 元数据。

因此提供四档「锁屏 / 车载歌词」设置（「我的 → 播放设置」），按场景切换：

| 档位 | 行为 |
|---|---|
| 关闭 | 现状 |
| 锁屏通知歌词 | 一条**可覆盖**的本地通知逐行显示当前歌词，不堆叠通知列表；需通知权限，App 在前台时系统默认不展示、锁屏才显示 |
| 车载歌词 | 把当前歌词行写进 Now Playing 的标题字段，供读取 AVRCP 元数据的车机显示；**副作用：锁屏 / 控制中心歌名变成歌词** |
| 通知 + 车载 | 两者同时开 |

实现要点：

- 新增 `Beans/LyricOutputCenter.swift`：`LyricOutputMode` 四档 + 共享歌词中心。歌词原本只在 `PlayerView` / `MiniPlayerView` 的 `@State` 里，本版把解析结果写入共享中心，由 `PlayerManager` 的 0.2s 时间观察器按播放进度逐行驱动；**仅当前歌词行文本变化时才输出**，不刷通知。
- `PlayerManager.updateNowPlaying()` 在车载档把 `carLyricLine` 写进 `MPMediaItemPropertyTitle`；关闭 / 通知档恒为原始歌名。通过回调重发 Now Playing，不持有 PlayerManager。
- 切歌 / 关闭档时清理通知与车载歌词行；切档时申请通知权限并重算当前行。
- **iOS 16 最低不变**：本地通知全版本可用；灵动岛（Live Activity）需新增 Widget Extension 且最低系统要抬到 16.1，按用户选择本轮**不纳入**。

### 三、NAS 曲库首次打开自动执行通道探测

现象：首次打开 NAS 曲库必须手动点顶部刷新图标，「连接诊断」才会显示当前通道。根因是 `NASView.task` 只在 `nas.items.isEmpty` 时才 `connect()`，而 `resolveChannel()` 只在 `connect()` 内部执行；后台缓存恢复成功后 `items` 非空 → 整条探测被跳过，诊断面板一直停在「尚未连接 NAS，或未执行通道探测」。

比「进页面就整库重扫」更稳的做法是**把通道探测与整库扫描解耦**：

- `NASService` 新增 `probeChannelIfNeeded()`：按连接指纹缓存结果 + 在途 Task 去重，只跑轻量探测（群晖 `resolveChannel()` = `SYNO.API.Info` + 登录 + `song.cgi limit=1`；飞牛 / OpenSubsonic 无多通道选择，直接标注通道类型），**不拉全库**；
- `NASView.task` 无条件调用它（不等缓存、不看 `items` 是否为空），首屏立即给出真实通道；只有 `items.isEmpty` 才继续 `connect()` 拉全库；
- `save()` / `clear()` / `changeChannel()` 调用 `invalidateChannelProbe()` 让指纹失效并重探；
- 顺手修掉 `connect(forceRefresh:)` 里 `forceRefresh` 参数**完全没被使用**的死参数：现在刷新按钮会强制重探 + 重扫，普通 `connect()` 复用已探测结果。

### 范围与兼容性

- 本轮不动 NAS 播放层、歌词数据源、曲库入口、后端、`Song` 模型 / 持久化；歌词只新增「输出」链路，App 内歌词显示逻辑不变。
- 灵动岛未纳入、最低系统仍 iOS 16.0、`IPHONEOS_DEPLOYMENT_TARGET: "16.0"` 不变；产物仍是未签名 `.ipa`。
- 锁屏通知歌词需用户在系统设置允许通知；车载歌词档会替换锁屏显示的歌名，属已知且已确认的取舍。
- 8 份版本文档同步到 3.3.8 (build 13)；App 内更新日志新增 3.3.8 条目。

### 验证边界

- 本机无 Xcode / swiftc，真实编译由 GitHub Actions 验证；静态校验覆盖新符号、改动点、改动文件括号平衡与 workflow YAML 解析。
- 真机需重装新 IPA 后确认：① Releases 页面同时存在 `mtune-unsigned-latest` 与 `v3.3.8-build13` 存档，旧存档未被删；② 播放带歌词的歌曲，四档依次切换，锁屏通知 / 车机标题按预期输出，关闭档恢复真实歌名；③ 首次打开 NAS 曲库不点刷新，「连接诊断」即显示真实通道。
- 蓝牙 / 车机歌词的最终显示效果取决于设备是否读取 AVRCP 元数据，iOS 侧无逐字歌词通道，此项属平台限制而非 App 缺陷。

## 3.3.7 (build 12)（2026-11-12）

**纯修复版：补齐 NAS 歌曲在「Apple Music」「唱片模式」两种播放器风格下的大封面。** 无新增功能、Server 端无需重新部署。

### 现象与定位

用户实测反馈：v3.3.6 之后，播放 NAS 歌曲时**只有「经典封面」风格的全屏播放页能看到封面，切换到「Apple Music」或「唱片模式」后大封面都是空白**；锁屏 / 通知栏 / 底部 mini 条 / NAS 曲库列表封面依旧正常。

根因是三种播放器风格并非同一套视图，各自独立计算封面 URL：

| 播放器风格 | 承载视图 | 大封面取值 | v3.3.6 结果 |
|---|---|---|---|
| 经典封面 | `PlayerView` 自身 | `displayCoverURL`（v3.3.6 已补 `player.nasArtworkURL`） | 正常 |
| Apple Music | `ReferencePlaybackView`（独立视图） | 自己的 `displayCoverURL = customCovers.url(for: song) ?? song?.coverURL` | 空白 |
| 唱片模式 | `RecordPlayerView`（独立视图） | 自己的 `displayCoverURL = customCovers.url(for: song) ?? song?.coverURL` | 空白 |

NAS 曲目由 `asSong()` 生成时 `coverURL` 为 `nil`（封面无法用裸 URL 加载，需 `_sid` / 鉴权头），真正的封面是 `NASArtworkStore` 鉴权下载后落成的 `file://` 本地 JPEG，再由 `PlayerManager.nasArtworkURL` 发布。v3.3.6 只改了 `PlayerView` 的取值链，另两个独立视图沿用旧逻辑，自然拿不到封面。

### 修复（两处，与经典封面 / mini 条 / 锁屏取值统一）

- `Beans/ReferencePlaybackView.swift` — `displayCoverURL` 改为 `customCovers.url(for: song) ?? player.nasArtworkURL ?? song?.coverURL`。该视图本就持有 `@EnvironmentObject var player`，`@Published` 封面到位后自动刷新；大封面、歌词页小封面、模糊背景一并生效。
- `Beans/RecordPlayerView.swift` — 同样补齐 `player.nasArtworkURL`。唱片盘面 `RecordModeDiscView` 内部复用 `CoverImage`，且 `SmoothRecordDiscView` 以 `renderedCoverURL != coverURL` 判定重建，封面由 `nil` 变为 `file://` 时会正确重绘。

延续 v3.3.6 已有能力，无需重复改动：`CoverImage` 对 `file://` 同步直读、`CoverBlurBackground` 本地预览图、封面取色 `url.isFileURL` 分支。队列中非当前曲目的封面仍走 `song.coverURL`（NAS 队列缩略图属于另一话题，本版不动）。

### 兼容与验证边界

- 继续 iOS 16 最低、产物仍为未签名 `.ipa`；本机无 Xcode/swiftc，真实编译由 GitHub Actions 验证。
- 本次只改两个独立播放器视图的封面取值，不触碰 NAS 播放层、歌词、曲库、入口、`Song` 模型 / 持久化与 Server 端。
- `nasArtworkURL` 切歌即清空、仅当前 NAS 曲目非 nil，在线歌曲封面显示逻辑零影响。
- 真机需重装新 IPA 后确认：在播放器设置里依次切「经典封面 / Apple Music / 唱片模式」，播放群晖 / 飞牛 / OpenSubsonic 歌曲，三种风格大封面均出现；切换风格、进出歌词页后仍稳定显示。

## 3.3.6 (build 11)（2026-11-12）

**纯修复版，只解决播放 NAS 歌曲时「播放页大封面空白」这一个问题。** 无新增功能、Server 端无需重新部署。

### 现象与定位

用户实测反馈：v3.3.5 之后，播放 NAS（群晖 Audio Station，音频内嵌封面）歌曲时，**锁屏 / 通知栏 / 底部 mini 播放条 / NAS 曲库列表都能正常显示封面，唯独全屏播放页的大封面空白**。

这组现象恰好证明数据源完全正常：`cover.cgi` 已取到内嵌封面，`NASArtworkStore` 已把带鉴权的封面落成 `file://` 本地 JPEG，`PlayerManager.nasArtworkURL` 也有值——否则锁屏和 mini 条不可能显示。因此不需要补 sidecar 同目录图片，问题只在**播放页大封面这一条渲染路径**：

| 位置 | 取值方式 | v3.3.5 结果 |
|---|---|---|
| 锁屏 / 通知栏 | 直接把 `nasArtworkURL` 塞进 `MPMediaItemArtwork` | 正常 |
| 底部 mini 条 | `CoverImage(url: player.nasArtworkURL, song: …)` | 正常 |
| **播放页大封面** | `displayCoverURL`（含 `song?.nasItem != nil` 三元门槛）→ `CoverImage`（未传 `song`）→ 内部 `resolvedURL` 再转换 → 依赖 `@StateObject` 异步 loader → 且叠加 `matchedGeometryEffect` + `.id()` | 空白 |

两条具体原因：

1. **取值路径不一致**：mini 条 / 锁屏直接取 `player.nasArtworkURL`，而 `PlayerView.displayCoverURL` 多了一个 `song?.nasItem != nil ? player.nasArtworkURL : nil` 门槛。队列经持久化还原（`restorePersistedPlaybackState` → `Song` Codable 往返）后 `nasItem` 可能丢失，门槛失效就会让大封面退回到 `song?.coverURL`（NAS 为 nil）而空白；无门槛的 mini 条/锁屏不受影响。
2. **本地 `file://` 封面依赖异步 loader 时序**：`CoverImage` 对本地封面走 `BeansCoverImageLoader` 的 `onAppear` / `onChange` 触发 `loadCachedImage`；播放页大封面叠了 `matchedGeometryEffect` 与 `.id(song?.identityKey)`，视图复用时 `@StateObject` 可能漏触发加载，而 `memoryImage(for:)` 对 `file://` 恒返回 nil，于是停在占位图。

### 修复（两处，均带 `file://` 限定，在线封面零影响）

- `Beans/PlayerView.swift` — `displayCoverURL` 去掉 `nasItem` 三元门槛，改为 `customCovers.url(for: song) ?? player.nasArtworkURL ?? song?.coverURL`，与 mini 条 / 锁屏取值统一。`nasArtworkURL` 切歌即清空、仅 NAS 曲目非 nil，在线歌曲行为不变。
- `Beans/Components.swift` — `CoverImage` 对 `resolvedURL?.isFileURL == true` 改用 `BeansCoverImageStore.cachedImage(for:)` **同步直读**（该方法本就是为首次 body 求值避免骨架闪烁而设计，内部对 `file://` 走 `CustomCoverMedia.previewImage` → `UIImage(contentsOfFile:)`），不再依赖 `@StateObject` 异步 loader 的 `onAppear`/`onChange` 时序。在线 URL 仍走 `memoryImage(for:)`，行为不变。

模糊背景 `CoverBlurBackground`（`file://` 走 `previewImage`）与封面取色 `extractCoverPalette`（`url.isFileURL` 分支）已原生支持本地文件，无需改动；`VinylTurntableView` / `VinylRecordView` 内部同样复用 `CoverImage`，一并生效。

### 兼容与验证边界

- 继续 iOS 16 最低、产物仍为未签名 `.ipa`；本机无 Xcode/swiftc，真实编译由 GitHub Actions 验证。
- 本次仅改播放页封面取值与本地封面渲染两条路径，不触碰 NAS 播放层、歌词、入口、后端与 `Song` 模型 / 持久化。
- 真机需重装新 IPA 后确认：群晖 / 飞牛 / OpenSubsonic 各点一首，播放页大封面与锁屏、mini 条一致出现；切换歌词页（触发 `matchedGeometryEffect` 过渡）后大封面仍稳定显示。

## 3.3.5 (build 10)（2026-11-12）

> 本轮补齐 **NAS 歌曲在播放界面的封面与歌词**，只动播放页呈现层与 NAS 媒体资源读取，
> 不改 v3.3.3 的播放层（`NASStreamLoader`）、列库逻辑、在线平台枚举或 Server 端。
> 方案按用户选择：**歌词「本地优先 + 在线兜底」**、**标准 sidecar 匹配**、**封面全链路接入**。

### 一、为什么之前封面和歌词都是空的（根因）

| 现象 | 根因 |
|---|---|
| 播放页无封面 | `NASItem.asSong()` 传 `coverURL: nil`；更关键的是通用 `CoverImage` / `BeansCoverImageLoader` / 锁屏 `MPMediaItemArtwork` / 封面取色都用裸 `URLSession.data(from:)` 或 `Data(contentsOf:)`，**带不了 `_sid` / Cookie / `authx` 鉴权头**。v3.3.3 做的带鉴权 `coverRequest(for:)` 只用在曲库列表，播放页与锁屏未接 |
| 播放页无歌词 | `PlayerView.loadLyrics()` 按 `song.source` 分支，NAS 曲目借用 `.netease` → 落到 `NetEaseAPI.lyricWithTranslation(id: song.id)`，用合成的 `stableSongID` 查网易云曲库，**必然为空**；缓存键 `netease:<id>` 还可能撞真实歌曲 |

### 二、对照 primuse 核对的接口结论（硬结论）

| 服务 | primuse 的歌词 / 封面做法 | 本版落地 |
|---|---|---|
| **群晖 Audio Station** | **没有 `SYNO.AudioStation.Lyrics` 这类歌词 CGI**。歌词靠 `SYNO.FileStation.Download` 读同目录 sidecar（`song.lrc` → `.ttml` / `.vtt`、`<曲名>.<语言>.vtt`、CUE 分轨）+ 内嵌歌词；封面 sidecar `song.jpg` → `song-cover.jpg` → `folder.jpg` / `cover.jpg` | 新增 `SYNO.FileStation.List` 列同目录 + `SYNO.FileStation.Download` 下载全文，请求形状与 primuse `SynologyAPI.downloadFile` 一致（`api/method/path/mode/_sid`） |
| **飞牛** | 原生服务端歌词 `GET /lyric/list?trackGUID=`，`FnMusicLyricSelection` 按来源优先级（内嵌 > 外部 LRC > 手动）选候选，并把服务端 `offset` 并进 `[offset:]` | 新增 `/lyric/list` 解析，同款候选选择 + 偏移合并 |
| **OpenSubsonic** | `getLyricsBySongId`（结构化、带时间轴）→ 回落老 `getLyrics`（按 artist+title，纯文本） | 两条都接，`structuredLyrics[].line[].start` 转 `[mm:ss.xx]` |
| **在线歌词** | — | 本地全缺时才按「歌名+艺人」走网易云搜索，再兜底酷狗 `lyrics.kugou.com` |

### 三、封面方案：落本地文件，通用链路零改动

新增 `Beans/NAS/NASMediaProvider.swift` 的 `NASArtworkStore`：用 `NASService.coverRequest(for:)` 下载带鉴权封面 → 校验是图片（并识别 `HTTP 200 + JSON` 错误体）→ 转 JPEG 写入 `Caches/MTuneNASArtwork/<FNV-1a>.jpg`，对外只给 `file://` URL。

`PlayerManager` 新增 `@Published nasArtworkURL`，切歌时清空、与音频解析并行异步取图，到位后刷新播放页与锁屏；`displayCoverURL`、`MiniPlayerView`、`updateNowPlaying()` 两处锁屏 artworkURL、`extractCoverPalette()` 全部优先取它。因为拿到的是本地文件 URL，`CustomCoverMedia.previewImage(at:)` / `systemArtworkImage(at:)` / 图片内存缓存都能直接工作，**没有改 `Song` 模型、没改持久化、没改通用 `CoverImage`**。服务端封面接口无结果时，群晖 / 文件通道再按 primuse 命名规则找同目录封面图。

### 四、歌词方案：本地优先 → 在线兜底

`PlayerView.loadLyrics()` 与 `MiniPlayerView.loadMiniLyrics()` 对 `song.nasItem != nil` 短路到 `NASLyricsProvider`，缓存键统一 `nas:<item.key>`（不再借用 `netease:` 段）：

1. **群晖 / 文件通道**：`item.path` 的父目录 → `SYNO.FileStation.List` → 按「同名 `.lrc` / `.ttml` / `.vtt`，再兼容 `<曲名>.<语言>.<ext>`」挑 sidecar → `SYNO.FileStation.Download` 读全文；
2. **飞牛**：`/lyric/list?trackGUID=` 候选选择；
3. **OpenSubsonic**：`getLyricsBySongId` → `getLyrics`；
4. **都拿不到**：`NASOnlineLyricFallback` 按「歌名+艺人」走网易云搜索，再兜底酷狗按名搜。

`NASLyricNormalizer` 负责 UTF-8 / UTF-16 / GB18030 解码（中文 Windows 生成的 `.lrc` 常见 GBK），并把 VTT / TTML 时间轴转成 `LyricParser` 认识的 `[mm:ss.xx]` 行。**纯文本无时间轴时不伪造时间轴**，继续交给在线兜底或保持空白。

### 五、边界与验证

- 本机无 Xcode / swiftc，真实编译由 GitHub Actions 验证；141 个 Swift 文件括号 / 字符串剥离检查 0 异常。
- 本版按「标准 sidecar」力度，**未做** CUE 分轨歌词、内嵌歌词（ID3 / MP4 atoms）、`<曲名>.<语言>.vtt` 的完整语言优选、TTML 逐字时间轴；这些 primuse 有但改动大，需要时再补。
- 老 Subsonic `getLyrics` 只返回无时间轴纯文本，本版不伪造时间轴，这类服务端仍会显示无歌词并回落到在线兜底。
- 封面 / 歌词读取失败一律静默降级，**绝不影响出声**；群晖文件通道需具备 FileStation 读取权限，否则 sidecar 读不到会自动走在线兜底。
- **Server 端本轮无需重新部署**。

## 3.3.4 (build 9)（2026-11-12）

> 本轮只调整「NAS 曲库入口」的位置与呈现方式，不改动 NAS 播放 / 列库 / 封面等逻辑，
> 也不改动后端（Server 端无需重新部署）；App 需重新构建未签名 IPA。

### 背景：原入口不合理

v3.3.1 起，NAS 曲库是「歌单」页 `ScrollView` 里一个**可拖拽排序的板块卡片**
（`NASLibrarySection`），夹在「我的歌单 / 最近播放 / 本地音乐库」这些在线歌单板块之间：
层级偏深、语义上被当成「又一个歌单板块」、且用户可把它排到列表末尾更难找。

经确认后采用方案：**把入口做进「主页 / 精选 / 歌单」三个页面长按标题弹出的
平台切换菜单里**；做法选「跳转入口」而非「可切换的 source」；入口**常显并显示引导**；
**保留「我的 → NAS 连接」设置、移除「歌单」页旧板块**。

### 为什么不把 NAS 做成可切换的平台

三个菜单原本每一项是一个在线音源平台（`SearchProvider` / `LibraryProvider`），
选中只是改 `source` 让当前页面主体重拉对应平台数据。NAS 不是在线平台——它是局域网
私有曲库，有独立的整页视图（文件夹 / 全部歌曲、封面、连接诊断）。若给它加 case，
会污染全工程穷举 `switch`、后端「启用平台」下发与缓存链路，且主页 / 精选页切到 NAS
毫无意义。因此菜单里的 NAS 项只是**跳转打开 `NASView`**，不参与 `source` 切换。

### 改动明细

| 层 | 文件 | 改动 |
|---|---|---|
| 新增组件 | `Beans/NAS/NASLibraryEntry.swift` | `NASLibraryPresenter`（全局 `ObservableObject`，延后 0.25s 置位，`confirmationDialog` dismiss 与 sheet present 时序冲突）、`NASLibraryMenu`（菜单标题 / 图标，只读非隔离的 `NASConnection.load()`） |
| 主页两套菜单 | `RootView.swift`（底部 Tab 长按）、`DiscoverView.swift`（内容区标题长按） | 平台菜单末尾加「NAS 曲库」标准 `Button`；RootView 顶层统一挂 `NASView` sheet |
| 精选 / 歌单菜单 | `PlaylistSquareView.swift`、`LibraryView.swift` | 同上各加一个标准 `Button`；去掉 `guard providers.count > 1`，保证只剩一个平台时菜单仍可弹（常显） |
| 移除旧板块 | `SectionOrderStore.swift`、`LibraryView.swift` | `libraryDefaults` 去掉「NAS 曲库」，`ForEach` switch 删掉对应 case，删除 `NASLibrarySection.swift`；`load()` 末尾 `filter { defaults.contains }` 自动剔除老用户已保存顺序里的旧项 |
| 设置入口 | `ProfileView.swift` | 未改动，「我的 → NAS 连接」保留；曲库页齿轮也仍打开同一设置 |

### 实现上的两个确定性处理

- **不用自定义 View 包菜单项**：`confirmationDialog` 运行时只识别标准 `Button` / `Text`
  等控件，把菜单项包成自定义 `View` 在部分 iOS 版本上不会被转成菜单项。四个菜单一律
  内联标准 `Button`，只共享 `NASLibraryMenu.title / icon` 计算。
- **不读主线程隔离状态**：菜单标题刻意只读非隔离的 `NASConnection.load()`（纯 UserDefaults），
  不访问 `@MainActor` 的 `NASService.shared`——`confirmationDialog` 的 actions 是非隔离闭包，
  读主线程隔离属性在严格并发下会报错。实时连接状态 / 曲目数 / 诊断本就在打开后的
  曲库页内展示，菜单项作为跳转入口只需「去连接 / 已配置」两态即可满足常显引导。

### 兼容与边界

- 最低系统仍为 **iOS 16.0**；本环境无 Xcode，最终以 GitHub Actions 构建结果为准。
- 未配置 NAS 时，三个菜单项都显示「NAS 曲库 · 去连接」，点进去由 `NASView.emptyConfig`
  给出「连接你的 NAS」引导与「连接设置」按钮——即用户选择的「常显并显示引导」。
- 三个页面各自的平台 `source` 切换行为完全不变；NAS 项带 checkmark 逻辑与其它项互不影响。

## 3.3.3 (build 8)（2026-11-12）

> 本轮针对「NAS 真机反馈」：群晖放不出来、曲库太简陋、iOS 17 进入曲库页慢。只改 App 端，Server 端无需重新部署；App 需重新构建未签名 IPA。

### 问题一：群晖能列库但放不出来，还提示「正在查找其它平台的同一歌曲」

**结论：播放接口的请求形状没写错，问题在「直链怎么交给播放器」和「失败之后怎么处理」，另有一个 App 兜底 bug 放大了现象。**

1. **直接原因是兜底 bug**：NAS 曲目借用 `source = .netease` 复用播放 UI。当 `AVPlayerItem` 加载失败 / 长时间未响应 / 播放中断时，
   `finishUnrecoverablePlaybackFailure` → `attemptCrossPlatformFallbackIfNeeded` 只排除了 B 站，没排除 `nasItem != nil`，
   于是把 NAS 歌曲当网易云歌曲去 QQ / 酷狗 / 汽水搜同名歌，弹出那句提示，甚至替换掉队列里的曲目。
   本版在 `attemptCrossPlatformFallbackIfNeeded` 开头加 `guard song.nasItem == nil`，
   并在 `AVPlayerItem.status == .failed` 回调里给 NAS 曲目短路，直接输出真实原因（见 NASStreamLoader 的诊断）。
   原来 `loadNASPlayback` 里的 `finalizedFailureSongKey` 只覆盖「解析地址抛错」，覆盖不到播放器阶段的失败，这是漏网原因。

2. **对照 primuse 一手源码后的接口/实现差异**：

   | 项 | 3.3.2 现状 | primuse 做法 | 本版处理 |
   |---|---|---|---|
   | `stream.cgi` 请求形状 | `method=stream&id=…&_sid=…` | **完全一致** | 保持不变，参数没错 |
   | 鉴权注入 | 私有 key `AVURLAssetHTTPHeaderFieldsKey` 注入 `Cookie: sid=` | 明确「只靠 `_sid`，播放器链接不带 Cookie」，`httpCookieStorage = nil` | 新增 `NASStreamLoader`（自定义 scheme + `AVAssetResourceLoaderDelegate`），自己用 `URLSession` 注入鉴权头，不再依赖私有 key |
   | CUE 整轨虚拟音轨 | 一律 `method=stream` | `music_v_` 必须 `method=transcode&format=mp3` + 路径后缀 `/0.mp3` | 按 id 前缀自动切转码，URL 路径后缀不被编码 |
   | 二进制端点错误体 | 从不检查 HTTP 状态 / `200 + JSON` | `failureEnvelope(in:response:)` 识别后按 DSM 码重登 | 每次响应校验状态与 JSON 错误体，给出中文原因 |
   | 会话重登码 | 105 / 106 / 119 | 105 / 106 / **107** / 119 / **150** | 补齐 107 / 150（换 Wi-Fi / 蜂窝后常见）并自动重解析直链 |
   | Range / 格式识别 | 交给 AVURLAsset 猜 Content-Type，URL 无扩展名 | 自实现 `fetchRange`，已知 `container` / `codec` | 探测 `206` + `Content-Range` / MIME，填 `contentType` / `contentLength` / `isByteRangeAccessSupported`；缺 `Content-Range` 时用 HEAD 兜底 |

   新增文件 `Beans/NAS/NASStreamLoader.swift`，群晖 Audio Station、WebDAV、飞牛、OpenSubsonic 四条通道统一走它。
   `PlayerManager.setupPlayer` 新增 `nasLoader` 参数；`NASService.invalidateSessions()` 供会话失效时强制重登后重新解析地址。

### 问题二：曲库太简陋，没有文件夹，也没有封面

- **`NASItem` 扩展**：新增 `path`（NAS 真实路径）、`albumArtist` / `composer` / `genre` / `year` / `track` / `disc` /
  `bitrateKbps` / `codec` / `container` / `sampleRate` / `fileSize` / `rating`。
  全部可选 + 自定义 `decodeIfPresent` 解码，旧版曲库缓存可安全读取；`stableSongID` 保持不变，已有播放队列 / 收藏不失效。
- **三种服务都补全解析**：群晖按 primuse `SynologyAudioStationSong` 口径解析 `song_tag` / `song_audio` / `song_rating`；
  WebDAV 通道直接填真实文件 `path`；飞牛与 OpenSubsonic 尽力解析各自字段（拿不到路径时按「艺人 / 专辑」生成虚拟目录）。
- **文件夹视图**：新增 `NASFolderBrowser`（按路径前缀即时聚合，不递归建树对象）。曲库页顶部「文件夹 / 全部歌曲」分段，
  文件夹页按 NAS 目录逐级 `NavigationLink`，支持「播放本目录」；搜索时自动平铺匹配结果。
- **封面**：三个客户端的 `coverURL` 此前已实现但 UI 从未调用，且都需要鉴权头。
  新增 `NASService.coverRequest(for:)` 返回带 `_sid` / Cookie / authx 的完整 `URLRequest`，
  由 `NASArtworkView` 用 `URLSession` 自取并做内存缓存（`NSCache`），失败显示占位图，不影响播放。
- **曲目行**：封面 + 标题 + 「艺人 · 专辑 · 流派 · 年份」+ 「容器 · 码率 · 采样率」+ 时长 + 来源角标。

### 问题三：iOS 17.3.1 iPhone 进入曲库页不如 iOS 16.2.1 iPad 流畅

- `NASService.restoreCache()` 原在 `init()` 主线程同步读 + 解码整份曲库 JSON，改为 `Task.detached` 后台读解码，
  只在拿到结果后回主线程赋值一次；实时扫描若在解码完成前已返回，不用旧缓存覆盖新数据。
- 「全部歌曲」从一次性渲染几千行改为**分页增量渲染**（首屏 80 行，手动加载更多），搜索时重置页数。
- 曲库页 `.task` 冷启动最多等 300ms 让后台缓存落地，避免误判空库而重复发起整轮网络扫描。
- 每行背景由材质改为轻量纯色，去掉文件夹行对全库的重复扫描。

### 兼容与边界

- 最低系统仍为 **iOS 16.0**；`AnyView` 用于打断文件夹页的递归 View 类型。
- 本环境无 Xcode，无法真机编译验证；改动经过全量 Swift 括号检查（139 个文件 0 异常）与静态符号核对，
  最终以 GitHub Actions 构建结果为准。真机仍需自签重装后验证群晖播放、封面与 iOS 17 流畅度。
- 曲库列表 / 文件夹页已接封面；播放页与锁屏封面仍走占位图（该链路需要注入鉴权头，本版未改动通用图片链路）。

## 3.3.2 (build 7)（2026-11-12）

> 本轮针对「后端已部署后的真机反馈」：后台重做 + 公告链路修复。App 端需重新构建 IPA；Server 端重新部署即可，两者共用 `mtune.naeeo.com`。

### 问题修复

- **修复「后台发布公告后 App 无任何显示」**：这是 App 端接线缺口，非后端故障。服务端
  `db.build_backend_response` 一直在下发 `announcement`，但 App 的 `BackendResponse`
  未声明该字段，Swift `Decodable` 静默忽略；而 App 早已内置公告启动弹窗（`RootView`）
  与首页横幅（`DiscoverView`），二者读 `beans.remoteAnnouncement.*`，唯一写入方
  `RemoteControlStore.apply()` 从未被调用（云控 `refreshIfNeeded` 为空实现）。
  本版在 `DeviceReporter.applyServerState` 中把公告落地到这批 `@AppStorage` key。
- **公告双向生效**：`build_backend_response` 改为始终下发 `announcement` /
  `announcement_enabled` / `announcement_updated_at`（含关闭态），App 才能感知
  「公告被关闭」并撤下横幅。缺设备码的中性响应与 fail-open 兜底**不带**公告字段，
  App 保持本地现状 —— 后端异常时既不误弹、也不误清，不影响正常使用。
- **防抖动**：公告落地逐项比对，内容完全不变时一个字节都不写，避免心跳（60s）
  反复触发 SwiftUI 视图重建（历史「首页上下抖动」根因）。弹窗用
  `.onChange(of: 公告时间戳)` 在回包写入后重新判定，内部有 `seenKey` 内容指纹去重。
- **后台设备码被截断**：后台 JS 的 `short()` 曾把设备码截成「前 9…后 7」，导致管理员
  看不到完整码、无法复制到「专属 ID」授予。本版三张表改为完整展示 + 一键复制。

### 新增 / 优化

- **管理后台 UI 重做**（`Server/app/web/`）：深浅双主题一键切换（本地记忆 + 跟随系统 +
  防闪烁）、完全响应式（宽屏铺满不留白、多断点、移动端友好）、克制专业的低饱和配色、
  统一组件层级。沿用全部 DOM 契约与 API 路径，纯原生 HTML/CSS/JS、无外部依赖、离线可用。
- **后台功能优化**：设备行可直接「授予专属 ID / 授权下载」并自动带入完整设备码；
  公告编辑字数统计与贴近 App 的预览卡片；各列表空态 / 加载态、防重复提交、危险操作确认。
- 后端契约冒烟 14/14 通过（含关闭公告、心跳下发、fail-open 中性响应）；全量 Swift 括号配平 0 异常。

## 3.3.1 (build 6)（2026-11-12）

### 问题修复

- **修复「能登录 NAS 却找不到歌曲、无法播放」**：`Beans/NAS/NASView.swift` 里完整的
  NAS 曲库页（列表 / 曲库内搜索 / 刷新 / 通道横幅 / 点歌播放 / 连接设置）此前**从未挂到任何入口**，
  是孤儿视图；App 里唯一的 NAS 菜单只打开连接设置表单，保存并连接成功后直接关闭，
  列库结果写进 `NASService.items` 却没有任何界面消费。本版在「歌单」页新增「NAS 曲库」分区作为入口。
- 从曲库页内齿轮打开连接设置并保存成功后，只关闭设置页、自动回到曲库页刷新列表，
  不再「一关了之」；`NASService` 单例的 `connect()` 结果会自动驱动界面更新。

### 新增功能

- **「歌单」页 NAS 曲库分区**（`Beans/NAS/NASLibrarySection.swift`）：卡片摘要显示
  连接状态、服务类型、当前通道与曲目数，点击进入完整曲库页；未配置时引导去连接。
  以 sheet 模态呈现（`NASView` 自带 `NavigationStack`，避免与音乐库导航栈嵌套），
  并显式注入 `PlayerManager`。
- **列库诊断**（`NASDiagnostics`）：`NASService` 新增只读诊断字段，曲库页提供常驻可折叠区块，
  显示服务类型、脱敏地址（仅 scheme + host + port，绝不含账号 / 密码 / token）、当前通道、
  扫描范围、本次读取首数、耗时、扫描时间、数据来源（实时扫描 / 本地缓存）与原始错误。
- **空库四态提示**：曲库为空时按具体情况给出可操作建议 —— 群晖 WebDAV 提示扫描目录与
  「修改音乐根目录」、Audio Station 提示套件权限与媒体索引、飞牛 / OpenSubsonic 提示曲库扫描，
  接口报错显示原始错误，并提供「重新扫描 / 连接设置」按钮。
- 音乐库板块默认顺序新增「NAS 曲库」；`SectionOrderStore.load()` 会自动补全新板块，
  用户已保存的排序不会被打乱。「我的 → NAS 连接」入口保持不变，作为纯设置快捷入口。

### 改进

- **首次启动向导页第一页图标**换为 MTune 自有单音符图标（与 `AppIcon` 同源），
  移除原开源项目的黄色卡通吉祥物，`OnboardingLogo.imageset` 不再含原作者素材。
- 版本号升级到 **3.3.1 (build 6)**；最低系统 iOS 16.0、XcodeGen + `macos-26` +
  `CODE_SIGNING_ALLOWED=NO` 未签名构建不变。
- 播放链路（`PlayerManager.loadNASPlayback` → `NASService.playback(for:)`）与
  `NASProvider` / `NASService` 三通道分发逻辑均未改动。

---

## 3.3.0 (build 5)（2026-11-12）

### 新增功能

- **自建后端 `Server/`**：新增独立后端目录，Python FastAPI + uvicorn + httpx + sqlite3，
  `docker compose up -d --build` 一键部署；自带现代化深色科技风的**管理后台 UI**（`/admin`，`ADMIN_TOKEN` 口令保护：
  概览仪表盘 / 设备 / 反馈 / 公告 / 下载授权 / 专属 ID / 汽水配置 / 接口自检）。提供 `Dockerfile`、
  `docker-compose.yml`、`.env.example`、`Caddyfile`、`README.md`。
- **同域名两套接口**：`https://mtune.naeeo.com`（用户已配 SSL，SSL 在外部反代终止）下
  `/beans/*`（设备注册 / 心跳 / 问题反馈 / 公告 / 下载授权 / 专属 ID / 开发者接口）与
  `/qishui/*`（汽水音乐解析）共存。
- **后端请求阀门打开**：`backendEnabled = true`，域名写死并集中在 `Beans/MTuneBackend.swift`；
  服务端部署完成后 App 重启即自动连上、无需重新构建。
- **汽水音乐代理接入自建后端**：默认地址改为 `https://mtune.naeeo.com/qishui`（`QishuiAPI.swift`，
  仍可用 `UserDefaults["beans.qishui.apiBaseURL"]` 覆盖）；`/qishui/*` 参考开源实现，与 App 现有 9 个接口契约一致
  （统一响应 `{code:0,message,data,trace_id}`），零 cookie 即可用，cookie / 凭证只在服务端配置、绝不进 App。
- **NAS 真实协议校准**：参考开源项目（primuse）一手源码逐行核对群晖 DSM / Audio Station 与
  飞牛原生音乐的接口，修复两类服务「连不上」的根因（详见下方「改进」）；现有三通道与
  OpenSubsonic 通用协议能力保持不变，不破坏既有功能。

### 改进

- **App 全面统一命名为 `MTune`**（区分大小写）：工程 / target / scheme / 产物统一为 `MTune`
  （`MTune.xcodeproj` / `MTune.app` / `CFBundleName=MTune` / `MTune-unsigned.ipa`），Bundle ID 改为
  `cn.mtune.ios.sideload`，下载目录改为 `Documents/MTuneDownloads`；GitHub 仓库重命名为
  `WeiDongTang/MTune-iOS`，描述与 topics 同步更新，工程内代码 / 配置 / 文档 0 残留。
- **版本号 3.3.0（build 5）**：最低系统 iOS 16.0 不变，XcodeGen + `macos-26` +
  `CODE_SIGNING_ALLOWED=NO` 未签名构建不变。
- **构建与发布**：GitHub Actions 构建未签名 IPA 后，**不再上传 IPA artifact、不再额外打 zip 压缩包**，
  直接以 `.ipa` 文件发布到 GitHub Releases（固定 tag `mtune-unsigned-latest`，每次 `--clobber` 覆盖最新）；
  仍保留 `xcodebuild.log` artifact，工作流 `permissions: contents: write`。
- **群晖 402 权限根因修复**：登录会话名由自定义值改为 `AudioStation`（DSM 按会话名区分套件，
  用错名字访问 `SYNO.AudioStation.*` 会被判 402「权限被拒绝」）；登录改 `auth.cgi` + POST 表单，
  避免中文密码在 GET query 里被编码扭曲；`SYNO.API.Info` 改前缀探测（`SYNO.AudioStation.` /
  `SYNO.FileStation.`）+ 版本协商 + 安全路径校验，列库补 `library=all` 覆盖共享与个人曲库。
- **飞牛鉴权根因修复**：补齐 `deviceId`（持久化 32 位 UUID）、正确解析 `userToken`、
  改用 `Cookie: music-token=` 传递会话、按飞牛 Web 端规则计算 `authx` MD5 签名头、
  列库分页参数由 `pageSize/limit/offset` 改为真实的 `page/size`、补 99999/401/403 等会话失效码。
  修复前缺 `authx` 签名与 Cookie 是「飞牛连不上」的直接原因。
- **fail-open 设计**：后端未部署 / 不可达 / 返回错误或非法数据时，App 完全正常使用、不崩溃、不锁死功能；
  自动流程（启动上报 `reportLaunch`、心跳、反馈历史）静默失败（仅 debug 日志、不弹提示）；
  `applyServerState` 加门禁，只有后端明确返回 `ok == true` 的合法响应才写入本地状态，
  异常数据绝不会把「下载权限」锁死或把设备误判为拉黑；播放 / 搜索 / 下载 / 本地音乐 / NAS 都不依赖后端；
  用户主动操作（提交反馈、开发者工具）在后端离线时给「后端暂不在线」类中性提示。

### 修复

- **下载完成不再自动弹出系统分享面板**：文件保存到 `Documents/MTuneDownloads` 并登记到
  「我的 → 下载管理」，用户在该页面统一查看 / 分享 / 删除 / 清空；修复了此前「下载完弹分享、
  关闭分享后文件被删除导致下载管理里找不到」的根因。
- 删除「我的 → 问题反馈」下方多余的一行注释小字。

## 3.2.0（2026-11-11）

### 新增功能

- **下载管理**（「我的 → 下载管理」）：下载文件统一保存到 `Documents/MTuneDownloads`，
  新增 `DownloadLibraryStore`（目录扫描 + JSON 索引合并，兼容批量下载遗留文件）与
  `DownloadLibraryView`（列表 / 文件大小 / 日期 / 音质、逐首分享与删除、一键清空、总占用统计）。
  单曲下载与批量下载现在都会自动登记，可再次分享或删除。
- **全新 App 图标**：单个八分音符，深蓝紫渐变底 + 青→紫→粉霓虹渐变，现代简约扁平风，不照抄抖音。
- **设置搜索框上移**：从功能列表中间移到「我的」标题正下方；通过共享
  `SettingsSearchQuery` 让外层搜索框与内联设置区共用同一份查询状态，内联时不再重复渲染。
- **后端开发指南补充 §5.0**：明确「问题反馈」的 UI 入口、完整调用链、历史原作者后端地址、
  当前 `backendEnabled=false` 下点击提交的实际表现（不会上传任何数据），以及自建后端的恢复步骤。

### 修复

- **搜索页整页周期性上下飘动（第 3 次反馈，根治）**：用逐帧互相关量化确认位移为
  匀速 -3px/帧（@10fps ≈ 30px/s）、约 26px 后瞬间跳回，自相关峰值 15 帧 = **1.5 秒周期**。
  根因是 `BeansShimmerSkeleton` 的 `withAnimation(.linear(duration: 1.5).repeatForever)`：
  搜索页热词骨架同时创建 6 个实例，显式 repeatForever 事务沿视图树传播，令父级
  `ScrollView` 布局被持续动画化（`.animation(nil, value:)` 压不住显式事务）。
  修复：骨架改为纯静态渐变；搜索页顶层 `.transaction { $0.disablesAnimations = true }`；
  去掉 iOS 26 `Tab(role: .search)` 特殊布局；`tabBarMinimizeBehavior` 固定 `.never`
  （播放中 `.onScrollDown` 会反复改变 safeArea 与内容区高度）。
- **设置展开菜单从上往下飘出**：8 处 `withAnimation(.easeInOut) { expanded.toggle() }`
  改为即时赋值，3 处 `.transition(.opacity.combined(with: .move(edge: .top)))` 改为 `.identity`。
- **重复且无效的账号登录**：删除「我的功能」里与设置区重复的「账号与登录」格
  （`ProfileView` 从未为 `showAccountHub` 挂载 sheet，导致点击无反应）；给 `ProfileView`
  补上 `AccountHubSheet` 弹层，头像卡片入口同样恢复可用。
- **底部菜单对齐**：「备份与恢复」「免责声明」图标统一 `.frame(width: 28)` 与 spacing 12，
  与其他菜单项文字左边缘一致。
- **NAS 连接横线**：在「音源与音质」的 NAS 连接下补一条与「管理 / 导入音源」下方完全一致的
  `Divider().overlay(Color.beansComment.opacity(0.15))`。
- 修正 `FEATURES.md` 里残留的旧入口文案「设置 → 音源与音质 → 群晖 NAS 连接与曲库」。

### 其他

- 版本号 3.2.0（build 4）；README / FEATURES / VERSIONING / 内置更新日志同步更新。

## 3.1.0（2026-11-11）

### 新增功能

- **多 NAS 服务类型**：「我的 → NAS 连接」现支持三种服务类型切换：
  - 群晖 DSM（Audio Station / WebDAV + File Station / 自动）
  - 飞牛 NAS 原生音乐 API（`/music/api/v1`，SHA256 登录 + token）
  - OpenSubsonic / Subsonic 通用协议（MD5 token 认证，兼容飞牛音桥 / Navidrome / Airsonic 等）
- 新增 `OpenSubsonicClient` / `FeiNiuClient` 两个客户端，`NASService` 改为按服务类型调度、
  按 `NASItem.kind` 分发播放与封面，不新增任何 `SongSource` case。
- **全新 App 图标**：现代简约扁平化风格，深蓝底 + 白色双八分音符 + 琥珀色同心声波弧。
- **「我的」页平铺全部设置项**，取消右上角设置图标。
- 新增 `docs/BACKEND_DEVELOPMENT_GUIDE.md`：逐行审计自源码的自建后端开发指南
  （接口清单、字段契约、ID 与隐藏配色结论、云控参数全表、数据库、启用改动清单、安全合规）。

### 修复

- **群晖 402 误报**：登录接口错误与业务接口错误分开处理；`song.cgi` 等私有接口返回的
  `402 Permission denied` 不再笼统报「登录失败」，改为给出权限说明与「改用 WebDAV / OpenSubsonic」建议，
  并新增 DSM 官方错误码（400/401/402/403/406/407/408…）中文映射。
- **「我的 → 搜索」转场抖动**：所有 Tab 切换统一走 `Transaction.disablesAnimations = true` 的 `selectTab`；
  内层 `selection` 动画与搜索页热词/结果写入禁用隐式布局动画。
- NAS 地址支持裸 IP（自动补 `http://`、去尾部斜杠），减少因地址格式导致的连接失败。

### 其他

- 设置入口文案「群晖 NAS 连接与曲库」改为「NAS 连接」；本地网络权限描述改为通用 NAS 表述。
- 重写 GitHub 仓库简介、topics 与 `README.md`；版本号 3.1.0（build 3）。

## 3.0.1（2026-11-11）

### 变更

- 统一产物内部命名：工程名、target、scheme、`.app` 目录、`CFBundleName`、可执行文件全部为 `MTune`（此前沿用开源工程的内部名）。
- 同步更新 GitHub Actions 里的工程名、scheme、产物路径与可执行文件校验。
- 清理用户可见文案、配置备份文件名、IPA 下载文件名，以及开启文件共享后可见的缓存目录名中残留的开源工程名。
- 重写仓库技术文档，删除与「最低支持 iOS 16」矛盾的「要求 iOS 26+」等过期说明。
- 删除两个未被工程引用的残留扩展源码目录。
- 版本号更新为 3.0.1（build 2），便于与上一版 IPA 区分。

### 修复

- 修正 README 中抖动周期的表述（0.6 秒 → 量化后的 1.5 秒）。

## 3.0.0（2026-11-11）

- 基于开源项目（MIT）重构，**最低支持 iOS 16**，适配 iPad 与 CarPlay。
- 接入群晖 NAS 三通道：Audio Station（默认优先）/ WebDAV + File Station / 自动；在「设置 → 音源与音质」提供入口。
- 保留第三方音源、在线搜索、下载与音质选择、播放队列、歌词、主题等既有能力。
- 清理原项目运营入口（交流群 / 自愿赞助 / 点我有惊喜）、二维码与收款码资源、彩蛋动画，以及全局品牌与作者信息。
- 停用原项目后端网络：ID 改为纯本地生成，下载权限默认解锁，保留自建后端配置钩子。
- 修复首页 / 搜索页首次打开时周期性（约 1.5 秒）上下抖动。
- 清理原项目后端地址，替换为 RFC 2606 保留域名 `backend.invalid`（永不解析）。
