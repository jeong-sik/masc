"""Loopback entry point for an independently supervised public Radio receiver.

The Lane remains the only producer and writer. Requests use its public HTTP
port. The listener can join a station break during a lost connection. With
--packages, a receiver whose code a publish changed replaces itself with the
published one.
"""
from __future__ import annotations

import argparse
import asyncio
from collections.abc import Iterable, Mapping
from http import HTTPStatus
from contextlib import suppress
from itertools import count
import json
import logging
import os
from pathlib import Path
import socket
import sys
import time
from urllib.parse import urlsplit

from aiohttp import ClientError, ClientSession, ClientTimeout, DummyCookieJar, TCPConnector, web
from yarl import URL

HERE = Path(__file__).resolve().parent
if not (HERE / "protocol.py").is_file():
    sys.path.append(str(HERE.parent))

from host_priority import hold_clock_priority
from receiver_breaks import Continuity, Reserve
from receiver_version import (FORWARDS, SITE_HEADER, code_digest, loaded_code, offered_package,
                              offered_page, package_code, report_headers, site_digest)
from stdio_decider import end_process
from web import (MAX_JSON_BODY, STATIC_FILES, _apply_security_headers, _parse_range,
                 _read_static_safe)

LOG = logging.getLogger("radio.receiver")
REQUEST_HEADERS = {
    "origin", "content-type", "range", "cf-connecting-ip",
    "x-radio-agent", "x-radio-timestamp", "x-radio-signature",
}
HOP_HEADERS = {
    "connection", "keep-alive", "proxy-authenticate", "proxy-authorization", "te",
    "trailer", "transfer-encoding", "upgrade",
}
DISCONNECT = (ClientError, TimeoutError, OSError)
BODY_READ_TIMEOUT = 5.0
# A busy station answers late and is still on the air. The page waits longer
# than this for a snapshot and keeps its audio meanwhile, so only a refused
# connection or this much silence may put a station break in its place.
SNAPSHOT_SECONDS = 8.0
# Every release holds its own copy of the page, so the page need not wait.
SITE_SECONDS = 2.0
STREAM_WRITE_TIMEOUT = 15.0
# How often the receiver asks the station for its schedule and package.
POLL_SECONDS = 5.0
# Taking a published page must not hold up the next schedule poll.
FOLLOW_SECONDS = 5.0
# A receiver that replaces itself leaves its listening socket open for the next
# one under this name, so a new connection waits instead of being refused.
LISTEN_FD = "MASC_RADIO_RECEIVER_LISTEN_FD"
CURRENT_WINDOWS = "MASC_RADIO_RECEIVER_WINDOWS_V1"
# A receiver that stops lets what listeners are downloading finish for this
# long. An event stream never finishes; the browser opens it again.
STOP_SECONDS = 3.0
# Loading a receiver takes a few seconds, and many more on a busy machine.
CHECK_SECONDS = 60.0
# A receiver that could not be started in time says nothing about its code.
CHECK_AGAIN_SECONDS = 300.0
# Bounds only the short schedule and snapshot requests. Streams and listener
# requests use their own pool, so held SSE or audio cannot queue them.
CONNECTOR_LIMIT = 64
BREAKS_CHECKED = web.AppKey("radio.receiver.breaks_checked", asyncio.Event)
SCHEDULE_CHECKED = web.AppKey("radio.receiver.schedule_checked", asyncio.Event)
STATION_CLOCK = web.AppKey("radio.receiver.clock", Continuity)


def _response_headers(headers):
    skip = HOP_HEADERS | {v.strip().lower() for value in headers.getall("Connection", []) for v in value.split(",")}
    skip.add("x-radio-receiver")
    return [(key, value) for key, value in headers.items() if key.lower() not in skip] + [
        ("X-Radio-Receiver", "origin"),
    ]


def _bridge_response(response):
    response.headers["X-Radio-Receiver"] = "continuity"
    response.headers["Cache-Control"] = "no-store"
    return _apply_security_headers(response)


def _load_site() -> dict[str, bytes]:
    """Keep a single complete receiver release through station reconnects."""
    files = {}
    for name, _ in STATIC_FILES.values():
        if name not in files:
            body = _read_static_safe(name)
            if not body:
                raise ValueError(f"Missing or empty receiver asset: {name}")
            files[name] = body
    return files


def _command(script: Path) -> list[str]:
    """This process's own command line, with another receiver to run."""
    words = [str(script) if word == sys.argv[0] else word for word in sys.orig_argv[1:]]
    # Bytecode written into a package would change the digest that names it.
    return [sys.executable, *([] if sys.dont_write_bytecode else ["-B"]), *words]


class Successor:
    """The published receiver that takes over from this one.

    The station names the package it runs from. A package whose receiver code
    is the same as this process's changes nothing. Any other is started once
    with --check, and only a receiver that loads there takes over.
    """

    def __init__(self, packages: Path, code: Mapping[str, bytes], command=_command, clock=time.monotonic):
        self.packages = packages
        self.modules: Iterable[str] = tuple(code)
        self.code = code_digest(code)
        self.command = command
        self.clock = clock
        # The last package that was looked at, and whether its receiver may
        # take over. None: this machine could not tell, so it is asked again.
        self.package: str | None = None
        self.answer: bool | None = None
        self.asked_at = 0.0
        # The receiver to run once this one has stopped.
        self.script: Path | None = None

    @property
    def checked_package(self) -> str | None:
        return self.package if self.answer is True else None

    async def prepare(self, package: str) -> None:
        if self.script is not None:
            return
        if package != self.package or (self.answer is None and self.clock() - self.asked_at >= CHECK_AGAIN_SECONDS):
            answer = await self._loads(package)
            self.package, self.answer, self.asked_at = package, answer, self.clock()

    async def _loads(self, package: str) -> bool | None:
        root = self.packages / package
        script = root / "public_receiver.py"
        try:
            if root.is_symlink() or not script.is_file():
                LOG.warning("Keeping this receiver; the station's package %s is not in %s",
                            package[:12], self.packages)
                return False
            published = await asyncio.to_thread(package_code, root, self.modules)
            if code_digest(published) == self.code:
                return False
            child = await asyncio.create_subprocess_exec(
                *self.command(script), "--check",
                stdin=asyncio.subprocess.DEVNULL, stdout=asyncio.subprocess.DEVNULL,
            )
        except OSError as exc:
            LOG.warning("Keeping this receiver for now; the one in package %s could not start: %s", package[:12], exc)
            return None
        try:
            async with asyncio.timeout(CHECK_SECONDS):
                status = await child.wait()
        except TimeoutError:
            LOG.warning("Keeping this receiver for now; the one in package %s did not load within %g s",
                        package[:12], CHECK_SECONDS)
            return None
        finally:
            await end_process(child)
        if status != 0:
            LOG.warning("Keeping this receiver; the one in package %s does not load (exit %d)",
                        package[:12], status)
            return False
        return True

    def hand_over(self, package: str) -> None:
        # Schedule polling continues while aiohttp drains event streams.
        # Another GracefulExit there would interrupt the pending exec.
        if self.script is not None:
            return
        LOG.info("Handing over to the receiver in package %s", package[:12])
        self.script = self.packages / package / "public_receiver.py"
        asyncio.get_running_loop().call_soon(_stop)


SUCCESSOR = web.AppKey("radio.receiver.successor", Successor)


def _stop():
    raise web.GracefulExit


def build_receiver(*, origin: str, port: int, data: Path, clock=time.time, ffmpeg: str | None = None,
                   serve_site: bool = False, packages: Path | None = None, handover: str | None = None):
    public = urlsplit(origin)
    if (not public.hostname or public.username is not None or public.password is not None
            or public.scheme not in ("http", "https") or public.path not in ("", "/")
            or public.query or public.fragment or not 0 < port < 65536):
        raise ValueError("Supply the station origin and public loopback port")
    authority = public.netloc.lower()
    hosts = {authority}
    if public.port is None:
        hosts.add(authority + (":443" if public.scheme == "https" else ":80"))
    upstream = f"http://127.0.0.1:{port}"
    site = _load_site() if serve_site else {}
    # The worker shows whether this receiver runs what the last publish
    # shipped. Every package module is imported by now.
    code = loaded_code(HERE, list(sys.modules.values()))
    versions = report_headers(site_digest(site) if serve_site else FORWARDS, code)
    successor = Successor(packages, code) if packages is not None else None
    # The package the station runs from, while it answers.
    station_package: str | None = None

    # Each page file, at one route the station serves it from.
    routes = {name: path for path, (name, _) in STATIC_FILES.items()}
    refused: str | None = None
    # A page whose files hash to another name, or whose request the station
    # refuses (a 3xx or 4xx answer), gives the same answer every poll, so it is
    # not fetched again until the station names another page. A server error,
    # a lost connection or a timeout may pass and is retried.
    settled: str | None = None

    def refuse(offered: str, reason: str, *, final: bool = False) -> None:
        # Warned once per offered page.
        nonlocal refused, settled
        if final:
            settled = offered
        if refused != offered:
            refused = offered
            LOG.warning("Keeping the receiver page; the station's page %s did not arrive whole: %s",
                        offered[:12], reason)

    async def follow(offered: str) -> None:
        """Hold the station's page once every file arrives and matches its name."""
        nonlocal refused
        files = {}
        path = None
        try:
            async with asyncio.timeout(FOLLOW_SECONDS):
                for name, path in routes.items():
                    async with snapshots.get(
                        upstream + path, headers={"Host": authority}, allow_redirects=False,
                        timeout=ClientTimeout(total=2),
                    ) as res:
                        if res.status != 200:
                            return refuse(offered, f"{path} answered {res.status}",
                                          final=res.status < HTTPStatus.INTERNAL_SERVER_ERROR)
                        files[name] = await res.read()
        except DISCONNECT as exc:
            return refuse(offered, f"{path} did not arrive: {exc!r}")
        # Every route answered 200; an empty or missing file cannot match the
        # name, because the station leaves it out of the page it names.
        if site_digest(files) != offered:
            return refuse(offered, "the files differ from the page the station named; a publish that adds "
                                   "or removes a page file needs the receiver started from that release",
                          final=True)
        before = versions[SITE_HEADER]
        # One step with no await: a request sees the old page or the new one.
        site.clear()
        site.update(files)
        versions[SITE_HEADER] = offered
        refused = None
        LOG.info("Receiver page follows the station: %s -> %s", before[:12], offered[:12])

    def site_response(asset, policies=()):
        name, mime = asset
        response = web.Response(body=site[name], headers={"Content-Type": mime, "X-Radio-Receiver": "site"})
        for policy in policies:
            response.headers.add("Content-Security-Policy", policy)
        return response

    @web.middleware
    async def security_middleware(req: web.Request, handler):
        try:
            resp = await handler(req)
            if not resp.prepared:
                _apply_security_headers(resp)
            return resp
        except web.HTTPException as exc:
            _apply_security_headers(exc)
            raise
        except Exception:
            LOG.exception("Unhandled error on %s %s", req.method, req.path)
            return _apply_security_headers(
                web.json_response({"error": "Internal server error"}, status=500)
            )

    app = web.Application(
        middlewares=[security_middleware],
        client_max_size=MAX_JSON_BODY,
        handler_args={"auto_decompress": False},
    )
    app[BREAKS_CHECKED] = asyncio.Event()
    app[SCHEDULE_CHECKED] = asyncio.Event()
    if successor:
        app[SUCCESSOR] = successor
    snapshots: ClientSession
    relays: ClientSession
    fallback = Continuity()
    app[STATION_CLOCK] = fallback
    previous = Continuity.resume(handover, clock(), HERE.name) if handover else None
    observations = count()
    media = asyncio.Semaphore(4)
    channel_locks: dict[str, asyncio.Lock] = {}

    async def load_library():
        if fallback.reserve and await asyncio.to_thread(fallback.reserve.current):
            return
        fallback.replace(None)
        try:
            reserve = (await asyncio.to_thread(Reserve.load, data, ffmpeg=ffmpeg)
                       if ffmpeg else await asyncio.to_thread(Reserve.load, data))
            fallback.replace(reserve)
            LOG.info("Verified %d station break recordings", len(fallback.reserve.clips))
        except (OSError, ValueError, OverflowError, TypeError, KeyError, RecursionError) as exc:
            LOG.warning("Waiting for approved station breaks (%s)", type(exc).__name__)
        finally:
            app[BREAKS_CHECKED].set()

    async def refresh():
        # The public schedule also warms channels with no listeners. Disabled
        # channels disappear, and a station in rehearsal must stay off air.
        nonlocal station_package
        offered = None

        async def station(ch=None):
            nonlocal offered, station_package
            seq = next(observations)
            # A request already in flight when the check finishes can still
            # name a release that the station has since withdrawn.
            checked = successor.checked_package if successor else None
            requested_at = clock()
            async with snapshots.get(
                upstream + "/station", params={"ch": ch} if ch else None,
                headers={"Host": authority, **versions}, allow_redirects=False, timeout=ClientTimeout(total=2),
            ) as res:
                if res.status != 200:
                    # A default lookup with no enabled channels returns 400.
                    # An unknown listener-supplied channel cannot revoke others.
                    if ch is None:
                        station_package = None
                        if 400 <= res.status < 500:
                            fallback.withdraw(seq)
                    return None
                state = await res.json()
                selected = state["selected_channel"]
                accepted = fallback.observe_station(state, seq, requested_at=requested_at, received_at=clock())
                if ch is None:
                    offered = offered_page(res.headers)
                    station_package = offered_package(res.headers)
                    if accepted and successor and checked is not None and station_package == checked:
                        successor.hand_over(checked)
                return selected

        try:
            first = await station()
            if first:
                for ch in list(fallback.channels):
                    if ch != first:
                        await station(ch)
            # A receiver without its own copy already relays the station's page.
            if site and offered is not None and offered not in (versions[SITE_HEADER], settled):
                await follow(offered)
        except DISCONNECT:
            station_package = None
        except (ValueError, KeyError, TypeError, RecursionError, AttributeError):
            LOG.warning("No usable station schedule")
        finally:
            app[SCHEDULE_CHECKED].set()

    async def check_receiver():
        if successor and station_package is not None:
            await successor.prepare(station_package)

    async def run(update):
        while True:
            await update()
            await asyncio.sleep(POLL_SECONDS)

    def client(limit: int) -> ClientSession:
        return ClientSession(
            connector=TCPConnector(limit=limit), cookie_jar=DummyCookieJar(), auto_decompress=False,
            skip_auto_headers={"Content-Type", "Accept-Encoding"}, trust_env=False,
        )

    async def lifespan(_app):
        nonlocal snapshots, relays
        # The relay pool adds no connection limit (0 = none) below the
        # station's own SSE limits. Each relayed stream still holds two open
        # files here, so the process's open-file limit bounds both pools.
        async with client(CONNECTOR_LIMIT) as snapshots, client(0) as relays:
            # Serving the producer and noticing a signoff must not wait for
            # a full FFmpeg pass through the station's master recordings.
            # Neither may they wait for another receiver to load.
            jobs = [asyncio.create_task(run(update)) for update in (refresh, load_library, check_receiver)]
            try:
                yield
            finally:
                for job in jobs:
                    job.cancel()
                for job in jobs:
                    with suppress(asyncio.CancelledError):
                        await job

    app.cleanup_ctx.append(lifespan)

    def disconnected_clock():
        return fallback.during_restart(previous, clock()) if previous else fallback

    def unavailable():
        return _bridge_response(web.json_response(
            {"error": "The station connection is unavailable", "continuity": True}, status=503,
        ))

    async def bridge_audio(req):
        async with media:
            source = disconnected_clock()
            item = source.audio_for(req.path, clock())
            if not item or not source.reserve:
                raise web.HTTPNotFound()
            body = await asyncio.to_thread(source.reserve.audio, item.clip)
        if not body or disconnected_clock().audio_for(req.path, clock()) is not item:
            raise web.HTTPNotFound()
        headers = {"Accept-Ranges": "bytes"}
        status = 200
        if "Range" in req.headers:
            span = _parse_range(req.headers["Range"], len(body))
            if not span:
                return _bridge_response(web.Response(
                    status=416,
                    headers={"Content-Range": f"bytes */{len(body)}", "Accept-Ranges": "bytes"},
                ))
            a, b = span
            headers["Content-Range"] = f"bytes {a}-{b}/{len(body)}"
            body = body[a:b + 1]
            status = 206
        return _bridge_response(web.Response(body=body, status=status, headers=headers, content_type="audio/mpeg"))

    async def when_disconnected(req, seq):
        if req.method in {"GET", "HEAD"} and req.path in STATIC_FILES:
            filename, mime = STATIC_FILES[req.path]
            body = await asyncio.to_thread(_read_static_safe, filename)
            if body:
                return _bridge_response(web.Response(body=body, headers={"Content-Type": mime}))
        source = disconnected_clock()
        if source.channels and req.method in {"GET", "HEAD"} and req.path in {"/station", "/on-air"}:
            cid = source.channel_id(req.query.get("ch"))
            at = clock()
            # Only the active span came across. Its end says nothing about
            # the next programme, or a channel that wasn't on air then.
            if source is previous and not source.window(cid, at):
                return unavailable()
            if cid not in source.channels:
                raise web.HTTPBadRequest(text="Unknown channel")
            if req.path == "/station":
                return _bridge_response(web.json_response(source.station_view(cid, at)))
            # Only advertise a recording if its current approval and bytes still match.
            lock = channel_locks.setdefault(cid, asyncio.Lock())
            async with lock:
                excluded = set()
                while True:
                    if (source is not disconnected_clock() or cid not in source.channels
                            or source.air_at.get(cid, -1) > seq or source.revoked_at > seq):
                        raise web.HTTPServiceUnavailable()
                    now = clock()
                    if source is previous and not source.window(cid, now):
                        return unavailable()
                    view = source.air_view(cid, now, excluded)
                    slot = view["playing"]
                    if not slot or slot["kind"] != "spot":
                        break
                    item = source.audio_for(slot["audio_url"], now)
                    reserve = source.reserve
                    if not item or not reserve:
                        raise web.HTTPServiceUnavailable()
                    async with media:
                        valid = await asyncio.to_thread(reserve.audio, item.clip)
                    if (source is not disconnected_clock() or cid not in source.channels
                            or source.air_at.get(cid, -1) > seq or source.revoked_at > seq or source.reserve is not reserve):
                        # A live response, revocation or reload won during the disk check.
                        raise web.HTTPServiceUnavailable()
                    if not valid:
                        excluded.add(item.clip.filename)
                        continue
                    after = clock()
                    if source.audio_for(item.path, after) is not item:
                        if source.playing.get(cid) is item and after >= item.end:
                            # The clip reached its boundary during the disk read; advance cleanly.
                            continue
                        raise web.HTTPServiceUnavailable()
                    break
            return _bridge_response(web.json_response(view))
        # Never retry a mutation or report a successful intake without a receipt.
        return unavailable()

    async def forward(req):
        values = req.headers.getall("Host", [])
        if len(values) != 1 or values[0].strip().lower() not in hosts:
            raise web.HTTPForbidden()
        if req.method not in ("GET", "HEAD", "POST"):
            raise web.HTTPMethodNotAllowed(req.method, ("GET", "HEAD", "POST"))
        if not req.raw_path.startswith("/") or req.raw_path.startswith("//"):
            raise web.HTTPBadRequest()
        if "Content-Encoding" in req.headers:
            raise web.HTTPUnsupportedMediaType()
        if req.path.startswith("/voice/bridge-") and req.method in ("GET", "HEAD"):
            return await bridge_audio(req)

        headers = [(k, v) for k, v in req.headers.items() if k.lower() in REQUEST_HEADERS]
        headers.append(("Host", authority))
        # Even when this relay has a loopback address, it is not a direct
        # studio or voice browser. Only the relay can supply this header.
        headers.append(("X-Forwarded-Host", authority))
        body = None
        if req.can_read_body:
            try:
                body = await asyncio.wait_for(req.read(), timeout=BODY_READ_TIMEOUT)
            except TimeoutError:
                exc = web.HTTPRequestTimeout(
                    text=json.dumps({"error": "Request body read timed out"}),
                    content_type="application/json",
                )
                exc.force_close()
                raise exc
        snapshot = req.path in {"/station", "/on-air"} and req.method == "GET"
        asset = STATIC_FILES.get(req.path) if site and req.method in {"GET", "HEAD"} else None
        if asset and not asset[1].startswith("text/html"):
            return site_response(asset)
        seq = next(observations)
        requested_at = clock() if snapshot and req.path == "/station" else None
        limit = SNAPSHOT_SECONDS if snapshot else SITE_SECONDS if asset else None
        timeout = ClientTimeout(total=limit, sock_connect=1, sock_read=45)
        response = None
        try:
            async with (snapshots if snapshot else relays).request(
                req.method, URL(upstream + req.raw_path, encoded=True), data=body, headers=headers,
                allow_redirects=False, timeout=timeout,
            ) as res:
                # A live station sets the document policy for its music providers.
                # Its content length, validators and encoding belong to a different page.
                if asset and res.status == 200:
                    return site_response(asset, res.headers.getall("Content-Security-Policy", []))
                out = _response_headers(res.headers)
                if (snapshot and req.path == "/station" and "ch" not in req.query
                        and 400 <= res.status < 500):
                    fallback.withdraw(seq)
                if snapshot and res.status == 200:
                    data_bytes = await res.read()
                    try:
                        state = json.loads(data_bytes)
                        if not isinstance(state, dict):
                            raise ValueError("Expected JSON object")
                        if req.path == "/station":
                            accepted = fallback.observe_station(state, seq, requested_at=requested_at, received_at=clock())
                        else:
                            accepted = fallback.observe_air(state, seq)
                    except (ValueError, KeyError, TypeError, RecursionError, AttributeError):
                        LOG.warning("Unusable upstream snapshot on %s", req.path)
                        return web.json_response(
                            {"error": "The station response was unavailable"},
                            status=503,
                            headers={"Cache-Control": "no-store"},
                        )
                    if not accepted:
                        raise web.HTTPServiceUnavailable(headers={"Cache-Control": "no-store"})
                    return web.Response(body=data_bytes, headers=out)
                response = web.StreamResponse(status=res.status, headers=out)
                _apply_security_headers(response)
                try:
                    await asyncio.wait_for(response.prepare(req), timeout=STREAM_WRITE_TIMEOUT)
                    async for part in res.content.iter_any():
                        await asyncio.wait_for(response.write(part), timeout=STREAM_WRITE_TIMEOUT)
                    await asyncio.wait_for(response.write_eof(), timeout=STREAM_WRITE_TIMEOUT)
                except (TimeoutError, ConnectionError, OSError):
                    response.force_close()
                    if req.transport:
                        req.transport.close()
                    return response
                return response
        except DISCONNECT:
            if response is not None:
                # A partial stream or SSE connection cannot turn into a new
                # HTTP response. Let the browser reconnect at the live edge.
                response.force_close()
                if req.transport:
                    req.transport.close()
                return response
            if asset:
                return site_response(asset)
            return await when_disconnected(req, seq)

    app.router.add_route("*", "/{path:.*}", forward)
    return app


def _listen(port: int) -> socket.socket:
    """Take the socket the receiver before this one left open, or open one."""
    left = os.environ.pop(LISTEN_FD, None)
    return socket.create_server(("127.0.0.1", port)) if left is None else socket.socket(fileno=int(left))


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--origin", required=True)
    parser.add_argument("--public-port", type=int, required=True, help="Existing Radio public HTTP worker port")
    parser.add_argument("--listen-port", type=int, required=True, help="Separate loopback port for the public tunnel")
    parser.add_argument("--data-dir", type=Path, required=True, help="Owner-controlled station break library")
    parser.add_argument("--serve-site", action="store_true",
                        help="Hold a copy of the listener page: load this release's page at startup, "
                             "take the page the station publishes while connected, and serve the copy "
                             "online and during a disconnect")
    parser.add_argument("--packages", type=Path,
                        help="Published radio packages (<base>/.masc/packages/.<installation>.published). "
                             "When a publish changes the receiver's code, this process replaces itself with "
                             "the receiver in the package the station runs from")
    parser.add_argument("--ffmpeg", type=str, help="Path to ffmpeg binary")
    parser.add_argument("--check", action="store_true", help="Load this receiver, then exit without listening")
    args = parser.parse_args(argv)
    if args.listen_port == args.public_port or not 0 < args.listen_port < 65536:
        parser.error("Choose a separate listener port")
    os.umask(0o077)
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(name)s %(message)s")
    windows = os.environ.pop(CURRENT_WINDOWS, None)
    app = build_receiver(
        origin=args.origin, port=args.public_port, data=args.data_dir, ffmpeg=args.ffmpeg, serve_site=args.serve_site,
        packages=args.packages, handover=windows if LISTEN_FD in os.environ and not args.check else None,
    )
    if args.check:
        return

    async def on_time(_app):
        hold_clock_priority()

    app.on_startup.append(on_time)
    listening = _listen(args.listen_port)
    # The server closes its socket when it stops. A second handle keeps the
    # port open until the next receiver accepts on it.
    held = listening.dup()
    web.run_app(app, sock=listening, access_log=None, handler_cancellation=True, shutdown_timeout=STOP_SECONDS)
    successor = app.get(SUCCESSOR)
    if successor and successor.script:
        os.set_inheritable(held.fileno(), True)
        os.environ[LISTEN_FD] = str(held.fileno())
        if windows := app[STATION_CLOCK].handover(time.time(), successor.script.parent.name):
            os.environ[CURRENT_WINDOWS] = windows
        os.execv(sys.executable, _command(successor.script))


if __name__ == "__main__":
    main()
