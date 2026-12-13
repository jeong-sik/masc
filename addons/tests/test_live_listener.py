"""Public listener HTTP contract, using an isolated aiohttp server."""

from contextlib import closing
import json
from pathlib import Path
import runpy
import subprocess
import sys
import unittest

from addons.tests.test_live_selection import Harness, HOST, START
from journal import Journal
from radio_plan import DAY, SLOT, identity

try:
    from aiohttp.test_utils import TestClient, TestServer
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
