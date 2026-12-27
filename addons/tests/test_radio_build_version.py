"""The station's card says whether its radio is the one this MASC was built with."""
from __future__ import annotations

import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path[:0] = [str(ROOT / "addons/radio"), str(ROOT / "addons/tests")]
from build_version import MASC_SOURCE, RECORD, readings  # noqa: E402
import test_radio_publication as publication  # noqa: E402

SOURCE, OTHER = "a" * 40, "b" * 40
COMMIT = "0123456789abcdef0123456789abcdef01234567"
CHANGED = 1797210000


class ReadingTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.package = Path(temp.name)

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
            with self.subTest(changes=changes), self.assertLogs("radio.build_version", "WARNING"):
                self.record(**changes)
                for source in (SOURCE, OTHER):
                    self.assertEqual(readings(self.package, {MASC_SOURCE: f"{source}@{CHANGED}"}),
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
            with self.assertLogs("radio.build_version", "WARNING"):
                self.assertEqual(readings(self.package, {MASC_SOURCE: f"{SOURCE}@1"}), {"radio_version": "unknown"})


class PublishedRecordTests(unittest.TestCase):
    """Use the publisher's own fixture: a private repository, its remote and a workspace."""
    git, install = publication.PublishTests.git, publication.PublishTests.install

    def setUp(self):
        publication.PublishTests.setUp(self)

    def name(self) -> str:
        record = subprocess.check_output(["sh", "scripts/lib/radio-source-id.sh", "."],
                                         cwd=self.repo, env=self.env, text=True)
        return json.loads(record)["source"]

    def stamp(self) -> str:
        # Dune runs the generator below the repository root.
        build = self.repo / "_build/default/lib"
        build.mkdir(parents=True, exist_ok=True)
        script = self.repo / "scripts/lib/radio-source-id.sh"
        generated = subprocess.check_output(["sh", script, "--ocaml"], cwd=build, env=self.env, text=True)
        match = re.fullmatch(r'let stamp : string option = Some "([^"]+)"\n', generated)
        if match is None:
            self.fail(generated)
        return match[1]

    def commit(self, path: str, message: str) -> str:
        file = self.repo / path
        file.write_text((file.read_text() if file.exists() else "") + "\n# changed\n")
        self.git("add", path)
        self.git("commit", "-qm", message)
        self.git("push", "-q", "origin", "main")
        return self.git("rev-parse", "HEAD")

    def published(self) -> tuple[Path, dict]:
        plan = self.install("--dry-run")
        package = Path(self.install("--publish", plan["publish_id"])["manifest_path"]).parent
        return package, json.loads((package / RECORD).read_text())

    def test_a_package_records_the_source_that_a_masc_from_the_same_commit_names(self):
        first = self.git("rev-parse", "HEAD")
        package, record = self.published()
        self.assertEqual((record["source"], record["commit"]), (self.name(), first))
        self.assertEqual(record["changed_at"], int(self.git("show", "-s", "--format=%ct", first)))
        self.assertEqual(self.stamp(), f"{record['source']}@{record['changed_at']}")

        # What the package does not ship leaves the package and its name as they were.
        self.commit("addons/radio/README.md", "Describe the radio")
        self.commit("elsewhere.txt", "Change something else")
        self.assertEqual(self.published(), (package, record))

        for path in ("addons/radio/worker.py", "addons/protocol.py", "addons/radio/lane.toml",
                     "addons/radio/skills/radio/SKILL.md"):
            with self.subTest(path):
                before = record
                changed = self.commit(path, f"Change {path}")
                _, record = self.published()
                self.assertNotEqual(record["source"], before["source"])
                self.assertEqual((record["source"], record["commit"]), (self.name(), changed))

    def test_an_unrelated_release_commit_cannot_reverse_the_order(self) -> None:
        split = self.git("rev-parse", "HEAD")
        initial = int(self.git("show", "-s", "--format=%ct", split))
        self.env = {**self.env, "GIT_COMMITTER_DATE": f"@{initial + 1} +0000"}
        self.commit("addons/radio/worker.py", "Update the radio on main")
        package, _ = self.published()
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
        full, name = self.repo, self.name()
        for depth, commit in ((4, changed), (2, None)):
            with self.subTest(depth):
                self.repo = self.base / f"depth-{depth}"
                subprocess.run(["git", "clone", "-q", "--depth", str(depth), (self.base / "remote.git").as_uri(),
                                str(self.repo)], check=True, env=self.env)
                self.command[2] = str(self.repo / "scripts/install-radio.py")
                self.assertEqual(self.git("rev-parse", "--is-shallow-repository"), "true")
                package, record = self.published()
                self.assertEqual((record["source"], record["commit"]), (name, commit))
                self.assertEqual(record["changed_at"] is None, commit is None)
                stamp = self.stamp()
                self.assertEqual(stamp, f"{name}@{record['changed_at'] if commit else 'unknown'}")
                self.assertEqual(readings(package, {MASC_SOURCE: stamp})["radio_version"], "same")
        self.repo = full

    def test_no_checkout_names_no_source(self):
        script = str(self.repo / "scripts/lib/radio-source-id.sh")
        env = {**self.env, "GIT_CEILING_DIRECTORIES": str(self.base)}
        generated = subprocess.check_output(["sh", script, "--ocaml"], cwd=self.workspace, env=env, text=True)
        self.assertEqual(generated, "let stamp : string option = None\n")
        asked = subprocess.run(["sh", script, "."], cwd=self.workspace, env=env, capture_output=True, text=True)
        self.assertNotEqual(asked.returncode, 0)
        self.assertEqual(asked.stdout, "")


if __name__ == "__main__":
    unittest.main()
