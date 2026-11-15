# MTune 自建后端开发指南（Backend Development Guide）

> 目标读者：需要为 MTune iOS App 编写 / 替换**配套后台服务**的开发者 / AI Coding Agent。
> 本文所有接口、字段名、鉴权方式、云控参数均**逐行核对自当前工程源码**，可直接作为实现契约使用。
> 适用版本：MTune **3.3.11 (build 16)**。
>
> ## ⚠️ v3.3 现状（务必先读）
>
> - **App 默认连接自建后端 `https://mtune.naeeo.com`**，后端请求阀门 `backendEnabled = true`（`Beans/DeviceReporter.swift`），域名写死在 App 中。
> - 域名**集中配置在 `Beans/MTuneBackend.swift`**：`origin` / `beansRoot`(`/beans`) / `qishuiRoot`(`/qishui`) / `healthURL`(`/beans/health`) 均由此派生。服务端部署完成后，**App 重启即自动连上，无需重新构建**。
> - **fail-open**：后端未部署 / 不可达 / 返回错误或非法数据时，App 完全正常使用、不崩溃、不锁死功能；自动流程静默降级、用户主动操作给中性提示；只有 `ok == true` 的合法响应才会写入本地状态。
> - **完整可运行实现见仓库 `Server/` 目录**（Python FastAPI + uvicorn + httpx + sqlite3，Docker 部署，自带 `/admin` 管理后台）。本指南描述的是「App ↔ 后端」的接口契约，以及「如何换成自己的域名 / 自行实现后端」。
> - 历史沿革（v3.0~v3.2 曾断网、v3.3 恢复并接入自建后端）见 [§14 历史沿革](#14-历史沿革)，**请勿把历史状态当作当前状态**。
> - 启用前请务必先阅读 [§9 安全与合规](#9-安全与合规)。

---

## 目录

1. [架构总览与网络出口清单](#1-架构总览与网络出口清单)
2. [设备身份与 ID 体系（含隐藏配色 / 后台可控性结论）](#2-设备身份与-id-体系含隐藏配色--后台可控性结论)
3. [统一约定（信封 / 鉴权 / 错误码 / 公共请求字段）](#3-统一约定信封--鉴权--错误码--公共请求字段)
4. [设备与心跳接口](#4-设备与心跳接口)
5. [反馈接口](#5-反馈接口)
6. [开发者管理接口](#6-开发者管理接口)
7. [云控 / 参数下发能力全表](#7-云控--参数下发能力全表)
8. [汽水音乐 `/qishui/*` 契约](#8-汽水音乐-qishui-契约)
9. [安全与合规](#9-安全与合规)
10. [数据库设计建议](#10-数据库设计建议)
11. [当前已启用状态与换成自己的域名](#11-当前已启用状态与换成自己的域名)
12. [部署与联调清单](#12-部署与联调清单)
13. [附录：源码索引](#13-附录源码索引)
14. [历史沿革](#14-历史沿革)

---

## 1. 架构总览与网络出口清单

App 内**全部**后端相关网络出口（v3.3 已启用，指向自建域名）：

| 模块 | 文件 | Base URL | 用途 | v3.3 状态 |
|---|---|---|---|---|
| 设备上报 / 心跳 / 反馈 / 开发者工具 | `Beans/DeviceReporter.swift` | `https://mtune.naeeo.com/beans` | 注册、心跳、反馈、下载授权、专属 ID、公告 | `backendEnabled = true`，已启用；离线静默降级 |
| 兼容兜底心跳 | `Beans/DeviceReporter.swift` | `https://mtune.naeeo.com/beans/heartbeat` | register 失败时的旧心跳兜底 | 同上 |
| 健康检查 | `Beans/MTuneBackend.swift` | `https://mtune.naeeo.com/beans/health` | 健康检查地址常量 | 由 `origin` 派生 |
| 远程配置（云控） | `Beans/RemoteControlStore.swift` | （无 URL，`refreshIfNeeded` 为空实现） | 公告、平台开关、主题色等批量下发 | 仍为空实现，保留数据结构；参数下发走 §7.1 主链路 |
| 汽水音乐代理 | `Beans/QishuiAPI.swift` | `https://mtune.naeeo.com/qishui` | 第三方歌单 / 歌曲解析代理，可由 `UserDefaults["beans.qishui.apiBaseURL"]` 覆盖 | 已启用，指向自建后端 `/qishui/*`（见 §8） |
| 版本更新 | `Beans/UpdateChecker.swift` | 发布页 `https://github.com/WeiDongTang/MTune-iOS/releases/latest` | 检查新版本 | 检查逻辑仍为空实现 / 本地返回，App 显示 `Beans/Changelog.swift` 内置更新日志 |

**结论**：`DeviceReporter`（`/beans/*`）是「主后端」，`QishuiAPI`（`/qishui/*`）是同域名下的独立解析服务；`Server/` 一个进程同时承载两者。
`RemoteControlStore` 云控与 `UpdateChecker` 检查更新不属于自建后端契约（v3.3 仍为空实现），`UpdateChecker` 的发布页属于 GitHub Releases。

### 1.1 客户端统一网络闸门

`DeviceReporter.performRequest(_:)` 是所有 `/beans/*` 请求的唯一出口，v3.3 阀门**常开**：

```swift
private let backendEnabled = true

private func performRequest(_ request: URLRequest) async throws -> (Data, URLResponse) {
    guard backendEnabled else {
        throw BackendRequestError.server(beansLocalized(
            "后端服务暂不可用。",
            "Backend service is unavailable."
        ))
    }
    return try await URLSession.shared.data(for: request)
}
```

`endpoint(for:)` 的规则：`apiEndpoint.appendingPathComponent(action)`，即 `https://mtune.naeeo.com/beans/<action>`；
`apiEndpoint` 取自 `MTuneBackend.beansRoot`。所有路径见 [§4–§6](#4-设备与心跳接口)。

### 1.2 fail-open 设计（v3.3 核心）

后端是「锦上添花」，不是运行前提：

- **自动流程静默失败**：`reportLaunch`（启动上报）、`reportHeartbeat`（心跳）、`fetchFeedbackHistory`（反馈历史）在后端离线 / 超时 / 返回错误时 `catch` 后仅写 debug 日志（`BeansLogger.shared.log(..., level: .debug)`），不弹提示、不阻塞界面。
- **只有合法成功响应才落地**：`applyServerState(_:)` 加了门禁，`decodeResponse` 用 `JSONDecoder().decode(BackendResponse.self)`，失败抛 `invalidResponse`；网关错误页 / 半截 JSON / 被劫持的响应一律忽略。

```swift
private func applyServerState(
    _ response: BackendResponse,
    allowPublicIDUpdate: Bool = false,
    expectedPublicIDRevision: Int? = nil
) {
    guard response.ok == true else { return }   // fail-open 核心防护
    ...
}
```

因此错误或非法数据**绝不会**把「下载权限」锁死、也不会把设备误判为拉黑。
- **不依赖后端的能力照常可用**：播放、搜索、下载、本地音乐、NAS 全部独立于后端。
- **用户主动操作有中性提示**：提交反馈、开发者工具在后端离线时给出「后端暂不在线」一类提示，属预期行为。
- `BeansApp.swift` 的 `.task` 中已恢复 `await DeviceReporter.shared.reportLaunch()`，`reportLaunch` 内部 `defer { startHeartbeatLoop() }` 启动 60s 心跳。

### 1.3 `Server/` 可运行实现

仓库 `Server/` 目录提供完整实现：Python FastAPI + uvicorn + httpx + sqlite3，`docker compose up -d --build` 一键部署，
自带**管理后台 UI**（`/admin`，`ADMIN_TOKEN` 口令保护：概览仪表盘 / 设备 / 反馈 / 公告 / 下载授权 / 专属 ID / 汽水配置 / 接口自检）；支持深色 / 浅色双主题、宽屏自适应、完整设备码一键复制与快捷授予。
目录含 `Dockerfile`、`docker-compose.yml`、`.env.example`、`Caddyfile`、`README.md`。域名 `https://mtune.naeeo.com` 已配置 SSL，**SSL 在外部反代终止**。

```bash
cd Server && cp .env.example .env && docker compose up -d --build
```

---

## 2. 设备身份与 ID 体系（含隐藏配色 / 后台可控性结论）

> 这是对「我的页面顶部 ID 是否本地生成、是否有隐藏颜色、后台能否控制」的权威结论。

### 2.1 ID 是本地生成的（结论：是）

源码：`Beans/DeviceIdentity.swift`

| 标识 | 生成方式 | 存储 | 是否可被后台改写 |
|---|---|---|---|
| `userID`（设备码） | `UUID().uuidString.lowercased()`，首次启动生成 | Keychain（`loadFromKeychain`/`saveToKeychain`） | ❌ 否（客户端 never 接受外部 `user_id` 覆盖） |
| `publicID`（「我的」页展示 ID） | 普通设备：`String(Int.random(in: 100000...500000))` 随机 6 位数字；开发者安装：固定 `5201314` | `UserDefaults["beans.stablePublicID"]` | ✅ **是**（见 2.3） |

关键代码：

```swift
static let userID: String = {
    if let value = loadFromKeychain(), !value.isEmpty { return value }
    let generated = UUID().uuidString.lowercased()
    saveToKeychain(generated)
    return generated
}()

static var publicID: String {
    if let value = UserDefaults.standard.string(forKey: "beans.stablePublicID"),
       isValidPublicID(value) { return value }
    let generated = isDeveloperInstallation ? "5201314" : String(Int.random(in: 100000...500000))
    UserDefaults.standard.set(generated, forKey: "beans.stablePublicID")
    return generated
}
```

- `isValidPublicID(_:)`：长度上限 24 字符、不含空格（源码注释：`用户 ID 最多 24 个字符，不能包含空格`）。
- `isDeveloperInstallation`：基于本地编译/安装标记，与后台无关。

**因此**：全新安装、无网络时，「我的」页也会显示一个本地随机 6 位 ID。自建后端**不参与初始生成**。

### 2.2 ID 是否有「隐藏颜色」？（结论：有，且后台可控）

「我的」页 ID 徽章由 `BeansExclusiveIDBadgeSurface`（`Beans/ProfileView.swift`）渲染，
样式枚举 `BeansExclusiveIDBadgeStyle`（`Beans/DeviceReporter.swift`）：

| rawValue | 展示名 | 视觉效果 | 触发条件 |
|---|---|---|---|
| `black_purple_gold` | 黑紫金（默认） | `TimelineView` 12fps 旋转的 `AngularGradient` 流光描边 + 深紫渐变底 + 紫/金双层阴影 | `exclusive_id=true` 且样式为此值 |
| `classic_gold` | 经典金色 | 静态三段金色 `LinearGradient` + 金色描边 + 金色阴影 | `exclusive_id=true` 且样式为此值 |
| （无专属） | 普通 | 常规徽章，无上述特效 | `exclusive_id=false` |

触发与配色控制链（全部来自 `ProfileView.swift` 的 `@AppStorage`）：

```swift
@AppStorage(BeansBackendSettings.exclusiveIDKey) private var hasExclusiveID = false
@AppStorage(BeansBackendSettings.exclusiveIDBadgeStyleKey)
    private var exclusiveBadgeStyleRaw = BeansExclusiveIDBadgeStyle.blackPurpleGold.rawValue
@AppStorage(BeansBackendSettings.publicIDRevisionKey) private var publicIDRevision = 0

private var isExclusive: Bool { DeviceIdentity.isDeveloperInstallation || hasExclusiveID }
private var exclusiveBadgeStyle: BeansExclusiveIDBadgeStyle {
    BeansExclusiveIDBadgeStyle(rawValue: exclusiveBadgeStyleRaw) ?? .blackPurpleGold
}
```

对应 `UserDefaults` Key（常量定义在 `BeansBackendSettings`）：

| 常量 | Key | 含义 |
|---|---|---|
| `exclusiveIDKey` | `beans.backend.exclusiveID` | 是否「专属 ID」（决定隐藏配色是否出现） |
| `exclusiveIDBadgeStyleKey` | `beans.backend.exclusiveIDBadgeStyle` | `black_purple_gold` / `classic_gold` |
| `publicIDRevisionKey` | `beans.backend.publicIDRevision` | ID 版本号，防止旧心跳回包覆盖新值 |

展示文案（「我的」页）：
- 专属：`专属 ID · <publicID>` / 开发者：`专属开发者铭牌`
- 普通：`ID · <publicID>` / `绑定当前设备，永久保留`

### 2.3 后台能否控制 ID 与配色？（结论：能，且不止 ID）

**能**。自建后端通过统一响应体 `BackendResponse` 下发字段，客户端 `applyServerState(_:)` 落库（前提是 `ok == true`，见 §1.2）：

| 下发字段 | 客户端动作 | 影响的 App 行为 |
|---|---|---|
| `public_user_id` | `DeviceIdentity.updatePublicID(_:)` 改写本地 publicID，并 `publicIDRevision += 1` | 「我的」页展示的 ID 被后台强制改写（配合「专属 ID」） |
| `exclusive_id` | 写 `beans.backend.exclusiveID` | 是否启用专属 ID 徽章（含隐藏配色） |
| `exclusive_badge_style` | 写 `beans.backend.exclusiveIDBadgeStyle` | 黑紫金流光 / 经典金色，**即隐藏配色由后台选择** |

`applyServerState` 关键代码：

```swift
if allowPublicIDUpdate, responseIsCurrent, let publicUserID = response.publicUserID {
    let previous = DeviceIdentity.publicID
    DeviceIdentity.updatePublicID(publicUserID)
    if previous != DeviceIdentity.publicID {
        let revision = UserDefaults.standard.integer(forKey: BeansBackendSettings.publicIDRevisionKey)
        UserDefaults.standard.set(revision &+ 1, forKey: BeansBackendSettings.publicIDRevisionKey)
    }
}
if let exclusiveID = response.exclusiveID {
    UserDefaults.standard.set(exclusiveID, forKey: BeansBackendSettings.exclusiveIDKey)
}
if let badgeStyle = response.exclusiveBadgeStyle {
    UserDefaults.standard.set(badgeStyle.rawValue, forKey: BeansBackendSettings.exclusiveIDBadgeStyleKey)
}
```

> `allowPublicIDUpdate` 仅在 `reportLaunch` / `reportHeartbeat` 路径为 `true`；
> `responseIsCurrent` 用 `publicIDRevision` 比对，防止并发心跳旧回包覆盖开发者手动改的 ID。
> **实现后台时务必返回稳定值，避免每次心跳都下发不同的 `public_user_id`，否则 ID 会持续跳动。**

### 2.4 后台能控制的其他 App 参数（结论：能，范围见 §7）

除 ID 与配色外，后台还能下发：`blocked`（封禁，直接停止播放）、`download_unlocked` /
`download_global_enabled`（下载权限）、`listening_seconds` / `listening_play_count`（合并听歌统计）、
`feedback_replies`（反馈回复）、以及 `announcement*`（公告，历史云控）。
**完整清单见 [§7 云控 / 参数下发能力全表](#7-云控--参数下发能力全表)。**

---

## 3. 统一约定（信封 / 鉴权 / 错误码 / 公共请求字段）

### 3.1 响应信封

客户端用 `JSONDecoder().decode(BackendResponse.self)` 解析，**所有字段可选**（`decodeIfPresent`），
未下发即保持客户端本地值。支持两种写法：

- 成功：`{ "ok": true, ... }` 或直接返回字段对象（空 body 视为 `BackendResponse()` 全 nil）。
- 失败：`{ "ok": false, "message": "..." }`，客户端抛 `BackendRequestError.server(message)`。

标准字段（snake_case，见 `BackendResponse.CodingKeys`）：

```json
{
  "ok": true,
  "message": "ok",
  "public_user_id": "5201314",
  "exclusive_id": true,
  "exclusive_badge_style": "black_purple_gold",
  "listening_seconds": 12345,
  "listening_play_count": 678,
  "blocked": false,
  "download_unlocked": true,
  "download_global_enabled": true,
  "feedback_id": "fb_xxx",
  "submitted_at": "2026-01-01T12:00:00Z",
  "feedback_replies": []
}
```

`BackendResponse` 的 `CodingKeys`（与源码一一对应）：

| Swift 属性 | JSON Key |
|---|---|
| `ok` / `message` / `blocked` | `ok` / `message` / `blocked` |
| `publicUserID` | `public_user_id` |
| `exclusiveID` | `exclusive_id` |
| `exclusiveBadgeStyle` | `exclusive_badge_style` |
| `listeningSeconds` / `listeningPlayCount` | `listening_seconds` / `listening_play_count` |
| `downloadUnlocked` | `download_unlocked` |
| `downloadGlobalEnabled` | `download_global_enabled` |
| `feedbackID` / `submittedAt` | `feedback_id` / `submitted_at` |
| `feedbackReplies` | `feedback_replies` |

> 除 `register`/`heartbeat` 会消费全部「下发字段」外，开发者接口只关心各自专用响应结构（见 §6）。
> **fail-open 提醒**：`applyServerState` 仅在 `ok == true` 时落地，见 §1.2。

### 3.2 公共请求字段 `devicePayload()`

`register` / `heartbeat` / `feedback` 都会携带（全部为字符串）：

| 字段 | 示例 | 说明 |
|---|---|---|
| `user_id` | `a1b2c3d4-....` | 设备码（Keychain UUID） |
| `public_user_id` | `5201314` | 展示 ID |
| `model` | `iPhone15,3` | 硬件型号（`DeviceIdentity.hardwareModel`） |
| `device_name` | `iPhone` | `UIDevice.current.model` |
| `system` | `iOS 26.1` | 系统名 + 版本 |
| `system_version` | `26.1` | 系统版本 |
| `app_version` | `3.3.11` | `UpdateChecker.currentVersion` |
| `app_build` | `7` | `CFBundleVersion` |
| `listening_seconds` | `12345` | 累计听歌秒数（取整） |
| `listening_play_count` | `678` | 累计播放次数 |
| `event` | `register` | 仅 `register` 追加 |

### 3.3 鉴权（自建时建议加强）

- **设备标识**：`X-MTune-User-ID` Header（仅 `deleteMyFeedback` 使用），值为 `DeviceIdentity.userID`。
- 其他接口靠 body/query 里的 `user_id` / `developer_user_id` 明文标识。
- `User-Agent` 统一 `MTune/<app_version>`。
- 开发者接口在**客户端**由 `BeansDeveloperAccess.isAuthorized` 做权限校验；后端仍应独立做白名单校验（见 §9）。
- 设备码格式校验（客户端）：`^[a-f0-9-]{16,80}$`（`grantDownloadAccess` / `grantExclusiveID`）。
- 管理后台 `/admin` 由 `ADMIN_TOKEN` 口令保护，部署时务必设置强口令且不要提交到仓库。

> ⚠️ 原实现没有签名 / token / 时间戳，**任何人伪造 `developer_user_id` 即可尝试调用管理接口**。
> 自建后端必须补：HTTPS + 开发者 token + 请求签名/时间戳防重放 + 服务端白名单（详见 §9）。

### 3.4 客户端错误码（`BackendRequestError`）

| 场景 | 客户端行为 |
|---|---|
| HTTP 2xx | `validate` 通过 |
| 非 2xx + body 有 `message` | 抛 `server(message)` |
| HTTP 404（无 message） | 抛 `"服务器尚未部署下载授权接口，请先更新后台服务。"` |
| 其他非 2xx | 抛 `httpStatus(code)` |
| 非 JSON / 结构异常 | `invalidResponse` |
| 附件 > 50MB | `attachmentTooLarge` |
| 反馈必填缺失 | `missingRequiredFields` |
| 开发者未授权 | `developerUnauthorized` |

`validate` 超时：普通请求 8s，反馈 multipart 60s，records 15s，status 4s。
`feedback` 附件为 `multipart/form-data`，字段名 `attachments[]`，单文件上限 50MB，boundary 为 `MTuneFeedback-<UUID>`。

服务端 `message` 错误码映射（核对自 `DeviceReporter.backendMessage(from:)`，App 据此显示中文文案）：

| 服务端 `message` | App 显示 |
|---|---|
| `unsupported_attachment` | 不支持这个文件类型，请选择 JS、图片、视频或普通文件。 |
| `attachment_upload_failed` | 附件上传失败，文件可能过大或数量超出限制。 |
| `attachment_too_large` | 单个附件不能超过 50 MB。 |
| `too_many_attachments` | 最多只能上传 4 个附件。 |
| `missing_required_fields` | 请填写全部必填项。 |
| `invalid_user_id` | 设备标识无效，请重启应用后重试。 |
| `developer_unauthorized` | 当前设备没有开发者权限。 |
| `invalid_public_user_id` | 用户 ID 最多 24 个字符，不能包含空格。 |
| `public_user_id_taken` | 这个用户 ID 已被其他设备使用。 |
| `user_not_found` | 没有找到这个设备，请确认对方已经启动过软件。 |
| `server_error` | 服务器处理失败，请稍后重试。 |

---

## 4. 设备与心跳接口

### 4.1 `POST /beans/register` — 启动上报

- 触发：App 启动（`reportLaunch`，仅一次，`reported` 去重）。
- 请求：`application/json`，`devicePayload()` + `event=register`。
- 响应：标准 `BackendResponse`（**这是下发云控参数的主入口**，`allowPublicIDUpdate=true`）。
- 失败兜底：客户端会再 POST 到 `/beans/heartbeat`（legacy 路径）重试一次；两次都失败则静默写 debug 日志（fail-open，见 §1.2）。

### 4.2 `POST /beans/heartbeat` — 在线心跳

- 触发：`startHeartbeatLoop`，每 **60 秒**一次；`reportHeartbeat` 带 `heartbeatInFlight` 防重入。
- 请求：`application/json`，`devicePayload()`。
- 响应：标准 `BackendResponse`（`allowPublicIDUpdate=true`），**可用于实时刷新封禁 / 下载权限 / ID**。
- 服务端据此维护 `last_seen_at` 在线状态。

> 后台实现要点：`register`/`heartbeat` 应「按 `user_id` upsert 设备」，并返回该设备当前的
> `blocked / download_unlocked / exclusive_id / exclusive_badge_style / public_user_id` 等状态，
> 让客户端每次心跳保持同步。响应必须带 `ok: true` 才会被客户端采纳（§1.2）。

---

## 5. 反馈接口

### 5.0 「我的 → 问题反馈」到底提交到哪里？（结论 + v3.3 现状）

这是最容易被误解的一条链路，逐行核对源码后的完整结论如下：

| 项目 | 结论 |
|---|---|
| App 内入口 | 「我的」页平铺设置 → 支持与服务 → **问题反馈**（`ProfileView.settingsSupportSection` → `settingsSupportButton` → `showFeedback = true`）→ `FeedbackSheet` |
| 提交调用链 | `FeedbackSheet.submit()` → `DeviceReporter.shared.submitFeedback(phoneModel:phoneSystem:problem:attachmentURLs:)` → `postMultipart(to: endpoint(for: "feedback"))` → `performRequest(_:)` |
| 当前去向（v3.3 起） | **自建后端 `https://mtune.naeeo.com/beans/feedback`**（`POST multipart/form-data`，携带 `devicePayload()` 设备码、机型、系统、问题描述与附件），由 `Server/` 接收并落库 |
| 后端在线时 | 返回 `BackendResponse`（需含 `feedback_id` / `submitted_at`，`download_unlocked` 会同步本地权限），`FeedbackSheet` 记录本地反馈历史，可在管理后台 `/admin → 反馈` 查看与回复 |
| 后端离线时 | `performRequest` 抛错，`FeedbackSheet` 给出「后端暂不在线」类中性提示；**不影响播放 / 搜索 / 下载 / 本地音乐 / NAS 等任何其他功能**（fail-open，见 §1.2） |
| 关联接口 | `fetchFeedbackHistory()`（GET `feedback/mine`）、`deleteMyFeedback(feedbackID:)`（DELETE `feedback/mine/<id>`）、`receiveServerReplies`（心跳回包里的 `feedback_replies`）；离线时同样静默降级 |
| 隐私说明 | 设备码 `DeviceIdentity.userID` / `publicID` 均为**本地生成**（见 §2），但会随 register / heartbeat / feedback 上报到自建后端 |
| 历史去向 | 原作者自建后端 `http://189.24.78.193/beans/feedback` —— 这是 **v3.0 之前的历史事实**；v3.3 起 App 连的是自建域名 `https://mtune.naeeo.com`，**不再连接任何原作者服务器**，详见 §14 |

**实现 / 替换这条链路**：

1. 按 §5.1–5.3 实现三个端点，并按 §10 建立 `feedback` / `feedback_replies` 表（`Server/` 已内置实现）；
2. 部署 `Server/`（Python FastAPI，Docker），确认 `/beans/feedback` 可访问；
3. 若换成自己的域名，按 §11 改 `Beans/MTuneBackend.swift` 一个文件并重新构建；
4. 按 §9 补鉴权与隐私政策，按 §12 联调「提交带附件反馈 → 列表 → 回复 → 删除」。

> 与后端无关的功能：**下载管理**（文件存本机 `Documents/MTuneDownloads`）、**NAS 连接**（直连用户自己的 NAS）、主题与播放设置，均为纯本地或局域网行为，不经过任何后端，fail-open 下照常可用。

### 5.1 `POST /beans/feedback` — 提交反馈

- `Content-Type: multipart/form-data`。
- 文本字段：`devicePayload()` 全字段 + `phone_model` / `phone_system` / `problem`（均 trim，非空校验）。
- 文件字段：`attachments[]`（可多张，单张 ≤ 50MB）。
- 响应：`BackendResponse`，需含 `feedback_id`、`submitted_at`；`download_unlocked` 会同步本地权限。

### 5.2 `GET /beans/feedback/mine?user_id=<设备码>` — 我的反馈历史

- 响应：`{ "ok": true, "feedback": [ FeedbackServerRecord ] }`。
- `FeedbackServerRecord`（snake_case）：

```json
{
  "id": "fb_xxx",
  "submitted_at": "2026-01-01T12:00:00Z",
  "problem": "播放失败",
  "attachments": ["url1", "url2"],
  "replies": [ { "id":"rp_1", "feedback_id":"fb_xxx", "text":"已修复", "attachments":[], "sent_at":"..." } ]
}
```

> `attachment_count` 由 `attachments` 数组长度推导；`replies[].attachments` 为
> `FeedbackRemoteAttachment`。客户端对缺字段做了 tolerant 解码（`decodeIfPresent ?? 默认值`）。

### 5.3 `DELETE /beans/feedback/mine/<feedback_id>` — 删除我的反馈

- Header：`X-MTune-User-ID: <设备码>`；body：`{ "user_id": "<设备码>" }`。
- 响应：`{ "ok": true }`。**服务端必须校验该反馈属于该 `user_id`**，否则可越权删除。

---

## 6. 开发者管理接口

> 开发者接口在客户端由 `BeansDeveloperAccess.isAuthorized` 做权限校验，后端必须独立校验 `developer_user_id` 在白名单内（见 §9）。

### 6.1 下载权限

| 方法 | 路径 | 请求 | 响应 |
|---|---|---|---|
| `POST` | `/beans/developer/grant-download` | `{developer_user_id, developer_public_user_id, target_user_id, target_public_user_id:"", download_unlocked:bool}` | `BackendResponse` |
| `GET` | `/beans/developer/download-global?developer_user_id=` | — | `{ "ok":true, "download_global_enabled":bool, "message"? }` |
| `POST` | `/beans/developer/download-global` | `{developer_user_id, developer_public_user_id, enabled:bool}` | `{ "ok":true, "download_global_enabled":bool }` |
| `GET` | `/beans/developer/download-access?developer_user_id=` | — | `{ "ok":true, "records":[ BeansDownloadAccessRecord ] }` |

`BeansDownloadAccessRecord`（`CodingKeys` 为 snake_case）：

```json
{
  "user_id":"...", "public_user_id":"5201314", "device_model":"iPhone15,3",
  "device_name":"iPhone", "system_name":"iOS", "system_version":"26.1",
  "app_version":"3.3.3", "app_build":"11", "last_seen_at":"...",
  "enabled":true, "changed_at":"..."
}
```

### 6.2 专属 ID / 隐藏配色

| 方法 | 路径 | 请求 | 响应 |
|---|---|---|---|
| `POST` | `/beans/developer/grant-exclusive-id` | `{developer_user_id, developer_public_user_id, target_user_id, target_public_user_id:"", assigned_public_user_id, exclusive_id:bool, exclusive_badge_style:"black_purple_gold"\|"classic_gold"}` | `BackendResponse` |
| `GET` | `/beans/developer/exclusive-access/status?developer_user_id=&target_user_id=&target_public_user_id=` | — | `{ "ok":true, "record": BeansExclusiveAccessRecord }` |
| `GET` | `/beans/developer/exclusive-access?developer_user_id=` | — | `{ "ok":true, "records":[ BeansExclusiveAccessRecord ] }` |

`grant-exclusive-id` 约束（客户端已校验，后端需复核）：
- `target_user_id` 匹配 `^[a-f0-9-]{16,80}$`；
- `assigned_public_user_id` 为空或 `isValidPublicID`（≤24 字符、无空格）；
- 客户端会校验「响应 `public_user_id` == 请求的 `assigned_public_user_id`」，**不一致即判为无效响应** —— 后端请原样回显。

`BeansExclusiveAccessRecord` = `BeansDownloadAccessRecord` + `exclusive_badge_style`。

### 6.3 公告

| 方法 | 路径 | 请求 | 响应 |
|---|---|---|---|
| `GET` | `/beans/developer/announcement?developer_user_id=` | — | `{ "ok":true, "announcement":{ "announcement":str, "announcement_enabled":bool, "updated_at":str } }` |
| `POST` | `/beans/developer/announcement` | `{developer_user_id, announcement_enabled:"true"\|"false", announcement:str(≤8000)}` | 同上 |

> 注：`BeansDeveloperAnnouncement.CodingKeys` 用 `announcement_enabled` / `updated_at`（snake_case）。

---

## 7. 云控 / 参数下发能力全表

> 用户重点关切：「确认后台是否能控制 App 的某些参数下发」。结论：**能，且覆盖面较大**。
> 下表是所有「后台下发 → 客户端落地 → 影响 App 行为」的字段，按能力分组。
> **fail-open 前提**：以下字段只有在 `ok == true` 的合法 `BackendResponse` 中才会被 `applyServerState` 写入（见 §1.2），后端错误页 / 半截 JSON 一律忽略，因此不会被异常数据误触发。

### 7.1 `DeviceReporter` 主链路（自建后端实现，`BackendResponse`）

| 下发字段 | 落地 Key / 动作 | 影响 |
|---|---|---|
| `public_user_id` | `DeviceIdentity.updatePublicID` + revision++ | 「我的」页 ID 被改写 |
| `exclusive_id` | `beans.backend.exclusiveID` | 专属 ID 徽章开关 |
| `exclusive_badge_style` | `beans.backend.exclusiveIDBadgeStyle` | **隐藏配色**（黑紫金流光 / 经典金） |
| `blocked` | `beans.backend.userBlocked` + 发 `.beansBackendBlockStateDidChange` | **封禁**：`PlayerManager.ensurePlaybackAllowed()` 检测到即 `stopPlaybackIfBackendBlocked`，全 App 播放入口被拦截 |
| `download_unlocked` | `beans.downloadFeatureUnlocked` | 单设备下载功能解锁（false 会撤销，不可只发 true） |
| `download_global_enabled` | `beans.downloadGlobalFeatureEnabled` | 全局下载总开关 |
| `listening_seconds` / `listening_play_count` | `PlayerManager.mergeServerListeningStats` + 发 `.beansListeningStatsDidSync` | 合并服务端听歌统计 |
| `feedback_replies` | `FeedbackHistoryStore.receiveServerReplies` | 反馈回复展示 |
| `feedback_id` / `submitted_at` | `FeedbackSubmissionResult` | 反馈提交回执 |
| `announcement` / `announcement_enabled` / `announcement_updated_at`（**v3.3.2 新增**） | `beans.remoteAnnouncement.{text,enabled,updatedAt}` 等 | 启动弹窗（`RootView`）与首页横幅（`DiscoverView`）展示公告；关闭时撤下横幅 |
| `ok` / `message` | — | 成功/失败判定 |

> **v3.3.2 公告接通说明**：服务端 `db.build_backend_response` 在 register / heartbeat 中
> **始终**下发 `announcement` / `announcement_enabled` / `announcement_updated_at`（含关闭态），
> App `BackendResponse` 显式解析这三个字段，`applyServerState`（`ok==true` 门禁内）调用
> `applyRemoteAnnouncement` 落地到 `beans.remoteAnnouncement.*`：
> - **防抖动**：逐项比对，内容完全不变时不写任何 UserDefaults，避免心跳反复触发 SwiftUI 重建；
> - **fail-open**：缺设备码的中性响应与 `_FailOpenMiddleware` 兜底**不含**公告字段，
>   App 因 `announcementEnabled == nil` 保持本地公告现状，后端异常时既不误弹、也不误清；
> - **弹窗时序**：公告回包可能晚于 RootView 启动 `.task` 的一次性检查，改用
>   `.onChange(of: 公告时间戳)` 在写入后重新判定；横幅由 `@AppStorage` 自动刷新。
> - `RemoteControlStore` 云控仍为空实现（与公告链路无关，见 §7.2）。

**`blocked` 的强控制力**（`PlayerManager.swift` 多处 `guard ensurePlaybackAllowed()`）：

```swift
private func ensurePlaybackAllowed() -> Bool {
    guard !defaults.bool(forKey: BeansBackendSettings.blockedKey) else {
        stopPlaybackIfBackendBlocked(showToast: true)
        return false
    }
    return true
}
```

即后台一旦在合法响应中下发 `blocked=true`，App 的播放、切歌等入口会被硬拦截。这是**参数下发能实质控制 App 核心功能**的最直接证据；也正因如此，v3.3 在 `applyServerState` 加了 `ok == true` 门禁，避免异常数据误伤。

### 7.2 `RemoteControlStore` 历史云控（仍为空实现，保留结构）

`RemoteControlStore.refreshIfNeeded` 当前为空实现（`return`），v3.3 **未恢复**，但 `RemoteConfig` 结构与 `apply(_:)` 完整保留，
历史上支持**批量改写 UserDefaults 来云控界面与功能**：

| 字段（snake_case 解码） | 写入 Key | 影响 |
|---|---|---|
| `enabled` | — | 云控总开关；false 时 `clearRemoteOverrides()` 还原所有覆盖 |
| `announcement` | `beans.remoteAnnouncement.text` | 首页公告文本 |
| `announcement_enabled` | `beans.remoteAnnouncement.enabled` | 公告显隐 |
| `announcement_image_url` / `announcement_media_url` | `beans.remoteAnnouncement.imageURL` / `.mediaURL` | 公告图片 / 媒体 |
| `announcement_media_type` | `beans.remoteAnnouncement.mediaType` | 媒体类型（默认 `image`） |
| `announcement_text_color` | `beans.remoteAnnouncement.textColor` | 公告文字颜色（要求 `#RRGGBB` 7 位） |
| `updated_at` | `beans.remoteAnnouncement.updatedAt` | 更新时间 |
| `platforms.netease` / `.qq` / `.kugou` | 对应平台开关 Key | **控制在线音源平台是否可用** |

> 自建后端的参数下发走 §7.1 的 `DeviceReporter` 主链路，**不经 `RemoteControlStore`**；
> **v3.3.2 起公告已接通该主链路**（register / heartbeat 下发，App 落地到上述同名 key）。
> §6.3 的开发者接口与 `/admin → 公告` 仍用于「开发者工具内编辑公告」，二者写入的是同一份服务端公告数据。
> ⚠️ **v3.0 抖动根因提示**：原项目正是因为「首页首次打开时云控回包**批量写 UserDefaults**，
> 触发 SwiftUI 视图反复重建」导致整页周期性上下抖动（详见 CHANGELOG）。
> 若未来恢复云控，务必：① 合并为一次性写入、② 值未变则不写、③ 避免在主线程首个渲染帧内批量 `@AppStorage` 变更。

### 7.3 `QishuiAPI` 代理（已启用）

默认 `https://mtune.naeeo.com/qishui`（`MTuneBackend.qishuiRoot`），可由 `UserDefaults["beans.qishui.apiBaseURL"]` 覆盖；
与 `/beans/*` 共用同一域名与同一个后端进程。完整接口契约见 [§8 汽水音乐 `/qishui/*` 契约](#8-汽水音乐-qishui-契约)。

---

## 8. 汽水音乐 `/qishui/*` 契约

> `/qishui/*` 参考开源项目实现，与 App 现有 9 个接口契约一致，**零 cookie 即可用**；cookie / 凭证只在服务端配置、绝不进 App。
> 以下路径与参数核对自 `Beans/QishuiAPI.swift` 的 `requestObject(...)` 调用。

### 8.1 默认地址与请求约定

- 默认 Base URL：`https://mtune.naeeo.com/qishui`（`MTuneBackend.qishuiRoot`）。
- 覆盖方式：`UserDefaults["beans.qishui.apiBaseURL"]`（仅汽水代理，无需重新构建 App）。
- 全部为 `GET`，`Accept: application/json`，`User-Agent: MTune/<app_version>`。
- 超时：`/search/mixed`、`/search`、`/search/playlist`、`/recommend/playlist` 为 15s，其余 20s（会话请求 20s / 资源 30s）。

### 8.2 App 实际请求的 9 个 GET 接口

| 路径 | 主要 query 参数 | 用途 |
|---|---|---|
| `/search/mixed` | `keywords`, `count`, `cursor`, `offset` | 混合搜索（歌曲为主，带分页；无结果时降级到 `/search`） |
| `/search` | `keywords`, `count`, `cursor`, `offset` | 歌曲搜索（`/search/mixed` 的兜底） |
| `/search/playlist` | `keywords`, `count` | 歌单搜索 |
| `/recommend/playlist` | `count` | 推荐歌单 |
| `/playlist/detail` | `playlist_id`, `count`, `cursor`, `session_id` | 歌单详情 / 曲目分页 |
| `/song/detail` | `track_id` | 歌曲详情（优先取播放直链） |
| `/audio/info` | `track_id` | 音频直链（`/song/detail` 未返回直链时的兜底） |
| `/lyric` | `track_id` | 歌词 |
| `/comment` | `track_id`, `count` | 评论 |

### 8.3 统一响应

```json
{ "code": 0, "message": "ok", "data": { ... }, "trace_id": "..." }
```

- 客户端读取 `root["code"]`：`code != 0` 视为失败，取 `message` / `msg` 作为错误文案抛 `QishuiAPIError.server(...)`。
- 成功时客户端**只消费 `data`**（`requestValue` 返回 `root["data"] ?? [:]`）；`trace_id` 仅用于链路排查。
- 非 2xx 或非 JSON 结构 → `QishuiAPIError`；后端离线时汽水音源返回空结果 / 错误，**不影响其他音源与本地功能**（fail-open）。

### 8.4 19 位 ID 用字符串

汽水曲目 / 歌单 ID 是 19 位数字，客户端以**字符串** `qishuiID` 保存并用于请求，避免被 `Int` 截断；
展示用的稳定 `Int` 由 `QishuiAPI.stableID(_:)`（FNV 哈希）生成。后端请始终以字符串返回 / 接收 ID，切勿转成数值。

### 8.5 cookie / 凭证只在服务端配置

`/qishui/*` 零 cookie 即可用：App 不携带、不存储任何 cookie 或凭证，凭证统一在 `Server/` 侧配置（管理后台 `/admin → 汽水配置`）。
任何上游 cookie / 凭证**绝不进入 App**。

---

## 9. 安全与合规

1. **必须 HTTPS**：App 默认域名 `https://mtune.naeeo.com` 已配置有效 TLS（SSL 在外部反代终止）；
   `Info.plist` 为兼容 NAS / 第三方音源自签证书仍保留 `NSAllowsArbitraryLoads=true`，但自建后端应坚持有效证书。
2. **补强鉴权**：原实现仅有明文 `developer_user_id`。自建后端应加：
   - 开发者 token（App 侧从 Keychain 读取，绝不硬编码）；
   - 请求签名 `HMAC(timestamp + body)` + 时间戳窗口防重放；
   - 服务端 `developer_whitelist` 表，校验 `developer_user_id` 且不可仅凭客户端 `isAuthorized`；
   - 管理后台 `/admin` 的 `ADMIN_TOKEN` 使用强口令、不要提交到仓库，按需限制访问来源。
3. **越权防护**：`feedback/mine`、删除、records 接口必须按 `user_id` 归属校验。
4. **隐私最小化（个保法 / GDPR）**：`devicePayload` 含设备型号、系统版本、听歌时长等；
   应提供隐私政策、明确用途、支持删除（`DELETE /beans/feedback/mine/<id>` 同理应支持注销设备数据）。
   不要收集通讯录、精确位置、IDFA。
5. **封禁能力要谨慎**：`blocked` 能远程停止用户播放，属高影响控制，需审计日志 + 二次确认；v3.3 已用 `ok == true` 门禁防止异常数据误触发（§1.2）。
6. **不要下发频繁变动的 `public_user_id`**：会导致 ID 抖动与 revision 递增。
7. **汽水凭证隔离**：上游 cookie / 凭证只在服务端配置，绝不写入 App 或随响应回传客户端。
8. **青少年 / 内容合规**：第三方音源解析、下载能力需遵守所在地区版权与平台审核规则。

---

## 10. 数据库设计建议

最小可用表结构（PostgreSQL 方言示例；`Server/` 内置实现基于 sqlite3，具体以其源码为准）：

```sql
-- 设备主表
CREATE TABLE devices (
  user_id            VARCHAR(80) PRIMARY KEY,      -- 设备码 UUID
  public_user_id     VARCHAR(24),                  -- 展示 ID
  device_model       VARCHAR(64),
  device_name        VARCHAR(64),
  system_name        VARCHAR(32),
  system_version     VARCHAR(32),
  app_version        VARCHAR(32),
  app_build          VARCHAR(32),
  listening_seconds  BIGINT DEFAULT 0,
  listening_play_count BIGINT DEFAULT 0,
  blocked            BOOLEAN DEFAULT FALSE,
  download_unlocked  BOOLEAN DEFAULT FALSE,
  exclusive_id       BOOLEAN DEFAULT FALSE,
  exclusive_badge_style VARCHAR(24) DEFAULT 'black_purple_gold',
  public_id_revision INT DEFAULT 0,
  last_seen_at       TIMESTAMPTZ,
  created_at         TIMESTAMPTZ DEFAULT now()
);

-- 反馈
CREATE TABLE feedback (
  id            VARCHAR(64) PRIMARY KEY,
  user_id       VARCHAR(80) REFERENCES devices(user_id),
  phone_model   VARCHAR(64),
  phone_system  VARCHAR(64),
  problem       TEXT,
  attachments   JSONB DEFAULT '[]',
  submitted_at  TIMESTAMPTZ DEFAULT now()
);
CREATE TABLE feedback_replies (
  id           VARCHAR(64) PRIMARY KEY,
  feedback_id  VARCHAR(64) REFERENCES feedback(id),
  text         TEXT,
  attachments  JSONB DEFAULT '[]',
  sent_at      TIMESTAMPTZ DEFAULT now()
);

-- 开发者与授权审计
CREATE TABLE developer_whitelist (
  user_id      VARCHAR(80) PRIMARY KEY,
  token_hash   VARCHAR(128),
  note         TEXT
);
CREATE TABLE download_access (
  user_id      VARCHAR(80) PRIMARY KEY REFERENCES devices(user_id),
  enabled      BOOLEAN,
  changed_at   TIMESTAMPTZ DEFAULT now()
);
CREATE TABLE exclusive_access (
  user_id      VARCHAR(80) PRIMARY KEY REFERENCES devices(user_id),
  enabled      BOOLEAN,
  badge_style  VARCHAR(24),
  assigned_public_user_id VARCHAR(24),
  changed_at   TIMESTAMPTZ DEFAULT now()
);

-- 全局配置 / 公告 / 云控
CREATE TABLE global_settings (
  key          VARCHAR(64) PRIMARY KEY,
  value        JSONB,
  updated_at   TIMESTAMPTZ DEFAULT now()
);
-- 至少包含：download_global_enabled, announcement{...}, remote_config{...}
```

`register`/`heartbeat` 建议实现为「upsert devices + 回读该行状态组装 `BackendResponse`」，并在成功响应中带上 `ok: true`（否则客户端按 fail-open 忽略，见 §1.2）。

---

## 11. 当前已启用状态与换成自己的域名

> **v3.3 已完成**：旧版指南里「把 `backendEnabled` 置 true、改 `apiEndpoint`、恢复 `reportLaunch` 调用」等改动**全部已落地**，无需再做。
> 本节说明当前状态，以及想把后端换成自己域名时该改哪里。

### 11.1 当前已启用状态（不要重复修改）

| # | 文件 | v3.3 已落地状态 |
|---|---|---|
| 1 | `Beans/DeviceReporter.swift` | `backendEnabled = true`（阀门常开）；`apiEndpoint` / `legacyHeartbeatEndpoint` 取自 `MTuneBackend.beansRoot` |
| 2 | `Beans/MTuneBackend.swift` | `origin = "https://mtune.naeeo.com"`；`beansRoot` / `qishuiRoot` / `healthURL` 由 `origin` 派生 |
| 3 | `Beans/BeansApp.swift` | `.task` 中已恢复 `await DeviceReporter.shared.reportLaunch()`；`reportLaunch` 内部 `defer { startHeartbeatLoop() }` 启动 60s 心跳 |
| 4 | `Beans/DeviceReporter.swift` | `applyServerState` 加 `guard response.ok == true else { return }` 门禁（fail-open，见 §1.2） |
| 5 | `Beans/QishuiAPI.swift` | `defaultBaseURL = MTuneBackend.qishuiRoot`，`UserDefaults["beans.qishui.apiBaseURL"]` 可覆盖 |
| 6 | `Server/` | 完整可运行实现（Python FastAPI + uvicorn + httpx + sqlite3，Docker 部署，`/admin` 管理后台） |

### 11.2 换成自己的域名（只需改一个文件）

- 域名写死并**集中在 `Beans/MTuneBackend.swift`**：只需改 `origin` 一个常量，`beansRoot` / `qishuiRoot` / `healthURL` 自动派生；`DeviceReporter` 与 `QishuiAPI` 都从这里取值，无需逐个替换。
- 改完需**重新构建 App**（域名编译进二进制）。
- 域名不变、仅部署 / 升级服务端时，**App 重启即自动连上、无需重新构建**。
- 仅汽水代理地址可在 App 内用 `UserDefaults["beans.qishui.apiBaseURL"]` 覆盖（无需重新构建）。
- 后端实现参考 `Server/`：`cd Server && cp .env.example .env && docker compose up -d --build`；管理后台 `/admin` 由 `ADMIN_TOKEN` 保护；HTTPS 证书在外部反代终止。

### 11.3 仍未恢复（如需可自行实现）

- `RemoteControlStore.refreshIfNeeded`：仍为空实现，云控未接入自建后端（参数下发走 §7.1 主链路）。
- `UpdateChecker`：检查更新 / 远程更新日志仍为空实现（`fetchLatest` 抛错、`fetchHistory` 返回空），App 显示 `Beans/Changelog.swift` 内置更新日志；发布页 URL 指向 GitHub Releases。
- 如需恢复，按本文契约与源码自行实现，注意 §7.2 的防抖约束（首屏批量写 UserDefaults 曾导致界面抖动）。

---

## 12. 部署与联调清单

- [ ] 部署 `Server/`：`cd Server && cp .env.example .env && docker compose up -d --build`；域名 `https://mtune.naeeo.com` 已配 SSL（外部反代终止）。
- [ ] 实现 `/beans/*` 全部端点（§4–§6）与 `/qishui/*` 9 个接口（§8）——`Server/` 已内置。
- [ ] 建表（§10），配置开发者白名单与 token，设置强 `ADMIN_TOKEN`。
- [ ] 确认 App 已默认连该域名（`backendEnabled=true`，域名集中在 `MTuneBackend.swift`）；若换成自己的域名按 §11 改一个文件并重新构建。
- [ ] 冷启动抓包确认 `POST /beans/register` 返回 200 且 `ok=true`。
- [ ] **验证 fail-open**：断开后端（或指向错误域名）后，App 照常播放 / 搜索 / 下载 / 连 NAS，不弹提示、不锁死下载权限、不误判拉黑。
- [ ] 修改 `devices.public_user_id`、`exclusive_id`、`exclusive_badge_style`，重启 App 验证「我的」页 ID 与徽章配色变化。
- [ ] 下发 `blocked=true`，验证播放被拦截；改回 `false` 验证恢复（注意仅在 `ok == true` 的合法响应下生效）。
- [ ] 下发 `download_unlocked` / `download_global_enabled`，验证下载按钮显隐。
- [ ] 提交带附件的反馈，验证 `feedback/mine` 列表与回复；管理后台 `/admin → 反馈` 可见。
- [ ] 开发者工具：授权下载、专属 ID、公告、records 列表逐项验证。
- [ ] 观察 60s 心跳不造成 ID 抖动、不造成界面抖动。
- [ ] 汽水音乐：验证 9 个接口 `code=0` 响应、19 位 ID 不截断、零 cookie 可用。
- [ ] 补齐隐私政策、数据删除通道、审计日志。

---

## 13. 附录：源码索引

| 主题 | 文件 |
|---|---|
| 后端域名集中配置（`origin` / `beansRoot` / `qishuiRoot` / `healthURL`） | `Beans/MTuneBackend.swift` |
| 后端总闸 / 端点 / 响应结构 / 开发者接口 / fail-open 门禁 | `Beans/DeviceReporter.swift` |
| `BeansBackendSettings` / `BackendResponse` / `BeansExclusiveIDBadgeStyle` / `BeansDownloadAccessRecord` / `BeansExclusiveAccessRecord` | `Beans/DeviceReporter.swift` |
| ID 本地生成 / 改写 / 校验 | `Beans/DeviceIdentity.swift` |
| 「我的」页 ID 徽章与隐藏配色渲染 | `Beans/ProfileView.swift`（`BeansExclusiveIDBadgeSurface`） |
| 封禁拦截播放 | `Beans/PlayerManager.swift`（`ensurePlaybackAllowed` / `stopPlaybackIfBackendBlocked`） |
| 云控（空实现，保留结构） | `Beans/RemoteControlStore.swift` |
| 反馈本地记录 / 回复结构 | `Beans/FeedbackHistory.swift` |
| 汽水代理（9 个接口 / 统一响应 / qishuiID） | `Beans/QishuiAPI.swift` |
| 版本更新（GitHub，空实现） | `Beans/UpdateChecker.swift` |
| 开发者工具 UI | `Beans/DeveloperToolsView.swift` |
| 启动调用点（已恢复 `reportLaunch`） | `Beans/BeansApp.swift` |
| 内置更新日志数据源 | `Beans/Changelog.swift` |
| 自建后端可运行实现 | `Server/`（`README.md` / `Dockerfile` / `docker-compose.yml` / `.env.example` / `Caddyfile`） |

---

## 14. 历史沿革

> 本节记录**已经发生的历史事实**，用于解释「为什么会有 `applyServerState` 门禁、为什么云控是空实现」；**当前状态以 §1 / §11 为准**。

- **v3.0 之前（原项目）**：反馈、设备上报等走原作者自建后端，历史地址为 `http://189.24.78.193/beans/*`。
  该 IP 属历史事实，**v3.3 的 App 不连接任何原作者服务器**。
- **v3.0 ~ v3.2**：基于开源项目重构后，为断开原作者服务器并消除首屏界面抖动，将后端总开关 `backendEnabled` 置为 `false`、
  地址改为 RFC 2606 保留域名 `backend.invalid`（永不解析）、移除启动上报与云控刷新；
  彼时点击「问题反馈」提交会直接提示「后端服务已停用」，且**不会向任何服务器发送任何数据**。这一段是历史，不是当前状态。
- **v3.3**：新增 `Server/` 自建后端（Python FastAPI，Docker 部署），`backendEnabled = true`、
  域名写死为 `https://mtune.naeeo.com`（集中在 `Beans/MTuneBackend.swift`），恢复 `reportLaunch` 与 60s 心跳，
  问题反馈重新提交到 `/beans/feedback`；同时引入 **fail-open**（自动流程静默降级、`applyServerState` 加 `ok == true` 门禁），
  确保后端离线时 App 完全可用。`RemoteControlStore` 云控与 `UpdateChecker` 检查更新在此版本仍保持空实现。

---

*本文档由源码静态审计生成，字段与 `CodingKeys` 一一对应；如客户端改版请以源码为准同步更新。*
