#!/usr/bin/env python3
"""A local install on a terminal shows its steps, and what they printed is in a log."""
import json
import os
from pathlib import Path
import pty
import shutil
import signal
import subprocess
import sys
import tempfile
import unittest

import test_install_local_build as local_build

PROGRESS = local_build.REPO / "scripts/lib/install_progress.py"
CTRL_C = b"\x03"
INTERRUPTED = 130
# The fake masc says its name when it is asked anything else. The preflight
# helper prints this for every install that reaches it.
PRINTED_BY_A_STEP = "runtime.toml fixture verdict"


def on_terminal(command, env, press_once_shown=None):
    """The exit status and what a terminal of 80 columns received."""
    pid, terminal = pty.fork()
    if pid == 0:
        os.execvpe(command[0], command, env)
    shown = b""
    while True:
        try:
            data = os.read(terminal, 65536)
        except OSError:
            data = b""
        if not data:
            break
        shown += data
        if press_once_shown is not None and press_once_shown in shown:
            os.write(terminal, CTRL_C)
            press_once_shown = None
    _, status = os.waitpid(pid, 0)
    os.close(terminal)
    return os.waitstatus_to_exitcode(status), shown.decode()


class Install:
    def __init__(self, root, **helper):
        self.build, self.prefix, self.temporary = root / "build", root / "prefix", root / "tmp"
        for folder in (self.build, self.prefix, self.temporary):
            folder.mkdir()
        local_build.binaries(self.build)
        local_build.fake_masc(self.build / "main_eio.exe")
        local_build.preflight_helper(self.build, **helper)
        self.base = local_build.workspace(root)
        self.env = {**local_build.unnamed_env(root), "TMPDIR": str(self.temporary),
                    "TERM": "xterm-256color", "MASC_INSTALL_VIEW": ""}

    def command(self, *options):
        return ["bash", str(local_build.SCRIPT), "--skip-build", "--build-dir", str(self.build),
                "--prefix", str(self.prefix), "--base-path", str(self.base), "--workspace-pool", "auto", *options]

    def logs(self):
        return list(self.temporary.glob("masc-install-*.log"))


def document_calls(install):
    return [json.loads(line) for line in (install.prefix / "document-calls").read_text().splitlines()]


class InstallOnATerminal(unittest.TestCase):
    def install(self, **helper):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        return Install(Path(temporary.name).resolve(), **helper)

    def test_the_steps_are_shown_and_the_rest_is_in_the_log(self):
        install = self.install()
        status, shown = on_terminal(install.command(), install.env)
        self.assertEqual(status, 0, shown)
        self.assertTrue((install.prefix / "masc").is_file())
        # This workspace has no settings yet, so the image is built with the shipped ones.
        self.assertEqual(document_calls(install), [["document-renderer-setup"]])
        [log] = install.logs()
        self.assertIn(str(log), shown)
        self.assertIn(PRINTED_BY_A_STEP, log.read_text())
        self.assertNotIn(PRINTED_BY_A_STEP, shown)

    def test_from_old_installer_shows_recovery_advice_on_success(self):
        install = self.install()
        repo = install.temporary / "legacy-repo"
        scripts = repo / "scripts"
        (scripts / "lib").mkdir(parents=True)

        def git(*args):
            return subprocess.check_output(["git", "-C", str(repo), *args], env=install.env, text=True).strip()

        git("init", "-q")
        git("config", "user.email", "fixture@example.invalid")
        git("config", "user.name", "fixture")
        git("config", "core.hooksPath", str(repo / "no-hooks"))
        script = scripts / "install-local-build.sh"
        script.write_text(
            '#!/usr/bin/env bash\n'
            'if [ "$#" -ne 0 ]; then exit 2; fi\n'
            'echo "legacy: radio update failed; retry it from the workspace" >&2\n'
            'exit 0\n'
        )
        git("add", "scripts/install-local-build.sh")
        git("commit", "-qm", "old installer")
        old = git("rev-parse", "HEAD")
        script.write_bytes(local_build.SCRIPT.read_bytes())
        (scripts / "lib" / PROGRESS.name).write_bytes(PROGRESS.read_bytes())

        status, shown = on_terminal(
            ["bash", str(script), "--from", old, "--no-document-image"], install.env
        )
        self.assertEqual(status, 0, shown)
        self.assertIn("legacy: radio update failed; retry it from the workspace", shown)
        self.assertNotIn("fatal:", shown)
        self.assertEqual(install.logs(), [])

    def test_verbose_prints_what_the_steps_print(self):
        install = self.install()
        status, shown = on_terminal(install.command("--verbose"), install.env)
        self.assertEqual(status, 0, shown)
        self.assertIn(PRINTED_BY_A_STEP, shown)
        self.assertEqual(install.logs(), [])

    def test_a_trial_install_can_leave_the_shared_image_alone(self):
        install = self.install()
        result = subprocess.run(install.command("--no-document-image"), env=install.env, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue((install.prefix / "masc").is_file())
        self.assertFalse((install.prefix / "document-calls").exists())

    def test_a_refused_install_shows_why_and_keeps_its_exit_status(self):
        install = self.install(verdict_exit=1)
        plain = subprocess.run(install.command(), env=install.env, capture_output=True, text=True)
        status, shown = on_terminal(install.command(), install.env)
        self.assertNotEqual(status, 0)
        self.assertEqual(status, plain.returncode)
        self.assertIn(PRINTED_BY_A_STEP, shown)
        self.assertFalse((install.prefix / "masc").exists())

    def test_the_image_is_built_with_the_settings_of_the_workspace(self):
        install = self.install()
        (install.base / ".masc/config").mkdir(parents=True)
        result = subprocess.run(install.command(), env=install.env, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(document_calls(install),
                         [["document-renderer-setup", "--base-path", str(install.base)]])

    def test_an_image_that_was_not_built_is_told_and_the_install_goes_on(self):
        install = self.install()
        (install.prefix / "document-refused").touch()
        plain = subprocess.run(install.command(), env=install.env, capture_output=True, text=True)
        self.assertEqual(plain.returncode, 0, plain.stderr)
        self.assertIn("document-renderer-setup", plain.stderr)
        status, shown = on_terminal(install.command(), install.env)
        self.assertEqual(status, 0, shown)
        self.assertIn("fixture: no Docker answers", shown)
        self.assertIn(f"{install.prefix}/masc document-renderer-setup", shown)

    def test_an_addon_that_was_refused_fails_the_install_and_is_named(self):
        install = self.install()
        install.base = install.base.parent / "addon-refused"
        install.base.mkdir()
        status, shown = on_terminal(install.command(), install.env)
        self.assertEqual(status, 1, shown)
        self.assertTrue((install.prefix / "masc").is_file())
        self.assertIn(f"the browser Add-on of {install.base} is not set up", shown)

    def test_ctrl_c_stops_the_install_and_the_list(self):
        install = self.install(resolve_hang=True)
        status, shown = on_terminal(install.command(), install.env, press_once_shown=b"preflight checks")
        self.assertEqual(status, INTERRUPTED, shown)
        self.assertNotIn("Traceback", shown)
        self.assertFalse((install.prefix / "masc").exists())


class InstallOfACommit(unittest.TestCase):
    """A clean main, which hands over to the copy of the installer its commit carries."""

    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        self.repo = self.root / "repo"
        (self.repo / "scripts/lib").mkdir(parents=True)
        for folder in ("no-hooks", "tmp"):
            (self.root / folder).mkdir()
        self.env = {**local_build.unnamed_env(self.root), "TMPDIR": str(self.root / "tmp"),
                    "TERM": "xterm-256color", "MASC_INSTALL_VIEW": ""}
        self.env.pop("MASC_DUNE_LOCK_HELD", None)
        subprocess.run(["git", "init", "-q", "-b", "main", str(self.repo)], check=True)
        for name, value in (("core.hooksPath", self.root / "no-hooks"),
                            ("user.email", "fixture@example.invalid"), ("user.name", "fixture")):
            self.git("config", name, str(value))
        (self.repo / ".gitignore").write_text(".worktrees/\n")

    def git(self, *arguments):
        return subprocess.run(["git", "-C", str(self.repo), *arguments],
                              check=True, capture_output=True, text=True).stdout.strip()

    def script(self, name, text):
        path = self.repo / "scripts" / name
        path.write_text("#!/usr/bin/env bash\n" + text)
        path.chmod(0o755)

    def commit(self, subject):
        self.git("add", "-A")
        self.git("commit", "-q", "-m", subject)
        return self.git("rev-parse", "HEAD")

    def commit_this_installer(self):
        for name in ("scripts/install-local-build.sh", "scripts/release-companions.json",
                     "scripts/lib/install_progress.py", "scripts/lib/install-dashboard-beside-binary.sh"):
            shutil.copyfile(local_build.REPO / name, self.repo / name)
        for studio in ("build-music-studio.sh", "build-design-studio.sh"):
            self.script(studio, "exit 0\n")
        self.script("dune-local.sh", "echo 'Error: Unbound value fixture'\nexit 23\n")
        return self.commit("this installer")

    def install(self, *options):
        return on_terminal(["bash", str(self.repo / "scripts/install-local-build.sh"),
                            "--prefix", str(self.root / "prefix"), *options], self.env)

    def test_the_steps_go_on_in_the_copy_the_commit_carries(self):
        self.commit_this_installer()
        status, shown = self.install()
        self.assertEqual(status, 23, shown)
        self.assertIn("this installer", shown)
        self.assertIn("Error: Unbound value fixture", shown)
        self.assertNotIn("install-local-build: installing", shown)


class ProgressOfACommand(unittest.TestCase):
    def run_steps(self, script):
        with tempfile.TemporaryDirectory() as temporary:
            return subprocess.run(
                [sys.executable, "-I", str(PROGRESS), "bash", "-c", script],
                env={**os.environ, "TMPDIR": temporary}, capture_output=True, text=True, timeout=60)

    def test_a_program_left_running_does_not_hold_the_list(self):
        with tempfile.NamedTemporaryFile("r") as left_running:
            result = self.run_steps(
                f"printf '\\036step\\tserver\\n'; sleep 600 & echo $! > '{left_running.name}'")
            os.kill(int(left_running.read()), signal.SIGTERM)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("server", result.stdout)

    def test_an_event_after_an_unfinished_line_and_an_unknown_one_are_no_trouble(self):
        result = self.run_steps(
            "printf '\\036step\\tfirst\\nhalf a line\\036warn\\tnot done\\n\\036later-kind\\tx\\n'; exit 0")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("half a line", result.stdout)
        self.assertIn("not done", result.stdout)

    def test_a_warning_is_told_with_what_led_to_it_and_nothing_after(self):
        result = self.run_steps(
            "printf '\\036step\\tcopy\\nthe reason\\n\\036warn\\tnot copied\\nlater line\\n\\036done\\t\\n'")
        self.assertIn("the reason", result.stdout)
        self.assertIn("not copied", result.stdout)
        self.assertNotIn("later line", result.stdout)

    def test_a_command_ended_by_a_signal_gives_its_status(self):
        self.assertEqual(self.run_steps("kill -TERM $$").returncode, 128 + signal.SIGTERM)


if __name__ == "__main__":
    unittest.main()
