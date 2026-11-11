# NasTune 更新日志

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
