"""管理后台 JSON 接口 /beans/admin/*。

所有接口通过 X-Admin-Token 保护；静态页 /admin 本身公开（否则登录框无法加载），
但页面里的每个数据请求都必须带 token。绝不把鉴权扩展到 /beans/register 等 App 接口。
"""

from __future__ import annotations

import time

from fastapi import APIRouter, Depends, Header, Request

from . import __version__, db
from .config import (
    ADMIN_TOKEN,
    ADMIN_TOKEN_IS_DEFAULT,
    CONFIG_FILE,
    QISHUI_ENABLE_DECRYPT,
    QISHUI_REQUEST_TIMEOUT_MS,
    get_qishui_settings,
    has_qishui_credentials,
    save_runtime_config,
)

_STARTED_AT = time.time()


class AdminUnauthorized(Exception):
    """后台鉴权失败，由 main.py 统一转成 401 + {ok:false}。"""


async def require_admin(x_admin_token: str | None = Header(default=None, alias="X-Admin-Token")):
    if not x_admin_token or x_admin_token != ADMIN_TOKEN:
        raise AdminUnauthorized()


router = APIRouter(prefix="/beans/admin", dependencies=[Depends(require_admin)])


async def _json_body(request: Request) -> dict:
    try:
        data = await request.json()
        return data if isinstance(data, dict) else {}
    except Exception:
        return {}


def _to_bool(value, default: bool = False) -> bool:
    if value is None or value == "":
        return default
    if isinstance(value, bool):
        return value
    if isinstance(value, (int, float)):
        return bool(value)
    return str(value).strip().lower() not in ("0", "false", "no", "off", "null")


# ---------------------------------------------------------------------------
# 概览
# ---------------------------------------------------------------------------

@router.get("/overview")
async def overview():
    return {
        "ok": True,
        "stats": {
            "devices": db.count_devices(),
            "online": db.count_online_devices(),
            "feedback": db.count_feedback(),
            "download_granted": db.count_download_granted(),
            "replies": db.count_replies(),
        },
        "global_download_enabled": db.get_global_download(),
        "announcement": db.get_announcement(),
        "version": __version__,
        "server_time": db.utc_now(),
    }


# ---------------------------------------------------------------------------
# 设备
# ---------------------------------------------------------------------------

@router.get("/devices")
async def devices(q: str = ""):
    return {"ok": True, "devices": db.list_devices(q)}


@router.post("/device/block")
async def device_block(request: Request):
    body = await _json_body(request)
    user_id = str(body.get("user_id") or "").strip()
    if not user_id:
        return {"ok": False, "message": "invalid_user_id"}
    blocked = _to_bool(body.get("blocked"), default=False)
    db.set_device_blocked(user_id, blocked)
    return {"ok": True, "blocked": blocked}


# ---------------------------------------------------------------------------
# 反馈
# ---------------------------------------------------------------------------

@router.get("/feedback")
async def feedback_list():
    return {"ok": True, "feedback": db.list_feedback()}


@router.get("/feedback/{feedback_id}")
async def feedback_detail(feedback_id: str):
    row = db.get_feedback(feedback_id)
    if not row:
        return {"ok": False, "message": "not_found"}
    records = db.list_feedback()
    record = next((r for r in records if r["id"] == feedback_id), None)
    return {"ok": True, "feedback": record}


@router.post("/feedback/{feedback_id}/reply")
async def feedback_reply(feedback_id: str, request: Request):
    row = db.get_feedback(feedback_id)
    if not row:
        return {"ok": False, "message": "not_found"}
    body = await _json_body(request)
    text = str(body.get("text") or "").strip()
    if not text:
        return {"ok": False, "message": "missing_required_fields"}
    reply = db.insert_reply(feedback_id, text, user_id=str(row.get("user_id") or ""))
    return {"ok": True, "reply": reply}


@router.delete("/feedback/{feedback_id}")
async def feedback_delete(feedback_id: str):
    db.delete_feedback(feedback_id)
    return {"ok": True}


# ---------------------------------------------------------------------------
# 公告
# ---------------------------------------------------------------------------

@router.get("/announcement")
async def announcement_get():
    return {"ok": True, **db.get_announcement()}


@router.post("/announcement")
async def announcement_set(request: Request):
    body = await _json_body(request)
    saved = db.set_announcement(_to_bool(body.get("enabled"), default=False),
                                str(body.get("text") or ""))
    return {"ok": True, **saved}


# ---------------------------------------------------------------------------
# 下载授权
# ---------------------------------------------------------------------------

@router.get("/download")
async def download_get():
    return {
        "ok": True,
        "global_enabled": db.get_global_download(),
        "records": db.list_download_access(),
    }


@router.post("/download/global")
async def download_global(request: Request):
    body = await _json_body(request)
    enabled = _to_bool(body.get("enabled"), default=False)
    db.set_global_download(enabled)
    return {"ok": True, "enabled": enabled}


@router.post("/download/grant")
async def download_grant(request: Request):
    body = await _json_body(request)
    user_id = str(body.get("user_id") or "").strip()
    if not user_id:
        return {"ok": False, "message": "invalid_user_id"}
    enabled = _to_bool(body.get("enabled"), default=False)
    db.set_download_access(user_id, enabled)
    return {"ok": True, "enabled": enabled}


# ---------------------------------------------------------------------------
# 专属 ID
# ---------------------------------------------------------------------------

@router.get("/exclusive")
async def exclusive_get():
    return {"ok": True, "records": db.list_exclusive_access()}


@router.post("/exclusive/grant")
async def exclusive_grant(request: Request):
    body = await _json_body(request)
    user_id = str(body.get("user_id") or "").strip()
    assigned = str(body.get("assigned_public_user_id") or "").strip()
    if not user_id:
        return {"ok": False, "message": "invalid_user_id"}
    if assigned and (len(assigned) > 24 or any(ch.isspace() or ord(ch) < 32 for ch in assigned)):
        return {"ok": False, "message": "invalid_public_user_id"}
    enabled = _to_bool(body.get("enabled"), default=False)
    badge_style = str(body.get("badge_style") or "black_purple_gold")
    db.set_exclusive_access(user_id, enabled, badge_style, assigned)
    return {"ok": True}


# ---------------------------------------------------------------------------
# 汽水配置（运行时写入 data/config.json，覆盖环境变量，无需重启）
# ---------------------------------------------------------------------------

@router.get("/qishui/config")
async def qishui_config_get():
    return {
        "ok": True,
        "config": get_qishui_settings(),
        "source": "runtime" if CONFIG_FILE.exists() else "env",
        "configured": has_qishui_credentials(),
    }


@router.post("/qishui/config")
async def qishui_config_set(request: Request):
    body = await _json_body(request)
    save_runtime_config(body)
    return {"ok": True, "config": get_qishui_settings()}


# ---------------------------------------------------------------------------
# 接口自检
# ---------------------------------------------------------------------------

@router.get("/diagnostics")
async def diagnostics():
    try:
        db.fetch_one("SELECT 1 AS ok")
        db_ok = True
    except Exception:
        db_ok = False
    return {
        "ok": True,
        "version": __version__,
        "db_ok": db_ok,
        "tables": {
            "devices": db.count_devices(),
            "feedback": db.count_feedback(),
            "download_access": db.count_download_granted(),
            "replies": db.count_replies(),
        },
        "qishui_configured": has_qishui_credentials(),
        "qishui_decrypt_enabled": QISHUI_ENABLE_DECRYPT,
        "qishui_timeout_ms": QISHUI_REQUEST_TIMEOUT_MS,
        "admin_token_is_default": ADMIN_TOKEN_IS_DEFAULT,
        "uptime_seconds": int(time.time() - _STARTED_AT),
        "server_time": db.utc_now(),
        "endpoints": [
            {"path": "/beans/health", "label": "设备服务健康检查", "protected": False},
            {"path": "/qishui/health", "label": "汽水解析健康检查", "protected": False},
            {"path": "/beans/admin/overview", "label": "后台鉴权与统计", "protected": True},
            {"path": "/beans/announcement", "label": "公告读取", "protected": False},
            {"path": "/qishui/search/mixed?keywords=周杰伦&count=5", "label": "汽水搜索链路", "protected": False},
        ],
    }
