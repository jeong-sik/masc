"""Exercise the actual publisher against a local Git remote and a private station."""
from __future__ import annotations

from contextlib import contextmanager
import ast
import filecmp
import hashlib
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
import clock_model  # noqa: E402
from models import binding_id  # noqa: E402
from radio_fixture import MULTI_CHANNEL_TOML, RADIO_DIR, RECORDINGS, publication_companion, station_plan  # noqa: E402
import patchbay_signal  # noqa: E402
from test_radio_web import SAMPLE_STATION_TOML, radio_web  # noqa: E402
import recording_decider  # noqa: E402

SCRIPTED_STATION_TOML = SAMPLE_STATION_TOML.replace("[station]", '[station]\nscript_delivery = "scripted"')


def publisher(case):
    """Give one test a private Git remote and workspace for publishing."""
    fixture = PublicationFixture()
    case.addCleanup(fixture.doCleanups)
    fixture.setUp()
    return fixture


class PublicationFixture(unittest.TestCase):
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


class PublishTests(PublicationFixture):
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
        greeting = subprocess.check_output([shipped, "radio-patchbay", "--protocol"],
                                           cwd=self.base, env=self.env, text=True, timeout=10)
        self.assertTrue(patchbay_signal.compatible(greeting))
        for reply in ('{"radio_patchbay": true}', '{"radio_patchbay": 7, "radio_patchbay": 7}',
                      '{"radio_patchbay": 1}', '{"radio_patchbay": 2}', '{"radio_patchbay": 3}',
                      '{"radio_patchbay": 4}', '{"radio_patchbay": 5}'):
            # An incompatible Patchbay greeting must fail even when all other readers agree.
            probe = ('if [ "$1" = radio-patchbay ] && [ "$2" = --protocol ]; then\n'
                     f'echo {shlex.quote(reply)}\nexit 0\nfi')
            with self.subTest(reply=reply), self.companion_probe(probe) as original:
                self.assertIn("radio-patchbay", self.refusal("--dry-run"))
                self.assertTrue(filecmp.cmp(shipped, original, shallow=False))
        self.assertTrue(os.access(shipped, os.X_OK))

    def test_a_patchbay_worker_missing_a_reader_cannot_replace_an_installed_station(self):
        active = self.install()
        package = Path(active["manifest_path"]).parent
        self.git("fetch", "-q", "origin")
        files = [self.declaration, self.patch, package / "lane.toml", package / "masc-addon-worker"]

        def installed():
            for path in files:
                with path.open("rb") as stream:
                    yield hashlib.file_digest(stream, "sha256").digest()

        def audience_probes():
            yield "radio-audience", "exit 2"
            for body in ('{"radio_audience":true}', '{"radio_audience":1,"radio_audience":1}',
                         '{"radio_archive":1}', '{"radio_audience":2}'):
                yield "radio-audience", f"echo {shlex.quote(body)}\nexit 0"

        previous = list(installed())
        releases = set(package.parent.iterdir())

        def probes():
            for command, field, version in (("radio-daily", "radio_daily", 1),
                                            ("radio-archive", "radio_archive", 3),
                                            ("radio-research", "radio_research", 1)):
                yield command, "exit 2"
                pair = f'"{field}": {version}'
                for body in (json.dumps({field: True}), "{" + pair + ", " + pair + "}",
                             json.dumps({field: version + 1})):
                    yield command, f"echo {shlex.quote(body)}\nexit 0"
            for obsolete in (1, 2):
                reply = json.dumps({"radio_archive": obsolete})
                yield "radio-archive", f"echo {shlex.quote(reply)}\nexit 0"
            yield "radio-patchbay", "echo '{\"radio_patchbay\":6}'\nexit 0"

        for command, response in (*probes(), *audience_probes()):
            # Every other command runs the real companion.
            with self.subTest(command=command, response=response), self.companion_probe(
                    f'if [ "$1" = {command} ] && [ "$2" = --protocol ]; then\n{response}\nfi'):
                for mode, attempt in (("preview", lambda: self.refusal("--dry-run")),
                                      ("publish", self.refusal), ("upgrade", lambda: self.upgrade(refused=True))):
                    with self.subTest(mode=mode):
                        self.assertIn(command, attempt())
                        self.assertEqual(list(installed()), previous)
                        self.assertEqual(set(package.parent.iterdir()), releases)
        self.assertIn("already", self.upgrade())

    def bulletin_reply(self, worker, command):
        return json.loads(subprocess.check_output(
            [worker, command, "--protocol"], cwd=self.base, env=self.env, timeout=10))

    def check_bulletin(self, package, command, *, field, version, documents):
        expected = {name: hashlib.sha256((package / name).read_bytes()).hexdigest() for name in documents}
        # Neither the working directory nor a new checkout supplies the reader's data.
        for name in documents:
            (self.base / name).write_bytes(b"# another edition\n")
        reply = self.bulletin_reply(package / "masc-addon-worker", command)
        self.assertIs(type(reply[field]), int)
        self.assertEqual(reply, {field: version, "sha256": expected})

        for name in documents:
            relative = f"addons/radio/{name}"
            path = self.repo / relative
            original = path.read_bytes()
            with self.subTest(changed=name):
                try:
                    # A comment changes the bytes while keeping the parsed TOML identical.
                    path.write_bytes(original + b"\n# another edition\n")
                    self.assertIn(command, self.refusal("--dry-run"))
                finally:
                    path.write_bytes(original)
            with self.subTest(missing=name):
                # The checkout still has the file. Only the staged package lacks it.
                self.git("rm", "-q", "--cached", relative)
                try:
                    self.assertIn(name, self.refusal("--dry-run"))
                finally:
                    self.git("add", relative)
            self.assertEqual(hashlib.sha256((package / name).read_bytes()).hexdigest(), expected[name])

    def test_bulletin_readers_identify_and_require_every_packaged_document(self):
        package = Path(self.install()["manifest_path"]).parent
        before = self.declaration.read_bytes(), self.patch.read_bytes()
        self.check_bulletin(package, "radio-weather", field="radio_weather", version=2,
                            documents=("weather-bulletin.toml", "weather-points.toml"))
        self.check_bulletin(package, "radio-traffic", field="radio_traffic", version=1,
                            documents=("traffic-bulletin.toml",))
        self.check_bulletin(package, "radio-news", field="radio_news", version=2,
                            documents=("news-sources.toml",))
        self.assertEqual((self.declaration.read_bytes(), self.patch.read_bytes()), before)

    def test_a_published_change_to_news_sources_requires_a_matching_reader_on_upgrade(self):
        package = Path(self.install()["manifest_path"]).parent
        sources = package / "news-sources.toml"
        before = self.declaration.read_bytes(), self.patch.read_bytes(), sources.read_bytes()
        releases = set(package.parent.iterdir())
        # The new document really belongs to the next release. Only the
        # compiled reader still has the previous edition.
        checkout = self.repo / "addons/radio" / sources.name
        checkout.write_bytes(sources.read_bytes() + b"\n# next edition\n")
        self.git("commit", "-qam", "Update news sources")
        self.git("push", "-q", "origin", "main")
        self.assertIn("radio-news", self.upgrade(refused=True))
        self.assertEqual((self.declaration.read_bytes(), self.patch.read_bytes(), sources.read_bytes()), before)
        self.assertEqual(set(package.parent.iterdir()), releases)

    def test_bulletin_probes_refuse_old_readers_wrong_replies_and_changed_documents(self):
        def answer(value):
            return f"printf '%s\\n' {shlex.quote(json.dumps(value))}\nexit 0"

        weather = self.bulletin_reply(self.companion, "radio-weather")
        traffic = self.bulletin_reply(self.companion, "radio-traffic")
        news = self.bulletin_reply(self.companion, "radio-news")
        actions = {
            "radio-weather": (
                "exit 2",
                answer({"radio_weather": 1}),
                # The hashes are genuine but this reader only knows the earlier protocol.
                answer({**weather, "radio_weather": 1}),
                "printf '\\n# another edition\\n' >> weather-points.toml",
            ),
            "radio-traffic": (
                "exit 2",
                answer({**traffic, "radio_traffic": True}),
                answer({**traffic, "radio_traffic": 2}),
                answer({**traffic, "sha256": {}}),
                answer(weather),
                "printf '\\n# another edition\\n' >> traffic-bulletin.toml",
            ),
            "radio-news": (
                "exit 2",
                answer({**news, "radio_news": 1}),
                "printf '\\n# another edition\\n' >> news-sources.toml",
            ),
        }
        for command, failures in actions.items():
            for action in failures:
                probe = f'if [ "$1" = {command} ] && [ "$2" = --protocol ]; then\n{action}\nfi'
                with self.subTest(command=command, action=action), self.companion_probe(probe):
                    self.assertIn(command, self.refusal())
                    self.assertFalse(self.declaration.exists())
                    self.assertFalse(self.patch.exists())

        # Both commands return the genuine reply. The second could even put
        # back the document the first changed if the installer let it run.
        with self.companion_probe(r"""if [ "$2" = --protocol ]; then
    case "$1" in
        radio-weather)
            cp traffic-bulletin.toml saved-traffic
            printf '\n# another edition\n' >> traffic-bulletin.toml ;;
        radio-traffic)
            mv saved-traffic traffic-bulletin.toml ;;
    esac
fi"""):
            self.assertIn("radio-traffic", self.refusal())
            self.assertFalse(self.declaration.exists())
            self.assertFalse(self.patch.exists())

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
        omitted = ("patchbay.toml", "radio-ports.toml", "radio-retention.toml", "recording-approval.sql",
                   "station-schema.sql", "station-constraints.sql", "media-assets.sql", "stage-cues.sql",
                   "queue-songs.sql", "playout-tail.sql", "queue-order.sql", "playlist.sql", "receiver-inputs.toml")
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


class StationInstallationTests(unittest.TestCase):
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

    def station(self, settings: str = SAMPLE_STATION_TOML) -> tuple[PublicationFixture, Path, list[str]]:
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
