"""The station's card says whether its radio is the one this MASC was built with."""
from __future__ import annotations

import json
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import tomllib
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path[:0] = [str(ROOT / "addons/radio"), str(ROOT / "addons/tests")]
import clock_decider  # noqa: E402
import recording_decider  # noqa: E402
import test_radio_publication as publication  # noqa: E402

SOURCE, OTHER = "a" * 40, "b" * 40
COMMIT = "0123456789abcdef0123456789abcdef01234567"
CHANGED = 1797210000
MASC_SOURCE = "MASC_RADIO_SOURCE"
RECORD = "source.json"


def readings(folder: Path, env: dict[str, str], *, warning: str | None = None) -> dict[str, str]:
    run_env = os.environ.copy()
    run_env.pop(MASC_SOURCE, None)
    run_env.update(env)
    reply = subprocess.run(
        ["masc-addon-worker", "radio-install", "--publication", str(folder)],
        env=run_env, capture_output=True, text=True, check=True, timeout=10,
    )
    if reply.stderr.strip() != (f"Radio publication: {warning}" if warning else ""):
        raise AssertionError(reply.stderr)
    return json.loads(reply.stdout)


class ReadingTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.package = Path(temp.name).resolve()

    def record(self, **changes):
        record = {"source": SOURCE, "commit": COMMIT, "changed_at": CHANGED, **changes}
        (self.package / RECORD).write_text(json.dumps(record))

    def version(self, masc: str | None) -> str:
        return readings(self.package, {} if masc is None else {MASC_SOURCE: masc})["radio_version"]

    def test_the_card_tells_an_older_radio_from_a_newer_one(self):
        self.record()
        self.assertEqual(self.version(f"{SOURCE}@{CHANGED + 999}"), "same")
        self.assertEqual(self.version(f"{SOURCE}@{CHANGED - 999}"), "same")
        self.assertEqual(self.version(f"{OTHER}@{CHANGED}"), "different")
        self.assertEqual(self.version(f"{OTHER}@{CHANGED + 1}"), "older")
        self.assertEqual(self.version(f"{OTHER}@{CHANGED - 1}"), "newer")
        self.assertEqual(self.version(f"{SOURCE}@unknown"), "same")
        self.assertEqual(self.version(f"{OTHER}@unknown"), "different")

    def test_a_missing_or_malformed_name_reads_unknown_and_never_same(self):
        self.record()
        for masc in (None, "", SOURCE, f"{SOURCE}@", f"{SOURCE}@soon", f"{SOURCE}@1\n", f"x{SOURCE}@1"):
            with self.subTest(masc):
                self.assertEqual(self.version(masc), "unknown")

    def test_bad_publication_fields_do_not_stop_startup_or_identify_a_build(self) -> None:
        for changes in (
            {"source": None}, {"source": "abc"}, {"commit": 42}, {"commit": "unknown"},
            {"commit": None}, {"changed_at": None}, {"changed_at": "yesterday"},
            {"changed_at": False}, {"changed_at": -1}, {"commit": "b" * 64},
        ):
            with self.subTest(changes=changes):
                self.record(**changes)
                for source in (SOURCE, OTHER):
                    self.assertEqual(readings(self.package, {MASC_SOURCE: f"{source}@{CHANGED}"}, warning="invalid source record"),
                                     {"radio_version": "unknown"})

    def test_a_long_object_id_matches_the_build(self) -> None:
        source = "a" * 64
        self.record(source=source, commit="b" * 64)
        self.assertEqual(self.version(f"{source}@{CHANGED}"), "same")
        self.assertEqual(self.version(f"{OTHER}@{CHANGED + 1}"), "older")

    def test_a_shallow_publisher_names_no_commit_and_no_direction(self):
        self.record(commit=None, changed_at=None)
        self.assertEqual(self.version(f"{OTHER}@{CHANGED}"), "different")
        self.assertNotIn("radio_commit", readings(self.package, {}))

    def test_the_card_names_the_change_and_the_time_of_publication(self):
        self.record()
        os.utime(self.package / RECORD, (CHANGED, CHANGED))
        found = readings(self.package, {})
        self.assertEqual(found["radio_commit"], COMMIT[:11])
        self.assertRegex(found["radio_published"], r"\A2026-12-1\d \d\d:\d\d\Z")

    def test_a_record_that_cannot_be_read_does_not_stop_the_station(self):
        self.assertEqual(readings(self.package, {MASC_SOURCE: f"{SOURCE}@1"}), {"radio_version": "unknown"})
        for broken in ("{", "[]", '{"source": "a"}'):
            (self.package / RECORD).write_text(broken)
            with self.subTest(broken=broken):
                self.assertEqual(readings(self.package, {MASC_SOURCE: f"{SOURCE}@1"}, warning="invalid source record"),
                                 {"radio_version": "unknown"})

    def test_a_link_cannot_supply_another_stations_card(self):
        self.record()
        record = self.package / RECORD
        actual = record.rename(self.package / "another-station.json")
        record.symlink_to(actual)
        self.assertEqual(readings(self.package, {MASC_SOURCE: f"{SOURCE}@1"}, warning="expected a regular source file"),
                         {"radio_version": "unknown"})
        self.assertTrue(record.is_symlink())
        self.assertEqual(json.loads(actual.read_bytes())["commit"], COMMIT)

    def test_an_absent_record_is_quiet_but_a_writable_package_warns_for_an_existing_record(self):
        self.package.chmod(0o770)
        self.assertEqual(readings(self.package, {}), {"radio_version": "unknown"})
        self.record()
        self.assertEqual(readings(self.package, {}, warning="check package ownership and write permissions"),
                         {"radio_version": "unknown"})

    def test_publication_time_is_local_and_does_not_decide_source_order(self):
        import datetime

        self.record()
        os.utime(self.package / RECORD, (CHANGED + 100, CHANGED + 100))
        for tz, hours in (("UTC", 0), ("Asia/Seoul", 9)):
            with self.subTest(zone=tz):
                card = readings(self.package, {MASC_SOURCE: f"{OTHER}@{CHANGED + 1}", "TZ": tz})
                zone = datetime.timezone(datetime.timedelta(hours=hours))
                expected = datetime.datetime.fromtimestamp(CHANGED + 100, zone).strftime("%Y-%m-%d %H:%M")
                self.assertEqual(card, {"radio_version": "older", "radio_commit": COMMIT[:11],
                                       "radio_published": expected})


class StationCardTests(unittest.IsolatedAsyncioTestCase):
    async def test_station_accepts_the_publishers_fields_without_reinterpreting_its_date(self):
        from unittest import mock
        from worker import publication as card

        folder = Path(self.enterContext(tempfile.TemporaryDirectory())).resolve()
        (folder / RECORD).write_text(json.dumps({"source": SOURCE, "commit": COMMIT, "changed_at": CHANGED}))
        stamp = {MASC_SOURCE: f"{OTHER}@{CHANGED + 1}"}
        expected = readings(folder, stamp)
        with mock.patch.dict(os.environ, stamp):
            self.assertEqual(await card("masc-addon-worker", folder), expected)

    async def test_unavailable_program_or_an_extra_observation_field_cannot_change_the_station(self):
        from worker import publication as card

        folder = Path(self.enterContext(tempfile.TemporaryDirectory())).resolve()
        program = folder / "test-publisher"
        unknown = {"radio_version": "unknown"}
        self.assertEqual(await card(str(program), folder), unknown)
        for data in ('{"radio_version":"same","queued_segments":"0"}', '[]', 'null', '{}', 'bad'):
            with self.subTest(data=data):
                program.write_text("#!/bin/sh\nprintf '%s\\n' " + shlex.quote(data) + "\n")
                program.chmod(0o700)
                with self.assertLogs("radio.worker", "WARNING"):
                    self.assertEqual(await card(str(program), folder), unknown)

    async def test_a_stalled_launcher_cannot_extend_the_card_deadline_through_its_child(self):
        import asyncio
        from unittest import mock
        import worker

        folder = Path(self.enterContext(tempfile.TemporaryDirectory())).resolve()
        program = folder / "publisher-with-helper"
        program.write_text("#!/bin/sh\nsleep 15 &\nwait\n")
        program.chmod(0o700)
        with mock.patch.object(worker, "STATION_HANDSHAKE_TIMEOUT", 0.25), self.assertLogs("radio.worker", "WARNING"):
            async with asyncio.timeout(4):
                self.assertEqual(await worker.publication(str(program), folder), {"radio_version": "unknown"})

    async def test_a_detached_writer_cannot_freeze_station_startup_or_complete_a_partial_reply(self):
        import asyncio
        from unittest import mock
        import worker

        folder = Path(self.enterContext(tempfile.TemporaryDirectory())).resolve()
        program = folder / "publisher"
        program.write_text(f"""#!{sys.executable}
import os, pathlib, sys, time
folder = pathlib.Path(sys.argv[-1])
if os.fork() == 0:
    os.setsid()
    print('{{"radio_version":"same"}}', flush=True)
    (folder / "detached").touch()
    stop = time.monotonic() + 10
    while folder.exists() and not (folder / "release").exists() and time.monotonic() < stop:
        time.sleep(0.05)
else:
    time.sleep(10)
""")
        program.chmod(0o700)
        try:
            with mock.patch.object(worker, "STATION_HANDSHAKE_TIMEOUT", 1), self.assertLogs("radio.worker", "WARNING"):
                async with asyncio.timeout(4):
                    self.assertEqual(await worker.publication(str(program), folder), {"radio_version": "unknown"})
            self.assertTrue((folder / "detached").exists())
        finally:
            (folder / "release").touch()
        (folder / RECORD).write_text(json.dumps({"source": SOURCE, "commit": COMMIT, "changed_at": CHANGED}))
        stamp = {MASC_SOURCE: f"{SOURCE}@{CHANGED}"}
        with mock.patch.dict(os.environ, stamp):
            self.assertEqual(await worker.publication("masc-addon-worker", folder), readings(folder, stamp))


class PublishedRecordTests(unittest.TestCase):
    """Use the publisher's own fixture: a private repository, its remote and a workspace."""
    git = publication.PublishTests.git
    install = publication.PublishTests.install
    refusal = publication.PublishTests.refusal
    upgrade = publication.PublishTests.upgrade
    current_source_stamp = publication.PublishTests.current_source_stamp
    program = publication.PublishTests.program

    def setUp(self):
        publication.PublishTests.setUp(self)

    def name(self) -> str:
        record = subprocess.check_output(["sh", "scripts/lib/radio-source-id.sh", "."],
                                         cwd=self.repo, env=self.env, text=True)
        return json.loads(record)["source"]

    def raw_ocaml(self) -> str:
        # Dune runs the generator below the repository root.
        build = self.repo / "_build/default/lib/radio_source"
        build.mkdir(parents=True, exist_ok=True)
        script = self.repo / "scripts/lib/radio-source-id.sh"
        return subprocess.check_output(["sh", script, "--ocaml"], cwd=build, env=self.env, text=True)

    def stamp(self) -> str:
        generated = self.raw_ocaml()
        match = re.fullmatch(r'let stamp : string option = Some "([^"]+)"\n', generated)
        if match is None:
            self.fail(generated)
        return match[1]

    def commit(self, path: str, message: str) -> str:
        file = self.repo / path
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text((file.read_text() if file.exists() else "") + "\n# changed\n")
        self.git("add", path)
        self.git("commit", "-qm", message)
        self.git("push", "-q", "origin", "main")
        return self.git("rev-parse", "HEAD")

    def installed_record(self, receipt: dict) -> tuple[Path, dict]:
        manifest = tomllib.loads(self.declaration.read_text())["manifest_path"]
        self.assertEqual(manifest, receipt["manifest_path"])
        package = Path(manifest).parent
        return package, json.loads((package / RECORD).read_text())

    def first_publication(self) -> tuple[Path, dict]:
        receipt = self.install()
        self.assertIs(receipt["changed"], True)
        return self.installed_record(receipt)

    def assert_unchanged_publication(self, package: Path, record: dict) -> None:
        before = self.installed_state()
        receipt = self.install()
        self.assertIs(receipt["changed"], False)
        self.assertEqual(self.installed_state(), before)
        self.assertEqual(self.installed_record(receipt), (package, record))

    def publish_preview(self) -> tuple[Path, dict]:
        plan = self.install("--dry-run")
        receipt = self.install("--publish", plan["publish_id"])
        self.assertEqual(receipt["publish_id"], plan["publish_id"])
        return self.installed_record(receipt)

    def installed_state(self) -> tuple[tuple[bytes, int], ...]:
        return tuple((path.read_bytes(), path.stat().st_ino) for path in (self.declaration, self.patch))

    def assert_source_conflict(self, refusal: str, reported: str, expected: str):
        self.assertNotEqual(reported, expected)
        self.assertIn(f"was built from radio source {reported}", refusal)
        self.assertIn(expected, refusal)

    def test_a_package_records_the_source_that_a_masc_from_the_same_commit_names(self):
        first = self.git("rev-parse", "HEAD")
        package, record = self.first_publication()
        self.assertEqual((record["source"], record["commit"]), (self.name(), first))
        self.assertEqual(record["changed_at"], int(self.git("show", "-s", "--format=%ct", first)))
        self.assertEqual(self.stamp(), f"{record['source']}@{record['changed_at']}")

        # What the package does not ship leaves the package and its name as they were.
        self.commit("addons/radio/README.md", "Describe the radio")
        self.commit("elsewhere.txt", "Change something else")
        self.assert_unchanged_publication(package, record)

        for path in ("addons/radio/worker.py", "addons/protocol.py", "addons/radio/lane.toml",
                     "addons/radio/skills/radio/SKILL.md"):
            with self.subTest(path):
                before = record
                changed = self.commit(path, f"Change {path}")
                _, record = self.publish_preview()
                self.assertNotEqual(record["source"], before["source"])
                self.assertEqual((record["source"], record["commit"]), (self.name(), changed))

    def test_ocaml_decider_changes_update_the_source_id_and_non_shipped_files_do_not(self):
        package, record = self.first_publication()
        initial_ts = record["changed_at"]
        self.assertIsNotNone(initial_ts)

        # Top-level Markdown docs, library unit tests and unrelated OCaml files
        # leave the radio source ID and timestamp untouched.
        for ignored in (
            "addons/radio/README.md",
            "lib/radio_recording/test/test_radio_recording.ml",
            "lib/radio_recording_wire/test/test_radio_recording_wire.ml",
            "bin/masc_radio_heard.ml",
            "lib/radio_web/radio_web.ml",
            "elsewhere.txt",
        ):
            with self.subTest(ignored=ignored):
                self.commit(ignored, f"Change non-shipped {ignored}")
                self.assert_unchanged_publication(package, record)
                self.assertEqual(self.stamp(), f"{record['source']}@{record['changed_at']}")

        # Any bundled OCaml decider source or transitive library edit changes
        # the source ID so a previously published package reads as "older".
        decider_paths = (
            "bin/masc_radio_decide.ml",
            "bin/masc_radio_decide.mli",
            "bin/masc_radio_recording.ml",
            "bin/masc_radio_recording.mli",
            "lib/radio_clock_laws/radio_clock_laws.ml",
            "lib/radio_clock_report/radio_clock_report.ml",
            "lib/radio_clock_wire/radio_clock_wire.ml",
            "lib/radio_recording/radio_recording.ml",
            "lib/radio_recording_laws/radio_recording_laws.ml",
            "lib/radio_recording_wire/radio_recording_wire.ml",
            "lib/radio_source/dune",
            "lib/json_encode/json_encode.ml",
            "bin/dune",
            "lib/radio_data/embed.ml",
            "lib/radio_data/dune",
        )
        step_ts = initial_ts
        for path in decider_paths:
            with self.subTest(path=path):
                prior_package, before = package, record
                step_ts += 1
                self.env = {**self.env, "GIT_COMMITTER_DATE": f"@{step_ts} +0000"}
                changed = self.commit(path, f"Change {path}")
                new_stamp = self.stamp()
                self.assertEqual(readings(prior_package, {MASC_SOURCE: new_stamp})["radio_version"], "older")
                package, record = self.publish_preview()
                self.assertNotEqual(record["source"], before["source"])
                self.assertEqual((record["source"], record["commit"]), (self.name(), changed))
                self.assertEqual(new_stamp, f"{record['source']}@{record['changed_at']}")
                self.assertEqual(readings(package, {MASC_SOURCE: new_stamp})["radio_version"], "same")

    def test_local_diff_order_cannot_invalidate_the_same_build(self):
        self.git("fetch", "-q", "origin")
        stamp = self.stamp()
        flags = ("--decide", self.program("clock", clock_decider.names_line()),
                 "--recording", self.program("recorder", recording_decider.names_line()))
        installed = self.install(*flags)
        before = self.declaration.read_bytes(), self.patch.read_bytes()

        # Only the private publisher checkout prefers the worker before the protocol.
        order = self.base / "review-order"
        order.write_text("addons/radio/worker.py\n", encoding="utf-8")
        self.git("config", "--local", "diff.orderFile", str(order))
        self.assertEqual(self.stamp(), stamp)
        preview = self.install(*flags, "--dry-run")
        self.assertFalse(preview["changed"])
        self.assertEqual(self.install(*flags, "--publish", preview["publish_id"])["manifest_path"],
                         installed["manifest_path"])
        self.upgrade(*flags)
        self.assertEqual((self.declaration.read_bytes(), self.patch.read_bytes()), before)

    def test_non_ascii_excluded_and_tracked_paths_preserve_or_update_source_id(self):
        self.commit("lib/radio_recording/radio_recording.ml", "Seed radio_recording library")
        self.git("fetch", "-q", "origin")

        decide = self.program("masc-radio-decide-unicode", clock_decider.names_line())
        recording = self.program("masc-radio-recording-unicode", recording_decider.names_line())
        initial = self.install("--decide", decide, "--recording", recording)
        live_package = Path(initial["manifest_path"]).parent
        record = json.loads((live_package / RECORD).read_text(encoding="utf-8"))
        initial_stamp = self.stamp()
        self.assertEqual(initial_stamp, f"{record['source']}@{record['changed_at']}")
        self.assertEqual(readings(live_package, {MASC_SOURCE: initial_stamp})["radio_version"], "same")

        step_ts = record["changed_at"]
        # Non-ASCII (and git-quoted) excluded test files and top-level Markdown docs
        # must leave source ID, changed_at, --ocaml cleanliness, and decider
        # publication/upgrade compatibility untouched.
        for excluded in (
            "lib/radio_recording/test/자료.ml",
            "lib/radio_recording/test/하위/자료.ml",
            "addons/radio/안내.md",
            'addons/radio/quote"doc.md',
        ):
            with self.subTest(excluded=excluded):
                target = self.repo / excluded
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_text("# non-ascii excluded\n", encoding="utf-8")
                self.assertEqual(self.stamp(), initial_stamp)
                self.git("add", excluded)
                self.assertEqual(self.stamp(), initial_stamp)
                step_ts += 1
                self.env = {**self.env, "GIT_COMMITTER_DATE": f"@{step_ts} +0000"}
                self.git("commit", "-qm", f"Add excluded {excluded}")
                self.git("push", "-q", "origin", "main")
                self.git("fetch", "-q", "origin")

                after_record = json.loads(
                    subprocess.check_output(
                        ["sh", "scripts/lib/radio-source-id.sh", "."],
                        cwd=self.repo, env=self.env, text=True,
                    )
                )
                self.assertEqual(after_record, record)
                self.assertEqual(self.stamp(), initial_stamp)
                # Existing decider binaries still satisfy both publish and upgrade.
                self.assertFalse(self.install("--dry-run", "--decide", decide, "--recording", recording)["changed"])
                self.assertIn("already", self.upgrade("--decide", decide, "--recording", recording))

        # Editing a committed non-ASCII test file also keeps source ID and changed_at intact,
        # and an active publish with the existing decider binaries still succeeds.
        test_doc = self.repo / "lib/radio_recording/test/자료.ml"
        test_doc.write_text("# edited non-ascii test\n", encoding="utf-8")
        self.assertEqual(self.stamp(), initial_stamp)
        step_ts += 1
        self.env = {**self.env, "GIT_COMMITTER_DATE": f"@{step_ts} +0000"}
        self.git("add", "lib/radio_recording/test/자료.ml")
        self.git("commit", "-qm", "Edit non-ascii test")
        self.git("push", "-q", "origin", "main")
        self.git("fetch", "-q", "origin")
        self.assertEqual(self.stamp(), initial_stamp)
        republish_flags = ("--web-port", "19424", "--decide", decide, "--recording", recording)
        plan = self.install(*republish_flags, "--dry-run")
        self.assertTrue(plan["changed"])
        republished = self.install(*republish_flags, "--publish", plan["publish_id"])
        live_package = Path(republished["manifest_path"]).parent
        self.assertEqual(json.loads((live_package / RECORD).read_text(encoding="utf-8")), record)
        self.assertFalse((live_package / "안내.md").exists())
        self.assertEqual(readings(live_package, {MASC_SOURCE: initial_stamp})["radio_version"], "same")

        # Adding or modifying a tracked non-ASCII source file MUST change source ID,
        # fail closed to None while uncommitted, reject stale deciders, and publish
        # cleanly once deciders are rebuilt for HEAD.
        for tracked, package_rel in (
            ("addons/radio/sub/자료.txt", "sub/자료.txt"),
            ("addons/radio/sub/안내.md", "sub/안내.md"),
            ("lib/radio_recording/자료.ml", None),
        ):
            for phase, body in (("add", "v1\n"), ("modify", "v2\n")):
                with self.subTest(tracked=tracked, phase=phase):
                    before_record = record
                    target = self.repo / tracked
                    target.parent.mkdir(parents=True, exist_ok=True)
                    target.write_text(body, encoding="utf-8")
                    self.assertEqual(self.raw_ocaml(), "let stamp : string option = None\n")
                    self.git("add", tracked)
                    self.assertEqual(self.raw_ocaml(), "let stamp : string option = None\n")
                    step_ts += 1
                    self.env = {**self.env, "GIT_COMMITTER_DATE": f"@{step_ts} +0000"}
                    self.git("commit", "-qm", f"{phase} tracked {tracked}")
                    self.git("push", "-q", "origin", "main")
                    self.git("fetch", "-q", "origin")
                    changed = self.git("rev-parse", "HEAD")

                    new_record = json.loads(
                        subprocess.check_output(
                            ["sh", "scripts/lib/radio-source-id.sh", "."],
                            cwd=self.repo, env=self.env, text=True,
                        )
                    )
                    self.assertNotEqual(new_record["source"], before_record["source"])
                    self.assertEqual(new_record["commit"], changed)
                    self.assertEqual(new_record["changed_at"], step_ts)
                    new_stamp = self.stamp()
                    self.assertEqual(new_stamp, f"{new_record['source']}@{step_ts}")
                    installed = self.installed_state()
                    refusal = self.upgrade("--decide", decide, "--recording", recording, refused=True)
                    self.assert_source_conflict(refusal, before_record["source"], new_record["source"])
                    self.assertEqual(self.installed_state(), installed)

                    decide = self.program(f"masc-radio-decide-{step_ts}", clock_decider.names_line())
                    recording = self.program(f"masc-radio-recording-{step_ts}", recording_decider.names_line())
                    self.assertIn("Published", self.upgrade("--decide", decide, "--recording", recording))
                    live_package = Path(tomllib.loads(self.declaration.read_text(encoding="utf-8"))["manifest_path"]).parent
                    record = json.loads((live_package / RECORD).read_text(encoding="utf-8"))
                    self.assertEqual(record, new_record)
                    if package_rel is not None:
                        self.assertEqual((live_package / package_rel).read_text(encoding="utf-8"), body)
                    self.assertEqual(readings(live_package, {MASC_SOURCE: new_stamp})["radio_version"], "same")

        # Toggling core.quotePath must never change the canonical source ID for non-ASCII tracked files.
        expected_source = record["source"]
        for quote_path in ("false", "true"):
            self.git("config", "core.quotePath", quote_path)
            self.assertEqual(self.name(), expected_source)

        # Global git pathspec env vars must not break --literal-pathspecs staging checks
        # or radio-source-id.sh's exclude pathspecs.
        for pathspec_var in (
            "GIT_GLOB_PATHSPECS",
            "GIT_NOGLOB_PATHSPECS",
            "GIT_ICASE_PATHSPECS",
            "GIT_LITERAL_PATHSPECS",
        ):
            with self.subTest(pathspec_var=pathspec_var):
                saved_env = self.env
                self.env = {**saved_env, pathspec_var: "1"}
                try:
                    self.assertEqual(self.name(), expected_source)
                    self.assertFalse(
                        self.install(
                            "--web-port", "19424", "--decide", decide, "--recording", recording, "--dry-run"
                        )["changed"]
                    )
                finally:
                    self.env = saved_env

    def test_publishing_with_an_older_compatible_decider_never_reports_same(self):
        old_decide = self.program("masc-radio-decide-old", clock_decider.names_line())
        old_recording = self.program("masc-radio-recording-old", recording_decider.names_line())
        initial_flags = ("--decide", old_decide, "--recording", old_recording)
        initial = self.install(*initial_flags)
        initial_package = Path(initial["manifest_path"]).parent
        initial_record = json.loads((initial_package / RECORD).read_text())
        self.assertEqual(readings(initial_package, {MASC_SOURCE: self.stamp()})["radio_version"], "same")

        # Advance the OCaml decider source without changing wire keys.
        step_ts = initial_record["changed_at"] + 1
        self.env = {**self.env, "GIT_COMMITTER_DATE": f"@{step_ts} +0000"}
        self.commit("bin/masc_radio_decide.ml", "Update clock decider logic")
        new_stamp = self.stamp()
        self.assertEqual(readings(initial_package, {MASC_SOURCE: new_stamp})["radio_version"], "older")

        # Staging the older compatible decide binary (or a legacy binary without --source-id)
        # from the newer checkout must be refused rather than stamping HEAD's source ID.
        fresh_recording = self.program("masc-radio-recording-new", recording_decider.names_line())
        legacy_decide = self.program("masc-radio-decide-legacy", clock_decider.names_line(), source_id="")
        for label, bad_decide in (("older binary", old_decide), ("legacy binary", legacy_decide)):
            with self.subTest(case=label):
                for mode in (["--dry-run"], []):
                    self.refusal("--decide", bad_decide, "--recording", fresh_recording, *mode)
                self.upgrade("--decide", bad_decide, "--recording", fresh_recording, refused=True)
                live_package = Path(tomllib.loads(self.declaration.read_text())["manifest_path"]).parent
                self.assertEqual(live_package, initial_package)
                self.assertEqual(readings(live_package, {MASC_SOURCE: new_stamp})["radio_version"], "older")

        # Same check when passing the older compatible recording binary alongside a fresh decide binary.
        fresh_decide = self.program("masc-radio-decide-new", clock_decider.names_line())
        legacy_recording = self.program("masc-radio-recording-legacy", recording_decider.names_line(), source_id="")
        for label, bad_recording in (("older recording", old_recording), ("legacy recording", legacy_recording)):
            with self.subTest(case=label):
                for mode in (["--dry-run"], []):
                    self.refusal("--decide", fresh_decide, "--recording", bad_recording, *mode)
                self.upgrade("--decide", fresh_decide, "--recording", bad_recording, refused=True)
                live_package = Path(tomllib.loads(self.declaration.read_text())["manifest_path"]).parent
                self.assertEqual(live_package, initial_package)
                self.assertEqual(readings(live_package, {MASC_SOURCE: new_stamp})["radio_version"], "older")

        # Rebuilding both deciders from HEAD succeeds and reports "same".
        self.assertIn("Published", self.upgrade("--decide", fresh_decide, "--recording", fresh_recording))
        upgraded_package = Path(tomllib.loads(self.declaration.read_text())["manifest_path"]).parent
        self.assertNotEqual(upgraded_package, initial_package)
        self.assertEqual(readings(upgraded_package, {MASC_SOURCE: new_stamp})["radio_version"], "same")

    def test_committed_build_input_change_refuses_old_decider_publish_and_upgrade(self):
        # Seed the decider Dune/codegen build inputs, publish cleanly, and fetch
        # origin so upgrade sees refs/remotes/origin/main.
        for path in ("bin/dune", "lib/radio_data/embed.ml"):
            self.commit(path, f"Seed {path}")
        self.git("fetch", "-q", "origin")

        old_decide = self.program("masc-radio-decide-v1", clock_decider.names_line())
        old_recording = self.program("masc-radio-recording-v1", recording_decider.names_line())
        initial = self.install("--decide", old_decide, "--recording", old_recording)
        live_package = Path(initial["manifest_path"]).parent
        record = json.loads((live_package / RECORD).read_text())
        self.assertEqual(readings(live_package, {MASC_SOURCE: self.stamp()})["radio_version"], "same")

        step_ts = record["changed_at"]
        for index, build_input in enumerate(("lib/radio_data/embed.ml", "bin/dune"), start=2):
            with self.subTest(build_input=build_input):
                prior_package, prior_record = live_package, record
                installed = self.installed_state()
                step_ts += 1
                self.env = {**self.env, "GIT_COMMITTER_DATE": f"@{step_ts} +0000"}
                changed = self.commit(build_input, f"Update {build_input}")
                self.git("fetch", "-q", "origin")

                new_record = json.loads(
                    subprocess.check_output(
                        ["sh", "scripts/lib/radio-source-id.sh", "."],
                        cwd=self.repo, env=self.env, text=True,
                    )
                )
                new_source = new_record["source"]
                self.assertNotEqual(new_source, prior_record["source"])
                self.assertEqual(new_record["commit"], changed)
                self.assertEqual(new_record["changed_at"], step_ts)
                new_stamp = self.stamp()
                self.assertEqual(new_stamp, f"{new_source}@{step_ts}")
                self.assertEqual(readings(prior_package, {MASC_SOURCE: new_stamp})["radio_version"], "older")

                fresh_decide = self.program(f"masc-radio-decide-v{index}", clock_decider.names_line())
                fresh_recording = self.program(f"masc-radio-recording-v{index}", recording_decider.names_line())

                for label, decide_bin, recording_bin in (
                    ("old decide", old_decide, fresh_recording),
                    ("old recording", fresh_decide, old_recording),
                ):
                    with self.subTest(stale=label):
                        for mode in (["--dry-run"], []):
                            refused = self.refusal("--decide", decide_bin, "--recording", recording_bin, *mode)
                            self.assert_source_conflict(refused, prior_record["source"], new_source)
                            self.assertEqual(self.installed_state(), installed)
                        upgrade_err = self.upgrade("--decide", decide_bin, "--recording", recording_bin, refused=True)
                        self.assert_source_conflict(upgrade_err, prior_record["source"], new_source)
                        self.assertEqual(self.installed_state(), installed)
                        current_pkg = Path(tomllib.loads(self.declaration.read_text())["manifest_path"]).parent
                        self.assertEqual(current_pkg, prior_package)
                        self.assertEqual(readings(current_pkg, {MASC_SOURCE: new_stamp})["radio_version"], "older")

                # Upgrading with binaries rebuilt from the new commit succeeds and reports "same".
                self.assertIn("Published", self.upgrade("--decide", fresh_decide, "--recording", fresh_recording))
                live_package = Path(tomllib.loads(self.declaration.read_text())["manifest_path"]).parent
                self.assertNotEqual(live_package, prior_package)
                record = json.loads((live_package / RECORD).read_text())
                self.assertEqual(record, new_record)
                self.assertEqual(readings(live_package, {MASC_SOURCE: new_stamp})["radio_version"], "same")
                old_decide, old_recording = fresh_decide, fresh_recording

    def test_dirty_decider_working_tree_emits_none_and_publisher_refuses_it(self):
        # Seed OCaml decider sources and build rules in the fixture checkout.
        for path in (
            "bin/masc_radio_decide.ml",
            "bin/masc_radio_recording.ml",
            "bin/dune",
            "lib/radio_clock_wire/radio_clock_wire.ml",
            "lib/radio_recording/test/test_radio_recording.ml",
            "lib/radio_data/embed.ml",
            "elsewhere.txt",
        ):
            self.commit(path, f"Add {path}")
        clean_stamp = self.stamp()

        # Excluded docs, library test subtrees, and unrelated paths leave the stamp intact.
        excluded_files = (
            ("addons/radio/README.md", True),
            ("addons/radio/UNTRACKED.md", False),
            ("lib/radio_recording/test/test_radio_recording.ml", True),
            ("lib/radio_recording/test/untracked_test.ml", False),
            ("elsewhere.txt", True),
        )
        for rel, tracked in excluded_files:
            target = self.repo / rel
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_text((target.read_text() if target.exists() else "") + "\n# local note\n")
        self.assertEqual(self.stamp(), clean_stamp)
        for rel, tracked in excluded_files:
            if tracked:
                self.git("checkout", "HEAD", "--", rel)
            else:
                (self.repo / rel).unlink()

        # Any unstaged, staged, or untracked change to a shipped radio input or
        # decider build rule must make --ocaml fail closed to None.
        dirty_cases = (
            ("unstaged decider", "bin/masc_radio_decide.ml", False, True),
            ("staged decider", "bin/masc_radio_decide.ml", True, True),
            ("unstaged library", "lib/radio_clock_wire/radio_clock_wire.ml", False, True),
            ("untracked library ml", "lib/radio_clock_wire/uncommitted_extra.ml", False, False),
            ("unstaged radio worker", "addons/radio/worker.py", False, True),
            ("unstaged bin/dune", "bin/dune", False, True),
            ("unstaged data generator", "lib/radio_data/embed.ml", False, True),
        )
        for label, rel, stage, tracked in dirty_cases:
            with self.subTest(case=label):
                target = self.repo / rel
                target.write_text((target.read_text() if target.exists() else "") + "\n(* dirty *)\n")
                if stage:
                    self.git("add", rel)
                self.assertEqual(self.raw_ocaml(), "let stamp : string option = None\n")
                if stage:
                    self.git("reset", "-q", "HEAD", "--", rel)
                if tracked:
                    self.git("checkout", "HEAD", "--", rel)
                else:
                    target.unlink()
                self.assertEqual(self.stamp(), clean_stamp)

        # Simulate publishing from a clean checkout with a decider binary compiled
        # while a decider file was dirty: its generated stamp is None so --source-id
        # exits 1, and the publisher refuses to publish or upgrade with it.
        initial_decide = self.program("masc-radio-decide-clean", clock_decider.names_line())
        initial_recording = self.program("masc-radio-recording-clean", recording_decider.names_line())
        initial = self.install("--decide", initial_decide, "--recording", initial_recording)
        initial_package = Path(initial["manifest_path"]).parent
        initial_record = json.loads((initial_package / RECORD).read_text())

        # Advance HEAD so the installed package is older than the new checkout.
        self.env = {**self.env, "GIT_COMMITTER_DATE": f"@{initial_record['changed_at'] + 1} +0000"}
        self.commit("bin/masc_radio_decide.ml", "Commit new decider")
        new_stamp = self.stamp()
        self.assertEqual(readings(initial_package, {MASC_SOURCE: new_stamp})["radio_version"], "older")

        # Dirty the decider source to observe the exact None stamp Dune embeds.
        decider_src = self.repo / "bin/masc_radio_decide.ml"
        decider_src.write_text(decider_src.read_text() + "\n(* uncommitted tweak *)\n")
        self.assertEqual(self.raw_ocaml(), "let stamp : string option = None\n")
        dirty_decide = self.program("masc-radio-decide-dirty", clock_decider.names_line(), source_id="")
        self.git("checkout", "HEAD", "--", "bin/masc_radio_decide.ml")
        fresh_recording = self.program("masc-radio-recording-new", recording_decider.names_line())

        for mode in (["--dry-run"], []):
            refused = self.refusal("--decide", dirty_decide, "--recording", fresh_recording, *mode)
            self.assertIn("does not report a valid radio source ID", refused)
        self.assertIn(
            "does not report a valid radio source ID",
            self.upgrade("--decide", dirty_decide, "--recording", fresh_recording, refused=True),
        )
        live_package = Path(tomllib.loads(self.declaration.read_text())["manifest_path"]).parent
        self.assertEqual(live_package, initial_package)
        self.assertEqual(readings(live_package, {MASC_SOURCE: new_stamp})["radio_version"], "older")

    def test_publication_checks_the_entry_point_and_uses_the_committed_source_helper(self):
        self.install()
        installed = self.installed_state()
        self.commit("addons/radio/worker.py", "Prepare a station upgrade")
        self.git("fetch", "-q", "origin")
        marker = self.base / "uncommitted helper ran"
        for rel in ("scripts/install-radio", "scripts/lib/radio-source-id.sh"):
            with self.subTest(path=rel):
                path = self.repo / rel
                original = path.read_bytes()
                try:
                    if rel == "scripts/lib/radio-source-id.sh":
                        probe = f"#!/bin/sh\nprintf x > {shlex.quote(str(marker))}\n"
                        path.write_bytes(probe.encode() + original)
                    else:
                        path.write_bytes(original + b"\n# local entry point edit\n")
                    preview = self.install("--dry-run")
                    self.assertTrue(preview["changed"])
                    self.assertIn(rel, self.refusal("--publish", preview["publish_id"]))
                    self.assertEqual(self.installed_state(), installed)
                    self.assertIn(rel, self.upgrade(refused=True))
                    self.assertEqual(self.installed_state(), installed)
                    self.assertFalse(marker.exists())
                finally:
                    path.write_bytes(original)
        self.assertIn("Published", self.upgrade())
        package = Path(tomllib.loads(self.declaration.read_text())["manifest_path"]).parent
        self.assertEqual(json.loads((package / RECORD).read_text())["source"], self.name())

    def test_staged_file_or_head_mismatch_fails_closed_and_keeps_live_installation_and_patch(self):
        self.git("fetch", "-q", "origin")
        decide = self.program("masc-radio-decide-clean", clock_decider.names_line())
        recording = self.program("masc-radio-recording-clean", recording_decider.names_line())
        initial = self.install("--decide", decide, "--recording", recording)
        initial_package = Path(initial["manifest_path"]).parent
        # Customize the live patch so we verify it is preserved untouched on every refusal.
        self.patch.write_text(self.patch.read_text(encoding="utf-8") + "\n# operator custom cable\n", encoding="utf-8")
        installed = self.installed_state()
        clean_stamp = self.stamp()
        self.assertEqual(readings(initial_package, {MASC_SOURCE: clean_stamp})["radio_version"], "same")

        def assert_live_preserved() -> None:
            self.assertEqual(self.installed_state(), installed)
            live_pkg = Path(tomllib.loads(self.declaration.read_text())["manifest_path"]).parent
            self.assertEqual(live_pkg, initial_package)

        # Uncommitted edits to staged package files (worker, protocol, lane.toml)
        # must never publish or upgrade with HEAD's source ID, and must preserve
        # the live declaration and patch.
        for rel in ("addons/radio/worker.py", "addons/protocol.py", "addons/radio/lane.toml"):
            with self.subTest(dirty_file=rel):
                target = self.repo / rel
                original_bytes = target.read_bytes()
                try:
                    target.write_bytes(original_bytes + b"\n# uncommitted edit\n")
                    preview = self.install("--dry-run", "--decide", decide, "--recording", recording)
                    self.assertTrue(preview["changed"])
                    refused = self.refusal(
                        "--decide", decide, "--recording", recording, "--publish", preview["publish_id"],
                    )
                    self.assertIn(rel, refused)
                    assert_live_preserved()
                    upgrade_err = self.upgrade("--decide", decide, "--recording", recording, refused=True)
                    self.assertIn(rel, upgrade_err)
                    assert_live_preserved()
                finally:
                    target.write_bytes(original_bytes)

        # The checkout is clean. Only the copy inside the package changes
        # during its greeting, after the publisher collected the files.
        original_worker = (self.repo / "addons/radio/worker.py").read_bytes()
        editing = Path(self.program("edit-staged-worker", clock_decider.names_line()))
        with editing.open("a", encoding="utf-8") as stream:
            stream.write("printf '\\n# changed during staging\\n' >> ./worker.py\n")
        flags = ("--decide", str(editing), "--recording", recording)
        preview = self.install(*flags, "--dry-run")
        self.assertIn("addons/radio/worker.py", self.refusal(*flags, "--publish", preview["publish_id"]))
        self.assertIn("addons/radio/worker.py", self.upgrade(*flags, refused=True))
        self.assertEqual((self.repo / "addons/radio/worker.py").read_bytes(), original_worker)
        assert_live_preserved()

        # A checkout move must not mix one commit's record with the
        # program, package or release decision of a second commit.
        first_head = self.git("rev-parse", "HEAD")
        second_head = self.commit("addons/radio/worker.py", "Advance main during staging")
        self.git("switch", "-q", "--detach", first_head)
        moving_decide = Path(self.program("masc-radio-decide-move", clock_decider.names_line()))
        # Move HEAD onto main during the decider greeting, after the
        # publisher pinned first_head and before it admits the package.
        with moving_decide.open("a", encoding="utf-8") as stream:
            stream.write(f"git -C {shlex.quote(str(self.repo))} switch -q main\n")
        # Preview on first_head, then let the program move to second_head.
        clean_decide = self.program("masc-radio-decide-first", clock_decider.names_line())
        plan = self.install("--dry-run", "--web-port", "19424", "--decide", clean_decide, "--recording", recording)
        moved_err = self.refusal(
            "--web-port", "19424", "--decide", str(moving_decide), "--recording", recording,
            "--publish", plan["publish_id"],
        )
        self.assertIn("HEAD changed during staging", moved_err)
        self.assertEqual(self.git("rev-parse", "HEAD"), second_head)
        assert_live_preserved()

    def test_an_unrelated_release_commit_cannot_reverse_the_order(self) -> None:
        split = self.git("rev-parse", "HEAD")
        initial = int(self.git("show", "-s", "--format=%ct", split))
        self.env = {**self.env, "GIT_COMMITTER_DATE": f"@{initial + 1} +0000"}
        self.commit("addons/radio/worker.py", "Update the radio on main")
        package, _ = self.first_publication()
        self.git("switch", "-qc", "release", split)
        self.env = {**self.env, "GIT_COMMITTER_DATE": f"@{initial + 2} +0000"}
        self.git("commit", "--allow-empty", "-qm", "Bump the release version")
        self.assertGreater(int(self.git("show", "-s", "--format=%ct")), initial + 1)
        found = readings(package, {MASC_SOURCE: self.stamp()})
        self.assertEqual(found["radio_version"], "newer")

    def test_a_shallow_publisher_names_the_change_only_when_it_holds_it(self):
        self.commit("elsewhere.txt", "Change something else first")
        changed = self.commit("addons/radio/worker.py", "Change the radio")
        for number in range(2):
            self.commit("elsewhere.txt", f"Change something else {number}")
        # Four commits reach the one before the change. Two end after it.
        full, command, name = self.repo, self.command, self.name()
        _, *options = command
        for depth, commit in ((4, changed), (2, None)):
            with self.subTest(depth):
                self.repo = self.base / f"depth-{depth}"
                subprocess.run(["git", "clone", "-q", "--depth", str(depth), (self.base / "remote.git").as_uri(),
                                str(self.repo)], check=True, env=self.env)
                self.command = [str(self.repo / "scripts/install-radio"), *options]
                self.assertEqual(self.git("rev-parse", "--is-shallow-repository"), "true")
                package, record = self.publish_preview()
                self.assertEqual((record["source"], record["commit"]), (name, commit))
                self.assertEqual(record["changed_at"] is None, commit is None)
                stamp = self.stamp()
                self.assertEqual(stamp, f"{name}@{record['changed_at'] if commit else 'unknown'}")
                self.assertEqual(readings(package, {MASC_SOURCE: stamp})["radio_version"], "same")
        self.repo, self.command = full, command

    def test_no_checkout_names_no_source(self):
        script = str(self.repo / "scripts/lib/radio-source-id.sh")
        env = {**self.env, "GIT_CEILING_DIRECTORIES": str(self.base)}
        generated = subprocess.check_output(["sh", script, "--ocaml"], cwd=self.workspace, env=env, text=True)
        self.assertEqual(generated, "let stamp : string option = None\n")
        asked = subprocess.run(["sh", script, "."], cwd=self.workspace, env=env, capture_output=True, text=True)
        self.assertNotEqual(asked.returncode, 0)
        self.assertEqual(asked.stdout, "")

        # A full copy without Git metadata cannot publish a preview. Call
        # the worker directly to separate its checkout check from the shell.
        unpacked = self.base / "station sources"
        shutil.copytree(self.repo, unpacked, ignore=shutil.ignore_patterns(".git"))
        _, *options = self.command
        for checkout in ([], ["--checkout", str(unpacked)]):
            with self.subTest(checkout=checkout):
                result = subprocess.run(
                    [self.installer, "radio-install", *checkout, *options, "--dry-run"],
                    cwd=self.workspace, env=env, capture_output=True, text=True,
                )
                if checkout:
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn(str(unpacked), result.stderr)
                else:
                    self.assertEqual(result.returncode, 2)
                    self.assertIn("--checkout", result.stderr)
                self.assertEqual(result.stdout, "")
                self.assertFalse(self.declaration.exists())
                self.assertFalse(self.patch.exists())


if __name__ == "__main__":
    unittest.main()
