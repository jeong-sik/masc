"""Exercise the actual publisher against a local Git remote and a private station."""
from __future__ import annotations

from contextlib import contextmanager
import ast
import asyncio
import filecmp
import hashlib
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import socket
import subprocess
import sys
import tempfile
import time
import tomllib
import unittest


ROOT = Path(__file__).resolve().parents[2]
sys.path[:0] = [str(ROOT / "addons/radio"), str(ROOT / "addons/tests")]
import clock_model  # noqa: E402
from models import binding_id  # noqa: E402
from radio_fixture import MULTI_CHANNEL_TOML, RADIO_DIR, RECORDINGS, publication_companion, station_plan  # noqa: E402
from test_radio_web import SAMPLE_STATION_TOML, radio_web  # noqa: E402
import recording_decider  # noqa: E402

SCRIPTED_STATION_TOML = SAMPLE_STATION_TOML.replace("[station]", '[station]\nscript_delivery = "scripted"')


def publisher(case):
    """Give one test a private Git remote and workspace for publishing."""
    fixture = PublishTests()
    case.addCleanup(fixture.doCleanups)
    fixture.setUp()
    return fixture


class TimedPublicationTest(unittest.TestCase):
    def run(self, result=None):
        started = time.monotonic()
        try:
            return super().run(result)
        finally:
            elapsed = time.monotonic() - started
            print(f"publication timing: {self.id()} {elapsed:.3f}s", file=sys.stderr, flush=True)


class PublishTests(TimedPublicationTest):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.base = Path(temp.name).resolve()
        self.workspace = self.base / ".masc"
        self.workspace.mkdir(mode=0o700)
        self.repo = self.base / "source"
        (self.repo / "scripts/lib").mkdir(parents=True)
        for script in ("scripts/install-radio", "scripts/lib/radio-source-id.sh"):
            shutil.copy2(ROOT / script, self.repo / script)
        shutil.copytree(ROOT / "addons/radio", self.repo / "addons/radio",
                        ignore=shutil.ignore_patterns("__pycache__"))
        shutil.copyfile(ROOT / "addons/protocol.py", self.repo / "addons/protocol.py")
        self.env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
        # Create a hermetic fixture. Developer Git templates can install hooks
        # that open external tools, or require a ticket in every test commit.
        self.env.update(GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM="1", HOME=str(self.base))
        self.git("init", "-q", "-b", "candidate")
        # A background repack can race the local clone and teardown of this fixture.
        self.git("config", "maintenance.auto", "false")
        self.git("add", ".")
        self.git("commit", "-qm", "Radio release")
        self.git("switch", "-qc", "main")
        self.git("clone", "-q", "--bare", ".", str(self.base / "remote.git"))
        self.git("remote", "add", "origin", str(self.base / "remote.git"))
        # Resolve the build before changing cwd. Only mutate the separate
        # program supplied for packaging, never the installer on PATH.
        self.companion = publication_companion(self.base)
        worker = shutil.which("masc-addon-worker")
        self.assertIsNotNone(worker)
        tools = self.base / "tools"
        tools.mkdir(mode=0o700)
        self.installer = tools / "masc-addon-worker"
        self.installer.symlink_to(Path(worker).resolve(strict=True))
        self.assertFalse(self.installer.samefile(self.companion))
        self.env["PATH"] = os.pathsep.join((str(tools), self.env["PATH"]))
        self.command = [str(self.repo / "scripts/install-radio"),
                        "--patchbay-worker", self.companion,
                        "--base-path", str(self.base), "--masc-port", "8935"]
        self.declaration = self.workspace / "config/lane-addons/radio.toml"
        self.patch = self.workspace / "config/patches/radio.toml"

    def git(self, *args):
        return subprocess.check_output(
            ["git", "-c", "user.name=Radio", "-c", "user.email=radio@example.invalid",
             "-c", "commit.gpgsign=false", *args], cwd=self.repo, env=self.env, text=True,
        ).strip()

    def install(self, *args, refused=False):
        if refused:
            self.refusal(*args)
            return
        result = subprocess.run([*self.command, *args], cwd=self.base, env=self.env, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        summary = json.loads(result.stdout)
        self.assertIsInstance(summary, dict)
        self.assertFalse({"manifest_toml", "declaration_toml", "patch_toml"}.intersection(summary))
        return summary

    def refusal(self, *args) -> str:
        result = subprocess.run([*self.command, *args], cwd=self.base, env=self.env, capture_output=True, text=True)
        self.assertEqual(result.returncode, 2, result.stderr)
        self.assertEqual(result.stdout, "")
        self.assertTrue(result.stderr.strip())
        return result.stderr

    def upgrade(self, *args, refused=False) -> str:
        """What an upgrade says, on the stream that says it."""
        result = subprocess.run([self.command[0], "upgrade",
                                 "--base-path", str(self.base), "--patchbay-worker", self.companion, *args],
                                cwd=self.base, env=self.env, capture_output=True, text=True)
        self.assertEqual(result.returncode, 2 if refused else 0, result.stderr)
        if refused:
            self.assertEqual(result.stdout, "")
            self.assertTrue(result.stderr.strip())
            return result.stderr
        return result.stdout

    def release(self, line: str) -> None:
        """Merge a change to the worker."""
        worker = self.repo / "addons/radio/worker.py"
        worker.write_text(worker.read_text(encoding="utf-8") + f"\n# {line}\n", encoding="utf-8")
        self.git("commit", "-qam", line)
        self.git("push", "-q", "origin", "main")

    @contextmanager
    def companion_probe(self, action: str):
        """Interpose on one packaged worker, leaving the installer untouched."""
        source = Path(self.companion)
        self.assertEqual(source.parent, self.base)
        self.assertFalse(source.samefile(self.installer))
        original = source.rename(self.base / "original-companion")
        try:
            source.write_text(f'#!/bin/sh\nset -eu\n{action}\nexec {shlex.quote(str(original))} "$@"\n')
            source.chmod(0o700)
            yield original
        finally:
            original.replace(source)

    def test_an_upgrade_changes_the_code_and_keeps_options_webhooks_and_cables(self):
        self.assertIn("No radio is installed", self.upgrade())
        self.assertFalse(self.declaration.exists())
        data = self.base / "station"
        data.mkdir(mode=0o700)
        (data / "station.toml").write_text(MULTI_CHANNEL_TOML, encoding="utf-8")
        (data / "station.toml").chmod(0o600)
        programs = ["--decide", self.program("masc-radio-decide", clock_model.names_line()),
                    "--recording", self.program("masc-radio-recording", recording_decider.names_line())]
        self.install("--data-dir", str(data), "--web-port", "19424", "--no-youtube", "--steer", *programs)
        # The operator took a cable out and wrote why.
        cables = self.patch.read_text(encoding="utf-8")
        kept = cables[:cables.rindex("[[cables]]")] + "# This presenter reads the page.\n"
        self.patch.write_text(kept, encoding="utf-8")
        before = tomllib.loads(self.declaration.read_text(encoding="utf-8"))
        old = Path(before["manifest_path"])
        self.assertTrue([w for w in before["webhooks"] if w["id"].startswith("return-")])
        self.git("fetch", "-q", "origin")
        self.assertIn("already", self.upgrade(*programs))
        # Three more packages are the most that a publish keeps by default.
        spare = old.parents[1] / ("0" * 64)
        for kept_name in ("0", "1", "2", "3"):
            package = old.parents[1] / (kept_name * 64)
            package.mkdir(mode=0o700)
            os.utime(package, (int(kept_name), int(kept_name)))

        self.release("A newer worker")
        self.release("What main holds by the time the build is done")
        # MASC is built and installed from a detached commit.
        self.git("switch", "-q", "--detach", "HEAD~1")
        programs = ["--decide", self.program("masc-radio-decide", clock_model.names_line()),
                    "--recording", self.program("masc-radio-recording", recording_decider.names_line())]
        self.assertIn("Published the radio of " + self.git("rev-parse", "HEAD")[:11], self.upgrade(*programs))

        after = tomllib.loads(self.declaration.read_text(encoding="utf-8"))
        new = Path(after.pop("manifest_path"))
        # Nobody asked this install to remove a package, so none is.
        self.assertTrue(old.is_file())
        self.assertTrue(spare.is_dir())
        del before["manifest_path"]
        self.assertEqual(after, before)
        self.assertEqual(self.patch.read_text(encoding="utf-8"), kept)
        commands = [tomllib.loads(path.read_text(encoding="utf-8"))["command"] for path in (old, new)]
        self.assertEqual(commands[0], commands[1])
        self.assertIn("# A newer worker", (new.parent / "worker.py").read_text(encoding="utf-8"))
        self.assertIn("already", self.upgrade(*programs))

    def test_a_new_publication_wins_while_an_upgrade_prepares_its_preview(self):
        # Keep a second valid declaration ready to publish, with its own port.
        other = self.install("--web-port", "19425")
        pending = self.base / "new-station.toml"
        shutil.copy(self.declaration, pending)
        winner = pending.read_bytes()
        decide = self.program("masc-radio-decide", clock_model.names_line())
        current = ["--web-port", "19424", "--decide", decide]
        plan = self.install(*current, "--dry-run")
        self.install(*current, "--publish", plan["publish_id"])
        self.release("Prepare an upgrade from the first port")

        # The new program gives its greeting after the old options were read,
        # before the upgrade has a preview ID. Publish once at that exact point.
        decide = self.program("masc-radio-decide", clock_model.names_line())
        with Path(decide).open("a", encoding="utf-8") as stream:
            move = shlex.join(["mv", str(pending), str(self.declaration)])
            stream.write(f"if test -f {shlex.quote(str(pending))}; then {move}; fi\n")
        self.upgrade("--decide", decide, refused=True)
        self.assertFalse(pending.exists())
        self.assertEqual(self.declaration.read_bytes(), winner)
        manifest = Path(tomllib.loads(winner.decode())["manifest_path"])
        self.assertEqual(manifest, Path(other["manifest_path"]))
        command = tomllib.loads(manifest.read_text(encoding="utf-8"))["command"]
        self.assertEqual(command[command.index("--web-port") + 1], "19425")

    def test_an_upgrade_cannot_give_an_ordinary_line_a_guest(self):
        station = self.multi_channel_station()
        self.install("--data-dir", str(station.parent))
        text = self.declaration.read_text(encoding="utf-8")
        # Keep the names, targets and keys intact. The operator withdrew
        # just the permission to offer private questions on these lines.
        ordinary = text.replace('fork = { kind = "radio_panel", guest = "guest-c" }\n', '')
        connections = tomllib.loads(ordinary)["webhooks"]
        guest, = (hook for hook in connections if hook["id"] == "panel-guest-c")
        self.assertNotIn("fork", guest)
        self.declaration.write_text(ordinary, encoding="utf-8")
        before = self.patch.read_bytes()
        self.release("An upgrade with the same outputs")
        self.upgrade(refused=True)
        self.assertEqual(self.declaration.read_text(encoding="utf-8"), ordinary)
        self.assertEqual(self.patch.read_bytes(), before)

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

    def earlier_package(self, declaration: Path, manifest: Path, omitted: tuple[str, ...]) -> Path:
        """Recreate the former shared store and its content-addressed package."""
        package = manifest.parent
        for name in omitted:
            (package / name).unlink()
        digest = hashlib.sha256()
        for file in sorted(package.rglob("*")):
            if file.is_file():
                relative = file.relative_to(package).as_posix().encode()
                digest.update(relative + b"\0" + hashlib.sha256(file.read_bytes()).hexdigest().encode() + b"\n")
        shared = self.workspace / "packages/.radio.published"
        moved = package.rename(shared / digest.hexdigest()) / manifest.name
        source = declaration.read_text()
        original = tomllib.loads(source)
        self.assertEqual(original["manifest_path"], str(manifest))
        line = f"manifest_path = {json.dumps(str(moved))}\n"
        declaration.write_text("".join(
            line if row.partition("=")[0].strip() == "manifest_path" else row
            for row in source.splitlines(keepends=True)))
        self.assertEqual(tomllib.loads(declaration.read_text()), {**original, "manifest_path": str(moved)})
        return moved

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
        from receiver_version import offered_package, package_code, package_headers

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

    def test_an_upgrade_does_not_restore_a_removed_webhook(self):
        self.install()
        # Leave every output in the station, but take one webhook out of its declaration.
        declaration = self.declaration.read_text(encoding="utf-8")
        first = declaration.index("[[webhooks]]")
        edited = declaration[:first] + declaration[declaration.index("[[webhooks]]", first + 1):]
        self.declaration.write_text(edited, encoding="utf-8")
        self.release("An upgrade with the same outputs")
        self.assertIn("would change: add cue. Publish", self.upgrade(refused=True))
        self.assertEqual(self.declaration.read_text(encoding="utf-8"), edited)

    def test_omitted_request_webhook_and_tampered_package_block_an_upgrade(self):
        station = self.multi_channel_station()
        self.install("--data-dir", str(station.parent), "--steer")
        patch = self.patch.read_bytes()
        original = self.declaration.read_text(encoding="utf-8")
        package = Path(tomllib.loads(original)["manifest_path"])
        header, *hooks = original.split("[[webhooks]]")
        without = "[[webhooks]]".join([header] + [
            hook for hook in hooks if tomllib.loads(hook)["id"] != "request_received"
        ])
        self.declaration.write_text(without, encoding="utf-8")
        self.release("A newer worker with listener request notices")

        # Removing a webhook by hand must survive an attempted upgrade.
        self.upgrade(refused=True)
        self.assertEqual(self.declaration.read_text(encoding="utf-8"), without)
        self.assertEqual(self.patch.read_bytes(), patch)

        # Editing the immutable package cannot impersonate a previous release.
        manifest = package.read_text(encoding="utf-8")
        start = manifest.index("[world.outputs.request_received]")
        package.write_text(manifest[:start] + manifest[manifest.index("\n[", start):], encoding="utf-8")
        self.upgrade(refused=True)
        self.assertEqual(self.declaration.read_text(encoding="utf-8"), without)
        self.assertEqual(self.patch.read_bytes(), patch)

    def test_upgrade_adds_the_request_and_programme_outputs_to_a_verified_older_release(self):
        station = self.multi_channel_station()
        source = self.repo / "addons/radio/lane.toml"
        policy = self.repo / "addons/radio/patchbay.toml"
        current, current_policy = source.read_text(), policy.read_text()
        missing = {"request_received", "programme_ended"}
        earlier = current
        for name in sorted(missing):
            start = earlier.index(f"[world.outputs.{name}]")
            earlier = earlier[:start] + earlier[earlier.index("\n[", start):]
        source.write_text(earlier)
        hooks = tomllib.loads(current_policy)["shared"]["webhooks"]
        policy.write_text(current_policy.replace(json.dumps(hooks), json.dumps([h for h in hooks if h not in missing])))
        self.release("An earlier release without listener or programme notices")
        self.install("--data-dir", str(station.parent), "--steer")
        patch = self.patch.read_bytes()
        old = tomllib.loads(self.declaration.read_text())
        self.assertFalse(missing.intersection(h["id"] for h in old["webhooks"]))
        source.write_text(current)
        policy.write_text(current_policy)
        self.release("A release with both notices")
        self.upgrade()
        updated = tomllib.loads(self.declaration.read_text(encoding="utf-8"))
        current = tomllib.loads(Path(updated["manifest_path"]).read_text(encoding="utf-8"))
        self.assertTrue(missing.issubset(current["world"]["outputs"]))
        self.assertEqual([h for h in updated["webhooks"] if h["id"] not in missing], old["webhooks"])
        self.assertEqual([h["id"] for h in updated["webhooks"] if h["id"] in missing],
                         [name for name in hooks if name in missing])
        self.assertEqual(self.patch.read_bytes(), patch)

    def test_an_upgrade_names_reordered_or_duplicate_webhooks_and_keeps_the_installation(self):
        self.install()
        patch = self.patch.read_bytes()
        original = self.declaration.read_text(encoding="utf-8")
        header, cue, requests, rest = original.split("[[webhooks]]", 3)
        self.release("A newer worker with the same bindings")
        for blocks, explanation in (
            ((requests, cue), "reorder cue, requests"),
            ((cue, cue, requests), "duplicate webhook id: cue"),
            ((cue.replace('id = "cue"', 'id = ""', 1), requests), "webhook without an id"),
        ):
            with self.subTest(explanation=explanation):
                edited = "[[webhooks]]".join((header, *blocks, rest))
                self.declaration.write_text(edited, encoding="utf-8")
                refusal = self.upgrade(refused=True)
                self.assertEqual(self.declaration.read_text(encoding="utf-8"), edited)
                self.assertEqual(self.patch.read_bytes(), patch)
                self.assertIn(explanation, refusal)
        malformed = 'webhooks = ["cue"]\n' + header
        self.declaration.write_text(malformed, encoding="utf-8")
        self.assertIn("webhooks must be a list of tables", self.upgrade(refused=True))
        self.assertEqual(self.declaration.read_text(encoding="utf-8"), malformed)
        self.assertEqual(self.patch.read_bytes(), patch)
        self.declaration.write_text(original, encoding="utf-8")
        self.assertIn("Published", self.upgrade())
        self.assertEqual(self.patch.read_bytes(), patch)

    def multi_channel_station(self, settings: str = MULTI_CHANNEL_TOML) -> Path:
        data = self.base / "station"
        data.mkdir(mode=0o700)
        station = data / "station.toml"
        station.write_text(settings, encoding="utf-8")
        station.chmod(0o600)
        return station

    def write_review_patch(self):
        from test_radio_station_in_ocaml import JACK, JUDGE, judge_patch

        self.patch.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        self.patch.with_name("desk.toml").write_text(judge_patch((JACK, JUDGE)))

    def cables(self) -> dict[str, tuple[str, str]]:
        rows = tomllib.loads(self.patch.read_text(encoding="utf-8"))["cables"]
        return {row["id"]: (row["to"], row["wake"]) for row in rows}

    def test_an_upgrade_follows_the_people_of_the_station(self):
        station = self.multi_channel_station()
        options = ["--data-dir", str(station.parent), "--steer"]
        self.install(*options)
        # The operator moved one cable, drew another and wrote notes.
        drawn = ('\n# A second reader of the page.\n[[cables]]\nid = "mine"\n'
                 'from = "addon:radio/radio.out.script-host-b"\nto = "keeper:reader.in.inbox"\n'
                 'wake = "now"\nwhen = "any"\nexclude_actor = false\n# The end of my notes.\n')
        moved = self.patch.read_text(encoding="utf-8").replace(
            'out.mic-host-a"\nto = "keeper:host-a.in', 'out.mic-host-a"\nto = "keeper:desk.in')
        self.patch.write_text(moved + drawn, encoding="utf-8")
        before = self.cables()
        # One presenter leaves, who also was on the panel, and another one comes. A guest comes too.
        station.write_text(MULTI_CHANNEL_TOML.replace("host-b", "host-d").replace(
            'panelists = ["host-d", "guest-c"]\n\n[part', 'panelists = ["host-d", "guest-c", "guest-e"]\n\n[part'),
            encoding="utf-8")
        self.release("A newer worker")
        said = self.upgrade()

        self.assertIn("panel-guest-e", said)
        # The same as what a publish by hand would leave, so the next one has nothing to do.
        self.assertFalse(self.install(*options, "--dry-run")["changed"])
        after = self.cables()
        self.assertEqual({name: cable for name, cable in before.items() if name not in after}, {
            name: ("keeper:host-b.in.inbox", wake) for name, wake in (
                ("mic-host-b", "now"), ("script-host-b", "now"), ("panel-host-b", "now"), ("return-host-b", "steer"),
                ("requests-host-b", "carry"))})
        self.assertEqual({name: cable for name, cable in after.items() if name not in before}, {
            **{name: ("keeper:host-d.in.inbox", wake) for name, wake in (
                ("mic-host-d", "now"), ("script-host-d", "now"), ("panel-host-d", "now"), ("return-host-d", "steer"),
                ("requests-host-d", "carry"))},
            "panel-guest-e": ("keeper:guest-e.in.inbox", "now"),
            "return-guest-e": ("keeper:guest-e.in.inbox", "steer")})
        self.assertEqual({name: after[name] for name in before if name in after},
                         {name: before[name] for name in before if name in after})
        self.assertIn(drawn, self.patch.read_text(encoding="utf-8"))
        self.release("One more worker")
        self.assertIn("Published", self.upgrade())
        self.assertEqual(self.cables(), after)

    def test_upgrade_observes_the_previous_roles_and_preserves_edited_lines(self):
        station = self.multi_channel_station()
        args = ["--data-dir", str(station.parent), "--steer"]
        initial = self.install(*args)
        record = Path(initial["manifest_path"]).with_name("radio-ports.toml")
        roles = tomllib.loads(record.read_text())
        self.assertTrue(roles["steer"])
        self.assertIn("guest-c", roles["panelists"])
        # An unrelated removal and a wake mode change are both operator edits.
        original = self.patch.read_text()
        header, *blocks = original.split("[[cables]]")
        keep = []
        for block in blocks:
            cable, = tomllib.loads("[[cables]]" + block)["cables"]
            if cable["id"] == "mic-host-a":
                continue
            if cable["id"] == "return-guest-c":
                block = block.replace('wake = "steer"', 'wake = "now"')
            keep.append(block)
        edited = "[[cables]]".join([header, *keep])
        self.patch.write_text(edited)
        station.write_text(MULTI_CHANNEL_TOML.replace("guest-c", "guest-d"))
        self.release("A new guest")
        before = self.declaration.read_bytes(), self.patch.read_bytes()
        plan = json.loads(self.upgrade("--dry-run"))
        self.assertEqual([c["id"] for c in plan["removed_cables"]], ["panel-guest-c"])
        self.assertCountEqual([c["id"] for c in plan["added_cables"]], ["panel-guest-d", "return-guest-d"])
        self.assertEqual((self.declaration.read_bytes(), self.patch.read_bytes()), before)
        self.patch.write_text(edited.replace('id = "panel-guest-c"', 'id = "panel-guest-c" # local note'))
        self.upgrade(refused=True)
        self.assertIn("# local note", self.patch.read_text())
        self.assertEqual(self.declaration.read_bytes(), before[0])
        self.patch.write_text(edited)
        record.write_text(record.read_text().replace("steer = true", "steer = false"))
        self.assertIn("digest", self.upgrade(refused=True))
        self.assertEqual((self.declaration.read_bytes(), self.patch.read_bytes()), before)

    def test_first_upgrade_reproduces_the_published_ports_before_changing_a_guest(self):
        source = (RADIO_DIR / "lane.toml").read_text()
        station = MULTI_CHANNEL_TOML
        old = station_plan(station, steer=True)
        outputs = list(tomllib.loads(source + old["outputs"])["world"]["outputs"])
        command = tomllib.loads(source)["command"]
        request = dict(action="upgrade", source=source, command=command, patch=old["patch"],
                       published_outputs=outputs, declaration=old["webhooks"])
        adopted = station_plan(station, **request)
        self.assertTrue(tomllib.loads(adopted["ports"])["steer"])
        self.assertEqual(adopted["added_cables"], [])
        self.assertEqual(adopted["removed_cables"], [])
        self.assertEqual(adopted["patch"], old["patch"])
        next_station = station.replace("guest-c", "guest-d")
        updated = station_plan(next_station, **request)
        expected = station_plan(next_station, steer=True)
        self.assertEqual(tomllib.loads(updated["webhooks"]), tomllib.loads(expected["webhooks"]))
        self.assertEqual(tomllib.loads(updated["ports"])["panelists"], ["host-b", "guest-d"])
        self.assertEqual({c["id"] for c in updated["removed_cables"]}, {"panel-guest-c", "return-guest-c"})
        self.assertEqual({c["id"] for c in updated["added_cables"]}, {"panel-guest-d", "return-guest-d"})
        self.assertEqual({c["to"] for c in updated["added_cables"]}, {"keeper:guest-d.in.inbox"})
        # A guest grant gives the original name even when there is no patch.
        without_patch = {k: v for k, v in request.items() if k != "patch"}
        updated = station_plan(next_station, **without_patch)
        self.assertIsNone(updated["patch"])
        self.assertEqual(updated["webhooks"], expected["webhooks"])
        for edited in (
            old["webhooks"].replace('guest = "guest-c"', 'guest = "another-guest"', 1),
            old["webhooks"].replace('output_id = "panel-guest-c"', 'output_id = "panel-guest-d"'),
            old["webhooks"].replace('secret_name = "signing"', 'secret_name = "mine"', 1),
            station_plan(next_station, steer=True)["webhooks"],
        ):
            with self.subTest(edited=edited), self.assertRaises(ValueError):
                station_plan(next_station, **{**request, "declaration": edited})
        with self.assertRaises(ValueError):
            station_plan(station, **{**request, "published_outputs": [p for p in outputs if p != "panel-guest-c"]})
        # Without returns, a departing host can be identified by its
        # actual patch destination. A missing destination is inconclusive.
        plain = station_plan(station)
        request.update(declaration=plain["webhooks"], patch=plain["patch"],
                       published_outputs=list(tomllib.loads(source + plain["outputs"])["world"]["outputs"]))
        replacement = station.replace("host-a", "host-z")
        next_plan = station_plan(replacement, **request)
        self.assertFalse(tomllib.loads(next_plan["ports"])["steer"])
        self.assertEqual(next_plan["webhooks"], station_plan(replacement)["webhooks"])
        del request["patch"]
        with self.assertRaises(ValueError):
            station_plan(replacement, **request)

    def test_guest_connections_keep_edits_and_only_grant_the_selected_panelists(self):
        station = self.multi_channel_station()
        args = ["--data-dir", str(station.parent), "--steer"]
        original = self.install(*args)
        # A return that the operator removed must stay disconnected.
        edited = """[patch]
name = "Evening"
enabled = true
operator_authority = true
# Let this editor finish a turn.
[[cables]]
id = "edited"
from = "addon:radio/radio.out.script_review"
to = "keeper:desk.in.inbox"
wake = "steer"
when = "any"
exclude_actor = false
"""
        self.patch.write_text(edited)
        prior = self.declaration.read_bytes()
        station.write_text(MULTI_CHANNEL_TOML.replace(
            '["host-b", "guest-c"]', '["host-b", "guest-c", "guest-d", "guest-e"]'))
        self.release("Two more guests")
        self.assertTrue(json.loads(self.upgrade("--dry-run"))["changed"])
        self.install(*args, "--connect-guest", "guest-d", "--dry-run", refused=True)
        select = ["--connect-guest", "guest-d", "--connect-guest", "guest-e"]
        self.install(*args, *select, "--connect-guest", "host-a", "--dry-run", refused=True)
        self.install(*args[:-1], *select, "--dry-run", refused=True)
        plan = self.install(*args, *select, "--dry-run")
        self.assertEqual(self.declaration.read_bytes(), prior)
        self.assertEqual(self.patch.read_text(), edited)
        cables = plan["added_cables"]
        people = ("guest-d", "guest-e")
        self.assertCountEqual(cables, [
            {"id": f"{role}-{who}", "from": f"addon:radio/radio.out.{role}-{who}",
             "to": f"keeper:{who}.in.inbox", "wake": wake}
            for who in people for role, wake in (("panel", "now"), ("return", "steer"))
        ])
        self.assertEqual(set(plan["webhooks"]) - set(original["webhooks"]), {c["id"] for c in cables})
        self.patch.write_text(edited + "# another edit\n")
        self.install(*args, *select, "--publish", plan["publish_id"], refused=True)
        self.assertEqual(self.declaration.read_bytes(), prior)
        self.assertEqual(self.patch.read_text(), edited + "# another edit\n")
        self.patch.write_text(edited)
        published = self.install(*args, *select, "--publish", plan["publish_id"])
        self.assertEqual(published["added_cables"], cables)
        self.assertTrue(self.patch.read_text().startswith(edited))
        actual = tomllib.loads(self.patch.read_text())["cables"]
        self.assertEqual(actual, tomllib.loads(edited)["cables"] + [
            {**c, "when": "any", "exclude_actor": False} for c in cables
        ])
        hooks = tomllib.loads(self.declaration.read_text())["webhooks"]
        for who in people:
            self.assertCountEqual([h["id"] for h in hooks if h.get("fork") == {"kind": "radio_panel", "guest": who}],
                                  [f"panel-{who}", f"return-{who}"])
        before = self.declaration.read_bytes(), self.patch.read_bytes()
        self.assertFalse(self.install(*args, *select, "--dry-run")["changed"])
        self.assertFalse(json.loads(self.upgrade("--dry-run"))["changed"])
        self.release("A newer package")
        preview = json.loads(self.upgrade("--dry-run"))
        self.assertTrue(preview["changed"])
        self.assertEqual(preview["added_cables"], [])
        self.assertEqual((self.declaration.read_bytes(), self.patch.read_bytes()), before)
        self.assertIn("Published", self.upgrade())
        self.assertEqual(self.patch.read_bytes(), before[1])

    def test_guest_connection_refuses_wrong_receivers_and_duplicate_outputs(self):
        station = self.multi_channel_station()
        args = ["--data-dir", str(station.parent), "--steer"]
        self.install(*args)
        original = self.patch.read_text()
        declaration = self.declaration.read_bytes()
        duplicate = """
[[cables]]
id = "alternate"
from = "addon:radio/radio.out.panel-guest-c"
to = "keeper:guest-c.in.inbox"
wake = "now"
when = "any"
exclude_actor = false
"""
        for edited in (original + duplicate, original.replace("keeper:guest-c.in.inbox", "keeper:other.in.inbox")):
            self.patch.write_text(edited)
            self.install(*args, "--connect-guest", "guest-c", "--dry-run", refused=True)
            self.assertEqual(self.declaration.read_bytes(), declaration)
            self.assertEqual(self.patch.read_text(), edited)

    def test_a_presenter_who_joins_the_panel_is_asked_on_the_return_line_too(self):
        station = self.multi_channel_station()
        self.install("--data-dir", str(station.parent), "--steer")

        def returns() -> dict[str, object]:
            return {hook["id"]: hook.get("fork") for hook in
                    tomllib.loads(self.declaration.read_text(encoding="utf-8"))["webhooks"]
                    if hook["id"].startswith("return-")}

        def guest(name: str) -> dict[str, str]:
            return {"kind": "radio_panel", "guest": name}

        self.assertEqual(returns(), {
            "return-host-a": None, "return-host-b": guest("host-b"), "return-guest-c": guest("guest-c")})
        for panel, asked in ((["host-a", "host-b", "guest-c"], ("host-a", "host-b", "guest-c")),
                             (["guest-c"], ("guest-c",))):
            station.write_text(MULTI_CHANNEL_TOML.replace('["host-b", "guest-c"]', json.dumps(panel)), encoding="utf-8")
            self.release(f"A panel of {len(panel)}")
            self.assertIn("Published", self.upgrade())
            self.assertEqual(returns(), {f"return-{name}": guest(name) if name in asked else None
                                         for name in ("host-a", "host-b", "guest-c")})

    def test_a_station_without_return_lines_gets_none_when_people_change(self):
        station = self.multi_channel_station()
        options = ["--data-dir", str(station.parent)]
        self.install(*options)
        for panel in (["guest-d"], ["guest-d", "host-b"], ["host-b", "guest-d"]):
            with self.subTest(panel=panel):
                station.write_text(MULTI_CHANNEL_TOML.replace('["host-b", "guest-c"]', json.dumps(panel))
                                   .replace("guest-c", "guest-d"), encoding="utf-8")
                self.release(f"The panel {panel}")
                self.assertIn("Published", self.upgrade())
                self.assertFalse(self.install(*options, "--dry-run")["changed"])
                self.assertEqual({name for name in self.cables() if name.startswith(("panel-", "return-"))},
                                 {f"panel-{name}" for name in panel})

    def test_people_do_not_change_over_the_operators_own_webhooks(self):
        station = self.multi_channel_station()
        self.install("--data-dir", str(station.parent), "--steer")
        live, patch = self.declaration.read_text(encoding="utf-8"), self.patch.read_bytes()
        station.write_text(MULTI_CHANNEL_TOML.replace('["host-b", "guest-c"]', '["host-b", "guest-c", "guest-d"]'),
                           encoding="utf-8")
        self.release("A newer worker")
        header, *blocks = live.split("[[webhooks]]")
        taken_out, added = blocks[1:], [' \nid = "mine"\n', *blocks]
        for edited, named in ((taken_out, "add cue, "), (added, "remove mine")):
            with self.subTest(named=named):
                text = "[[webhooks]]".join((header, *edited))
                self.declaration.write_text(text, encoding="utf-8")
                refusal = self.upgrade(refused=True)
                self.assertIn(named, refusal)
                self.assertIn("by hand with its options and --steer", refusal)
                self.assertEqual((self.declaration.read_text(encoding="utf-8"), self.patch.read_bytes()), (text, patch))

    def test_a_new_roster_does_not_guess_the_return_option(self):
        station = self.multi_channel_station()
        options = ["--data-dir", str(station.parent)]
        self.install(*options, "--steer")
        before = self.declaration.read_bytes(), self.patch.read_bytes()
        station.write_text(MULTI_CHANNEL_TOML.replace("host-", "new-").replace("guest-c", "new-c"),
                           encoding="utf-8")
        self.release("New presenters")
        refusal = self.upgrade(refused=True)
        self.assertEqual((self.declaration.read_bytes(), self.patch.read_bytes()), before)
        self.assertIn("Without --steer", refusal)
        self.assertIn("If you used --steer, keep it", refusal)
        with_returns = self.install(*options, "--steer", "--dry-run")
        plain = self.install(*options, "--dry-run")
        added = [name for name in with_returns["webhooks"] if name not in plain["webhooks"]]
        self.assertEqual(added, ["return-new-a", "return-new-b", "return-new-c"])
        self.assertIn(", ".join(added), refusal)

    def test_checkout_moving_back_after_ancestry_check_cannot_downgrade_the_station(self):
        older = self.git("rev-parse", "HEAD")
        self.release("Already live")
        current = self.install()
        files = self.declaration, self.patch, Path(current["manifest_path"])
        before = [path.read_bytes() for path in files]
        real = shlex.quote(shutil.which("git", path=self.env["PATH"]))
        switch = shlex.join(["-C", str(self.repo), "switch", "-q", "--detach", older])
        moved = shlex.quote(str(self.base / "moved"))
        wrapper = self.installer.with_name("git")
        wrapper.write_text(f"""#!/bin/sh
set -eu
for arg do
    if [ "$arg" = merge-base ] && [ ! -f {moved} ]; then
        {real} "$@"
        {real} {switch}
        : > {moved}
        exit 0
    fi
done
exec {real} "$@"
""")
        wrapper.chmod(0o700)
        self.assertIn("HEAD changed during staging", self.upgrade(refused=True))
        self.assertEqual(self.git("rev-parse", "HEAD"), older)
        self.assertEqual([path.read_bytes() for path in files], before)

    def test_an_upgrade_that_could_lose_something_leaves_the_station_alone(self):
        first = self.git("rev-parse", "HEAD")
        self.release("What the station runs")
        decide = ["--decide", self.program("masc-radio-decide", clock_model.names_line())]
        self.install(*decide)
        live = self.declaration.read_bytes()

        self.assertIn("--decide", self.upgrade(refused=True))
        self.git("switch", "-q", "--detach", first)
        self.assertIn("changes that this checkout lacks", self.upgrade(*decide, refused=True))
        self.git("switch", "-qc", "unmerged", "main")
        worker = self.repo / "addons/radio/worker.py"
        worker.write_bytes(worker.read_bytes() + b"\n# unmerged\n")
        self.git("commit", "-qam", "Unmerged")
        unmerged_decide = ["--decide", self.program("masc-radio-decide", clock_model.names_line())]
        self.assertIn("not merged", self.upgrade(*unmerged_decide, refused=True))
        self.git("switch", "-q", "main")
        self.release("A newer worker")
        decide = ["--decide", self.program("masc-radio-decide", clock_model.names_line())]

        # A station that is turned off is no trouble to report on every install.
        self.declaration.write_text("enabled = false\n" + live.decode(), encoding="utf-8")
        self.assertIn("turned off", self.upgrade(*decide))
        self.assertEqual(self.declaration.read_text(encoding="utf-8"), "enabled = false\n" + live.decode())

        # A webhook that this station does not offer would be gone after the upgrade.
        declared = live.decode() + '\n[[webhooks]]\nid = "mine"\n'
        self.declaration.write_text(declared, encoding="utf-8")
        self.assertIn("would change: remove mine. Publish", self.upgrade(*decide, refused=True))
        self.assertEqual(self.declaration.read_text(encoding="utf-8"), declared)
        self.declaration.write_bytes(live)

        # A package from before the record cannot say whether it is older.
        record = Path(tomllib.loads(live.decode())["manifest_path"]).with_name("source.json")
        written = record.read_bytes()
        record.unlink()
        self.assertIn("which commit it came from", self.upgrade(*decide, refused=True))
        record.write_bytes(written)
        self.assertEqual(self.declaration.read_bytes(), live)
        self.assertIn("Published", self.upgrade(*decide))

        # A station service would stay on the package that the controller leaves.
        self.git("switch", "-q", "main")
        socket_dir = self.base / "link"
        socket_dir.mkdir(mode=0o700)
        apart = [*decide, "--station-socket", str(socket_dir / "air.sock")]
        self.install(*apart, "--publish", self.install(*apart, "--dry-run")["publish_id"])
        linked = self.declaration.read_bytes()
        self.release("One more worker")
        decide = ["--decide", self.program("masc-radio-decide", clock_model.names_line())]
        self.assertIn("separate service", self.upgrade(*decide, refused=True))
        self.assertEqual(self.declaration.read_bytes(), linked)

    def test_an_update_keeps_the_separate_station_until_the_clock_returns_explicitly(self):
        socket_dir = self.base / "link"
        socket_dir.mkdir(mode=0o700)
        link = str(socket_dir / "air.sock")
        manifest = Path(self.install("--station-socket", link)["manifest_path"])
        live = self.declaration.read_bytes()
        plan = self.install("--embedded-clock", "--dry-run")
        # Even the exact previewed replacement needs the flag that moves the clock.
        for mode in (["--dry-run"], ["--publish", plan["publish_id"]]):
            self.assertIn(f"--station-socket {shlex.quote(link)}", self.refusal(*mode))
        self.assertEqual(self.declaration.read_bytes(), live)
        self.install("--station-socket", link, "--embedded-clock", "--dry-run", refused=True)
        self.assertFalse(self.install("--station-socket", link, "--dry-run")["changed"])
        moved = str(socket_dir / "moved.sock")
        with socket.socket(socket.AF_UNIX) as station:
            station.bind(link)
            station.listen(1)
            refusal = self.refusal("--station-socket", moved, "--dry-run")
            self.assertIn(f"--station-socket {shlex.quote(link)}", refusal)
        os.unlink(link)
        self.assertTrue(self.install("--station-socket", moved, "--dry-run")["changed"])
        # An unreadable live manifest blocks only the update that names no owner.
        hidden = manifest.with_name("lane.toml.hidden")
        manifest.rename(hidden)
        refusal = self.refusal("--dry-run")
        self.assertIn("--embedded-clock", refusal)
        self.assertIn("--station-socket", refusal)
        self.install("--station-socket", link, "--dry-run")
        hidden.rename(manifest)
        result = self.install("--embedded-clock", "--publish", plan["publish_id"])
        command = tomllib.loads(Path(result["manifest_path"]).read_text())["command"]
        self.assertNotIn("--station-socket", command)
        self.assertFalse(self.install("--dry-run")["changed"])

    def test_station_link_is_published_explicitly_and_bound_to_its_preview(self):
        self.install()
        socket_dir = self.base / "link"
        socket_dir.mkdir(mode=0o700)
        link = str(socket_dir / "air.sock")
        flags = ["--station-socket", link]
        plan = self.install(*flags, "--dry-run")
        self.assertTrue(plan["changed"])
        self.assertFalse(Path(link).exists())
        self.install("--station-socket", str(socket_dir / ("방" * 36)), "--dry-run", refused=True)
        self.install("--station-socket", link + ".other", "--publish", plan["publish_id"], refused=True)
        result = self.install(*flags, "--publish", plan["publish_id"])
        manifest = Path(result["manifest_path"])
        command = tomllib.loads(manifest.read_text())["command"]
        self.assertEqual(command[command.index("--station-socket") + 1], link)
        self.assertNotIn("--station-service", command)
        self.assertTrue((manifest.parent / "station_service.py").is_file())
        # Exercise the published entrypoint with a valid owner
        # record copied into a backup rather than the live Lane directory.
        native = self.workspace / "lane-addons/native-state"
        backup = native / "backup"
        state = backup / "state"
        state.mkdir(parents=True, mode=0o700)
        owner = json.dumps(['["configuration","radio"]', "radio"], separators=(",", ":")).encode()
        (backup / "owner").write_bytes(owner)
        (backup / "owner").chmod(0o600)
        launch = [sys.executable, "-B", str(manifest.parent / "station_service.py"), "--state-dir"]

        def reject(path):
            result = subprocess.run([*launch, str(path)], env=self.env, timeout=15, capture_output=True)
            self.assertEqual(result.returncode, 2, result.stderr)
            self.assertFalse(Path(link).exists())
            self.assertFalse((path / "radio.sqlite3").exists())

        reject(state)
        live = backup.rename(native / hashlib.sha256(b"native:" + owner).hexdigest())
        (live / "owner").write_bytes(owner + b"\n")
        reject(live / "state")
        socket_dir.chmod(0o755)
        self.install(*flags, "--dry-run", refused=True)
        socket_dir.chmod(0o700)
        Path(link).write_text("keep this file")
        self.install(*flags, "--dry-run", refused=True)
        self.assertEqual(Path(link).read_text(), "keep this file")

    def test_preview_development_dirty_and_unpublished_commits_cannot_activate(self):
        original = self.install()
        self.assertEqual(original["source_commit"], self.git("rev-parse", "HEAD"))
        previous = [(p.read_bytes(), p.stat().st_ino) for p in (self.declaration, self.patch)]
        self.install()
        self.git("switch", "-qc", "development")
        preview = self.install("--dry-run", "--web-port", "19424")
        update = ["--web-port", "19424", "--publish", preview["publish_id"]]
        self.install(*update, refused=True)
        self.git("switch", "-q", "main")
        worker = self.repo / "addons/radio/worker.py"
        worker.write_bytes(worker.read_bytes() + b"\n# uncommitted\n")
        dirty = self.install("--dry-run")
        self.install("--publish", dirty["publish_id"], refused=True)
        self.git("switch", "-qc", "unpublished")
        self.git("commit", "-qam", "Not pushed")
        self.git("switch", "-q", "main")
        self.git("rebase", "-q", "unpublished")
        # The package now records the committed worker in source.json.
        # Its own preview must still be refused until main is published.
        committed = self.install("--dry-run")
        self.assertNotEqual(committed["digest"], dirty["digest"])
        self.install("--publish", committed["publish_id"], refused=True)
        self.assertEqual(previous, [(p.read_bytes(), p.stat().st_ino) for p in (self.declaration, self.patch)])
        self.git("push", "-q", "origin", "main")
        self.install("--publish", dirty["publish_id"], refused=True)
        self.assertEqual(previous, [(p.read_bytes(), p.stat().st_ino) for p in (self.declaration, self.patch)])
        result = self.install("--publish", committed["publish_id"])
        self.assertEqual(result["digest"], committed["digest"])
        self.assertNotEqual(result["digest"], original["digest"])
        self.assertTrue(Path(original["manifest_path"]).is_file())

    def test_concurrent_promotions_cannot_overwrite_the_winner(self):
        self.install()
        args = [["--web-port", str(port)] for port in (19424, 19425)]
        plans = [self.install(*a, "--dry-run") for a in args]
        for a in args:
            self.install(*a, refused=True)
        self.install(*args[1], "--publish", plans[0]["publish_id"], refused=True)
        workers = [
            subprocess.Popen([*self.command, *a, "--publish", p["publish_id"]],
                             cwd=self.base, env=self.env, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            for a, p in zip(args, plans)
        ]
        results = [w.communicate() for w in workers]
        codes = [w.returncode for w in workers]
        self.assertCountEqual(codes, [0, 2], results)
        self.assertIn(b"--publish", results[1 - codes.index(0)][1])
        self.assertEqual(tomllib.loads(self.declaration.read_text())["manifest_path"],
                         plans[codes.index(0)]["manifest_path"])

    def test_patch_edit_invalidates_plan(self):
        self.install()
        proposal = self.install("--web-port", "19424", "--dry-run")
        before = self.declaration.read_bytes()
        edit = self.patch.read_bytes() + b"\n# station edit\n"
        self.patch.write_bytes(edit)
        self.install("--web-port", "19424", "--publish", proposal["publish_id"], refused=True)
        self.assertEqual(self.declaration.read_bytes(), before)
        self.assertEqual(self.patch.read_bytes(), edit)

    def test_adopted_installation_keeps_manifests_and_refuses_branch_staging(self):
        public = self.workspace / "packages/radio"
        prior = public / "prior/lane.toml"
        prior.parent.mkdir(parents=True, mode=0o700)
        prior.write_text('id = "radio"\n')
        result = self.install()
        self.assertEqual(prior.read_text(), 'id = "radio"\n')
        self.assertTrue(Path(result["manifest_path"]).is_file())
        # The pre-publisher installer must open this directory before
        # staging a package or writing any station configuration.
        with self.assertRaises(OSError):
            os.close(os.open(public, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW))
        before = self.declaration.read_bytes()
        public.unlink()
        public.symlink_to(self.base)
        self.install(refused=True)
        self.assertEqual(self.declaration.read_bytes(), before)

    def test_interrupted_adoption_resumes_only_an_exact_publisher_link(self):
        public = self.workspace / "packages/radio"
        prior = public / "prior/lane.toml"
        prior.parent.mkdir(parents=True, mode=0o700)
        prior.write_text('id = "radio"\n')
        archive = public.with_name(".radio.previous")
        archive.mkdir()
        self.install(refused=True)
        archive.rmdir()
        for other in ("radio", "./.radio.previous", str(archive), archive.name):
            archive.symlink_to(other)
            self.install(refused=True)
            self.assertEqual(os.readlink(archive), other)
            self.assertFalse(self.declaration.exists())
            archive.unlink()
        # Reproduce the state after activation, before exchanging names.
        self.install()
        active_inode = self.declaration.stat().st_ino
        public.unlink()
        archive.rename(public)
        archive.symlink_to(archive.name)
        self.assertFalse(self.install()["changed"])
        self.assertEqual(self.declaration.stat().st_ino, active_inode)
        self.assertEqual(os.readlink(public), archive.name)
        self.assertEqual(prior.read_text(), 'id = "radio"\n')
        self.assertFalse(self.install()["changed"])

    def test_unchanged_upgrade_finishes_only_the_pending_directory_exchange(self):
        public = self.workspace / "packages/radio"
        prior = public / "prior/lane.toml"
        prior.parent.mkdir(parents=True, mode=0o700)
        prior.write_text('id = "radio"\n')
        result = self.install()
        manifest = Path(result["manifest_path"])
        archive = public.with_name(".radio.previous")
        key = self.workspace / "secrets/lane-webhooks/radio/cue/signing"

        def snapshot():
            return [(p.stat().st_ino, p.read_bytes()) for p in
                    (self.declaration, self.patch, manifest, prior, key)]

        live = snapshot()
        for marker in (False, True):
            with self.subTest(marker=marker):
                # Stop just after activating the declaration or just before
                # the exchange with the archive's self-link.
                public.unlink()
                archive.rename(public)
                if marker:
                    archive.symlink_to(archive.name)
                self.assertFalse(json.loads(self.upgrade("--dry-run"))["changed"])
                self.assertFalse(public.is_symlink())
                self.assertEqual(archive.is_symlink(), marker)
                self.assertIn("already", self.upgrade())
                self.assertEqual(os.readlink(public), archive.name)
                self.assertEqual(snapshot(), live)
                link = public.lstat().st_ino
                self.assertIn("already", self.upgrade())
                self.assertEqual(public.lstat().st_ino, link)
                self.assertEqual(snapshot(), live)

    def test_operator_disable_wins_even_with_fresh_preview(self):
        self.install()
        edit = "enabled = false\n" + self.declaration.read_text()
        self.declaration.write_text(edit)
        plan = self.install("--dry-run")
        self.install("--publish", plan["publish_id"], refused=True)
        self.assertEqual(self.declaration.read_text(), edit)

    def test_installation_cable_ids_and_guest_routing(self):
        from models import LiveConfig
        from radio_script_desk_case import STATION

        config = self.multi_channel_station(STATION.replace("host-a", "review-1").replace(
            "[participants]", '[participants]\nstandby_hosts = ["relief-e", "host-b"]',
        ))
        LiveConfig(config.parent).reload_strict()
        self.install("--data-dir", str(config.parent), "--review-to", "group:evening-desk.in.dispatch_one")
        cables = tomllib.loads(self.patch.read_text())["cables"]
        self.assertEqual(len({c["id"] for c in cables}), len(cables))
        routes = {c["from"]: c["to"] for c in cables}
        self.assertEqual(routes["addon:radio/radio.out.panel-guest-c"], "keeper:guest-c.in.inbox")
        self.assertEqual(routes["addon:radio/radio.out.script-review-1"], "keeper:review-1.in.inbox")
        self.assertEqual(routes["addon:radio/radio.out.script-relief-e"], "keeper:relief-e.in.inbox")

    def test_review_output_is_installed_and_manual_rewiring_survives(self):
        from radio_script_desk_case import STATION

        config = self.multi_channel_station(STATION)
        args = ("--data-dir", str(config.parent), "--review-to", "group:evening-desk.in.dispatch_one")
        res = self.install(*args)
        installed = Path(res["manifest_path"])
        self.assertTrue((installed.parent / "script_desk.py").is_file())
        manifest = tomllib.loads(installed.read_text())
        self.assertIn("radio_script_review", manifest["world"]["tools"]["export"])
        self.assertIn("script_review", manifest["world"]["outputs"])
        patch_path = Path(res["patch_path"])
        cables = tomllib.loads(patch_path.read_text(encoding="utf-8"))["cables"]
        endpoints = {c["from"]: c["to"] for c in cables}
        self.assertEqual(endpoints["addon:radio/radio.out.script_review"], "group:evening-desk.in.dispatch_one")
        self.assertEqual(endpoints["addon:radio/radio.out.script-host-a"], "keeper:host-a.in.inbox")

        rewired = patch_path.read_text().replace("group:evening-desk.in.dispatch_one", "keeper:another.in.inbox")
        patch_path.write_text(rewired, encoding="utf-8")
        again = self.install(*args)
        self.assertTrue(again["patch_preserved"])
        self.assertEqual(patch_path.read_text(), rewired)
        self.assertEqual(again["digest"], res["digest"])

    def test_immutable_installer_contains_audio_resolver_and_receiver(self):
        cfg = self.multi_channel_station(MULTI_CHANNEL_TOML + RECORDINGS)
        result = self.install("--data-dir", str(cfg.parent))
        installed = Path(result["manifest_path"]).parent
        self.assertEqual(installed.name, result["digest"])
        for name in ("listening.py", "site/listening.js", "site/mixer.js"):
            with self.subTest(file=name):
                asset = installed / name
                self.assertTrue(asset.is_file())
                self.assertFalse(asset.is_symlink())
                self.assertEqual(asset.read_bytes(), (self.repo / "addons/radio" / name).read_bytes())

    def test_installer_wires_newsroom_desk_and_standby_outputs(self):
        from test_radio_realtime_ops import STATION_TOML

        config = self.multi_channel_station(STATION_TOML)
        preview = self.install("--data-dir", str(config.parent), "--dry-run")
        self.assertTrue({"desk-news-cal", "desk-news-ed", "mic-relief-e"} <= set(preview["webhooks"]))
        self.assertFalse(self.declaration.exists())
        self.assertFalse(self.patch.exists())

    def test_package_ships_every_radio_module_that_a_shipped_module_imports(self):
        # A missing module stops the installed worker at import time, and the CLI start below
        # loads only the receiver. Read imports from the source so lazy imports count too.
        # The worker finds its own folder before addons/, where the installer ships only protocol.py.
        package = Path(self.install()["manifest_path"]).parent
        discovered = {file.name for file in package.glob("*.py") if file.is_file()}
        self.assertIn("worker.py", discovered)
        self.assertIn("protocol.py", discovered)
        shipped = {RADIO_DIR / name for name in discovered - {"protocol.py"}}
        shipped.add(RADIO_DIR.parent / "protocol.py")
        for source in shipped:
            self.assertTrue(filecmp.cmp(source, package / source.name, shallow=False), source.name)
        pending, reached = sorted(shipped), set()
        while pending:
            source = pending.pop()
            if source in reached:
                continue
            reached.add(source)
            for node in ast.walk(ast.parse(source.read_text(encoding="utf-8"))):
                if isinstance(node, ast.Import):
                    modules = [alias.name for alias in node.names]
                elif isinstance(node, ast.ImportFrom) and node.level == 0 and node.module:
                    modules = [node.module]
                else:
                    continue
                for module in modules:
                    found = [folder / f"{module.split('.')[0]}.py" for folder in (RADIO_DIR, RADIO_DIR.parent)]
                    pending.extend(found[:1] if found[0].is_file() else [path for path in found[1:] if path.is_file()])
        self.assertEqual({path.relative_to(RADIO_DIR.parent) for path in reached - shipped}, set())

    def test_packaging_takes_tracked_files_and_refuses_symlinks(self):
        new_py = self.repo / "addons/radio/new_helper.py"
        new_ui = self.repo / "addons/radio/site/new_widget.js"
        new_py.write_text("VALUE = 1\n", encoding="utf-8")
        new_ui.write_text("export const ready = true;\n", encoding="utf-8")
        self.git("add", "addons/radio/new_helper.py", "addons/radio/site/new_widget.js")
        self.git("commit", "-qm", "Add radio module and UI asset")
        self.git("push", "-q", "origin", "main")
        # A tool cache and an uncommitted file stay out and do not block a publish.
        cache = self.repo / "addons/radio/site/.ruff_cache/0.15.5/entry"
        cache.parent.mkdir(parents=True)
        cache.write_text("cache\n", encoding="utf-8")
        (self.repo / "addons/radio/scratch.py").write_text("DRAFT = 1\n", encoding="utf-8")
        result = self.install()
        pkg_dir = Path(result["manifest_path"]).parent
        self.assertTrue((pkg_dir / "new_helper.py").is_file())
        self.assertTrue((pkg_dir / "site/new_widget.js").is_file())
        skill = pkg_dir / "skills/radio/SKILL.md"
        named = set(re.findall(r"references/[a-z-]+\.md", skill.read_text(encoding="utf-8")))
        shipped = {f"references/{path.name}" for path in (skill.parent / "references").glob("*.md")}
        self.assertTrue(named)
        self.assertEqual(named, shipped)
        self.assertFalse((pkg_dir / "README.md").exists())
        self.assertFalse((pkg_dir / "VOICE-MODELS.md").exists())
        self.assertFalse((pkg_dir / "site/.ruff_cache").exists())
        self.assertFalse((pkg_dir / "scratch.py").exists())
        # A file dropped only from the index is still on main, so publication stops.
        self.git("rm", "-q", "--cached", "addons/radio/new_helper.py")
        plan = self.install("--dry-run")
        self.assertIn("new_helper.py", self.refusal("--publish", plan["publish_id"]))
        self.git("add", "addons/radio/new_helper.py")
        symlink = self.repo / "addons/radio/bad_link.py"
        symlink.symlink_to(new_py)
        self.git("add", "addons/radio/bad_link.py")
        self.assertIn("symlink", self.refusal("--dry-run").lower())

    def current_source_stamp(self) -> str:
        record = json.loads(subprocess.check_output(
            ["sh", "scripts/lib/radio-source-id.sh", "."], cwd=self.repo, env=self.env, text=True,
        ))
        changed_at = "unknown" if record["changed_at"] is None else str(record["changed_at"])
        return f"{record['source']}@{changed_at}"

    def program(self, name: str, greeting: str, *, source_id: str | None = None) -> str:
        path = self.base / "bin" / name
        path.parent.mkdir(exist_ok=True)
        stamp = self.current_source_stamp() if source_id is None else source_id
        if stamp:
            source_branch = (
                'if [ "${1:-}" = "--source-id" ]; then\n'
                f"  printf '%s\\n' {shlex.quote(stamp)}\n"
                "  exit 0\n"
                "fi\n"
            )
        else:
            source_branch = (
                'if [ "${1:-}" = "--source-id" ]; then\n'
                f"  printf 'usage: %s\\n' {shlex.quote(name)} >&2\n"
                "  exit 2\n"
                "fi\n"
            )
        path.write_text(f"#!/bin/sh\n{source_branch}cat <<'NAMES'\n{greeting}\nNAMES\n", encoding="utf-8")
        path.chmod(0o755)
        return str(path)

    def _advance_during_staging(self, *, upgrade: bool) -> None:
        decide = self.program("masc-radio-decide", clock_model.names_line())
        recording = self.program("masc-radio-recording", recording_decider.names_line())
        flags = ("--decide", decide, "--recording", recording)
        self.install(*flags)

        def installed() -> tuple[tuple[bytes, int], ...]:
            return tuple((p.read_bytes(), p.stat().st_ino) for p in (self.declaration, self.patch))

        previous = installed()
        original = self.git("rev-parse", "HEAD")
        # Only a bundled program changes. All staged package files still match
        # the second commit, unlike an ordinary edit of a Python worker.
        self.git("switch", "-qc", "next")
        source = self.repo / "bin/masc_radio_decide.ml"
        source.parent.mkdir(exist_ok=True)
        source.write_text("let revision = 2\n", encoding="utf-8")
        self.git("add", "bin/masc_radio_decide.ml")
        self.git("commit", "-qm", "Revise just the clock decision")
        next_commit = self.git("rev-parse", "HEAD")
        self.git("switch", "-q", "main")
        self.git("push", "-q", "origin", "next:refs/heads/main")

        # The first greeting is the preview. The second comes after staging
        # and before admission under the installation lock.
        previewed = shlex.quote(str(self.base / "previewed"))
        advance = shlex.join(["git", "-C", str(self.repo), "merge", "--ff-only", "-q", next_commit])
        with Path(decide).open("a", encoding="utf-8") as program:
            program.write(f"if test -f {previewed}; then {advance} >/dev/null; else : > {previewed}; fi\n")
        if upgrade:
            error = self.upgrade(*flags, refused=True)
        else:
            plan = self.install(*flags, "--dry-run")
            self.assertEqual(self.git("rev-parse", "HEAD"), original)
            error = self.refusal(*flags, "--publish", plan["publish_id"])
        self.assertEqual(self.git("rev-parse", "HEAD"), next_commit)
        self.assertIn("HEAD changed during staging", error)
        self.assertEqual(installed(), previous)

        fresh = ("--decide", self.program("new-clock", clock_model.names_line()),
                 "--recording", self.program("new-recording", recording_decider.names_line()))
        self.assertIn("Published", self.upgrade(*fresh))
        live = Path(tomllib.loads(self.declaration.read_text())["manifest_path"]).parent
        self.assertEqual(subprocess.check_output([live / "masc-radio-decide", "--source-id"],
                                                 text=True).strip(), self.current_source_stamp())

    def test_publication_cannot_mix_the_previewed_programs_with_a_new_revision(self):
        self._advance_during_staging(upgrade=False)

    def test_upgrade_cannot_mix_the_previewed_programs_with_a_new_revision(self):
        self._advance_during_staging(upgrade=True)

    def test_a_package_keeps_its_native_sender_and_refuses_a_changed_or_incompatible_one(self):
        preview = self.install("--dry-run")
        # Even a replacement giving identical answers changes the package.
        with self.companion_probe(""):
            self.assertIn("--publish", self.refusal("--publish", preview["publish_id"]))
        self.assertFalse(self.declaration.exists())
        package = Path(self.install("--publish", preview["publish_id"])["manifest_path"]).parent
        command = tomllib.loads((package / "lane.toml").read_text())["command"]
        shipped = package / command[command.index("--patchbay-worker") + 1]
        self.assertEqual(shipped.parent, package)
        self.assertFalse(shipped.samefile(self.companion))
        for reply in ('{"radio_patchbay": true}', '{"radio_patchbay": 1, "radio_patchbay": 1}'):
            with self.subTest(reply=reply), self.companion_probe(f"echo '{reply}'\nexit 0") as original:
                self.assertIn("protocol", self.refusal("--dry-run"))
                self.assertTrue(filecmp.cmp(shipped, original, shallow=False))
        self.assertTrue(os.access(shipped, os.X_OK))

    def test_a_valid_greeting_cannot_authorize_a_different_worker_command(self):
        source = (self.repo / "addons/radio/lane.toml").read_text()
        plan = station_plan("", program=self.installer, action="publish", source=source,
                            command=tomllib.loads(source)["command"])
        # This is a complete plan for another command. The station has never
        # approved that command with its own base path and options.
        reply = shlex.quote(json.dumps(plan))
        with self.companion_probe(f"""if [ "$2" = --plan ]; then
    cat >/dev/null
    printf '%s\\n' {reply}
    exit 0
fi"""):
            self.assertIn("command or bindings", self.refusal())
        self.assertFalse(self.declaration.exists())
        self.assertFalse(self.patch.exists())

    def test_a_worker_cannot_swap_its_executable_while_answering(self):
        station = self.multi_channel_station(SCRIPTED_STATION_TOML)
        self.write_review_patch()
        options = ["--data-dir", str(station.parent), "--presenter-review", "script_verdict"]
        releases = self.workspace / "packages/.radio.published"
        # The first routes request runs in staging. The second checks the
        # promoted package before the declaration can point at it.
        for phase, promoted in (("--protocol", False), ("--plan", False), ("--routes", False), ("--routes", True)):
            with self.subTest(phase=phase, promoted=promoted):
                marker = self.base / f"replaced-{phase}-{promoted}"
                armed = marker.with_suffix(".armed")
                if not promoted:
                    armed.touch()
                trigger = shlex.quote(str(armed))
                # The genuine program supplies a valid reply after its
                # pathname has been replaced with a different executable.
                with self.companion_probe(f"""if [ "$2" = {phase} ]; then
    if [ -f {trigger} ]; then
        printf '#!/bin/sh\\nexit 47\\n' > "$0.next"
        chmod 700 "$0.next"
        mv "$0.next" "$0"
        printf '%s' "$0" > {shlex.quote(str(marker))}
    else
        : > {trigger}
    fi
fi"""):
                    reason = self.refusal(*options)
                replaced = Path(marker.read_text())
                self.assertEqual(replaced.name, "masc-addon-worker")
                self.assertEqual(replaced.parent.parent == releases, promoted)
                self.assertIn("masc-addon-worker", reason)
                self.assertIn("changed", reason)
                self.assertFalse(self.declaration.exists())
                self.assertFalse(self.patch.exists())

    def test_a_valid_probe_cannot_add_untracked_package_inputs(self):
        for phase in ("--protocol", "--plan"):
            with self.subTest(phase=phase):
                with self.companion_probe(f"""if [ "$2" = {phase} ]; then
    mkdir -p extras
    printf 'untracked\\n' > extras/untracked.txt
fi"""):
                    for flags in (["--dry-run"], []):
                        self.assertIn("extras/untracked.txt", self.refusal(*flags))
                self.assertFalse(self.declaration.exists())
                self.assertFalse(self.patch.exists())
                self.assertFalse((self.workspace / "packages").exists())

    def test_route_queries_cannot_change_the_previewed_or_promoted_package(self):
        station = self.multi_channel_station(SCRIPTED_STATION_TOML)
        self.write_review_patch()
        flags = ["--data-dir", str(station.parent), "--presenter-review", "script_verdict"]
        for promoted, target in ((False, "worker.py"), (True, "lane.toml")):
            with self.subTest(promoted=promoted):
                armed = self.base / f"armed-{target}"
                changed = self.base / f"changed-{target}"
                if not promoted:
                    armed.touch()
                trigger = shlex.quote(str(armed))
                with self.companion_probe(f"""test ./patchbay.toml -ef "$(dirname "$0")/patchbay.toml"
if [ "$2" = --routes ]; then
    if [ -f {trigger} ]; then
        printf '\\n# modified by probe\\n' >> {target}
        pwd > {shlex.quote(str(changed))}
    else
        : > {trigger}
    fi
fi"""):
                    reason = self.refusal(*flags, *([] if promoted else ["--dry-run"]))
                altered = Path(changed.read_text().strip())
                self.assertEqual(altered.parent == self.workspace / "packages/.radio.published", promoted)
                self.assertIn("package changed", reason)
                self.assertFalse(self.declaration.exists())
                self.assertFalse(self.patch.exists())

    def test_unchanged_package_must_still_have_a_runnable_companion(self):
        current = self.install("--no-youtube")
        folder = Path(current["manifest_path"]).parent
        worker = folder / "masc-addon-worker"
        self.git("fetch", "-q", "origin")
        before = self.declaration.read_bytes(), self.patch.read_bytes(), worker.read_bytes()
        for mode in (0o600, 0o722):
            with self.subTest(mode=oct(mode)):
                worker.chmod(mode)
                self.assertIn("masc-addon-worker", self.refusal("--no-youtube"))
                self.assertIn("masc-addon-worker", self.upgrade(refused=True))
                self.assertEqual((self.declaration.read_bytes(), self.patch.read_bytes(), worker.read_bytes()), before)
        worker.chmod(0o700)
        self.assertIn("already", self.upgrade())

    def test_reusing_a_package_requires_owned_files_and_directories(self):
        folder = Path(self.install()["manifest_path"]).parent
        self.git("fetch", "-q", "origin")
        before = self.declaration.read_bytes(), self.patch.read_bytes()
        for path in (folder / "worker.py", folder / "skills", folder / "skills/radio/SKILL.md"):
            with self.subTest(path=path):
                previous = path.stat().st_mode & 0o777
                try:
                    path.chmod(previous | 0o022)
                    self.assertIn(str(path), self.refusal())
                    self.assertIn(str(path), self.upgrade(refused=True))
                    self.assertEqual((self.declaration.read_bytes(), self.patch.read_bytes()), before)
                finally:
                    path.chmod(previous)
        self.assertIn("already", self.upgrade())

    def test_a_package_runs_the_programs_it_was_published_with(self):
        command = tomllib.loads(Path(self.install()["manifest_path"]).read_text())["command"]
        self.assertFalse({"--decide", "--recording"} & set(command))
        flags = ("--decide", self.program("masc-radio-decide", clock_model.names_line()),
                 "--recording", self.program("masc-radio-recording", recording_decider.names_line()))
        plan = self.install(*flags, "--dry-run")
        package = Path(self.install(*flags, "--publish", plan["publish_id"])["manifest_path"]).parent
        command = tomllib.loads((package / "lane.toml").read_text())["command"]
        self.assertEqual(command[command.index("--decide"):][:4],
                         ["--decide", "./masc-radio-decide", "--recording", "./masc-radio-recording"])
        for name in ("masc-radio-decide", "masc-radio-recording"):
            self.program(name, "another build")
        for flag, knows in (("--decide", clock_model.same_names), ("--recording", recording_decider.same_names)):
            # MASC starts a worker inside its package.
            said = subprocess.check_output([command[command.index(flag) + 1]], cwd=package, text=True)
            self.assertTrue(knows(said))

    def test_publish_and_upgrade_record_the_worker_interpreter_without_starting_it(self):
        from worker import build_parser

        marker = self.base / "interpreter-started"
        interpreter = self.installer.parent / "python3"
        interpreter.write_text(f"#!/bin/sh\n: > {shlex.quote(str(marker))}\nexit 1\n")
        interpreter.chmod(0o700)
        interpreter.with_name("python").symlink_to(interpreter.name)

        data = self.multi_channel_station().parent
        music, media, voices, soloist = [data / name for name in ("music", "media", "models", "soloist")]
        for folder in (music, media, voices, soloist, soloist / "data"):
            folder.mkdir(mode=0o700)
        shutil.copy2(interpreter, soloist / "soloist")
        speech, music_token = data / "voice.key", data / "music.key"
        for key in (speech, music_token):
            key.write_bytes(b"fixture")
            key.chmod(0o600)
        # Exercise the receiver, guest, speaker and audio options together.
        # Launching any of the configured programs would touch the marker.
        args = ["--data-dir", str(data), "--music-dir", str(music), "--media-dir", str(media),
                "--web-port", "19424", "--local-port", "19425", "--origin", "https://radio.example.org",
                "--ffmpeg", str(interpreter), "--elevenlabs-key-file", str(speech),
                "--dialogue-model", "runtime", "--dialogue-chime", "--prepare-panel", "--runtime-tts",
                "--voice-python", str(interpreter), "--voice-model-dir", str(voices),
                "--apple-music-token-file", str(music_token), "--spotify-soloist", str(soloist),
                "--local-channel", "main"]
        preview = self.install(*args, "--dry-run")
        first = Path(self.install(*args, "--publish", preview["publish_id"])["manifest_path"])
        # Reproduce the installed layout before packages carried a wiring
        # policy and roster. Use its on-disk digest contract as an independent
        # input to the new publisher, with all other package bytes intact.
        omitted = ("patchbay.toml", "radio-ports.toml", "radio-retention.toml", "recording-approval.sql")
        moved = self.earlier_package(self.declaration, first, omitted)
        original = tomllib.loads(self.declaration.read_text())
        self.assertEqual(original["manifest_path"], str(moved))
        cables = self.patch.read_bytes()
        self.release("Upgrade with the same interpreter")
        self.assertIn("Published", self.upgrade())
        updated = tomllib.loads(self.declaration.read_text())
        second = Path(updated["manifest_path"])
        self.assertNotEqual(moved, second)
        self.assertEqual(updated["webhooks"], original["webhooks"])
        self.assertEqual(self.patch.read_bytes(), cables)
        for name in omitted:
            self.assertFalse((moved.parent / name).exists())
            self.assertTrue((second.parent / name).is_file())
        commands = [tomllib.loads(manifest.read_text())["command"] for manifest in (moved, second)]
        self.assertEqual(commands[0], commands[1])
        self.assertEqual(commands[1][0], str(interpreter))
        command = commands[1]
        worker_args = [arg.replace("{max_reply_bytes}", "524288") for arg in command[command.index("worker.py") + 1:]]
        parser = build_parser()
        base_args = ["--state-dir", "{state_dir}", "--base-path", str(self.base), "--masc-port", "8935",
                     "--patchbay-worker", "./masc-addon-worker"]
        self.assertEqual(parser.parse_args(worker_args), parser.parse_args([*base_args, *args]))
        self.assertFalse(marker.exists())

    def test_a_program_that_the_worker_would_refuse_is_not_published(self):
        for flag, name, valid_greeting in (
            ("--decide", "masc-radio-decide", clock_model.names_line()),
            ("--recording", "masc-radio-recording", recording_decider.names_line()),
        ):
            with self.subTest(name):
                other = self.program(name, '{"names":{"key":["left"]}}')
                for mode in (["--dry-run"], []):
                    self.assertIn(f"{name} names other keys", self.refusal(flag, other, *mode))
                stale = self.program(name, valid_greeting, source_id="0" * 40 + "@1")
                for mode in (["--dry-run"], []):
                    self.assertIn(f"{name} was built from radio source {'0' * 40}", self.refusal(flag, stale, *mode))
                legacy = self.program(name, valid_greeting, source_id="")
                for mode in (["--dry-run"], []):
                    self.assertIn(f"{name} does not report a valid radio source ID", self.refusal(flag, legacy, *mode))
                Path(other).chmod(0o644)
                self.assertIn("Pass the one built from the commit you publish", self.refusal(flag, other))
        # The worker runs the copy. A program that reads a file beside it answers only where it was built.
        leans = Path(self.program("masc-radio-decide", ""))
        leans.with_name("names").write_text(clock_model.names_line())
        leans.write_text('#!/bin/sh\ncat "$(dirname "$0")/names"\n')
        self.assertIn("masc-radio-decide names other keys", self.refusal("--decide", str(leans)))
        self.assertFalse(self.declaration.exists())

    def test_ffmpeg_preserves_stable_homebrew_bin_path_instead_of_cellar_version(self):
        prefix = self.base / "homebrew"
        cellar_bin = prefix / "Cellar/ffmpeg/8.0.1_4/bin"
        stable_bin = prefix / "bin"
        cellar_bin.mkdir(parents=True)
        stable_bin.mkdir(parents=True)
        real_ffmpeg = cellar_bin / "ffmpeg"
        real_ffmpeg.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
        real_ffmpeg.chmod(0o755)
        stable_ffmpeg = stable_bin / "ffmpeg"
        stable_ffmpeg.symlink_to(Path("..") / "Cellar/ffmpeg/8.0.1_4/bin/ffmpeg")

        for arg in (str(stable_ffmpeg), str(real_ffmpeg)):
            result = self.install("--ffmpeg", arg)
            command = tomllib.loads(Path(result["manifest_path"]).read_text())["command"]
            recorded = command[command.index("--ffmpeg") + 1]
            self.assertEqual(recorded, str(stable_ffmpeg))
            self.assertNotIn("Cellar", recorded)

        # Bare executable name resolves through PATH without dereferencing into Cellar.
        old_path = self.env.get("PATH", "")
        self.env["PATH"] = f"{stable_bin}{os.pathsep}{old_path}"
        try:
            result = self.install("--ffmpeg", "ffmpeg")
        finally:
            self.env["PATH"] = old_path
        command = tomllib.loads(Path(result["manifest_path"]).read_text())["command"]
        recorded = command[command.index("--ffmpeg") + 1]
        self.assertEqual(recorded, str(stable_ffmpeg))
        self.assertNotIn("Cellar", recorded)


    def test_voice_python_in_a_homebrew_cellar_venv_keeps_its_venv_path(self):
        prefix = self.base / "homebrew"
        base_python = prefix / "Cellar/python/3.12.8/bin/python3"
        base_python.parent.mkdir(parents=True)
        base_python.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
        base_python.chmod(0o755)
        (prefix / "bin").mkdir()
        (prefix / "bin/python3").symlink_to(Path("..") / "Cellar/python/3.12.8/bin/python3")
        venv = prefix / "Cellar/voicetool/1.0/libexec"
        (venv / "bin").mkdir(parents=True)
        (venv / "pyvenv.cfg").write_text(f"home = {base_python.parent}\n", encoding="utf-8")
        venv_python = venv / "bin/python3"
        venv_python.symlink_to(base_python)

        result = self.install("--voice-python", str(venv_python))
        command = tomllib.loads(Path(result["manifest_path"]).read_text())["command"]
        self.assertEqual(command[command.index("--voice-python") + 1], str(venv_python))


class StationInstallationTests(TimedPublicationTest):
    def test_wake_modes_do_not_assign_roles_or_grant_access(self):
        rules = (RADIO_DIR / "patchbay.toml").read_text()
        altered = rules.replace('mic = "now"', 'mic = "steer"').replace('panel = "now"', 'panel = "carry"')
        plan = station_plan(SAMPLE_STATION_TOML, policy=altered)
        cables = {c["id"]: c for c in plan["added_cables"]}
        hooks = {h["id"]: h for h in tomllib.loads(plan["webhooks"])["webhooks"]}
        self.assertEqual(cables["mic-host-b"]["wake"], "steer")
        self.assertNotIn("fork", hooks["mic-host-b"])
        self.assertEqual(cables["panel-host-b"]["wake"], "carry")
        self.assertEqual(hooks["panel-host-b"]["fork"], {"kind": "radio_panel", "guest": "host-b"})
        for bad in (rules.replace('mic = "now"', 'mic = "later"'), rules.replace('"cue"', '"cue", "cue"'),
                    rules.replace('script_review = "now"', 'extra = "now"'), rules + 'extra = "now"\n'):
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                station_plan(SAMPLE_STATION_TOML, policy=bad)

    def test_manifest_edits_only_the_two_existing_root_keys(self):
        source = '''note = """
[not-a-table]
id = "inside-basic-multiline"
"""
''' + """literal = '''
[also-not-a-table]
command = ["inside-literal"]
'''
"id" = "radio"
'command' = [
  "python3",
  "worker.py",
]
[world.outputs.cue]
[world.outputs.requests]
[world.outputs.request_received]
[world.outputs.programme_ended]
[world.outputs.script_review]
[outputs.main]
id = "keep-subtable-id"
command = ["keep-subtable-cmd"]
"""
        argv = ["/venv/bin/python", "-B", "worker.py", "--installation", "evening"]
        def render(template):
            return station_plan("", installation="evening", action="publish", command=argv, source=template)

        result = render(source)
        self.assertEqual(tomllib.loads(result["manifest"]),
                         {**tomllib.loads(source), "id": "evening", "command": argv})
        for damaged in (source.replace('"id" = "radio"', ""), source.replace("'command'", "'another_key'"),
                        source.replace("[world.outputs.cue]", "[world.outputs.unknown]")):
            with self.subTest(damaged=damaged), self.assertRaises(ValueError):
                render(damaged)

    def station(self, settings: str = SAMPLE_STATION_TOML) -> tuple[PublishTests, Path, list[str]]:
        pub = publisher(self)
        config = pub.multi_channel_station(settings)
        options = [
            "--data-dir", str(config.parent), "--web-port", "19424", "--local-port", "19425",
            "--origin", "https://radio.example.org", "--local-channel", "main",
        ]
        return pub, config, options

    def test_installer_stages_multichannel_package_and_patchbay_cables(self):
        pub, _, options = self.station()
        res = pub.install(*options)
        self.assertEqual(res["channels"], ["main", "cinema"])
        self.assertIn("mic-host-a", res["webhooks"])
        self.assertIn("mic-host-b", res["webhooks"])
        self.assertIn("panel-guest-c", res["webhooks"])
        self.assertIn("cue", res["webhooks"])
        self.assertIn("requests", res["webhooks"])

        # Generated TOML files must parse cleanly and be owner-only (0600)
        decl_path = Path(res["declaration_path"])
        patch_path = Path(res["patch_path"])
        manifest_path = Path(res["manifest_path"])
        for p in (decl_path, patch_path, manifest_path):
            self.assertEqual(p.stat().st_mode & 0o077, 0)
        decl = tomllib.loads(decl_path.read_text(encoding="utf-8"))
        patch = tomllib.loads(patch_path.read_text(encoding="utf-8"))
        manifest = tomllib.loads(manifest_path.read_text(encoding="utf-8"))
        self.assertTrue(decl["operator_authority"])
        self.assertIn("mic-host-a", manifest["world"]["outputs"])
        self.assertIn("panel-guest-c", manifest["world"]["outputs"])
        self.assertIn("--local-channel", manifest["command"])
        self.assertNotIn("--dialogue-model", manifest["command"])
        self.assertNotIn("--dialogue-chime", manifest["command"])
        cable_ids = {c["id"] for c in patch["cables"]}
        self.assertIn("mic-host-a", cable_ids)
        self.assertIn("mic-host-b", cable_ids)
        self.assertIn("panel-guest-c", cable_ids)
        self.assertIn("requests-host-a", cable_ids)

        package = manifest_path.parent
        for module in ("public_receiver.py", "receiver_breaks.py"):
            self.assertEqual((package / module).read_bytes(), (pub.repo / "addons/radio" / module).read_bytes())

        # Start the receiver CLI outside the checkout using only published files.
        if radio_web is not None:
            proc = subprocess.run(
                [sys.executable, "-B", str(package / "public_receiver.py"), "--help"],
                cwd=pub.base, env={**pub.env, "PYTHONPATH": ""},
                capture_output=True, text=True, timeout=15,
            )
            self.assertEqual(proc.returncode, 0, proc.stderr)
            for filename, _ in radio_web.STATIC_FILES.values():
                self.assertEqual((package / "site" / filename).read_bytes(),
                                 (pub.repo / "addons/radio" / "site" / filename).read_bytes())

        # Reinstalling identical bytes must not rewrite the live pair.
        before = [(p.read_bytes(), p.stat().st_ino) for p in (decl_path, patch_path)]
        repeat = pub.install(*options)
        self.assertEqual(repeat["digest"], res["digest"])
        self.assertFalse(repeat["changed"])
        self.assertEqual([(p.read_bytes(), p.stat().st_ino) for p in (decl_path, patch_path)], before)

        (package / "stray.txt").write_text("tamper", encoding="utf-8")
        self.assertIn("digest", pub.refusal(*options))
        self.assertEqual([(p.read_bytes(), p.stat().st_ino) for p in (decl_path, patch_path)], before)

    def test_failed_first_publish_does_not_move_a_live_manifest(self):
        pub, station, options = self.station(SCRIPTED_STATION_TOML)
        prior = pub.workspace / "packages/radio/prior/lane.toml"
        prior.parent.mkdir(mode=0o700, parents=True)
        prior.write_text('id = "radio"\n')
        original = prior.resolve(strict=True), prior.read_bytes(), prior.stat().st_ino

        def unchanged():
            self.assertEqual((prior.resolve(strict=True), prior.read_bytes(), prior.stat().st_ino), original)
            self.assertFalse(pub.declaration.exists())
            self.assertFalse(pub.patch.exists())

        # An existing empty signing key cannot be used or replaced.
        key = pub.workspace / "secrets/lane-webhooks/radio/cue/signing"
        key.parent.mkdir(mode=0o700, parents=True)
        key.touch(mode=0o600)
        self.assertIn("signing key", pub.refusal(*options))
        self.assertEqual(key.read_bytes(), b"")
        unchanged()
        key.unlink()

        # Change the station only in the last query, after the staged
        # routes and signing keys have already been checked.
        pub.write_review_patch()
        replacement = station.with_name("next.toml")
        edited = SCRIPTED_STATION_TOML.replace("host-a", "host-new")
        replacement.write_text(edited)
        replacement.chmod(0o600)
        move = shlex.join(["mv", str(replacement), str(station)])
        armed = shlex.quote(str(pub.base / "queried"))
        with pub.companion_probe(f"""if [ "$2" = --routes ]; then
    if [ -f {armed} ]; then {move}; else : > {armed}; fi
fi"""):
            refusal = pub.refusal(*options, "--presenter-review", "script_verdict")
        self.assertIn("roster changed during preparation", refusal)
        self.assertEqual(station.read_text(), edited)
        self.assertTrue(key.is_file())
        unchanged()
        retry = pub.install(*options)
        self.assertIn("mic-host-new", retry["webhooks"])
        self.assertNotIn("mic-host-a", retry["webhooks"])

    def test_publisher_resolves_main_inside_lock(self):
        pub, _, options = self.station()
        current = pub.git("rev-parse", "HEAD")
        pub.git("switch", "-qc", "next")
        pub.git("commit", "--allow-empty", "-qm", "New main")
        new = pub.git("rev-parse", "HEAD")
        pub.git("push", "-q", "origin", "next")
        pub.git("switch", "-q", "main")

        # The private remote advances main only if the publisher holds the
        # configuration lock at the moment Git requests the remote refs.
        serve = """
import fcntl, os, subprocess, sys
config, current, new, remote = sys.argv[1:]
fd = os.open(config, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
try:
    fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
except BlockingIOError:
    subprocess.run(["git", "--git-dir", remote, "update-ref", "refs/heads/main", new, current], check=True)
os.close(fd)
os.execlp("git", "git", "upload-pack", remote)
"""
        pub.git("config", "remote.origin.uploadpack", shlex.join([
            sys.executable, "-I", "-c", serve, str(pub.workspace / "config"), current, new,
        ]))
        self.assertIn("current origin/main", pub.refusal(*options))
        self.assertEqual(pub.git("--git-dir", str(pub.base / "remote.git"), "rev-parse", "main"), new)
        self.assertEqual(pub.git("rev-parse", "HEAD"), current)
        self.assertFalse(pub.declaration.exists())
        self.assertFalse(pub.patch.exists())

    def test_installed_dialogue_model_reaches_worker(self):
        from worker import build_parser

        pub, _, options = self.station()
        for model in ("runtime", "eleven_flash_v2_5", "eleven_v4_turbo"):
            with self.subTest(model=model):
                args = [*options, "--dialogue-model", model, "--dialogue-chime"]
                preview = pub.install(*args, "--dry-run")
                result = pub.install(*args, "--publish", preview["publish_id"])
                cmd = tomllib.loads(Path(result["manifest_path"]).read_text())["command"]
                argv = [arg.replace("{max_reply_bytes}", "524288") for arg in cmd[cmd.index("worker.py") + 1:]]
                parsed = build_parser().parse_args(argv)
                self.assertEqual(parsed.dialogue_model, model)
                self.assertTrue(parsed.dialogue_chime)

    def test_installer_opts_in_to_one_return_output_per_participant(self):
        pub, station, options = self.station()
        normal = pub.install(*options)
        self.assertFalse(any(b.startswith("return-") for b in normal["webhooks"]))
        declaration_path = Path(normal["declaration_path"])
        before = declaration_path.read_bytes()
        # A legal literal handle may equal the spelling chosen for a dotted handle.
        folded = binding_id("return", "guest.lower").removeprefix("return-")
        collision = SAMPLE_STATION_TOML.replace('["host-b", "guest-c"]', json.dumps(["guest.lower", folded]))
        station.write_text(collision)
        self.assertIn("Conflicting recipients", pub.refusal(*options, "--steer", "--dry-run"))
        station.write_text(SAMPLE_STATION_TOML)
        self.assertEqual(declaration_path.read_bytes(), before)
        plan = pub.install(*options, "--steer", "--dry-run")
        active = pub.install(*options, "--steer", "--publish", plan["publish_id"])
        self.assertEqual(active["declaration_path"], normal["declaration_path"])
        doc = tomllib.loads(Path(active["patch_path"]).read_text())
        manifest = tomllib.loads(Path(active["manifest_path"]).read_text())
        hooks = tomllib.loads(Path(active["declaration_path"]).read_text())["webhooks"]
        by_output = {row["output_id"]: row for row in hooks}
        for guest in ("guest-c", "host-b"):
            for output in (f"panel-{guest}", f"return-{guest}"):
                role = by_output[output]["fork"]
                self.assertEqual(role, {"kind": "radio_panel", "guest": guest})
                line, = (cable for cable in doc["cables"] if cable["id"] == output)
                self.assertEqual(line["to"], f"keeper:{role['guest']}.in.inbox")
        self.assertIn("request_received", manifest["world"]["outputs"])
        self.assertIn("programme_ended", manifest["world"]["outputs"])
        for ordinary in ("cue", "requests", "request_received", "programme_ended", "mic-host-b", "script-host-b",
                         "return-host-a"):
            self.assertNotIn("fork", by_output[ordinary])
        cues = [c for c in doc["cables"] if c["wake"] == "steer"]
        people = ["host-a", "host-b", "guest-c"]
        self.assertCountEqual([c["id"] for c in cues], ["return-" + h for h in people])
        for cue in cues:
            self.assertIn(cue["id"], active["webhooks"])
            self.assertIn(cue["id"], manifest["world"]["outputs"])
            self.assertEqual(cue["to"], f"keeper:{cue['id'][7:]}.in.inbox")
        self.assertTrue(all(c["wake"] == "now" for c in doc["cables"]
                            if c["id"].startswith(("panel-", "mic-"))))
        back = pub.install(*options, "--dry-run")
        restored = pub.install(*options, "--publish", back["publish_id"])
        self.assertEqual(normal["digest"], restored["digest"])

    def test_steer_upgrade_preserves_reviewers_and_return_routes_once(self):
        pub, _, options = self.station()
        result = pub.install(*options, "--review-to", "keeper:first.in.inbox")
        patch_path = Path(result["patch_path"])
        manual = patch_path.read_text().replace("keeper:first.in.inbox", "keeper:second.in.inbox")
        manual += '\n# Drain a return before replacing its receiver.\n[[cables]]\nid = "draining"\n'
        manual += 'from = "addon:radio/radio.out.return-host-a"\nto = "keeper:host-a.in.inbox"\n'
        manual += 'wake = "now"\nwhen = "any"\nexclude_actor = false\n'
        patch_path.write_text(manual)
        plan = pub.install(*options, "--steer", "--dry-run")
        self.assertEqual(patch_path.read_text(), manual)
        self.assertFalse(plan["patch_preserved"])
        published = pub.install(*options, "--steer", "--publish", plan["publish_id"])
        self.assertEqual(published["publish_id"], plan["publish_id"])
        self.assertEqual(published["added_cables"], plan["added_cables"])
        actual = patch_path.read_text()
        self.assertTrue(actual.startswith(manual))
        original = tomllib.loads(manual)["cables"]
        cables = tomllib.loads(actual)["cables"]
        self.assertEqual(cables[:len(original)], original)
        self.assertCountEqual([(c["from"], c["to"], c["wake"]) for c in cables[len(original):]], [
            ("addon:radio/radio.out.return-host-b", "keeper:host-b.in.inbox", "steer"),
            ("addon:radio/radio.out.return-guest-c", "keeper:guest-c.in.inbox", "steer"),
        ])
        # A return is selected by its role, even if its wake mode changes.
        policy = (RADIO_DIR / "patchbay.toml").read_text().replace('return = "steer"', 'return = "now"')
        more = station_plan(SAMPLE_STATION_TOML, policy=policy, patch=manual, steer=True)
        appended = tomllib.loads(more["patch"])["cables"][len(original):]
        self.assertEqual({c["id"]: c["wake"] for c in appended},
                         {"return-host-b": "now", "return-guest-c": "now"})
        repeat = pub.install(*options, "--steer", "--dry-run")
        self.assertTrue(repeat["patch_preserved"])
        self.assertFalse(repeat["changed"])
        self.assertEqual(patch_path.read_text(), actual)

        conflicting = manual.replace('id = "draining"', 'id = "return-host-b"')
        patch_path.write_text(conflicting)
        self.assertIn("return-host-b", pub.refusal(*options, "--steer", "--dry-run"))
        self.assertEqual(patch_path.read_text(), conflicting)

    def test_installer_preserves_venv_symlink_handles_dotted_names_and_clean_dry_run(self):
        dotted = SAMPLE_STATION_TOML.replace('"host-a"', '"dj.alpha"').replace('"guest-c"', '"Guest.Upper"')
        pub, cfg, options = self.station(dotted)
        venv_bin = pub.base / "fake-venv" / "bin"
        venv_bin.mkdir(parents=True, mode=0o700)
        venv_py = venv_bin / "python"
        venv_py.symlink_to(Path(sys.executable).resolve())
        args = [*options, "--python", str(venv_py)]

        # A grant may never silently use a case-folded Keeper identity.
        pub.install(*args, "--dry-run", refused=True)
        cfg.write_text(dotted.replace('"Guest.Upper"', '"guest.lower"'), encoding="utf-8")
        dry = pub.install(*args, "--dry-run")
        self.assertEqual(list(pub.workspace.iterdir()), [])
        res = pub.install(*args, "--publish", dry["publish_id"])
        self.assertEqual(res["digest"], dry["digest"])
        manifest = tomllib.loads(Path(res["manifest_path"]).read_text(encoding="utf-8"))
        declaration = tomllib.loads(Path(res["declaration_path"]).read_text(encoding="utf-8"))
        patch_doc = tomllib.loads(Path(res["patch_path"]).read_text(encoding="utf-8"))
        guest_line, = (cable for cable in patch_doc["cables"] if cable["to"] == "keeper:guest.lower.in.inbox")
        bound, = (item for item in declaration["webhooks"] if item["output_id"] == guest_line["id"])
        self.assertEqual(bound["fork"], {"kind": "radio_panel", "guest": "guest.lower"})
        self.assertEqual(manifest["command"][0], str(venv_bin.resolve() / "python"))
        for wh in res["webhooks"]:
            self.assertNotIn(".", wh)
            self.assertEqual(wh, wh.lower())
            self.assertLessEqual(len(wh), 63)

    def test_installer_rejects_injection_symlinks_and_bad_permissions(self):
        pub, cfg, options = self.station()
        for bad_slug in ("../escape", 'radio"\n[evil]', "RadioCaps", "a" * 65):
            with self.subTest(installation=bad_slug):
                self.assertIn("installation", pub.refusal(*options, "--installation", bad_slug))

        for bad_origin in ("http://public.example.org", "javascript:alert(1)", "https://user:pw@example.org"):
            with self.subTest(origin=bad_origin):
                self.assertIn("origin", pub.refusal("--data-dir", str(cfg.parent), "--origin", bad_origin))

        port = pub.command.index("--masc-port") + 1
        default = pub.command[port]
        for bad_port in ("0", "70000"):
            with self.subTest(port=bad_port):
                pub.command[port] = bad_port
                self.assertIn("masc-port", pub.refusal(*options))
        pub.command[port] = default

        link = pub.base / "link-data"
        link.symlink_to(cfg.parent)
        self.assertIn("symlink", pub.refusal("--data-dir", str(link)))
        empty = pub.base / "empty-data"
        empty.mkdir(mode=0o700)
        self.assertIn("station.toml", pub.refusal("--data-dir", str(empty), "--dry-run"))
        (empty / "station.toml").symlink_to(pub.base / "does-not-exist.toml")
        pub.install("--data-dir", str(empty), "--dry-run", refused=True)
        self.assertTrue((empty / "station.toml").is_symlink())

        other_cfg = pub.base / "other-cfg"
        preview = [*options, "--dry-run", "--config-dir", str(other_cfg)]
        dry = pub.install(*preview)
        self.assertEqual(Path(dry["declaration_path"]), other_cfg / "lane-addons/radio.toml")
        self.assertFalse(other_cfg.exists())
        other_cfg.mkdir(mode=0o700)
        other_cfg.chmod(0o775)
        self.assertIn("owner-controlled", pub.refusal(*preview))
        other_cfg.rmdir()
        other_cfg.symlink_to(pub.base)
        self.assertIn("symlink", pub.refusal(*preview))

        key_file = cfg.parent / "el.key"
        key_file.write_text("sk_test_1234567890", encoding="utf-8")
        key_file.chmod(0o644)
        self.assertIn("elevenlabs-key-file", pub.refusal(*options, "--elevenlabs-key-file", str(key_file)))

        self.assertEqual(list(pub.workspace.iterdir()), [])
        outside = pub.base / "outside"
        outside.mkdir(mode=0o700)
        (pub.workspace / "packages").symlink_to(outside)
        pub.install(*options, refused=True)
        self.assertEqual(list(outside.iterdir()), [])
        self.assertFalse(pub.declaration.exists())
        self.assertFalse(pub.patch.exists())


if __name__ == "__main__":
    unittest.main()
