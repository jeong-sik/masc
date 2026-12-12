"""Single public origin. No Keeper RPC, internal addresses or retrospective audio."""

from collections import deque
from dataclasses import dataclass
import json
import logging
import math
from pathlib import Path
import sqlite3
import time
from urllib.parse import urlsplit

from aiohttp import web

from catalogue import Busy, Catalogue, SearchUnavailable
from exchange import assignment, roster, token
from radio_plan import exact, slot

SITE = Path(__file__).with_name("site")
FILES = {"/": ("index.html", "text/html"), "/dial.css": ("dial.css", "text/css"),
         "/tune.js": ("tune.js", "text/javascript"), "/player.js": ("player.js", "text/javascript"),
         "/mark.svg": ("mark.svg", "image/svg+xml")}
HEADERS = {
    "Cache-Control": "private, no-store, max-age=0",
    "X-Content-Type-Options": "nosniff",
    "Referrer-Policy": "strict-origin-when-cross-origin",
    "Content-Security-Policy": (
        "default-src 'self'; base-uri 'none'; object-src 'none'; frame-ancestors 'self'; "
        "script-src 'self' https://www.youtube.com https://s.ytimg.com; "
        "style-src 'self' 'unsafe-inline'; frame-src 'self' https://www.youtube.com; "
        "connect-src 'self' https://www.youtube.com; img-src 'self' data:; form-action 'self'"
    ),
    "Permissions-Policy": "camera=(), microphone=(), geolocation=()",
}
UNREADABLE = (OSError, ValueError, KeyError, TypeError, RecursionError)


@dataclass
class Radio:
    plan: object
    folder: Path
    library: object
    journal: object
    engine: object = None
    clock: object = time.time

    @property
    def mode(self):
        return self.journal.mode if self.engine is not None else "off"

    def station(self, now):
        shows = self.plan.day(now)
        try:
            grid = roster(self.folder, self.plan)
        except UNREADABLE:
            grid = {}
        for show in shows:
            host = assignment(grid, show["start"])
            show["host"] = host["host"] if host and host["accepted"] <= now else None
            show["credit"] = host["credit"] if show["host"] else None
            show["booking_status"] = "accepted" if show["host"] else "unconfirmed"
            show["accepted_at"] = host["accepted"] if show["host"] else None
        last = self.journal.interludes(limit=1)["tracks"]
        return {"name": self.plan.name, "motto": self.plan.motto, "timezone": self.plan.timezone,
                "now": now, "mode": self.mode, "shows": shows,
                "last_interlude": last[0]["placed"] if last else None}

    def air(self, now):
        play = self.engine.public(now) if self.engine is not None else {"kind": "off"}
        return {"mode": self.mode, "now": now, "start": slot(now), **play}

    def playlist(self, cursor, limit=12):
        return self.journal.playlist(before=cursor, limit=limit)


class Intake:
    """Bound write volume at a single installation without storing listener addresses."""
    def __init__(self):
        self.accepted = deque()

    def admit(self, request):
        now = time.monotonic()
        while self.accepted and self.accepted[0][0] <= now - 60:
            self.accepted.popleft()
        client = hash(request.headers.get("CF-Connecting-IP", request.remote))
        if len(self.accepted) >= 1800 or sum(key == client for _, key in self.accepted) >= 40:
            raise web.HTTPTooManyRequests(headers={"Retry-After": "60"})
        self.accepted.append((now, client))


def application(radio, origin):
    url = urlsplit(origin)
    if (url.scheme not in ("https", "http") or not url.hostname or url.username is not None
            or origin != f"{url.scheme}://{url.netloc}"):
        raise ValueError("Supply a single origin")
    local = url.hostname in ("127.0.0.1", "localhost", "::1")
    if not local and (url.scheme != "https" or radio.mode == "rehearsal"):
        raise ValueError("A rehearsal cannot use a public origin")
    if radio.engine is None and radio.journal.mode != "live":
        raise ValueError("The held page can only show public records")
    if radio.engine is not None and radio.engine.mode != radio.journal.mode:
        raise ValueError("The engine and listener must share the same mode")
    intake = Intake()
    catalogue = Catalogue(radio.library)
    assets = {path: ((SITE / name).read_bytes(), kind) for path, (name, kind) in FILES.items()}

    @web.middleware
    async def boundary(request, handler):
        try:
            if (request.headers.get("Host", "").lower() != url.netloc.lower()
                    or local and any(h in request.headers for h in ("CF-Ray", "X-Forwarded-For", "Forwarded"))):
                raise web.HTTPNotFound()
            if request.method == "POST":
                if request.headers.get("Origin") != origin or request.content_type != "application/json":
                    raise web.HTTPForbidden()
                if request.headers.get("Content-Encoding") is not None:
                    raise web.HTTPUnsupportedMediaType()
                intake.admit(request)
            response = await handler(request)
        except web.HTTPException as exc:
            response = web.Response(status=exc.status, headers={"Retry-After": "60"} if exc.status == 429 else {})
        except (ValueError, KeyError, TypeError, RecursionError, OverflowError):
            response = web.json_response({"error": "invalid_input"}, status=400)
        except (OSError, sqlite3.Error) as exc:
            logging.warning("Radio storage unavailable (%s)", type(exc).__name__)
            response = web.json_response({"error": "unavailable"}, status=503)
        response.headers.update(HEADERS)
        return response

    async def asset(request):
        data, kind = assets[request.path]
        return web.Response(body=data, content_type=kind, charset="utf-8")

    async def programmes(request):
        return web.json_response(radio.station(radio.clock()))

    async def air(request):
        return web.json_response(radio.air(radio.clock()))

    async def speech(request):
        if radio.engine is None:
            raise web.HTTPNotFound()
        audio = radio.engine.speech(token(request.match_info["id"]), radio.clock())
        if audio is None:
            raise web.HTTPGone()
        # Only the current microphone, from memory. A recording path is
        # never derived from a request or looked up in the archive.
        return web.Response(body=audio, content_type="audio/mpeg")

    async def songs(request):
        q = request.query.get("q", "").strip()
        return web.json_response({"songs": radio.library.find(q) if q else []})

    async def discover(request):
        form = exact(json.loads(await request.read()), ("query",))
        try:
            songs = await catalogue.discover(form["query"])
        except Busy:
            raise web.HTTPTooManyRequests()
        except SearchUnavailable:
            raise web.HTTPServiceUnavailable()
        return web.json_response({"songs": songs})

    async def playlist(request):
        cursor = request.query.get("before")
        if cursor is not None:
            cursor = float(cursor)
            if not math.isfinite(cursor) or cursor < 0:
                raise ValueError("Invalid cursor")
        kind = request.query.get("kind", "songs")
        if kind == "intervals":
            return web.json_response(radio.journal.interludes(cursor))
        if kind != "songs":
            raise ValueError("Unknown playlist")
        return web.json_response(radio.playlist(cursor))

    async def choose(request):
        form = json.loads(await request.read())
        if isinstance(form, dict) and "ref" in form:
            exact(form, ("id", "start", "ref"))
            ref = token(form["ref"])
            radio.journal.propose(radio.clock(), form["id"], form["start"], ref, catalogue.proposal(ref))
            return web.json_response({"status": "verification_pending", "start": form["start"]})
        exact(form, ("id", "start", "video"))
        now = radio.clock()
        if form["video"] not in radio.library.songs:
            raise ValueError("Choose a known track")
        radio.journal.request(now, token(form["id"]), form["video"], programme=form["start"])
        return web.json_response({"status": "requested", "start": form["start"], "video": form["video"]})

    async def feedback(request):
        form = exact(json.loads(await request.read()), ("id", "start", "vote"))
        now = radio.clock()
        if radio.engine is None or form["start"] != slot(now):
            raise web.HTTPConflict()
        radio.journal.vote(now, token(form["id"]), form["vote"])
        return web.json_response({"status": "recorded"})

    async def played(request):
        form = json.loads(await request.read())
        receipt = token(form["receipt"]) if isinstance(form, dict) and "receipt" in form else None
        exact(form, ("id", "outcome", "receipt") if receipt else ("id", "outcome"))
        if radio.engine is None or not radio.engine.report(token(form["id"]), form["outcome"], radio.clock(), receipt):
            raise web.HTTPConflict()
        return web.json_response({"status": "recorded"})

    app = web.Application(client_max_size=2048, middlewares=[boundary])
    for path in FILES:
        app.router.add_get(path, asset)
    app.add_routes([web.get("/station", programmes), web.get("/on-air", air), web.get("/songs", songs),
                    web.get("/playlist", playlist), web.get("/voice/{id}.mp3", speech),
                    web.post("/discover", discover), web.post("/request", choose), web.post("/signal", feedback), web.post("/played", played)])
    return app
