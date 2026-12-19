"""The public receiver tells the worker which page and code it runs."""
from __future__ import annotations

import asyncio
import os
from pathlib import Path
import shutil
import sys
import tempfile
from types import ModuleType
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
from test_radio_web import SAMPLE_STATION_TOML
from receiver_version import (CODE_HEADER, FORWARDS, MODULES_HEADER, SITE_HEADER, ReceiverWatch,
                              code_digest, loaded_code, package_code, report_headers, site_digest)

RADIO = Path(__file__).resolve().parents[1] / "radio"
NOW = 1797210000.0

try:
    from aiohttp.test_utils import TestClient, TestServer
    from air import AirEngine
    from models import LiveConfig
    from public_receiver import SCHEDULE_CHECKED, build_receiver
    from search import TrackSearcher
    from store import RadioStore
    from voice import VoiceSynthesizer
    from web import build_app, site_files
    from worker import RadioWorker
except ModuleNotFoundError as exc:
    if exc.name != "aiohttp":
        raise
    TestClient = None


def module(file: Path) -> ModuleType:
    m = ModuleType(file.stem)
    m.__file__ = str(file)
    return m


class ReportTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        # A receiver release keeps protocol.py beside the package; a worker
        # package carries it inside.
        self.release = root / "release" / "radio"
        self.package = root / "package"
        self.release.mkdir(parents=True)
        self.package.mkdir()
        for name, body in (("public_receiver", b"import web\n"), ("web", b"import protocol\n"),
                           ("air", b"clock = 1\n")):
            (self.release / f"{name}.py").write_bytes(body)
            (self.package / f"{name}.py").write_bytes(body)
        (self.release.parent / "protocol.py").write_bytes(b"VERSION = 1\n")
        (self.package / "protocol.py").write_bytes(b"VERSION = 1\n")
        self.modules = [module(self.release / "public_receiver.py"), module(self.release / "web.py"),
                        module(self.release.parent / "protocol.py"), module(root / "elsewhere.py")]
        self.site = site_digest({"index.html": b"page", "player.js": b"player"})

    def report(self, site=None, modules=None):
        return report_headers(site or self.site, loaded_code(self.release, modules or self.modules))

    def test_a_release_and_a_package_from_one_commit_agree(self):
        loaded = loaded_code(self.release, self.modules)
        self.assertEqual(sorted(loaded), ["protocol", "public_receiver", "web"])
        self.assertEqual(code_digest(package_code(self.package, loaded)), code_digest(loaded))

    def test_fields_compare_the_last_report_with_this_package(self):
        watch = ReceiverWatch(self.package, site=self.site)
        self.assertEqual(watch.fields(NOW), {"receiver_site": "unseen", "receiver_code": "unseen"})
        watch.observe(self.report(), NOW)
        self.assertEqual(watch.fields(NOW + 7.9), {"receiver_site": "same", "receiver_code": "same",
                                                   "receiver_seen_age_s": 7})
        watch.observe(self.report(site=FORWARDS), NOW)
        self.assertEqual(watch.fields(NOW)["receiver_site"], "same")
        watch.observe(self.report(site=site_digest({"index.html": b"older page"})), NOW)
        self.assertEqual(watch.fields(NOW)["receiver_site"], "different")

    def test_a_publish_that_changes_or_removes_a_loaded_module_reads_as_different(self):
        watch = ReceiverWatch(self.package, site=self.site)
        (self.package / "air.py").write_bytes(b"clock = 2\n")
        watch.observe(self.report(), NOW)
        self.assertEqual(watch.fields(NOW)["receiver_code"], "same")
        (self.package / "web.py").write_bytes(b"import protocol\nimport air\n")
        watch.observe(self.report(), NOW)
        # The same module list reuses the digest taken for it; a new worker
        # process reads its package afresh.
        self.assertEqual(watch.fields(NOW)["receiver_code"], "same")
        fresh = ReceiverWatch(self.package, site=self.site)
        fresh.observe(self.report(), NOW)
        self.assertEqual(fresh.fields(NOW)["receiver_code"], "different")
        (self.package / "web.py").unlink()
        gone = ReceiverWatch(self.package, site=self.site)
        gone.observe(self.report(), NOW)
        self.assertEqual(gone.fields(NOW)["receiver_code"], "different")

    def test_a_malformed_report_keeps_the_last_one(self):
        watch = ReceiverWatch(self.package, site=self.site)
        good = self.report()
        watch.observe(good, NOW)
        for broken in ({**good, CODE_HEADER: "0" * 63}, {**good, SITE_HEADER: "relay"},
                       {**good, MODULES_HEADER: "web,public_receiver"}, {**good, MODULES_HEADER: "web,web"},
                       {**good, MODULES_HEADER: "../worker"}, {**good, MODULES_HEADER: ""},
                       {k: v for k, v in good.items() if k != SITE_HEADER}):
            watch.observe(broken, NOW + 60)
        self.assertEqual(watch.fields(NOW + 60)["receiver_seen_age_s"], 60)


@unittest.skipIf(TestClient is None, "aiohttp required")
class LiveReportTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        data = root / "data"
        data.mkdir(mode=0o700)
        cfg = data / "station.toml"
        cfg.write_text(SAMPLE_STATION_TOML, encoding="utf-8")
        os.chmod(cfg, 0o600)
        self.root = root
        self.store = RadioStore(root / "state")
        self.addCleanup(self.store.close)
        self.config = LiveConfig(data, dynamic_provider=self.store.list_dynamic_channels)
        self.air = AirEngine(self.store, self.config, VoiceSynthesizer(self.store.audio_dir), clock=lambda: NOW)
        self.addAsyncCleanup(self.air.shutdown)
        self.home = root / "receiver"
        self.home.mkdir()

    async def publish(self, package: Path) -> None:
        """Run the worker side from a package directory, as a publish would."""
        search = TrackSearcher(self.store, allow_youtube=False)
        self.watch = ReceiverWatch(package, site=site_digest(site_files()))
        self.worker = RadioWorker(self.store, self.config, search, self.air, receiver=self.watch)
        self.station = TestServer(build_app(self.store, self.config, search, self.air,
                                            allowed_origin="https://radio.example", receiver=self.watch))
        await self.station.start_server()
        self.addAsyncCleanup(self.station.close)

    async def listen(self, *, serve_site: bool) -> TestClient:
        app = build_receiver(origin="https://radio.example", port=self.station.port, data=self.home,
                             serve_site=serve_site)
        client = TestClient(TestServer(app))
        await client.start_server()
        self.addAsyncCleanup(client.close)
        await asyncio.wait_for(app[SCHEDULE_CHECKED].wait(), 5)
        return client

    def card(self) -> dict:
        return self.worker.snapshot({"binding": {}, "sources": []})["rows"][0]["fields"]

    async def test_a_receiver_from_this_package_reads_the_same_on_the_operator_card(self):
        await self.publish(RADIO)
        self.assertEqual((self.card()["receiver_site"], self.card()["receiver_code"]), ("unseen", "unseen"))
        await self.listen(serve_site=True)
        self.assertEqual(self.watch.last[0].site, site_digest(site_files()))
        fields = self.card()
        self.assertEqual((fields["receiver_site"], fields["receiver_code"], fields["receiver_seen_age_s"]),
                         ("same", "same", 0))

    async def test_a_listener_cannot_send_a_report_through_the_receiver(self):
        await self.publish(RADIO)
        client = await self.listen(serve_site=False)
        self.assertEqual(self.watch.last[0].site, FORWARDS)
        forged = {SITE_HEADER: "0" * 64, CODE_HEADER: "0" * 64, MODULES_HEADER: "web", "Host": "radio.example"}
        await (await client.get("/station", headers=forged)).read()
        self.assertEqual(self.watch.last[0].site, FORWARDS)
        self.assertNotEqual(self.watch.last[0].code, "0" * 64)

    async def test_a_receiver_older_than_the_publish_reads_different(self):
        # The receiver runs this checkout; the worker runs a newer web.py.
        newer = self.root / "package"
        newer.mkdir()
        for source in (*RADIO.glob("*.py"), RADIO.parent / "protocol.py"):
            shutil.copyfile(source, newer / source.name)
        (newer / "web.py").write_bytes((newer / "web.py").read_bytes() + b"\n# a newer line\n")
        await self.publish(newer)
        await self.listen(serve_site=True)
        self.assertEqual(self.card()["receiver_code"], "different")


if __name__ == "__main__":
    unittest.main()
