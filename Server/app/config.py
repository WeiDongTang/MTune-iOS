"""集中管理环境变量与运行时配置。

data/config.json 由管理后台「汽水配置」页写入，运行时优先于环境变量，
因此修改凭证无需重启进程。所有出站凭证只在服务端注入，绝不下发给 App。
"""

from __future__ import annotations

import json
import os
import threading
from pathlib import Path

# 容器内工作目录为 /app，数据落在 /app/data（由 docker-compose volume 持久化）
BASE_DIR = Path(__file__).resolve().parent.parent
DATA_DIR = Path(os.environ.get("MTUNE_DATA_DIR", str(BASE_DIR / "data"))).resolve()
DB_PATH = DATA_DIR / "mtune.db"
UPLOAD_DIR = DATA_DIR / "uploads"
CONFIG_FILE = DATA_DIR / "config.json"

# 启动即确保目录存在，避免首次写库/存附件失败
for _dir in (DATA_DIR, UPLOAD_DIR):
    _dir.mkdir(parents=True, exist_ok=True)

# 进程启动时固定的配置
ADMIN_TOKEN = os.environ.get("ADMIN_TOKEN", "change-me")
ADMIN_TOKEN_IS_DEFAULT = os.environ.get("ADMIN_TOKEN", "") == ""
QISHUI_REQUEST_TIMEOUT_MS = int(os.environ.get("QISHUI_REQUEST_TIMEOUT_MS", "9000") or "9000")
QISHUI_ENABLE_DECRYPT = (os.environ.get("QISHUI_ENABLE_DECRYPT", "true").strip().lower()
                         not in ("0", "false", "no", "off"))

# 允许在后台保存的汽水凭证字段
QISHUI_CONFIG_FIELDS = (
    "QISHUI_COOKIE",
    "QISHUI_X_HELIOS",
    "QISHUI_X_MEDUSA",
    "QISHUI_DEVICE_ID",
    "QISHUI_INSTALL_ID",
)

_runtime_lock = threading.RLock()
_runtime_config_cache: dict | None = None
_runtime_config_mtime: float = -1.0


def _load_runtime_config_unlocked() -> dict:
    """读取 data/config.json，按 mtime 做轻量缓存。"""
    global _runtime_config_cache, _runtime_config_mtime
    try:
        mtime = CONFIG_FILE.stat().st_mtime
    except OSError:
        mtime = -1.0
    if _runtime_config_cache is not None and mtime == _runtime_config_mtime:
        return _runtime_config_cache
    data: dict = {}
    if CONFIG_FILE.exists():
        try:
            with CONFIG_FILE.open("r", encoding="utf-8") as handle:
                parsed = json.load(handle)
            if isinstance(parsed, dict):
                data = {str(k): "" if v is None else str(v) for k, v in parsed.items()}
        except (OSError, ValueError):
            data = {}
    _runtime_config_cache = data
    _runtime_config_mtime = mtime
    return data


def get_runtime_config() -> dict:
    with _runtime_lock:
        return dict(_load_runtime_config_unlocked())


def save_runtime_config(cfg: dict) -> None:
    """把后台填写的凭证写入 data/config.json 并立即刷新缓存。"""
    global _runtime_config_cache, _runtime_config_mtime
    clean = {k: str(cfg.get(k, "") or "") for k in QISHUI_CONFIG_FIELDS}
    with _runtime_lock:
        with CONFIG_FILE.open("w", encoding="utf-8") as handle:
            json.dump(clean, handle, ensure_ascii=False, indent=2)
        _runtime_config_cache = clean
        try:
            _runtime_config_mtime = CONFIG_FILE.stat().st_mtime
        except OSError:
            _runtime_config_mtime = -1.0


def get_qishui_settings() -> dict:
    """运行时配置显式存在（含空串）时覆盖环境变量，否则回退环境变量。"""
    runtime = get_runtime_config()
    result: dict[str, str] = {}
    for key in QISHUI_CONFIG_FIELDS:
        if key in runtime:
            result[key] = runtime[key]
        else:
            result[key] = os.environ.get(key, "") or ""
    return result


def has_qishui_credentials() -> bool:
    """是否配置了任一凭证（用于决定是否尝试需要鉴权的 PC 接口）。"""
    settings = get_qishui_settings()
    return any(settings.get(k, "").strip() for k in
               ("QISHUI_COOKIE", "QISHUI_X_HELIOS", "QISHUI_X_MEDUSA"))


def developer_whitelist() -> set[str]:
    """可选开发者白名单，逗号分隔；为空表示不强制校验（默认 fail-open）。"""
    raw = os.environ.get("DEVELOPER_USER_IDS", "").strip()
    if not raw:
        return set()
    return {item.strip().lower() for item in raw.split(",") if item.strip()}
