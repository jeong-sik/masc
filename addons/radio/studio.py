"""Local studio pages and the public facts a picture may carry."""
from __future__ import annotations

import asyncio
import logging
from collections.abc import Callable, Mapping
from types import MappingProxyType
from typing import TypeGuard

from aiohttp import web
from models import slug
from receiver_version import STUDIO_PATH
from studio_stream import Programme, Studios

# These files are deliberately outside site_routes.STATIC_FILES. The public
# receiver copies that list and can keep serving it during a station break.
FILES = MappingProxyType({
    STUDIO_PATH: ("studio.html", "text/html"),
    "/studio/style.css": ("studio.css", "text/css"),
    "/studio/art.js": ("studio_art.js", "application/javascript"),
    "/studio/clip.js": ("studio_clip.js", "application/javascript"),
    "/studio/console.js": ("studio.js", "application/javascript"),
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
    "/studio/auto/director.mjs": ("auto_scenes/director.mjs", "application/javascript"),
    "/studio/auto/booth.mjs": ("auto_scenes/booth.mjs", "application/javascript"),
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
    return Programme({
        "station": name,
        "channel": channel,
        "name": selected.get("name"),
        "programme": show.get("title"),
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
    }, until)


def install(
    app: web.Application,
    *,
    origin: str,
    direct: Callable[[web.Request], bool],
    read: Callable[[str], Programme],
    file: Callable[[str], bytes | None],
    resolve: Callable[[str | None], str],
    clock: Callable[[], float],
) -> Studios:
    studios = Studios(read, clock)
    automatic = _auto_bundle(file)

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
        room = studios.active.get(channel)
        return web.json_response({
            "programme": read(channel).fields,
            "occupied": room is not None,
            "viewers": room.confirmed if room else 0,
            "auto_scenes": bool(automatic),
        })

    def screen_channel(request: web.Request) -> str:
        channels = request.query.getall("ch", [])
        if len(channels) != 1:
            raise web.HTTPBadRequest(text="Choose one channel")
        return resolve(slug(channels[0], "ch"))

    async def now_playing(request: web.Request) -> web.Response:
        require_local(request)
        current = read(screen_channel(request)).fields
        # No queue, operational state, listener information or scripts.
        return web.json_response({key: current[key] for key in (
            "station", "channel", "name", "programme", "host", "state", "now",
            "kind", "title", "byline", "start", "end", "until",
        )})

    async def connect(request: web.Request) -> web.WebSocketResponse:
        require_local(request)
        if request.headers.getall("Origin", []) != [origin]:
            raise web.HTTPForbidden()
        channel = resolve(slug(request.query.get("ch", ""), "ch"))
        return await studios.connect(request, channel, publish=request.path == "/studio/publish")

    for path in (*FILES, *automatic):
        app.router.add_get(path, serve)
    if automatic:
        app.router.add_get(PROGRAM + "/now", now_playing)
    app.router.add_get("/studio/status", status)
    app.router.add_get("/studio/publish", connect, allow_head=False)
    app.router.add_get("/studio/watch", connect, allow_head=False)
    app.on_shutdown.append(studios.shutdown)
    return studios
