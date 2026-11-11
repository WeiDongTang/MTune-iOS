# NasTune 更新日志

## 3.2.0（2026-11-11）

### 新增功能

- **下载管理**（「我的 → 下载管理」）：下载文件统一保存到 `Documents/NasTuneDownloads`，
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

- 统一产物内部命名：工程名、target、scheme、`.app` 目录、`CFBundleName`、可执行文件全部为 `NasTune`（此前沿用开源工程的内部名）。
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
