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
    from public_receiver import BREAKS_CHECKED, SCHEDULE_CHECKED, build_receiver
    from receiver_breaks import Continuity, Reserve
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
                    "station": {"name": "Test", "timezone": "Asia/Seoul", "mode": self.mode},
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
                result = web.json_response({"channel": {"id": ch}, "mode": self.mode, "state": "live",
                                          "now": self.now, "playing": {"kind": "voice", "id": "spoken",
                                          "text": "one live sentence", "ends_at": self.start + 35,
                                          "elapsed": self.now - self.start,
                                          "remaining": self.start + 35 - self.now}})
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
            raise web.HTTPNotFound()

        application.router.add_route("*", "/{tail:.*}", reply)
        return application

    async def get(self, path="/on-air", **headers):
        return await self.client.get(path, headers={**self.address, **headers})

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
