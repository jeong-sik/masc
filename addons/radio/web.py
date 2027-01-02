"""Embedded multi-channel HTTP receiver for the unified Radio Lane Add-on.

Serves:
- Static web receiver UI (`site/` allowlist only, station-agnostic)
- Multi-channel JSON API (`?ch=<id>`): `/station`, `/on-air`, `/playlist`, `/songs`, `/discover`, `/request`, `/react`
- Safe, RFC 7233 range-capable voice audio streaming: `/voice/<file>.mp3`
"""

from __future__ import annotations

import asyncio
import base64
from collections import OrderedDict, deque
from dataclasses import replace
import hashlib
import json
from itertools import chain
import logging
import math
from pathlib import Path
import re
import time
import tomllib
from types import MappingProxyType
from urllib.parse import urlsplit

from aiohttp import web

from air import AirEngine
from audio_files import (
    AudioStamp, LOCAL_TRACK_ID_RE, VOICE_FILE_RE,
    read_local_track_slice_safe as _read_local_track_slice_safe,
    read_voice_safe as _read_voice_safe, stat_voice_safe as _stat_voice_safe,
)
from hub import BroadcastHub
from media_vault import HEX64_RE
from listening import IntervalChecks, ListenerFallback, LocalMaster, MusicSlot
import live_voice
from models import (
    APPLE_SONG_RE,
    HOST_PIPE_TIMEOUT_SECONDS,
    STATION_HANDSHAKE_TIMEOUT,
    VIDEO_RE,
    LiveConfig,
    PlaybackMode,
    ReactionKind,
    SegmentKind,
    SlotFormat,
    TrackSource,
    apple_song_id,
    identity,
    normalize_isrc,
    plain,
    public_track,
    read_private_file,
    slug,
    soundcloud_track_url,
    spotify_track_uri,
    video_id,
)
from patchbay_signal import decode_reply, has_protocol
from receiver_version import PAGE_HEADER, STUDIO_PATH, ReceiverWatch, package_headers, site_digest
import studio
from studio_output import Output, Permit
from studio_sound import master as output_master
from search import Gaps, TrackSearcher
from snapshot_reads import PublicReads
from stdio_decider import ExchangeFailure, StdioLineProcess
from song_rotation import expand
from spotify_bridge import SpotifySync
from store import RadioStore
from store_panel import ListenerSubmission, RequestRefusal
from voice_buffer import MAX_BUFFER_BYTES, VoiceBuffer
from voice_reads import VoiceReads

LOG = logging.getLogger("radio.web")

SITE_DIR = Path(__file__).resolve().parent / "site"


def public_files(table: bytes):
    routes = tomllib.loads(table.decode("utf-8"))
    if "/" not in routes:
        raise ValueError("Missing radio front page")
    leaf = re.compile(r"[A-Za-z0-9_-][A-Za-z0-9_.-]*")
    files = {}
    for path, entry in routes.items():
        match entry:
            case [str(name), str(mime)] if (
                (path == "/" or (path.startswith("/") and leaf.fullmatch(path[1:])))
                and leaf.fullmatch(name) and re.fullmatch(r"[ -~]+", mime)
            ):
                files[path] = (name, mime)
            case _:
                raise ValueError(f"Invalid public radio route {path}")
    return MappingProxyType(files)


STATIC_FILES = public_files(SITE_DIR.with_name("site-routes.toml").read_bytes())
RANGE_RE = re.compile(r"bytes=(\d{0,18})-(\d{0,18})")
JWT_RE = re.compile(r"[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}")
MEDIA_CHUNK_BYTES = 256 * 1024
MEDIA_WRITE_TIMEOUT = 15.0
MAX_JSON_BODY = 4096
VOICE_CACHE_MAX = 16
RATE_MAP_MAX = 4096
MAX_SSE_SUBSCRIBERS = 256
MAX_SSE_PER_IP = 8
SSE_QUEUE_MAX = 32
SSE_KEEPALIVE_SECONDS = 15.0
PICTURE_CACHE_SECONDS = 86400
HEARTBEAT_STALE_SECONDS = 15.0

CSP = (
    "default-src 'self'; "
    "script-src 'self' https://www.youtube.com https://s.ytimg.com "
    "https://w.soundcloud.com/player/api.js; "
    "frame-src https://www.youtube.com https://www.youtube-nocookie.com https://open.spotify.com https://embed.music.apple.com https://w.soundcloud.com; "
    "img-src 'self' data: https://i.ytimg.com https://i.scdn.co https://*.mzstatic.com; "
    "media-src 'self' blob:; "
    "connect-src 'self'; "
    "style-src 'self'; "
    "object-src 'none'; "
    "base-uri 'none'; "
    "frame-ancestors 'none'"
)

CSP_WITH_APPLE = (
    "default-src 'self'; "
    "script-src 'self' https://www.youtube.com https://s.ytimg.com "
    "https://w.soundcloud.com/player/api.js "
    "https://js-cdn.music.apple.com; "
    "frame-src https://www.youtube.com https://www.youtube-nocookie.com https://open.spotify.com https://*.music.apple.com https://w.soundcloud.com; "
    "img-src 'self' data: https://i.ytimg.com https://i.scdn.co https://*.mzstatic.com; "
    "media-src 'self' blob: https://*.apple.com https://*.mzstatic.com; "
    "connect-src 'self' https://*.apple.com https://*.mzstatic.com; "
    "worker-src 'self' blob:; "
    "style-src 'self'; "
    "object-src 'none'; "
    "base-uri 'none'; "
    "frame-ancestors 'none'"
)

SVG_SANDBOX_CSP = "sandbox; default-src 'none'; style-src 'unsafe-inline'"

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
        # Oldest time first, so expired times leave from the front and a call
        # costs nothing per time still inside the window.
        self._buckets: OrderedDict[str, deque[float]] = OrderedDict()

    def allow(self, key: str, now: float | None = None) -> bool:
        ts = time.monotonic() if now is None else now
        cutoff = ts - self.window
        entries = self._buckets.get(key)
        if entries is not None:
            while entries and entries[0] <= cutoff:
                entries.popleft()
            self._buckets.move_to_end(key)
            if len(entries) >= self.limit:
                return False
            entries.append(ts)
            return True
        while len(self._buckets) >= RATE_MAP_MAX:
            _, old_v = self._buckets.popitem(last=False)
            if old_v and old_v[-1] > cutoff and len(self._buckets) >= RATE_MAP_MAX - 1:
                break
        self._buckets[key] = deque([ts])
        return True


class EventBroadcaster:
    """Bounded per-channel Server-Sent Events hub with global + per-IP caps and non-blocking queues."""

    def __init__(self, max_subscribers: int = MAX_SSE_SUBSCRIBERS, max_per_client: int = MAX_SSE_PER_IP):
        self.max_subscribers = max_subscribers
        self.max_per_client = max_per_client
        self._subscribers: dict[asyncio.Queue, tuple[str, str]] = {}
        self._by_client: dict[str, int] = {}
        self._closed = False
        self._seq = 0

    @property
    def subscriber_count(self) -> int:
        return len(self._subscribers)

    def subscribe(self, channel_id: str, client_key: str = "default") -> tuple[asyncio.Queue | None, str | None]:
        if self._closed or len(self._subscribers) >= self.max_subscribers:
            return None, "global_cap"
        if self._by_client.get(client_key, 0) >= self.max_per_client:
            return None, "ip_cap"
        q: asyncio.Queue = asyncio.Queue(maxsize=SSE_QUEUE_MAX)
        self._subscribers[q] = (channel_id, client_key)
        self._by_client[client_key] = self._by_client.get(client_key, 0) + 1
        return q, None

    def unsubscribe(self, q: asyncio.Queue) -> None:
        info = self._subscribers.pop(q, None)
        if info is not None:
            _, client_key = info
            left = self._by_client.get(client_key, 0) - 1
            if left > 0:
                self._by_client[client_key] = left
            else:
                self._by_client.pop(client_key, None)

    def publish(
        self,
        channel_id: str | None,
        reason: str,
        *,
        category: str = "playback",
        data: dict | None = None,
        now: float | None = None,
    ) -> None:
        if self._closed or not self._subscribers:
            return
        self._seq += 1
        event: dict = {
            "seq": self._seq,
            "channel": channel_id or "*",
            "category": category,
            "reason": reason,
            "ts": round(time.time() if now is None else float(now), 3),
        }
        if data:
            event.update(data)
        for q, (sub_ch, _) in list(self._subscribers.items()):
            if channel_id is not None and sub_ch != channel_id:
                continue
            if q.full():
                try:
                    q.get_nowait()
                except asyncio.QueueEmpty:
                    pass
            try:
                q.put_nowait(event)
            except asyncio.QueueFull:
                pass

    def close_all(self) -> None:
        self._closed = True
        for q in list(self._subscribers.keys()):
            while q.full():
                try:
                    q.get_nowait()
                except asyncio.QueueEmpty:
                    break
            try:
                q.put_nowait(None)
            except asyncio.QueueFull:
                pass
        self._subscribers.clear()
        self._by_client.clear()


def _apply_security_headers(resp: web.StreamResponse, *, csp: str = CSP) -> web.StreamResponse:
    for k, v in SECURITY_HEADERS.items():
        if k not in resp.headers:
            resp.headers[k] = csp if k == "Content-Security-Policy" else v
    return resp


def _read_apple_token_safe(path: Path) -> str | None:
    try:
        raw = read_private_file(path, max_bytes=8192, secret=True).decode("ascii").strip()
    except (OSError, UnicodeDecodeError, ValueError):
        return None
    return raw if JWT_RE.fullmatch(raw) else None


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


def _read_static_safe(fname: str) -> bytes | None:
    site_root = SITE_DIR.resolve()
    target = (SITE_DIR / fname).resolve()
    if not target.is_relative_to(site_root) or not target.is_file():
        return None
    return target.read_bytes()


def site_files() -> dict[str, bytes]:
    """The listener page files this package serves, by file name."""
    return {name: body for name, _ in STATIC_FILES.values() if (body := _read_static_safe(name))}


LOOPBACK = "127.0.0.1"
HTTP_PORT = 80


def _receiver_origin(port: int) -> str:
    return f"http://{LOOPBACK}" if port == HTTP_PORT else f"http://{LOOPBACK}:{port}"


def _normalize_origin(value: str) -> str:
    origin = value.strip().lower().rstrip("/")
    # Browsers serialize the default port without its number.
    return _receiver_origin(HTTP_PORT) if origin == f"http://{LOOPBACK}:{HTTP_PORT}" else origin


class Artwork:
    """Only cached answers are visible to a receiver. A missing picture
    never causes the station to contact a publisher."""

    def __init__(self, exchange):
        self.exchange = exchange

    async def artwork(self, videos: set[str], isrc: str | None, now: float):
        reply = await self.exchange("artwork", now, sorted(videos), isrc)
        if isinstance(reply, dict) and reply.keys() == {"ok"}:
            data = reply["ok"]
            if isinstance(data, dict) and data.keys() == {"covers", "artist"}:
                covers, artist = data["covers"], data["artist"]
                if (isinstance(covers, dict) and covers.keys() <= videos
                        and all(isinstance(path, str) and re.fullmatch(r"/notes/pictures/[0-9a-f]{64}", path)
                                for path in covers.values())
                        and (artist is None or (isrc and isinstance(artist, dict)
                                                and artist.keys() == {"name", "about", "albums"}))):
                    return covers, artist
        logging.getLogger("radio.song_notes").warning("Cannot read the retained artwork")
        return {}, None

    async def picture(self, key: str, now: float):
        reply = await self.exchange("picture", now, key)
        if isinstance(reply, dict) and reply.keys() == {"ok"}:
            data = reply["ok"]
            if data is None:
                return None
            if (isinstance(data, dict) and data.keys() == {"mime", "body", "expires_at"}
                    and data["mime"] in ("image/jpeg", "image/png", "image/gif", "image/webp")
                    and isinstance(data["body"], str) and type(data["expires_at"]) in (int, float)):
                try:
                    body = base64.b64decode(data["body"], validate=True)
                    if body and math.isfinite(data["expires_at"]):
                        return data["mime"], body, data["expires_at"]
                except (ValueError, OverflowError):
                    pass
        LOG.error("Cannot read a retained song picture")
        raise web.HTTPInternalServerError(text="Picture unavailable")


def build_app(
    store: RadioStore,
    config: LiveConfig,
    search: TrackSearcher,
    air: AirEngine,
    *,
    allowed_origin: str,
    companion: str = "masc-addon-worker",
    local_only: bool = False,
    hub: BroadcastHub | None = None,
    apple_token_file: Path | None = None,
    spotify: SpotifySync | None = None,
    sse_keepalive_seconds: float = SSE_KEEPALIVE_SECONDS,
    interval_checks: IntervalChecks | None = None,
    receiver: ReceiverWatch | None = None,
    notes: Path | None = None,
    studio_enabled: bool = True,
) -> web.Application:
    origin_norm = _normalize_origin(allowed_origin)
    # The page this package serves. A public receiver holding its own copy
    # follows it and reports which copy it holds.
    page = site_digest(site_files())
    package = package_headers(Path(__file__).resolve().parent)
    apple_csp_cache: dict[str, object] = {"stamp": None, "csp": CSP}
    inflight_resolutions: set[str] = set()
    resolution_tasks: set[asyncio.Task[object]] = set()

    def schedule_resolution(cid: str, track_id: str | None) -> None:
        if not track_id or not isinstance(track_id, str):
            return
        if track_id.startswith(("local:", "vault:", "sc:")):
            return
        if not search.allow_live_network or track_id in inflight_resolutions:
            return
        if not (search.has_apple_credentials() or search.has_spotify_credentials() or search.yt_dlp):
            return
        if store.is_resolution_fresh(track_id):
            return
        inflight_resolutions.add(track_id)

        async def _run() -> None:
            try:
                before = {t["id"] for t in store.linked_recordings(track_id)}
                await search.resolve_track_bundle_async(
                    track_id,
                    country=config.station.country,
                    unavailable_youtube=config.recording_access.unavailable_youtube_embeds,
                )
                after = {t["id"] for t in store.linked_recordings(track_id)}
                if after != before and len(after) >= 2:
                    air.notify_change(cid, "alternatives_ready")
            except asyncio.CancelledError:
                raise
            except Exception:
                LOG.debug("Background bundle resolution failed for %s", track_id, exc_info=True)
            finally:
                inflight_resolutions.discard(track_id)

        task = asyncio.create_task(_run())
        resolution_tasks.add(task)
        task.add_done_callback(resolution_tasks.discard)

    async def _cleanup_resolutions(_app: web.Application) -> None:
        tasks = list(resolution_tasks)
        for task in tasks:
            task.cancel()
        if tasks:
            await asyncio.gather(*tasks, return_exceptions=True)

    def current_csp() -> str:
        if apple_token_file is None:
            return CSP
        try:
            st = apple_token_file.lstat()
            pst = apple_token_file.parent.lstat()
            stamp = (
                st.st_ino, st.st_mtime_ns, st.st_ctime_ns, st.st_size,
                st.st_mode, st.st_uid, st.st_nlink,
                pst.st_ino, pst.st_mode, pst.st_uid,
            )
        except OSError:
            apple_csp_cache["stamp"] = None
            apple_csp_cache["csp"] = CSP
            return CSP
        if stamp == apple_csp_cache["stamp"]:
            return str(apple_csp_cache["csp"])
        csp_val = CSP_WITH_APPLE if _read_apple_token_safe(apple_token_file) is not None else CSP
        apple_csp_cache["stamp"] = stamp
        apple_csp_cache["csp"] = csp_val
        return csp_val

    spotify_active = bool(local_only and spotify is not None)
    parsed_allowed = urlsplit(origin_norm)
    local_live = local_only and parsed_allowed.hostname in (LOOPBACK, "::1", "localhost")
    allowed_hosts: set[str] = set()
    if parsed_allowed.netloc:
        allowed_hosts.add(parsed_allowed.netloc.lower())
        if parsed_allowed.port is None and parsed_allowed.hostname:
            default_port = 443 if parsed_allowed.scheme == "https" else HTTP_PORT
            host_fmt = f"[{parsed_allowed.hostname}]" if ":" in parsed_allowed.hostname else parsed_allowed.hostname
            allowed_hosts.add(f"{host_fmt.lower()}:{default_port}")
        if local_only:
            port_part = f":{parsed_allowed.port}" if parsed_allowed.port else ""
            for alias in (LOOPBACK, "localhost", "[::1]"):
                allowed_hosts.add(f"{alias}{port_part}")
    req_limiter = RateLimiter(limit=10, window_seconds=60.0)
    inbox_limiter = RateLimiter(limit=30, window_seconds=60.0)
    react_limiter = RateLimiter(limit=30, window_seconds=60.0)
    discover_limiter = RateLimiter(limit=20, window_seconds=60.0)
    replay_limiter = RateLimiter(limit=30, window_seconds=60.0)
    notes_limiter = RateLimiter(limit=30, window_seconds=60.0)
    # A list asks for up to 60 covers at once. A browser then keeps each for a day.
    picture_limiter = RateLimiter(limit=240, window_seconds=60.0)
    apple_token_limiter = RateLimiter(limit=30, window_seconds=60.0)
    apple_resolve_limiter = RateLimiter(limit=30, window_seconds=60.0)
    # Sized from listener_tab_limit on each report, so a reload takes effect.
    listening_limiter = RateLimiter(limit=0, window_seconds=60.0)
    sse_connect_limiter = RateLimiter(limit=30, window_seconds=60.0)
    discover_sem = asyncio.Semaphore(2)
    media_sem = asyncio.Semaphore(4)
    voice_cache: OrderedDict[str, tuple[AudioStamp, bytes]] = OrderedDict()
    voice_reads = VoiceReads()
    voice_buffer = VoiceBuffer(air)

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

    async def read_json_body(request: web.Request, *, limit: int = MAX_JSON_BODY) -> dict:
        if request.headers.get("Content-Encoding") is not None:
            exc = web.HTTPUnsupportedMediaType(
                text=json.dumps({"error": "Content-Encoding is not supported"}),
                content_type="application/json",
            )
            exc.force_close()
            raise exc
        try:
            # read(n) may return after the first TCP fragment of a WebRTC offer.
            raw = bytearray()
            async with asyncio.timeout(5.0):
                while len(raw) <= limit:
                    chunk = await request.content.read(limit + 1 - len(raw))
                    if not chunk:
                        break
                    raw.extend(chunk)
        except TimeoutError:
            exc = web.HTTPRequestTimeout(
                text=json.dumps({"error": "Request body read timed out"}),
                content_type="application/json",
            )
            exc.force_close()
            raise exc
        if len(raw) > limit:
            exc = web.HTTPRequestEntityTooLarge(
                max_size=limit,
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
            return _apply_security_headers(resp, csp=current_csp())
        except web.HTTPException as exc:
            _apply_security_headers(exc, csp=current_csp())
            raise
        except (ValueError, UnicodeDecodeError, RecursionError) as exc:
            resp = web.json_response({"error": str(exc)[:180]}, status=400)
            return _apply_security_headers(resp, csp=current_csp())
        except Exception:
            LOG.exception("Unhandled error on %s %s", request.method, request.path)
            resp = web.json_response({"error": "Internal server error"}, status=500)
            return _apply_security_headers(resp, csp=current_csp())

    app = web.Application(middlewares=[security_middleware], client_max_size=MAX_JSON_BODY)
    broadcaster = EventBroadcaster(max_subscribers=MAX_SSE_SUBSCRIBERS, max_per_client=MAX_SSE_PER_IP)
    studios: studio.Studios | None = None

    def reply_current(segment: str) -> bool:
        return store.reply_origin_current(segment, float(air.clock()), starting=True)

    def _on_air_change(ch_id: str | None, reason: str, category: str = "playback", data: dict | None = None) -> None:
        # Listener reactions update counters only. Invalidating the scene
        # here could starve a slow publisher of every frame during a show.
        if studios is not None and category != "reaction":
            studios.changed(ch_id)
            if reason == "panel_withdraw" and ch_id:
                room = studios.active.get(ch_id)
                if room and room.output:
                    room.output.check_replies(reply_current)
        broadcaster.publish(ch_id, reason, category=category, data=data, now=float(air.clock()))

    air.add_change_listener(_on_air_change)

    async def _shutdown_sse(_app: web.Application) -> None:
        air.remove_change_listener(_on_air_change)
        broadcaster.close_all()

    app.on_shutdown.append(_shutdown_sse)
    # Keep the two permission checks of a voice request out of the
    # programme listing queue. Both pipes start only on first use.
    def reader(limit, *, directory=None):
        extra = ("--notes", str(directory)) if directory is not None else ()
        child = StdioLineProcess(
            companion, name="radio-archive", logger=LOG, greeting_timeout=STATION_HANDSHAKE_TIMEOUT,
            same_names=lambda line: has_protocol(line, "radio_archive", 2),
            not_runnable="unavailable", other_names="incompatible",
            arguments=("radio-archive", "--state", str(store.state_dir), *extra),
            stream_limit=limit, retry_incomplete_greeting=True,
        )
        app.on_cleanup.append(lambda _: child.close())
        return child

    archive = reader(16 * 1024 * 1024, directory=notes)
    permissions = reader(64 * 1024)  # Just the channel and recording name. Audio stays on disk.

    async def archive_exchange(*question, connection=archive):
        line = json.dumps(question, allow_nan=False, separators=(",", ":"))
        answer = await connection.request_until(line, asyncio.get_running_loop().time() + HOST_PIPE_TIMEOUT_SECONDS)
        if isinstance(answer, ExchangeFailure):
            LOG.warning("Station archive reader failed (%s)", answer.value)
            return None
        try:
            return await asyncio.to_thread(decode_reply, answer) if isinstance(answer, bytes) else None
        except (ValueError, RecursionError):
            return None

    shelf = Artwork(archive_exchange) if notes is not None else None

    def archive_error():
        # The request can contain a submission proof and the reply can name
        # a private file. Neither belongs in a diagnostic or an HTTP error.
        LOG.warning("Station archive unavailable")
        return web.HTTPServiceUnavailable(text=json.dumps({"error": "Archive unavailable"}),
                                          content_type="application/json")

    async def published(*question, connection=archive):
        reply = await archive_exchange(*question, connection=connection)
        if not isinstance(reply, dict) or reply.keys() != {"ok"}:
            raise archive_error()
        if reply["ok"] is None:
            raise web.HTTPNotFound()
        if not isinstance(reply["ok"], dict):
            raise archive_error()
        return reply["ok"]

    def videos(identifiers) -> set[str]:
        if (not isinstance(identifiers, dict)
                or not all(HEX64_RE.fullmatch(key) and isinstance(value, str) and VIDEO_RE.fullmatch(value)
                           for key, value in identifiers.items())):
            raise archive_error()
        return set(identifiers.values())

    checks = interval_checks or IntervalChecks()
    if interval_checks is None:
        app.on_cleanup.append(lambda _: checks.close())

    def _public_stage_cue(cid: str, *, include_track: bool = False) -> dict | None:
        if hub is None or store.mode() != PlaybackMode.LIVE:
            return None
        cue = hub.stage.active_cue(cid, now=float(air.clock()))
        if cue is None:
            return None
        visual_kind = None
        visual_mime = None
        if cue.get("visual_asset"):
            meta = hub.vault.lookup_file_meta(cue["visual_asset"])
            if meta is not None:
                visual_mime = meta[1]
                visual_kind = "video" if visual_mime.startswith("video/") else "image"
        vid = video_id(cue["video_url"]) if cue.get("video_url") else None
        stage = {
            "id": cue["id"],
            "channel": cue["channel"],
            "mode": cue["mode"],
            "title": cue["title"],
            "subtitle": cue["subtitle"],
            "audio_asset": cue["audio_asset"],
            "audio_url": f"/media/{cue['audio_asset']}" if cue.get("audio_asset") else None,
            "visual_asset": cue["visual_asset"],
            "visual_url": f"/media/{cue['visual_asset']}" if cue.get("visual_asset") else None,
            "visual_kind": visual_kind,
            "visual_mime": visual_mime,
            "video_url": cue["video_url"],
            "video": vid,
            "apple_music": cue["apple_music"],
            "spotify_uri": cue["spotify_uri"],
            "show_video": bool(cue["show_video"]) and vid not in config.station.unavailable_youtube_embeds,
            "speakers": cue["speakers"],
            "chyron": cue["chyron"],
            "started": cue["started"],
            "until": cue["until"],
            "elapsed": cue.get("elapsed", 0.0),
            "remaining": cue.get("remaining", 0.0),
        }
        # Resolve the intended recording from the cue, before filtering its
        # embed. The public stage retains a link and any approved alternatives.
        if include_track and (track := stage_track(cue)):
            stage["track"] = public_track(track)
        return stage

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

    def direct_receiver(request: web.Request) -> bool:
        return (local_live and request.remote in (LOOPBACK, "::1")
                and not any(name in request.headers for name in (
                    "Forwarded", "X-Forwarded-For", "X-Forwarded-Host", "CF-Connecting-IP",
                )))

    def studio_receiver(request: web.Request) -> bool:
        # A browser using a loopback alias cannot open a socket for the
        # configured origin. Offer the console only at that origin.
        return direct_receiver(request) and request.host.lower() == parsed_allowed.netloc

    def studio_programme(cid: str, permit: Permit | None) -> studio.Programme:
        resolve_channel_id(cid, require_enabled=True)
        snapshot = air.public_on_air(cid, observe=True)
        playing = snapshot.get("playing")
        recording = None
        if permit and playing and (track := playing.get("track")):
            access = config.recording_access
            primary = store.get_track(track["id"])
            if primary and not config.last_error:
                candidates = chain(
                    [(primary, access.local_pins.get(primary["id"]))],
                    store.other_recordings(primary, access, segment_id=playing["id"]),
                )
                recording = output_master(candidates, permit, search.music_dir, hub.vault if hub else None)
        # A prepared reply can be present in the queue before the question
        # airs. Require a current, answered invitation whose host has spoken.
        reply = None
        if (permit and playing and playing.get("is_panel") is True and playing["kind"] == SegmentKind.VOICE
                and not config.last_error and reply_current(playing["id"])):
            reply = playing["id"]
        return studio.programme(config.station.name, cid, snapshot, _public_stage_cue(cid), recording,
                                panel_reply_id=reply)

    if local_live and studio_enabled:
        studios = studio.install(
            app, origin=origin_norm, direct=studio_receiver, read=studio_programme, reply_current=reply_current,
            file=_read_static_safe, resolve=lambda raw: resolve_channel_id(raw, require_enabled=True),
            clock=lambda: float(air.clock()),
            output=Output(config.data_dir, store.audio_dir, air.voice.ffmpeg),
        )

    async def handle_live_session(request: web.Request) -> web.Response:
        if not direct_receiver(request):
            raise web.HTTPNotFound()
        check_write_origin(request)
        body = await read_json_body(request, limit=live_voice.MAX_OFFER_BYTES)
        offer = live_voice.parse_offer(body)
        settings = await asyncio.to_thread(live_voice.load_settings, config.data_dir)
        if settings is live_voice.LiveFailure.DISABLED:
            raise web.HTTPNotFound()
        if isinstance(settings, live_voice.LiveFailure):
            return web.json_response({"error": settings.value}, status=503)
        resolve_channel_id(offer.channel, require_enabled=True)
        answer = await live_voice.exchange(settings, offer)
        if isinstance(answer, live_voice.LiveFailure):
            return web.json_response({"error": answer.value}, status=502)
        return web.json_response({
            "session": {"id": answer.session_id},
            "transport": {"type": "webrtc", "sdp": answer.sdp},
        }, status=201)

    async def handle_live_context(request: web.Request) -> web.Response:
        if not direct_receiver(request):
            raise web.HTTPNotFound()
        # Looking up an aired song is also available before configuring calls.
        channel = resolve_channel_id(slug(request.query.get("ch", ""), "ch"), require_enabled=True)
        return web.json_response(live_voice.station_context(air, store, channel))

    station_reads = PublicReads()
    air_reads = PublicReads()

    async def handle_station(request: web.Request) -> web.Response:
        local_features: dict[str, str] = {}
        if studios is not None and studio_receiver(request):
            local_features["studio"] = STUDIO_PATH
        if direct_receiver(request):
            voice = await asyncio.to_thread(live_voice.load_settings, config.data_dir)
            if isinstance(voice, live_voice.Settings):
                local_features["live_voice"] = "ready"
            elif voice is live_voice.LiveFailure.DISABLED:
                local_features["live_voice"] = "preview"
            elif voice is live_voice.LiveFailure.CONFIG:
                local_features["live_voice"] = "configuration"
        if receiver is not None:
            receiver.observe(request.headers, float(air.clock()), page=page)
        body = await station_reads.text(
            request, lambda: station_payload(request.query.get("ch"), local_features), direct=direct_receiver(request),
        )
        return web.json_response(text=body, headers={PAGE_HEADER: page, **package})

    async def station_payload(channel: str | None, local_features: dict[str, str]) -> dict:
        now = float(air.clock())
        st = config.station
        tz = st.tz()
        cid = resolve_channel_id(channel, require_enabled=True)
        selected = st.channel(cid)
        mode_val = store.mode().value
        is_live = mode_val == PlaybackMode.LIVE.value
        channels_out = []
        for ch in st.channels:
            if not ch.enabled:
                continue
            show, s_ts, e_ts = ch.current_show(now, tz)
            eff_host, _, _, _ = air.effective_host(ch, now, tz)
            has_schedule = bool(ch.shows)
            on_schedule = (show is not None) if has_schedule else True
            # The console loads this directory before selecting a channel.
            # Browsing it must not edit the playout of any listed station.
            cur = air.current_air(ch, now, observe=True) if is_live else None
            stage = hub.stage.active_cue(ch.id, now=now) if (is_live and cur is None and hub is not None) else None
            ch_state = (
                "live" if (is_live and (cur is not None or stage is not None))
                else ("off_schedule" if (is_live and has_schedule and not on_schedule)
                      else ("waiting" if is_live else "off"))
            )
            channels_out.append({
                "id": ch.id,
                "name": ch.name,
                "frequency": ch.frequency,
                "description": ch.description,
                "dynamic": ch.dynamic,
                "schedule_mode": ch.schedule_mode(),
                "on_schedule": on_schedule,
                "show_title": show.title if show else (stage["title"] if stage else None),
                "show_hours": (
                    f"{show.start_hour:02d}:00-{show.end_hour:02d}:00" if show else None
                ),
                "next_show": None if show else next(iter(air.schedule(ch, now, st)), None),
                "credit": (
                    (show.credit or st.participant_credit(eff_host))
                    if (show and eff_host == show.host)
                    else (st.participant_credit(eff_host) if (show or (on_schedule and eff_host)) else None)
                ),
                "state": ch_state,
                "playing_id": cur["id"] if (is_live and cur) else None,
                "playing_kind": cur["kind"] if (is_live and cur) else (stage["mode"] if stage else None),
                "playing_title": cur["title"] if (is_live and cur) else (stage["title"] if stage else None),
            })
        apple_ready = (
            apple_token_file is not None
            and await asyncio.to_thread(_read_apple_token_safe, apple_token_file) is not None
        )
        return {
            "station": {
                "name": st.name,
                "motto": st.motto,
                "timezone": st.timezone,
                "one_play_per_day": st.one_play_per_day,
                "song_cooldown_hours": st.song_cooldown_hours,
                "language": st.language,
                "country": st.country,
                "outlet": st.outlet,
                "mode": mode_val,
            },
            "capabilities": {
                "stage": hub is not None,
                "apple_music": apple_ready,
                "spotify_soloist": spotify_active,
                "local_channel": air.local_channel if spotify_active else None,
                "sse": True,
                "voice_buffer": voice_buffer.available,
                **local_features,
                "listener_report_seconds": st.listener_counts.period if st.listener_counts else None,
            },
            "selected_channel": selected.id,
            **({"weather": weather} if is_live and (weather := air.weather.catalog(selected.id, now)) else {}),
            "channels": channels_out,
            "schedule": air.public_channel_schedule(selected, now),
        }

    def stage_track(cue: dict | None) -> dict | None:
        # Match the receiver's existing stage priority. A stage audio asset
        # takes precedence over every provider. A visual overlay stays visual.
        if not cue or cue["audio_asset"]:
            return None
        if cue["spotify_uri"]:
            tid, source = cue["spotify_uri"], TrackSource.SPOTIFY
        elif cue["apple_music"]:
            tid, source = "apple:" + cue["apple_music"], TrackSource.APPLE_MUSIC
        elif cue["show_video"] and (video := video_id(cue["video_url"] or "")):
            tid, source = video, TrackSource.YOUTUBE
        else:
            return None
        return store.get_track(tid) or {"id": tid, "source": source, "title": cue["title"]}

    def music_slot(channel: str, item: dict) -> MusicSlot:
        if "started_at" in item:
            st = config.station
            slot = MusicSlot(channel, item["id"], item["started_at"], item["ends_at"],
                             st.tz(), store.interval_rotation(channel))
            if st.station_music != "on_failure" or config.last_error:
                return slot
            choice = store.listener_music_choice(slot.id)
            if choice is not True:
                # The presenter chose this specific recording. A separate
                # station grant can cover an unavailable player with speech.
                # Never consult or issue a replacement music master here.
                if choice is False and st.listener_promos_for_originals and st.listener_promos:
                    spoken = replace(slot, fallback=ListenerFallback(promos_only=True))
                    if next(listener_promos(spoken), None):
                        return spoken
                return slot
            now = float(air.clock())
            reserved = air.pending_music(channel, now)
            if issued := store.listener_interval(slot.id):
                # The same segment can cross into a new rotation. A booking
                # made since the first GET takes precedence over a later one.
                booked = reserved | store.scheduled_tracks(channel)
                if issued[0] in expand(store, st, booked, set()).originals:
                    # Booking this master does not withdraw independently approved speech.
                    if st.listener_promos:
                        return replace(slot, fallback=ListenerFallback(promos_only=True))
                    return slot
                return replace(slot, fallback=ListenerFallback(issued=issued))
            fallback = ListenerFallback.for_song(store, st, air.breaks, channel, now, reserved)
            return replace(slot, fallback=fallback, as_of=now)
        return MusicSlot(channel, item["id"], item["started"], item["until"], config.station.tz())

    def active_music():
        if store.mode() != PlaybackMode.LIVE:
            return
        now = float(air.clock())
        for ch in config.station.channels:
            if not ch.enabled:
                continue
            seg = air.current_air(ch, now)
            if seg:
                if seg.get("track"):
                    yield music_slot(ch.id, seg), seg["track"]
            elif hub:
                cue = hub.stage.active_cue(ch.id, now=now)
                if tr := stage_track(cue):
                    yield music_slot(ch.id, cue), tr

    def active_recordings():
        access = config.recording_access
        for _, track in active_music():
            yield track, access.local_pins.get(track["id"])
            yield from store.other_recordings(track, access)

    def permits_interval(slot: MusicSlot) -> bool:
        policy = config.station.station_music
        return bool(not config.last_error and config.data_dir and
                    (policy is True if slot.fallback is None else policy == "on_failure"))

    def listener_promos(slot: MusicSlot):
        """Only explicitly cleared speech for this approved, currently playing song."""
        st, reel = config.station, air.breaks
        if (not st.listener_promos or slot.fallback is None or not permits_interval(slot)
                or not reel or reel.suspended or air.breaks_error):
            return
        recent = store.recent_notices(slot.channel, slot.start - st.notice_repeat_seconds)
        for digest in st.listener_promos:
            name = f"station-{digest}.mp3"
            clip = reel.by_filename.get(name)
            if (not clip or clip.rotation.kind != "promo" or clip.music_after is not None or name in recent
                    or clip.duration > slot.end - slot.start
                    or not clip.rotation.eligible(slot.channel, slot.start, slot.tz, slot.end - slot.start)
                    or not reel.cached(name)):
                continue
            resource = identity("listener-promo", slot.channel, slot.id, digest)
            yield resource, digest, clip

    async def selected_interval(slot: MusicSlot, *, snapshot=False):
        if not permits_interval(slot) or (slot.fallback and slot.fallback.promos_only):
            return None

        def is_slot_current(expected=slot):
            return permits_interval(expected) and any(now == expected for now, _ in active_music())

        def refresh():
            if is_slot_current():
                air.notify_change(slot.channel, "interval_ready")

        return await checks.select(
            config.data_dir, slot,
            refresh=refresh if snapshot else None,
            is_current=is_slot_current,
        )

    async def snapshot(cid: str):
        payload = air.public_on_air(cid)
        if payload["state"] == "waiting" and await air.wait_for_turnover(cid, payload["now"]):
            resolve_channel_id(cid, require_enabled=True)
            payload = air.public_on_air(cid)
        slot = payload.get("playing")
        # The queued segment's id, or None for a stage cue: it has no segment,
        # so no host named its recordings on other services.
        segment_id = slot["id"] if slot else None
        if hub is not None:
            standalone = payload["state"] in ("waiting", "off_schedule")
            stage = _public_stage_cue(cid, include_track=standalone)
            payload["stage"] = stage
            if stage is not None and standalone:
                payload["state"] = "live"
                if stage.get("track"):
                    slot, segment_id = stage, None
        if not slot or not slot.get("track") or slot["remaining"] <= 0:
            return payload, None, None
        return payload, slot, segment_id

    async def handle_on_air(request: web.Request) -> web.Response:
        body = await air_reads.text(
            request, lambda: air_payload(request.query.get("ch"), request.query.get("cue")),
            direct=direct_receiver(request),
        )
        return web.json_response(text=body)

    async def air_payload(channel: str | None, qid: str | None) -> dict:
        cid = resolve_channel_id(channel, require_enabled=True)
        payload, slot, _ = await snapshot(cid)
        # A short interjection can end within two HTTP round trips. Only a
        # receiver checking this exact question needs its bytes in the poll.
        if qid and (question := payload.get("playing")) and question["id"] == qid:
            cue = question.get("backchannel")
            if cue and (url := cue.get("audio_url")):
                name = url.removeprefix("/voice/")
                loaded = await asyncio.to_thread(_read_voice_safe, store.audio_dir, name, max_bytes=MAX_BUFFER_BYTES)
                # A withdrawal, rollover or changed file during I/O invalidates
                # the original authorization, including the caption and URL.
                payload, slot, _ = await snapshot(cid)
                current = payload.get("playing")
                if (loaded and current and current["id"] == qid and current.get("backchannel") == cue
                        and _stat_voice_safe(store.audio_dir, name) == loaded[0]):
                    current["backchannel"]["audio_base64"] = base64.b64encode(loaded[1]).decode("ascii")
        if slot:
            window = music_slot(cid, slot)
            interval = await selected_interval(window, snapshot=True)
            # The slot or its authority can change during the disk read.
            payload, current, segment_id = await snapshot(cid)
            if current and ((replacement := music_slot(cid, current)) != window
                            or (interval and not replacement.fits_credit(interval.music_after))):
                # A different receiver can already have pinned this song.
                # Give the replacement its own check and readiness cue.
                window = replacement
                interval = await selected_interval(window, snapshot=True)
                payload, current, segment_id = await snapshot(cid)
            if current:
                track = current["track"]
                access = config.recording_access
                if track["id"] in access.unavailable_youtube_embeds:
                    # The receiver uses video for playback and url for the
                    # original link. Never change the selection or clock.
                    track["video"] = None
                alternatives = [public_track(t) for t, _ in
                                store.other_recordings(track, access, segment_id=segment_id)]
                if alternatives:
                    track["alternatives"] = alternatives
                schedule_resolution(cid, track.get("id"))
                live_slot = music_slot(cid, current)
                if permits_interval(live_slot):
                    if live_slot.fallback is not None:
                        # Old players loop announced intervals. This mode needs
                        # a receiver that can stop at the first end of file.
                        if (live_slot != window or checks.checking(config.data_dir, live_slot)
                                or (interval and not live_slot.fits_credit(interval.music_after))):
                            current["station_fallback_pending"] = True
                        else:
                            current["station_fallback"] = interval.public() if interval else None
                            # A stable draw within one song and a different order on the next.
                            promos = sorted(listener_promos(live_slot))
                            if promos:
                                current["station_promos"] = [
                                    dict(audio_url=f"/interval/{resource}.mp3", title=clip.title, seconds=clip.duration)
                                    for resource, _, clip in promos
                                ]
                    elif interval and live_slot == window:
                        # Older receivers seek into station_music at the live song offset.
                        key = "announced_interval" if interval.music_after is not None else "station_music"
                        current[key] = interval.public()
                    elif checks.checking(config.data_dir, live_slot):
                        current["station_music_pending"] = True
        for qseg in store.queued_segments(cid, limit=5):
            if qseg.get("track_id"):
                schedule_resolution(cid, qseg["track_id"])
                break
        if spotify_active and spotify is not None and cid == air.local_channel:
            if ended := spotify.ended_native_attempt():
                payload["soloist_ended"] = ended
        voice_buffer.describe(cid, payload)
        return payload

    async def handle_stage(request: web.Request) -> web.Response:
        cid = resolve_channel_id(request.query.get("ch"), require_enabled=True)
        mode_val = store.mode().value
        return web.json_response({
            "channel": cid,
            "mode": mode_val,
            "stage": _public_stage_cue(cid),
        })

    async def handle_channel_schedule(request: web.Request) -> web.Response:
        now = float(air.clock())
        st = config.station
        tz = st.tz()
        cid = resolve_channel_id(request.match_info.get("channel_id"), require_enabled=True)
        ch = st.channel(cid)
        show, _, _ = ch.current_show(now, tz)
        on_schedule = (show is not None) if ch.shows else True
        return web.json_response({
            "channel": ch.id,
            "name": ch.name,
            "frequency": ch.frequency,
            "schedule_mode": ch.schedule_mode(),
            "on_schedule": on_schedule,
            "timezone": st.timezone,
            "schedule": air.public_channel_schedule(ch, now),
        })

    async def handle_health(request: web.Request) -> web.Response:
        now = float(air.clock())
        st = config.station
        hb = air.heartbeat_summary(now)
        mode_val = store.mode().value
        is_live = mode_val == PlaybackMode.LIVE.value
        enabled = [ch for ch in st.channels if ch.enabled]
        live_count = 0
        if is_live:
            for ch in enabled:
                if air.current_air(ch, now) or (
                    hub is not None and hub.stage.active_cue(ch.id, now=now) is not None
                ):
                    live_count += 1
        hb_age = hb["heartbeat_age_s"]
        hb_ok = (hb_age <= HEARTBEAT_STALE_SECONDS) if hb_age is not None else (hb["started_age_s"] <= HEARTBEAT_STALE_SECONDS)
        config_ok = config.last_error is None
        healthy = config_ok and hb_ok
        payload = {
            "status": "ok" if healthy else "degraded",
            "mode": mode_val,
            "config_ok": config_ok,
            "channels_enabled": len(enabled),
            "channels_live": live_count,
            "heartbeat_age_s": hb_age,
            "last_tick_ms": hb["last_tick_ms"],
            "signals_pending": store.pending_signals_count(),
            "sse_subscribers": broadcaster.subscriber_count,
            "recording_decider": bool(search.has_recording_decider()) if hasattr(search, "has_recording_decider") else False,
        }
        return web.json_response(payload, status=200 if healthy else 503)

    async def handle_events(request: web.Request) -> web.StreamResponse:
        ip = client_ip(request)
        if not sse_connect_limiter.allow(ip):
            return web.json_response({"error": "Too many event stream connections"}, status=429)
        cid = resolve_channel_id(request.query.get("ch"), require_enabled=True)
        q, cap_err = broadcaster.subscribe(cid, client_key=ip)
        if q is None:
            if cap_err == "ip_cap":
                return web.json_response({"error": "Too many concurrent streams from this client"}, status=429)
            return web.json_response({"error": "Too many event subscribers"}, status=503)
        stream_resp = web.StreamResponse(
            status=200,
            headers={
                "Content-Type": "text/event-stream; charset=utf-8",
                "Cache-Control": "no-cache, no-store, no-transform",
                "X-Accel-Buffering": "no",
            },
        )
        _apply_security_headers(stream_resp, csp=current_csp())
        try:
            await asyncio.wait_for(stream_resp.prepare(request), timeout=MEDIA_WRITE_TIMEOUT)
            hello = json.dumps({"channel": cid, "mode": store.mode().value}, separators=(",", ":"))
            await asyncio.wait_for(
                stream_resp.write(f"event: hello\ndata: {hello}\n\n".encode("utf-8")),
                timeout=MEDIA_WRITE_TIMEOUT,
            )
            check_at = time.monotonic() + sse_keepalive_seconds
            while True:
                try:
                    ev = await asyncio.wait_for(q.get(), timeout=sse_keepalive_seconds)
                except TimeoutError:
                    ev = {}
                if ev is None:
                    stream_resp.force_close()
                    break
                closing = False
                if not ev or ev.get("category") == "config" or time.monotonic() >= check_at:
                    check_at = time.monotonic() + sse_keepalive_seconds
                    closing = not any(ch.enabled and ch.id == cid for ch in config.station.channels)
                    if closing:
                        ev = {"channel": cid, "category": "config", "reason": "channel_disabled"}
                frame = (f"event: cue\ndata: {json.dumps(ev, separators=(',', ':'))}\n\n".encode("utf-8")
                         if ev else b": keepalive\n\n")
                await asyncio.wait_for(stream_resp.write(frame), timeout=MEDIA_WRITE_TIMEOUT)
                if closing:
                    break
        except (TimeoutError, ConnectionError, OSError):
            stream_resp.force_close()
            if request.transport is not None:
                request.transport.close()
        except asyncio.CancelledError:
            stream_resp.force_close()
            if request.transport is not None:
                request.transport.close()
            raise
        except Exception:
            LOG.warning("SSE stream closed with unexpected error on %s", request.path, exc_info=True)
            stream_resp.force_close()
            if request.transport is not None:
                request.transport.close()
        finally:
            broadcaster.unsubscribe(q)
        return stream_resp

    async def _stream_ranged_file(
        request: web.Request,
        *,
        total: int,
        content_type: str,
        extra_headers: dict[str, str],
        read_slice,
        authorized,
        on_first_read=None,
    ) -> web.StreamResponse:
        """Serve full (200) or partial (206) bytes in bounded 256 KiB chunks.

        Acquires media_sem only around each bounded disk read (never across network writes)
        so slow clients cannot starve station media streaming and Range: bytes=0- never OOMs.
        """
        async def checked_read(first: int, last: int) -> bytes | None:
            async with media_sem:
                if not authorized():
                    return None
                data = await asyncio.to_thread(read_slice, first, last)
                if data is None or len(data) != last - first + 1 or not authorized():
                    return None
            # Never hold a streaming permit during a listener catalog scan.
            if on_first_read and request.method == "GET" and first == start and not await on_first_read():
                return None
            return data

        range_hdr = request.headers.get("Range")
        if range_hdr:
            parsed = _parse_range(range_hdr, total)
            if parsed is None:
                resp = web.Response(status=416)
                resp.headers["Content-Range"] = f"bytes */{total}"
                resp.headers.update(extra_headers)
                return resp
            start, end = parsed
            status = 206
            resp_headers = {
                **extra_headers,
                "Content-Range": f"bytes {start}-{end}/{total}",
            }
        else:
            start, end = 0, total - 1
            status = 200
            resp_headers = dict(extra_headers)

        length = end - start + 1
        if request.method == "HEAD":
            probe = await checked_read(start, start)
            if probe is None or len(probe) != 1:
                raise web.HTTPNotFound()
            head_resp = web.StreamResponse(status=status, headers={
                "Content-Type": content_type,
                "Content-Length": str(length),
                **resp_headers,
            })
            _apply_security_headers(head_resp, csp=current_csp())
            try:
                await asyncio.wait_for(head_resp.prepare(request), timeout=MEDIA_WRITE_TIMEOUT)
                await asyncio.wait_for(head_resp.write_eof(), timeout=MEDIA_WRITE_TIMEOUT)
            except (TimeoutError, ConnectionError, OSError):
                head_resp.force_close()
                if request.transport is not None:
                    request.transport.close()
            except asyncio.CancelledError:
                head_resp.force_close()
                if request.transport is not None:
                    request.transport.close()
                raise
            except Exception:
                LOG.exception("Unexpected error during HEAD response for %s", request.path)
                head_resp.force_close()
                if request.transport is not None:
                    request.transport.close()
            return head_resp

        chunk_size = MEDIA_CHUNK_BYTES
        if length <= chunk_size:
            body = await checked_read(start, end)
            if body is None or len(body) != length:
                raise web.HTTPNotFound()
            resp = web.Response(status=status, body=body, content_type=content_type)
            resp.headers.update(resp_headers)
            return resp

        first_end = min(end, start + chunk_size - 1)
        first = await checked_read(start, first_end)
        if first is None or len(first) != (first_end - start + 1):
            raise web.HTTPNotFound()

        stream_resp = web.StreamResponse(status=status, headers={
            "Content-Type": content_type,
            "Content-Length": str(length),
            **resp_headers,
        })
        _apply_security_headers(stream_resp, csp=current_csp())
        try:
            await asyncio.wait_for(stream_resp.prepare(request), timeout=MEDIA_WRITE_TIMEOUT)
            await asyncio.wait_for(stream_resp.write(first), timeout=MEDIA_WRITE_TIMEOUT)
            pos = start + len(first)
            while pos <= end:
                chunk_end = min(end, pos + chunk_size - 1)
                expected_chunk_len = chunk_end - pos + 1
                part = await checked_read(pos, chunk_end)
                if part is None or len(part) != expected_chunk_len:
                    stream_resp.force_close()
                    if request.transport is not None:
                        request.transport.close()
                    return stream_resp
                await asyncio.wait_for(stream_resp.write(part), timeout=MEDIA_WRITE_TIMEOUT)
                pos += len(part)
            await asyncio.wait_for(stream_resp.write_eof(), timeout=MEDIA_WRITE_TIMEOUT)
        except (TimeoutError, ConnectionError, OSError):
            stream_resp.force_close()
            if request.transport is not None:
                request.transport.close()
        except asyncio.CancelledError:
            stream_resp.force_close()
            if request.transport is not None:
                request.transport.close()
            raise
        except Exception:
            LOG.exception("Unexpected error during media stream for %s", request.path)
            stream_resp.force_close()
            if request.transport is not None:
                request.transport.close()
        return stream_resp

    async def handle_interval(request: web.Request) -> web.StreamResponse:
        digest = request.match_info["digest"]
        if not HEX64_RE.fullmatch(digest) or store.mode() != PlaybackMode.LIVE:
            raise web.HTTPNotFound()
        # A different channel's cold catalog must not block an advertised
        # recording. Revalidate the chosen file and slot in either order.
        windows = [window for window, _ in active_music()]
        for window in windows:
            for resource, pin, clip in listener_promos(window):
                if resource != digest:
                    continue
                # Recheck the active song, reel and station permission after the read.
                # A feature is never a second song or a listener music debit.
                loaded = await asyncio.to_thread(_read_voice_safe, store.audio_dir, clip.filename)
                if (loaded is None or hashlib.sha256(loaded[1]).hexdigest() != pin
                        or not any((resource, pin, clip) in listener_promos(now) for now, _ in active_music())):
                    raise web.HTTPNotFound()
                return voice_response(request, loaded[1])
        windows.sort(key=lambda slot: not checks.matches(config.data_dir, slot, digest))
        for window in windows:
            # Another channel may have rolled over or pinned a file while
            # we waited on the previous read. Never scan a stale snapshot.
            if not any(now == window for now, _ in active_music()):
                continue
            interval = await selected_interval(window)
            if not interval or (interval.resource or interval.digest) != digest:
                continue
            def current():
                if not permits_interval(window):
                    return None
                for slot, _ in active_music():
                    if slot == window:
                        return slot
                    # Another listener may have pinned this master or the
                    # studio may have reserved a different recording mid-read.
                    if (window.fallback and slot.fallback and replace(slot, fallback=window.fallback) == window
                            and slot.fallback.accepts(interval.original, interval.digest)):
                        return slot
                return None

            async def issue():
                checked = current()
                if not checked:
                    return False
                if interval.original in checked.fallback.after_excerpt:
                    checked = await checks.confirm_fallback(config.data_dir, interval, current)
                with store.transaction():
                    latest = current()
                    if not latest:
                        return False
                    previous = store.listener_interval(window.id)
                    if previous and previous != (interval.original, interval.digest):
                        return False
                    if not previous and latest != checked:
                        return False
                    now = float(air.clock())
                    if now + interval.music_after >= window.end:
                        # An existing receiver can still finish a range read.
                        return previous is not None
                    # Continuous channels may admit another listener after midnight.
                    store.issue_listener_interval(window.id, interval.original, interval.digest, now, interval.music_after)
                    return True

            if not current():
                continue
            return await _stream_ranged_file(
                request, total=interval.size, content_type="audio/mpeg",
                extra_headers={"Accept-Ranges": "bytes", "Cache-Control": "no-store"},
                read_slice=interval.read_slice, authorized=current,
                on_first_read=issue if window.fallback is not None else None,
            )
        raise web.HTTPNotFound()

    async def handle_media(request: web.Request) -> web.StreamResponse:
        if hub is None or store.mode() != PlaybackMode.LIVE:
            raise web.HTTPNotFound()
        asset_id = request.match_info.get("asset_id", "")
        if not HEX64_RE.fullmatch(asset_id):
            raise web.HTTPNotFound()
        def active_asset():
            if store.mode() != PlaybackMode.LIVE:
                return False
            enabled = {ch.id for ch in config.station.channels if ch.enabled}
            return (asset_id in hub.stage.active_asset_ids(enabled, now=float(air.clock()))
                    or any(tr["id"] == f"vault:{asset_id}" for tr, _ in active_recordings()))

        if not active_asset():
            raise web.HTTPNotFound()
        meta = hub.vault.lookup_file_meta(asset_id)
        if meta is None:
            raise web.HTTPNotFound()
        filename, content_type, total = meta
        if total <= 0:
            raise web.HTTPNotFound()
        extra_headers = {"Accept-Ranges": "bytes", "Cache-Control": "no-store"}
        if content_type == "image/svg+xml":
            extra_headers["Content-Security-Policy"] = SVG_SANDBOX_CSP
        return await _stream_ranged_file(
            request,
            total=total,
            content_type=content_type,
            extra_headers=extra_headers,
            read_slice=lambda s, e: hub.vault.verify_and_read_slice(filename, total, asset_id, s, e),
            authorized=active_asset,
        )

    async def handle_local_track(request: web.Request) -> web.StreamResponse:
        if store.mode() != PlaybackMode.LIVE or search.music_dir is None:
            raise web.HTTPNotFound()
        track_id = request.match_info.get("track_id", "")
        if not LOCAL_TRACK_ID_RE.fullmatch(track_id):
            raise web.HTTPNotFound()
        def active_local():
            return next(((str(tr["local_path"]), pin) for tr, pin in active_recordings()
                         if tr["id"] == track_id and tr.get("local_path")), None)

        selected = active_local()
        if not selected:
            raise web.HTTPNotFound()
        local_path, pin = selected
        master = LocalMaster(pin) if pin else None
        music_dir = search.music_dir
        async with media_sem:
            probed = await asyncio.to_thread(_read_local_track_slice_safe, music_dir, local_path, master=master)
        if probed is None:
            raise web.HTTPNotFound()
        total, content_type, _ = probed
        extra_headers = {"Accept-Ranges": "bytes", "Cache-Control": "no-store"}

        def _read_local(s: int, e: int) -> bytes | None:
            res = _read_local_track_slice_safe(music_dir, local_path, s, e, expected_total=total, master=master)
            return res[2] if res is not None else None

        return await _stream_ranged_file(
            request,
            total=total,
            content_type=content_type,
            extra_headers=extra_headers,
            read_slice=_read_local, authorized=lambda: active_local() == selected,
        )

    async def handle_apple_token(request: web.Request) -> web.Response:
        if apple_token_file is None or store.mode() != PlaybackMode.LIVE:
            raise web.HTTPNotFound()
        if not apple_token_limiter.allow(client_ip(request)):
            return web.json_response({"error": "rate_limited"}, status=429)
        tok = await asyncio.to_thread(_read_apple_token_safe, apple_token_file)
        if tok is None:
            raise web.HTTPNotFound()
        return web.json_response({"token": tok})

    async def handle_on_air_apple_song(request: web.Request) -> web.Response:
        if not apple_resolve_limiter.allow(client_ip(request)):
            return web.json_response({"error": "rate_limited"}, status=429)
        cid = resolve_channel_id(request.query.get("ch"), require_enabled=True)
        segment = (request.query.get("segment") or "").strip()
        if not segment or len(segment) > 128:
            return web.json_response({"error": "Invalid segment"}, status=400)
        raw_sf = request.query.get("storefront")
        if raw_sf is None or raw_sf == "":
            sf = config.station.country
        else:
            sf = raw_sf.strip()
            if not (len(sf) == 2 and sf.isascii() and sf.isalpha()):
                return web.json_response({"error": "Invalid storefront"}, status=400)
        sf_upper = sf.upper()
        sf_lower = sf.lower()
        raw_exclude = request.query.get("exclude")
        if raw_exclude is not None and raw_exclude != "":
            if not APPLE_SONG_RE.fullmatch(raw_exclude):
                return web.json_response({"error": "Invalid exclude"}, status=400)
            exclude: str | None = raw_exclude
        else:
            exclude = None

        _, slot, segment_id = await snapshot(cid)
        if not slot or not slot.get("track") or slot.get("id") != segment:
            return web.json_response({
                "apple_song": None,
                "seconds": None,
                "storefront": sf_lower,
                "active": False,
            })

        track_id = slot["track"].get("id")
        full_track = (
            store.get_track(track_id) if isinstance(track_id, str) and track_id else None
        ) or slot["track"]
        isrc_hint = normalize_isrc(full_track.get("isrc"))
        station_cc = config.station.country.upper()
        if sf_upper == station_cc and full_track.get("source") == TrackSource.APPLE_MUSIC:
            own_aid = full_track.get("apple_song") or (
                full_track["id"].removeprefix("apple:")
                if isinstance(full_track.get("id"), str) and full_track["id"].startswith("apple:")
                else None
            )
            if isinstance(own_aid, str) and APPLE_SONG_RE.fullmatch(own_aid) and own_aid != exclude:
                return web.json_response({
                    "apple_song": own_aid,
                    "seconds": full_track.get("seconds"),
                    "storefront": sf_lower,
                    "active": True,
                })
        for alt, _ in store.other_recordings(full_track, config.recording_access, segment_id=segment_id):
            if not isrc_hint:
                isrc_hint = normalize_isrc(alt.get("isrc"))
            if sf_upper == station_cc and alt.get("source") == TrackSource.APPLE_MUSIC:
                aid = alt.get("apple_song") or (
                    alt["id"].removeprefix("apple:")
                    if isinstance(alt.get("id"), str) and alt["id"].startswith("apple:")
                    else None
                )
                if isinstance(aid, str) and APPLE_SONG_RE.fullmatch(aid) and aid != exclude:
                    return web.json_response({
                        "apple_song": aid,
                        "seconds": alt.get("seconds"),
                        "storefront": sf_lower,
                        "active": True,
                    })

        resolved = await search.resolve_apple_song_for_storefront_async(
            full_track,
            country=sf_upper,
            isrc_hint=isrc_hint,
            exclude_song_id=exclude,
        )
        schedule_resolution(cid, full_track.get("id"))
        if resolved is not None:
            return web.json_response({
                "apple_song": resolved["apple_song"],
                "seconds": resolved.get("seconds"),
                "storefront": sf_lower,
                "active": True,
            })
        return web.json_response({
            "apple_song": None,
            "seconds": None,
            "storefront": sf_lower,
            "active": True,
        })

    async def handle_spotify_sync(request: web.Request) -> web.Response:
        if not spotify_active or spotify is None:
            raise web.HTTPNotFound()
        check_write_origin(request)
        if store.mode() != PlaybackMode.LIVE:
            raise ValueError("Station is not live")
        body = await read_json_body(request)
        raw_uri = body.get("uri")
        sync_key = body.get("key")
        raw_force = body.get("force", False)
        if not isinstance(raw_force, bool):
            raise ValueError("force must be a boolean")
        if sync_key is not None and (not isinstance(sync_key, str) or not sync_key.strip() or len(sync_key) > 128):
            raise ValueError("key must be a non-empty string up to 128 chars")
        if raw_uri is None:
            cid = resolve_channel_id(body.get("channel"), require_enabled=True)
            cur = air.current_air(config.station.channel(cid), float(air.clock()))
            tr = cur.get("track") if cur else None
            if tr and tr.get("source") == "spotify":
                raw_uri = tr.get("id")
                sync_key = sync_key or f"seg:{cur['id']}"
            elif hub is not None:
                cue = hub.stage.active_cue(cid, now=float(air.clock()))
                if cue and cue.get("spotify_uri"):
                    raw_uri = cue["spotify_uri"]
                    sync_key = sync_key or f"cue:{cue['id']}"
        uri = spotify_track_uri(raw_uri) if isinstance(raw_uri, str) else None
        if not uri:
            raise ValueError("No active or valid Spotify track URI")
        if raw_force:
            result = await asyncio.to_thread(spotify.sync, sync_key or uri, uri, force=True)
        else:
            result = await asyncio.to_thread(spotify.sync, sync_key or uri, uri)
        return web.json_response(result)

    async def handle_spotify_stop(request: web.Request) -> web.Response:
        if not spotify_active or spotify is None:
            raise web.HTTPNotFound()
        check_write_origin(request)
        body = await read_json_body(request)
        req_ch = body.get("channel")
        if (isinstance(req_ch, str) and req_ch.strip()
                and air.local.playing_channel == air.local_channel
                and req_ch.strip() != air.local_channel):
            return web.json_response({"stopped": False, "reason": "different_channel"})
        result = await asyncio.to_thread(spotify.stop, again=True)
        return web.json_response(result)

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
        rows = store.playlist(cid, limit=limit, before=before, now=float(air.clock()))
        items = []
        for seg in rows:
            tr = public_track(seg.get("track"))
            items.append({
                "id": seg["id"],
                "channel": seg["channel"],
                "title": seg["song_title"],
                "performer": seg["performer"],
                "speaker": seg["speaker_name"],
                "listen_for": seg["text"],
                "station_original": seg["music_at"] is not None,
                "started_at": seg["started_at"],
                "duration": seg["duration"],
                "track": tr,
            })
        next_before = items[-1]["started_at"] if items else None
        await add_covers(items)
        return web.json_response({"channel": cid, "items": items, "next_before": next_before})

    async def add_covers(items: list[dict]) -> None:
        songs = [item for item in items if item.get("track")]
        if shelf is None or not songs:
            return
        try:
            ids = await published("identifiers", [item["id"] for item in songs])
            images, _ = await shelf.artwork(videos(ids), None, float(air.clock()))
        except web.HTTPServiceUnavailable:
            # A playlist is still useful without its optional artwork.
            return
        for item in songs:
            if cover := images.get(ids.get(item["id"])):
                item["cover"] = cover

    async def handle_notes(request: web.Request) -> web.Response:
        if not notes_limiter.allow(client_ip(request)):
            return web.json_response({"error": "Slow down"}, status=429)
        segment = request.match_info["segment"]
        first = float(air.clock())

        async def current(now: float):
            enabled = [ch.id for ch in config.station.channels if ch.enabled]
            found = await published("song", now, segment, enabled)
            if (found.keys() != {"channel", "video", "isrc", "page"} or found["channel"] not in enabled
                    or not isinstance(found["page"], dict) or found["page"].get("segment") != segment
                    or found["page"].keys() != {"segment", "title", "performer", "cover", "story", "artist", "plays"}
                    or found["page"]["cover"] is not None or found["page"]["artist"] is not None):
                raise archive_error()
            resolve_channel_id(found["channel"], require_enabled=True)
            video, isrc = found["video"], found["isrc"]
            if ((video is not None and (not isinstance(video, str) or not VIDEO_RE.fullmatch(video)))
                    or isrc != normalize_isrc(isrc)):
                raise archive_error()
            return found["channel"], (video, isrc), found["page"]

        channel, song, page = await current(first)
        video, isrc = song
        if shelf is not None and (video or isrc):
            images, artist = await shelf.artwork({video} if video else set(), isrc, first)
            # No introduction read before the shelf lookup survives that I/O.
            latest, recording, page = await current(max(first, float(air.clock())))
            if (channel, song) == (latest, recording):
                page.update(cover=images.get(video), artist=artist)
        return web.json_response(page)

    async def handle_notes_picture(request: web.Request) -> web.Response:
        if not picture_limiter.allow(client_ip(request)):
            return web.json_response({"error": "Slow down"}, status=429)
        if shelf is None:
            raise web.HTTPNotFound()
        opened = float(air.clock())
        found = await shelf.picture(request.match_info["key"], opened)
        if found is None:
            raise web.HTTPNotFound()
        mime, body, expires = found
        # A clock correction during a slow read cannot extend a browser's lease.
        remaining = expires - max(opened, float(air.clock()))
        if remaining <= 0:
            raise web.HTTPNotFound()
        seconds = min(PICTURE_CACHE_SECONDS, math.floor(remaining))
        return web.Response(body=body, content_type=mime,
                            headers={"Cache-Control": f"public, max-age={seconds}"})

    async def handle_scripts(request: web.Request) -> web.Response:
        cid = resolve_channel_id(request.query.get("ch"), require_enabled=True)
        limit_raw = request.query.get("limit", "25")
        try:
            limit = max(1, min(int(limit_raw), 60))
        except ValueError:
            raise ValueError("Invalid limit")
        kind = request.query.get("kind", "all").strip().lower()
        if kind not in ("all", "voice", "spot"):
            raise ValueError("kind must be 'all', 'voice', or 'spot'")
        before = None
        if "before" in request.query and request.query["before"]:
            try:
                before = float(request.query["before"])
            except ValueError:
                raise ValueError("Invalid before timestamp")
            if not math.isfinite(before):
                raise ValueError("before timestamp must be finite")
        st = config.station
        rows = store.script_history(
            cid,
            limit=limit + 1,
            before=before,
            before_id=request.query.get("before_id"),
            kind=None if kind == "all" else kind,
        )
        items = []
        roles = store.segment_roles([seg["id"] for seg in rows[:limit]])
        for seg in rows[:limit]:
            role = roles.get(seg["id"])
            items.append({
                "id": seg["id"],
                "channel": seg["channel"],
                "kind": seg["kind"],
                "is_panel": bool(seg["is_panel"]),
                "is_newsroom": role == "newsroom",
                "is_standby": role == "standby",
                "speaker": seg["speaker_name"] or st.participant_credit(seg["speaker"]),
                "title": seg["title"],
                "text": seg["text"],
                "started_at": seg["started_at"],
                "duration": float(seg["duration"]),
                "thread_id": seg["thread_id"],
                "source": store.bulletin_source(seg["id"]),
            })
        cursor = items[-1] if len(rows) > limit else None
        return web.json_response({
            "channel": cid,
            "kind": kind,
            "items": items,
            "next_before": cursor["started_at"] if cursor else None,
            "next_before_id": cursor["id"] if cursor else None,
        })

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
        raw_q = request.query.get("q", "").strip()[:1024]
        if not raw_q:
            return web.json_response({"items": []})
        if (
            video_id(raw_q)
            or spotify_track_uri(raw_q)
            or apple_song_id(raw_q)
            or soundcloud_track_url(raw_q)
        ):
            q = raw_q
        else:
            q = raw_q[:160]
        try:
            limit = max(1, min(int(request.query.get("limit", "8")), 12))
        except ValueError:
            raise ValueError("Invalid limit")
        gaps = Gaps()
        async with discover_sem:
            items = await search.discover_public(q, limit=limit, country=config.station.country, gaps=gaps)
        if not items and gaps.unanswered:
            return web.json_response({"error": "A music service did not answer"}, status=503)
        return web.json_response({"items": [public_track(item) for item in items]})

    async def handle_request(request: web.Request) -> web.Response:
        check_write_origin(request)
        ip = client_ip(request)
        if not req_limiter.allow(ip):
            return web.json_response({"error": "Too many requests; try again in a minute"}, status=429)
        body = await read_json_body(request)
        cid = resolve_channel_id(body.get("channel"), require_enabled=True)
        submission_id = body.get("submission_id")
        if "submission_id" in body and not isinstance(submission_id, str):
            raise ValueError("submission_id must be a string")
        receipt_only = body.get("receipt_only", False)
        if not isinstance(receipt_only, bool):
            raise ValueError("receipt_only must be a boolean")
        if receipt_only and submission_id is None:
            raise ValueError("receipt_only requires a submission_id")
        now = float(air.clock())
        show, _, _ = config.station.channel(cid).current_show(now, config.station.tz())
        accepting = show is None or show.format is not SlotFormat.READING

        def reading_closed() -> web.Response:
            # A waiting request also holds back the station's timed clips (RFC #59600).
            return web.json_response(
                {"error": "Requests are closed while the station reads a book", "reason": "reading_programme"},
                status=409,
            )

        if not accepting and submission_id is None:
            return reading_closed()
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
            raw_q = raw_query.strip()
            if len(raw_q) > 1024:
                raise ValueError("query is too long")
            vid_from_hidden = video_id(raw_video) if raw_video else None
            vid_from_query = video_id(raw_q) if raw_q else None
            sp_uri = spotify_track_uri(raw_q) if raw_q else None
            ap_id = apple_song_id(raw_q) if raw_q else None
            sc_url = soundcloud_track_url(raw_q) if raw_q else None
            if sp_uri:
                query_text = sp_uri
            elif ap_id:
                query_text = f"https://music.apple.com/us/song/{ap_id}"
            elif sc_url:
                query_text = plain(sc_url, 240)
            elif vid_from_hidden:
                q_clean = plain(raw_q, 160) if raw_q and len(raw_q) <= 160 else ""
                if q_clean and vid_from_hidden not in q_clean:
                    query_text = plain(f"{q_clean[:144].strip()} ({vid_from_hidden})", 160)
                else:
                    query_text = vid_from_hidden
            elif vid_from_query:
                query_text = vid_from_query
            elif raw_q:
                query_text = plain(raw_q, 160)
            else:
                raise ValueError("Provide a song query, verified track_id, or Spotify/Apple/YouTube/SoundCloud link")

        result = store.submit_listener_request(
            ListenerSubmission(cid, listener, query_text, note, track_id),
            submission_id=submission_id, accepting=accepting and not receipt_only, now=now,
            notify=lambda row: air.notify_listener_request(cid, row, now),
        )
        if result is RequestRefusal.CLOSED:
            if receipt_only:
                return web.json_response(
                    {"error": "No receipt yet for this submission", "reason": "receipt_not_found"}, status=404,
                )
            return reading_closed()
        if result is RequestRefusal.FULL:
            return web.json_response({"error": "Listener request queue is full for this channel"}, status=429)
        if result is RequestRefusal.MISMATCH:
            return web.json_response(
                {"error": "This submission is for another request", "reason": result.value}, status=409,
            )
        receipt = {"accepted": True, "request_id": result.row["id"], "channel": cid,
                   "query": result.row["query_text"]}
        if submission_id is not None:
            receipt["repeated"] = result.repeated
        return web.json_response(receipt, status=201)

    async def handle_request_status(request: web.Request) -> web.Response:
        # A read uses POST so submission IDs stay out of URLs and access logs.
        check_write_origin(request)
        if not inbox_limiter.allow(client_ip(request)):
            return web.json_response({"error": "Slow down"}, status=429)
        body = await read_json_body(request)
        channel, submissions = body.get("channel"), body.get("submission_ids")
        if (body.keys() != {"channel", "submission_ids"} or not isinstance(channel, str) or not channel
                or not isinstance(submissions, list)):
            raise ValueError("Expected a channel and a list of submission IDs")
        cid = resolve_channel_id(channel, require_enabled=True)
        reply = await archive_exchange("follow", float(air.clock()), body)
        if isinstance(reply, dict) and reply.keys() == {"invalid"} and reply["invalid"] is True:
            raise ValueError("Invalid request for submission status")
        result = reply.get("ok") if isinstance(reply, dict) and reply.keys() == {"ok"} else None
        if (not isinstance(result, dict) or result.keys() != {"channel", "items"} or result["channel"] != cid
                or not isinstance(result["items"], list) or len(result["items"]) != len(submissions)):
            # Never log the line, a submission proof, or arbitrary child text.
            if reply == {"unavailable": "archive_open"}:
                LOG.warning("Request status archive could not be opened")
            elif reply == {"unavailable": "receipt_read"}:
                LOG.warning("Request status lookup failed")
            else:
                LOG.warning("Invalid request status reader reply")
            return web.json_response({"error": "Request status unavailable"}, status=503)
        resolve_channel_id(cid, require_enabled=True)
        return web.json_response(result)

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
        air.notify_change(cid, "reaction", category="reaction", data={"reactions": counts})
        return web.json_response({"channel": cid, "reactions": counts})

    async def handle_listening(request: web.Request) -> web.Response:
        # Operator-only counts. The reply carries nothing a listener can read back.
        nonlocal listening_limiter
        limits = config.station.listener_counts
        if limits is None:
            raise web.HTTPNotFound()
        check_write_origin(request)
        # Reports and stops can share a single address behind a proxy.
        if listening_limiter.limit != (per_minute := 2 * limits.tabs):
            listening_limiter = RateLimiter(limit=per_minute, window_seconds=60.0)
        if not listening_limiter.allow(client_ip(request)):
            return web.json_response({"error": "Slow down"}, status=429)
        body = await read_json_body(request)
        try:
            result = await air.audience.report(body)
        except OSError:
            return web.json_response({"error": "Listener count is unavailable"}, status=503)
        match result:
            case "recorded":
                return web.Response(status=204)
            case "full":
                return web.json_response({"error": "Listener count is full"}, status=503)
            case "off":
                raise web.HTTPNotFound()
            case "invalid":
                return web.json_response({"error": "Invalid listener report"}, status=400)

    async def handle_voice_buffer(request: web.Request) -> web.Response:
        cid = resolve_channel_id(request.query.get("ch"), require_enabled=True)
        data = await voice_buffer.read(cid, request.match_info["segment"])
        if data is None:
            raise web.HTTPNotFound()
        return web.Response(body=data, content_type="application/octet-stream")

    def voice_active(name: str) -> bool:
        for seg in air.playing_now():
            if seg.get("audio_file") == name:
                return True
            clip = air.panel_mix.active(seg, float(air.clock()))
            if clip and clip.filename == name:
                return True
        return False

    async def handle_voice(request: web.Request) -> web.StreamResponse:
        name = request.match_info.get("name", "")
        if name.startswith("weather-") and VOICE_FILE_RE.fullmatch(name):
            for seg in air.playing_now():
                edition = air.weather.playing(seg, float(air.clock()))
                if edition and name in edition.variants:
                    return voice_response(request, edition.audio.prefix + edition.variants[name])
        if not VOICE_FILE_RE.fullmatch(name) or not voice_active(name):
            voice_cache.pop(name, None)
            raise web.HTTPNotFound()
        live_stat = await asyncio.to_thread(_stat_voice_safe, store.audio_dir, name)
        if live_stat is None:
            voice_cache.pop(name, None)
            raise web.HTTPNotFound()
        loaded = voice_cache.get(name)
        if loaded is None or loaded[0] != live_stat:
            audio_dir = store.audio_dir
            loaded = await voice_reads.read(
                name, live_stat, lambda: asyncio.to_thread(_read_voice_safe, audio_dir, name),
            )

        # A delayed reader must not publish (or evict) a replacement.
        # Recheck eligibility separately for every listener, without an await
        # before constructing this request's 200, 206 or 416 response.
        if loaded is None or _stat_voice_safe(store.audio_dir, name) != live_stat or not voice_active(name):
            cached = voice_cache.get(name)
            if cached is not None and cached[0] == live_stat:
                voice_cache.pop(name)
            raise web.HTTPNotFound()
        voice_cache[name] = loaded
        voice_cache.move_to_end(name)
        while len(voice_cache) > VOICE_CACHE_MAX:
            voice_cache.popitem(last=False)
        return voice_response(request, loaded[1])

    async def handle_replays(request: web.Request) -> web.Response:
        if not replay_limiter.allow(client_ip(request)):
            return web.json_response({"error": "Slow down"}, status=429)
        cid = resolve_channel_id(request.query.get("ch"), require_enabled=True)
        result = await published("programmes", float(air.clock()), cid)
        if (result.keys() != {"channel", "programmes"} or result["channel"] != cid
                or not isinstance(result["programmes"], list)
                or not all(isinstance(row, dict) and row.keys() == {"id", "title", "started_at", "seconds"}
                           for row in result["programmes"])):
            raise archive_error()
        resolve_channel_id(cid, require_enabled=True)
        name = config.station.channel(cid).name
        for row in result["programmes"]:
            row["title"] = row["title"] or name
        return web.json_response(result)

    async def handle_replay(request: web.Request) -> web.Response:
        if not replay_limiter.allow(client_ip(request)):
            return web.json_response({"error": "Slow down"}, status=429)
        cid = resolve_channel_id(request.query.get("ch"), require_enabled=True)
        programme = request.match_info["programme"]
        first = float(air.clock())

        async def current(now: float):
            result = await published("transcript", now, cid, programme)
            if (result.keys() != {"channel", "items", "videos"} or result["channel"] != cid
                    or not isinstance(result["items"], list) or not result["items"]):
                raise archive_error()
            common = {"id", "kind", "title", "started_at", "duration"}
            for item in result["items"]:
                if not isinstance(item, dict) or not isinstance(item.get("id"), str) or not HEX64_RE.fullmatch(item["id"]):
                    raise archive_error()
                match item.get("kind"):
                    case "voice":
                        if (item.keys() != common | {"speaker", "is_panel", "text", "audio_url"}
                                or item["audio_url"] != f"/replays/voice/{item['id']}.mp3"):
                            raise archive_error()
                    case "track":
                        if item.keys() != common | {"performer", "track"}:
                            raise archive_error()
                    case _:
                        raise archive_error()
            resolve_channel_id(cid, require_enabled=True)
            return result["items"], result["videos"], videos(result["videos"])

        items, _, asked = await current(first)
        if shelf is not None and asked:
            images, _ = await shelf.artwork(asked, None, first)
            # Match artwork to the current credit. Do not repeat withdrawn
            # speech, even if the station clock moved back during the lookup.
            items, ids, _ = await current(max(first, float(air.clock())))
            for item in items:
                if item["kind"] == "track" and (cover := images.get(ids.get(item["id"]))):
                    item["cover"] = cover
        return web.json_response({"channel": cid, "items": items})

    async def handle_replay_voice(request: web.Request) -> web.StreamResponse:
        segment = request.match_info["segment"]
        first = float(air.clock())

        async def recording(now: float):
            result = await published("recording", now, segment, connection=permissions)
            if (result.keys() != {"channel", "file"} or not isinstance(result["channel"], str)
                    or not isinstance(result["file"], str)):
                raise archive_error()
            if not VOICE_FILE_RE.fullmatch(result["file"]):
                raise web.HTTPNotFound()
            resolve_channel_id(result["channel"], require_enabled=True)
            return result["channel"], result["file"]

        original = await recording(first)
        _, name = original
        async with media_sem:
            stamp = await asyncio.to_thread(_stat_voice_safe, store.audio_dir, name)
            if stamp is None:
                raise web.HTTPNotFound()
            # Share only the disk read. Every listener must still independently
            # qualify for publication and for their requested range.
            loaded = await voice_reads.read(
                name, stamp, lambda: asyncio.to_thread(_read_voice_safe, store.audio_dir, name),
            )
        if loaded is None:
            raise web.HTTPNotFound()
        if (await recording(max(first, float(air.clock()))) != original
                or _stat_voice_safe(store.audio_dir, name) != stamp):
            raise web.HTTPNotFound()
        return voice_response(request, loaded[1])

    def voice_response(request: web.Request, data: bytes) -> web.StreamResponse:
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
    if local_live:
        app.router.add_post("/live/session", handle_live_session)
        app.router.add_get("/live/context", handle_live_context)
    app.router.add_get("/channels/{channel_id}/schedule", handle_channel_schedule)
    app.router.add_get("/on-air", handle_on_air)
    app.router.add_get("/on-air/apple-song", handle_on_air_apple_song)
    app.router.add_get("/stage", handle_stage)
    app.router.add_get("/health", handle_health)
    app.router.add_get("/events", handle_events, allow_head=False)
    app.router.add_get("/playlist", handle_playlist)
    app.router.add_get("/scripts", handle_scripts)
    app.router.add_get("/songs", handle_songs)
    app.router.add_get("/discover", handle_discover)
    app.router.add_post("/request", handle_request)
    app.router.add_post("/request/status", handle_request_status)
    app.router.add_post("/react", handle_react)
    app.router.add_post("/listening", handle_listening)
    app.router.add_get("/voice/{name}", handle_voice)
    app.router.add_get("/voice-buffer/{segment:[0-9a-f]{64}}", handle_voice_buffer, allow_head=False)
    app.router.add_get("/notes/{segment:[0-9a-f]{64}}", handle_notes)
    app.router.add_get("/notes/pictures/{key:[0-9a-f]{64}}", handle_notes_picture)
    app.router.add_get("/replays", handle_replays)
    app.router.add_get("/replays/{programme:[0-9a-f]{64}}", handle_replay)
    app.router.add_get("/replays/voice/{segment:[0-9a-f]{64}}.mp3", handle_replay_voice)
    app.router.add_get("/track/{track_id}", handle_local_track)
    app.router.add_get("/interval/{digest}.mp3", handle_interval)
    app.router.add_get("/media/{asset_id}", handle_media)
    app.router.add_get("/apple-token", handle_apple_token)
    app.router.add_post("/spotify/sync", handle_spotify_sync)
    app.router.add_post("/spotify/stop", handle_spotify_stop)
    app.on_cleanup.append(_cleanup_resolutions)

    return app


async def start_web_servers(
    store: RadioStore,
    config: LiveConfig,
    search: TrackSearcher,
    air: AirEngine,
    *,
    port: int,
    origin: str,
    companion: str = "masc-addon-worker",
    local_port: int | None = None,
    hub: BroadcastHub | None = None,
    apple_token_file: Path | None = None,
    spotify: SpotifySync | None = None,
    receiver: ReceiverWatch | None = None,
    notes: Path | None = None,
):
    runners: list[web.AppRunner] = []
    interval_checks = IntervalChecks()
    try:
        primary_origin = _normalize_origin(origin)
        parsed_origin = urlsplit(primary_origin)
        primary_app = build_app(
            store, config, search, air,
            allowed_origin=origin,
            companion=companion,
            local_only=parsed_origin.hostname in (LOOPBACK, "localhost", "::1"),
            studio_enabled=not local_port or local_port == port,
            hub=hub,
            apple_token_file=apple_token_file,
            spotify=spotify,
            interval_checks=interval_checks,
            receiver=receiver,
            notes=notes,
        )
        primary_runner = web.AppRunner(primary_app, access_log=None, auto_decompress=False)
        await primary_runner.setup()
        runners.append(primary_runner)
        await web.TCPSite(primary_runner, LOOPBACK, port).start()
        LOG.info("Radio web receiver listening on 127.0.0.1:%d (origin=%s)", port, origin)

        # A loopback bind alone is insufficient. Writes require the browser's
        # exact Origin, and a public relay can use this same listener.
        direct = primary_origin if port and primary_origin == _receiver_origin(port) else None
        if local_port and local_port != port:
            local_origin = _receiver_origin(local_port)
            local_app = build_app(
                store, config, search, air,
                allowed_origin=local_origin,
                companion=companion,
                local_only=True,
                hub=hub,
                apple_token_file=apple_token_file,
                spotify=spotify,
                interval_checks=interval_checks,
                receiver=receiver,
                notes=notes,
            )
            local_runner = web.AppRunner(local_app, access_log=None, auto_decompress=False)
            await local_runner.setup()
            runners.append(local_runner)
            await web.TCPSite(local_runner, LOOPBACK, local_port).start()
            direct = local_origin
            LOG.info("Radio local web mirror listening on 127.0.0.1:%d", local_port)
        if receiver is not None and direct is not None:
            receiver.local_page = direct + "/"
    except BaseException:
        try:
            for r in reversed(runners):
                await r.cleanup()
        finally:
            await interval_checks.close()
        raise

    async def shutdown():
        if receiver is not None:
            receiver.local_page = None
        try:
            for r in reversed(runners):
                await r.cleanup()
        finally:
            await interval_checks.close()

    return shutdown
