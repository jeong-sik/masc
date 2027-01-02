"""Local studio pages and the public facts a picture may carry."""
from __future__ import annotations

import asyncio
import hashlib
import logging
import secrets
from collections.abc import Callable, Mapping
from types import MappingProxyType
from typing import TypeGuard

from aiohttp import web
from models import SegmentKind, slug
from receiver_version import STUDIO_PATH
from studio_output import Disabled, Output, Permit
from studio_sound import Cue, Masters, PanelReply, Speech, check_input
from studio_stream import Programme, Studios

# The local controls, programme reads and WebSockets stay here. Only the
# stateless painters and clock also have public routes in site-routes.toml.
FILES = MappingProxyType({
    STUDIO_PATH: ("studio.html", "text/html"),
    "/studio/style.css": ("studio.css", "text/css"),
    "/studio/art.js": ("studio_art.js", "application/javascript"),
    "/studio/clip.js": ("studio_clip.js", "application/javascript"),
    "/studio/encoder.mjs": ("studio_encoder.mjs", "application/javascript"),
    "/studio/jpeg.js": ("studio_jpeg.js", "application/javascript"),
    "/studio/console.js": ("studio.js", "application/javascript"),
    "/studio/monitor.mjs": ("studio_monitor.mjs", "application/javascript"),
    "/studio/return.mjs": ("studio_return.mjs", "application/javascript"),
    "/studio/fragments.mjs": ("studio_fragments.mjs", "application/javascript"),
    "/studio/frame.mjs": ("studio_frame.mjs", "application/javascript"),
    "/studio/sources.mjs": ("studio_sources.mjs", "application/javascript"),
    "/studio/layers.mjs": ("studio_layers.mjs", "application/javascript"),
    "/studio/wave.mjs": ("studio_wave.mjs", "application/javascript"),
})

# This bundle is optional. Only its own fixed paths are mounted, never a
# directory listing or a path supplied by a browser.
PROGRAM = "/studio/program"
AUTO_SCENES = MappingProxyType({
    PROGRAM: ("auto_scenes/screen.html", "text/html"),
    "/studio/auto/screen.css": ("auto_scenes/screen.css", "text/css"),
    "/studio/auto/screen.mjs": ("auto_scenes/screen.mjs", "application/javascript"),
    "/studio/auto/director.mjs": ("director.mjs", "application/javascript"),
    "/studio/auto/booth.mjs": ("booth.mjs", "application/javascript"),
})
LOG = logging.getLogger("radio.studio")


def _auto_bundle(file: Callable[[str], bytes | None]) -> Mapping[str, tuple[bytes, str]]:
    """A partial installation must not break the console or offer a dead link."""
    assets: dict[str, tuple[bytes, str]] = {}
    try:
        for path, (name, mime) in AUTO_SCENES.items():
            body = file(name)
            if body:
                assets[path] = (body, mime)
    except OSError as exc:
        LOG.warning("Automatic scenes unavailable: %s", exc)
        return {}
    if assets and len(assets) != len(AUTO_SCENES):
        LOG.warning("Incomplete automatic scenes bundle, missing %s", AUTO_SCENES.keys() - assets.keys())
        return {}
    return MappingProxyType(assets)


def _record(value: object) -> TypeGuard[Mapping[str, object]]:
    return isinstance(value, dict)


def _fields(value: object) -> Mapping[str, object]:
    return value if _record(value) else {}


def _list(value: object) -> TypeGuard[list[object]]:
    return isinstance(value, list)


def programme(
    name: str,
    channel: str,
    air: Mapping[str, object],
    stage: Mapping[str, object] | None,
    recording: Masters | None = None,
    *, panel_reply_id: str | None = None,
) -> Programme:
    """Keep scripts, service URLs and listener identities out of the video path."""
    selected = _fields(air["channel"])
    show = _fields(air.get("show"))
    playing = _fields(air.get("playing"))
    track = _fields(playing.get("track"))
    cue = stage or {}
    queue = air.get("up_next")
    slot = playing or cue
    start = slot.get("started_at") if playing else cue.get("started")
    end = slot.get("ends_at") if playing else cue.get("until")
    deadlines = [n for n in (end, show.get("end")) if isinstance(n, (int, float))]
    until = min(deadlines, default=None)
    state = "live" if slot else air["state"]
    # Audio stays out of the picture protocol. Only a server-selected file
    # can enter the encoder, and its exact bytes still need a channel grant.
    audio = None
    identity = playing.get("id")
    url = playing.get("audio_url")
    if (isinstance(identity, str) and isinstance(start, (int, float))
            and until is not None and start < until):
        voice = url.removeprefix("/voice/") if isinstance(url, str) and url.startswith("/voice/") else None
        match playing.get("is_panel"), playing.get("kind"):
            case False, (SegmentKind.VOICE | SegmentKind.SPOT) if voice and not track:
                audio = Cue(identity, Speech(voice), start, until)
            case True, SegmentKind.VOICE if voice and not track and identity == panel_reply_id:
                audio = Cue(identity, PanelReply(voice), start, until)
            case False, SegmentKind.TRACK if recording is not None:
                audio = Cue(identity, recording, start, until)
    return Programme({
        "station": name,
        "channel": channel,
        "name": selected.get("name"),
        "programme": show.get("title"),
        "programme_end": show.get("end") if isinstance(show.get("end"), (int, float)) else None,
        "host": show.get("credit"),
        "state": state,
        "mode": air["mode"],
        "now": air["now"],
        "segment": slot.get("id"),
        "kind": playing.get("kind") if playing else "stage" if cue else None,
        "title": track.get("title") or slot.get("title"),
        "byline": (track.get("artist") or playing.get("speaker")) if playing else cue.get("subtitle"),
        "start": start,
        "end": end,
        "until": until,
        "next": [{"title": item.get("title"), "kind": item.get("kind"), "duration": item.get("duration")}
                 for item in queue if _record(item)] if _list(queue) else [],
        "next_show": _fields(air.get("next_show")).get("title"),
    }, until, audio)


def install(
    app: web.Application,
    *,
    origin: str,
    direct: Callable[[web.Request], bool],
    read: Callable[[str, Permit | None], Programme],
    reply_current: Callable[[str], bool],
    file: Callable[[str], bytes | None],
    resolve: Callable[[str | None], str],
    clock: Callable[[], float],
    output: Output,
) -> Studios:
    def on_air(channel: str) -> Programme:
        room = studios.active.get(channel)
        return read(channel, room.output.permit if room and room.output else None)

    studios = Studios(on_air, clock)
    checking = asyncio.Lock()
    automatic = _auto_bundle(file)
    revision_key = secrets.token_bytes(32)

    def input_revision(channel: str, permit: Permit) -> str:
        # The console needs to recognise a changed grant without seeing
        # filenames, approved digests, or an identifier usable across restarts.
        replies = (f"reply:{segment}:{digest}" for segment, digest in sorted(permit.channel.panel_replies))
        fields = (channel, *map(str, permit.channel.format().values()), *sorted(permit.channel.approved), *replies)
        return hashlib.blake2s("\0".join(fields).encode(), key=revision_key, digest_size=16).hexdigest()

    def require_local(request: web.Request) -> None:
        if not direct(request):
            raise web.HTTPNotFound()

    async def serve(request: web.Request) -> web.Response:
        require_local(request)
        if request.path in automatic:
            if request.path == PROGRAM:
                screen_channel(request)
            content, mime = automatic[request.path]
            return web.Response(body=content, content_type=mime, charset="utf-8")
        filename, mime = FILES[request.path]
        body = await asyncio.to_thread(file, filename)
        if body is None:
            raise web.HTTPNotFound()
        return web.Response(body=body, content_type=mime, charset="utf-8")

    async def status(request: web.Request) -> web.Response:
        require_local(request)
        channel = resolve(request.query.get("ch"))
        permission = await asyncio.to_thread(output.permission, channel)
        room = studios.active.get(channel)
        return web.json_response({
            "programme": read(channel, None).fields,
            "occupied": room is not None,
            "publisher": room.identity if room else None,
            "viewers": room.confirmed if room else 0,
            "auto_scenes": bool(automatic),
            "simulcast": "available" if isinstance(permission, Permit) else permission,
            "profile": permission.channel.format() if isinstance(permission, Permit) else None,
            "input_revision": input_revision(channel, permission) if isinstance(permission, Permit) else None,
            "transmission": room.readings() if room else None,
        })

    def screen_channel(request: web.Request) -> str:
        channels = request.query.getall("ch", [])
        if len(channels) != 1:
            raise web.HTTPBadRequest(text="Choose one channel")
        return resolve(slug(channels[0], "ch"))

    async def now_playing(request: web.Request) -> web.Response:
        require_local(request)
        current = read(screen_channel(request), None).fields
        # No queue, operational state, listener information or scripts.
        return web.json_response({key: current[key] for key in (
            "station", "channel", "name", "programme", "programme_end", "host", "state", "now",
            "kind", "title", "byline", "start", "end", "until",
        )})

    async def signal(request: web.Request) -> web.Response:
        require_local(request)
        # A normal status read or a cross-site image must never start a
        # decoder. The console can only ask about the current channel.
        if (request.headers.getall("X-Studio-Check", []) != ["input"]
                or request.headers.getall("Origin", [origin]) != [origin]
                or request.headers.get("Sec-Fetch-Site", "same-origin") != "same-origin"):
            raise web.HTTPForbidden()
        channel = screen_channel(request)
        if set(request.query) != {"ch"}:
            raise web.HTTPBadRequest()
        if checking.locked() or channel in studios.active:
            raise web.HTTPConflict()
        async with checking:
            permit = await asyncio.to_thread(output.permission, channel)
            if isinstance(permit, Disabled):
                raise web.HTTPForbidden()
            programme = read(channel, permit)
            at = clock()
            try:
                async with asyncio.timeout(5):
                    result = await check_input(permit, programme.cue, at)
            except OSError as exc:
                raise web.HTTPServiceUnavailable() from exc
            if await asyncio.to_thread(output.permission, channel) != permit:
                raise web.HTTPForbidden()
            current = read(channel, permit)
            if (channel in studios.active or current.cue != programme.cue
                    or current.fields["segment"] != programme.fields["segment"]
                    or (programme.until is not None and clock() >= programme.until)):
                raise web.HTTPConflict()
            return web.json_response({
                "channel": channel, "segment": programme.fields["segment"], "at": at,
                "input_revision": input_revision(channel, permit), **result,
            }, headers={"Cache-Control": "no-store"})

    async def connect(request: web.Request) -> web.WebSocketResponse:
        require_local(request)
        if request.headers.getall("Origin", []) != [origin]:
            raise web.HTTPForbidden()
        channel = screen_channel(request)
        publish = request.path == "/studio/publish"
        profile = None
        if "output" in request.query:
            if not publish or request.query.getall("output") != ["hls"]:
                raise web.HTTPBadRequest()
            permission = await asyncio.to_thread(output.permission, channel)
            if isinstance(permission, Disabled):
                raise web.HTTPForbidden()
            profile = output, permission
        following = request.query.getall("follow", [])
        if len(following) > 1 or (publish and following):
            raise web.HTTPBadRequest()
        return await studios.connect(request, channel, publish=publish, output=profile,
                                     follow=request.query.get("follow"))

    async def media(request: web.Request) -> web.Response:
        require_local(request)
        channel = request.match_info["channel"]
        room = studios.active.get(channel)
        if (not room or room.ended or not room.output or room.identity != request.match_info["session"]
                or request.headers.get("Sec-Fetch-Site") == "cross-site"):
            raise web.HTTPNotFound()
        chunk = await room.output.read(request.match_info["file"])
        # Consent can be withdrawn while a playlist or an older fragment
        # is being read. Check the station again before releasing its bytes.
        if (not chunk or room.ended or studios.active.get(channel) is not room
                or not room.output.check_replies(reply_current)):
            raise web.HTTPNotFound()
        body, mime = chunk
        return web.Response(body=body, content_type=mime, headers={"Cache-Control": "no-store"})

    for path in (*FILES, *automatic):
        app.router.add_get(path, serve)
    if automatic:
        app.router.add_get(PROGRAM + "/now", now_playing)
    app.router.add_get("/studio/status", status)
    app.router.add_get("/studio/signal", signal, allow_head=False)
    app.router.add_get("/studio/output/{channel}/{session}/{file}", media)
    app.router.add_get("/studio/publish", connect, allow_head=False)
    app.router.add_get("/studio/watch", connect, allow_head=False)
    app.on_shutdown.append(studios.shutdown)
    return studios
