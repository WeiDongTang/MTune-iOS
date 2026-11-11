"""汽水音乐 9+ 个解析接口。

统一信封：{"code":0,"message":"success","data":{...},"trace_id":"..."}；
data 必须是对象字典。任何上游失败都降级为「结构正确但内容为空」的
code:0 响应（App 会优雅显示空结果），绝不返回 code!=0 让 App 抛错。
"""

from __future__ import annotations

from typing import Any
from urllib.parse import quote, urljoin

import httpx
from fastapi import APIRouter, Request
from fastapi.responses import JSONResponse, StreamingResponse
from pydantic import BaseModel

from .. import __version__
from ..config import QISHUI_ENABLE_DECRYPT, has_qishui_credentials
from .client import (
    APP_HOST,
    MAX_RESPONSE_BYTES,
    PC_HOST,
    SHARE_HOST,
    _REDIRECT_CODES,
    app_headers,
    extract_router_data,
    is_url_safe,
    now_trace,
    pc_headers,
    pc_params,
    safe_get,
    safe_get_text,
    web_headers,
)
from .crypto import decode_spade_a
from .normalize import (
    find_audio_url,
    find_lrc,
    first_str,
    harvest,
    normalize_comment,
    normalize_playlist,
    normalize_track,
    paginate,
)

router = APIRouter(prefix="/qishui")


def envelope(data: dict, trace: str, message: str = "success") -> dict:
    if not isinstance(data, dict):
        data = {}
    return {"code": 0, "message": message, "data": data, "trace_id": trace}


def _clamp_count(raw: str, default: int, low: int = 1, high: int = 200) -> int:
    try:
        value = int(str(raw).strip())
    except (TypeError, ValueError):
        value = default
    return max(low, min(value, high))


def _offset(raw: str) -> int:
    try:
        return max(0, int(str(raw).strip()))
    except (TypeError, ValueError):
        return 0


def _deep_value(node: Any, keys: tuple[str, ...], depth: int = 0) -> Any:
    if depth > 8:
        return None
    if isinstance(node, dict):
        for key in keys:
            if key in node:
                return node[key]
        for value in node.values():
            found = _deep_value(value, keys, depth + 1)
            if found is not None:
                return found
    elif isinstance(node, list):
        for item in node:
            found = _deep_value(item, keys, depth + 1)
            if found is not None:
                return found
    return None


def _harvest_comments(payload: Any) -> list[dict]:
    result: list[dict] = []
    seen: set[str] = set()

    def walk(node: Any, depth: int) -> None:
        if depth > 9:
            return
        if isinstance(node, dict):
            content = first_str(node, ("content", "text", "comment_text"))
            if content:
                ident = first_str(node, ("id", "comment_id", "commentId")) or content[:24]
                if ident not in seen:
                    seen.add(ident)
                    result.append(node)
                return
            for value in node.values():
                if isinstance(value, (dict, list)):
                    walk(value, depth + 1)
        elif isinstance(node, list):
            for item in node:
                walk(item, depth + 1)

    walk(payload, 0)
    return result


def _as_tracks(raw_items: list[dict], limit: int) -> list[dict]:
    result = []
    for item in raw_items[:limit]:
        normalized = normalize_track(item)
        if normalized:
            result.append(normalized)
    return result


def _as_playlists(raw_items: list[dict], limit: int) -> list[dict]:
    result = []
    for item in raw_items[:limit]:
        normalized = normalize_playlist(item)
        if normalized:
            result.append(normalized)
    return result


async def _track_sources(track_id: str) -> tuple[str, Any]:
    """按优先级拿 (audio_url, 元数据 payload)：h5/seo_track → 分享页 → PC track_v2。

    h5/seo_track 免 cookie；分享页 _ROUTER_DATA 兜底；PC 接口仅在配置了凭证时尝试。
    """
    if not track_id:
        return "", None
    candidates: list[Any] = []

    payload = await safe_get(APP_HOST + "/luna/h5/seo_track",
                             params={"track_id": track_id}, headers=app_headers())
    if payload:
        candidates.append(payload)
        url = find_audio_url(payload)
        if url:
            return url, payload

    html = await safe_get_text(SHARE_HOST + "/qishui/share/track?track_id=" + quote(track_id),
                               headers=web_headers())
    if html:
        router_data = extract_router_data(html)
        candidates.append(router_data)
        url = find_audio_url(router_data)
        if url:
            return url, router_data

    if has_qishui_credentials():
        params = pc_params()
        params["track_id"] = track_id
        pc_payload = await safe_get(PC_HOST + "/luna/pc/track_v2",
                                    params=params, headers=pc_headers())
        if pc_payload:
            candidates.append(pc_payload)
            url = find_audio_url(pc_payload)
            if url:
                return url, pc_payload

    return "", (candidates[0] if candidates else None)


# ---------------------------------------------------------------------------
# 健康检查
# ---------------------------------------------------------------------------

@router.get("/health")
async def health():
    return envelope({"status": "ok", "version": __version__}, now_trace())


# ---------------------------------------------------------------------------
# 搜索
# ---------------------------------------------------------------------------

@router.get("/search/mixed")
async def search_mixed(keywords: str = "", count: str = "30",
                       cursor: str = "0", offset: str = "0"):
    trace = now_trace()
    limit = _clamp_count(count, 30, 1, 100)
    start = _offset(offset)
    data: dict = {"tracks": [], "playlists": [], "has_more": False,
                  "next_offset": start, "upstream": {}}
    if not keywords.strip():
        return envelope(data, trace)

    params = pc_params(keywords.strip(), cursor, limit)
    payload = await safe_get(PC_HOST + "/luna/pc/search/mixed",
                             params=params, headers=pc_headers())
    source = "pc/search/mixed"
    if not payload or not harvest(payload)[0]:
        fallback = await safe_get(PC_HOST + "/luna/pc/search/track",
                                  params=params, headers=pc_headers())
        if fallback:
            payload, source = fallback, "pc/search/track"

    if payload:
        tracks, playlists = harvest(payload)
        data["tracks"] = _as_tracks(tracks, limit)
        data["playlists"] = _as_playlists(playlists, limit)
        paging = paginate(payload, start, len(data["tracks"]))
        data["has_more"] = bool(paging["has_more"] and data["tracks"])
        data["next_offset"] = paging["next_offset"]
        data["upstream"] = {
            "source": source,
            "has_more": paging["has_more"],
            "next_cursor": paging["next_cursor"],
        }
    return envelope(data, trace)


@router.get("/search")
async def search(keywords: str = "", count: str = "30",
                 cursor: str = "0", offset: str = "0"):
    trace = now_trace()
    limit = _clamp_count(count, 30, 1, 100)
    data: dict = {"tracks": []}
    if not keywords.strip():
        return envelope(data, trace)
    params = pc_params(keywords.strip(), cursor, limit)
    payload = await safe_get(PC_HOST + "/luna/pc/search/track",
                             params=params, headers=pc_headers())
    if not payload:
        payload = await safe_get(PC_HOST + "/luna/pc/search/mixed",
                                 params=params, headers=pc_headers())
    if payload:
        tracks, _ = harvest(payload)
        data["tracks"] = _as_tracks(tracks, limit)
    return envelope(data, trace)


@router.get("/search/playlist")
async def search_playlist(keywords: str = "", count: str = "30"):
    trace = now_trace()
    limit = _clamp_count(count, 30, 1, 50)
    data: dict = {"playlists": []}
    if not keywords.strip():
        return envelope(data, trace)
    params = pc_params(keywords.strip(), "0", limit)
    payload = await safe_get(PC_HOST + "/luna/pc/search/playlist",
                             params=params, headers=pc_headers())
    playlists: list[dict] = []
    if payload:
        _, playlists = harvest(payload)
    if not playlists:
        mixed = await safe_get(PC_HOST + "/luna/pc/search/mixed",
                               params=params, headers=pc_headers())
        if mixed:
            _, playlists = harvest(mixed)
    data["playlists"] = _as_playlists(playlists, limit)
    return envelope(data, trace)


# ---------------------------------------------------------------------------
# 推荐 / 歌单详情
# ---------------------------------------------------------------------------

@router.get("/recommend/playlist")
async def recommend_playlist(count: str = "18"):
    trace = now_trace()
    limit = _clamp_count(count, 18, 1, 50)
    data: dict = {"playlists": [], "has_more": False, "next_cursor": "", "session_id": ""}
    payload = await safe_get(APP_HOST + "/luna/discover/mix",
                             params={"count": str(limit)}, headers=app_headers())
    if not payload:
        payload = await safe_get(PC_HOST + "/luna/pc/search/mixed",
                                 params=pc_params("", "0", limit), headers=pc_headers())
    if payload:
        tracks, playlists = harvest(payload)
        candidates = playlists or tracks
        data["playlists"] = _as_playlists(candidates, limit)
        paging = paginate(payload, 0, len(data["playlists"]))
        data["has_more"] = paging["has_more"]
        data["next_cursor"] = paging["next_cursor"]
        data["session_id"] = paging["session_id"]
    return envelope(data, trace)


@router.get("/playlist/detail")
async def playlist_detail(playlist_id: str = "", count: str = "100",
                          cursor: str = "", session_id: str = ""):
    trace = now_trace()
    limit = _clamp_count(count, 100, 1, 1000)
    data: dict = {"playlist": {}, "media_resources": [], "next_cursor": "",
                  "session_id": session_id}
    if not playlist_id.strip():
        return envelope(data, trace)
    params = {"playlist_id": playlist_id.strip(), "count": str(min(limit, 100))}
    if cursor:
        params["cursor"] = cursor
    if session_id:
        params["session_id"] = session_id
    payload = await safe_get(APP_HOST + "/luna/playlist/detail",
                             params=params, headers=app_headers())
    if payload:
        tracks, playlists = harvest(payload)
        data["media_resources"] = _as_tracks(tracks, limit)
        if playlists:
            data["playlist"] = normalize_playlist(playlists[0]) or {}
        paging = paginate(payload, 0, len(data["media_resources"]))
        data["next_cursor"] = paging["next_cursor"]
        if paging["session_id"]:
            data["session_id"] = paging["session_id"]
    return envelope(data, trace)


# ---------------------------------------------------------------------------
# 歌曲详情 / 播放地址 / 歌词 / 评论
# ---------------------------------------------------------------------------

@router.get("/song/detail")
async def song_detail(track_id: str = ""):
    trace = now_trace()
    tid = track_id.strip()
    data: dict = {"track_id": tid, "name": "", "artists": "", "album": "", "audio_url": ""}
    audio_url, meta = await _track_sources(tid)
    if audio_url:
        data["audio_url"] = audio_url
    if meta:
        tracks, _ = harvest(meta)
        if tracks:
            info = normalize_track(tracks[0]) or {}
            data["name"] = info.get("name", "")
            data["artists"] = info.get("artists_text", "")
            data["album"] = info.get("album_name", "")
    return envelope(data, trace)


@router.get("/audio/info")
async def audio_info(track_id: str = ""):
    trace = now_trace()
    tid = track_id.strip()
    url, _ = await _track_sources(tid)
    return envelope({"track_id": tid, "audio_url": url,
                     "has_audio_url": bool(url)}, trace)


@router.get("/lyric")
async def lyric(track_id: str = ""):
    trace = now_trace()
    tid = track_id.strip()
    data: dict = {"lrc": ""}
    if not tid:
        return envelope(data, trace)
    payload = await safe_get(APP_HOST + "/luna/media-player",
                             params={"track_id": tid}, headers=app_headers())
    if payload:
        data["lrc"] = find_lrc(payload)
    if not data["lrc"]:
        _, meta = await _track_sources(tid)
        if meta:
            data["lrc"] = find_lrc(meta)
    return envelope(data, trace)


@router.get("/comment")
async def comment(track_id: str = "", count: str = "30"):
    trace = now_trace()
    tid = track_id.strip()
    limit = _clamp_count(count, 30, 1, 50)
    data: dict = {"comments": [], "total": 0, "has_more": False}
    if not tid:
        return envelope(data, trace)
    payload = await safe_get(APP_HOST + "/luna/comments",
                             params={"track_id": tid, "count": str(limit)},
                             headers=app_headers())
    if payload:
        raws = _harvest_comments(payload)
        data["comments"] = [normalize_comment(raw, i) for i, raw in enumerate(raws[:limit])]
        try:
            total = int(_deep_value(payload, ("total", "comment_count", "count")) or 0)
        except (TypeError, ValueError):
            total = 0
        data["total"] = total or len(data["comments"])
        data["has_more"] = bool(_deep_value(payload, ("has_more", "hasMore", "has_next")))
    return envelope(data, trace)


# ---------------------------------------------------------------------------
# 解密辅助 / 音频代理
# ---------------------------------------------------------------------------

class SpadeRequest(BaseModel):
    spade_a: str = ""


@router.post("/decrypt/spade")
async def decrypt_spade(body: SpadeRequest):
    trace = now_trace()
    if not QISHUI_ENABLE_DECRYPT:
        return envelope({"hex_key": ""}, trace, message="decrypt_disabled")
    try:
        return envelope({"hex_key": decode_spade_a(body.spade_a)}, trace)
    except Exception as exc:  # 一律 code:0，绝不因工具接口让调用方抛错
        return envelope({"hex_key": ""}, trace, message=f"decode_failed: {exc}")


async def _probe_audio(url: str, rng: str | None) -> dict | None:
    """探测最终 URL 与响应头（逐跳校验重定向），供 StreamingResponse 使用。"""
    headers = dict(web_headers())
    if rng:
        headers["Range"] = rng
    try:
        async with httpx.AsyncClient(timeout=15, follow_redirects=False) as client:
            current = url
            for _ in range(4):
                if not is_url_safe(current):
                    return None
                async with client.stream("GET", current, headers=headers) as response:
                    if response.status_code in _REDIRECT_CODES:
                        location = response.headers.get("location")
                        if not location:
                            return None
                        next_url = urljoin(current, location)
                        if not is_url_safe(next_url):
                            return None
                        current = next_url
                        continue
                    if response.status_code >= 400:
                        return None
                    return {
                        "final_url": current,
                        "status": response.status_code,
                        "content_type": response.headers.get("content-type", "audio/mp4").split(";")[0],
                        "content_length": response.headers.get("content-length"),
                        "accept_ranges": response.headers.get("accept-ranges"),
                        "content_range": response.headers.get("content-range"),
                    }
        return None
    except Exception:
        return None


async def _stream_body(final_url: str, rng: str | None):
    """逐块代理上游音频；重定向逐跳校验，累计不超过 50MB。"""
    headers = dict(web_headers())
    if rng:
        headers["Range"] = rng
    try:
        async with httpx.AsyncClient(timeout=30, follow_redirects=False) as client:
            current = final_url
            for _ in range(4):
                if not is_url_safe(current):
                    return
                async with client.stream("GET", current, headers=headers) as response:
                    if response.status_code in _REDIRECT_CODES:
                        location = response.headers.get("location")
                        if not location:
                            return
                        next_url = urljoin(current, location)
                        if not is_url_safe(next_url):
                            return
                        current = next_url
                        continue
                    if response.status_code >= 400:
                        return
                    total = 0
                    async for chunk in response.aiter_bytes(65536):
                        total += len(chunk)
                        if total > MAX_RESPONSE_BYTES:
                            return
                        yield chunk
                    return
    except Exception:
        return


@router.get("/audio/stream")
async def audio_stream(track_id: str = "", request: Request = None):
    """未加密直链代理 + Range 透传。

    已知限制：CENC 加密 MP4（senc/enca）服务端不做逐样本解密，仅透传原始字节，
    客户端需配合 /qishui/decrypt/spade 取得的密钥自行解密（见 README）。
    """
    trace = now_trace()
    url, _ = await _track_sources(track_id.strip())
    if not url or not is_url_safe(url):
        return JSONResponse({"code": 0, "message": "no upstream audio",
                             "data": {}, "trace_id": trace})
    rng = request.headers.get("range") if request else None
    probe = await _probe_audio(url, rng)
    if not probe:
        return JSONResponse({"code": 0, "message": "upstream unreachable",
                             "data": {}, "trace_id": trace})
    response_headers = {}
    for key in ("content-range", "accept-ranges", "content-length"):
        if probe.get(key):
            response_headers[key] = probe[key]
    return StreamingResponse(
        _stream_body(probe["final_url"], rng),
        status_code=206 if probe["status"] == 206 else 200,
        media_type=probe["content_type"],
        headers=response_headers,
    )
