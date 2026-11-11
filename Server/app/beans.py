"""App 主契约 /beans/*（逐行核对 DeviceReporter.swift 实现）。

铁律：
- 成功一律 ok:true（App 的 applyServerState 只在 ok==true 时落地云控状态）；
- 默认 blocked=false / download_unlocked=true / download_global_enabled=true，
  绝不因后端异常误把用户「拉黑」或「锁下载」，除非管理员在后台显式设置；
- 任何异常都不向 App 抛 500，失败返回 2xx + ok:false + message（错误码可被客户端本地化）；
- 响应字段严格使用 DeviceReporter 的 CodingKeys（snake_case）。
"""

from __future__ import annotations

import mimetypes
import os
import re
import secrets
from pathlib import Path

from fastapi import APIRouter, Request
from starlette.datastructures import UploadFile

from . import __version__
from .config import UPLOAD_DIR, developer_whitelist
from . import db

router = APIRouter(prefix="/beans")

MAX_ATTACHMENT_BYTES = 50 * 1024 * 1024
MAX_ATTACHMENTS = 4
_TARGET_ID_RE = re.compile(r"^[a-f0-9-]{16,80}$")
_EXT_RE = re.compile(r"[^a-z0-9.]")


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


def _developer_ok(developer_user_id: str) -> bool:
    """可选开发者白名单；未配置时不强制（默认 fail-open），配置后独立校验。"""
    whitelist = developer_whitelist()
    if not whitelist:
        return True
    return (developer_user_id or "").strip().lower() in whitelist


def _denied(extra: dict | None = None) -> dict:
    result = {"ok": False, "message": "developer_unauthorized"}
    if extra:
        result.update(extra)
    return result


# ---------------------------------------------------------------------------
# 健康检查
# ---------------------------------------------------------------------------

@router.get("/health")
async def health():
    return {"ok": True, "status": "ok", "version": __version__}


# ---------------------------------------------------------------------------
# 设备注册 / 心跳（云控状态主入口）
# ---------------------------------------------------------------------------

async def _report(request: Request) -> dict:
    payload = await _json_body(request)
    user_id = str(payload.get("user_id") or "").strip()
    if not user_id:
        # 缺设备码时仍返回 ok:true 的中性状态，绝不返回会被误读为封禁的字段
        return {"ok": True, "message": "ok", "blocked": False,
                "download_unlocked": True, "download_global_enabled": db.get_global_download()}
    db.upsert_device(payload)
    return db.build_backend_response(user_id)


@router.post("/register")
async def register(request: Request):
    return await _report(request)


@router.post("/heartbeat")
async def heartbeat(request: Request):
    # register 失败时客户端会兜底 POST 到同一路径，行为一致
    return await _report(request)


# ---------------------------------------------------------------------------
# 反馈（multipart/form-data，字段名 attachments[]）
# ---------------------------------------------------------------------------

@router.post("/feedback")
async def submit_feedback(request: Request):
    try:
        form = await request.form()
    except Exception:
        return {"ok": False, "message": "missing_required_fields"}

    fields: dict[str, str] = {}
    uploads: list[UploadFile] = []
    for key, value in form.multi_items():
        if isinstance(value, UploadFile):
            uploads.append(value)
        else:
            fields[key] = str(value)

    user_id = (fields.get("user_id") or "").strip()
    phone_model = (fields.get("phone_model") or "").strip()
    phone_system = (fields.get("phone_system") or "").strip()
    problem = (fields.get("problem") or "").strip()
    if not (user_id and phone_model and phone_system and problem):
        return {"ok": False, "message": "missing_required_fields"}
    if len(uploads) > MAX_ATTACHMENTS:
        return {"ok": False, "message": "too_many_attachments"}

    feedback_id = db.new_id("fb")
    dest_dir = UPLOAD_DIR / feedback_id
    dest_dir.mkdir(parents=True, exist_ok=True)
    attachments: list[dict] = []

    try:
        for index, upload in enumerate(uploads[:MAX_ATTACHMENTS]):
            original = os.path.basename((upload.filename or f"attachment-{index}").replace("\\", "/"))
            suffix = Path(original).suffix.lower()
            suffix = _EXT_RE.sub("", suffix)[:10] or ".bin"
            stored = f"att{index}_{secrets.token_hex(6)}{suffix}"
            target = dest_dir / stored
            size = 0
            with target.open("wb") as handle:
                while True:
                    chunk = await upload.read(1024 * 1024)
                    if not chunk:
                        break
                    size += len(chunk)
                    if size > MAX_ATTACHMENT_BYTES:
                        raise ValueError("attachment_too_large")
                    handle.write(chunk)
            mime = (upload.content_type
                    or mimetypes.guess_type(original)[0]
                    or "application/octet-stream")
            attachments.append({
                "name": stored,
                "original_name": original,
                "mime_type": mime,
                "size": size,
                "url": f"/beans/uploads/{feedback_id}/{stored}",
            })
    except ValueError:
        import shutil
        shutil.rmtree(dest_dir, ignore_errors=True)
        return {"ok": False, "message": "attachment_too_large"}
    except Exception:
        import shutil
        shutil.rmtree(dest_dir, ignore_errors=True)
        return {"ok": False, "message": "attachment_upload_failed"}

    submitted_at = db.utc_now()
    try:
        db.upsert_device(fields)
        db.insert_feedback(feedback_id, user_id, phone_model, phone_system,
                           problem, attachments, submitted_at)
    except Exception:
        return {"ok": False, "message": "server_error"}

    response = db.build_backend_response(user_id, include_replies=False)
    response["feedback_id"] = feedback_id
    response["submitted_at"] = submitted_at
    # 提交反馈默认解锁下载（沿用原项目产品逻辑）；仅当管理员显式锁定该设备时保持 false
    access = db.get_download_access(user_id)
    if access is None or bool(access["enabled"]):
        response["download_unlocked"] = True
    return response


@router.get("/feedback/mine")
async def feedback_mine(request: Request):
    user_id = (request.query_params.get("user_id") or "").strip()
    records = db.list_feedback(user_id) if user_id else []
    return {"ok": True, "feedback": records}


@router.delete("/feedback/mine/{feedback_id}")
async def delete_my_feedback(feedback_id: str, request: Request):
    # App 改名为 MTune 后统一使用 X-MTune-User-ID；通用 header 名作稳健回退。
    header_user = (request.headers.get("X-MTune-User-ID")
                   or request.headers.get("X-Beans-User-ID")
                   or "").strip()
    body = await _json_body(request)
    body_user = str(body.get("user_id") or "").strip()
    user_id = header_user or body_user
    if not user_id:
        return {"ok": False, "message": "invalid_user_id"}
    # 幂等：记录不存在或越权时不删除，但也不向 App 报错
    db.delete_feedback(feedback_id, user_id)
    return {"ok": True}


# ---------------------------------------------------------------------------
# 面向普通用户的公告（源码无此路径，作为稳健增强提供）
# ---------------------------------------------------------------------------

@router.get("/announcement")
async def public_announcement():
    announcement = db.get_announcement()
    return {
        "ok": True,
        "announcement": announcement["text"] if announcement["enabled"] else "",
        "announcement_enabled": announcement["enabled"],
        "updated_at": announcement["updated_at"],
    }


# ---------------------------------------------------------------------------
# 开发者：公告（源码从「顶层」读 announcement / announcement_enabled / updated_at）
# ---------------------------------------------------------------------------

def _announcement_response(announcement: dict, ok: bool = True, message: str = "ok") -> dict:
    return {
        "ok": ok,
        "message": message,
        "announcement": announcement["text"],
        "announcement_enabled": announcement["enabled"],
        "updated_at": announcement["updated_at"],
    }


@router.get("/developer/announcement")
async def get_developer_announcement(request: Request):
    if not _developer_ok(request.query_params.get("developer_user_id", "")):
        return _announcement_response({"text": "", "enabled": False, "updated_at": ""},
                                      ok=False, message="developer_unauthorized")
    return _announcement_response(db.get_announcement())


@router.post("/developer/announcement")
async def update_developer_announcement(request: Request):
    body = await _json_body(request)
    if not _developer_ok(str(body.get("developer_user_id") or "")):
        return _denied({"announcement": "", "announcement_enabled": False, "updated_at": ""})
    enabled = _to_bool(body.get("announcement_enabled"), default=False)
    text = str(body.get("announcement") or "")[:8000]
    return _announcement_response(db.set_announcement(enabled, text))


# ---------------------------------------------------------------------------
# 开发者：全局下载开关（源码路径 download-global；兼容别名 global-download）
# ---------------------------------------------------------------------------

def _global_response(ok: bool = True, message: str = "ok") -> dict:
    return {"ok": ok, "message": message, "download_global_enabled": db.get_global_download()}


@router.get("/developer/download-global")
@router.get("/developer/global-download")
async def get_download_global(request: Request):
    if not _developer_ok(request.query_params.get("developer_user_id", "")):
        return _global_response(ok=False, message="developer_unauthorized")
    return _global_response()


@router.post("/developer/download-global")
@router.post("/developer/global-download")
async def set_download_global(request: Request):
    body = await _json_body(request)
    if not _developer_ok(str(body.get("developer_user_id") or "")):
        return _global_response(ok=False, message="developer_unauthorized")
    db.set_global_download(_to_bool(body.get("enabled"), default=False))
    return _global_response()


# ---------------------------------------------------------------------------
# 开发者：单设备下载授权
# ---------------------------------------------------------------------------

@router.post("/developer/grant-download")
async def grant_download(request: Request):
    body = await _json_body(request)
    if not _developer_ok(str(body.get("developer_user_id") or "")):
        return _denied()
    target = str(body.get("target_user_id") or "").strip().lower()
    if not _TARGET_ID_RE.match(target):
        return {"ok": False, "message": "invalid_user_id"}
    enabled = _to_bool(body.get("download_unlocked"), default=False)
    db.set_download_access(target, enabled)
    # 响应描述「目标设备」的状态；serverConfirmsDownloadAccess 会轮询 download-access 复核
    return db.build_backend_response(target, include_replies=False)


@router.get("/developer/download-access")
async def download_access(request: Request):
    if not _developer_ok(request.query_params.get("developer_user_id", "")):
        return _denied({"records": []})
    return {"ok": True, "records": db.list_download_access()}


# ---------------------------------------------------------------------------
# 开发者：专属 ID（源码路径 grant-exclusive-id；兼容别名）
# ---------------------------------------------------------------------------

@router.post("/developer/grant-exclusive-id")
@router.post("/developer/grant-exclusive")
@router.post("/developer/exclusive-id")
async def grant_exclusive_id(request: Request):
    body = await _json_body(request)
    if not _developer_ok(str(body.get("developer_user_id") or "")):
        return _denied()
    target = str(body.get("target_user_id") or "").strip().lower()
    assigned = str(body.get("assigned_public_user_id") or "").strip()
    if not _TARGET_ID_RE.match(target):
        return {"ok": False, "message": "invalid_user_id"}
    # isValidPublicID：≤24 字符、不含空白/控制字符
    if assigned and (len(assigned) > 24 or any(ch.isspace() or ord(ch) < 32 for ch in assigned)):
        return {"ok": False, "message": "invalid_public_user_id"}
    enabled = _to_bool(body.get("exclusive_id"), default=False)
    badge_style = str(body.get("exclusive_badge_style") or "black_purple_gold")
    db.set_exclusive_access(target, enabled, badge_style, assigned)
    response = db.build_backend_response(target, include_replies=False)
    # 客户端校验「响应 public_user_id == 请求的 assigned_public_user_id」，必须原样回显
    if assigned:
        response["public_user_id"] = assigned
    return response


@router.get("/developer/exclusive-access")
@router.get("/developer/exclusive-id")
async def exclusive_access(request: Request):
    if not _developer_ok(request.query_params.get("developer_user_id", "")):
        return _denied({"records": []})
    return {"ok": True, "records": db.list_exclusive_access()}


@router.get("/developer/exclusive-access/status")
async def exclusive_access_status(request: Request):
    if not _developer_ok(request.query_params.get("developer_user_id", "")):
        return _denied({"record": None})
    target = (request.query_params.get("target_user_id")
              or request.query_params.get("target_public_user_id") or "").strip().lower()
    record = db.exclusive_record(target) if target else None
    return {"ok": True, "record": record}
