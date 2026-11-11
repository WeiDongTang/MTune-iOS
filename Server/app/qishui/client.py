"""上游 httpx 客户端：SSRF 白名单、设备指纹、快速失败降级。

所有抓取都经过 is_url_safe 校验（HTTPS + 域名白名单），重定向逐跳校验，
响应体上限 50MB。任何异常都返回 None，由 routes.py 降级为内容为空的 code:0。
凭证只在服务端出站注入，App 永远不接触 cookie / x-helios / x-medusa。
"""

from __future__ import annotations

import json
import random
import time
from urllib.parse import urljoin, urlparse

import httpx

from ..config import QISHUI_REQUEST_TIMEOUT_MS, get_qishui_settings

MAX_RESPONSE_BYTES = 50 * 1024 * 1024

PC_HOST = "https://api.qishui.com"
APP_HOST = "https://beta-luna.douyin.com"
SHARE_HOST = "https://music.douyin.com"

PC_UA = "LunaPC/3.0.0(290101097)"
APP_UA = "Luna/19.1.0 Android"
WEB_UA = ("Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
          "(KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36")

_REDIRECT_CODES = (301, 302, 303, 307, 308)

# 仅允许字节系域名；host 必须等于后缀或其子域
_ALLOWED_SUFFIXES = (
    "douyin.com",
    "qishui.com",
    "douyinvod.com",
    "douyinpic.com",
    "bytedance.com",
    "bytedance.net",
    "bytecdn.cn",
    "snssdk.com",
    "byteimg.com",
)


def host_allowed(host: str | None) -> bool:
    normalized = (host or "").lower().strip(".")
    return any(normalized == suffix or normalized.endswith("." + suffix)
               for suffix in _ALLOWED_SUFFIXES)


def is_url_safe(url: str) -> bool:
    """强制 HTTPS + 域名白名单，防止 SSRF。"""
    try:
        parsed = urlparse(str(url or ""))
        hostname = parsed.hostname
    except (ValueError, TypeError):
        return False
    return parsed.scheme == "https" and bool(hostname) and host_allowed(hostname)


def _random_digits(length: int = 16) -> str:
    return "".join(random.choice("0123456789") for _ in range(length))


def _inject_credentials(headers: dict) -> dict:
    settings = get_qishui_settings()
    if settings.get("QISHUI_COOKIE"):
        headers["Cookie"] = settings["QISHUI_COOKIE"]
    if settings.get("QISHUI_X_HELIOS"):
        headers["X-Helios"] = settings["QISHUI_X_HELIOS"]
    if settings.get("QISHUI_X_MEDUSA"):
        headers["X-Medusa"] = settings["QISHUI_X_MEDUSA"]
    return headers


def pc_headers() -> dict:
    return _inject_credentials({
        "User-Agent": PC_UA,
        "Content-Type": "application/json; charset=utf-8",
        "Accept": "application/json",
    })


def app_headers() -> dict:
    return _inject_credentials({
        "User-Agent": APP_UA,
        "Content-Type": "application/json; charset=utf-8",
        "Accept": "application/json",
    })


def web_headers() -> dict:
    return {"User-Agent": WEB_UA, "Accept": "*/*"}


def pc_params(keyword: str = "", cursor: str = "", count: int | None = None) -> dict:
    """PC 接口固定设备指纹（纯本地构造，不依赖任何外部服务）。"""
    settings = get_qishui_settings()
    device_id = settings.get("QISHUI_DEVICE_ID", "").strip() or _random_digits(16)
    install_id = settings.get("QISHUI_INSTALL_ID", "").strip() or _random_digits(16)
    params = {
        "aid": "386088",
        "app_name": "luna_pc",
        "region": "cn",
        "geo_region": "cn",
        "os_region": "cn",
        "device_id": device_id,
        "iid": install_id,
        "version_name": "3.0.0",
        "version_code": "30000000",
        "channel": "official",
        "build_mode": "master",
        "ac": "wifi",
        "tz_name": "Asia/Shanghai",
        "device_platform": "windows",
        "device_type": "Windows",
        "os_version": "Windows 11",
        "fp": device_id,
        "search_id": "",
        "cursor": str(cursor or "0"),
    }
    if keyword:
        params["q"] = keyword
    if count:
        params["count"] = str(count)
        params["offset"] = str(cursor or "0")
    return params


def _timeout_seconds(timeout_ms: int | None) -> float:
    return max(1.0, (timeout_ms or QISHUI_REQUEST_TIMEOUT_MS) / 1000.0)


async def safe_get(url: str, *, params: dict | None = None,
                   headers: dict | None = None, timeout_ms: int | None = None) -> dict | list | None:
    """GET 一个 JSON 上游，失败返回 None。重定向逐跳做 SSRF 校验。"""
    if not is_url_safe(url):
        return None
    try:
        async with httpx.AsyncClient(timeout=_timeout_seconds(timeout_ms),
                                     follow_redirects=False) as client:
            current = url
            for _ in range(4):
                response = await client.get(current, params=params, headers=headers or {})
                if response.status_code in _REDIRECT_CODES:
                    location = response.headers.get("location")
                    if not location:
                        return None
                    next_url = urljoin(current, location)
                    if not is_url_safe(next_url):
                        return None
                    current = next_url
                    params = None  # 重定向后不再附带原 query
                    continue
                if response.status_code != 200:
                    return None
                content_length = response.headers.get("content-length")
                if content_length and content_length.isdigit() and int(content_length) > MAX_RESPONSE_BYTES:
                    return None
                content = response.content
                if len(content) > MAX_RESPONSE_BYTES:
                    return None
                parsed = json.loads(content.decode("utf-8", "replace"))
                return parsed if isinstance(parsed, (dict, list)) else None
        return None
    except Exception:
        return None


async def safe_get_text(url: str, *, params: dict | None = None,
                        headers: dict | None = None, timeout_ms: int | None = None) -> str | None:
    """GET 一个文本（分享页 HTML），失败返回 None。"""
    if not is_url_safe(url):
        return None
    try:
        async with httpx.AsyncClient(timeout=_timeout_seconds(timeout_ms),
                                     follow_redirects=False) as client:
            current = url
            for _ in range(4):
                response = await client.get(current, params=params, headers=headers or {})
                if response.status_code in _REDIRECT_CODES:
                    location = response.headers.get("location")
                    if not location:
                        return None
                    next_url = urljoin(current, location)
                    if not is_url_safe(next_url):
                        return None
                    current = next_url
                    params = None
                    continue
                if response.status_code != 200:
                    return None
                content = response.content
                if len(content) > MAX_RESPONSE_BYTES:
                    return None
                return content.decode("utf-8", "replace")
        return None
    except Exception:
        return None


def extract_router_data(html: str) -> dict:
    """解析分享页里的 window._ROUTER_DATA = {...};（用 JSONDecoder 支持嵌套）。"""
    marker = html.find("_ROUTER_DATA")
    if marker < 0:
        return {}
    brace = html.find("{", marker)
    if brace < 0:
        return {}
    try:
        obj, _ = json.JSONDecoder().raw_decode(html[brace:])
        return obj if isinstance(obj, dict) else {}
    except ValueError:
        return {}


def now_trace() -> str:
    return f"{int(time.time() * 1000):x}"
