# MTune 自建后端（Server）

与 iOS App 工程同仓库的配套后台：Python 3.11 + FastAPI + uvicorn + httpx + 标准库 sqlite3。
单进程同时提供 **App 主契约 `/beans/*`**、**汽水音乐解析 `/qishui/*`**、**管理后台 `/admin`**。

域名：`https://mtune.naeeo.com`。SSL 在外部反向代理终止，本服务只跑 HTTP `8080` 端口，
`/beans/*` 与 `/qishui/*` 路径原样透传，**不要 rewrite**。

---

## 1. 架构

```
                https://mtune.naeeo.com (外部反代 / 已终止 SSL)
                              │  原样透传路径
                              ▼
        ┌──────────────────────────────────────────────┐
        │  uvicorn :8080  ·  FastAPI (app.main:app)     │
        │                                              │
        │  /beans/*        设备 / 反馈 / 云控 / 开发者   │──► sqlite3 (data/mtune.db)
        │  /beans/admin/*  管理后台 JSON（口令保护）     │──► data/config.json, data/uploads/
        │  /qishui/*       汽水解析                     │──► httpx ─► 上游（白名单 HTTPS）
        │  /admin          后台单页（静态，公开）        │
        │  /beans/uploads/ 反馈附件（静态，公开）        │
        └──────────────────────────────────────────────┘
```

设计前提：**后端可能没部署、不可达、或返回错误，App 必须完全不受影响**。
因此后端本身做到：接口健壮、不向 App 抛 500、超时短、所有响应符合契约，
且云控字段默认 `blocked=false / download_unlocked=true / download_global_enabled=true`，
绝不在异常情况下把用户误判为「拉黑」或「锁下载」。

---

## 2. 快速启动

```bash
cd MTune-iOS/Server
cp .env.example .env          # 务必修改 ADMIN_TOKEN=change-me
mkdir -p data && chmod 777 data   # 关键：非 root 容器需能写宿主机挂载目录
docker compose up -d --build
```

检查：

```bash
curl http://127.0.0.1:8080/beans/health      # {"ok":true,"status":"ok","version":"1.0.0"}
curl http://127.0.0.1:8080/qishui/health     # {"code":0,...,"data":{"status":"ok"}}
```

浏览器打开 `http://<服务器>:8080/admin/`（或经域名 `https://mtune.naeeo.com/admin/`），
输入 `ADMIN_TOKEN` 进入控制台。

> 外部反代示例：把 `https://mtune.naeeo.com` 的 `/beans/*`、`/qishui/*`、`/admin` 原样转发到
> `http://127.0.0.1:8080`。`Caddyfile` 是可选的 HTTP 反代示例；若你已有 SSL 反代，忽略它即可。

**权限说明**：镜像以非 root 用户 `mtune`(uid 10001) 运行。bind mount 的宿主机 `./data`
若由 Docker 自动创建，默认属主 root，容器内会无权写库/写附件。所以启动前请
`mkdir -p data && chmod 777 data`（或 `sudo chown 10001:10001 data`）。

---

## 3. 环境变量（`.env`）

| 变量 | 默认值 | 作用 |
|---|---|---|
| `ADMIN_TOKEN` | `change-me` | 管理后台口令，`X-Admin-Token` 校验；**必须改** |
| `QISHUI_COOKIE` | 空 | 汽水出站 Cookie，仅服务端注入 |
| `QISHUI_X_HELIOS` | 空 | 汽水出站 `X-Helios` |
| `QISHUI_X_MEDUSA` | 空 | 汽水出站 `X-Medusa` |
| `QISHUI_DEVICE_ID` | 空 | PC 设备指纹 device_id，留空本地随机 16 位数字 |
| `QISHUI_INSTALL_ID` | 空 | PC 设备指纹 iid，留空本地随机 16 位数字 |
| `QISHUI_REQUEST_TIMEOUT_MS` | `9000` | 上游请求超时（毫秒），短超时保证快速降级 |
| `QISHUI_ENABLE_DECRYPT` | `true` | 是否启用 `/qishui/decrypt/spade` |
| `TZ` | `Asia/Shanghai` | 时区 |
| `DEVELOPER_USER_IDS` | 空 | 可选。开发者接口白名单（逗号分隔设备码），留空=不强制校验 |

汽水凭证也可在后台「汽水配置」页填写，写入 `data/config.json`，**运行时覆盖环境变量、无需重启**。

---

## 4. 完整接口清单

### 4.1 App 主契约 `/beans/*`（无需鉴权，App 直接调用）

| 方法 | 路径 | 说明 / 返回要点 |
|---|---|---|
| GET | `/beans/health` | `{ok:true,status:"ok",version}` |
| POST | `/beans/register` | JSON `devicePayload()`，upsert 设备，返回云控 `BackendResponse`（`ok:true`）；**含公告三字段** `announcement` / `announcement_enabled` / `announcement_updated_at`（始终下发，含关闭态，供 App 启动弹窗与首页横幅消费） |
| POST | `/beans/heartbeat` | 同上，刷新 `last_seen_at`（register 失败时客户端也兜底打此路径），同样携带公告三字段 |
| POST | `/beans/feedback` | `multipart/form-data`，字段含 `user_id/phone_model/phone_system/problem` + 设备字段 + 多个 `attachments[]`（≤50MB，≤4 个）；返回 `ok:true, feedback_id, submitted_at, download_unlocked:true` |
| GET | `/beans/feedback/mine?user_id=` | `{ok:true, feedback:[...]}`，每条含 `id/submitted_at/problem/attachments/replies` |
| DELETE | `/beans/feedback/mine/{id}` | Header `X-MTune-User-ID`，校验归属，`{ok:true}` |
| GET | `/beans/announcement` | 用户侧公告（增强接口）：`{ok:true,announcement,announcement_enabled,updated_at}` |
| GET/POST | `/beans/developer/announcement` | 开发者公告；**响应为顶层扁平字段** `announcement`(String) / `announcement_enabled` / `updated_at` |
| GET/POST | `/beans/developer/download-global` | 全局下载开关，`{ok:true,download_global_enabled:bool}`；别名 `global-download` |
| POST | `/beans/developer/grant-download` | 单设备下载授权，返回目标设备的 `BackendResponse` |
| GET | `/beans/developer/download-access` | `{ok:true,records:[BeansDownloadAccessRecord]}` |
| POST | `/beans/developer/grant-exclusive-id` | 专属 ID 授予/取消，原样回显 `public_user_id`；别名 `grant-exclusive` / `exclusive-id`(POST) |
| GET | `/beans/developer/exclusive-access` | `{ok:true,records:[BeansExclusiveAccessRecord]}`；别名 `exclusive-id`(GET) |
| GET | `/beans/developer/exclusive-access/status` | `{ok:true,record:BeansExclusiveAccessRecord}` |

响应字段严格使用 `DeviceReporter.swift` 的 CodingKeys：`public_user_id`、`download_unlocked`、
`download_global_enabled`、`blocked`、`exclusive_id`、`exclusive_badge_style`、
`feedback_id`、`submitted_at`、`feedback_replies` 等。

### 4.2 汽水解析 `/qishui/*`（统一 `{"code":0,"message":"success","data":{...},"trace_id":"..."}`）

| 方法 | 路径 | query | `data` 字段 |
|---|---|---|---|
| GET | `/qishui/health` | — | `{status:"ok"}` |
| GET | `/qishui/search/mixed` | keywords,count,cursor,offset | `{tracks,playlists,has_more,next_offset,upstream}` |
| GET | `/qishui/search` | 同上 | `{tracks}` |
| GET | `/qishui/search/playlist` | keywords,count | `{playlists}` |
| GET | `/qishui/recommend/playlist` | count | `{playlists,has_more,next_cursor,session_id}` |
| GET | `/qishui/playlist/detail` | playlist_id,count,cursor,session_id | `{playlist,media_resources,next_cursor,session_id}` |
| GET | `/qishui/song/detail` | track_id | `{track_id,name,artists,album,audio_url}` |
| GET | `/qishui/audio/info` | track_id | `{track_id,audio_url,has_audio_url}` |
| GET | `/qishui/lyric` | track_id | `{lrc:"<LRC 字符串>"}` |
| GET | `/qishui/comment` | track_id,count | `{comments:[{id,user_name,user_avatar,content,like_count,timestamp}],total,has_more}` |
| POST | `/qishui/decrypt/spade` | body `{"spade_a":"..."}` | `{hex_key:"32 位 hex"}` |
| GET | `/qishui/audio/stream` | track_id | 未加密直链代理 + Range 透传 |

上游：PC `https://api.qishui.com`（`/luna/pc/search/mixed|track|playlist|track_v2`）、
Luna App `https://beta-luna.douyin.com`（`/luna/discover/mix|playlist/detail|comments|h5/seo_track|media-player`）、
分享页 `https://music.douyin.com`。请求头按 PC/App/Web 分别注入，设备指纹纯本地构造。
抓取强制 HTTPS + 域名白名单（douyin.com / qishui.com / douyinvod.com / bytedance.com,net /
bytecdn.cn / snssdk.com 等），重定向逐跳校验，响应体 ≤50MB。失败快速降级：
`search/mixed` 空 → `search/track`；`search/playlist` 失败 → 从 mixed 提取；
`song/detail` → h5/seo_track → 分享页 `_ROUTER_DATA` → PC track_v2（仅配置凭证时）。
**任何一步失败都返回结构正确但内容为空的 `code:0`，绝不返回 `code!=0` 让 App 抛错。**

### 4.3 管理后台 `/beans/admin/*`（全部需要 `X-Admin-Token`）

`GET overview` · `GET devices?q=` · `POST device/block` · `GET feedback` ·
`GET feedback/{id}` · `POST feedback/{id}/reply` · `DELETE feedback/{id}` ·
`GET/POST announcement` · `GET download` · `POST download/global` · `POST download/grant` ·
`GET exclusive` · `POST exclusive/grant` · `GET/POST qishui/config` · `GET diagnostics`。

静态：`/admin/`（单页，8 个页面）、`/beans/uploads/{feedback_id}/{file}`（反馈附件，公开，App 直接显示/下载）。
静态页本身公开（否则登录框无法加载），**只有 `/beans/admin/*` 数据接口受口令保护**，
`/beans/register` 等 App 接口绝不鉴权。

---

## 5. 管理后台

访问 `https://mtune.naeeo.com/admin/`，首次输入 `ADMIN_TOKEN`（存 localStorage，之后每次请求带
`X-Admin-Token`）。8 个页面：

1. **概览**：设备总数 / 在线数 / 在线率 / 反馈数 / 下载授权数 + 运行状态 + 最近反馈
2. **设备**：可搜索设备列表；展示**完整设备码**（等宽可换行，一键复制），可拉黑 / 解封，
   并可一键「授予专属 ID / 授权下载」（自动把完整设备码带入对应页面，无需手动复制）
3. **反馈**：查看问题、附件（图片缩略图 / 文件下载）、回复、删除工单
4. **公告**：启用开关 + 文本编辑（字数统计）+ 贴近 App 的卡片式实时预览
5. **下载授权**：全局开关 + 单设备授权 / 取消
6. **专属 ID**：授予 / 取消专属 ID、展示 ID、徽章样式
7. **汽水配置**：填写 Cookie / X-Helios / X-Medusa / Device ID / Install ID，保存即时生效；
   「测试连通性」调用 `/qishui/health` 与 `/qishui/search/mixed?keywords=周杰伦`
8. **接口自检**：逐端点探测 + 服务端诊断（版本、DB、表计数、凭证状态、默认口令提醒）

UI 为原生 HTML/CSS/JS，**深色 / 浅色双主题一键切换**（本地记忆 + 跟随系统 + 防闪烁）、
低饱和专业配色、宽屏流式自适应铺满且移动端友好，**不依赖任何 CDN/外部资源，离线可用**。
顶部提供主题切换与「刷新当前页」，各表单含空/加载态与防重复提交。

---

## 6. 汽水凭证如何获取

PC 客户端（汽水音乐 Windows 版）抓包：

1. 用 Fiddler / Charles / mitmproxy 抓取 `api.qishui.com` 的请求；
2. 从请求头复制完整 `Cookie`、`X-Helios`、`X-Medusa`（以及需要的设备指纹）；
3. 填入后台「汽水配置」页，或写进 `.env` 的 `QISHUI_*` 字段。

注意：凭证与设备指纹绑定、会过期；过期后解析接口会返回空结果（降级），需要重新抓包更新。
**这些值只在服务端出站请求时注入，App 的所有请求永远不携带 Cookie / 凭证。**

---

## 7. 常见问题

- **后端没部署 / 不可达时 App 会怎样？** App 当前 `backendEnabled=false`，所有出口被统一闸门拦截；
  即便打开了开关但后端不可达，客户端的超时/try-catch 会吞掉错误，本地默认
  `downloadFeatureUnlocked=true`，下载按钮等功能不受影响。后端本身也做了 fail-open：不抛 500、
  短超时、默认不下发「拉黑 / 锁下载」字段。
- **后端部署后还要改 App 吗？** 需要 App 工程维护者打开 `DeviceReporter.backendEnabled`、
  把占位地址改成 `https://mtune.naeeo.com/beans`、恢复启动上报与心跳（本仓库的 Server
  目录不改动任何 Swift 文件）。云控字段（公告、`exclusive_id` 等）才能生效。
- **Cookie 会下发到 App 吗？** 不会。凭证只在服务端出站注入，响应里也不含凭证。
- **19 位 track_id 会溢出吗？** 全程按字符串处理，所有 ID 序列化为 JSON string，绝不转 int。
- **汽水搜索返回空？** 属正常降级：上游需要有效凭证、接口签名可能变动或不可达，
  后端返回 `code:0` + 空 `tracks`，App 优雅显示空结果而不会报错。
- **默认口令？** `ADMIN_TOKEN=change-me`，部署前必须修改；诊断页会提示「使用默认值」。

---

## 8. 数据持久化

全部在 `data/`（compose volume `./data:/app/data`，已被 `.gitignore` 排除）：

| 路径 | 内容 |
|---|---|
| `data/mtune.db` | sqlite3 主库（WAL），设备 / 反馈 / 回复 / 授权 / 公告 / 全局设置 |
| `data/uploads/{feedback_id}/` | 反馈附件原文件 |
| `data/config.json` | 后台填写的汽水凭证（运行时覆盖环境变量） |

---

## 9. 已知限制（如实说明）

1. **汽水上游不保证可用**：接口签名、凭证、域名可能变动，且需有效 Cookie/签名。
   本服务做的是「真实出站请求 + 通用结构提取 + 多级降级」，未配置凭证或上游不可用时
   返回空结果，**不保证所有曲目可搜索 / 可播放**。
2. **加密音频未服务端解密**：`/qishui/audio/stream` 只实现「未加密直链代理 + Range 透传」。
   CENC 加密 MP4（含 `senc` / `enca` box）服务端**不做逐样本 AES-CTR 解密**，仅透传原始字节流；
   客户端需配合 `/qishui/decrypt/spade` 取得的 AES key 自行解密。`crypto.py` 已提供
   spade_a 解密（精确移植自开源 soda-decrypt）与 CENC 单样本解密工具函数，但**未对接真实
   加密资源做端到端验证**。
3. **公告下发（v3.3.2 起已接通）**：后台可编辑公告，register/heartbeat 始终附带
   `announcement` / `announcement_enabled` / `announcement_updated_at`（含关闭态）。
   App 端 `BackendResponse` 已显式解析并落地到 `beans.remoteAnnouncement.*`，
   公告可在**启动弹窗（RootView）与首页横幅（DiscoverView）**展示；管理员关闭公告后
   App 会自动撤下横幅。需 App 版本 ≥ 3.3.2，旧版 App 不消费这些字段（不影响其它功能）。
4. **开发者接口默认弱鉴权**：为 fail-open，默认不强制白名单；可用 `DEVELOPER_USER_IDS` 收紧。
   管理后台独立用 `ADMIN_TOKEN`，两者互不依赖。
5. **静态页公开**：登录框需先加载，故 `/admin` 静态资源公开；仅数据接口受保护。
6. **单机 sqlite**：适合中小规模自用；无水平扩展、无缓存队列、无对象存储、附件无病毒扫描。
7. **SSL 由外部反代终止**：后端仅 HTTP，请务必不要把它直接暴露到公网 80/443。

---

## 10. 本地开发（不跑 Docker）

```bash
cd Server
python3 -m venv .venv && source .venv/bin/activate
pip install -r requirements.txt
export ADMIN_TOKEN=change-me
uvicorn app.main:app --host 0.0.0.0 --port 8080
```
