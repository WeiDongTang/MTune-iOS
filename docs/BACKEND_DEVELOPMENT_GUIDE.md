# NasTune 自建后端开发指南（Backend Development Guide）

> 目标读者：需要为 NasTune iOS App 编写**配套后台服务**的开发者 / AI Coding Agent。
> 本文所有接口、字段名、鉴权方式、云控参数均**逐行核对自当前工程源码**，可直接作为实现契约使用。
> 适用版本：NasTune 3.2.0（基于 Beans-Music 低系统分支重构）。
>
> **重要前提**：当前 App 内后端总开关 `backendEnabled = false`，所有网络出口被统一闸门 `performRequest` 拦截，
> 且地址指向 RFC 2606 保留域名 `backend.invalid`（永不解析）。本指南描述的是「**原项目后端具备的能力**」+
> 「**启用自建后端需要改动哪些客户端代码**」。启用前请务必先阅读 [§8 安全与合规](#8-安全与合规)。

---

## 目录

1. [架构总览与网络出口清单](#1-架构总览与网络出口清单)
2. [设备身份与 ID 体系（含隐藏配色 / 后台可控性结论）](#2-设备身份与-id-体系含隐藏配色--后台可控性结论)
3. [统一约定（信封 / 鉴权 / 错误码 / 公共请求字段）](#3-统一约定信封--鉴权--错误码--公共请求字段)
4. [设备与心跳接口](#4-设备与心跳接口)
5. [反馈接口](#5-反馈接口)
6. [开发者管理接口](#6-开发者管理接口)
7. [云控 / 参数下发能力全表](#7-云控--参数下发能力全表)
8. [安全与合规](#8-安全与合规)
9. [数据库设计建议](#9-数据库设计建议)
10. [启用自建后端：客户端改动清单](#10-启用自建后端客户端改动清单)
11. [部署与联调清单](#11-部署与联调清单)
12. [附录：源码索引](#12-附录源码索引)

---

## 1. 架构总览与网络出口清单

App 内**全部**后端相关网络出口（已停用，地址均为占位）：

| 模块 | 文件 | 占位 Base URL | 用途 | 当前状态 |
|---|---|---|---|---|
| 设备上报 / 心跳 / 反馈 / 开发者工具 | `Beans/DeviceReporter.swift` | `https://backend.invalid/beans` | 注册、心跳、反馈、下载授权、专属 ID、公告 | `backendEnabled=false`，全部拦截 |
| 兼容兜底心跳 | `Beans/DeviceReporter.swift` | `https://backend.invalid/beans/heartbeat` | register 失败时的旧心跳 | 同上 |
| 远程配置（云控） | `Beans/RemoteControlStore.swift` | （已无 URL，`refreshIfNeeded` 空实现） | 公告、平台开关、主题色等下发 | 停用，保留数据结构 |
| 汽水音乐代理 | `Beans/QishuiAPI.swift` | `https://backend.invalid/qishui` | 第三方歌单/歌曲解析代理，可通过 `UserDefaults["beans.qishui.apiBaseURL"]` 覆盖 | 停用（占位地址不可达） |
| 版本更新 | `Beans/UpdateChecker.swift` | `https://github.com/WeiDongTang/NasTune-iOS/releases/latest` | 检查新版本 | 本地返回 `nil`/空，无网络请求 |

**结论**：`DeviceReporter` 是唯一需要实现的「主后端」；`QishuiAPI` 是可选的独立代理服务。
`UpdateChecker` 走 GitHub 公开 API，不属于自建后端范畴。

### 1.1 客户端统一网络闸门

`DeviceReporter.performRequest(_:)` 是所有请求的唯一出口：

```swift
private func performRequest(_ request: URLRequest) async throws -> (Data, URLResponse) {
    guard backendEnabled else {
        throw BackendRequestError.server("后端服务已停用，此功能暂不可用。")
    }
    return try await URLSession.shared.data(for: request)
}
```

`endpoint(for:)` 的规则：`apiEndpoint.appendingPathComponent(action)`，即
`https://<host>/beans/<action>`。所有路径见 [§4–§6](#4-设备与心跳接口)。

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

**因此**：全新安装、无网络时，「我的」页也会显示一个本地随机 6 位 ID。原项目作者服务器**不参与初始生成**。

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

**能**。后台通过统一响应体 `BackendResponse` 下发字段，客户端 `applyServerState(_:)` 落库：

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

> 除 `register`/`heartbeat` 会消费全部「下发字段」外，开发者接口只关心各自专用响应结构（见 §6）。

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
| `app_version` | `3.2.0` | `UpdateChecker.currentVersion` |
| `app_build` | `3` | `CFBundleVersion` |
| `listening_seconds` | `12345` | 累计听歌秒数（取整） |
| `listening_play_count` | `678` | 累计播放次数 |
| `event` | `register` | 仅 `register` 追加 |

### 3.3 鉴权（现状偏弱，自建时建议加强）

- **设备标识**：`X-NasTune-User-ID` Header（仅 `deleteMyFeedback` 使用），值为 `DeviceIdentity.userID`。
- 其他接口靠 body/query 里的 `user_id` / `developer_user_id` 明文标识。
- `User-Agent` 统一 `NasTune/<app_version>`。
- 客户端侧有「开发者权限」硬开关 `BeansDeveloperAccess.isAuthorized`（当前恒 `false`），
  开发者接口在**客户端**就已被拦截，不会发请求；后端仍应独立做白名单校验（见 §8）。
- 设备码格式校验（客户端）：`^[a-f0-9-]{16,80}$`（`grantDownloadAccess` / `grantExclusiveID`）。

> ⚠️ 原实现没有签名 / token / 时间戳，**任何人伪造 `developer_user_id` 即可尝试调用管理接口**。
> 自建后端必须补：HTTPS + 开发者 token + 请求签名/时间戳防重放 + 服务端白名单（详见 §8）。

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
`feedback` 附件为 `multipart/form-data`，字段名 `attachments[]`，单文件上限 50MB。

---

## 4. 设备与心跳接口

### 4.1 `POST /beans/register` — 启动上报

- 触发：App 启动（`reportLaunch`，仅一次，`reported` 去重）。
- 请求：`application/json`，`devicePayload()` + `event=register`。
- 响应：标准 `BackendResponse`（**这是下发云控参数的主入口**，`allowPublicIDUpdate=true`）。
- 失败兜底：客户端会再 POST 到 `/beans/heartbeat`（legacy 路径）重试一次。

### 4.2 `POST /beans/heartbeat` — 在线心跳

- 触发：`startHeartbeatLoop`，每 **60 秒**一次；`reportHeartbeat` 带 `heartbeatInFlight` 防重入。
- 请求：`application/json`，`devicePayload()`。
- 响应：标准 `BackendResponse`（`allowPublicIDUpdate=true`），**可用于实时刷新封禁 / 下载权限 / ID**。
- 服务端据此维护 `last_seen_at` 在线状态。

> 后台实现要点：`register`/`heartbeat` 应「按 `user_id` upsert 设备」，并返回该设备当前的
> `blocked / download_unlocked / exclusive_id / exclusive_badge_style / public_user_id` 等状态，
> 让客户端每次心跳保持同步。

---

## 5. 反馈接口

### 5.0 「我的 → 问题反馈」到底提交到哪里？（结论 + 现状）

这是最容易被误解的一条链路，逐行核对源码后的完整结论如下：

| 项目 | 结论 |
|---|---|
| App 内入口 | 「我的」页平铺设置 → 支持与服务 → **问题反馈**（`ProfileView.settingsSupportSection` → `settingsSupportButton` → `showFeedback = true`）→ `FeedbackSheet` |
| 提交调用链 | `FeedbackSheet.submit()` → `DeviceReporter.shared.submitFeedback(phoneModel:phoneSystem:problem:attachmentURLs:)` → `postMultipart(to: endpoint(for: "feedback"))` → `performRequest(_:)` |
| 历史去向 | **原作者自建后端**：`http://189.24.78.193/beans/feedback`（`multipart/form-data`，携带 `devicePayload()` 设备码、机型、系统、问题描述与附件）。也就是说，**是的，原实现会把反馈内容上传到原作者的后台服务器** |
| 当前状态（v3.0 起） | 该 IP 已在源码中全部清零，地址改为占位域名 `https://backend.invalid/beans`；`DeviceReporter.backendEnabled = false`，所有网络出口统一经 `performRequest` 闸门拦截 |
| 点击提交会发生什么 | `performRequest` 直接抛 `BackendRequestError.server("后端服务已停用，此功能暂不可用。")`，`FeedbackSheet` 把该文案显示在错误位；**不会向任何服务器发送任何数据，也不会产生新的本地反馈记录**（`history.record` 只在提交成功后执行） |
| 关联接口 | `fetchFeedbackHistory()`（GET `feedback/mine`）、`deleteMyFeedback(feedbackID:)`（DELETE `feedback/mine/<id>`）、`receiveServerReplies`（心跳回包里的 `feedback_replies`）同样被闸门拦截 |
| 隐私说明 | 设备码 `DeviceIdentity.userID` / `publicID` 均为**本地生成**（见 §2），但历史上会随 register / heartbeat / feedback 上报给原作者后端；现已完全断网 |

**自建后端后如何恢复这条链路**：

1. 按 §5.1–5.3 实现三个端点，并按 §9 建立 `feedback` / `feedback_replies` 表；
2. 把 `DeviceReporter` 中两处占位地址改为自己的服务根地址；
3. 将 `backendEnabled` 置为 `true`（`performRequest` 闸门、`startHeartbeatIfNeeded`、`reportLaunch` 会同时恢复）；
4. 按 §10 清单补齐鉴权与隐私政策；按 §11 联调「提交带附件反馈 → 列表 → 回复 → 删除」。

> 与后端无关的功能：**下载管理**（文件存本机 `Documents/NasTuneDownloads`）、**NAS 连接**（群晖 / 飞牛 / OpenSubsonic，直连用户自己的 NAS）、主题与播放设置，均为纯本地或局域网行为，不经过任何后端。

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

- Header：`X-NasTune-User-ID: <设备码>`；body：`{ "user_id": "<设备码>" }`。
- 响应：`{ "ok": true }`。**服务端必须校验该反馈属于该 `user_id`**，否则可越权删除。

---

## 6. 开发者管理接口

> 全部要求 `BeansDeveloperAccess.isAuthorized`（客户端硬开关，当前 `false`）。
> 后端必须独立校验 `developer_user_id` 在白名单内。

### 6.1 下载权限

| 方法 | 路径 | 请求 | 响应 |
|---|---|---|---|
| `POST` | `/beans/developer/grant-download` | `{developer_user_id, developer_public_user_id, target_user_id, target_public_user_id:"", download_unlocked:bool}` | `BackendResponse` |
| `GET` | `/beans/developer/download-global?developer_user_id=` | — | `{ "ok":true, "download_global_enabled":bool, "message"? }` |
| `POST` | `/beans/developer/download-global` | `{developer_user_id, developer_public_user_id, enabled:bool}` | `{ "ok":true, "download_global_enabled":bool }` |
| `GET` | `/beans/developer/download-access?developer_user_id=` | — | `{ "ok":true, "records":[ BeansDownloadAccessRecord ] }` |

`BeansDownloadAccessRecord`（snake_case）：

```json
{
  "user_id":"...", "public_user_id":"5201314", "device_model":"iPhone15,3",
  "device_name":"iPhone", "system_name":"iOS", "system_version":"26.1",
  "app_version":"3.2.0", "app_build":"4", "last_seen_at":"...",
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

### 7.1 `DeviceReporter` 主链路（当前代码可下发，`BackendResponse`）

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
| `ok` / `message` | — | 成功/失败判定 |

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

即后台一旦下发 `blocked=true`，App 的播放、切歌等入口会被硬拦截。这是**参数下发能实质控制 App 核心功能**的最直接证据。

### 7.2 `RemoteControlStore` 历史云控（已停用，保留结构，可恢复）

`RemoteControlStore.refreshIfNeeded` 当前为空实现（`return`），但 `RemoteConfig` 结构与 `apply(_:)` 完整保留，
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

> ⚠️ **v3.0 抖动根因提示**：原项目正是因为「首页首次打开时云控回包**批量写 UserDefaults**，
> 触发 SwiftUI 视图反复重建」导致整页周期性上下抖动（详见 CHANGELOG）。
> 恢复云控时**务必**：① 合并为一次性写入、② 值未变则不写、③ 避免在主线程首个渲染帧内批量 `@AppStorage` 变更。

### 7.3 `QishuiAPI` 代理（可选）

通过 `UserDefaults["beans.qishui.apiBaseURL"]` 下发代理地址即可切换第三方歌单解析服务；
默认 `https://backend.invalid/qishui` 不可达。属于独立服务，契约不在本指南范围。

---

## 8. 安全与合规

1. **必须 HTTPS**：客户端 `Info.plist` 当前 `NSAllowsArbitraryLoads=true`（为兼容 NAS / 第三方音源自签证书），
   但自建后端应强制有效 TLS 证书。
2. **补强鉴权**：原实现仅有明文 `developer_user_id`。自建后端应加：
   - 开发者 token（App 侧从 Keychain 读取，绝不硬编码）；
   - 请求签名 `HMAC(timestamp + body)` + 时间戳窗口防重放；
   - 服务端 `developer_whitelist` 表，校验 `developer_user_id` 且不可仅凭客户端 `isAuthorized`。
3. **越权防护**：`feedback/mine`、删除、records 接口必须按 `user_id` 归属校验。
4. **隐私最小化（个保法 / GDPR）**：`devicePayload` 含设备型号、系统版本、听歌时长等；
   应提供隐私政策、明确用途、支持删除（`DELETE /beans/feedback/mine/<id>` 同理应支持注销设备数据）。
   不要收集通讯录、精确位置、IDFA。
5. **封禁能力要谨慎**：`blocked` 能远程停止用户播放，属高影响控制，需审计日志 + 二次确认。
6. **不要下发频繁变动的 `public_user_id`**：会导致 ID 抖动与 revision 递增。
7. **青少年 / 内容合规**：第三方音源解析、下载能力需遵守所在地区版权与平台审核规则。

---

## 9. 数据库设计建议

最小可用表结构（PostgreSQL 方言示例）：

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

`register`/`heartbeat` 建议实现为「upsert devices + 回读该行状态组装 `BackendResponse`」。

---

## 10. 启用自建后端：客户端改动清单

> 默认关闭。以下为「打开后端」必须改的客户端代码（供 AI 精确修改）：

| # | 文件 | 改动 |
|---|---|---|
| 1 | `Beans/DeviceReporter.swift` | `private let backendEnabled = false` → `true` |
| 2 | 同上 | `apiEndpoint` / `legacyHeartbeatEndpoint` 由 `https://backend.invalid/beans*` 改为真实服务地址 |
| 3 | `Beans/BeansApp.swift` | 恢复启动调用：`await DeviceReporter.shared.reportLaunch()`；`scenePhase` 里恢复 `reportHeartbeat()` 与 `RemoteControlStore.shared.refreshIfNeeded(force:)`（v3.0 为断网/防抖而移除） |
| 4 | `Beans/RemoteControlStore.swift` | 若要云控，实现 `refreshIfNeeded`（GET 远程配置 → `apply(_:)`），**遵守 §7.2 防抖约束** |
| 5 | `Beans/QishuiAPI.swift` | 通过 `UserDefaults["beans.qishui.apiBaseURL"]` 写入真实代理地址，或改 `defaultBaseURL` |
| 6 | `Beans/DeveloperToolsView.swift` | `BeansDeveloperAccess.isAuthorized` 由恒 `false` 改为基于白名单/本地 token 的判定，开发者工具入口才会出现 |
| 7 | `Beans/UpdateChecker.swift` | 可选：恢复 `fetchLatest`/`fetchHistory` 走 GitHub Releases（当前全部本地返回空） |

**改动前务必理解**：v3.0 清理时移除启动上报与云控，正是为了 (a) 断开原作者服务器、
(b) 消除首屏批量写 UserDefaults 造成的界面抖动。恢复时请一并落实 §7.2 的防抖措施，
并在真机上验证「首页 / 搜索页首次打开」无抖动。

---

## 11. 部署与联调清单

- [ ] 部署 HTTPS 服务，实现 `/beans/*` 全部端点（§4–§6）。
- [ ] 建表（§9），配置开发者白名单与 token。
- [ ] 客户端按 §10 打开开关、改地址、恢复启动调用。
- [ ] 冷启动抓包确认 `POST /beans/register` 返回 200 且 `ok=true`。
- [ ] 修改 `devices.public_user_id`、`exclusive_id`、`exclusive_badge_style`，重启 App 验证「我的」页 ID 与徽章配色变化。
- [ ] 下发 `blocked=true`，验证播放被拦截；改回 `false` 验证恢复。
- [ ] 下发 `download_unlocked` / `download_global_enabled`，验证下载按钮显隐。
- [ ] 提交带附件的反馈，验证 `feedback/mine` 列表与回复。
- [ ] 开发者工具：授权下载、专属 ID、公告、records 列表逐项验证。
- [ ] 观察 60s 心跳不造成 ID 抖动、不造成界面抖动。
- [ ] 补齐隐私政策、数据删除通道、审计日志。

---

## 12. 附录：源码索引

| 主题 | 文件 |
|---|---|
| 后端总闸 / 端点 / 响应结构 / 开发者接口 | `Beans/DeviceReporter.swift` |
| `BeansBackendSettings` / `BackendResponse` / `BeansExclusiveIDBadgeStyle` / `BeansDownloadAccessRecord` / `BeansExclusiveAccessRecord` | `Beans/DeviceReporter.swift` |
| ID 本地生成 / 改写 / 校验 | `Beans/DeviceIdentity.swift` |
| 「我的」页 ID 徽章与隐藏配色渲染 | `Beans/ProfileView.swift`（`BeansExclusiveIDBadgeSurface`） |
| 封禁拦截播放 | `Beans/PlayerManager.swift`（`ensurePlaybackAllowed` / `stopPlaybackIfBackendBlocked`） |
| 云控（停用结构） | `Beans/RemoteControlStore.swift` |
| 反馈本地记录 / 回复结构 | `Beans/FeedbackHistory.swift` |
| 汽水代理 | `Beans/QishuiAPI.swift` |
| 版本更新（GitHub） | `Beans/UpdateChecker.swift` |
| 开发者工具 UI | `Beans/DeveloperToolsView.swift` |
| 启动调用点（已移除） | `Beans/BeansApp.swift` |

---

*本文档由源码静态审计生成，字段与 `CodingKeys` 一一对应；如客户端改版请以源码为准同步更新。*
