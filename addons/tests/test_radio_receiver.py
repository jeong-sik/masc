"""Black-box public listener checks using only an HTTP origin and approved breaks."""
from __future__ import annotations

import asyncio
import hashlib
import json
from pathlib import Path
import sys
import tempfile
import threading
import unittest
from unittest.mock import patch

ADDONS = Path(__file__).resolve().parents[1]
for p in (ADDONS, ADDONS / "radio"):
    sys.path.insert(0, str(p))

try:
    from aiohttp import web
    from aiohttp.test_utils import TestClient, TestServer
    from public_receiver import BREAKS_CHECKED, CONNECTOR_LIMIT, SCHEDULE_CHECKED, STATION_CLOCK, build_receiver
    from receiver_breaks import HANDOVER_SECONDS, Continuity, Reserve
except ModuleNotFoundError as exc:
    if exc.name != "aiohttp":
        raise
    web = None


@unittest.skipIf(web is None, "aiohttp required")
class PublicReceiverTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name)
        self.now = 1797210000.0
        self.start = self.now
        self.mode = "live"
        self.one_play_per_day = False
        self.song_cooldown_hours = 0
        self.backchannel = None
        self.pending = asyncio.Event()
        self.release = asyncio.Event()
        self.sent = []
        self.audio = self.home / "station-breaks"
        self.audio.mkdir()
        self.inventory = self.home / "station-breaks.json"

        def clip(label, kind="original", **schedule):
            data = b"ID3" + label.encode() * 100
            digest = hashlib.sha256(data).hexdigest()
            (self.audio / (digest + ".mp3")).write_bytes(data)
            return dict(title=label, notice="Our station plays " + label, sha256=digest, seconds=30,
                        music_after=5 if kind == "original" else None, kind=kind, **schedule)

        self.clips = [
            clip("ID", "bumper"), clip("winter", channels=["main"], months=[12]),
            clip("new year", months=[1]), clip("cinema", channels=["cinema"]),
            clip("expired", ends_at="2026-12-01T00:00:00+09:00"),
            clip("commercial", "ad", minute=30, starts_at="2026-01-01T00:00:00+09:00",
                 ends_at="2027-01-01T00:00:00+09:00"),
        ]
        self.inventory.write_text(json.dumps({"version": 2, "clips": self.clips}))
        # Keep the fixtures independent of external encoders.
        durations = patch("station_breaks.probe_audio_duration", return_value=30)
        durations.start()
        self.addCleanup(durations.stop)
        self.origin = TestServer(self.source())
        await self.origin.start_server()
        self.addAsyncCleanup(self.origin.close)
        self.address = dict(Host="radio.example")
        self.port = self.origin.port
        app = build_receiver(origin="https://radio.example", port=self.port, data=self.home,
                             clock=lambda: self.now)
        self.client = TestClient(TestServer(app))
        await self.client.start_server()
        self.addAsyncCleanup(self.client.close)
        await self.ready(app)

    async def ready(self, app):
        for key in (SCHEDULE_CHECKED, BREAKS_CHECKED):
            await asyncio.wait_for(app[key].wait(), 5)

    def source(self):
        application = web.Application()

        async def reply(req):
            ch = req.query.get("ch", "main")
            if req.path == "/station":
                start = self.start + (80 if ch == "cinema" else -30)
                return web.json_response({
                    "station": {"name": "Test", "timezone": "Asia/Seoul", "mode": self.mode,
                                "one_play_per_day": self.one_play_per_day,
                                "song_cooldown_hours": self.song_cooldown_hours},
                    "selected_channel": ch,
                    "channels": [{"id": key, "name": key.upper(), "frequency": key, "schedule_mode": "scheduled",
                                  "state": "live" if key == "main" else "off_schedule"} for key in ("main", "cinema")],
                    "schedule": [{"start": start, "end": self.start + 150, "title": "Today", "credit": "Presenter"}],
                    "capabilities": {"sse": True},
                })
            if req.path == "/on-air":
                if req.query.get("delay") == "before":
                    self.pending.set()
                    await self.release.wait()
                if req.query.get("song"):
                    return web.json_response({
                        "channel": {"id": ch}, "mode": "live", "state": "live", "now": self.now,
                        "playing": {"kind": "track", "id": "older-song", "track": {"source": "youtube"},
                                    "started_at": self.start - 1, "ends_at": self.start + 35},
                    })
                if req.query.get("cancel"):
                    return web.json_response({"channel": {"id": ch, "on_schedule": False}, "mode": self.mode,
                                              "state": "off_schedule", "now": self.now, "playing": None})
                playing = {"kind": "voice", "id": "spoken", "text": "one live sentence",
                           "ends_at": self.start + 35, "elapsed": self.now - self.start,
                           "remaining": self.start + 35 - self.now}
                if self.backchannel is not None:
                    cue = playing["backchannel"] = dict(self.backchannel)
                    if req.query.get("cue") == playing["id"] and cue.get("audio_url"):
                        cue["audio_base64"] = "SUQz"
                result = web.json_response({"channel": {"id": ch}, "mode": self.mode, "state": "live",
                                            "now": self.now, "playing": playing})
                if "delay" in req.query:
                    self.pending.set()
                    await self.release.wait()
                    if req.query["delay"] == "lost":
                        req.transport.close()
                return result
            if req.path == "/events":
                out = web.StreamResponse(headers={"Content-Type": "text/event-stream"})
                await out.prepare(req)
                await out.write(b"event: update\n\n")
                await self.finish.wait()
                return out
            if req.method == "POST":
                self.sent.append((req.raw_path, req.headers.get("Origin"), await req.read()))
                return web.json_response({"accepted": True}, status=201)
            if req.path == "/voice/live.mp3":
                return web.Response(body=b"bc", status=206, headers={"Content-Range": "bytes 1-2/4"})
            if req.path in ("/", "/index.html"):
                if req.query.get("closed"):
                    raise web.HTTPForbidden()
                return web.Response(text="station page", headers={
                    "Content-Security-Policy": "script-src 'self' https://js-cdn.music.apple.com",
                    "ETag": '"station-copy"',
                })
            if req.path == "/player.js":
                return web.Response(text="station player")
            raise web.HTTPNotFound()

        application.router.add_route("*", "/{tail:.*}", reply)
        return application

    async def get(self, path="/on-air", **headers):
        return await self.client.get(path, headers={**self.address, **headers})

    async def restart_without_origin(self):
        clock = self.client.server.app[STATION_CLOCK]
        self.assertEqual((await self.get("/on-air?song=1")).status, 200)
        handover = clock.handover(self.now, "radio")
        self.assertNotIn("older-song", handover)
        self.assertNotIn("Presenter", handover)
        await self.origin.close()
        await self.client.close()
        app = build_receiver(origin="https://radio.example", port=self.port, data=self.home,
                             clock=lambda: self.now, handover=handover)
        self.client = TestClient(TestServer(app))
        self.addAsyncCleanup(self.client.close)
        await self.client.start_server()
        await self.ready(app)
        # Nothing heard from the producer yet. A second restart cannot extend this lease.
        self.assertIsNone(app[STATION_CLOCK].handover(self.now, "radio"))

    async def test_receiver_carries_only_a_current_window_and_rechecks_a_spoken_id(self):
        await self.restart_without_origin()
        response = await self.get("/station")
        self.assertEqual((response.status, response.headers["X-Radio-Receiver"]), (200, "continuity"))
        data = await response.json()
        self.assertTrue(data["schedule"][0]["is_current"])
        self.assertEqual([v["id"] for v in data["channels"]], ["main"])
        air = await (await self.get()).json()
        self.assertEqual(air["playing"]["kind"], "spot")
        audio = air["playing"]["audio_url"]
        part = await self.get(audio, Range="bytes=0-4")
        self.assertEqual((part.status, await part.read()), (206, b"ID3ID"))
        self.inventory.unlink()
        self.assertEqual((await self.get(audio)).status, 404)
        self.now += 81
        # The old receiver knew a cinema slot would start 80 seconds later.
        # A disconnected successor cannot say the channel is off or on air.
        for route in ("/on-air?ch=cinema", "/station?ch=cinema"):
            self.assertEqual((await self.get(route)).status, 503)
        self.now = self.start + HANDOVER_SECONDS
        self.assertEqual((await self.get("/station")).status, 503)
        self.assertEqual((await self.get()).status, 503)

    async def test_origin_pause_during_a_carried_id_permanently_revokes_it(self):
        await self.restart_without_origin()
        audio = (await (await self.get()).json())["playing"]["audio_url"]
        self.mode = "paused"
        async with TestServer(self.source(), port=self.port):
            fresh = await self.get("/station")
            self.assertEqual((await fresh.json())["station"]["mode"], "paused")
        self.assertEqual((await self.get(audio)).status, 404)
        self.assertIsNone((await (await self.get()).json())["playing"])
        self.assertIsNone(self.client.server.app[STATION_CLOCK].handover(self.now, "radio"))

    async def test_carried_windows_cannot_outlive_a_programme_or_restart_a_stopped_station(self):
        self.now = self.start + 142
        state = self.client.server.app[STATION_CLOCK]
        await self.get("/station")
        await self.restart_without_origin()
        playing = (await (await self.get()).json())["playing"]
        self.assertEqual(playing["ends_at"], self.start + 150)
        self.now += 8
        for route in ("/on-air", "/station"):
            self.assertEqual((await self.get(route)).status, 503)
        state.withdraw(900)
        self.assertIsNone(state.handover(self.now, "radio"))

    async def test_only_the_intended_release_can_take_the_active_hours(self):
        state = self.client.server.app[STATION_CLOCK]
        payload = state.handover(self.now, "b" * 64)
        self.assertIsNotNone(Continuity.resume(payload, self.now, "b" * 64))
        self.assertIsNone(Continuity.resume(payload, self.now, "c" * 64))
        self.assertIsNone(Continuity.resume(payload, self.now + HANDOVER_SECONDS, "b" * 64))
        self.assertIsNone(Continuity.resume(payload, self.now - 1, "b" * 64))
        state.channels["main"]["name"] = "N" * 17000
        self.assertIsNone(state.handover(self.now, "b" * 64))

    async def test_unknown_default_channel_cannot_silently_switch_to_another(self):
        state = self.client.server.app[STATION_CLOCK]
        self.now += 85
        state.schedule["main"] = []
        payload = state.handover(self.now, "radio")
        await self.origin.close()
        app = build_receiver(origin="https://radio.example", port=self.port, data=self.home,
                             clock=lambda: self.now, handover=payload)
        async with TestClient(TestServer(app)) as listener:
            await self.ready(app)
            self.assertEqual((await listener.get("/station", headers=self.address)).status, 503)
            response = await listener.get("/station?ch=cinema", headers=self.address)
            self.assertEqual((await response.json())["selected_channel"], "cinema")

    async def test_origin_recovery_withdraws_even_a_response_waiting_for_station_audio(self):
        await self.restart_without_origin()
        checking, release = threading.Event(), threading.Event()
        read = Reserve.audio

        def held(reserve, clip):
            checking.set()
            if not release.wait(5):
                raise TimeoutError("Station did not resume")
            return read(reserve, clip)

        with patch.object(Reserve, "audio", held):
            pending = asyncio.create_task(self.get())
            try:
                self.assertTrue(await asyncio.to_thread(checking.wait, 5))
                async with TestServer(self.source(), port=self.port):
                    self.assertEqual((await self.get("/on-air")).headers["X-Radio-Receiver"], "origin")
            finally:
                release.set()
            self.assertEqual((await pending).status, 503)

    async def test_receiver_site_keeps_one_player_while_the_station_supplies_live_audio(self):
        self.assertEqual(await (await self.get("/player.js")).text(), "station player")
        app = build_receiver(origin="https://radio.example", port=self.port, data=self.home,
                             clock=lambda: self.now, serve_site=True)
        here = ADDONS / "radio" / "site"
        async with TestClient(TestServer(app)) as client:
            await self.ready(app)

            async def fetch(path):
                return await client.get(path, headers=self.address)

            self.assertEqual((await client.get("/player.js", headers={"Host": "other.example"})).status, 403)
            self.assertEqual((await fetch("/?closed=1")).status, 403)
            page = await fetch("/?ch=main")
            html = (here / "index.html").read_bytes()
            self.assertEqual(await page.read(), html)
            self.assertEqual(page.headers["X-Radio-Receiver"], "site")
            self.assertEqual(page.headers["Content-Security-Policy"],
                             "script-src 'self' https://js-cdn.music.apple.com")
            self.assertNotIn("ETag", page.headers)
            head = await client.head("/index.html", headers=self.address)
            self.assertEqual((head.content_length, await head.read()), (len(html), b""))
            self.assertEqual(head.headers["Content-Security-Policy"], page.headers["Content-Security-Policy"])
            self.assertEqual((await fetch("/unlisted.js")).status, 404)
            self.assertEqual((await fetch("/on-air")).headers["X-Radio-Receiver"], "origin")
            self.assertEqual(await (await fetch("/voice/live.mp3")).read(), b"bc")
            for path in ("/player.js", "/listening.js"):
                expected = (here / path[1:]).read_bytes()
                response = await fetch(path)
                self.assertEqual(response.headers["X-Radio-Receiver"], "site")
                self.assertEqual(await response.read(), expected)
                meta = await client.head(path, headers=self.address)
                self.assertEqual((meta.content_length, await meta.read()), (len(expected), b""))
            await self.origin.close()
            baseline = await self.get("/")
            self.assertEqual((baseline.status, await baseline.read()), (200, html))
            with patch("public_receiver._read_static_safe", return_value=None):
                offline = await fetch("/index.html")
                self.assertEqual(await offline.read(), html)
                self.assertEqual(offline.headers["Content-Security-Policy"], baseline.headers["Content-Security-Policy"])
                self.assertEqual(await (await fetch("/player.js")).read(), (here / "player.js").read_bytes())

    async def test_receiver_rejects_an_incomplete_site_before_listening(self):
        with patch("public_receiver._read_static_safe", side_effect=lambda f: None if f == "player.js" else b"ok"):
            with self.assertRaises(ValueError):
                build_receiver(origin="https://radio.example", port=self.port, data=self.home, serve_site=True)

    async def test_request_integrity_and_live_stream(self):
        resp = await self.get("/voice/live.mp3", Range="bytes=1-2")
        self.assertEqual(resp.headers["X-Radio-Receiver"], "origin")
        self.assertEqual((resp.status, resp.headers["Content-Range"], await resp.read()), (206, "bytes 1-2/4", b"bc"))
        self.assertEqual((await self.get("/missing")).status, 404)
        self.assertEqual((await self.get("/station", Host="other.example")).status, 403)
        headers = dict(self.address, Origin="https://radio.example", **{"Content-Type": "application/json"})
        body = '{"name":"하루"}'.encode()
        resp = await self.client.post("/request?ch=main", headers=headers, data=body)
        self.assertEqual(resp.status, 201)
        self.assertEqual(self.sent, [("/request?ch=main", headers["Origin"], body)])
        self.finish = asyncio.Event()
        try:
            resp = await self.get("/events")
            self.assertEqual(await asyncio.wait_for(resp.content.readline(), 2), b"event: update\n")
        finally:
            self.finish.set()

    async def test_open_streams_cannot_starve_snapshots_or_requests(self):
        self.finish = asyncio.Event()
        streams = []

        async def listen():
            resp = await asyncio.wait_for(self.get("/events"), 2)
            streams.append(resp)
            self.assertEqual(await asyncio.wait_for(resp.content.readline(), 2), b"event: update\n")

        try:
            # One stream per pooled connection, then one more of each kind.
            for _ in range(CONNECTOR_LIMIT):
                await listen()
            station = await asyncio.wait_for(self.get("/station"), 1)
            self.assertEqual(station.headers["X-Radio-Receiver"], "origin")
            headers = dict(self.address, Origin="https://radio.example", **{"Content-Type": "application/json"})
            sent = await asyncio.wait_for(self.client.post("/request?ch=main", headers=headers, data=b"{}"), 1)
            self.assertEqual(sent.status, 201)
            await listen()
        finally:
            self.finish.set()
            for resp in streams:
                resp.close()

    async def test_receiver_without_air_log_uses_only_spoken_ids_on_a_no_repeat_day(self):
        self.one_play_per_day = True
        self.assertTrue((await (await self.get("/station")).json())["station"]["one_play_per_day"])
        await self.origin.close()
        self.now += 3
        state = await (await self.get()).json()
        self.assertTrue(state["continuity"])
        self.assertIsNone(state["playing"]["music_after"])
        self.assertEqual(await (await self.get(state["playing"]["audio_url"])).read(), b"ID3" + b"ID" * 100)

    async def test_receiver_respects_song_cooldown_without_a_midnight_limit(self):
        self.song_cooldown_hours = 48
        self.assertEqual((await (await self.get("/station")).json())["station"]["song_cooldown_hours"], 48)
        await self.origin.close()
        self.now += 3
        state = await (await self.get()).json()
        self.assertTrue(state["continuity"])
        self.assertIsNone(state["playing"]["music_after"])
        self.assertEqual(await (await self.get(state["playing"]["audio_url"])).read(), b"ID3" + b"ID" * 100)

    async def test_existing_and_new_listeners_share_approved_break_then_rejoin_now(self):
        self.assertEqual((await (await self.get()).json())["playing"]["id"], "spoken")
        await self.origin.close()
        self.now += 3
        self.assertEqual((await self.get("/")).status, 200)
        station = await (await self.get("/station")).json()
        self.assertFalse(station["capabilities"]["sse"])
        state = await (await self.get()).json()
        self.assertNotIn("one live sentence", str(state))
        self.assertTrue(state["continuity"])
        first = state["playing"]
        self.assertIn("winter", first["title"])
        self.assertEqual((first["kind"], first["music_after"], first["elapsed"]), ("spot", 5, 0))
        self.now += 12
        second = (await (await self.get("/on-air?ch=main")).json())["playing"]
        self.assertEqual((second["id"], second["elapsed"]), (first["id"], 12))
        reply = await self.get(first["audio_url"], Range="bytes=0-8")
        self.assertEqual((reply.status, await reply.read()), (206, b"ID3winter"))
        self.assertEqual((await self.get(first["audio_url"], Range="bytes=9000-")).status, 416)
        self.assertEqual((await self.client.post("/request", headers=self.address, json={})).status, 503)
        self.assertEqual(self.sent, [])
        self.assertEqual((await self.get("/health")).status, 503)
        back = TestServer(self.source(), port=self.port)
        await back.start_server()
        self.addAsyncCleanup(back.close)
        self.now += 1
        recovered = await (await self.get()).json()
        self.assertEqual((recovered["now"], recovered["playing"]["id"]), (self.now, "spoken"))
        self.assertEqual((await self.get(first["audio_url"])).status, 404)
        self.assertEqual(self.sent, [])

    async def test_join_during_downtime_respects_each_window_without_a_prior_listener(self):
        await self.origin.close()
        self.now += 10
        self.assertEqual((await self.get("/on-air?ch=missing")).status, 400)
        cinema = await (await self.get("/on-air?ch=cinema")).json()
        self.assertEqual((cinema["state"], cinema["playing"]), ("off_schedule", None))
        self.now = self.start + 80
        film = (await (await self.get("/on-air?ch=cinema")).json())["playing"]
        self.assertIn("cinema", film["title"])
        self.assertIn("winter", (await (await self.get()).json())["playing"]["title"])
        self.now = self.start + 150
        self.assertEqual((await (await self.get("/on-air?ch=cinema")).json())["state"], "off_schedule")
        self.assertEqual((await self.get(film["audio_url"])).status, 404)

    async def test_a_slow_station_is_still_the_station(self):
        await self.get("/on-air")
        slow = asyncio.create_task(self.get("/on-air?delay=before"))
        await asyncio.wait_for(self.pending.wait(), 5)
        # A busy host has held this answer for longer than two seconds.
        await asyncio.sleep(2.2)
        self.release.set()
        answer = await slow
        self.assertEqual(answer.headers["X-Radio-Receiver"], "origin")
        self.assertEqual((await answer.json())["playing"]["id"], "spoken")

    async def test_a_station_that_never_answers_gives_way_to_a_break(self):
        await self.get("/station")
        await self.get("/on-air")
        with patch("public_receiver.SNAPSHOT_SECONDS", 0.2):
            answer = await self.get("/on-air?delay=before")
        self.release.set()
        self.assertEqual(answer.headers["X-Radio-Receiver"], "continuity")
        self.assertTrue((await answer.json())["continuity"])

    async def test_no_air_after_an_observed_stop(self):
        self.mode = "off"
        await self.get("/station")
        await self.origin.close()
        self.assertIsNone((await (await self.get()).json())["playing"])

    async def test_late_disconnect_cannot_start_a_break_after_live_recovery(self):
        slow = asyncio.create_task(self.get("/on-air?delay=lost"))
        try:
            await asyncio.wait_for(self.pending.wait(), 2)
            self.assertEqual((await (await self.get()).json())["playing"]["id"], "spoken")
        finally:
            self.release.set()
        self.assertEqual((await slow).status, 503)

    async def test_same_live_content_reaches_both_listeners_in_reverse_order(self):
        for _ in range(2):
            self.pending.clear()
            self.release.clear()
            slow = asyncio.create_task(self.get("/on-air?delay=late"))
            try:
                await asyncio.wait_for(self.pending.wait(), 2)
                self.now += .1
                quick = await self.get()
                self.assertEqual(quick.status, 200)
            finally:
                self.release.set()
            earlier = await slow
            self.assertEqual(earlier.status, 200)
            self.assertEqual((await earlier.json())["playing"]["id"], "spoken")

    async def _overlap_cue_polls(self, *, inline_first, newer_cue, elapsed=.1):
        ordinary = "/on-air?ch=main"
        inline = ordinary + "&cue=spoken"
        first, second = (inline, ordinary) if inline_first else (ordinary, inline)
        self.pending.clear()
        self.release.clear()
        slow = asyncio.create_task(self.get(first + "&delay=late"))
        try:
            await asyncio.wait_for(self.pending.wait(), 2)
            self.now += elapsed
            self.backchannel = newer_cue
            quick = await self.get(second)
        finally:
            self.release.set()
        return await slow, quick

    async def test_reverse_cue_polls_keep_audio_only_on_the_explicit_request(self):
        self.now += 2.5
        self.backchannel = {"at_ms": 2500, "duration": .52, "speaker": "Guest", "text": "아하.",
                            "audio_url": "/voice/reaction.mp3"}
        for inline_first in (True, False):
            with self.subTest(inline_first=inline_first):
                slow, quick = await self._overlap_cue_polls(inline_first=inline_first, newer_cue=self.backchannel)
                self.assertEqual((slow.status, quick.status), (200, 200))
                inline, ordinary = (slow, quick) if inline_first else (quick, slow)
                self.assertEqual((await ordinary.json())["playing"]["backchannel"], self.backchannel)
                self.assertEqual((await inline.json())["playing"]["backchannel"],
                                 {**self.backchannel, "audio_base64": "SUQz"})

    async def test_delayed_inline_audio_cannot_outlive_a_changed_withdrawn_or_closed_cue(self):
        self.now += 2.5
        timing = {"at_ms": 2500, "duration": .52}
        active = {**timing, "speaker": "Guest", "text": "아하.", "audio_url": "/voice/reaction.mp3"}
        for newer in ({**active, "audio_url": "/voice/anotherclip.mp3"}, None, {**timing, "window_closed": True}):
            with self.subTest(newer=newer):
                self.backchannel = active
                slow, quick = await self._overlap_cue_polls(
                    inline_first=True, newer_cue=newer, elapsed=.52 if newer and newer.get("window_closed") else .1)
                self.assertEqual(quick.status, 200)
                self.assertEqual((await quick.json())["playing"].get("backchannel"), newer)
                self.assertEqual(slow.status, 503)
                self.assertNotIn(b"SUQz", await slow.read())

    async def test_live_reply_in_flight_is_not_forwarded_after_stop(self):
        slow = asyncio.create_task(self.get("/on-air?delay=late"))
        try:
            await asyncio.wait_for(self.pending.wait(), 2)
            self.mode = "off"
            self.assertEqual((await (await self.get("/station")).json())["station"]["mode"], "off")
        finally:
            self.release.set()
        self.assertEqual((await slow).status, 503)
        await self.origin.close()
        self.assertIsNone((await (await self.get()).json())["playing"])

    async def test_newer_producer_sample_wins_when_the_first_request_reads_audio_slowly(self):
        for cancel in (True, False):
            self.pending.clear()
            self.release.clear()
            query = "/on-air?delay=before" + ("&cancel=yes" if cancel else "")
            slow = asyncio.create_task(self.get(query))
            try:
                await asyncio.wait_for(self.pending.wait(), 2)
                if cancel:
                    current = await (await self.get("/on-air?song=yes")).json()
                    self.assertEqual(current["playing"]["id"], "older-song")
                self.assertEqual((await self.get("/station")).status, 200)
                self.now += .25
                if not cancel:
                    self.mode = "off"
            finally:
                self.release.set()
            self.assertEqual((await slow).status, 200)
            await self.origin.close()
            stopped = await (await self.get()).json()
            self.assertIsNone(stopped["playing"])
            self.assertEqual(stopped["state"], "off_schedule" if cancel else "off")
            if cancel:
                self.origin = TestServer(self.source(), port=self.port)
                await self.origin.start_server()
                self.addAsyncCleanup(self.origin.close)
                self.now += 1
                self.assertEqual((await self.get("/station")).status, 200)

    async def test_repeated_schedule_refresh_cannot_outvote_a_later_signoff(self):
        info = await (await self.get("/station")).json()
        state = {"channel": {"id": "main"}, "mode": "live", "now": self.now}
        for mode in ("off", "live"):
            for heard in (True, False):
                old = Continuity()
                old.replace(Reserve.load(self.home))
                old.observe_station(info, 1)
                if heard:
                    self.assertTrue(old.observe_air(state, 3))
                self.assertTrue(old.observe_station(info, 4))
                self.assertTrue(old.observe_air({**state, "state": "off_schedule",
                                                 "mode": mode, "now": self.now + .25}, 2))
                self.assertIsNone(old.air_view("main", self.now + 1)["playing"])

    async def test_library_parser_measures_exact_approval_snapshot(self):
        import station_breaks
        original_read = station_breaks.read_private_file
        self.inventory.write_text(json.dumps({"version": 2, "clips": [self.clips[0], self.clips[3]]}))

        def swapped(path, **kw):
            if path == self.inventory:
                return json.dumps({"version": 2, "clips": self.clips}).encode()
            return original_read(path, **kw)

        with patch.object(station_breaks, "read_private_file", side_effect=swapped):
            reserve = Reserve.load(self.home)
        self.assertEqual({clip.title for clip in reserve.clips}, {"ID", "cinema"})
        self.assertTrue(reserve.current())

    async def test_channel_updates_have_independent_schedule_and_retirement_watermarks(self):
        info = await (await self.get("/station")).json()
        cinema = await (await self.get("/station?ch=cinema")).json()
        old = Continuity()
        old.replace(Reserve.load(self.home))
        old.observe_station(info, 1)
        old.observe_station(cinema, 4)
        changed = {**info, "schedule": [{"start": self.now + 1, "end": self.now + 100}]}
        old.observe_station(changed, 3)
        self.assertIsNone(old.air_view("main", self.now)["playing"])
        self.assertIsNotNone(old.air_view("cinema", self.now + 80)["playing"])
        old.observe_station({**cinema, "channels": cinema["channels"][1:]}, 6)
        old.observe_station(cinema, 7)
        self.assertFalse(old.observe_station(info, 5))
        self.assertIsNone(old.air_view("main", self.now)["playing"])
        self.assertTrue(old.observe_station(info, 8))
        self.assertIsNotNone(old.air_view("main", self.now)["playing"])

    async def test_delayed_stop_only_retires_earlier_tracks(self):
        info = await (await self.get("/station")).json()
        old = Continuity()
        old.observe_station(info, 1)
        old.observe_station({**info, "selected_channel": "cinema"}, 2)
        song = {"id": "external", "kind": "track", "started_at": self.now - 4, "ends_at": self.now + 25,
                "track": {"source": "youtube"}}
        live = {"state": "live", "mode": "live", "playing": song, "channel": {"id": "main"}}
        old.observe_air(live, 3)
        old.observe_air({**live, "channel": {"id": "cinema"}, "now": self.now}, 5)
        old.observe_air({"channel": {"id": "cinema"}, "mode": "off", "now": self.now - 1}, 4)
        self.assertIsNone(old.air_view("main", self.now)["playing"])
        self.assertEqual(old.air_view("cinema", self.now)["playing"]["id"], "external")
        old.observe_air(live, 8)
        old.withdraw(7)
        self.assertEqual(old.air_view("main", self.now)["playing"]["id"], "external")
        self.assertNotIn("cinema", old.channels)

    async def test_retired_music_cannot_follow_a_restored_continuous_channel(self):
        info = await (await self.get("/station?ch=cinema")).json()
        info["channels"][0]["schedule_mode"] = "continuous"
        old = Continuity()
        old.observe_station(info, 1)
        old.observe_station({**info, "channels": info["channels"][1:]}, 3)
        old.observe_station(info, 4)
        song = {"id": "earlier", "kind": "track", "started_at": self.now - 4, "ends_at": self.now + 25,
                "track": {"source": "youtube"}}
        live = {"channel": {"id": "main"}, "mode": "live", "state": "live", "playing": song}
        self.assertFalse(old.observe_air(live, 2))
        self.assertIsNone(old.air_view("main", self.now)["playing"])
        self.assertTrue(old.observe_air(live, 5))
        self.assertFalse(old.observe_air(live, 2))
        demand = {**info, "channels": [{**info["channels"][0], "schedule_mode": "on_demand"},
                                       info["channels"][1]]}
        old.observe_station(demand, 6)
        old.observe_station(info, 7)
        self.assertIsNone(old.air_view("main", self.now)["playing"])
        self.assertTrue(old.observe_air(live, 8))
        self.assertTrue(old.observe_station({**demand, "selected_channel": "main", "schedule": []}, 9))
        self.assertTrue(old.observe_station({**info, "selected_channel": "main", "schedule": []}, 10))
        self.assertIsNone(old.air_view("main", self.now)["playing"])
        self.assertTrue(old.observe_air({**live, "channel": {"id": "main", "schedule_mode": "continuous"}}, 12))
        old.observe_station(demand, 11)
        self.assertEqual(old.air_view("main", self.now)["playing"]["id"], "earlier")

    async def test_old_station_document_cannot_override_a_reconfirmed_schedule(self):
        info = await (await self.get("/station")).json()
        old = Continuity()
        old.observe_station(info, 1)
        old.observe_station(info, 4)
        self.assertFalse(old.observe_station({**info, "schedule": []}, 3))
        self.assertFalse(old.observe_station({**info, "station": {**info["station"], "mode": "off"}}, 2))
        self.assertTrue(old.live)
        self.assertIsNotNone(old.window("main", self.now))
        old.observe_air({"channel": {"id": "main", "schedule_mode": "scheduled"}, "mode": "live"}, 6)
        stale = [{**info["channels"][0], "schedule_mode": "on_demand"}, info["channels"][1]]
        self.assertFalse(old.observe_station({**info, "channels": stale, "schedule": []}, 5))
        self.assertIsNotNone(old.window("main", self.now))

    async def test_early_signoff_replaces_cached_window_but_preserves_next_show(self):
        info = await (await self.get("/station")).json()
        info["schedule"].append({"start": self.now + 150, "end": self.now + 300})
        old = Continuity()
        old.replace(Reserve.load(self.home))
        old.observe_station(info, 1)
        earlier = old.air_view("main", self.now)["playing"]
        channel = {"id": "main", "on_schedule": False, "schedule_mode": "scheduled"}
        stopped = {"channel": channel, "mode": "live", "state": "off_schedule", "now": self.now}
        old.observe_air(stopped, 3)
        old.observe_station(info, 2)
        self.assertIsNone(old.audio_for(earlier["audio_url"], self.now))
        self.assertEqual(old.air_view("main", self.now)["state"], "off_schedule")
        self.assertIsNotNone(old.air_view("main", self.now + 150)["playing"])
        old.observe_air({**stopped, "channel": {**channel, "schedule_mode": "on_demand"}}, 4)
        self.assertIsNone(old.air_view("main", self.now + 150)["playing"])

    async def test_origin_timestamp_cannot_move_back_across_an_observed_stop(self):
        info = await (await self.get("/station")).json()
        old = Continuity()
        old.replace(Reserve.load(self.home))
        old.observe_station(info, 1)
        old.observe_air({"channel": {"id": "cinema"}, "mode": "off", "now": self.now}, 2)
        self.assertFalse(old.observe_air({"channel": {"id": "main"}, "mode": "live", "now": self.now - 1}, 3))
        self.assertIsNone(old.air_view("main", self.now)["playing"])

    async def test_snapshot_clock_preserves_recovery_and_only_allows_the_same_stage(self):
        info = await (await self.get("/station")).json()
        old = Continuity()
        old.observe_station(info, 1)
        stage = {"id": "stage-a", "elapsed": 2, "remaining": 38}
        live = {"channel": {"id": "main"}, "mode": "live", "stage": stage, "now": self.now}
        self.assertTrue(old.observe_air(live, 4))
        self.assertTrue(old.observe_air({**live, "stage": {**stage, "elapsed": 1, "remaining": 39}}, 3))
        self.assertFalse(old.observe_air({**live, "stage": {**stage, "id": "other"}}, 2))
        self.assertFalse(old.observe_air({**live, "mode": "off", "now": self.now - 1}, 5))
        self.assertTrue(old.live)
        self.assertTrue(old.observe_air(live, 6))

    async def test_clock_comparison_does_not_cross_a_station_mode_change(self):
        info = await (await self.get("/station")).json()
        old = Continuity()
        old.observe_station(info, 1)
        live = {"channel": {"id": "main"}, "mode": "live", "now": self.now}
        old.observe_air(live, 2)
        stopped = {**live, "mode": "off", "now": self.now + 2}
        self.assertTrue(old.observe_air(stopped, 4))
        self.assertTrue(old.observe_air({**live, "now": self.now + 3}, 3))
        self.assertTrue(old.live)
        old.observe_station({**info, "station": {**info["station"], "mode": "off"}}, 6)
        old.observe_station(info, 7)
        self.assertFalse(old.observe_air({**stopped, "now": self.now + 4}, 5))
        self.assertTrue(old.live)
        self.assertTrue(old.observe_air({**live, "now": self.now + 5}, 8))
        self.assertTrue(old.observe_station({**info, "schedule": []}, 10))
        self.assertFalse(old.observe_air({**live, "now": self.now + 6}, 9))

    async def test_empty_library_does_not_block_live_station(self):
        self.inventory.unlink()
        other = TestClient(TestServer(build_receiver(origin="https://radio.example", port=self.port,
                                                     data=self.home, clock=lambda: self.now)))
        await other.start_server()
        self.addAsyncCleanup(other.close)
        await self.ready(other.app)
        res = await other.get("/on-air", headers=self.address)
        self.assertEqual((await res.json())["playing"]["id"], "spoken")
        await self.origin.close()
        res = await other.get("/on-air", headers=self.address)
        self.assertIsNone((await res.json())["playing"])

    async def test_live_origin_and_schedule_do_not_wait_for_the_audio_probe(self):
        started, release = threading.Event(), threading.Event()
        load = Reserve.load

        def slow(path):
            started.set()
            if not release.wait(8):
                raise AssertionError("Audio check blocked the public receiver")
            return load(path)

        with patch.object(Reserve, "load", side_effect=slow):
            app = build_receiver(origin="https://radio.example", port=self.port, data=self.home, clock=lambda: self.now)
            other = TestClient(TestServer(app))
            self.addAsyncCleanup(other.close)
            try:
                await asyncio.wait_for(other.start_server(), 3)
                self.assertTrue(await asyncio.to_thread(started.wait, 3))
                await asyncio.wait_for(app[SCHEDULE_CHECKED].wait(), 3)
                res = await other.get("/on-air", headers=self.address)
                self.assertEqual((await res.json())["playing"]["id"], "spoken")
                await self.origin.close()
                res = await other.get("/on-air", headers=self.address)
                self.assertIsNone((await res.json())["playing"])
            finally:
                release.set()
            await self.ready(app)
            res = await other.get("/on-air", headers=self.address)
            self.assertEqual((await res.json())["playing"]["kind"], "spot")

    async def test_live_recovery_during_disk_read_cannot_publish_a_dead_url(self):
        await self.origin.close()
        origin_back = TestServer(self.source(), port=self.port)
        started, resume = threading.Event(), threading.Event()
        read = Reserve.audio

        def slow(reserve, clip):
            started.set()
            if not resume.wait(5):
                raise AssertionError("No live recovery")
            return read(reserve, clip)

        with patch.object(Reserve, "audio", slow):
            previous = asyncio.create_task(self.get())
            try:
                self.assertTrue(await asyncio.to_thread(started.wait, 3))
                await origin_back.start_server()
                self.addAsyncCleanup(origin_back.close)
                self.assertEqual((await (await self.get()).json())["playing"]["id"], "spoken")
            finally:
                resume.set()
            self.assertEqual((await previous).status, 503)

    async def test_only_newer_live_authority_can_resume_after_a_stop(self):
        info = await (await self.get("/station")).json()
        old = Continuity()
        old.replace(Reserve.load(self.home))
        old.observe_station(info, 1)
        old.observe_station({**info, "station": {**info["station"], "mode": "off"}}, 3)
        old.observe_station(info, 2)
        self.assertIsNone(old.air_view("main", self.now)["playing"])
        old.observe_air({"channel": {"id": "main"}, "state": "live", "mode": "live"}, 4)
        self.assertEqual(old.air_view("main", self.now)["playing"]["kind"], "spot")
        old.withdraw(6)
        old.observe_station(info, 5)
        self.assertFalse(old.channels)

    async def test_tracks_and_approval_never_migrate_to_later_programmes(self):
        info = await (await self.get("/station")).json()
        info["schedule"] = [{"start": self.now - 10, "end": self.now + 30},
                            {"start": self.now + 30, "end": self.now + 100}]
        clock = Continuity()
        clock.replace(Reserve.load(self.home))
        clock.observe_station(info, 1)
        s = {"channel": {"id": "main"}, "state": "live", "mode": "live"}
        song = {"id": "external", "kind": "track", "started_at": self.now - 4, "ends_at": self.now + 25,
                "track": {"source": "youtube"}}
        clock.observe_air({**s, "playing": song}, 2)
        self.assertEqual(clock.air_view("main", self.now)["playing"]["elapsed"], 4)
        clock.observe_air({**s, "playing": {"kind": "voice"}}, 4)
        clock.observe_air({**s, "playing": song}, 3)
        first = clock.air_view("main", self.now)["playing"]
        self.assertEqual(first["kind"], "spot")
        changed = {**info, "schedule": [{"start": self.now + 10, "end": self.now + 100}]}
        clock.observe_station(changed, 5)
        clock.observe_air({**s, "playing": song}, 6)
        self.assertIsNone(clock.audio_for(first["audio_url"], self.now + 10))
        self.assertEqual(clock.air_view("main", self.now + 10)["playing"]["kind"], "spot")

    async def test_withdrawn_approval_or_changed_bytes_cannot_be_fetched(self):
        await self.origin.close()
        audio = (await (await self.get()).json())["playing"]["audio_url"]
        master = self.audio / (self.clips[1]["sha256"] + ".mp3")
        old = master.read_bytes()
        master.write_bytes(b"changed")
        self.assertEqual((await self.get(audio)).status, 404)
        master.write_bytes(old)
        self.inventory.write_text("{}")
        self.assertEqual((await self.get(audio)).status, 404)

    async def test_security_headers_cover_errors_and_malformed_upstream_snapshots_fail_safe(self):
        required = {
            "Content-Security-Policy", "X-Content-Type-Options", "X-Frame-Options",
            "Referrer-Policy", "Cross-Origin-Resource-Policy", "Cache-Control",
        }
        bad_host = await self.get("/station", Host="other.example")
        self.assertEqual(bad_host.status, 403)
        self.assertTrue(required.issubset(bad_host.headers))
        self.assertEqual(bad_host.headers["Cache-Control"], "no-store")

        bad_method = await self.client.delete("/station", headers=self.address)
        self.assertEqual(bad_method.status, 405)
        self.assertTrue(required.issubset(bad_method.headers))

        bad_encoding = await self.get("/station", **{"Content-Encoding": "gzip"})
        self.assertEqual(bad_encoding.status, 415)
        self.assertTrue(required.issubset(bad_encoding.headers))

        await self.origin.close()
        unknown_ch = await self.get("/on-air?ch=missing")
        self.assertEqual(unknown_ch.status, 400)
        self.assertTrue(required.issubset(unknown_ch.headers))

        audio_url = (await (await self.get()).json())["playing"]["audio_url"]
        unsat = await self.get(audio_url, Range="bytes=9000-")
        self.assertEqual(unsat.status, 416)
        self.assertEqual(unsat.headers["Accept-Ranges"], "bytes")
        self.assertEqual(unsat.headers["Cache-Control"], "no-store")
        self.assertTrue(required.issubset(unsat.headers))

        # Corrupt / non-JSON / schema-invalid upstream 200 snapshots return 503 with security headers.
        corrupt_app = web.Application()

        async def broken(req):
            if req.path == "/station":
                return web.Response(text="{truncated", content_type="application/json")
            return web.json_response({"mode": "live"})  # missing channel

        corrupt_app.router.add_route("*", "/{tail:.*}", broken)
        corrupt_origin = TestServer(corrupt_app, port=self.port)
        await corrupt_origin.start_server()
        self.addAsyncCleanup(corrupt_origin.close)

        for path in ("/station", "/on-air"):
            resp = await self.get(path)
            self.assertEqual(resp.status, 503)
            self.assertEqual(resp.headers["Cache-Control"], "no-store")
            self.assertTrue(required.issubset(resp.headers))
            payload = await resp.json()
            self.assertIn("error", payload)

    async def test_concurrent_disconnected_on_air_and_clip_boundary_do_not_return_503(self):
        await self.origin.close()
        # Corrupt the preferred winter clip so the receiver must fall back to the evergreen ID.
        winter = self.audio / (self.clips[1]["sha256"] + ".mp3")
        winter.write_bytes(b"corrupted")
        first_call = threading.Event()
        release_call = threading.Event()
        real_audio = Reserve.audio

        def slow_once(reserve, clip):
            if clip.title == "winter" and not first_call.is_set():
                first_call.set()
                release_call.wait(3)
            return real_audio(reserve, clip)

        with patch.object(Reserve, "audio", slow_once):
            req1 = asyncio.create_task(self.get("/on-air"))
            self.assertTrue(await asyncio.to_thread(first_call.wait, 3))
            req2 = asyncio.create_task(self.get("/on-air"))
            await asyncio.sleep(0.05)
            release_call.set()
            r1, r2 = await asyncio.gather(req1, req2)
        self.assertEqual((r1.status, r2.status), (200, 200))
        b1, b2 = await r1.json(), await r2.json()
        self.assertEqual(b1["playing"]["id"], b2["playing"]["id"])
        self.assertIn("ID", b1["playing"]["title"])

        # Advance the clock past item.end during the disk read: receiver should advance cleanly.
        advanced = False

        def advance_past_end(reserve, clip):
            nonlocal advanced
            data = real_audio(reserve, clip)
            if not advanced:
                advanced = True
                self.now += clip.duration + 1
            return data

        with patch.object(Reserve, "audio", advance_past_end):
            resp = await self.get("/on-air")
        self.assertEqual(resp.status, 200)
        body = await resp.json()
        self.assertEqual(body["playing"]["kind"], "spot")
        self.assertGreaterEqual(body["playing"]["ends_at"], self.now)

    async def test_reserve_audio_caches_verified_bytes_and_invalidates_on_change(self):
        import receiver_breaks
        reserve = Reserve.load(self.home)
        clip = next(c for c in reserve.clips if c.title == "winter")
        real_read = receiver_breaks.read_private_file
        mp3_reads = 0

        def counting_read(path, **kw):
            nonlocal mp3_reads
            if path.suffix == ".mp3":
                mp3_reads += 1
            return real_read(path, **kw)

        with patch.object(receiver_breaks, "read_private_file", side_effect=counting_read):
            first = reserve.audio(clip)
            second = reserve.audio(clip)
            third = reserve.audio(clip)
        self.assertIsNotNone(first)
        self.assertEqual(first, second)
        self.assertEqual(second, third)
        self.assertEqual(mp3_reads, 1)

        # Mutating master bytes or approval immediately invalidates the cache.
        master = self.audio / (self.clips[1]["sha256"] + ".mp3")
        original = master.read_bytes()
        master.write_bytes(b"tampered")
        self.assertIsNone(reserve.audio(clip))
        master.write_bytes(original)
        self.assertEqual(reserve.audio(clip), original)
        self.inventory.write_text("{}")
        self.assertIsNone(reserve.audio(clip))

    async def test_load_library_survives_malformed_json_errors_and_forwards_ffmpeg(self):
        import public_receiver
        import station_breaks

        with patch.object(Reserve, "load", side_effect=RecursionError("deep json")):
            app = build_receiver(origin="https://radio.example", port=self.port,
                                 data=self.home, clock=lambda: self.now)
            other = TestClient(TestServer(app))
            await other.start_server()
            self.addAsyncCleanup(other.close)
            await asyncio.wait_for(app[BREAKS_CHECKED].wait(), 3)
            res = await other.get("/on-air", headers=self.address)
            self.assertEqual(res.status, 200)

        probed = []

        def record_probe(ffmpeg_bin, target):
            probed.append(ffmpeg_bin)
            return 30.0

        with patch.object(station_breaks, "probe_audio_duration", side_effect=record_probe):
            reserve = Reserve.load(self.home, ffmpeg="/opt/homebrew/bin/ffmpeg")
        self.assertTrue(reserve.clips)
        self.assertTrue(probed)
        self.assertEqual(set(probed), {"/opt/homebrew/bin/ffmpeg"})

        captured = {}

        def fake_build(**kwargs):
            captured.update(kwargs)
            return web.Application()

        with patch.object(public_receiver, "build_receiver", side_effect=fake_build), \
                patch.object(public_receiver, "_listen"), \
                patch.object(public_receiver.web, "run_app"), \
                patch.object(public_receiver.os, "umask"), \
                patch.object(public_receiver.logging, "basicConfig"):
            public_receiver.main([
                "--origin", "https://radio.example",
                "--public-port", "19424",
                "--listen-port", "19426",
                "--data-dir", str(self.home),
                "--serve-site",
                "--ffmpeg", "/opt/homebrew/bin/ffmpeg",
            ])
        self.assertEqual(captured["ffmpeg"], "/opt/homebrew/bin/ffmpeg")
        self.assertTrue(captured["serve_site"])
        self.assertEqual(public_receiver.CONNECTOR_LIMIT, 64)
        self.assertEqual(public_receiver.BODY_READ_TIMEOUT, 5.0)
        self.assertEqual(public_receiver.STREAM_WRITE_TIMEOUT, 15.0)

    async def test_slow_request_body_times_out_with_security_headers(self):
        import public_receiver

        async def slow_read(self_req):
            await asyncio.sleep(1.0)
            return b"{}"

        with patch.object(public_receiver, "BODY_READ_TIMEOUT", 0.05), \
                patch.object(web.BaseRequest, "read", slow_read):
            resp = await self.client.post(
                "/request?ch=main",
                headers={**self.address, "Content-Type": "application/json"},
                data=b'{"x":1}',
            )
        self.assertEqual(resp.status, 408)
        self.assertEqual(resp.headers["X-Frame-Options"], "DENY")
        self.assertEqual(resp.headers["Cache-Control"], "no-store")

@unittest.skipIf(web is None, "aiohttp required")
class ContinuityClockTests(unittest.TestCase):
    def setUp(self):
        self.clock = Continuity()
        self.main = {"id": "main", "schedule_mode": "scheduled", "state": "live",
                     "playing_kind": "track", "playing_title": "A"}
        self.cinema = {"id": "cinema", "schedule_mode": "scheduled", "state": "waiting"}
        self.info = {"station": {"name": "Test", "mode": "live", "timezone": "UTC"},
                     "channels": [self.main, self.cinema], "selected_channel": "main",
                     "schedule": [{"start": 0, "end": 300}]}
        self.air = {"mode": "live", "state": "live", "channel": {"id": "main"},
                    "playing": {"kind": "track", "id": "a", "title": "A", "started_at": 10,
                                "ends_at": 195, "track": {"source": "youtube"}}}
        self.clock.observe_station(self.info, 1)

    def start_theme(self):
        from station_breaks import Rotation, StationClip

        self.clock.replace(Reserve(Path(), b"", (
            StationClip("Theme", "Intro", "station-song.mp3", 50, 6, Rotation("original")),
            StationClip("Spoken", "Notice", "station-id.mp3", 10, None),
        )))
        theme = self.clock.air_view("main", 10)["playing"]
        self.assertEqual(theme["music_after"], 6)
        return theme

    def test_cooldown_arriving_before_the_first_note_retires_a_pending_theme(self):
        theme = self.start_theme()
        station = {**self.info["station"], "song_cooldown_hours": 48}
        self.assertTrue(self.clock.observe_station({**self.info, "station": station}, 2, requested_at=11))
        self.assertIsNone(self.clock.audio_for(theme["audio_url"], 12))
        self.assertIsNone(self.clock.air_view("main", 17)["playing"]["music_after"])

    def test_cooldown_received_after_the_first_note_does_not_cut_the_music(self):
        theme = self.start_theme()
        station = {**self.info["station"], "song_cooldown_hours": 48}
        self.clock.observe_station({**self.info, "station": station}, 2, requested_at=15, received_at=17)
        self.assertEqual(self.clock.air_view("main", 18)["playing"]["id"], theme["id"])
        self.assertIsNone(self.clock.air_view("main", 61)["playing"]["music_after"])

    def test_station_cancels_an_old_song_even_when_another_channel_is_selected(self):
        for update in ({"state": "waiting"}, {"playing_kind": "voice"}, {"playing_title": "B"},
                       {"playing_id": "another-recording-of-A"}):
            with self.subTest(update=update):
                clock = Continuity()
                clock.observe_station(self.info, 1)
                clock.observe_air({**self.air, "now": 11}, 2)
                clock.observe_station({**self.info, "selected_channel": "cinema",
                                       "channels": [{**self.main, **update}, self.cinema]}, 4)
                self.assertFalse(clock.observe_air({**self.air, "now": 12}, 3))
                self.assertIsNone(clock.air_view("main", 13)["playing"])

    def test_offline_schedule_does_not_advertise_the_last_segment(self):
        self.clock.observe_station({**self.info, "channels": [{**self.main, "playing_id": "a"}]}, 2)
        self.clock.observe_air(self.air, 3)
        self.assertIsNone(self.clock.station_view("main", 13)["channels"][0]["playing_id"])
        self.assertEqual(self.clock.air_view("main", 13)["playing"]["id"], "a")

    def test_late_station_and_unchanged_song_do_not_interrupt_the_live_provider(self):
        self.clock.observe_air(self.air, 3)
        self.clock.observe_station({**self.info, "channels": [{**self.main, "state": "waiting"}]}, 2)
        self.clock.observe_station(self.info, 4)
        self.assertEqual(self.clock.air_view("main", 13)["playing"]["remaining"], 182)

    def test_first_song_response_cannot_restore_a_previous_track_after_a_new_station(self):
        self.clock.observe_station({**self.info, "channels": [{**self.main, "playing_title": "B"}]}, 3)
        self.assertFalse(self.clock.observe_air(self.air, 2))
        self.assertIsNone(self.clock.air_view("main", 13)["playing"])

    def test_identical_provider_answers_may_arrive_out_of_order(self):
        self.assertTrue(self.clock.observe_air(self.air, 3))
        self.assertTrue(self.clock.observe_station(self.info, 4))
        self.assertTrue(self.clock.observe_air(self.air, 2))
        self.assertEqual(self.clock.air_view("main", 13)["playing"]["id"], "a")

    def test_newer_voice_sample_still_retires_a_track_after_a_station_poll(self):
        self.clock.observe_air({**self.air, "now": 11}, 3)
        self.clock.observe_station(self.info, 4)
        voice = {**self.air, "now": 13, "playing": {"id": "b", "kind": "voice"}}
        self.assertTrue(self.clock.observe_air(voice, 2))
        self.assertIsNone(self.clock.air_view("main", 13)["playing"])

    def test_station_reports_another_channels_signoff_without_losing_tomorrow(self):
        main = {**self.main, "on_schedule": False, "state": "off_schedule"}
        self.clock.observe_station({**self.info, "schedule": [*self.info["schedule"], {"start": 400, "end": 500}]}, 2)
        self.clock.observe_air(self.air, 3)
        elsewhere = {**self.info, "selected_channel": "cinema", "channels": [main, self.cinema]}
        self.clock.observe_station(elsewhere, 5, requested_at=13)
        self.assertFalse(self.clock.observe_air(self.air, 4))
        self.assertEqual(self.clock.air_view("main", 13)["state"], "off_schedule")
        self.assertIsNotNone(self.clock.window("main", 400))

    def test_untimed_signoff_retires_the_last_observed_programme_only(self):
        self.clock.observe_air({**self.air, "now": 11}, 2)
        main = {**self.main, "on_schedule": False, "state": "off_schedule"}
        self.clock.observe_station({**self.info, "selected_channel": "cinema", "channels": [main, self.cinema]}, 3)
        self.assertIsNone(self.clock.window("main", 12))

    def test_station_polled_before_live_answer_does_not_end_the_new_show(self):
        main = {**self.main, "on_schedule": False, "state": "off_schedule"}
        self.clock.observe_air(self.air, 3)
        self.clock.observe_station({**self.info, "selected_channel": "cinema", "channels": [main, self.cinema]},
                                   2, requested_at=13)
        self.assertEqual(self.clock.air_view("main", 13)["playing"]["id"], "a")

    def test_schedule_rotation_future_credit_edits_and_containing_window_preserve_track(self):
        schedule_before = [
            {"start": 0, "end": 300, "title": "Morning", "credit": "Host A", "is_current": True},
            {"start": 300, "end": 600, "title": "Noon", "credit": "Host B", "is_current": False},
        ]
        clock = Continuity()
        clock.observe_station({**self.info, "schedule": schedule_before}, 1, requested_at=20)
        clock.observe_air({**self.air, "now": 25}, 2)
        self.assertEqual(clock.sampled_at["main"], 25)

        # Future show credit edit must not clear active track or sampled_at.
        future_edit = [
            schedule_before[0],
            {"start": 300, "end": 600, "title": "Noon", "credit": "Guest C", "is_current": False},
        ]
        self.assertTrue(clock.observe_station({**self.info, "schedule": future_edit}, 3, requested_at=30))
        self.assertEqual(clock.sampled_at["main"], 25)
        self.assertEqual(clock.air_view("main", 35)["playing"]["id"], "a")

        # Active window shortened from [0, 300] to [0, 250], still containing track [10, 195].
        shortened = [{"start": 0, "end": 250, "title": "Morning", "credit": "Host A", "is_current": True}]
        self.assertTrue(clock.observe_station({**self.info, "schedule": shortened}, 4, requested_at=40))
        self.assertEqual(clock.sampled_at["main"], 25)
        self.assertEqual(clock.air_view("main", 45)["playing"]["id"], "a")

        # Regular show handoff with tomorrow rotation keeps a track playing inside the new active window.
        noon_song = {
            **self.air, "now": 305,
            "playing": {**self.air["playing"], "id": "noon-track", "started_at": 300, "ends_at": 480},
        }
        clock.observe_station({**self.info, "schedule": schedule_before}, 5, requested_at=299)
        clock.observe_air(noon_song, 6)
        rotated = [
            {"start": 300, "end": 600, "title": "Noon", "credit": "Host B", "is_current": True},
            {"start": 86400, "end": 86700, "title": "Morning", "credit": "Host A", "is_current": False},
        ]
        self.assertTrue(clock.observe_station({**self.info, "schedule": rotated}, 7, requested_at=306))
        self.assertEqual(clock.sampled_at["main"], 305)
        self.assertEqual(clock.air_view("main", 310)["playing"]["id"], "noon-track")

        # Removing the active window clears the track and sampled_at.
        self.assertTrue(clock.observe_station({**self.info, "schedule": []}, 8, requested_at=311))
        self.assertNotIn("main", clock.tracks)
        self.assertNotIn("main", clock.sampled_at)

    def test_out_of_order_station_polls_ignore_volatile_channel_fields(self):
        newer_main = {
            **self.main, "playing_id": "seg-2", "playing_kind": "voice", "playing_title": "B",
            "state": "waiting", "show_title": "Late Show", "show_hours": "20:00-22:00",
            "next_show": None, "credit": "Host B", "on_schedule": True,
        }
        older_main = {
            **self.main, "playing_id": "seg-1", "playing_kind": "track", "playing_title": "A",
            "state": "live", "show_title": "Evening", "show_hours": "18:00-20:00",
            "next_show": {"title": "Late Show"}, "credit": "Host A", "on_schedule": True,
        }
        self.assertTrue(self.clock.observe_station(
            {**self.info, "channels": [newer_main, self.cinema]}, 5, requested_at=20,
        ))
        # Out-of-order poll with only volatile channel metadata differences must succeed (not 503).
        self.assertTrue(self.clock.observe_station(
            {**self.info, "channels": [older_main, self.cinema]}, 4, requested_at=19,
        ))
        # Structural difference (on_schedule changed) must still be rejected.
        self.assertFalse(self.clock.observe_station(
            {**self.info, "channels": [{**older_main, "on_schedule": False}, self.cinema]},
            3, requested_at=18,
        ))

    def test_poll_started_before_the_hour_can_confirm_the_new_show_song(self):
        song = {**self.air["playing"], "started_at": 300, "ends_at": 485}
        self.clock.observe_air({**self.air, "now": 300.1, "playing": song}, 2)
        # Both requests crossed the hour. The station response confirms the
        # same song in the new programme, even though the poll began earlier.
        after = {**self.info, "channels": [{**self.main, "playing_id": song["id"]}, self.cinema],
                 "schedule": [{"start": 300, "end": 600, "is_current": True}]}
        self.assertTrue(self.clock.observe_station(after, 3, requested_at=299.99))
        self.assertEqual(self.clock.sampled_at.get("main"), 300.1)
        self.assertEqual(self.clock.air_view("main", 301)["playing"]["remaining"], 184)

    def _station_before_rollover(self):
        return {**self.info, "schedule": [
            {"start": 0, "end": 300, "is_current": True},
            {"start": 300, "end": 600, "is_current": False},
        ]}

    def test_earlier_show_snapshot_cannot_cancel_the_next_song_in_either_order(self):
        before = self._station_before_rollover()
        next_song = {**self.air["playing"], "id": "b", "title": "B",
                     "started_at": 300, "ends_at": 485}
        after = {**self.air, "now": 300.1, "playing": next_song}
        for station_first in (True, False):
            with self.subTest(station_first=station_first):
                clock = Continuity()
                clock.observe_station(before, 1, requested_at=10)
                clock.observe_air({**self.air, "now": 11}, 2)
                # The on-air request starts first but samples the next show.
                old = {**before, "channels": [{**self.main, "state": "waiting"}, self.cinema]}
                if station_first:
                    clock.observe_station(old, 4, requested_at=299.99)
                self.assertTrue(clock.observe_air(after, 3))
                if not station_first:
                    clock.observe_station(old, 4, requested_at=299.99)
                playing = clock.air_view("main", 301)["playing"]
                self.assertIsNotNone(playing)
                self.assertEqual((playing["id"], playing["remaining"]), ("b", 184))
                # A stop observed in this same show still wins.
                clock.observe_station({**old, "schedule": [
                    {"start": 300, "end": 600, "is_current": True},
                ]}, 5, requested_at=302)
                self.assertFalse(clock.observe_air(after, 3))
                self.assertEqual(clock.air_view("main", 303)["state"], "waiting")

    def test_earlier_show_cannot_suppress_a_stop_after_rollover(self):
        before = self._station_before_rollover()
        waiting = {**before, "channels": [{**self.main, "state": "waiting"}, self.cinema]}
        song = {**self.air, "now": 300.1, "playing": {
            **self.air["playing"], "id": "b", "title": "B", "started_at": 300, "ends_at": 485,
        }}
        for stopped_at in (300.1, 300.4):
            for order in ("station-stop-song", "station-song-stop", "stop-station-song"):
                with self.subTest(stopped_at=stopped_at, order=order):
                    clock = Continuity()
                    channel = "cinema" if order == "stop-station-song" else "main"
                    clock.observe_station({**before, "selected_channel": channel}, 1, requested_at=10)
                    clock.observe_air({**self.air, "now": 11}, 2)
                    stop = {**self.air, "now": stopped_at, "state": "waiting", "playing": None}
                    for event in order.split("-"):
                        if event == "station":
                            clock.observe_station(waiting, 5, requested_at=299.99)
                        elif event == "stop":
                            self.assertTrue(clock.observe_air(stop, 4))
                        else:
                            self.assertEqual(clock.observe_air(song, 3), order == "station-song-stop")
                    self.assertIsNone(clock.air_view("main", 301)["playing"])

    def test_last_show_cannot_reopen_a_paused_station_or_an_ended_window(self):
        before = self._station_before_rollover()
        for mode, state in (("off", "off"), ("live", "off_schedule")):
            with self.subTest(mode=mode):
                clock = Continuity()
                clock.observe_station(before, 1, requested_at=10)
                closed = {**self.air, "mode": mode, "state": state, "now": 301, "playing": None}
                self.assertTrue(clock.observe_air(closed, 2))
                self.assertFalse(clock.observe_station(before, 3, requested_at=299.99))
                self.assertEqual(clock.air_view("main", 302)["state"], state)
                resumed = {**before, "schedule": [{"start": 300, "end": 600, "is_current": True}]}
                self.assertTrue(clock.observe_station(resumed, 4, requested_at=303))
                self.assertEqual(clock.air_view("main", 303)["state"], "waiting")

    def test_previous_show_cannot_restore_a_disabled_channel(self):
        before = self._station_before_rollover()
        # A channel can be disabled during the origin's interval lookup.
        disabled = {**self.air, "now": 301, "state": "off", "playing": None,
                    "channel": {**self.main, "enabled": False}}
        self.assertTrue(self.clock.observe_air(disabled, 2))
        self.assertFalse(self.clock.observe_station(before, 3, requested_at=299.99))
        self.assertNotIn("main", self.clock.channels)
        resumed = {**before, "schedule": [{"start": 300, "end": 600, "is_current": True}]}
        self.assertTrue(self.clock.observe_station(resumed, 4, requested_at=303))
        self.assertEqual(self.clock.air_view("main", 303)["state"], "waiting")
