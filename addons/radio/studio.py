"""Local studio pages and the public facts a picture may carry."""
from __future__ import annotations

import asyncio
from collections.abc import Callable, Mapping
from types import MappingProxyType
from typing import TypeGuard

from aiohttp import web

from models import slug
from receiver_version import STUDIO_PATH as STUDIO_PATH
from studio_stream import Programme, Studios

# These files are deliberately outside site_routes.STATIC_FILES. The public
# receiver copies that list and can keep serving it during a station break.
FILES = MappingProxyType({
    STUDIO_PATH: ("studio.html", "text/html"),
    "/studio/style.css": ("studio.css", "text/css"),
    "/studio/art.js": ("studio_art.js", "application/javascript"),
    "/studio/clip.js": ("studio_clip.js", "application/javascript"),
    "/studio/console.js": ("studio.js", "application/javascript"),
})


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
        "next": [{"title": item.get("title"), "kind": item.get("kind"), "duration": item.get("duration")}
                 for item in queue if _record(item)] if _list(queue) else [],
        "next_show": _fields(air.get("next_show")).get("title"),
    }, min(deadlines, default=None))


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

    def require_local(request: web.Request) -> None:
        if not direct(request):
            raise web.HTTPNotFound()

    async def serve(request: web.Request) -> web.Response:
        require_local(request)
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
        })

    async def connect(request: web.Request) -> web.WebSocketResponse:
        require_local(request)
        if request.headers.getall("Origin", []) != [origin]:
            raise web.HTTPForbidden()
        channel = resolve(slug(request.query.get("ch", ""), "ch"))
        return await studios.connect(request, channel, publish=request.path == "/studio/publish")

    for path in FILES:
        app.router.add_get(path, serve)
    app.router.add_get("/studio/status", status)
    app.router.add_get("/studio/publish", connect, allow_head=False)
    app.router.add_get("/studio/watch", connect, allow_head=False)
    app.on_shutdown.append(studios.shutdown)
    return studios
