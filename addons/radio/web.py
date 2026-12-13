"""Embedded multi-channel HTTP receiver for the unified Radio Lane Add-on.

Serves:
- Static web receiver UI (`site/` allowlist only, station-agnostic)
- Multi-channel JSON API (`?ch=<id>`): `/station`, `/on-air`, `/playlist`, `/songs`, `/discover`, `/request`, `/react`
- Safe, RFC 7233 range-capable voice audio streaming: `/voice/<file>.mp3`
"""

from __future__ import annotations

import asyncio
from collections import OrderedDict
import json
import logging
import math
import os
from pathlib import Path
import re
import stat
import time
from urllib.parse import urlsplit

from aiohttp import web

from air import AirEngine
from models import (
    LiveConfig,
    PlaybackMode,
    ReactionKind,
    plain,
    public_track,
    slug,
    video_id,
)
from search import TrackSearcher
from store import RadioStore

LOG = logging.getLogger("radio.web")

SITE_DIR = Path(__file__).resolve().parent / "site"
VOICE_FILE_RE = re.compile(r"[A-Za-z0-9_-]{8,80}\.mp3")
RANGE_RE = re.compile(r"bytes=(\d{0,18})-(\d{0,18})")
MAX_VOICE_BYTES = 16 * 1024 * 1024
MAX_JSON_BODY = 4096
VOICE_CACHE_MAX = 16
RATE_MAP_MAX = 4096

STATIC_FILES = {
    "/": ("index.html", "text/html; charset=utf-8"),
    "/index.html": ("index.html", "text/html; charset=utf-8"),
    "/dial.css": ("dial.css", "text/css; charset=utf-8"),
    "/app.js": ("app.js", "application/javascript; charset=utf-8"),
    "/player.js": ("player.js", "application/javascript; charset=utf-8"),
    "/mark.svg": ("mark.svg", "image/svg+xml"),
}

CSP = (
    "default-src 'self'; "
    "script-src 'self' https://www.youtube.com https://s.ytimg.com; "
    "frame-src https://www.youtube.com https://www.youtube-nocookie.com; "
    "img-src 'self' data: https://i.ytimg.com; "
    "media-src 'self' blob:; "
    "connect-src 'self'; "
    "style-src 'self'; "
    "object-src 'none'; "
    "base-uri 'none'; "
    "frame-ancestors 'none'"
)

SECURITY_HEADERS = {
    "Content-Security-Policy": CSP,
    "X-Content-Type-Options": "nosniff",
    "X-Frame-Options": "DENY",
    "Referrer-Policy": "strict-origin-when-cross-origin",
    "Cross-Origin-Resource-Policy": "same-origin",
    "Cache-Control": "no-store",
}


class RateLimiter:
    def __init__(self, limit: int, window_seconds: float = 60.0):
        self.limit = limit
        self.window = window_seconds
        self._buckets: OrderedDict[str, list[float]] = OrderedDict()

    def allow(self, key: str, now: float | None = None) -> bool:
        ts = time.monotonic() if now is None else now
        cutoff = ts - self.window
        entries = self._buckets.get(key)
        if entries is not None:
            entries = [t for t in entries if t > cutoff]
            self._buckets.move_to_end(key)
            if len(entries) >= self.limit:
                self._buckets[key] = entries
                return False
            entries.append(ts)
            self._buckets[key] = entries
            return True
        while len(self._buckets) >= RATE_MAP_MAX:
            _, old_v = self._buckets.popitem(last=False)
            if any(t > cutoff for t in old_v) and len(self._buckets) >= RATE_MAP_MAX - 1:
                break
        self._buckets[key] = [ts]
        return True


def _apply_security_headers(resp: web.StreamResponse) -> web.StreamResponse:
    for k, v in SECURITY_HEADERS.items():
        if k not in resp.headers:
            resp.headers[k] = v
    return resp


def _parse_range(header: str, total: int) -> tuple[int, int] | None:
    m = RANGE_RE.fullmatch(header.strip())
    if not m or total <= 0:
        return None
    start_s, end_s = m.group(1), m.group(2)
    if not start_s and not end_s:
        return None
    if not start_s:
        suffix = int(end_s)
        if suffix <= 0:
            return None
        start = max(0, total - suffix)
        end = total - 1
    else:
        start = int(start_s)
        end = int(end_s) if end_s else total - 1
    if start >= total or start > end:
        return None
    return start, min(end, total - 1)


def _stat_voice_safe(audio_dir: Path, name: str) -> tuple[int, int] | None:
    if not VOICE_FILE_RE.fullmatch(name):
        return None
    try:
        dir_fd = os.open(audio_dir, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    except OSError:
        return None
    try:
        info = os.lstat(name, dir_fd=dir_fd)
    except OSError:
        return None
    finally:
        os.close(dir_fd)
    if (not stat.S_ISREG(info.st_mode)
            or info.st_uid != os.geteuid()
            or info.st_nlink != 1
            or not (0 < info.st_size <= MAX_VOICE_BYTES)):
        return None
    return (info.st_ino, info.st_mtime_ns)


def _read_voice_safe(audio_dir: Path, name: str) -> tuple[tuple[int, int], bytes] | None:
    if not VOICE_FILE_RE.fullmatch(name):
        return None
    try:
        dir_fd = os.open(audio_dir, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    except OSError:
        return None
    try:
        fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=dir_fd)
    except OSError:
        return None
    finally:
        os.close(dir_fd)
    with os.fdopen(fd, "rb") as stream:
        info = os.fstat(fd)
        if (not stat.S_ISREG(info.st_mode)
                or info.st_uid != os.geteuid()
                or info.st_nlink != 1
                or not (0 < info.st_size <= MAX_VOICE_BYTES)):
            return None
        data = stream.read(MAX_VOICE_BYTES + 1)
    if len(data) > MAX_VOICE_BYTES:
        return None
    return (info.st_ino, info.st_mtime_ns), data


def _read_static_safe(fname: str) -> bytes | None:
    site_root = SITE_DIR.resolve()
    target = (SITE_DIR / fname).resolve()
    if not target.is_relative_to(site_root) or not target.is_file():
        return None
    return target.read_bytes()


def _normalize_origin(value: str) -> str:
    return value.strip().lower().rstrip("/")


def build_app(
    store: RadioStore,
    config: LiveConfig,
    search: TrackSearcher,
    air: AirEngine,
    *,
    allowed_origin: str,
    local_only: bool = False,
) -> web.Application:
    origin_norm = _normalize_origin(allowed_origin)
    parsed_allowed = urlsplit(origin_norm)
    allowed_hosts: set[str] = set()
    if parsed_allowed.netloc:
        allowed_hosts.add(parsed_allowed.netloc.lower())
        if parsed_allowed.port is None and parsed_allowed.hostname:
            default_port = 443 if parsed_allowed.scheme == "https" else 80
            host_fmt = f"[{parsed_allowed.hostname}]" if ":" in parsed_allowed.hostname else parsed_allowed.hostname
            allowed_hosts.add(f"{host_fmt.lower()}:{default_port}")
        if local_only:
            port_part = f":{parsed_allowed.port}" if parsed_allowed.port else ""
            for alias in ("127.0.0.1", "localhost", "[::1]"):
                allowed_hosts.add(f"{alias}{port_part}")
    req_limiter = RateLimiter(limit=10, window_seconds=60.0)
    react_limiter = RateLimiter(limit=30, window_seconds=60.0)
    discover_limiter = RateLimiter(limit=20, window_seconds=60.0)
    discover_sem = asyncio.Semaphore(2)
    voice_cache: OrderedDict[str, tuple[tuple[int, int], bytes]] = OrderedDict()

    def client_ip(request: web.Request) -> str:
        # Never trust proxy headers on local-only origins; only honor CF-Connecting-IP when explicitly configured.
        if not local_only and config.station.trust_cf_headers:
            cf = request.headers.get("CF-Connecting-IP", "").strip()
            if cf and len(cf) <= 64:
                return cf
        return request.remote or "unknown"

    def resolve_channel_id(raw: str | None, *, require_enabled: bool = False) -> str:
        st = config.station
        if raw is None or raw == "":
            for ch in st.channels:
                if ch.enabled:
                    return ch.id
            raise ValueError("No enabled channels available")
        cid = slug(raw, "channel")
        ch = st.channel(cid)
        if require_enabled and not ch.enabled:
            raise ValueError(f"Channel '{cid}' is currently disabled")
        return ch.id

    def check_write_origin(request: web.Request):
        ctype = (request.content_type or "").lower()
        if ctype != "application/json":
            raise web.HTTPBadRequest(text=json.dumps({"error": "Expected application/json"}), content_type="application/json")
        origins = request.headers.getall("Origin", [])
        if len(origins) != 1 or _normalize_origin(origins[0]) != origin_norm:
            raise web.HTTPForbidden(text=json.dumps({"error": "Origin not permitted"}), content_type="application/json")

    async def read_json_body(request: web.Request) -> dict:
        if request.headers.get("Content-Encoding") is not None:
            exc = web.HTTPUnsupportedMediaType(
                text=json.dumps({"error": "Content-Encoding is not supported"}),
                content_type="application/json",
            )
            exc.force_close()
            raise exc
        try:
            raw = await asyncio.wait_for(request.content.read(MAX_JSON_BODY + 1), timeout=5.0)
        except TimeoutError:
            exc = web.HTTPRequestTimeout(
                text=json.dumps({"error": "Request body read timed out"}),
                content_type="application/json",
            )
            exc.force_close()
            raise exc
        if len(raw) > MAX_JSON_BODY:
            exc = web.HTTPRequestEntityTooLarge(
                max_size=MAX_JSON_BODY,
                actual_size=len(raw),
                text=json.dumps({"error": "Request body too large"}),
                content_type="application/json",
            )
            exc.force_close()
            raise exc
        try:
            parsed = json.loads(raw.decode("utf-8"))
        except (UnicodeDecodeError, json.JSONDecodeError, RecursionError):
            raise web.HTTPBadRequest(text=json.dumps({"error": "Invalid JSON body"}), content_type="application/json")
        if not isinstance(parsed, dict):
            raise web.HTTPBadRequest(text=json.dumps({"error": "Expected JSON object"}), content_type="application/json")
        return parsed

    @web.middleware
    async def security_middleware(request: web.Request, handler):
        try:
            hosts = request.headers.getall("Host", [])
            if allowed_hosts and (len(hosts) != 1 or hosts[0].strip().lower() not in allowed_hosts):
                exc = web.HTTPForbidden(
                    text=json.dumps({"error": "Host not permitted"}),
                    content_type="application/json",
                )
                exc.force_close()
                raise exc
            if request.headers.get("Content-Encoding") is not None:
                exc = web.HTTPUnsupportedMediaType(
                    text=json.dumps({"error": "Content-Encoding is not supported"}),
                    content_type="application/json",
                )
                exc.force_close()
                raise exc
            resp = await handler(request)
            return _apply_security_headers(resp)
        except web.HTTPException as exc:
            _apply_security_headers(exc)
            raise
        except (ValueError, UnicodeDecodeError, RecursionError) as exc:
            resp = web.json_response({"error": str(exc)[:180]}, status=400)
            return _apply_security_headers(resp)
        except Exception:
            LOG.exception("Unhandled error on %s %s", request.method, request.path)
            resp = web.json_response({"error": "Internal server error"}, status=500)
            return _apply_security_headers(resp)

    app = web.Application(middlewares=[security_middleware], client_max_size=MAX_JSON_BODY * 2)

    async def handle_static(request: web.Request) -> web.StreamResponse:
        entry = STATIC_FILES.get(request.path)
        if entry is None:
            raise web.HTTPNotFound()
        fname, ctype = entry
        body = await asyncio.to_thread(_read_static_safe, fname)
        if body is None:
            raise web.HTTPNotFound()
        resp = web.Response(body=body, content_type=ctype.split(";")[0], charset="utf-8" if "charset" in ctype else None)
        resp.headers["Cache-Control"] = "no-cache"
        return resp

    async def handle_station(request: web.Request) -> web.Response:
        now = float(air.clock())
        st = config.station
        tz = st.tz()
        cid = resolve_channel_id(request.query.get("ch"), require_enabled=True)
        selected = st.channel(cid)
        mode_val = store.mode().value
        is_live = mode_val == PlaybackMode.LIVE.value
        channels_out = []
        for ch in st.channels:
            if not ch.enabled:
                continue
            show, s_ts, e_ts = ch.current_show(now, tz)
            cur = store.current_segment(ch.id) if is_live else None
            channels_out.append({
                "id": ch.id,
                "name": ch.name,
                "frequency": ch.frequency,
                "description": ch.description,
                "dynamic": ch.dynamic,
                "show_title": show.title if show else ch.name,
                "credit": (
                    (show.credit or st.participant_credit(show.host))
                    if show else st.participant_credit(ch.active_host(now, tz))
                ),
                "state": "live" if (is_live and cur is not None) else (
                    "waiting" if is_live else "off"
                ),
                "playing_kind": cur["kind"] if (is_live and cur) else None,
                "playing_title": cur["title"] if (is_live and cur) else None,
            })
        return web.json_response({
            "station": {
                "name": st.name,
                "motto": st.motto,
                "timezone": st.timezone,
                "outlet": st.outlet,
                "mode": mode_val,
            },
            "selected_channel": selected.id,
            "channels": channels_out,
            "schedule": selected.day_schedule(now, tz, st.credits, for_keeper=False),
        })

    async def handle_on_air(request: web.Request) -> web.Response:
        cid = resolve_channel_id(request.query.get("ch"), require_enabled=True)
        return web.json_response(air.public_on_air(cid))

    async def handle_playlist(request: web.Request) -> web.Response:
        cid = resolve_channel_id(request.query.get("ch"))
        limit_raw = request.query.get("limit", "30")
        try:
            limit = max(1, min(int(limit_raw), 60))
        except ValueError:
            raise ValueError("Invalid limit")
        before = None
        if "before" in request.query and request.query["before"]:
            try:
                before = float(request.query["before"])
            except ValueError:
                raise ValueError("Invalid before timestamp")
            if not math.isfinite(before):
                raise ValueError("before timestamp must be finite")
        rows = store.playlist(cid, limit=limit, before=before)
        items = []
        for seg in rows:
            tr = public_track(seg.get("track"))
            items.append({
                "id": seg["id"],
                "channel": seg["channel"],
                "title": seg["title"],
                "speaker": seg["speaker_name"],
                "listen_for": seg["text"],
                "started_at": seg["started_at"],
                "duration": seg["duration"],
                "track": tr,
            })
        next_before = items[-1]["started_at"] if items else None
        return web.json_response({"channel": cid, "items": items, "next_before": next_before})

    async def handle_songs(request: web.Request) -> web.Response:
        q = request.query.get("q", "").strip()[:160]
        try:
            limit = max(1, min(int(request.query.get("limit", "30")), 60))
        except ValueError:
            raise ValueError("Invalid limit")
        tracks = store.list_tracks(query=q, limit=limit)
        return web.json_response({"tracks": [public_track(t) for t in tracks]})

    async def handle_discover(request: web.Request) -> web.Response:
        ip = client_ip(request)
        if not discover_limiter.allow(ip):
            return web.json_response({"error": "Too many discovery requests"}, status=429)
        q = request.query.get("q", "").strip()[:160]
        if not q:
            return web.json_response({"items": []})
        try:
            limit = max(1, min(int(request.query.get("limit", "8")), 12))
        except ValueError:
            raise ValueError("Invalid limit")
        async with discover_sem:
            items = await search.discover_public(q, limit=limit, country=config.station.country)
        return web.json_response({"items": [public_track(item) for item in items]})

    async def handle_request(request: web.Request) -> web.Response:
        check_write_origin(request)
        ip = client_ip(request)
        if not req_limiter.allow(ip):
            return web.json_response({"error": "Too many requests; try again in a minute"}, status=429)
        body = await read_json_body(request)
        cid = resolve_channel_id(body.get("channel"), require_enabled=True)
        raw_listener = body.get("listener", "Listener")
        listener = plain(raw_listener, 40) if isinstance(raw_listener, str) and raw_listener.strip() else "Listener"
        raw_note = body.get("note", "")
        if not isinstance(raw_note, str):
            raise ValueError("note must be a string")
        norm_note = re.sub(r"[\r\n\t ]+", " ", raw_note).strip()
        note = plain(norm_note, 240) if norm_note else ""

        raw_track_id = body.get("track_id")
        if raw_track_id is not None and not isinstance(raw_track_id, str):
            raise ValueError("track_id must be a string")
        raw_video = body.get("video")
        if raw_video is not None and not isinstance(raw_video, str):
            raise ValueError("video must be a string")
        raw_query = body.get("query", "")
        if not isinstance(raw_query, str):
            raise ValueError("query must be a string")

        verified_track = store.get_track(raw_track_id) if raw_track_id else None
        if verified_track is not None:
            label = f"{verified_track['artist']} - {verified_track['title']}"[:160].strip()
            query_text = plain(label, 160)
            track_id = verified_track["id"]
        else:
            track_id = None
            vid = video_id(raw_video) if raw_video else None
            q_clean = plain(raw_query, 160) if raw_query.strip() else ""
            if vid and q_clean and vid not in q_clean:
                query_text = plain(f"{q_clean[:144].strip()} ({vid})", 160)
            elif vid:
                query_text = vid
            elif q_clean:
                query_text = q_clean
            else:
                raise ValueError("Provide a song query, verified track_id, or YouTube video")

        try:
            req_row = store.add_listener_request(
                channel=cid,
                listener_name=listener,
                query_text=query_text,
                note=note,
                track_id=track_id,
                now=float(air.clock()),
            )
        except ValueError as exc:
            if "full" in str(exc):
                return web.json_response({"error": str(exc)}, status=429)
            raise

        air.notify_listener_request(cid, req_row)
        return web.json_response(
            {"accepted": True, "request_id": req_row["id"], "channel": cid, "query": query_text},
            status=201,
        )

    async def handle_react(request: web.Request) -> web.Response:
        check_write_origin(request)
        ip = client_ip(request)
        if not react_limiter.allow(ip):
            return web.json_response({"error": "Slow down"}, status=429)
        body = await read_json_body(request)
        cid = resolve_channel_id(body.get("channel"), require_enabled=True)
        raw_kind = body.get("kind")
        if not isinstance(raw_kind, str) or raw_kind not in {k.value for k in ReactionKind}:
            raise ValueError("Invalid reaction kind")
        kind = ReactionKind(raw_kind)
        st = config.station
        ch = st.channel(cid)
        _, slot_start, _ = ch.current_show(float(air.clock()), st.tz())
        if "start" in body and body["start"] is not None:
            if type(body["start"]) is not int:
                raise ValueError("start must be an integer")
            if body["start"] != slot_start:
                # Ignore stale slot clicks cleanly and return current slot counts
                return web.json_response({"channel": cid, "reactions": store.reaction_counts(cid, slot_start)})
        counts = store.add_reaction(cid, slot_start, kind)
        return web.json_response({"channel": cid, "reactions": counts})

    async def handle_voice(request: web.Request) -> web.StreamResponse:
        name = request.match_info.get("name", "")
        if not VOICE_FILE_RE.fullmatch(name):
            raise web.HTTPNotFound()
        if store.mode() != PlaybackMode.LIVE:
            voice_cache.pop(name, None)
            raise web.HTTPNotFound()
        st = config.station
        enabled_ids = {ch.id for ch in st.channels if ch.enabled}
        active_files = {
            seg["audio_file"]
            for seg in store.playing_segments()
            if seg.get("audio_file") and seg["channel"] in enabled_ids
        }
        if name not in active_files:
            voice_cache.pop(name, None)
            raise web.HTTPNotFound()
        live_stat = await asyncio.to_thread(_stat_voice_safe, store.audio_dir, name)
        if live_stat is None:
            voice_cache.pop(name, None)
            raise web.HTTPNotFound()
        cached = voice_cache.get(name)
        if cached is not None and cached[0] == live_stat:
            data = cached[1]
            voice_cache.move_to_end(name)
        else:
            loaded = await asyncio.to_thread(_read_voice_safe, store.audio_dir, name)
            if loaded is None:
                voice_cache.pop(name, None)
                raise web.HTTPNotFound()
            stamp, data = loaded
            voice_cache[name] = (stamp, data)
            voice_cache.move_to_end(name)
            while len(voice_cache) > VOICE_CACHE_MAX:
                voice_cache.popitem(last=False)

        total = len(data)
        range_hdr = request.headers.get("Range")
        if range_hdr:
            parsed = _parse_range(range_hdr, total)
            if parsed is None:
                resp = web.Response(status=416)
                resp.headers["Content-Range"] = f"bytes */{total}"
                resp.headers["Accept-Ranges"] = "bytes"
                return resp
            start, end = parsed
            chunk = data[start : end + 1]
            resp = web.Response(status=206, body=chunk, content_type="audio/mpeg")
            resp.headers["Content-Range"] = f"bytes {start}-{end}/{total}"
            resp.headers["Accept-Ranges"] = "bytes"
            resp.headers["Cache-Control"] = "no-store"
            return resp

        resp = web.Response(status=200, body=data, content_type="audio/mpeg")
        resp.headers["Accept-Ranges"] = "bytes"
        resp.headers["Cache-Control"] = "no-store"
        return resp

    for route_path in STATIC_FILES:
        app.router.add_get(route_path, handle_static)
    app.router.add_get("/station", handle_station)
    app.router.add_get("/on-air", handle_on_air)
    app.router.add_get("/playlist", handle_playlist)
    app.router.add_get("/songs", handle_songs)
    app.router.add_get("/discover", handle_discover)
    app.router.add_post("/request", handle_request)
    app.router.add_post("/react", handle_react)
    app.router.add_get("/voice/{name}", handle_voice)

    return app


async def start_web_servers(
    store: RadioStore,
    config: LiveConfig,
    search: TrackSearcher,
    air: AirEngine,
    *,
    port: int,
    origin: str,
    local_port: int | None = None,
):
    runners: list[web.AppRunner] = []
    try:
        parsed_origin = urlsplit(_normalize_origin(origin))
        primary_app = build_app(
            store, config, search, air,
            allowed_origin=origin,
            local_only=parsed_origin.hostname in ("127.0.0.1", "localhost", "::1"),
        )
        primary_runner = web.AppRunner(primary_app, access_log=None, auto_decompress=False)
        await primary_runner.setup()
        runners.append(primary_runner)
        await web.TCPSite(primary_runner, "127.0.0.1", port).start()
        LOG.info("Radio web receiver listening on 127.0.0.1:%d (origin=%s)", port, origin)

        if local_port and local_port != port:
            local_origin = f"http://127.0.0.1:{local_port}"
            local_app = build_app(
                store, config, search, air,
                allowed_origin=local_origin,
                local_only=True,
            )
            local_runner = web.AppRunner(local_app, access_log=None, auto_decompress=False)
            await local_runner.setup()
            runners.append(local_runner)
            await web.TCPSite(local_runner, "127.0.0.1", local_port).start()
            LOG.info("Radio local web mirror listening on 127.0.0.1:%d", local_port)
    except BaseException:
        for r in reversed(runners):
            await r.cleanup()
        raise

    async def shutdown():
        for r in reversed(runners):
            await r.cleanup()

    return shutdown
