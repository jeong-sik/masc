"""Public listener HTTP contract, using an isolated aiohttp server."""

from contextlib import closing
import json
from pathlib import Path
import runpy
import socket
import subprocess
import sys
import unittest
from types import SimpleNamespace
from unittest.mock import patch

from addons.tests.test_live_selection import Harness, HOST, START
from journal import Journal
from radio_plan import DAY, SLOT, identity

try:
    from aiohttp import ClientSession, web
    from aiohttp.test_utils import TestClient, TestServer, unused_port
    from listener import application, Radio
except ModuleNotFoundError as error:
    if error.name != "aiohttp":
        raise
    TestClient = None


@unittest.skipIf(TestClient is None, "Run in the station's aiohttp environment")
class ListenerTests(Harness, unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.public = self.enterContext(closing(Journal(self.root, "live")))
        self.radio = Radio(self.office.plan, self.share, self.library, self.public, clock=lambda:self.now)
        self.origin = "https://radio.example.org"
        self.host = {"Host": "radio.example.org"}
        self.headers = {**self.host, "Origin": self.origin}
        self.client = TestClient(TestServer(application(self.radio, self.origin)))
        self.addAsyncCleanup(self.client.close)
        await self.client.start_server()

    async def test_announced_originals_are_separate_from_dj_music(self):
        request = self.client.get
        response = await request("/playlist?kind=intervals", headers=self.host)
        self.assertEqual(await response.json(), {"tracks": [], "before": None})
        from intervals import Intervals
        Intervals(self.public, self.share, self.office.plan, self.root, None)
        with self.public.db:
            self.public.db.executemany("""INSERT INTO intervals
                    (ticket,start,host,words,title,track,announced,recording,size,played)
                    VALUES(?,?,?,?,?,?,?,?,?,?)""", [
                (identity(i), START, HOST, "private", str(i), identity("music"), self.now+i,
                 identity("voice"), 1234, self.now+i+1 if i else None) for i in range(14)])
        self.assertEqual((await (await request("/station", headers=self.host)).json())["last_interlude"], self.now+14)
        page = await (await request("/playlist?kind=intervals", headers=self.host)).json()
        self.assertEqual(page["tracks"][0], {"title": "13", "placed": self.now+14, "start": START})
        more = await request("/playlist?kind=intervals&before="+str(page["before"]), headers=self.host)
        self.assertEqual((await more.json())["tracks"], [{"title": "1", "placed": self.now+2, "start": START}])
        self.assertFalse((await (await request("/playlist", headers=self.host)).json())["tracks"])
        self.assertEqual((await request("/playlist?kind=private", headers=self.host)).status, 400)

    async def test_held_origin_host_and_public_schedule(self):
        res = await self.client.get("/station", headers=self.host)
        self.assertEqual(res.status, 200)
        self.assertIn("no-store", res.headers["Cache-Control"])
        body = await res.json()
        self.assertEqual(body["mode"], "off")
        self.assertEqual(body["shows"][-1]["end"], START + DAY)
        self.assertTrue(all(row["host"]==HOST and row["booking_status"]=="accepted" for row in body["shows"]))
        self.assertNotIn(self.invite, json.dumps(body))
        for path in ("/api/v1/keepers", "/live.mp3", "/exchange", "/voice/" + identity("guess") + ".mp3"):
            self.assertEqual((await self.client.get(path, headers=self.host)).status, 404)
        self.assertEqual((await self.client.get("/station")).status, 404)
        self.office.revoke(HOST, self.invite, self.now)
        rows = (await (await self.client.get("/station", headers=self.host)).json())["shows"]
        self.assertTrue(all(row["host"] is None and row["accepted_at"] is None for row in rows))

    async def test_requests_during_a_hold_may_not_trigger_a_call(self):
        form={"id": identity("request"), "start":START+SLOT, "video":self.track.video}
        for attempt in range(2):
            res=await self.client.post("/request", json=form, headers=self.headers)
            self.assertEqual(res.status, 200)
        self.assertEqual(self.public.requests(self.now+SLOT), {self.track.video:1})
        self.assertFalse(self.public.requests(self.now))
        self.assertFalse(self.stage.mic.exists())
        self.assertEqual((await self.client.post("/request",json=form,headers=self.host)).status,403)
        for extra in ({"video":"not-in-catalog"}, {"start":START-SLOT}, {"voice":"alias"}, {"id":"broken"}):
            res=await self.client.post("/request",json={**form,**extra},headers=self.headers)
            self.assertEqual(res.status,400)
        self.assertEqual((await self.client.post("/signal",json={
            "id":identity("vote"),"start":START,"vote":"talk"},headers=self.headers)).status,409)

    async def test_no_public_rehearsal_and_immutable_receiver_releases(self):
        self.radio.journal = self.journal
        with self.assertRaises(ValueError):
            application(self.radio,self.origin)
        self.radio.engine = self.stage
        with self.assertRaises(ValueError):
            application(self.radio,self.origin)
        scripts = Path(__file__).resolve().parents[2] / "scripts"
        stage = runpy.run_path(str(scripts / "stage-live-listener.py"))["stage"]
        release = stage(self.root)
        self.assertEqual(stage(self.root),release)
        self.assertFalse((release.parent / "worker.py").exists())
        (release.parent / "radio_plan.py").write_text("changed")
        with self.assertRaises(ValueError):
            stage(self.root)


@unittest.skipIf(TestClient is None, "the listener requires aiohttp")
class LocalReceiverTests(Harness, unittest.IsolatedAsyncioTestCase):
    def receiver(self, port, *, primary=0):
        path = Path(__file__).resolve().parents[1] / "radio-live" / "station.py"
        build = runpy.run_path(str(path))["build"]
        args = SimpleNamespace(home=self.root, mode="live", port=primary,
                               origin="https://radio.example.org", local_port=port)
        client = TestClient(TestServer(build(args, clock=lambda: self.now)))
        self.addAsyncCleanup(client.close)
        return client

    async def test_two_addresses_one_request_book_and_separate_origins(self):
        self.share.rename(self.root / "exchange")
        port = unused_port()
        local = f"http://127.0.0.1:{port}"
        public = "https://radio.example.org"
        headers = {"Host": "radio.example.org", "Origin": public}
        client = self.receiver(port)
        await client.start_server()
        async with ClientSession(base_url=local) as desk:
            station = await (await desk.get("/station")).json()
            self.assertEqual(station["mode"], "live")
            schedule = await (await client.get("/station", headers=headers)).json()
            self.assertEqual(station["shows"], schedule["shows"])
            self.assertEqual((await desk.get("/", headers=headers)).status, 404)
            self.assertEqual((await desk.get("/", headers={"Forwarded": "for=proxy"})).status, 404)
            self.assertEqual((await client.get("/", headers={"Host": f"127.0.0.1:{port}"})).status, 404)
            show = station["shows"][1]
            start = show["start"]
            self.assertEqual((start, show["host"], show["booking_status"]), (START + SLOT, HOST, "accepted"))
            form = {"id": identity("local-choice"), "video": self.track.video, "start": start}
            self.assertEqual((await desk.post("/request", json=form, headers={"Origin": public})).status, 403)
            self.assertEqual((await desk.post("/request", json=form, headers={"Origin": local})).status, 200)
            with closing(Journal(self.root / "records", "live")) as book:
                self.assertEqual(book.requests(START + SLOT), {self.track.video: 1})
                self.assertEqual(book.requests(START), {})
            self.assertEqual((await client.post("/request", json=form, headers=headers)).status, 200)
            other = {**form, "id": identity("public-choice")}
            self.assertEqual((await client.post("/request", json=other, headers=headers)).status, 200)
        await client.close()
        with closing(Journal(self.root / "records", "live")) as book:
            self.assertEqual(book.requests(start), {self.track.video: 2})
        with socket.socket() as sock:
            sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            sock.bind(("127.0.0.1", port))

    async def test_standard_http_port_uses_the_browser_origin(self):
        # Keep the real HTTP headers while binding an unprivileged temporary socket.
        free = unused_port()
        site = web.TCPSite
        client = self.receiver(80)
        with patch.object(web, "TCPSite", lambda runner, host, port: site(runner, host, free if port == 80 else port)):
            await client.start_server()
        headers = {"Host": "127.0.0.1", "Origin": "http://127.0.0.1"}
        async with ClientSession(base_url=f"http://127.0.0.1:{free}", headers=headers) as desk:
            self.assertEqual((await desk.get("/station")).status, 200)
            form = {"id": identity("choice"), "video": self.track.video, "start": START}
            self.assertEqual((await desk.post("/request", json=form)).status, 200)

    async def test_busy_local_port_keeps_public_receiver_available(self):
        with socket.socket() as busy:
            busy.bind(("127.0.0.1", 0))
            busy.listen()
            client = self.receiver(busy.getsockname()[1])
            with self.assertLogs(level="ERROR"):
                await client.start_server()
            self.assertEqual((await client.get("/station", headers={"Host": "radio.example.org"})).status, 200)
            await client.close()

    async def test_local_port_cannot_replace_the_public_listener(self):
        for port in (0, -1, 65536, 19424):
            with self.subTest(port=port), self.assertRaises(ValueError):
                self.receiver(port, primary=19424)


@unittest.skipIf(TestClient is None, "the listener requires aiohttp")
class ReleaseTests(unittest.TestCase):
    def test_packaged_programs_can_start_without_the_desk_or_source_tree(self):
        import tempfile
        scripts = Path(__file__).resolve().parents[2] / "scripts"
        stage = runpy.run_path(str(scripts / "stage-live-listener.py"))["stage"]
        with tempfile.TemporaryDirectory() as scratch:
            release = stage(Path(scratch)).parent
            for name in ("station", "intervals", "studio", "handover"):
                with self.subTest(name=name):
                    # Each process starts with no test runner modules or PYTHONPATH.
                    mode = "-E" if name == "handover" else "-I"
                    result = subprocess.run([sys.executable, mode, "-B", release / (name + ".py"), "--help"],
                                            cwd=scratch, capture_output=True, text=True, timeout=15)
                    self.assertEqual(result.returncode, 0, result.stderr)
