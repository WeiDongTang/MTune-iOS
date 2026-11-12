"""sqlite3 持久化层。

每次操作新建连接（WAL 模式 + 全局可重入锁），足够承载单进程低 QPS 的后台。
没有引入 SQLAlchemy/Redis 等重依赖。所有时间统一为 UTC 的 ISO8601（...Z）。
"""

from __future__ import annotations

import json
import sqlite3
import threading
import uuid
from datetime import datetime, timezone

from .config import DB_PATH, UPLOAD_DIR

_LOCK = threading.RLock()
_VALID_BADGE_STYLES = ("black_purple_gold", "classic_gold")

SCHEMA = """
CREATE TABLE IF NOT EXISTS devices (
  user_id               TEXT PRIMARY KEY,
  public_user_id        TEXT DEFAULT '',
  model                 TEXT DEFAULT '',
  device_name           TEXT DEFAULT '',
  system                TEXT DEFAULT '',
  system_name           TEXT DEFAULT '',
  system_version        TEXT DEFAULT '',
  app_version           TEXT DEFAULT '',
  app_build             TEXT DEFAULT '',
  listening_seconds     INTEGER DEFAULT 0,
  listening_play_count  INTEGER DEFAULT 0,
  blocked               INTEGER DEFAULT 0,
  last_seen_at          TEXT DEFAULT '',
  created_at            TEXT DEFAULT ''
);
CREATE TABLE IF NOT EXISTS feedback (
  id            TEXT PRIMARY KEY,
  user_id       TEXT DEFAULT '',
  phone_model   TEXT DEFAULT '',
  phone_system  TEXT DEFAULT '',
  problem       TEXT DEFAULT '',
  attachments   TEXT DEFAULT '[]',
  submitted_at  TEXT DEFAULT ''
);
CREATE INDEX IF NOT EXISTS idx_feedback_user ON feedback(user_id);
CREATE TABLE IF NOT EXISTS feedback_replies (
  id           TEXT PRIMARY KEY,
  feedback_id  TEXT DEFAULT '',
  user_id      TEXT DEFAULT '',
  text         TEXT DEFAULT '',
  attachments  TEXT DEFAULT '[]',
  sent_at      TEXT DEFAULT ''
);
CREATE INDEX IF NOT EXISTS idx_replies_fb ON feedback_replies(feedback_id);
CREATE INDEX IF NOT EXISTS idx_replies_user ON feedback_replies(user_id);
CREATE TABLE IF NOT EXISTS download_access (
  user_id     TEXT PRIMARY KEY,
  enabled     INTEGER DEFAULT 1,
  changed_at  TEXT DEFAULT ''
);
CREATE TABLE IF NOT EXISTS exclusive_access (
  user_id                 TEXT PRIMARY KEY,
  enabled                 INTEGER DEFAULT 0,
  badge_style             TEXT DEFAULT 'black_purple_gold',
  assigned_public_user_id TEXT DEFAULT '',
  changed_at              TEXT DEFAULT ''
);
CREATE TABLE IF NOT EXISTS global_settings (
  key         TEXT PRIMARY KEY,
  value       TEXT DEFAULT '',
  updated_at  TEXT DEFAULT ''
);
"""

_DEFAULT_SETTINGS = {
    # App 默认 downloadFeatureUnlocked=true；后端全局开关默认也必须为开，
    # 否则一次误配置就会把全体用户的下载锁死，违背 fail-open 要求。
    "download_global_enabled": "true",
    "announcement": json.dumps({"enabled": False, "text": "", "updated_at": ""},
                               ensure_ascii=False),
}


def _connect() -> sqlite3.Connection:
    conn = sqlite3.connect(str(DB_PATH), timeout=10, check_same_thread=False)
    conn.row_factory = sqlite3.Row
    conn.execute("PRAGMA journal_mode=WAL")
    conn.execute("PRAGMA busy_timeout=5000")
    return conn


def init_db() -> None:
    with _LOCK:
        conn = _connect()
        try:
            conn.executescript(SCHEMA)
            for key, value in _DEFAULT_SETTINGS.items():
                conn.execute(
                    "INSERT OR IGNORE INTO global_settings(key, value, updated_at) VALUES(?,?,?)",
                    (key, value, utc_now()),
                )
            conn.commit()
        finally:
            conn.close()


def fetch_all(sql: str, params: tuple = ()) -> list[dict]:
    with _LOCK:
        conn = _connect()
        try:
            return [dict(row) for row in conn.execute(sql, params).fetchall()]
        finally:
            conn.close()


def fetch_one(sql: str, params: tuple = ()) -> dict | None:
    with _LOCK:
        conn = _connect()
        try:
            row = conn.execute(sql, params).fetchone()
            return dict(row) if row else None
        finally:
            conn.close()


def exec_write(sql: str, params: tuple = ()) -> None:
    with _LOCK:
        conn = _connect()
        try:
            conn.execute(sql, params)
            conn.commit()
        finally:
            conn.close()


def utc_now() -> str:
    """ISO8601 with Z，Swift 的 ISO8601DateFormatter 可直接解析。"""
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def new_id(prefix: str) -> str:
    return f"{prefix}_{uuid.uuid4().hex}"


def _to_int(value) -> int:
    try:
        return int(str(value).strip())
    except (TypeError, ValueError):
        return 0


def _to_bool(value, default: bool = False) -> bool:
    if value is None or value == "":
        return default
    if isinstance(value, bool):
        return value
    if isinstance(value, (int, float)):
        return bool(value)
    return str(value).strip().lower() not in ("0", "false", "no", "off", "null")


def valid_badge_style(value) -> str:
    text = str(value or "").strip()
    return text if text in _VALID_BADGE_STYLES else "black_purple_gold"


# ---------------------------------------------------------------------------
# 设备
# ---------------------------------------------------------------------------

def upsert_device(payload: dict) -> None:
    """按 user_id upsert 设备；blocked 列不被上报覆盖，保留管理员设置。"""
    uid = str(payload.get("user_id") or "").strip()
    if not uid:
        return
    system = str(payload.get("system") or "")
    system_version = str(payload.get("system_version") or "")
    system_name = system.split(" ", 1)[0] if system else "iOS"
    now = utc_now()
    exec_write(
        """
        INSERT INTO devices(
          user_id, public_user_id, model, device_name, system, system_name,
          system_version, app_version, app_build, listening_seconds,
          listening_play_count, last_seen_at, created_at)
        VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)
        ON CONFLICT(user_id) DO UPDATE SET
          public_user_id=excluded.public_user_id,
          model=excluded.model,
          device_name=excluded.device_name,
          system=excluded.system,
          system_name=excluded.system_name,
          system_version=excluded.system_version,
          app_version=excluded.app_version,
          app_build=excluded.app_build,
          listening_seconds=excluded.listening_seconds,
          listening_play_count=excluded.listening_play_count,
          last_seen_at=excluded.last_seen_at
        """,
        (
            uid,
            str(payload.get("public_user_id") or ""),
            str(payload.get("model") or ""),
            str(payload.get("device_name") or ""),
            system,
            system_name,
            system_version,
            str(payload.get("app_version") or ""),
            str(payload.get("app_build") or ""),
            _to_int(payload.get("listening_seconds")),
            _to_int(payload.get("listening_play_count")),
            now,
            now,
        ),
    )


def get_device(user_id: str) -> dict | None:
    return fetch_one("SELECT * FROM devices WHERE user_id=?", (user_id,))


def _is_online(last_seen_at: str) -> bool:
    try:
        seen = datetime.strptime(str(last_seen_at), "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc)
        return (datetime.now(timezone.utc) - seen).total_seconds() <= 120
    except (ValueError, TypeError):
        return False


def _decorate_device(row: dict) -> dict:
    device = dict(row)
    uid = device["user_id"]
    access = fetch_one("SELECT enabled, changed_at FROM download_access WHERE user_id=?", (uid,))
    if access:
        device["download_access_enabled"] = bool(access["enabled"])
        device["download_access_changed_at"] = access["changed_at"] or ""
        device["download_unlocked"] = bool(access["enabled"])
    else:
        device["download_access_enabled"] = None
        device["download_access_changed_at"] = ""
        device["download_unlocked"] = get_global_download()
    exclusive = fetch_one("SELECT * FROM exclusive_access WHERE user_id=?", (uid,))
    device["exclusive_id"] = bool(exclusive["enabled"]) if exclusive else False
    device["exclusive_badge_style"] = valid_badge_style(exclusive["badge_style"]) if exclusive else "black_purple_gold"
    device["assigned_public_user_id"] = (exclusive["assigned_public_user_id"] if exclusive else "") or ""
    device["blocked"] = bool(device.get("blocked", 0))
    device["online"] = _is_online(device.get("last_seen_at"))
    return device


def list_devices(query: str = "") -> list[dict]:
    q = f"%{query.strip()}%" if query else "%"
    rows = fetch_all(
        """
        SELECT * FROM devices
        WHERE user_id LIKE ? OR public_user_id LIKE ? OR model LIKE ?
           OR device_name LIKE ? OR system_version LIKE ? OR app_version LIKE ?
        ORDER BY last_seen_at DESC
        """,
        (q, q, q, q, q, q),
    )
    return [_decorate_device(row) for row in rows]


def count_devices() -> int:
    row = fetch_one("SELECT COUNT(*) AS n FROM devices")
    return int(row["n"]) if row else 0


def count_online_devices() -> int:
    return sum(1 for d in list_devices() if d["online"])


def set_device_blocked(user_id: str, blocked: bool) -> None:
    if get_device(user_id) is None:
        # 允许管理员对尚未上报的设备预置拉黑，补一条最小记录
        exec_write(
            "INSERT OR IGNORE INTO devices(user_id, created_at) VALUES(?,?)",
            (user_id, utc_now()),
        )
    exec_write("UPDATE devices SET blocked=? WHERE user_id=?", (1 if blocked else 0, user_id))


# ---------------------------------------------------------------------------
# 全局设置 / 公告
# ---------------------------------------------------------------------------

def get_setting(key: str, default: str = "") -> str:
    row = fetch_one("SELECT value FROM global_settings WHERE key=?", (key,))
    return row["value"] if row else default


def set_setting(key: str, value: str) -> None:
    exec_write(
        """
        INSERT INTO global_settings(key, value, updated_at) VALUES(?,?,?)
        ON CONFLICT(key) DO UPDATE SET value=excluded.value, updated_at=excluded.updated_at
        """,
        (key, value, utc_now()),
    )


def get_global_download() -> bool:
    return _to_bool(get_setting("download_global_enabled", "true"), default=True)


def set_global_download(enabled: bool) -> None:
    set_setting("download_global_enabled", "true" if enabled else "false")


def get_announcement() -> dict:
    try:
        obj = json.loads(get_setting("announcement", "{}"))
        if not isinstance(obj, dict):
            obj = {}
    except (ValueError, TypeError):
        obj = {}
    return {
        "enabled": bool(obj.get("enabled", False)),
        "text": str(obj.get("text", "") or ""),
        "updated_at": str(obj.get("updated_at", "") or ""),
    }


def set_announcement(enabled: bool, text: str) -> dict:
    value = {
        "enabled": bool(enabled),
        "text": str(text or "")[:8000],
        "updated_at": utc_now(),
    }
    set_setting("announcement", json.dumps(value, ensure_ascii=False))
    return value


# ---------------------------------------------------------------------------
# 下载授权 / 专属 ID
# ---------------------------------------------------------------------------

def set_download_access(user_id: str, enabled: bool) -> None:
    if get_device(user_id) is None:
        exec_write("INSERT OR IGNORE INTO devices(user_id, created_at) VALUES(?,?)",
                   (user_id, utc_now()))
    exec_write(
        """
        INSERT INTO download_access(user_id, enabled, changed_at) VALUES(?,?,?)
        ON CONFLICT(user_id) DO UPDATE SET enabled=excluded.enabled, changed_at=excluded.changed_at
        """,
        (user_id, 1 if enabled else 0, utc_now()),
    )


def get_download_access(user_id: str) -> dict | None:
    return fetch_one("SELECT * FROM download_access WHERE user_id=?", (user_id,))


def count_download_granted() -> int:
    row = fetch_one("SELECT COUNT(*) AS n FROM download_access WHERE enabled=1")
    return int(row["n"]) if row else 0


def list_download_access() -> list[dict]:
    """返回 BeansDownloadAccessRecord 形状，字段一律齐全（Swift 非可选字段必需）。"""
    rows = fetch_all(
        """
        SELECT d.user_id, d.public_user_id, d.model AS device_model, d.device_name,
               d.system_name, d.system_version, d.app_version, d.app_build,
               d.last_seen_at, a.enabled, a.changed_at
        FROM download_access a LEFT JOIN devices d ON d.user_id=a.user_id
        ORDER BY a.changed_at DESC
        """
    )
    result = []
    for row in rows:
        result.append({
            "user_id": row["user_id"] or "",
            "public_user_id": row["public_user_id"] or "",
            "device_model": row["device_model"] or "",
            "device_name": row["device_name"] or "",
            "system_name": row["system_name"] or "",
            "system_version": row["system_version"] or "",
            "app_version": row["app_version"] or "",
            "app_build": row["app_build"] or "",
            "last_seen_at": row["last_seen_at"] or "",
            "enabled": bool(row["enabled"]),
            "changed_at": row["changed_at"] or "",
        })
    return result


def set_exclusive_access(user_id: str, enabled: bool, badge_style: str,
                         assigned_public_user_id: str) -> None:
    if get_device(user_id) is None:
        exec_write("INSERT OR IGNORE INTO devices(user_id, created_at) VALUES(?,?)",
                   (user_id, utc_now()))
    exec_write(
        """
        INSERT INTO exclusive_access(user_id, enabled, badge_style, assigned_public_user_id, changed_at)
        VALUES(?,?,?,?,?)
        ON CONFLICT(user_id) DO UPDATE SET
          enabled=excluded.enabled, badge_style=excluded.badge_style,
          assigned_public_user_id=excluded.assigned_public_user_id, changed_at=excluded.changed_at
        """,
        (user_id, 1 if enabled else 0, valid_badge_style(badge_style),
         str(assigned_public_user_id or ""), utc_now()),
    )
    # 专属 ID 就是展示 ID：同步回显，保证 status/register 返回一致
    if enabled and assigned_public_user_id:
        exec_write("UPDATE devices SET public_user_id=? WHERE user_id=?",
                   (assigned_public_user_id, user_id))


def get_exclusive_access(user_id: str) -> dict | None:
    return fetch_one("SELECT * FROM exclusive_access WHERE user_id=?", (user_id,))


def exclusive_record(user_id: str) -> dict:
    """构造 BeansExclusiveAccessRecord（所有非可选字段都给值）。"""
    device = get_device(user_id) or {}
    access = get_exclusive_access(user_id)
    record = {
        "user_id": user_id,
        "public_user_id": (device.get("public_user_id") or "") or "",
        "device_model": device.get("model") or "",
        "device_name": device.get("device_name") or "",
        "system_name": device.get("system_name") or "",
        "system_version": device.get("system_version") or "",
        "app_version": device.get("app_version") or "",
        "app_build": device.get("app_build") or "",
        "last_seen_at": device.get("last_seen_at") or "",
        "enabled": bool(access["enabled"]) if access else False,
        "changed_at": (access["changed_at"] if access else "") or "",
    }
    # 仅在启用时下发样式：客户端 serverConfirmsExclusiveAccess 在
    # badgeStyle==nil 时直接通过，取消专属 ID 不会被样式不一致卡住。
    if access and access["enabled"]:
        record["exclusive_badge_style"] = valid_badge_style(access["badge_style"])
    return record


def list_exclusive_access() -> list[dict]:
    rows = fetch_all("SELECT user_id FROM exclusive_access ORDER BY changed_at DESC")
    return [exclusive_record(row["user_id"]) for row in rows]


# ---------------------------------------------------------------------------
# 反馈 / 回复
# ---------------------------------------------------------------------------

def insert_feedback(feedback_id: str, user_id: str, phone_model: str,
                    phone_system: str, problem: str, attachments: list[dict],
                    submitted_at: str) -> None:
    exec_write(
        "INSERT INTO feedback(id,user_id,phone_model,phone_system,problem,attachments,submitted_at) "
        "VALUES(?,?,?,?,?,?,?)",
        (feedback_id, user_id, phone_model, phone_system, problem,
         json.dumps(attachments, ensure_ascii=False), submitted_at),
    )


def _feedback_record(row: dict) -> dict:
    try:
        attachments = json.loads(row.get("attachments") or "[]")
        if not isinstance(attachments, list):
            attachments = []
    except (ValueError, TypeError):
        attachments = []
    replies = fetch_all(
        "SELECT id, feedback_id, text, attachments, sent_at FROM feedback_replies "
        "WHERE feedback_id=? ORDER BY sent_at ASC",
        (row["id"],),
    )
    reply_list = []
    for reply in replies:
        try:
            reply_attachments = json.loads(reply.get("attachments") or "[]")
            if not isinstance(reply_attachments, list):
                reply_attachments = []
        except (ValueError, TypeError):
            reply_attachments = []
        reply_list.append({
            "id": reply["id"],
            "feedback_id": reply["feedback_id"] or row["id"],
            "text": reply["text"] or "",
            "attachments": reply_attachments,
            "sent_at": reply["sent_at"] or "",
        })
    # FeedbackServerRecord 期望 attachments 是 [FeedbackRemoteAttachment] 对象数组
    return {
        "id": row["id"],
        "submitted_at": row.get("submitted_at") or "",
        "problem": row.get("problem") or "",
        "attachments": attachments,
        "attachment_count": len(attachments),
        "replies": reply_list,
        "user_id": row.get("user_id") or "",
        "public_user_id": row.get("public_user_id") or "",
        "phone_model": row.get("phone_model") or "",
        "phone_system": row.get("phone_system") or "",
    }


def list_feedback(user_id: str | None = None, limit: int = 500) -> list[dict]:
    if user_id:
        rows = fetch_all(
            "SELECT f.*, d.public_user_id FROM feedback f "
            "LEFT JOIN devices d ON d.user_id=f.user_id "
            "WHERE f.user_id=? ORDER BY f.submitted_at DESC LIMIT ?",
            (user_id, limit),
        )
    else:
        rows = fetch_all(
            "SELECT f.*, d.public_user_id FROM feedback f "
            "LEFT JOIN devices d ON d.user_id=f.user_id "
            "ORDER BY f.submitted_at DESC LIMIT ?",
            (limit,),
        )
    return [_feedback_record(row) for row in rows]


def get_feedback(feedback_id: str) -> dict | None:
    row = fetch_one("SELECT * FROM feedback WHERE id=?", (feedback_id,))
    return dict(row) if row else None


def delete_feedback(feedback_id: str, user_id: str | None = None) -> bool:
    """user_id 非空时校验归属，防止越权删除他人的工单。"""
    if user_id:
        row = fetch_one("SELECT user_id FROM feedback WHERE id=?", (feedback_id,))
        if not row or row["user_id"] != user_id:
            return False
    exec_write("DELETE FROM feedback WHERE id=?", (feedback_id,))
    exec_write("DELETE FROM feedback_replies WHERE feedback_id=?", (feedback_id,))
    # 清理附件目录
    import shutil
    shutil.rmtree(UPLOAD_DIR / feedback_id, ignore_errors=True)
    return True


def count_feedback() -> int:
    row = fetch_one("SELECT COUNT(*) AS n FROM feedback")
    return int(row["n"]) if row else 0


def insert_reply(feedback_id: str, text: str, user_id: str = "") -> dict:
    reply = {
        "id": new_id("rp"),
        "feedback_id": feedback_id,
        "text": str(text or ""),
        "attachments": [],
        "sent_at": utc_now(),
    }
    exec_write(
        "INSERT INTO feedback_replies(id,feedback_id,user_id,text,attachments,sent_at) "
        "VALUES(?,?,?,?,?,?)",
        (reply["id"], feedback_id, user_id, reply["text"], "[]", reply["sent_at"]),
    )
    return reply


def count_replies() -> int:
    row = fetch_one("SELECT COUNT(*) AS n FROM feedback_replies")
    return int(row["n"]) if row else 0


def list_replies_for_user(user_id: str) -> list[dict]:
    """组装心跳回包里的 feedback_replies（FeedbackReply 结构）。"""
    rows = fetch_all(
        "SELECT id, feedback_id, text, attachments, sent_at FROM feedback_replies "
        "WHERE user_id=? OR feedback_id IN (SELECT id FROM feedback WHERE user_id=?) "
        "ORDER BY sent_at ASC",
        (user_id, user_id),
    )
    result = []
    for row in rows:
        try:
            attachments = json.loads(row.get("attachments") or "[]")
            if not isinstance(attachments, list):
                attachments = []
        except (ValueError, TypeError):
            attachments = []
        result.append({
            "id": row["id"],
            "feedback_id": row["feedback_id"] or "",
            "text": row["text"] or "",
            "attachments": attachments,
            "sent_at": row["sent_at"] or "",
        })
    return result


# ---------------------------------------------------------------------------
# 组装 App 的 BackendResponse 下发状态
# ---------------------------------------------------------------------------

def build_backend_response(user_id: str, *, include_replies: bool = True) -> dict:
    """register/heartbeat/feedback/grant-* 共用的云控状态。

    安全默认：blocked=false、download_unlocked=true、download_global_enabled=true。
    只有当管理员在后台显式设置（拉黑 / 取消授权 / 关全局）时才下发相反值。
    """
    device = get_device(user_id) or {}
    access = get_download_access(user_id)
    if access is not None:
        download_unlocked = bool(access["enabled"])
    else:
        download_unlocked = get_global_download()

    response: dict = {
        "ok": True,
        "message": "ok",
        "blocked": bool(device.get("blocked", 0)),
        "download_unlocked": download_unlocked,
        "download_global_enabled": get_global_download(),
    }
    public_id = str(device.get("public_user_id") or "")
    if public_id:
        response["public_user_id"] = public_id

    # exclusive_id 必须每次都下发（含 false），否则 App 不会撤销本地专属徽章
    exclusive = get_exclusive_access(user_id)
    response["exclusive_id"] = bool(exclusive["enabled"]) if exclusive else False
    if exclusive and exclusive["enabled"]:
        # 必须是枚举合法值，否则 Swift 解码整个 BackendResponse 会失败
        response["exclusive_badge_style"] = valid_badge_style(exclusive["badge_style"])
        assigned = str(exclusive.get("assigned_public_user_id") or "")
        if assigned:
            response["public_user_id"] = assigned

    # 公告：始终下发（含「已关闭」状态），App 才能感知管理员关闭公告并清除本地横幅。
    # 三个字段均为契约字段，App 的 BackendResponse 会显式解析。fail-open 兜底响应
    # （见 main.py _FailOpenMiddleware）不含这些字段，App 会保持本地公告现状，
    # 因此后端异常时既不会误弹、也不会误清，不影响 App 正常使用。
    announcement = get_announcement()
    response["announcement"] = announcement["text"] if announcement["enabled"] else ""
    response["announcement_enabled"] = announcement["enabled"]
    response["announcement_updated_at"] = announcement["updated_at"]

    if include_replies:
        response["feedback_replies"] = list_replies_for_user(user_id)
    return response
