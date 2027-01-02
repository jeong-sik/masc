"""The public receiver tells the worker which page and code it runs."""
from __future__ import annotations

import asyncio
import importlib.util
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time
import tomllib
from types import ModuleType
from typing import TYPE_CHECKING
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
from test_radio_web import SAMPLE_STATION_TOML
from test_radio_publication import PublicationFixture
from radio_local_studio import LocalStudioChecks
from receiver_version import (CODE_HEADER, FORWARDS, MAX_MODULE_NAME, MODULES_HEADER, PACKAGE_HEADER, SITE_HEADER,
                              ReceiverWatch, _inputs, code_digest, loaded_code, offered_package, package_code,
                              package_headers, report_headers, site_digest)

RADIO = Path(__file__).resolve().parents[1] / "radio"
NOW = 1797210000.0

if TYPE_CHECKING or importlib.util.find_spec("aiohttp") is not None:
    from aiohttp import ClientSession, ServerDisconnectedError, TCPConnector, web
    from aiohttp.test_utils import TestClient, TestServer, unused_port
    from air import AirEngine
    from models import LiveConfig
    from public_receiver import CHECK_AGAIN_SECONDS, SCHEDULE_CHECKED, SUCCESSOR, Successor, build_receiver
    from search import TrackSearcher
    from store import RadioStore
    from voice import VoiceSynthesizer
    import web as web_module
    from web import STATIC_FILES, build_app, site_files, start_web_servers
    import worker as radio_worker
    from worker import RadioWorker
else:
    TestClient = None


def module(file: Path, name: str | None = None) -> ModuleType:
    m = ModuleType(name or file.stem)
    m.__file__ = str(file)
    return m


class ReceiverPackageRetentionTests(PublicationFixture):
    def publish_version(self, port: int, *root: str, keep=1) -> Path:
        args = [*root, "--web-port", str(port), "--keep-releases", str(keep)]
        preview = self.install(*args, "--dry-run")
        result = self.install(*args, "--publish", preview["publish_id"])
        self.assertEqual(result["gc"]["errors"], [])
        manifest = Path(result["manifest_path"])
        self.assertEqual(result["receiver_packages"], preview["receiver_packages"])
        self.assertEqual(Path(result["receiver_packages"]) / result["digest"] / "lane.toml", manifest)
        os.utime(manifest.parent, (port, port))
        return manifest

    def test_cli_dry_run_does_not_prune_and_publish_prunes(self):
        packages = self.workspace / "packages"
        published = packages / ".radio.published"
        data_dir = self.workspace / "station-data"
        data_dir.mkdir(mode=0o700)
        (data_dir / "station.toml").write_text('[participants]\nhosts = ["dj"]\n')
        seed = [self.publish_version(port, "--data-dir", str(data_dir), keep=4).parent.name
                for port in range(19001, 19005)]
        receiver = data_dir / "public-receiver" / "releases"
        receiver.mkdir(parents=True, mode=0o700)
        for number in range(1, 5):
            subdir = receiver / f"{number:064x}"
            subdir.mkdir(mode=0o700)
            (subdir / "public_receiver.py").write_text(f"# release {number}\n")
            os.utime(subdir, (1_700_000_000 + number,) * 2)
        previous = packages / ".radio.previous"
        previous.mkdir(mode=0o700)
        args = ["--data-dir", str(data_dir), "--keep-releases"]
        for count in ("0", "-1", "True", "False", "1.5"):
            with self.subTest(count=count):
                self.install(*args, count, refused=True)
        preview = self.install(*args, "2", "--dry-run")
        self.assertTrue(previous.is_dir())
        self.assertEqual({p.name for p in published.iterdir()}, set(seed))
        self.assertEqual({p.name for p in receiver.iterdir()}, {f"{i:064x}" for i in range(1, 5)})
        summary = self.install(*args, "2", "--publish", preview["publish_id"])
        self.assertTrue(summary["gc"]["previous_archive_removed"])
        self.assertFalse(previous.exists())
        self.assertEqual({p.name for p in published.iterdir()}, {seed[-1], summary["digest"]})
        self.assertEqual({p.name for p in receiver.iterdir()}, {f"{3:064x}", f"{4:064x}"})

    def shared_installations(self):
        primary = self.publish_version(19001)
        other = self.base / "outside" / "alternate config"
        custom = self.publish_version(19002, "--config-dir", str(other))
        declaration = other / "lane-addons" / "radio.toml"
        legacy = self.earlier_package(declaration, custom, ("radio-retention.toml",))
        self.assertEqual(legacy.parents[1], primary.parents[1])
        return primary, other, declaration, legacy

    def test_shared_package_of_an_older_custom_declaration_survives_primary_retention(self):
        primary, _, declaration, legacy = self.shared_installations()
        os.utime(legacy.parent, (1, 1))
        prior = declaration.read_bytes(), legacy.stat().st_ino, legacy.read_bytes()
        public = self.workspace / "packages" / "radio"
        self.assertTrue((public / legacy.parent.name / "lane.toml").samefile(legacy))
        # Use the other station's original options. Its immutable directory
        # still belongs to the old installation even if every option matches.
        second = self.publish_version(19002)
        self.assertFalse(primary.exists())
        self.assertNotEqual(second, legacy)
        latest = self.publish_version(19003)
        self.assertFalse(second.exists())
        self.assertTrue(latest.is_file())
        self.assertEqual((declaration.read_bytes(), legacy.stat().st_ino, legacy.read_bytes()), prior)
        self.assertEqual(Path(tomllib.loads(declaration.read_text())["manifest_path"]).resolve(strict=True), legacy)
        self.assertFalse((legacy.parent / "radio-retention.toml").exists())
        self.assertTrue((public / legacy.parent.name / "lane.toml").samefile(legacy))

    def test_receiver_can_follow_the_first_republication_of_a_custom_station(self):
        from public_receiver import Successor

        primary, other, declaration, legacy = self.shared_installations()
        shared = legacy.parents[1]
        startup = self.base / "receiver-start"
        shutil.copytree(legacy.parent, startup)
        code = package_code(startup, ["public_receiver", "web", "store"])
        self.assertIn("public_receiver", code)
        checked = []

        def listener(packages):
            def command(script):
                checked.append(script)
                return [sys.executable, "-B", str(script), "--origin", "https://radio.example",
                        "--public-port", "19002", "--listen-port", "19003", "--data-dir", str(self.base),
                        "--serve-site", "--packages", str(packages)]
            return Successor(packages, code, command)

        running = listener(shared)
        initial = offered_package(package_headers(legacy.parent))
        self.assertEqual(initial, legacy.parent.name)
        asyncio.run(running.prepare(initial))
        self.assertIsNone(running.checked_package)
        with (self.repo / "addons/radio/public_receiver.py").open("a", encoding="utf-8") as source:
            source.write("\n# A new receiver release.\n")
        self.release("Publish new receiver code for the custom station")
        args = ["--config-dir", str(other), "--web-port", "19002"]
        before = declaration.read_bytes()
        plan = self.install(*args, "--dry-run")
        self.assertEqual(declaration.read_bytes(), before)
        report = self.install(*args, "--publish", plan["publish_id"])
        packages = Path(report["receiver_packages"])
        self.assertEqual(packages, Path(plan["receiver_packages"]))
        self.assertNotEqual(packages, shared)
        current = Path(tomllib.loads(declaration.read_text())["manifest_path"]).parent
        offered = offered_package(package_headers(current))
        self.assertEqual(offered, report["digest"])
        self.assertEqual(current, packages / offered)
        # The old process stays restricted to its configured directory.
        # Build the successor for that same startup copy with the new path.
        # Its actual --check subprocess opens no listening socket.
        asyncio.run(running.prepare(offered))
        self.assertIsNone(running.checked_package)
        self.assertEqual(checked, [])
        restarted = listener(packages)
        asyncio.run(restarted.prepare(offered))
        self.assertEqual(restarted.checked_package, offered)
        self.assertEqual(checked, [current / "public_receiver.py"])
        self.assertTrue(legacy.is_file())
        self.assertTrue(primary.is_file())

    def test_retention_cannot_retire_another_configuration_of_the_same_station(self):
        other = ["--config-dir", str(self.base / "studio-config")]
        first = self.publish_version(19000)
        main_link = self.workspace / "packages/radio"
        target = main_link.resolve(strict=True)
        custom = self.publish_version(19001, *other)
        self.assertNotEqual(first.parent.parent, custom.parent.parent)
        self.assertTrue(first.is_file())
        latest = self.publish_version(19002)
        self.assertFalse(first.exists())
        self.assertTrue(custom.is_file())
        updated = self.publish_version(19003, *other)
        self.assertFalse(custom.exists())
        self.assertEqual(main_link.resolve(strict=True), target)
        for cfg, active in ((self.workspace / "config", latest), (Path(other[1]), updated)):
            declared = tomllib.loads((cfg / "lane-addons/radio.toml").read_text())
            self.assertEqual(Path(declared["manifest_path"]).resolve(strict=True), active)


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
        self.modules = [module(self.release / "public_receiver.py", "__main__"), module(self.release / "web.py"),
                        module(self.release.parent / "protocol.py"), module(root / "elsewhere.py")]
        self.site = site_digest({"index.html": b"page", "player.js": b"player"})

    def report(self, site=None, modules=None):
        return report_headers(site or self.site, loaded_code(self.release, modules or self.modules))

    def test_a_release_and_a_package_from_one_commit_agree(self):
        loaded = loaded_code(self.release, self.modules)
        # The script's own module is named by its file, not "__main__".
        self.assertEqual(sorted(loaded), ["protocol", "public_receiver", "web"])
        self.assertEqual(code_digest(package_code(self.package, loaded)), code_digest(loaded))

    def test_fields_compare_the_last_report_with_this_package(self):
        watch = ReceiverWatch(self.package)
        self.assertEqual(watch.fields(NOW), {"receiver_site": "unseen", "receiver_code": "unseen"})
        watch.observe(self.report(), NOW, page=self.site)
        self.assertEqual(watch.fields(NOW + 7.9), {"receiver_site": "same", "receiver_code": "same",
                                                   "receiver_seen_age_s": 7})
        watch.observe(self.report(site=FORWARDS), NOW, page=self.site)
        self.assertEqual(watch.fields(NOW)["receiver_site"], "same")
        watch.observe(self.report(site=site_digest({"index.html": b"older page"})), NOW, page=self.site)
        self.assertEqual(watch.fields(NOW)["receiver_site"], "different")

    def test_a_publish_that_changes_or_removes_a_loaded_module_reads_as_different(self):
        watch = ReceiverWatch(self.package)
        (self.package / "air.py").write_bytes(b"clock = 2\n")
        watch.observe(self.report(), NOW, page=self.site)
        self.assertEqual(watch.fields(NOW)["receiver_code"], "same")
        (self.package / "web.py").write_bytes(b"import protocol\nimport air\n")
        watch.observe(self.report(), NOW, page=self.site)
        # The same module list reuses the digest taken for it; a new worker
        # process reads its package afresh.
        self.assertEqual(watch.fields(NOW)["receiver_code"], "same")
        fresh = ReceiverWatch(self.package)
        fresh.observe(self.report(), NOW, page=self.site)
        self.assertEqual(fresh.fields(NOW)["receiver_code"], "different")
        (self.package / "web.py").unlink()
        gone = ReceiverWatch(self.package)
        gone.observe(self.report(), NOW, page=self.site)
        self.assertEqual(gone.fields(NOW)["receiver_code"], "different")

    def test_only_tables_read_by_loaded_modules_change_the_receiver_identity(self):
        for root in (self.package, self.release):
            (root / "weather_desk.py").write_bytes(b"# observation reader\n")
            (root / "weather-bulletin.toml").write_bytes(b'valid_seconds = 4500\n')
        modules = [*self.modules, module(self.release / "weather_desk.py")]
        watch = ReceiverWatch(self.package)
        watch.observe(self.report(modules=modules), NOW, page=self.site)
        self.assertEqual(watch.fields(NOW)["receiver_code"], "same")
        (self.package / "weather-bulletin.toml").write_bytes(b'valid_seconds = 3900\n')
        current = ReceiverWatch(self.package)
        current.observe(self.report(modules=modules), NOW, page=self.site)
        self.assertEqual(current.fields(NOW)["receiver_code"], "different")
        current.observe(self.report(), NOW, page=self.site)
        self.assertEqual(current.fields(NOW)["receiver_code"], "same")

    def test_public_receiver_identity_uses_desk_messages_without_the_worker_catalogue(self):
        # This test process also imports the worker. Ask a fresh receiver which
        # modules it actually loaded before calculating its first report.
        read = """
import json, sys
from pathlib import Path
root = Path(sys.argv[1])
sys.path.insert(0, str(root))
import public_receiver
print(json.dumps(sorted(public_receiver.loaded_code(root, list(sys.modules.values())))))
"""
        modules = json.loads(subprocess.check_output(
            [sys.executable, "-I", "-B", "-c", read, str(RADIO)], timeout=15))
        self.assertIn("script_desk", modules)
        self.assertNotIn("radio_tools", modules)
        for name in ("script_desk.py", "radio_tools.py", "recording-approval.sql",
                     "script-guidance.toml", "tool-guidance.toml"):
            shutil.copyfile(RADIO / name, self.package / name)
        before = package_code(self.package, modules)
        tools = self.package / "tool-guidance.toml"
        tools.write_text('[tools]\nradio_status = ["Changed"]\n')
        self.assertEqual(package_code(self.package, modules), before)
        (self.package / "script-guidance.toml").write_text(
            '[shared]\nauthored = ["My scripts"]\nmusic_break = ["One song"]\n')
        self.assertNotEqual(package_code(self.package, modules), before)

    def test_each_queue_input_and_the_approval_query_travel_with_their_own_module(self):
        for name, inputs in (("models", ("station-reader.toml",)),
                             ("traffic", ("traffic-bulletin.toml",)),
                             ("web", ("site-routes.toml", "public-search.toml")),
                             ("store_tracks", ("catalogue-search.toml",)),
                             ("news_wire", ("news-sources.toml",)),
                             ("radio_tools", ("tool-guidance.toml",)),
                             ("spot_mix", ("spot-mix.toml",)),
                             ("store", ("station-schema.sql",)),
                             ("store_readings", ("playlist.sql",)),
                             ("store_segments", ("queue-order.sql", "queue-songs.sql", "playout-tail.sql")),
                             ("script_desk", ("recording-approval.sql", "script-guidance.toml")),
                             ("receiver_version", ("receiver-inputs.toml",))):
            inactive = [item for item in self.modules if Path(item.__file__).stem != name]
            modules = [*inactive, module(self.release / f"{name}.py")]
            for root in (self.package, self.release):
                shutil.copyfile(RADIO / f"{name}.py", root / f"{name}.py")
                for table in inputs:
                    shutil.copyfile(RADIO / table, root / table)
            original = self.report(modules=modules)
            self.assertEqual(original[CODE_HEADER], code_digest(package_code(self.package, loaded_code(self.release, modules))))
            for table in inputs:
                with self.subTest(module=name, table=table):
                    path = self.package / table
                    data = path.read_bytes()
                    try:
                        # An earlier release may lack just one of these inputs.
                        path.unlink()
                        watch = ReceiverWatch(self.package)
                        watch.observe(original, NOW, page=self.site)
                        self.assertEqual(watch.fields(NOW)["receiver_code"], "different")
                        path.write_bytes(data + b"\n")
                        changed = ReceiverWatch(self.package)
                        changed.observe(original, NOW, page=self.site)
                        self.assertEqual(changed.fields(NOW)["receiver_code"], "different")
                        idle = ReceiverWatch(self.package)
                        idle.observe(self.report(modules=inactive), NOW, page=self.site)
                        self.assertEqual(idle.fields(NOW)["receiver_code"], "same")
                    finally:
                        path.write_bytes(data)

    def test_an_input_must_be_a_named_table_beside_the_module(self):
        path = self.package / "inputs.toml"
        for invalid in ('x = "one.sql"', 'x = []', 'x = ["../private.sql"]', 'x = ["/absolute.sql"]',
                        'x = ["one.sql", "one.sql"]', 'x = ["code.py"]', 'x = [1]', '"../x" = ["one.sql"]'):
            with self.subTest(invalid=invalid), self.assertRaises(ValueError):
                path.write_text("[modules]\n" + invalid)
                _inputs(path)
        (self.package / "site-routes.toml").symlink_to(path)
        watch = ReceiverWatch(self.package)
        with self.assertLogs("radio.receiver_version", "WARNING"):
            watch.observe(self.report(), NOW, page=self.site)
        self.assertEqual(watch.fields(NOW)["receiver_code"], "unreadable")

    def test_a_malformed_report_keeps_the_last_one(self):
        watch = ReceiverWatch(self.package)
        good = self.report()
        watch.observe(good, NOW, page=self.site)
        for broken in ({**good, CODE_HEADER: "0" * 63}, {**good, SITE_HEADER: "relay"},
                       {**good, MODULES_HEADER: "web,public_receiver"}, {**good, MODULES_HEADER: "web,web"},
                       {**good, MODULES_HEADER: "../worker"}, {**good, MODULES_HEADER: ""},
                       {**good, MODULES_HEADER: "a" * (MAX_MODULE_NAME + 1)},
                       {k: v for k, v in good.items() if k != SITE_HEADER}):
            watch.observe(broken, NOW + 60, page=self.site)
        self.assertEqual(watch.fields(NOW + 60)["receiver_seen_age_s"], 60)

    def test_an_unreadable_package_reads_unreadable_warns_once_and_never_raises(self):
        watch = ReceiverWatch(self.package)
        with patch("receiver_version.package_code", side_effect=OSError("unreadable")), \
                self.assertLogs("radio.receiver_version", "WARNING") as logs:
            watch.observe(self.report(), NOW, page=self.site)
            watch.observe(self.report(), NOW + 5, page=self.site)
        self.assertEqual(len(logs.output), 1)
        self.assertEqual(watch.fields(NOW + 5), {"receiver_site": "same", "receiver_code": "unreadable",
                                                 "receiver_seen_age_s": 0})
        # The next report reads the package again.
        watch.observe(self.report(), NOW + 10, page=self.site)
        self.assertEqual(watch.fields(NOW + 10)["receiver_code"], "same")
        # The same module list failing again after a recovery warns again.
        fewer = [m for m in self.modules if m.__file__ != str(self.release / "web.py")]
        watch.observe(self.report(modules=fewer), NOW + 15, page=self.site)
        with patch("receiver_version.package_code", side_effect=OSError("unreadable")), \
                self.assertLogs("radio.receiver_version", "WARNING"):
            watch.observe(self.report(), NOW + 20, page=self.site)


class StationCase(unittest.IsolatedAsyncioTestCase):
    """A worker web app and public receivers in one process."""

    initial_station: str | None = SAMPLE_STATION_TOML

    async def asyncSetUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        data = root / "data"
        data.mkdir(mode=0o700)
        cfg = data / "station.toml"
        if self.initial_station is not None:
            cfg.write_text(self.initial_station, encoding="utf-8")
            os.chmod(cfg, 0o600)
        self.root = root
        self.store = RadioStore(root / "state")
        self.addCleanup(self.store.close)
        self.config = LiveConfig(data, dynamic_provider=self.store.list_dynamic_channels)
        self.air = AirEngine(self.store, self.config, VoiceSynthesizer(self.store.audio_dir), clock=lambda: NOW)
        self.addAsyncCleanup(self.air.shutdown)
        self.home = root / "receiver"
        self.home.mkdir()

    async def publish(self, package: Path, *, port: int | None = None) -> None:
        """Run the worker side from a package directory, as a publish would."""
        search = TrackSearcher(self.store, allow_youtube=False)
        self.watch = ReceiverWatch(package)
        self.worker = RadioWorker(self.store, self.config, search, self.air, receiver=self.watch)
        self.station = TestServer(build_app(self.store, self.config, search, self.air,
                                            allowed_origin="https://radio.example", receiver=self.watch),
                                  port=port)
        await self.station.start_server()
        self.addAsyncCleanup(self.station.close)

    async def start(self, app) -> TestClient:
        client = TestClient(TestServer(app))
        await client.start_server()
        self.addAsyncCleanup(client.close)
        await asyncio.wait_for(app[SCHEDULE_CHECKED].wait(), 5)
        return client

    async def listen(self, *, serve_site: bool) -> TestClient:
        return await self.start(build_receiver(origin="https://radio.example", port=self.station.port,
                                               data=self.home, serve_site=serve_site))

    async def card(self) -> dict:
        return (await self.worker.snapshot({"binding": {}, "sources": []}))["rows"][0]["fields"]


@unittest.skipIf(TestClient is None, "aiohttp required")
class LocalStudio(LocalStudioChecks, StationCase):
    async def asyncSetUp(self) -> None:
        await super().asyncSetUp()
        self.port = unused_port()
        self.origin = f"http://127.0.0.1:{self.port}"
        self.at = NOW
        self.air.clock = lambda: self.at
        self.app = build_app(
            self.store, self.config, TrackSearcher(self.store, allow_youtube=False), self.air,
            allowed_origin=self.origin, local_only=True,
        )
        self.local = TestClient(TestServer(self.app, port=self.port))
        await self.local.start_server()
        self.addAsyncCleanup(self.local.close)


@unittest.skipIf(TestClient is None, "aiohttp required")
class LiveReportTests(StationCase):
    async def test_station_page_follows_the_bound_private_receiver(self):
        package = tomllib.loads((RADIO / "lane.toml").read_text(encoding="utf-8"))
        presentation = json.loads(package["interface"]["presentation"])
        pages = {spec["path"][0]: spec["lane_id"] for spec in presentation["readings"] if spec["format"] == "url"}
        search = TrackSearcher(self.store, allow_youtube=False)
        watch = ReceiverWatch(RADIO)
        self.worker = RadioWorker(self.store, self.config, search, self.air, receiver=watch)
        self.assertNotIn("receiver_url", (await self.card()))
        self.assertNotIn("studio_url", (await self.card()))
        async with ClientSession() as session:
            for mirror in (False, True):
                port = unused_port()
                local = unused_port() if mirror else None
                while local == port:
                    local = unused_port()
                origin = "https://radio.example" if mirror else f"http://127.0.0.1:{port}"
                close = await start_web_servers(self.store, self.config, search, self.air,
                                                port=port, origin=origin, local_port=local, receiver=watch)
                try:
                    row = (await self.worker.snapshot({"binding": {}, "sources": []}))["rows"][0]
                    self.assertEqual(row["lane_id"], pages["receiver_url"])
                    self.assertEqual(row["lane_id"], pages["studio_url"])
                    url = row["fields"]["receiver_url"]
                    self.assertEqual(url, f"http://127.0.0.1:{local or port}/")
                    async with session.get(url) as page:
                        self.assertEqual(page.status, 200)
                        self.assertEqual(page.content_type, "text/html")
                    async with session.get(url + "station") as station:
                        features = (await station.json())["capabilities"]
                        self.assertEqual(features["live_voice"], "preview")
                        self.assertEqual(row["fields"]["studio_url"], url.rstrip("/") + features["studio"])
                    async with session.get(row["fields"]["studio_url"]) as console:
                        self.assertEqual(console.status, 200)
                        self.assertEqual(console.content_type, "text/html")
                    async with session.get(url + "live/context?ch=main") as context:
                        self.assertEqual(context.status, 200)
                finally:
                    await close()
                self.assertNotIn("receiver_url", (await self.card()))
                self.assertNotIn("studio_url", (await self.card()))

    async def test_no_shortcut_for_a_public_or_mismatched_origin(self):
        search = TrackSearcher(self.store, allow_youtube=False)
        watch = ReceiverWatch(RADIO)
        self.worker = RadioWorker(self.store, self.config, search, self.air, receiver=watch)
        for origin in ("https://radio.example", "http://127.0.0.1:1"):
            close = await start_web_servers(self.store, self.config, search, self.air,
                                            port=unused_port(), origin=origin, receiver=watch)
            try:
                self.assertNotIn("receiver_url", (await self.card()))
                self.assertNotIn("studio_url", (await self.card()))
            finally:
                await close()

    async def test_a_receiver_from_this_package_reads_the_same_on_the_operator_card(self):
        await self.publish(RADIO)
        self.assertEqual(((await self.card())["receiver_site"], (await self.card())["receiver_code"]), ("unseen", "unseen"))
        await self.listen(serve_site=True)
        self.assertEqual(self.watch.last[0].site, site_digest(site_files()))
        fields = (await self.card())
        self.assertEqual((fields["receiver_site"], fields["receiver_code"], fields["receiver_seen_age_s"]),
                         ("same", "same", 0))

    async def test_a_listener_cannot_send_a_report_through_the_receiver(self):
        await self.publish(RADIO)
        client = await self.listen(serve_site=False)
        self.assertEqual(self.watch.last[0].site, FORWARDS)
        # A receiver without its own copy keeps relaying the station's page.
        page = await client.get("/listening.js", headers={"Host": "radio.example"})
        self.assertEqual(page.headers["X-Radio-Receiver"], "origin")
        forged = {SITE_HEADER: "0" * 64, CODE_HEADER: "0" * 64, MODULES_HEADER: "web", "Host": "radio.example"}
        await (await client.get("/station", headers=forged)).read()
        self.assertEqual(self.watch.last[0].site, FORWARDS)
        self.assertNotEqual(self.watch.last[0].code, "0" * 64)

    async def test_a_receiver_older_than_the_publish_reads_different(self):
        # The receiver runs this checkout; the worker runs a newer web.py.
        newer = self.root / "package"
        newer.mkdir()
        for source in (*RADIO.glob("*.py"), *RADIO.glob("*.toml"), *RADIO.glob("*.sql"),
                       RADIO.parent / "protocol.py"):
            shutil.copyfile(source, newer / source.name)
        (newer / "web.py").write_bytes((newer / "web.py").read_bytes() + b"\n# a newer line\n")
        await self.publish(newer)
        await self.listen(serve_site=True)
        self.assertEqual((await self.card())["receiver_code"], "different")


@unittest.skipIf(TestClient is None, "aiohttp required")
class FollowTests(StationCase):
    """A receiver holding its own page copy takes the page each publish ships."""

    async def asyncSetUp(self):
        await super().asyncSetUp()
        self.port = unused_port()
        # Built before the station's page changes, as a running receiver is.
        self.receiver = build_receiver(origin="https://radio.example", port=self.port, data=self.home,
                                       serve_site=True)
        self.site = self.root / "site"
        shutil.copytree(RADIO / "site", self.site)
        for name in ("index.html", "listening.js"):
            (self.site / name).write_bytes((self.site / name).read_bytes() + b"\n<!-- a newer line -->\n")
        self.reads = []
        read = web_module._read_static_safe

        def counted(name):
            self.reads.append(name)
            return read(name)

        for patcher in (patch("web.SITE_DIR", self.site), patch("web._read_static_safe", counted)):
            patcher.start()
            self.addCleanup(patcher.stop)

    async def page(self, client, path="/listening.js"):
        response = await client.get(path, headers={"Host": "radio.example"})
        return response.headers["X-Radio-Receiver"], await response.read()

    async def refreshed(self, observe) -> None:
        """Wait until a second schedule refresh, with any page fetch it makes, is over.

        One refresh polls /station once per channel; the first one has ended
        when the receiver starts. The third begins after the second ended.
        """
        per_refresh = observe.call_count
        async with asyncio.timeout(15):
            while observe.call_count <= 2 * per_refresh:
                await asyncio.sleep(0.1)

    async def test_the_receiver_page_follows_a_publish_once_and_outlives_a_disconnect(self):
        await self.publish(RADIO, port=self.port)
        self.reads.clear()
        client = await self.start(self.receiver)
        newer = (self.site / "listening.js").read_bytes()
        self.assertEqual(await self.page(client), ("site", newer))
        # The poll that carried the old report brought the new page; the
        # next poll, five seconds on, reports the page now held.
        self.assertEqual((await self.card())["receiver_site"], "different")
        async with asyncio.timeout(8):
            while (await self.card())["receiver_site"] != "same":
                await asyncio.sleep(0.1)
        # The page was fetched once; a poll naming the held page fetches nothing.
        self.assertEqual(sorted(self.reads), sorted({name for name, _ in STATIC_FILES.values()}))
        await self.station.close()
        # The document itself asks the station first, then falls back to the copy.
        self.assertEqual(await self.page(client, "/"), ("site", (self.site / "index.html").read_bytes()))

    async def test_a_page_that_does_not_match_its_name_is_not_taken_or_fetched_again(self):
        await self.publish(RADIO, port=self.port)
        # The station now serves bytes other than the page it named.
        (self.site / "player.js").write_bytes(b"// changed after the publish named its page\n")
        self.reads.clear()
        with patch.object(self.watch, "observe", wraps=self.watch.observe) as observe, \
                self.assertLogs("radio.receiver", "WARNING") as logs:
            client = await self.start(self.receiver)
            await self.refreshed(observe)
        refusals = [line for line in logs.output if "did not arrive whole" in line]
        self.assertEqual(len(refusals), 1, logs.output)
        # The second refresh names the same page and fetches nothing.
        self.assertEqual(sorted(self.reads), sorted({name for name, _ in STATIC_FILES.values()}))
        self.assertIn("differ from the page the station named", refusals[0])
        self.assertEqual(await self.page(client), ("site", (RADIO / "site" / "listening.js").read_bytes()))
        self.assertEqual((await self.card())["receiver_site"], "different")

    async def test_a_page_with_a_missing_file_is_not_taken_or_fetched_again(self):
        await self.publish(RADIO, port=self.port)
        (self.site / "player.js").unlink()
        self.reads.clear()
        with patch.object(self.watch, "observe", wraps=self.watch.observe) as observe, \
                self.assertLogs("radio.receiver", "WARNING") as logs:
            client = await self.start(self.receiver)
            await self.refreshed(observe)
        self.assertIn("/player.js answered 404", "\n".join(logs.output))
        # A 404 repeats for the same page: the second refresh fetches nothing.
        self.assertEqual(self.reads.count("player.js"), 1, self.reads)
        self.assertEqual(await self.page(client, "/player.js"),
                         ("site", (RADIO / "site" / "player.js").read_bytes()))

    async def first_player_read_fails_then_the_page_is_taken(self, fail, warning: str) -> None:
        await self.publish(RADIO, port=self.port)
        read = web_module._read_static_safe
        once = ["player.js"]

        def failing_once(name):
            if name in once:
                once.remove(name)
                fail()
            return read(name)

        with patch("web._read_static_safe", failing_once), self.assertLogs("radio.receiver", "WARNING") as logs:
            client = await self.start(self.receiver)
        self.assertIn(warning, "\n".join(logs.output))
        self.assertEqual(await self.page(client), ("site", (RADIO / "site" / "listening.js").read_bytes()))
        # The failure is not final: the next poll takes the page.
        newer = (self.site / "listening.js").read_bytes()
        async with asyncio.timeout(8):
            while (await self.page(client))[1] != newer:
                await asyncio.sleep(0.2)

    async def test_a_page_file_too_slow_to_arrive_is_not_taken_and_is_tried_again(self):
        # The station reads files in a worker thread, so this holds only that
        # one answer, not the event loop.
        await self.first_player_read_fails_then_the_page_is_taken(lambda: time.sleep(2.5),
                                                                  "/player.js did not arrive")

    async def test_a_page_file_the_station_fails_to_read_is_not_taken_and_is_tried_again(self):
        def unreadable():
            raise PermissionError("a passing read failure")

        await self.first_player_read_fails_then_the_page_is_taken(unreadable, "/player.js answered 500")


@unittest.skipIf(TestClient is None, "aiohttp required")
class StartupWiringTests(unittest.IsolatedAsyncioTestCase):
    async def test_the_worker_hands_one_watch_to_its_card_and_both_web_ports(self):
        with tempfile.TemporaryDirectory() as tmp:
            args = radio_worker.build_parser().parse_args([
                "--state-dir", str(Path(tmp) / "state"), "--no-youtube", "--web-port", "19999", "--mode", "off",
            ])
            seen = {}
            real = radio_worker.RadioWorker

            def make(*a, **kw):
                seen["card"] = kw.get("receiver")
                return real(*a, **kw)

            def start(*a, **kw):
                seen["web"] = kw.get("receiver")
                raise OSError("stop here")

            fake_web = type("FakeWeb", (), {"start_web_servers": staticmethod(start)})()
            with patch.dict(sys.modules, {"web": fake_web}), patch("worker.RadioWorker", make), \
                    self.assertRaises(OSError):
                await radio_worker.serve(args)
        self.assertIsInstance(seen["card"], ReceiverWatch)
        self.assertIs(seen["web"], seen["card"])
        self.assertEqual(seen["card"].root, RADIO)

    async def test_both_web_ports_record_a_receiver_report(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            data = root / "data"
            data.mkdir(mode=0o700)
            (data / "station.toml").write_text(SAMPLE_STATION_TOML, encoding="utf-8")
            os.chmod(data / "station.toml", 0o600)
            store = RadioStore(root / "state")
            self.addCleanup(store.close)
            config = LiveConfig(data, dynamic_provider=store.list_dynamic_channels)
            moment = [NOW]
            air = AirEngine(store, config, VoiceSynthesizer(store.audio_dir), clock=lambda: moment[0])
            self.addAsyncCleanup(air.shutdown)
            watch = ReceiverWatch(RADIO)
            port, local = unused_port(), unused_port()
            shutdown = await start_web_servers(store, config, TrackSearcher(store, allow_youtube=False), air,
                                               port=port, origin="https://radio.example", local_port=local,
                                               receiver=watch)
            self.addAsyncCleanup(shutdown)
            report = report_headers(FORWARDS, loaded_code(RADIO, list(sys.modules.values())))
            async with ClientSession() as session:
                for at, (listen, host) in enumerate(((port, "radio.example"), (local, f"127.0.0.1:{local}"))):
                    moment[0] = NOW + at
                    async with session.get(f"http://127.0.0.1:{listen}/station",
                                           headers={**report, "Host": host}) as res:
                        self.assertEqual(res.status, 200)
                    self.assertEqual(watch.last[0].at, NOW + at)
            self.assertEqual(watch.fields(NOW + 1)["receiver_code"], "same")


@unittest.skipIf(TestClient is None, "aiohttp required")
class HandOverTests(StationCase):
    """A receiver whose code a publish changed becomes the published one."""

    async def asyncSetUp(self):
        await super().asyncSetUp()
        self.packages = self.root / ".radio.published"

    def package(self, name: str, **appended: str) -> Path:
        """A published package: this checkout, with a line added to some modules."""
        root = self.packages / (name * 64)
        shutil.copytree(RADIO, root, ignore=shutil.ignore_patterns("__pycache__"))
        shutil.copyfile(RADIO.parent / "protocol.py", root / "protocol.py")
        for stem, line in appended.items():
            source = root / f"{stem}.py"
            source.write_text(source.read_text(encoding="utf-8") + line, encoding="utf-8")
        return root

    async def test_a_station_names_only_a_package_it_was_published_as(self):
        self.assertEqual(package_headers(RADIO), {})
        published = package_headers(self.packages / ("a" * 64))
        self.assertEqual(offered_package(published), "a" * 64)
        self.assertIsNone(offered_package({PACKAGE_HEADER: "../" + "a" * 61}))

    async def test_only_a_receiver_that_differs_and_loads_takes_over(self):
        self.package("a")
        self.package("b", public_receiver="\nraise SystemExit(3)\n")
        self.package("c", web="\n# a newer line\n")
        with (self.package("e") / "site-routes.toml").open("ab") as table:
            table.write(b'\n"/listen" = ["index.html", "text/html; charset=utf-8"]\n')
        (self.package("f") / "site-routes.toml").write_bytes(b'"/" = ["../worker.py", "text/plain"]')
        (self.package("1") / "site-routes.toml").unlink()
        with (self.package("2") / "queue-order.sql").open("ab") as query:
            query.write(b"\n-- Revised ordering query\n")
        (self.package("3") / "queue-songs.sql").unlink()
        (self.package("4") / "station-reader.toml").unlink()
        (self.package("5") / "spot-mix.toml").unlink()
        asked = []

        def command(script: Path) -> list[str]:
            asked.append(script.parent.name[0])
            return [sys.executable, "-B", str(script), "--origin", "https://radio.example", "--public-port", "1",
                    "--listen-port", "2", "--data-dir", str(self.home), "--serve-site"]

        code = package_code(RADIO, ["public_receiver", "web", "store", "store_segments", "models", "spot_mix"])
        for name, takes, tried, warns in (
            ("a", False, [], False),  # The same code.
            ("b", False, ["b"], True),  # Does not load.
            ("d", False, [], True),  # Not in the folder.
            ("c", True, ["c"], False),
            ("e", True, ["e"], False),    # Only the route table changed.
            ("f", False, ["f"], True),    # An unsafe table cannot take over.
            ("1", False, ["1"], True),    # Nor can a package without its table.
            ("2", True, ["2"], False),    # A query-only publish still runs --check.
            ("3", False, ["3"], True),    # Its other required query must also load.
            ("4", False, ["4"], True),    # Loading models requires the reader settings.
            ("5", False, ["5"], True),    # The receiver imports the spot mixer through the station models.
        ):
            with self.subTest(package=name):
                asked.clear()
                now = [0.0]
                successor = Successor(self.packages, code, command, clock=lambda: now[0])
                with patch("public_receiver.LOG.warning") as warning:
                    # Its answer is final, so every later poll costs nothing.
                    for now[0] in (0.0, 5.0, CHECK_AGAIN_SECONDS):
                        await successor.prepare(name * 64)
                        self.assertEqual(successor.checked_package, name * 64 if takes else None)
                self.assertEqual(asked, tried)
                self.assertEqual(warning.call_count, int(warns))

    async def test_a_receiver_that_could_not_start_is_tried_again_later(self):
        self.package("c", web="\n# a newer line\n")
        now = [0.0]
        ready = [sys.executable, "-B", "-c", "pass"]
        commands = [[str(self.root / "no-such-program")], ready]
        successor = Successor(self.packages, package_code(RADIO, ["web"]), lambda _script: commands.pop(0),
                              clock=lambda: now[0])
        with patch("public_receiver.LOG.warning") as warning:
            await successor.prepare("c" * 64)
            self.assertIsNone(successor.checked_package)
            now[0] = CHECK_AGAIN_SECONDS - 1
            await successor.prepare("c" * 64)
            self.assertIsNone(successor.checked_package)
            self.assertEqual(commands, [ready])
            now[0] = CHECK_AGAIN_SECONDS
            await successor.prepare("c" * 64)
            self.assertEqual(successor.checked_package, "c" * 64)
        warning.assert_called_once()

    async def test_rollback_before_the_next_schedule_cannot_stop_the_receiver(self):
        newer = self.package("b", web="\n# a newer line\n")
        original = self.package("a")
        advertised = package_headers(newer)
        saw_original, stopped = asyncio.Event(), asyncio.Event()

        async def loads(_successor, package):
            if package == original.name:
                saw_original.set()
                return False
            self.assertEqual(package, newer.name)
            # Roll back before the probe returns. The cached schedule still
            # names the candidate until the next HTTP request finishes.
            if not saw_original.is_set():
                advertised.update(package_headers(original))
            return True

        with patch.object(web_module, "package_headers", return_value=advertised), \
                patch.object(Successor, "_loads", loads), patch("public_receiver._stop", stopped.set), \
                patch("public_receiver.POLL_SECONDS", 0.05):
            await self.publish(newer)
            app = build_receiver(origin="https://radio.example", port=self.station.port, data=self.home,
                                 serve_site=True, packages=self.packages)
            await self.start(app)
            await asyncio.wait_for(saw_original.wait(), 5)
            self.assertFalse(stopped.is_set())
            self.assertIsNone(app[SUCCESSOR].script)
            advertised.update(package_headers(newer))
            await asyncio.wait_for(stopped.wait(), 5)
            self.assertEqual(app[SUCCESSOR].script, newer / "public_receiver.py")

    async def test_a_receiver_waits_for_the_station_before_it_hands_over(self):
        newer = self.package("c", web="\n# a newer line\n")
        checking, checked, stopped = asyncio.Event(), asyncio.Event(), asyncio.Event()

        async def loads(_successor, _package):
            checking.set()
            await checked.wait()
            return True

        with patch.object(web_module, "package_headers", return_value=package_headers(newer)), \
                patch.object(Successor, "_loads", loads), patch("public_receiver._stop", stopped.set), \
                patch("public_receiver.POLL_SECONDS", 0.05):
            await self.publish(newer)
            app = build_receiver(origin="https://radio.example", port=self.station.port, data=self.home,
                                 serve_site=True, packages=self.packages)
            listener = await self.start(app)
            await asyncio.wait_for(checking.wait(), 5)
            port = self.station.port
            await self.station.close()
            async with asyncio.timeout(20):
                while (await listener.get("/station", headers={"Host": "radio.example"})).headers.get(
                        "X-Radio-Receiver") == "origin":
                    await asyncio.sleep(0.05)
            # Several polls find no station.
            await asyncio.sleep(0.5)
            checked.set()
            await asyncio.sleep(0.5)
            self.assertFalse(stopped.is_set())
            self.assertIsNone(app[SUCCESSOR].script)
            await self.publish(newer, port=port)
            await asyncio.wait_for(stopped.wait(), 20)
            self.assertEqual(app[SUCCESSOR].script, newer / "public_receiver.py")

    async def test_a_running_receiver_becomes_the_published_one_and_refuses_nobody(self):
        first = self.package("a")
        startup = self.home / "public-receiver" / "start"
        shutil.copytree(first, startup)
        first.rename(self.root / "retired")
        newer = self.package("c", web="\n# a newer line\n")
        with patch.object(web_module, "package_headers", return_value=package_headers(newer)):
            await self.publish(newer)
        port = unused_port()
        receiver = await asyncio.create_subprocess_exec(
            sys.executable, "-B", str(startup / "public_receiver.py"), "--origin", "https://radio.example",
            "--public-port", str(self.station.port), "--listen-port", str(port), "--data-dir", str(self.home),
            "--serve-site", "--packages", str(self.packages),
            stdout=asyncio.subprocess.DEVNULL,
        )
        self.addAsyncCleanup(receiver.wait)
        self.addCleanup(receiver.terminate)
        seen = []
        stream = None
        events = f"http://127.0.0.1:{port}/events"
        headers = {"Host": "radio.example"}
        async with asyncio.timeout(120), ClientSession(connector=TCPConnector(force_close=True)) as listener:
            while not seen or seen[-1] != "same":
                await asyncio.sleep(0.1)
                self.assertIsNone(receiver.returncode)
                if (now := (await self.card())["receiver_code"]) not in seen:
                    seen.append(now)
                if now == "unseen":
                    continue
                if now == "different" and stream is None:
                    # Keep the first listener connected while the old receiver drains.
                    stream = await listener.get(events, headers=headers)
                    self.addCleanup(stream.close)
                    self.assertEqual(stream.status, 200)
                    self.assertEqual(await stream.content.readline(), b"event: hello\n")
                try:
                    async with listener.get(f"http://127.0.0.1:{port}/player.js", headers=headers) as page:
                        self.assertEqual(page.status, 200)
                        self.assertEqual(page.headers["X-Radio-Receiver"], "site")
                except ServerDisconnectedError:
                    # An old connection may close as the first receiver stops.
                    if now == "same":
                        raise
            self.assertIsNotNone(stream)
            async with listener.get(events, headers=headers) as reconnected:
                self.assertEqual(reconnected.status, 200)
                self.assertEqual(await reconnected.content.readline(), b"event: hello\n")
            self.assertIsNone(receiver.returncode)
        self.assertEqual(seen, ["unseen", "different", "same"])

    async def test_producer_disconnects_as_the_new_receiver_inherits_the_port(self):
        first = self.package("a")
        newer = self.package("c", web="\n# receiver upgrade\n")
        booted = asyncio.Event()
        connections = set()
        interrupted = True
        now = time.time()

        async def station(request):
            # Only the receiver's own schedule poll reports its version.
            if code := request.headers.get(CODE_HEADER):
                connections.add(code)
            if len(connections) > 1:
                booted.set()
                if interrupted:
                    request.transport.close()
                    return web.Response()
            return web.json_response({
                "station": {"name": "Test", "timezone": "Asia/Seoul", "mode": "live" if interrupted else "off"},
                "selected_channel": "main",
                "channels": [{"id": "main", "name": "Main", "schedule_mode": "scheduled"}],
                "schedule": [{"start": now - 60, "end": now + 600, "title": "Earlier show"}],
            }, headers=package_headers(newer))

        app = web.Application()
        app.router.add_get("/station", station)
        async with TestServer(app) as producer:
            port = unused_port()
            receiver = await asyncio.create_subprocess_exec(
                sys.executable, "-B", str(first / "public_receiver.py"), "--origin", "https://radio.example",
                "--public-port", str(producer.port), "--listen-port", str(port), "--data-dir", str(self.home),
                "--packages", str(self.packages), stdout=asyncio.subprocess.DEVNULL,
            )
            self.addAsyncCleanup(receiver.wait)
            self.addCleanup(receiver.terminate)
            await asyncio.wait_for(booted.wait(), 90)
            endpoint = f"http://127.0.0.1:{port}/station"
            async with ClientSession(headers={"Host": "radio.example"}) as listener:
                async with listener.get(endpoint) as response:
                    self.assertEqual((response.status, response.headers["X-Radio-Receiver"]), (200, "continuity"))
                    data = await response.json()
                    self.assertEqual(data["schedule"][0]["end"], now + 600)
                    self.assertTrue(data["channels"][0]["on_schedule"])
                interrupted = False
                async with listener.get(endpoint) as response:
                    self.assertEqual(response.headers["X-Radio-Receiver"], "origin")
                    self.assertEqual((await response.json())["station"]["mode"], "off")
                interrupted = True
                async with listener.get(endpoint) as response:
                    self.assertEqual(response.headers["X-Radio-Receiver"], "continuity")
                    self.assertEqual((await response.json())["station"]["mode"], "off")



if __name__ == "__main__":
    unittest.main()
