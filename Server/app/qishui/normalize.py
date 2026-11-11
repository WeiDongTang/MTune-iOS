"""把上游任意嵌套结构归一化为 App 契约需要的数据形状。

上游响应因客户端版本 / 凭证而异，这里做「尽力提取」：
- harvest 递归收集候选 track / playlist（保留 raw 原样）；
- normalize_track / normalize_playlist 补上扁平字段，确保 Swift 的
  makeSong / makePlaylist 至少能解析出 id、名称、封面、歌手；
- 封面支持 {uri, urls|url_list, template_prefix} 拼接与 //host 补协议；
- 所有 ID 一律输出字符串，19 位 track_id 绝不转成整数。
"""

from __future__ import annotations

import re
from typing import Any

from .client import is_url_safe

_COVER_KEYS = ("url_cover", "cover_url", "coverURL", "urlCover", "cover_uri",
               "cover", "pic_url", "picUrl", "artwork")
_MEDIA_KEYS = ("main_url", "play_url", "audio_url", "backup_url", "download_url",
               "play_addr", "url_list", "url")


def _fix_scheme(value: str) -> str:
    text = value.strip()
    if text.startswith("//"):
        return "https:" + text
    return text


def first_str(obj: Any, keys) -> str:
    if not isinstance(obj, dict):
        return ""
    for key in keys:
        value = obj.get(key)
        if isinstance(value, str) and value.strip():
            return value.strip()
        if isinstance(value, bool):
            continue
        if isinstance(value, (int, float)):
            return str(int(value)) if float(value).is_integer() else str(value)
    return ""


def _num(value: Any) -> int:
    if isinstance(value, bool):
        return 0
    if isinstance(value, (int, float)):
        return int(value)
    if isinstance(value, str):
        try:
            return int(float(value.strip()))
        except (ValueError, TypeError):
            return 0
    return 0


def _to_bool(value: Any) -> bool:
    if isinstance(value, bool):
        return value
    if isinstance(value, (int, float)):
        return bool(value)
    if isinstance(value, str):
        return value.strip().lower() in ("1", "true", "yes", "on")
    return False


def find_url(value: Any, depth: int = 0) -> str:
    """递归找第一个可用 http(s) URL；支持 uri+urls+template_prefix 拼接。"""
    if depth > 8:
        return ""
    if isinstance(value, str):
        text = _fix_scheme(value)
        return text if text.startswith("http://") or text.startswith("https://") else ""
    if isinstance(value, list):
        for item in value:
            found = find_url(item, depth + 1)
            if found:
                return found
        return ""
    if not isinstance(value, dict):
        return ""
    for key in ("url", "main_url", "play_url", "audio_url", "backup_url",
                "cover_url", "url_cover", "pic_url", "href"):
        found = find_url(value.get(key), depth + 1)
        if found:
            return found
    uri = value.get("uri")
    base_raw = value.get("urls") or value.get("url_list")
    if isinstance(uri, str) and uri.strip() and base_raw is not None:
        base = find_url(base_raw, depth + 1)
        if base:
            url = base.rstrip("/") + "/" + uri.strip().lstrip("/")
            template = value.get("template_prefix")
            if isinstance(template, str) and template.strip() and "~tplv-" not in uri:
                url += f"~{template.strip()}-crop-center:720:720.jpg"
            return url
    for key in ("urls", "url_list", "cover_urls", "origin_url_list"):
        found = find_url(value.get(key), depth + 1)
        if found:
            return found
    for nested in value.values():
        found = find_url(nested, depth + 1)
        if found:
            return found
    return ""


def _id_of(item: dict) -> str:
    return first_str(item, ("id", "track_id", "playlist_id", "mix_id", "song_id", "songId"))


def _name_of(item: dict) -> str:
    return first_str(item, ("name", "title", "track_name", "trackName", "mix_name", "song_name"))


def harvest(payload: Any) -> tuple[list[dict], list[dict]]:
    """从任意嵌套结构里收集 track / playlist 候选（去重、保留原始 dict）。"""
    tracks: list[dict] = []
    playlists: list[dict] = []
    seen: set[tuple[str, str]] = set()

    def walk(node: Any, hint: str, depth: int) -> None:
        if depth > 9:
            return
        if isinstance(node, dict):
            ident = _id_of(node)
            name = _name_of(node)
            if ident and name:
                key = (ident, name)
                if key not in seen:
                    seen.add(key)
                    is_playlist_hint = any(word in hint for word in ("playlist", "mix", "album", "collection"))
                    is_track_hint = any(word in hint for word in ("track", "song", "media", "resource"))
                    if is_playlist_hint and not is_track_hint:
                        playlists.append(node)
                    else:
                        tracks.append(node)
                return  # 已识别为条目，不再深入其嵌套（避免 album 被误收）
            for key, value in node.items():
                if isinstance(value, (dict, list)):
                    walk(value, (hint + " " + str(key)).lower(), depth + 1)
        elif isinstance(node, list):
            for item in node:
                walk(item, hint, depth + 1)

    walk(payload, "", 0)
    return tracks, playlists


def paginate(payload: Any, offset: int = 0, received: int = 0) -> dict:
    """从任意结构里提取分页信息，缺失时给出不破坏客户端循环的保守值。"""
    has_more: bool | None = None
    next_cursor = ""
    session_id = ""

    def walk(node: Any, depth: int) -> None:
        nonlocal has_more, next_cursor, session_id
        if depth > 8:
            return
        if isinstance(node, dict):
            if has_more is None:
                for key in ("has_more", "hasMore", "has_next", "hasNext"):
                    if key in node:
                        has_more = _to_bool(node[key])
                        break
            if not next_cursor:
                for key in ("next_cursor", "nextCursor", "next_offset", "nextOffset", "cursor"):
                    value = node.get(key)
                    if isinstance(value, (str, int)) and str(value).strip() and str(value).strip() != "0":
                        next_cursor = str(value).strip()
                        break
            if not session_id:
                for key in ("session_id", "sessionId", "log_id", "logId"):
                    value = node.get(key)
                    if isinstance(value, str) and value.strip():
                        session_id = value.strip()
                        break
            for value in node.values():
                if isinstance(value, (dict, list)):
                    walk(value, depth + 1)
        elif isinstance(node, list):
            for item in node:
                walk(item, depth + 1)

    walk(payload, 0)
    next_offset = offset + max(received, 1)
    if has_more is None:
        has_more = False
    return {
        "has_more": bool(has_more),
        "next_offset": next_offset,
        "next_cursor": next_cursor,
        "session_id": session_id,
    }


def _cover_from(item: dict, extra: dict | None = None) -> str:
    sources = (item, extra or {})
    for source in sources:
        for key in _COVER_KEYS:
            found = find_url(source.get(key))
            if found:
                return found
    # 只在含封面语义的字段里兜底，避免把播放直链当封面
    filtered = {k: v for k, v in item.items()
                if any(word in k.lower() for word in ("cover", "pic", "artwork", "image", "thumb", "avatar"))}
    return find_url(filtered)


def normalize_track(raw: dict) -> dict | None:
    if not isinstance(raw, dict):
        return None
    ident = _id_of(raw)
    if not ident:
        return None
    name = _name_of(raw) or ""
    album_dict = raw.get("album") if isinstance(raw.get("album"), dict) else {}
    album_name = first_str(raw, ("album_name", "albumName")) or first_str(album_dict, ("name", "title"))

    artists_text = first_str(raw, ("artists_text", "artist", "singer", "artist_name", "author"))
    artists_list: list[dict] = []
    raw_artists = raw.get("artists")
    if isinstance(raw_artists, list):
        for artist in raw_artists:
            if isinstance(artist, dict):
                label = first_str(artist, ("name", "simple_display_name", "nickname"))
                if label:
                    artists_list.append({"name": label})
            elif isinstance(artist, str) and artist.strip():
                artists_list.append({"name": artist.strip()})
    if not artists_list and artists_text:
        artists_list = [{"name": part.strip()}
                        for part in re.split(r"[/／,，、&＆+＋|｜;；]", artists_text) if part.strip()]
    if not artists_text and artists_list:
        artists_text = " / ".join(artist["name"] for artist in artists_list)

    cover = _cover_from(raw, album_dict)
    duration = _num(raw.get("duration") or raw.get("duration_ms") or raw.get("interval"))
    if duration > 1000:
        duration = int(duration / 1000)

    return {
        "id": ident,
        "track_id": ident,
        "name": name,
        "title": name,
        "artists": artists_list,
        "artists_text": artists_text,
        "album": {"name": album_name, "cover_url": cover, "url_cover": cover},
        "album_name": album_name,
        "cover_url": cover,
        "url_cover": cover,
        "duration": duration,
        "raw": raw,
    }


def normalize_playlist(raw: dict) -> dict | None:
    if not isinstance(raw, dict):
        return None
    ident = _id_of(raw)
    if not ident:
        return None
    name = first_str(raw, ("title", "name", "playlist_name", "mix_name")) or "未命名歌单"
    cover = _cover_from(raw)
    return {
        "id": ident,
        "playlist_id": ident,
        "name": name,
        "title": name,
        "cover_url": cover,
        "url_cover": cover,
        "count_tracks": _num(raw.get("count_tracks") or raw.get("track_count") or raw.get("song_count")),
        "creator_name": first_str(raw, ("creator_name", "creatorName", "nickname", "author")),
        "description": first_str(raw, ("description", "intro")),
        "raw": raw,
    }


def normalize_comment(raw: dict, index: int = 0) -> dict:
    user = raw.get("user") if isinstance(raw.get("user"), dict) else {}
    ident = first_str(raw, ("id", "comment_id", "commentId")) or f"cm_{index}"
    avatar = (find_url(raw.get("user_avatar"))
              or find_url(raw.get("avatar_url"))
              or find_url(raw.get("avatarUrl"))
              or find_url(user.get("avatar")))
    return {
        "id": str(ident),
        "user_name": (first_str(raw, ("user_name", "nickname", "userName"))
                      or first_str(user, ("nickname", "name")) or "汽水用户"),
        "user_avatar": avatar,
        "content": first_str(raw, ("content", "text", "comment_text")),
        "like_count": _num(raw.get("like_count") or raw.get("likeCount") or raw.get("digg_count")),
        "timestamp": _num(raw.get("timestamp") or raw.get("create_time") or raw.get("time")),
    }


def find_audio_url(payload: Any) -> str:
    """优先 video_model.video_list[*].main_url，再递归找媒体直链。"""

    def _deep_find(node: Any, key: str, depth: int = 0) -> Any:
        if depth > 8:
            return None
        if isinstance(node, dict):
            if key in node:
                return node[key]
            for value in node.values():
                found = _deep_find(value, key, depth + 1)
                if found is not None:
                    return found
        elif isinstance(node, list):
            for item in node:
                found = _deep_find(item, key, depth + 1)
                if found is not None:
                    return found
        return None

    video_model = _deep_find(payload, "video_model")
    if isinstance(video_model, dict):
        video_list = video_model.get("video_list")
        if isinstance(video_list, list):
            for item in video_list:
                if isinstance(item, dict):
                    for key in ("main_url", "play_url", "audio_url", "backup_url", "url"):
                        found = find_url(item.get(key))
                        if found and is_url_safe(found):
                            return found

    def walk(node: Any, depth: int = 0) -> str:
        if depth > 9:
            return ""
        if isinstance(node, str):
            text = _fix_scheme(node)
            return text if text.startswith("https://") and is_url_safe(text) else ""
        if isinstance(node, dict):
            for key in _MEDIA_KEYS:
                if key in node:
                    found = walk(node[key], depth + 1)
                    if found:
                        return found
            for value in node.values():
                found = walk(value, depth + 1)
                if found:
                    return found
        elif isinstance(node, list):
            for item in node:
                found = walk(item, depth + 1)
                if found:
                    return found
        return ""

    return walk(payload)


def find_lrc(payload: Any) -> str:
    """递归找 LRC 文本字符串。"""

    def walk(node: Any, depth: int = 0) -> str:
        if depth > 9:
            return ""
        if isinstance(node, dict):
            for key in ("lyric", "lyrics", "lrc", "lyric_text", "content"):
                value = node.get(key)
                if isinstance(value, str) and len(value.strip()) > 8:
                    return value
            for value in node.values():
                found = walk(value, depth + 1)
                if found:
                    return found
        elif isinstance(node, list):
            for item in node:
                found = walk(item, depth + 1)
                if found:
                    return found
        return ""

    return walk(payload)
