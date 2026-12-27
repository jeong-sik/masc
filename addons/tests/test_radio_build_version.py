"""The station's card says whether its radio is the one this MASC was built with."""
from __future__ import annotations

import importlib.util
import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys
import tempfile
import tomllib
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path[:0] = [str(ROOT / "addons/radio"), str(ROOT / "addons/tests")]
from build_version import MASC_SOURCE, OBJECT_ID, RECORD, readings  # noqa: E402
import clock_model  # noqa: E402
import recording_decider  # noqa: E402
import test_radio_publication as publication  # noqa: E402

DECIDER_TARGETS = ("bin/masc_radio_decide.exe", "bin/masc_radio_recording.exe")


def _load_dune_deps():
    helper = ROOT / "scripts/ci/dune_deps.py"
    module_name = "_test_radio_build_version_dune_deps"
    spec = importlib.util.spec_from_file_location(module_name, helper)
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    sys.modules[module_name] = module
    spec.loader.exec_module(module)
    return module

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

    def build_stamp(self) -> str | None:
        # Dune runs the generator below the repository root.
        build = self.repo / "_build/default/lib/radio_source"
        build.mkdir(parents=True, exist_ok=True)
        script = self.repo / "scripts/lib/radio-source-id.sh"
        generated = subprocess.check_output(["sh", script, "--ocaml"], cwd=build, env=self.env, text=True)
        if generated == "let stamp : string option = None\n":
            return None
        match = re.fullmatch(r'let stamp : string option = Some "([^"]+)"\n', generated)
        if match is None:
            self.fail(generated)
        return match[1]

    def stamp(self) -> str:
        stamp = self.build_stamp()
        if stamp is None:
            self.fail("A clean checkout must identify its radio source")
        return stamp

    def commit(self, path: str, message: str) -> str:
        file = self.repo / path
        file.parent.mkdir(parents=True, exist_ok=True)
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

    def test_ocaml_decider_changes_update_the_source_id_and_non_shipped_files_do_not(self):
        package, record = self.published()
        initial_ts = record["changed_at"]
        self.assertIsNotNone(initial_ts)

        # Top-level Markdown docs, library unit tests and unrelated OCaml files
        # leave the radio source ID and timestamp untouched.
        for ignored in (
            "addons/radio/README.md",
            "addons/radio/안내.md",
            "lib/radio_recording/test/test_radio_recording.ml",
            "lib/radio_recording/test/자료.ml",
            "lib/radio_recording_wire/test/test_radio_recording_wire.ml",
            "bin/masc_radio_heard.ml",
            "lib/radio_web/radio_web.ml",
            "elsewhere.txt",
        ):
            with self.subTest(ignored=ignored):
                self.commit(ignored, f"Change non-shipped {ignored}")
                self.assertEqual(self.published(), (package, record))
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
                package, record = self.published()
                self.assertNotEqual(record["source"], before["source"])
                self.assertEqual((record["source"], record["commit"]), (self.name(), changed))
                self.assertEqual(new_stamp, f"{record['source']}@{record['changed_at']}")
                self.assertEqual(readings(package, {MASC_SOURCE: new_stamp})["radio_version"], "same")

    def test_a_committed_build_rule_invalidates_a_compatible_program(self):
        for rule in ("bin/dune", "scripts/embed-setup.py"):
            self.commit(rule, f"Add {rule}")
        program = self.program("clock", clock_model.names_line())
        self.install("--decide", program)
        for rule in ("bin/dune", "scripts/embed-setup.py"):
            with self.subTest(rule=rule):
                previous = self.declaration.read_bytes(), self.patch.read_bytes()
                manifest = Path(tomllib.loads(previous[0].decode())["manifest_path"])
                old = json.loads((manifest.parent / RECORD).read_text())
                self.env["GIT_COMMITTER_DATE"] = f"@{old['changed_at'] + 1} +0000"
                change = self.commit(rule, f"Change only {rule}")
                # The publication lock may recheck a previously chosen commit.
                # Both its source and its last-change date must stay pinned.
                pinned = subprocess.check_output(
                    ["sh", "scripts/lib/radio-source-id.sh", ".", old["commit"]],
                    cwd=self.repo, env=self.env, text=True,
                )
                self.assertEqual(json.loads(pinned), old)
                current = self.stamp()
                self.assertEqual(readings(manifest.parent, {MASC_SOURCE: current})["radio_version"], "older")
                self.assertIn("was built from radio source", self.refusal("--decide", program))
                self.assertIn("was built from radio source", self.upgrade("--decide", program, refused=True))
                self.assertEqual((self.declaration.read_bytes(), self.patch.read_bytes()), previous)
                program = self.program("clock", clock_model.names_line())
                self.assertIn("Published", self.upgrade("--decide", program))
                active = Path(tomllib.loads(self.declaration.read_text())["manifest_path"]).parent
                self.assertEqual(json.loads((active / RECORD).read_text())["commit"], change)
                self.assertEqual(readings(active, {MASC_SOURCE: current})["radio_version"], "same")

    def test_publishing_with_an_older_compatible_decider_never_reports_same(self):
        old_decide = self.program("masc-radio-decide-old", clock_model.names_line())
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
        legacy_decide = self.program("masc-radio-decide-legacy", clock_model.names_line(), source_id="")
        for label, bad_decide in (("older binary", old_decide), ("legacy binary", legacy_decide)):
            with self.subTest(case=label):
                for mode in (["--dry-run"], []):
                    self.refusal("--decide", bad_decide, "--recording", fresh_recording, *mode)
                self.upgrade("--decide", bad_decide, "--recording", fresh_recording, refused=True)
                live_package = Path(tomllib.loads(self.declaration.read_text())["manifest_path"]).parent
                self.assertEqual(live_package, initial_package)
                self.assertEqual(readings(live_package, {MASC_SOURCE: new_stamp})["radio_version"], "older")

        # Same check when passing the older compatible recording binary alongside a fresh decide binary.
        fresh_decide = self.program("masc-radio-decide-new", clock_model.names_line())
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

    def test_dirty_decider_working_tree_emits_none_and_publisher_refuses_it(self):
        # Seed OCaml decider sources and build rules in the fixture checkout.
        for path in (
            "bin/masc_radio_decide.ml",
            "bin/masc_radio_recording.ml",
            "bin/dune",
            "lib/radio_clock_wire/radio_clock_wire.ml",
            "lib/radio_recording/test/test_radio_recording.ml",
            "scripts/embed-setup.py",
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
            ("unstaged embed-setup.py", "scripts/embed-setup.py", False, True),
        )
        for label, rel, stage, tracked in dirty_cases:
            with self.subTest(case=label):
                target = self.repo / rel
                target.write_text((target.read_text() if target.exists() else "") + "\n(* dirty *)\n")
                if stage:
                    self.git("add", rel)
                    self.git("restore", "--source=HEAD", "--worktree", "--", rel)
                self.assertIsNone(self.build_stamp())
                if stage:
                    self.git("reset", "-q", "HEAD", "--", rel)
                if tracked:
                    self.git("checkout", "HEAD", "--", rel)
                else:
                    target.unlink()
                self.assertEqual(self.stamp(), clean_stamp)

        # Simulate publishing from a clean checkout with a decider binary compiled
        # while a decider file was dirty: its generated stamp is None so --source-id
        # exits 1, and install-radio.py refuses to publish or upgrade with it.
        initial_decide = self.program("masc-radio-decide-clean", clock_model.names_line())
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
        built = self.build_stamp()
        dirty_decide = self.program("masc-radio-decide-dirty", clock_model.names_line(), source_id=built or "")
        self.git("checkout", "HEAD", "--", "bin/masc_radio_decide.ml")
        fresh_recording = self.program("masc-radio-recording-new", recording_decider.names_line())
        previous = self.declaration.read_bytes(), self.patch.read_bytes()

        for mode in (["--dry-run"], []):
            refused = self.refusal("--decide", dirty_decide, "--recording", fresh_recording, *mode)
            self.assertIn("does not report a valid radio source ID", refused)
        self.assertIn(
            "does not report a valid radio source ID",
            self.upgrade("--decide", dirty_decide, "--recording", fresh_recording, refused=True),
        )
        self.assertEqual((self.declaration.read_bytes(), self.patch.read_bytes()), previous)
        live_package = Path(tomllib.loads(self.declaration.read_text())["manifest_path"]).parent
        self.assertEqual(live_package, initial_package)
        self.assertEqual(readings(live_package, {MASC_SOURCE: new_stamp})["radio_version"], "older")

    def test_staged_file_or_head_mismatch_fails_closed_and_keeps_live_installation_and_patch(self):
        self.git("fetch", "-q", "origin")
        decide = self.program("masc-radio-decide-clean", clock_model.names_line())
        recording = self.program("masc-radio-recording-clean", recording_decider.names_line())
        initial = self.install("--decide", decide, "--recording", recording)
        initial_package = Path(initial["manifest_path"]).parent
        # Customize the live patch so we verify it is preserved untouched on every refusal.
        self.patch.write_text(self.patch.read_text(encoding="utf-8") + "\n# operator custom cable\n", encoding="utf-8")
        before_decl = (self.declaration.read_bytes(), self.declaration.stat().st_ino)
        before_patch = (self.patch.read_bytes(), self.patch.stat().st_ino)
        clean_stamp = self.stamp()
        self.assertEqual(readings(initial_package, {MASC_SOURCE: clean_stamp})["radio_version"], "same")

        def assert_live_preserved() -> None:
            self.assertEqual((self.declaration.read_bytes(), self.declaration.stat().st_ino), before_decl)
            self.assertEqual((self.patch.read_bytes(), self.patch.stat().st_ino), before_patch)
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

        # If HEAD moves between staging/source.json computation and _release_source,
        # publication must fail closed rather than mixing commit A's source.json
        # with commit B's staged files or verification.
        first_head = self.git("rev-parse", "HEAD")
        second_head = self.commit("addons/radio/worker.py", "Advance main during staging")
        self.git("switch", "-q", "--detach", first_head)
        moving_decide = Path(self.program("masc-radio-decide-move", clock_model.names_line()))
        # Move HEAD onto main (second_head == origin/main) during the decider
        # greeting (after source_head was pinned at first_head, before
        # _publication_lock / _release_source).
        with moving_decide.open("a", encoding="utf-8") as stream:
            stream.write(f"git -C {shlex.quote(str(self.repo))} switch -q main\n")
        # Preview on clean first_head without triggering the move yet, then publish
        # using the moving decider so source_head == first_head while _release_source
        # observes HEAD == main (second_head).
        clean_decide = self.program("masc-radio-decide-first", clock_model.names_line())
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


class SourceIdDuneClosureTests(unittest.TestCase):
    """Keep scripts/lib/radio-source-id.sh aligned with Dune's decider dependency closure."""

    def test_tracked_paths_match_bundled_ocaml_decider_dune_dependencies(self):
        dune_deps = _load_dune_deps()
        script = ROOT / "scripts/lib/radio-source-id.sh"
        watched = subprocess.check_output(["sh", str(script), "--paths"], cwd=ROOT, text=True).splitlines()
        self.assertEqual(len(watched), len(set(watched)), f"duplicate paths in {script}: {watched}")

        inputs = dune_deps.program_inputs_from_repo(ROOT, DECIDER_TARGETS)
        expected_libs = {directory.rstrip("/") for directory in inputs.directories}
        expected_bins = {
            f"{prefix}{ext}"
            for prefix in inputs.module_prefixes
            for ext in ("ml", "mli")
        }
        expected = {"addons/radio", "addons/protocol.py", "scripts/embed-setup.py",
                    *inputs.files, *expected_libs, *expected_bins}
        self.assertEqual(set(watched), expected)

        # radio-source-id.sh excludes lib/*/test/**; verify every watched library
        # declares `(include_subdirs no)` so test subtrees are never compiled in.
        for lib_dir in sorted(expected_libs):
            with self.subTest(lib_dir=lib_dir):
                forms = list(dune_deps.included_forms(str(ROOT / lib_dir / "dune")))
                self.assertIn(["include_subdirs", "no"], forms, f"{lib_dir}/dune must keep (include_subdirs no)")

    def test_real_checkout_emits_valid_json_and_ocaml_stamp(self):
        script = ROOT / "scripts/lib/radio-source-id.sh"
        record = json.loads(subprocess.check_output(["sh", str(script), str(ROOT)], text=True))
        self.assertRegex(record["source"], rf"\A(?:{OBJECT_ID.pattern})\Z")
        # Materialize the committed inputs in a private index and work tree.
        # The developer may be editing those files. The fixture above exercises
        # dirty inputs without reimplementing the generator's checks here.
        watched = subprocess.check_output(["sh", str(script), "--paths"], cwd=ROOT, text=True).splitlines()
        git_dir = subprocess.check_output(["git", "rev-parse", "--absolute-git-dir"], cwd=ROOT, text=True).strip()
        with tempfile.TemporaryDirectory() as checkout:
            env = dict(os.environ, GIT_DIR=git_dir, GIT_WORK_TREE=checkout,
                       GIT_INDEX_FILE=str(Path(checkout) / "index"))
            subprocess.run(["git", "read-tree", "HEAD"], cwd=checkout, env=env, check=True)
            paths = subprocess.check_output(["git", "ls-files", "-z", "--", *watched], cwd=checkout, env=env)
            subprocess.run(["git", "checkout-index", "-z", "--stdin"], cwd=checkout, env=env, input=paths, check=True)
            stamp = subprocess.check_output(["sh", str(script), "--ocaml"], cwd=checkout, env=env, text=True)
        expected_at = "unknown" if record["changed_at"] is None else str(record["changed_at"])
        self.assertEqual(stamp, f'let stamp : string option = Some "{record["source"]}@{expected_at}"\n')


if __name__ == "__main__":
    unittest.main()
