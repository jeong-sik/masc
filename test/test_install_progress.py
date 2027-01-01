#!/usr/bin/env python3
"""A local install on a terminal shows its steps, and what they printed is in a log."""
import json
import os
from pathlib import Path
import pty
import shutil
import signal
import subprocess
import tempfile
import unittest

import test_install_local_build as local_build

PROGRESS = local_build.REPO / "scripts/lib/install_progress.pl"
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
        self.assertIn(f"MASC is installed in {install.prefix}", shown)
        # This workspace has no settings yet, so the image is built with the shipped ones.
        self.assertEqual(document_calls(install), [["document-renderer-setup"]])
        [log] = install.logs()
        self.assertEqual(log.stat().st_mode & 0o777, 0o600)
        self.assertIn(str(log), shown)
        self.assertIn(PRINTED_BY_A_STEP, log.read_text())
        self.assertNotIn(PRINTED_BY_A_STEP, shown)

    def test_from_plain_installer_shows_advice_and_never_drops_a_refused_option(self):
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
            'echo "$#" >> "$TMPDIR/invocations"\n'
            'if [ "$#" -ne 0 ]; then echo "unsupported $1" >&2; exit 2; fi\n'
            'echo "legacy: radio update failed; retry it from the workspace" >&2\n'
            'exit 0\n'
        )
        git("add", "scripts/install-local-build.sh")
        git("commit", "-qm", "old installer")
        old = git("rev-parse", "HEAD")
        script.write_bytes(local_build.SCRIPT.read_bytes())
        (scripts / "lib" / PROGRESS.name).write_bytes(PROGRESS.read_bytes())

        command = ["bash", str(script), "--from", old]
        status, shown = on_terminal(command, install.env)
        self.assertEqual(status, 0, shown)
        self.assertIn("legacy: radio update failed; retry it from the workspace", shown)
        self.assertNotIn("MASC is installed", shown)
        self.assertNotIn("fatal:", shown)
        self.assertEqual(install.logs(), [])
        status, shown = on_terminal([*command, "--no-document-image"], install.env)
        self.assertEqual(status, 2, shown)
        self.assertIn("unsupported --no-document-image", shown)
        self.assertNotIn("MASC is installed", shown)
        self.assertEqual((install.temporary / "invocations").read_text().splitlines(), ["0", "1"])
        [diagnostic] = install.logs()
        self.assertIn("unsupported --no-document-image", diagnostic.read_text())

    def test_verbose_prints_what_the_steps_print(self):
        install = self.install()
        status, shown = on_terminal(install.command("--verbose"), install.env)
        self.assertEqual(status, 0, shown)
        self.assertIn(PRINTED_BY_A_STEP, shown)
        self.assertEqual(install.logs(), [])

    def test_missing_display_modules_leave_the_installer_running_with_plain_output(self):
        for mode in ("terminal", "verbose", "redirected"):
            with self.subTest(mode=mode):
                install = self.install()
                probe = install.temporary / "display-probed"
                perl = install.temporary / "perl"
                perl.write_text('#!/bin/sh\ntouch "$TMPDIR/display-probed"\nexit 2\n')
                perl.chmod(0o755)
                install.env["PATH"] = str(install.temporary) + os.pathsep + install.env["PATH"]
                if mode == "redirected":
                    run = subprocess.run(install.command(), env=install.env, capture_output=True, text=True)
                    status, shown = run.returncode, run.stdout + run.stderr
                else:
                    args = ["--verbose"] if mode == "verbose" else []
                    status, shown = on_terminal(install.command(*args), install.env)
                self.assertEqual(status, 0, shown)
                self.assertTrue((install.prefix / "masc").is_file())
                self.assertIn(PRINTED_BY_A_STEP, shown)
                self.assertEqual(install.logs(), [])
                self.assertEqual(probe.exists(), mode == "terminal")
                self.assertEqual("Using --verbose output" in shown, mode == "terminal")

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
        self.assertNotIn("MASC is installed", shown)
        self.assertFalse((install.prefix / "masc").exists())

    def test_a_prefix_lock_failure_after_preflight_does_not_report_an_install(self):
        install = self.install()
        # The lock needs the parent directory. A regular file in its place
        # prevents creation even when the test can override permissions.
        parent = install.prefix / "occupied"
        parent.write_text("keep")
        install.prefix = parent / "bin"
        status, shown = on_terminal(install.command(), install.env)
        self.assertEqual(status, 1, shown)
        self.assertEqual(parent.read_text(), "keep")
        self.assertIn(f"could not lock {install.prefix}", shown)
        self.assertIn("The install stopped", shown)
        self.assertNotIn("MASC is installed", shown)
        [log] = install.logs()
        self.assertIn(PRINTED_BY_A_STEP, log.read_text())
        self.assertNotIn(PRINTED_BY_A_STEP, shown)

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
                     "scripts/check-runtime-deployment-preflight.sh",
                     "scripts/lib/install_progress.pl", "scripts/lib/install-dashboard-beside-binary.sh"):
            shutil.copy(local_build.REPO / name, self.repo / name)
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

    def test_handoff_from_before_the_image_policy_preserves_the_shared_image(self):
        commit = self.commit_this_installer()
        delivery = self.repo / ".worktrees/deploy"
        ordinary = self.root / "other/deploy"
        self.git("worktree", "add", "--detach", str(delivery), commit)
        self.git("worktree", "add", "--detach", str(ordinary), commit)
        for index, (checkout, policy, changes) in enumerate((
            (delivery, None, False), (delivery, "true", True), (delivery, "false", False),
            (ordinary, None, True),
        )):
            with self.subTest(checkout=checkout, policy=policy):
                root = self.root / f"install-{index}"
                root.mkdir()
                install = Install(root)
                # The deploy checkout also honors an explicit caller policy
                # when the command line has no image flag.
                command = install.command()
                command[1] = str(checkout / "scripts/install-local-build.sh")
                install.env.pop("MASC_DEPLOY_DOCUMENT_IMAGE", None)
                if policy is not None:
                    install.env["MASC_DEPLOY_DOCUMENT_IMAGE"] = policy
                result = subprocess.run(command, env=install.env, capture_output=True, text=True)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn(f"validate-runtime-config --base-path {install.base}",
                              local_build.helper_calls(install.build))
                self.assertTrue((install.prefix / "masc").exists())
                self.assertEqual((install.prefix / "document-calls").exists(), changes)

    def test_event_writer_gets_its_image_option_with_or_without_a_display_file(self):
        self.script("install-local-build.sh",
                    '[[ "$#" = 3 && "$3" = --no-document-image && "$MASC_INSTALL_VIEW" = events ]] || exit 19\n'
                    '[[ "$MASC_DEPLOY_DOCUMENT_IMAGE" = false ]] || exit 20\n'
                    "printf 'selected output\\n\\036step\\tselected step\\nhidden details\\n'\n")
        plain = self.commit("writer alone")
        old_display = self.repo / "scripts/lib/install_progress.py"
        old_display.write_text("raise SystemExit(97)\n")
        paired = self.commit("same writer beside a different display")
        old_display.unlink()
        self.commit_this_installer()
        for commit in (plain, paired):
            with self.subTest(commit=commit):
                status, shown = self.install("--from", commit, "--no-document-image")
                self.assertEqual(status, 0, shown)
                self.assertIn("selected output", shown)
                self.assertIn("selected step", shown)
                self.assertNotIn("hidden details", shown)
        logs = list((self.root / "tmp").glob("masc-install-*.log"))
        self.assertEqual(len(logs), 2)
        self.assertTrue(all("hidden details" in log.read_text() for log in logs))


class ProgressOfACommand(unittest.TestCase):
    def run_steps(self, script):
        with tempfile.TemporaryDirectory() as temporary:
            return subprocess.run(
                ["perl", str(PROGRESS), "bash", "-c", script],
                env={**os.environ, "TMPDIR": temporary, "NO_COLOR": ""}, capture_output=True, text=True, timeout=60)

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

    def test_a_failure_before_the_first_step_shows_its_reason(self):
        result = self.run_steps("printf 'checkout refused' >&2; exit 14")
        self.assertEqual(result.returncode, 14)
        self.assertIn("checkout refused", result.stdout)
        self.assertIn("The install stopped at getting ready", result.stdout)
        self.assertNotIn("MASC is installed", result.stdout)

    def test_only_a_framed_event_ends_plain_handoff_output(self):
        result = self.run_steps(
            "printf '\\036handoff\\tcommit\\nstep\\tcopy\\n\\036step\\nkeep this advice\\n"
            "\\036step\\tverify\\ninternal detail\\n\\036done\\tverify\\n'")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("keep this advice", result.stdout)
        self.assertIn("verify", result.stdout)
        self.assertNotIn("internal detail", result.stdout)

    def test_a_failure_after_the_copy_finished_reports_the_prefix_and_remaining_work(self):
        result = self.run_steps(
            "printf '\\036step\\tcopy\\ncopy output\\n\\036installed\\t/opt/masc\\n\\036done\\tcopy\\n'\n"
            "printf '\\036next\\trestart MASC\\n'\n"
            "printf 'workspace unavailable' >&2; exit 17")
        self.assertEqual(result.returncode, 17)
        self.assertIn("MASC is installed in /opt/masc, but not all of it is set up", result.stdout)
        self.assertIn("workspace unavailable", result.stdout)
        self.assertIn("restart MASC", result.stdout)
        self.assertNotIn("copy output", result.stdout)

    def test_stopping_the_display_waits_for_the_installers_rollback(self):
        script = (
            "trap 'echo restored; exit 41' HUP TERM\n"
            "printf '\\036source\\tready\\n'\n"
            "for i in {1..50}; do sleep 0.1; done\nexit 42")
        with tempfile.TemporaryDirectory() as temporary:
            for stop in (signal.SIGHUP, signal.SIGTERM):
                with self.subTest(stop=stop), subprocess.Popen(
                    ["perl", str(PROGRESS), "bash", "-c", script],
                    env={**os.environ, "TMPDIR": temporary}, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                ) as display:
                    # Wait until the child has installed its traps before stopping the display alone.
                    self.assertIn(b"Installing ready", display.stdout.readline())
                    display.send_signal(stop)
                    output, errors = display.communicate(timeout=10)
                    self.assertEqual(display.returncode, 41, errors)
                    self.assertIn(b"restored", output)

    def test_a_failure_after_publication_includes_the_last_unfinished_line_and_next_steps(self):
        result = self.run_steps(
            "printf '\\036installed\\t/opt/masc\\n\\036next\\trestart MASC\\n\\036step\\t마지막 단계\\n'\n"
            "printf 'recovery advice' >&2\nexit 27")
        self.assertEqual(result.returncode, 27, result.stderr)
        for item in ("마지막 단계", "recovery advice", "/opt/masc", "restart MASC"):
            self.assertIn(item, result.stdout)
        self.assertNotIn("\x1b[31m", result.stdout)


if __name__ == "__main__":
    unittest.main()
