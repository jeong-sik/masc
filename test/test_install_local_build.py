#!/usr/bin/env python3
"""A local install puts one build into the prefix and declares its browser Add-on."""
import fcntl
import json
import os
from pathlib import Path
import select
import shlex
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest

REPO = Path(__file__).resolve().parents[1]
SCRIPT = REPO / "scripts/install-local-build.sh"
# Dune supplies the helper beside the test tree. Direct runs use the same
# executable built in the checkout, including with a custom build root.
NATIVE_HELPER = Path(__file__).absolute().parents[1] / "bin/deployment_preflight_helper.exe"
if not NATIVE_HELPER.is_file():
    NATIVE_HELPER = (Path(os.getenv("DUNE_BUILD_DIR") or REPO / "_build") /
                     "default/bin/deployment_preflight_helper.exe").absolute()
BROWSER_ADDON_PROGRAMS = ("masc_native_addon_launcher", "masc_browser_addon_worker")
MACHINE_WORKERS = ("masc_dos_addon_worker", "masc_msx_addon_worker")


def executable(path, text):
    path.write_text("#!/bin/sh\necho " + text + "\n")
    path.chmod(0o755)
    return path


# Stands in for the masc the script installs. A browser-lane-setup call is
# recorded as one JSON list of its arguments per line in addon-calls beside it,
# so an argument that holds a space stays one argument. It exits 5 for a
# workspace whose path holds "addon-refused" and 3, as for a workspace with no
# config root yet, for one that holds "addon-unconfigured". The real command is
# run by test_browser_lane_setup_cli.py. An init call is recorded the same way in
# skill-calls and exits 1 for a workspace whose path holds "skill-refused". A
# document-renderer-setup call is recorded in document-calls and exits 1 beside a
# file named document-refused. Any other call only says which binary it is.
FAKE_MASC = '''#!{python}
import json, sys
from pathlib import Path
here = Path(sys.argv[0]).resolve().parent
if sys.argv[1:2] == ["setup"] and "--workspace-pool" in sys.argv:
    with open(here / "pool-calls", "a") as log:
        log.write(json.dumps(sys.argv[1:]) + "\\n")
    sys.exit(1 if "interrupted-pool" in sys.argv[3] and not (here / "recovered").exists() else 0)
if sys.argv[1:2] == ["carried-addon-setup"]:
    with open(here / "setup-calls", "a") as log:
        log.write(json.dumps(sys.argv[1:]) + "\\n")
    sys.exit(0)
if sys.argv[1:2] == ["init"]:
    with open(here / "skill-calls", "a") as log:
        log.write(json.dumps(sys.argv[1:]) + "\\n")
    sys.exit(1 if "skill-refused" in sys.argv[-1] else 0)
if sys.argv[1:2] == ["document-renderer-setup"]:
    with open(here / "document-calls", "a") as log:
        log.write(json.dumps(sys.argv[1:]) + "\\n")
    if (here / "document-refused").exists():
        print("fixture: no Docker answers", file=sys.stderr)
        sys.exit(1)
    sys.exit(0)
if sys.argv[1:2] != ["browser-lane-setup"]:
    print("masc")
    sys.exit(0)
args = sys.argv[1:]
options = dict(zip(args[1::2], args[2::2]))
base = Path(options["--base-path"])
with open(here / "addon-calls", "a") as log:
    log.write(json.dumps(args) + "\\n")
if "addon-refused" in str(base):
    sys.exit(5)
sys.exit(3 if "addon-unconfigured" in str(base) else 0)
'''


def fake_masc(path):
    path.write_text(FAKE_MASC.format(python=sys.executable))
    path.chmod(0o755)
    return path


def setup_calls(prefix):
    calls = prefix / "setup-calls"
    return [json.loads(line) for line in calls.read_text().splitlines()] if calls.exists() else []


def addon_calls(prefix):
    calls = prefix / "addon-calls"
    return [json.loads(line) for line in calls.read_text().splitlines()] if calls.exists() else []


def skill_calls(prefix):
    calls = prefix / "skill-calls"
    return [json.loads(line) for line in calls.read_text().splitlines()] if calls.exists() else []


# Record the simulated preflight calls in helper-calls beside the executable.
# All file inspection, locking and publication goes to the native installer.
# install-local-build asks the simulated preflight which workspace
# masc would use; the gate asks for its identity and filenames, then for the
# runtime.toml verdict. The stored-state verdict is available for an explicit
# audit, but local installation must not request it. [unnamed_workspace] is what resolve-workspace answers
# without --base-path: a (root, source) pair, a raw answer body for malformed
# answers, or None for no workspace. An [old] helper predates the check and
# knows neither subcommand.
def preflight_helper(build, verdict_exit=0, unnamed_workspace=None, old=False,
                     resolve_failure=False, stores_exit=0, resolve_failure_silent=False,
                     resolve_notice=None, resolve_hang=False, named_unresolved=False):
    path = build / "deployment_preflight_helper.exe"
    if unnamed_workspace is None:
        unnamed = "printf 'workspace=none\\n'"
    elif isinstance(unnamed_workspace, str):
        unnamed = f"printf '{unnamed_workspace}'"
    else:
        root, source = unnamed_workspace
        unnamed = f"printf 'workspace=resolved\\nroot=%s\\nsource=%s\\n' '{root}' '{source}'"
    notice = "" if resolve_notice is None else f"    echo '{resolve_notice}' >&2\n"
    hang = "    sleep 30\n" if resolve_hang else ""
    failure_message = "" if resolve_failure_silent else "echo 'fixture workspace lookup failed' >&2; "
    resolve = ("" if old else
               "  resolve-workspace) if [ \"$2\" = --help ]; then exit 0; fi; "
               f"{failure_message}exit 42 ;;\n"
               if resolve_failure or resolve_failure_silent else
               "  resolve-workspace)\n"
               + notice + hang +
               "    if [ \"$2\" = --base-path ]; then\n"
               + ("      printf 'workspace=none\\n'\n" if named_unresolved else
                  "      printf 'workspace=resolved\\nroot=%s\\nsource=explicit_cli\\n' \"$3\"\n") +
               f"    else {unnamed}; fi ;;\n")
    validate = ("" if old else
                f"  validate-runtime-config) echo 'runtime.toml fixture verdict'; exit {verdict_exit} ;;\n"
                f"  validate-stores) echo 'stored state fixture verdict'; exit {stores_exit} ;;\n")
    path.write_text("#!/bin/sh\n"
                    'case "$1" in install-*|dashboard-source-identity|binary-source-identity)\n'
                    f'  exec {shlex.quote(str(NATIVE_HELPER))} "$@" ;; esac\n'
                    "printf '%s\\n' \"$*\" >> \"$(dirname \"$0\")/helper-calls\"\n"
                    "case \"$1\" in\n"
                    "  build-commit) echo fixture-commit ;;\n"
                    "  durable-filenames) printf 'snapshot=fixture-snapshot.json\\nwal=fixture-wal.jsonl\\n' ;;\n"
                    + resolve + validate +
                    "  *) echo \"unexpected helper call: $*\" >&2; exit 2 ;;\n"
                    "esac\n")
    path.chmod(0o755)
    return path


def helper_calls(build):
    calls = build / "helper-calls"
    return calls.read_text().splitlines() if calls.exists() else []


# The browser Add-on programs every build installs beside masc.
def browser_addon_programs(build):
    for program in BROWSER_ADDON_PROGRAMS:
        executable(build / f"{program}.exe", program)


def binaries(build):
    for exe in ("main_eio.exe", "masc_tui.exe", "masc_exec_ssh_bootstrap.exe", "masc_addon_worker.exe",
                "masc_radio_decide.exe", "masc_radio_recording.exe"):
        executable(build / exe, exe)
    browser_addon_programs(build)


# The operator's recorded default may not reach a case that means to name no
# workspace.
def unnamed_env(root):
    env = dict(os.environ)
    env["XDG_CONFIG_HOME"] = str(root / "xdg")
    # A case that builds must not compile the real filter program.
    cargo = root / "cargo-bin/cargo"
    cargo.parent.mkdir(exist_ok=True)
    executable(cargo, "cargo")
    env["PATH"] = f"{cargo.parent}:{env['PATH']}"
    return env


def built_result_filter(checkout):
    release = checkout / "tools/result-filter/target/release"
    release.mkdir(parents=True)
    executable(release / "masc-result-filter", "filter")


def workspace(root):
    base = root / "live workspace"
    base.mkdir()
    return base


class LocalBuildInstall(unittest.TestCase):
    def test_install_lock_outlives_the_helper_on_the_physical_parent(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            parent = root / "install parent\n"
            prefix = parent / "bin"
            prefix.mkdir(parents=True)
            alias = root / "linked-prefix"
            alias.symlink_to(prefix)
            script = '''
                set -euo pipefail
                preflight_helper="$1"
                source "$2"
                lock_local_install_prefix "$3"
                echo locked
                read -r release
            '''
            for location in (str(alias), str(parent / "first install") + "/"):
                with self.subTest(location=location):
                    args = ["bash", "-c", script, "lock", str(NATIVE_HELPER),
                            str(REPO / "scripts/lib/install-dashboard-beside-binary.sh"), location]
                    outsider = os.open(parent, os.O_RDONLY)
                    try:
                        with subprocess.Popen(args, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                              stderr=subprocess.PIPE, text=True) as locker:
                            try:
                                self.assertTrue(select.select([locker.stdout], [], [], 10)[0])
                                self.assertEqual(locker.stdout.readline(), "locked\n")
                                with self.assertRaises(BlockingIOError):
                                    fcntl.flock(outsider, fcntl.LOCK_EX | fcntl.LOCK_NB)
                            finally:
                                try:
                                    _, err = locker.communicate("release\n", timeout=10)
                                except subprocess.TimeoutExpired:
                                    locker.kill()
                                    locker.communicate()
                                    raise
                            self.assertEqual(locker.returncode, 0, err)
                        fcntl.flock(outsider, fcntl.LOCK_EX | fcntl.LOCK_NB)
                    finally:
                        os.close(outsider)

    def test_an_interrupted_pool_can_resume_without_running_the_installer_again(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            build = root / "build"
            build.mkdir()
            binaries(build)
            fake_masc(build / "main_eio.exe")
            preflight_helper(build)
            prefix = root / "test prefix"
            base = root / "interrupted-pool '$workspace'"
            base.mkdir()
            result = subprocess.run(
                ["bash", str(SCRIPT), "--skip-build", "--build-dir", str(build), "--prefix", str(prefix),
                 "--base-path", str(base), "--workspace-pool", "firecracker"],
                env=unnamed_env(root), capture_output=True, text=True)
            self.assertEqual(result.returncode, 1, result.stderr)
            self.assertTrue((prefix / "masc").is_file())
            self.assertNotIn("finished the steps above", result.stdout)
            (prefix / "recovered").touch()
            retry = result.stderr.strip().splitlines()[-1]
            subprocess.run(["bash", "-c", retry], check=True)
            calls = (prefix / "pool-calls").read_text().splitlines()
            self.assertEqual([json.loads(line) for line in calls],
                             [["setup", "--base-path", str(base), "--workspace-pool", "firecracker"]] * 2)
            self.assertEqual(len(setup_calls(prefix)), 1)

    # Every browser route runs in the browser Add-on, so its programs come with
    # masc from the same build, and the masc just installed declares the Add-on
    # for the selected workspace.
    def test_browser_addon_programs_are_installed_and_the_addon_declared(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            build = root / "build"
            build.mkdir()
            binaries(build)
            fake_masc(build / "main_eio.exe")
            preflight_helper(build)
            prefix = root / "prefix"
            base = workspace(root)
            result = subprocess.run(
                ["bash", str(SCRIPT), "--skip-build", "--build-dir", str(build),
                 "--prefix", str(prefix),
                 "--base-path", str(base)],
                env=unnamed_env(root), capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            bootstrap = prefix / "masc-exec-ssh-bootstrap"
            self.assertEqual(bootstrap.read_bytes(), (build / "masc_exec_ssh_bootstrap.exe").read_bytes())
            self.assertTrue(os.access(bootstrap, os.X_OK))
            for program in BROWSER_ADDON_PROGRAMS:
                installed = prefix / program.replace("_", "-")
                self.assertEqual(installed.read_bytes(), (build / f"{program}.exe").read_bytes())
                self.assertTrue(os.access(installed, os.X_OK))
            self.assertEqual(addon_calls(prefix),
                             [["browser-lane-setup", "--mode", "addon", "--base-path", str(base)]])
            self.assertFalse((prefix / "masc-result-filter").exists())
            self.assertIn("masc_result_filter.exe", result.stderr)

    def test_programs_that_dune_does_not_build_are_installed_when_the_build_has_them(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            build = root / "build"
            build.mkdir()
            binaries(build)
            programs = {"masc-result-filter": "masc_result_filter.exe", "masc-browser": "masc_browser.exe"}
            for exe in programs.values():
                executable(build / exe, exe)
            fake_masc(build / "main_eio.exe")
            preflight_helper(build)
            prefix = root / "prefix"
            result = subprocess.run(
                ["bash", str(SCRIPT), "--skip-build", "--build-dir", str(build),
                 "--prefix", str(prefix), "--base-path", str(workspace(root))],
                env=unnamed_env(root), capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            for program, exe in programs.items():
                self.assertEqual((prefix / program).read_bytes(), (build / exe).read_bytes())
                self.assertTrue(os.access(prefix / program, os.X_OK))

    def test_no_browser_addon_installs_and_declares_nothing(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            build = root / "build"
            build.mkdir()
            for exe in ("masc_tui.exe", "masc_exec_ssh_bootstrap.exe", "masc_addon_worker.exe"):
                executable(build / exe, exe)
            fake_masc(build / "main_eio.exe")
            preflight_helper(build)
            prefix = root / "prefix"
            base = workspace(root)
            result = subprocess.run(
                ["bash", str(SCRIPT), "--skip-build", "--build-dir", str(build),
                 "--prefix", str(prefix),
                 "--base-path", str(base), "--no-browser-addon"],
                env=unnamed_env(root), capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            for program in BROWSER_ADDON_PROGRAMS:
                self.assertFalse((prefix / program.replace("_", "-")).exists())
            # The packages it runs are written on every install, so it is too.
            self.assertEqual((prefix / "masc-addon-worker").read_bytes(),
                             (build / "masc_addon_worker.exe").read_bytes())
            self.assertEqual(addon_calls(prefix), [])

    def test_no_browser_addon_names_programs_an_earlier_install_left(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            build = root / "build"
            build.mkdir()
            for exe in ("main_eio.exe", "masc_tui.exe", "masc_exec_ssh_bootstrap.exe", "masc_addon_worker.exe"):
                executable(build / exe, exe)
            preflight_helper(build)
            prefix = root / "prefix"
            prefix.mkdir()
            left = executable(prefix / "masc-browser-addon-worker", "an earlier worker")
            before = left.read_bytes()
            result = subprocess.run(
                ["bash", str(SCRIPT), "--skip-build", "--build-dir", str(build),
                 "--prefix", str(prefix),
                 "--base-path", str(workspace(root)), "--no-browser-addon"],
                env=unnamed_env(root), capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn(str(left), result.stderr)
            self.assertEqual(left.read_bytes(), before, "the earlier program is not removed")

    def test_no_browser_addon_leaves_its_programs_out_of_the_build(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            checkout = root / "checkout"
            scripts = checkout / "scripts"
            scripts.mkdir(parents=True)
            shutil.copy2(SCRIPT, scripts / SCRIPT.name)
            shutil.copy2(REPO / "scripts/release-companions.json", scripts / "release-companions.json")
            record = root / "build-call"
            guard = scripts / "dune-local.sh"
            guard.write_text('#!/bin/sh\nprintf "%s\\n" "$@" > "$RECORD"\nexit 1\n')
            guard.chmod(0o755)
            result = subprocess.run(
                ["bash", str(scripts / SCRIPT.name), "--no-browser-addon", "--prefix",
                 str(root / "prefix")],
                env=dict(unnamed_env(root), RECORD=str(record)), capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(record.read_text().splitlines(), [
                "build", "--root", str(checkout), "./bin/main_eio.exe", "./bin/masc_tui.exe",
                "./bin/deployment_preflight_helper.exe", "./bin/masc_exec_ssh_bootstrap.exe",
                "./bin/masc_addon_worker.exe", "./bin/masc_radio_decide.exe",
                "./bin/masc_radio_recording.exe"])

    # A machine whose package runs as a host process uses its worker from the
    # build of the server that reads its screens.
    # Release artifacts keep the default target list.
    def test_machine_workers_are_built_and_installed_only_on_request(self):
        default = subprocess.run(
            ["bash", str(SCRIPT), "--print-build-targets"],
            env=unnamed_env(Path(tempfile.gettempdir())), capture_output=True, text=True)
        asked = subprocess.run(
            ["bash", str(SCRIPT), "--print-build-targets", "--machine-workers"],
            env=unnamed_env(Path(tempfile.gettempdir())), capture_output=True, text=True)
        self.assertEqual(default.returncode, 0, default.stderr)
        self.assertEqual(asked.returncode, 0, asked.stderr)
        for program in MACHINE_WORKERS:
            self.assertNotIn(f"./bin/{program}.exe", default.stdout.split())
        self.assertEqual(asked.stdout.split(),
                         default.stdout.split() + [f"./bin/{program}.exe" for program in MACHINE_WORKERS])
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            build = root / "build"
            build.mkdir()
            binaries(build)
            for program in MACHINE_WORKERS:
                executable(build / f"{program}.exe", program)
            fake_masc(build / "main_eio.exe")
            preflight_helper(build)
            prefix = root / "prefix"
            result = subprocess.run(
                ["bash", str(SCRIPT), "--skip-build", "--build-dir", str(build),
                 "--prefix", str(prefix), "--machine-workers",
                 "--base-path", str(workspace(root))],
                env=unnamed_env(root), capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("installed masc-dos-addon-worker, masc-msx-addon-worker into", result.stdout)
            for program in MACHINE_WORKERS:
                installed = prefix / program.replace("_", "-")
                self.assertEqual(installed.read_bytes(), (build / f"{program}.exe").read_bytes())
                self.assertTrue(os.access(installed, os.X_OK))
            # The workers this run installed sit beside masc, so the host
            # packages that look for them there are written too.
            self.assertEqual([call[-1] for call in setup_calls(prefix)], ["--host-packages"])

    # A worker in the build directory is not installed unless asked for.
    def test_machine_workers_stay_out_of_a_default_install(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            build = root / "build"
            build.mkdir()
            binaries(build)
            for program in MACHINE_WORKERS:
                executable(build / f"{program}.exe", program)
            fake_masc(build / "main_eio.exe")
            preflight_helper(build)
            prefix = root / "prefix"
            result = subprocess.run(
                ["bash", str(SCRIPT), "--skip-build", "--build-dir", str(build),
                 "--prefix", str(prefix), "--base-path", str(workspace(root))],
                env=unnamed_env(root), capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            for program in MACHINE_WORKERS:
                self.assertFalse((prefix / program.replace("_", "-")).exists())
            # Without those workers the host packages are not written.
            calls = setup_calls(prefix)
            self.assertEqual(len(calls), 1)
            self.assertNotIn("--host-packages", calls[0])

    # A worker an earlier install left keeps the format of its own build; a
    # server of another build refused its DOS screens. The next install
    # replaces both workers from its build without being asked.
    def test_a_worker_an_earlier_install_left_is_replaced_from_this_build(self):
        for left_program in MACHINE_WORKERS:
            with self.subTest(left=left_program), tempfile.TemporaryDirectory() as temporary:
                root = Path(temporary).resolve()
                build = root / "build"
                build.mkdir()
                binaries(build)
                executable(build / "masc_result_filter.exe", "filter")
                executable(build / "masc_browser.exe", "browser")
                for program in MACHINE_WORKERS:
                    executable(build / f"{program}.exe", program)
                fake_masc(build / "main_eio.exe")
                preflight_helper(build)
                prefix = root / "prefix"
                prefix.mkdir()
                executable(prefix / left_program.replace("_", "-"), "from an earlier install")
                # The release inputs do not depend on what the prefix holds.
                targets = subprocess.run(
                    ["bash", str(SCRIPT), "--print-build-targets", "--prefix", str(prefix)],
                    env=unnamed_env(root), capture_output=True, text=True)
                self.assertEqual(targets.returncode, 0, targets.stderr)
                for program in MACHINE_WORKERS:
                    self.assertNotIn(f"./bin/{program}.exe", targets.stdout.split())
                result = subprocess.run(
                    ["bash", str(SCRIPT), "--skip-build", "--build-dir", str(build),
                     "--prefix", str(prefix), "--base-path", str(workspace(root))],
                    env=unnamed_env(root), capture_output=True, text=True)
                self.assertEqual(result.returncode, 0, result.stderr)
                for program in MACHINE_WORKERS:
                    installed = prefix / program.replace("_", "-")
                    self.assertEqual(installed.read_bytes(), (build / f"{program}.exe").read_bytes())
                self.assertIn("installed masc-dos-addon-worker, masc-msx-addon-worker into", result.stdout)
                self.assertNotIn("WARN", result.stderr)

    # A build without workers would replace the server and leave the worker at
    # its earlier build, so it installs nothing and says what to do.
    def test_a_left_worker_with_no_worker_in_the_build_installs_nothing(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            build = root / "build"
            build.mkdir()
            binaries(build)
            fake_masc(build / "main_eio.exe")
            preflight_helper(build)
            prefix = root / "prefix"
            prefix.mkdir()
            left = prefix / "masc-dos-addon-worker"
            executable(left, "from an earlier install")
            result = subprocess.run(
                ["bash", str(SCRIPT), "--skip-build", "--build-dir", str(build),
                 "--prefix", str(prefix), "--base-path", str(workspace(root))],
                env=unnamed_env(root), capture_output=True, text=True)
            self.assertEqual(result.returncode, 1)
            self.assertIn(f"{left} is from an earlier install", result.stderr)
            self.assertIn("remove the installed machine workers", result.stderr)
            self.assertNotIn("--machine-workers needs", result.stderr)
            self.assertEqual(sorted(path.name for path in prefix.iterdir()), ["masc-dos-addon-worker"])
            self.assertIn("from an earlier install", left.read_text())

    # Without the launcher a host process cannot start, so a left worker is
    # named and kept rather than rebuilt.
    def test_a_left_worker_is_named_when_the_browser_addon_is_left_out(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            build = root / "build"
            build.mkdir()
            binaries(build)
            fake_masc(build / "main_eio.exe")
            preflight_helper(build)
            prefix = root / "prefix"
            prefix.mkdir()
            left = prefix / "masc-dos-addon-worker"
            executable(left, "from an earlier install")
            result = subprocess.run(
                ["bash", str(SCRIPT), "--skip-build", "--build-dir", str(build),
                 "--prefix", str(prefix), "--no-browser-addon",
                 "--base-path", str(workspace(root))],
                env=unnamed_env(root), capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("from an earlier install", left.read_text())
            self.assertIn(f"WARN {left} is from an earlier install", result.stderr)
            self.assertFalse((prefix / "masc-msx-addon-worker").exists())

    def test_machine_workers_need_the_native_addon_launcher(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            result = subprocess.run(
                ["bash", str(SCRIPT), "--machine-workers", "--no-browser-addon",
                 "--print-build-targets"],
                env=unnamed_env(root), capture_output=True, text=True)
            self.assertEqual(result.returncode, 2)
            self.assertIn("masc-native-addon-launcher", result.stderr)

    def test_a_missing_machine_worker_installs_nothing(self):
        for program in MACHINE_WORKERS:
            with self.subTest(program=program), tempfile.TemporaryDirectory() as temporary:
                root = Path(temporary).resolve()
                build = root / "build"
                build.mkdir()
                binaries(build)
                for worker in MACHINE_WORKERS:
                    executable(build / f"{worker}.exe", worker)
                preflight_helper(build)
                (build / f"{program}.exe").unlink()
                prefix = root / "prefix"
                result = subprocess.run(
                    ["bash", str(SCRIPT), "--skip-build", "--build-dir", str(build),
                     "--prefix", str(prefix), "--machine-workers",
                     "--base-path", str(workspace(root))],
                    env=unnamed_env(root), capture_output=True, text=True)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(f"{program}.exe", result.stderr)
                self.assertFalse(prefix.exists())

    def test_missing_ssh_bootstrap_installs_nothing(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            build = root / "build"
            build.mkdir()
            binaries(build)
            preflight_helper(build)
            (build / "masc_exec_ssh_bootstrap.exe").unlink()
            prefix = root / "prefix"
            prefix.mkdir()
            previous = executable(prefix / "masc", "old masc").read_bytes()
            result = subprocess.run(
                ["bash", str(SCRIPT), "--skip-build", "--build-dir", str(build),
                 "--prefix", str(prefix),
                 "--base-path", str(workspace(root)), "--no-browser-addon"],
                env=unnamed_env(root), capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("masc_exec_ssh_bootstrap.exe", result.stderr)
            self.assertEqual((prefix / "masc").read_bytes(), previous)
            self.assertFalse((prefix / "masc-tui").exists())

    def test_a_missing_browser_addon_program_installs_nothing(self):
        for program in BROWSER_ADDON_PROGRAMS:
            with self.subTest(program=program), tempfile.TemporaryDirectory() as temporary:
                root = Path(temporary).resolve()
                build = root / "build"
                build.mkdir()
                binaries(build)
                preflight_helper(build)
                (build / f"{program}.exe").unlink()
                prefix = root / "prefix"
                result = subprocess.run(
                    ["bash", str(SCRIPT), "--skip-build", "--build-dir", str(build),
                     "--prefix", str(prefix),
                     "--base-path", str(workspace(root))],
                    env=unnamed_env(root), capture_output=True, text=True)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(f"{program}.exe", result.stderr)
                self.assertFalse(prefix.exists())

    def test_a_refused_addon_declaration_fails_the_install(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            build = root / "build"
            build.mkdir()
            binaries(build)
            fake_masc(build / "main_eio.exe")
            preflight_helper(build)
            prefix = root / "prefix"
            base = root / "addon-refused workspace"
            base.mkdir()
            result = subprocess.run(
                ["bash", str(SCRIPT), "--skip-build", "--build-dir", str(build),
                 "--prefix", str(prefix),
                 "--base-path", str(base)],
                env=unnamed_env(root), capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("browser Add-on", result.stderr)
            self.assertTrue((prefix / "masc").is_file(), "the programs stay installed")
            self.assertIn(f"the browser Add-on of {base} is not set up", result.stderr)

    def run_addon_install(self, root, base):
        build = root / "build"
        build.mkdir()
        binaries(build)
        fake_masc(build / "main_eio.exe")
        preflight_helper(build)
        prefix = root / "prefix"
        result = subprocess.run(
            ["bash", str(SCRIPT), "--skip-build", "--build-dir", str(build),
             "--prefix", str(prefix),
             "--base-path", str(base)],
            env=unnamed_env(root), capture_output=True, text=True)
        return result, prefix

    # The first server start writes the config root, so the install goes on
    # and says what to run after it.
    def test_a_workspace_without_a_config_root_yet_is_noted_and_installed(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            base = root / "addon-unconfigured workspace"
            base.mkdir()
            result, prefix = self.run_addon_install(root, base)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(len(addon_calls(prefix)), 1)
            self.assertIn("browser Add-on is not declared yet", result.stdout)
            self.assertIn(f"--mode addon --base-path {base}", result.stdout)

    def test_the_workspace_gets_the_builtin_skills_of_the_installed_masc(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            base = workspace(root)
            result, prefix = self.run_addon_install(root, base)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(skill_calls(prefix), [["init", "--skills-only", "--base-path", str(base)]])

    # The programs are in place by then, so the install goes on to the Add-on and
    # names the command that tries the Skills again.
    def test_builtin_skills_that_could_not_be_updated_do_not_fail_the_install(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            base = root / "skill-refused workspace"
            base.mkdir()
            result, prefix = self.run_addon_install(root, base)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(len(addon_calls(prefix)), 1)
            told = next(line for line in result.stderr.splitlines() if " init --skills-only" in line)
            self.assertEqual(
                shlex.split(told[told.index(str(prefix)):])[:5],
                [str(prefix / "masc"), "init", "--skills-only", "--base-path", str(base)])

    def test_a_workspace_that_does_not_exist_yet_is_left_to_the_first_server_start(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            build = root / "build"
            build.mkdir()
            binaries(build)
            fake_masc(build / "main_eio.exe")
            preflight_helper(build)
            prefix = root / "prefix"
            base = root / "not created yet"
            result = subprocess.run(
                ["bash", str(SCRIPT), "--skip-build", "--build-dir", str(build),
                 "--prefix", str(prefix),
                 "--base-path", str(base)],
                env=unnamed_env(root), capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(addon_calls(prefix), [])
            self.assertEqual(skill_calls(prefix), [])
            self.assertFalse(base.exists(), "the workspace is not created")

    # An install that cannot run the check stops before it replaces a binary or
    # cleans the build tree, so the selected workspace and the build stay.
    def test_a_build_without_a_current_helper_installs_and_cleans_nothing(self):
        for helper_kind in ("missing", "old", "no_workspace"):
            with self.subTest(helper_kind=helper_kind), tempfile.TemporaryDirectory() as temporary:
                root = Path(temporary).resolve()
                checkout = root / "checkout"
                scripts = checkout / "scripts"
                scripts.mkdir(parents=True)
                shutil.copy2(SCRIPT, scripts / SCRIPT.name)
                shutil.copy2(REPO / "scripts/release-companions.json", scripts / "release-companions.json")
                built_result_filter(checkout)
                build_root = checkout / "_build"
                build = build_root / "default/bin"
                build.mkdir(parents=True)
                binaries(build)
                selected = build_root / "live workspace"
                (selected / ".masc").mkdir(parents=True)
                state = selected / ".masc/durable-state"
                state.write_text("operator state")
                if helper_kind == "old":
                    preflight_helper(build, old=True)
                    executable(scripts / "check-runtime-deployment-preflight.sh", "fixture-preflight")
                if helper_kind == "no_workspace":
                    preflight_helper(build)
                artifact = build_root / "cache-artifact"
                artifact.write_text("regenerable")
                wrapper = scripts / "dune-local.sh"
                wrapper.write_text(
                    "#!/bin/sh\n"
                    'repo=$(cd "$(dirname "$0")/.." && pwd -P)\n'
                    'printf "%s\\n" "$1" >> "$repo/calls"\n'
                    'if [ "$1" = clean ]; then rm -rf "$repo/_build"; fi\n')
                wrapper.chmod(0o755)
                prefix = root / "prefix"
                command = ["bash", str(scripts / SCRIPT.name), "--prefix", str(prefix)]
                if helper_kind != "no_workspace":
                    command += ["--base-path", str(selected)]
                result = subprocess.run(
                    command,
                    cwd=root,
                    env=dict(unnamed_env(root), MASC_DUNE_LOCK_HELD="1"),
                    capture_output=True, text=True)
                self.assertEqual(result.returncode, 2, result.stderr)
                self.assertIn("nothing installed", result.stderr)
                # The build ran here, so --skip-build is not advice for this run.
                self.assertNotIn("--skip-build", result.stderr)
                self.assertFalse(prefix.exists(), "a binary was installed without the check")
                self.assertEqual(state.read_text(), "operator state")
                self.assertTrue(artifact.exists(), "the build tree was cleaned after a refused install")
                self.assertEqual((checkout / "calls").read_text().splitlines(), ["build"])

    def test_install_retains_build_and_selected_workspace_state(self):
        for location in ("inside", "build_root", "symlink_inside", "outside"):
            for explicit in (False, True):
                with self.subTest(location=location, explicit=explicit), \
                        tempfile.TemporaryDirectory() as temporary:
                    root = Path(temporary).resolve()
                    checkout = root / "checkout"
                    scripts = checkout / "scripts"
                    scripts.mkdir(parents=True)
                    shutil.copy2(SCRIPT, scripts / SCRIPT.name)
                    shutil.copy2(REPO / "scripts/release-companions.json", scripts / "release-companions.json")
                    built_result_filter(checkout)
                    (scripts / "lib").mkdir()
                    shutil.copy2(REPO / "scripts/lib/install-dashboard-beside-binary.sh", scripts / "lib")
                    build_root = checkout / "_build"
                    build = build_root / "default/bin"
                    build.mkdir(parents=True)
                    binaries(build)
                    artifact = build_root / "cache-artifact"
                    artifact.write_text("regenerable")
                    if location == "build_root":
                        selected = build_root
                    elif location == "outside":
                        selected = root / "live workspace"
                    else:
                        selected = build_root / "live workspace"
                    (selected / ".masc").mkdir(parents=True)
                    state = selected / ".masc/durable-state"
                    state.write_text("operator state")
                    if location == "symlink_inside":
                        alias = root / "workspace alias"
                        alias.symlink_to(selected, target_is_directory=True)
                        selected = alias
                    preflight_helper(build, unnamed_workspace=(selected, "persisted_default"))
                    executable(scripts / "check-runtime-deployment-preflight.sh", "fixture-preflight")
                    wrapper = scripts / "dune-local.sh"
                    wrapper.write_text(
                        "#!/bin/sh\n"
                        'repo=$(cd "$(dirname "$0")/.." && pwd -P)\n'
                        'printf "%s\\n" "$1" >> "$repo/calls"\n'
                        'if [ "$1" = clean ]; then rm -rf "$repo/_build"; fi\n')
                    wrapper.chmod(0o755)
                    prefix = root / "prefix"
                    command = ["bash", str(scripts / SCRIPT.name), "--prefix", str(prefix)]
                    if explicit:
                        command += ["--base-path", str(selected)]
                    env = {key: value for key, value in unnamed_env(root).items()
                           if key not in ("DUNE_BUILD_DIR", "MASC_DUNE_DRY_RUN")}
                    env["MASC_DUNE_LOCK_HELD"] = "1"
                    result = subprocess.run(command, cwd=root, env=env,
                                            capture_output=True, text=True)
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertTrue((prefix / "masc").is_file())
                    self.assertTrue((prefix / "masc-result-filter").is_file())
                    self.assertIn(f"checking runtime.toml of {selected}", result.stdout)
                    self.assertTrue(state.exists(), "successful installation removed workspace state")
                    self.assertEqual(state.read_text(), "operator state")
                    self.assertTrue(artifact.exists(), "installation removed incremental output")
                    self.assertEqual((checkout / "calls").read_text().splitlines(), ["build"])

    def test_install_preserves_incremental_output(self):
        for flags, fail_build in (
                ([], False), (["--skip-build"], False), ([], True),
                (["--prefix", "BUILD_PREFIX"], False)):
            with self.subTest(flags=flags, fail_build=fail_build), \
                    tempfile.TemporaryDirectory() as temporary:
                root = Path(temporary).resolve()
                checkout = root / "checkout"
                scripts = checkout / "scripts"
                scripts.mkdir(parents=True)
                shutil.copy2(SCRIPT, scripts / SCRIPT.name)
                shutil.copy2(REPO / "scripts/release-companions.json", scripts / "release-companions.json")
                built_result_filter(checkout)
                (scripts / "lib").mkdir()
                shutil.copy2(REPO / "scripts/lib/install-dashboard-beside-binary.sh", scripts / "lib")
                build = checkout / "_build/default/bin"
                build.mkdir(parents=True)
                binaries(build)
                preflight_helper(build)
                executable(scripts / "check-runtime-deployment-preflight.sh", "fixture-preflight")
                artifact = checkout / "_build/cache-artifact"
                artifact.write_text("regenerable")
                wrapper = scripts / "dune-local.sh"
                wrapper.write_text(
                    "#!/bin/sh\n"
                    'repo=$(cd "$(dirname "$0")/.." && pwd)\n'
                    'printf "%s:%s\\n" "$1" "$MASC_DUNE_LOCK_HELD" >> "$repo/calls"\n'
                    'if [ "$1" = clean ]; then rm -f "$repo/_build/cache-artifact"; '
                    'else exit ' + ("23" if fail_build else "0") + '; fi\n')
                wrapper.chmod(0o755)
                prefix = root / "prefix"
                flags = [str(checkout / "_build/installed") if flag == "BUILD_PREFIX"
                         else flag for flag in flags]
                if "--prefix" in flags:
                    prefix = Path(flags[flags.index("--prefix") + 1])
                result = subprocess.run(
                    ["bash", str(scripts / SCRIPT.name), "--prefix", str(prefix),
                     "--base-path", str(workspace(root)), *flags],
                    env={key: value for key, value in unnamed_env(root).items()
                         if key not in ("DUNE_BUILD_DIR", "MASC_DUNE_DRY_RUN")},
                    capture_output=True, text=True)
                if fail_build:
                    self.assertEqual(result.returncode, 23)
                    self.assertFalse((prefix / "masc").exists())
                else:
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertEqual(subprocess.check_output(
                        [str(prefix / "masc")], text=True).strip(), "main_eio.exe")
                self.assertTrue(artifact.exists(), "installation removed incremental output")
                calls = checkout / "calls"
                if calls.exists():
                    self.assertEqual(calls.read_text().splitlines(), ["build:1"])
                else:
                    self.assertIn("--skip-build", flags)

    # #39311: the new build refuses the live runtime.toml before any binary is
    # replaced, so the running server and its editor are left as they were.
    def test_a_refused_runtime_toml_installs_nothing(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            build = root / "build"
            build.mkdir()
            binaries(build)
            preflight_helper(build, verdict_exit=1)
            prefix = root / "prefix"
            result = subprocess.run(["bash", str(SCRIPT), "--skip-build", "--build-dir", str(build),
                                     "--prefix", str(prefix),
                                     "--base-path", str(workspace(root))],
                                    capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("runtime.toml is not one this build accepts", result.stderr)
            self.assertIn("nothing was stopped or installed", result.stderr)
            self.assertFalse(prefix.exists(), "a build that refused the live runtime.toml was installed")
            self.assertFalse(any(call.startswith("validate-stores") for call in helper_calls(build)))

    # A history audit must not block binary replacement. The installed helper
    # still exposes that audit and its refusal for storage-format deployments.
    def test_local_install_does_not_run_the_stored_history_audit(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            build = root / "build"
            build.mkdir()
            binaries(build)
            preflight_helper(build, stores_exit=124)
            prefix = root / "prefix"
            base = workspace(root)
            stored = base / ".masc" / "keepers" / "history.jsonl"
            stored.parent.mkdir(parents=True)
            stored.write_bytes(b"unreadable historical record\n")
            result = subprocess.run(["bash", str(SCRIPT), "--skip-build", "--build-dir", str(build),
                                     "--prefix", str(prefix),
                                     "--base-path", str(base)],
                                    capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            calls = helper_calls(build)
            self.assertIn(f"validate-runtime-config --base-path {base}", calls)
            self.assertFalse(any(call.startswith("validate-stores") for call in calls))
            self.assertEqual((prefix / "masc").read_bytes(), (build / "main_eio.exe").read_bytes())
            self.assertEqual(stored.read_bytes(), b"unreadable historical record\n")
            audit = subprocess.run(
                [str(prefix / "masc-deployment-preflight-helper"),
                 "validate-stores", "--base-path", str(base)],
                capture_output=True, text=True)
            self.assertEqual(audit.returncode, 124)

    # Without --base-path the check runs on the workspace masc itself would use,
    # as the helper resolves it, and the install goes ahead once it passes.
    def test_an_unnamed_workspace_is_resolved_like_masc_and_checked(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            build = root / "build"
            build.mkdir()
            binaries(build)
            recorded = workspace(root)
            preflight_helper(build, unnamed_workspace=(recorded, "persisted_default"))
            prefix = root / "prefix"
            result = subprocess.run(["bash", str(SCRIPT), "--skip-build", "--build-dir", str(build),
                                     "--prefix", str(prefix)],
                                    env=unnamed_env(root), cwd=root, check=True, capture_output=True, text=True)
            self.assertIn(f"checking runtime.toml of {recorded} (workspace from persisted_default)", result.stdout)
            self.assertIn(f"validate-runtime-config --base-path {recorded}", helper_calls(build))
            self.assertTrue((prefix / "masc").is_file())

    # An install that cannot run the check installs nothing and exits 2, and
    # says what to do about it.
    def test_no_workspace_found_installs_nothing(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            build = root / "build"
            build.mkdir()
            binaries(build)
            preflight_helper(build, verdict_exit=1)
            prefix = root / "prefix"
            result = subprocess.run(["bash", str(SCRIPT), "--skip-build", "--build-dir", str(build),
                                     "--prefix", str(prefix)],
                                    env=unnamed_env(root), cwd=root, capture_output=True, text=True)
            self.assertEqual(result.returncode, 2, result.stderr)
            self.assertIn("Pass --base-path DIR.", result.stderr)
            self.assertIn("nothing installed", result.stderr)
            self.assertFalse(any(call.startswith("validate-runtime-config") for call in helper_calls(build)))
            self.assertFalse(any(call.startswith("validate-stores") for call in helper_calls(build)))
            self.assertFalse(prefix.exists(), "a binary was installed without a workspace to check")

    def test_skip_build_without_the_helper_installs_nothing(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            build = root / "build"
            build.mkdir()
            binaries(build)
            prefix = root / "prefix"
            result = subprocess.run(["bash", str(SCRIPT), "--skip-build", "--build-dir", str(build),
                                     "--prefix", str(prefix),
                                     "--base-path", str(workspace(root))],
                                    capture_output=True, text=True)
            self.assertEqual(result.returncode, 2, result.stderr)
            self.assertIn(str(build / "deployment_preflight_helper.exe"), result.stderr)
            self.assertIn("is missing", result.stderr)
            self.assertIn("drop --skip-build", result.stderr)
            self.assertIn("nothing installed", result.stderr)
            self.assertFalse(prefix.exists(), "a binary was installed without the helper")

    def test_skip_build_with_a_helper_older_than_the_check_installs_nothing(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            build = root / "build"
            build.mkdir()
            binaries(build)
            preflight_helper(build, old=True)
            prefix = root / "prefix"
            result = subprocess.run(["bash", str(SCRIPT), "--skip-build", "--build-dir", str(build),
                                     "--prefix", str(prefix),
                                     "--base-path", str(workspace(root))],
                                    capture_output=True, text=True)
            self.assertEqual(result.returncode, 2, result.stderr)
            self.assertIn("predates the check", result.stderr)
            self.assertIn("nothing installed", result.stderr)
            # An old helper's unsupported-command noise stays suppressed even
            # when missing preflight support refuses the installation.
            self.assertNotIn("unexpected helper call", result.stderr)
            self.assertFalse(prefix.exists(), "a binary was installed by a helper that cannot check")

    def test_helper_can_resolve_the_workspace_but_cannot_check_the_installation(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            build = root / "build"
            build.mkdir()
            binaries(build)
            helper = build / "deployment_preflight_helper.exe"
            helper.write_text(
                '#!/bin/sh\n'
                'case "$1" in\n'
                '  resolve-workspace) printf "workspace=resolved\\nroot=%s\\nsource=explicit_cli\\n" "$3" ;;\n'
                '  build-commit) echo old ;;\n'
                '  *) exit 124 ;;\n'
                'esac\n'
            )
            helper.chmod(0o755)
            prefix = root / "prefix"
            result = subprocess.run(["bash", str(SCRIPT), "--skip-build", "--build-dir", str(build),
                                     "--prefix", str(prefix), "--base-path", str(workspace(root))],
                                    capture_output=True, text=True)
            self.assertEqual(result.returncode, 2, result.stderr)
            self.assertFalse(prefix.exists())
            self.assertIn("drop --skip-build", result.stderr)

    def test_a_base_path_the_helper_cannot_resolve_installs_nothing(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            build = root / "build"
            build.mkdir()
            binaries(build)
            preflight_helper(build, named_unresolved=True)
            prefix = root / "prefix"
            named = workspace(root)
            result = subprocess.run(["bash", str(SCRIPT), "--skip-build", "--build-dir", str(build),
                                     "--prefix", str(prefix),
                                     "--base-path", str(named)],
                                    capture_output=True, text=True)
            self.assertEqual(result.returncode, 2, result.stderr)
            # The user did pass --base-path, so the advice is not to pass it.
            self.assertIn(f"could not resolve --base-path {named}", result.stderr)
            self.assertNotIn("Pass --base-path", result.stderr)
            self.assertFalse(prefix.exists(), "a binary was installed for a workspace nobody resolved")

    def test_new_helper_workspace_lookup_failure_installs_nothing(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            build = root / "build"
            build.mkdir()
            binaries(build)
            preflight_helper(build, resolve_failure=True)
            prefix = root / "prefix"
            result = subprocess.run(["bash", str(SCRIPT), "--skip-build", "--build-dir", str(build),
                                     "--prefix", str(prefix),
                                     "--base-path", str(workspace(root))],
                                    capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("resolve-workspace exited with status 42", result.stderr)
            # The helper's own error is the cause; the install names it instead
            # of reporting a missing workspace.
            self.assertIn("fixture workspace lookup failed", result.stderr)
            self.assertFalse(prefix.exists(), "a failed new helper skipped validation and installed binaries")

    def run_with_private_tmpdir(self, root, build, *arguments):
        scratch = root / "scratch"
        scratch.mkdir()
        env = dict(unnamed_env(root), TMPDIR=str(scratch))
        result = subprocess.run(["bash", str(SCRIPT), "--skip-build", "--build-dir", str(build),
                                 "--prefix", str(root / "prefix"),
                                 *arguments],
                                env=env, cwd=root, capture_output=True, text=True)
        return result, sorted(path.name for path in scratch.glob("masc-resolve-workspace.*"))

    def test_the_workspace_lookup_leaves_no_temporary_file(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            outcomes = {
                "lookup succeeds": dict(),
                "lookup fails": dict(resolve_failure=True),
                "answer has no root": dict(
                    unnamed_workspace="workspace=resolved\\nsource=persisted_default\\n"),
                "answer is invalid": dict(unnamed_workspace="workspace=bogus\\n"),
            }
            for label, helper_arguments in outcomes.items():
                with self.subTest(outcome=label):
                    case = root / label.replace(" ", "-")
                    case.mkdir()
                    build = case / "build"
                    build.mkdir()
                    binaries(build)
                    preflight_helper(build, **helper_arguments)
                    named = ("--base-path", str(workspace(case))) if label in ("lookup succeeds", "lookup fails") else ()
                    result, left = self.run_with_private_tmpdir(case, build, *named)
                    self.assertEqual(left, [], result.stderr)

    def test_a_signal_during_the_workspace_lookup_leaves_no_temporary_file(self):
        for signum in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
            with self.subTest(signal=signum.name), tempfile.TemporaryDirectory() as temporary:
                root = Path(temporary).resolve()
                build = root / "build"
                build.mkdir()
                binaries(build)
                preflight_helper(build, resolve_hang=True)
                scratch = root / "scratch"
                scratch.mkdir()
                env = dict(unnamed_env(root), TMPDIR=str(scratch))
                # A signal ignored by the test runner is inherited and cannot be trapped.
                restore = lambda: [signal.signal(name, signal.SIG_DFL)
                                   for name in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP)]
                process = subprocess.Popen(
                    ["bash", str(SCRIPT), "--skip-build", "--build-dir", str(build),
                     "--prefix", str(root / "prefix"),
                     "--base-path", str(workspace(root))],
                    env=env, cwd=root, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                    start_new_session=True, preexec_fn=restore)
                try:
                    # The helper records its call before it hangs, so the trap is set.
                    deadline = time.monotonic() + 30
                    while not any(call.startswith("resolve-workspace") for call in helper_calls(build)):
                        self.assertIsNone(process.poll(), "the install ended before the lookup began")
                        self.assertLess(time.monotonic(), deadline, "the lookup never began")
                        time.sleep(0.05)
                    os.killpg(process.pid, signum)
                    # Returns once every process of the group has closed the pipes.
                    process.communicate(timeout=30)
                finally:
                    if process.poll() is None:
                        os.killpg(process.pid, signal.SIGKILL)
                        process.communicate()
                self.assertEqual(sorted(path.name for path in scratch.glob("masc-resolve-workspace.*")), [])

    def test_a_silent_helper_failure_says_there_was_no_error_output(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            build = root / "build"
            build.mkdir()
            binaries(build)
            preflight_helper(build, resolve_failure_silent=True)
            result, _ = self.run_with_private_tmpdir(root, build, "--base-path", str(workspace(root)))
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("resolve-workspace exited with status 42", result.stderr)
            self.assertTrue(result.stderr.rstrip().endswith("Its error output:\n(none)"), result.stderr)

    # The helper that answers badly may also say why on stderr.
    def test_a_refused_workspace_answer_shows_the_helpers_error_output(self):
        answers = {
            "returned no root": "workspace=resolved\\nsource=persisted_default\\n",
            "returned an invalid workspace answer": "workspace=bogus\\n",
        }
        shown = {
            "a notice": ("fixture notice before the answer", "fixture notice before the answer"),
            "no notice": (None, "(none)"),
        }
        for refusal, answer in answers.items():
            for label, (notice, expected) in shown.items():
                with self.subTest(refusal=refusal, helper_stderr=label), \
                        tempfile.TemporaryDirectory() as temporary:
                    root = Path(temporary).resolve()
                    build = root / "build"
                    build.mkdir()
                    binaries(build)
                    preflight_helper(build, unnamed_workspace=answer, resolve_notice=notice)
                    result, _ = self.run_with_private_tmpdir(root, build)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn(refusal, result.stderr)
                    self.assertTrue(result.stderr.rstrip().endswith(f"Its error output:\n{expected}"),
                                    result.stderr)

    def test_an_invalid_or_unobservable_workspace_preserves_installed_binaries(self):
        kinds = ["file", "file_parent", "broken_link", "broken_link_parent"]
        if os.geteuid() != 0:
            kinds.append("unsearchable_parent")
        for kind in kinds:
            with self.subTest(kind=kind), tempfile.TemporaryDirectory() as temporary:
                root = Path(temporary).resolve()
                build = root / "build"
                build.mkdir()
                binaries(build)
                preflight_helper(build)
                prefix = root / "prefix"
                prefix.mkdir()
                installed = {name: ("installed " + name).encode() for name in
                             ("masc", "masc-tui",
                              "masc-deployment-preflight-helper", "masc-check-runtime-deployment-preflight")}
                for name, content in installed.items():
                    (prefix / name).write_bytes(content)
                selected = root / "selected"
                inaccessible = None
                if kind in ("file", "file_parent"):
                    selected.write_text("existing operator file")
                    if kind == "file_parent":
                        selected = selected / "workspace"
                elif kind in ("broken_link", "broken_link_parent"):
                    selected.symlink_to(root / "missing target", target_is_directory=True)
                    if kind == "broken_link_parent":
                        selected = selected / "workspace"
                else:
                    inaccessible = root / "private"
                    selected = inaccessible / "workspace"
                    selected.mkdir(parents=True)
                    inaccessible.chmod(0)
                try:
                    result = subprocess.run(
                        ["bash", str(SCRIPT), "--skip-build", "--build-dir", str(build),
                         "--prefix", str(prefix),
                         "--base-path", str(selected)],
                        capture_output=True, text=True)
                finally:
                    if inaccessible is not None:
                        inaccessible.chmod(0o700)
                self.assertEqual(
                    {name: (prefix / name).read_bytes() for name in installed}, installed,
                    f"{kind} replaced binaries without an observable workspace: {result.stdout}")
                self.assertEqual(result.returncode, 2, result.stderr)
                self.assertIn("nothing installed", result.stderr)
                self.assertFalse(any(call.startswith(("validate-runtime-config", "validate-stores"))
                                     for call in helper_calls(build)))

    # A named workspace that does not exist yet has no runtime.toml to judge;
    # the server creates it on its first start.
    def test_a_named_workspace_not_created_yet_is_reported_and_installed(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            build = root / "build"
            build.mkdir()
            binaries(build)
            preflight_helper(build, verdict_exit=1)
            prefix = root / "prefix"
            result = subprocess.run(["bash", str(SCRIPT), "--skip-build", "--build-dir", str(build),
                                     "--prefix", str(prefix),
                                     "--base-path", str(root / "not yet")],
                                    check=True, capture_output=True, text=True)
            self.assertIn("does not exist yet", result.stdout)
            self.assertFalse(any(call.startswith("validate-stores") for call in helper_calls(build)))
            self.assertTrue((prefix / "masc").is_file())
            self.assertRegex(result.stdout, r"install-local-build: server, Dashboard and exec shim took \d+s")
            self.assertRegex(result.stdout, r"install-local-build: finished the steps above in \d+s")

    # A resolved workspace with no root is an invalid answer, not a workspace
    # that does not exist yet: installing through it would skip the required
    # runtime.toml check and replace the deployed binaries unchecked.
    def test_a_resolved_workspace_without_a_root_installs_nothing(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            build = root / "build"
            build.mkdir()
            binaries(build)
            preflight_helper(build, unnamed_workspace="workspace=resolved\\nsource=persisted_default\\n")
            prefix = root / "prefix"
            result = subprocess.run(["bash", str(SCRIPT), "--skip-build", "--build-dir", str(build),
                                     "--prefix", str(prefix)],
                                    env=unnamed_env(root), cwd=root, capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("resolved the workspace but returned no root", result.stderr)
            self.assertIn("nothing installed", result.stderr)
            self.assertFalse(prefix.exists(), "a rootless resolved workspace was installed")

    def test_a_resolved_workspace_with_an_empty_root_installs_nothing(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            build = root / "build"
            build.mkdir()
            binaries(build)
            preflight_helper(build, unnamed_workspace="workspace=resolved\\nroot=\\nsource=persisted_default\\n")
            prefix = root / "prefix"
            result = subprocess.run(["bash", str(SCRIPT), "--skip-build", "--build-dir", str(build),
                                     "--prefix", str(prefix)],
                                    env=unnamed_env(root), cwd=root, capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("resolved the workspace but returned no root", result.stderr)
            self.assertIn("nothing installed", result.stderr)
            self.assertFalse(prefix.exists(), "an empty-root resolved workspace was installed")

    def test_unknown_option_is_refused_before_anything_is_installed(self):
        with tempfile.TemporaryDirectory() as temporary:
            prefix = Path(temporary) / "prefix"
            result = subprocess.run(["bash", str(SCRIPT), "--skip-build", "--prefix", str(prefix), "--bogus"],
                                    capture_output=True, text=True)
            self.assertEqual(result.returncode, 2)
            self.assertIn("unknown option: --bogus", result.stderr)
            self.assertFalse(prefix.exists())

    def test_the_build_goes_through_dune_local_and_a_refusal_installs_nothing(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            checkout = root / "checkout"
            (checkout / "scripts").mkdir(parents=True)
            shutil.copy2(SCRIPT, checkout / "scripts/install-local-build.sh")
            shutil.copy2(REPO / "scripts/release-companions.json", checkout / "scripts/release-companions.json")
            # Stands in for dune-local.sh refusing the switch: records where and
            # how it was called, then fails the way its guards do.
            record = root / "dune-local call"
            guard = checkout / "scripts/dune-local.sh"
            guard.write_text("#!/bin/sh\npwd > \"$RECORD\"\nprintf '%s\\n' \"$@\" >> \"$RECORD\"\n"
                             "echo '[dune-local] OCaml 5.5.0 detected; this repo requires exactly 5.5.1' >&2\n"
                             "exit 1\n")
            guard.chmod(0o755)
            prefix = root / "prefix"
            result = subprocess.run(["bash", str(checkout / "scripts/install-local-build.sh"), "--prefix", str(prefix)],
                                    env=dict(os.environ, RECORD=str(record)), capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("this repo requires exactly 5.5.1", result.stderr)
            self.assertFalse(prefix.exists(), "a build dune-local.sh refused was installed")
            cwd, *arguments = record.read_text().splitlines()
            self.assertEqual(Path(cwd).resolve(), checkout)
            self.assertEqual(arguments, ["build", "--root", str(checkout), "./bin/main_eio.exe",
                                         "./bin/masc_tui.exe",
                                         "./bin/deployment_preflight_helper.exe",
                                         "./bin/masc_exec_ssh_bootstrap.exe",
                                         "./bin/masc_addon_worker.exe",
                                         "./bin/masc_radio_decide.exe",
                                         "./bin/masc_radio_recording.exe",
                                         *[f"./bin/{program}.exe" for program in BROWSER_ADDON_PROGRAMS]])

    def test_install_waits_for_the_same_flock_and_keeps_it_during_the_build(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            scripts = root / "scripts"
            scripts.mkdir()
            script = shutil.copy2(SCRIPT, scripts)
            shutil.copy2(REPO / "scripts/release-companions.json", scripts)
            lock = root / "build.lock"
            env = dict(os.environ, MASC_DUNE_LOCK_HELD="0", MASC_DUNE_DRY_RUN="0",
                       DUNE_LOCAL_LOCK=str(lock), MASC_INSTALL_VIEW="plain")
            guard = scripts / "dune-local.sh"
            guard.write_text(f"""#!{sys.executable}
import fcntl, os
assert os.environ["MASC_DUNE_LOCK_HELD"] == "1"
with open(os.environ["DUNE_LOCAL_LOCK"], "a") as other:
    try:
        fcntl.flock(other, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        raise SystemExit(23)
    raise SystemExit("the installer released the lock before starting the build")
""")
            guard.chmod(0o755)
            with lock.open("a") as holder:
                fcntl.flock(holder, fcntl.LOCK_EX)
                command = ["bash", script, "--prefix", str(root / "prefix")]
                with subprocess.Popen(command, cwd=root, env=env, stdout=subprocess.PIPE,
                                      stderr=subprocess.STDOUT, text=True) as installer:
                    try:
                        self.assertTrue(select.select([installer.stdout], [], [], 10)[0])
                        self.assertIn("waiting for it to finish", installer.stdout.readline())
                    finally:
                        fcntl.flock(holder, fcntl.LOCK_UN)
                    output, _ = installer.communicate(timeout=20)
                    self.assertEqual(installer.returncode, 23, output)
                fcntl.flock(holder, fcntl.LOCK_EX | fcntl.LOCK_NB)

    def test_dune_local_shares_the_host_even_with_an_install_lock(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            home = root / "home"
            tools = home / ".local/bin"
            tools.mkdir(parents=True)
            env = dict(PATH=f"{root}:{os.environ['PATH']}", HOME=str(home),
                       MASC_DUNE_LOCK_HELD="1", MASC_OPAM_READ_LEASE_HELD="1",
                       MASC_SKIP_DEPS_CHECK="1", MASC_SKIP_OCAML_VERSION_CHECK="1")
            child = root / "launched"
            executable(root / "dune", 'run >> launched\nprintf "%s\\n" "$@" > argv\nexit 17')
            executable(root / "opam", 'probe >> opam-calls\nexit 12')
            gate = executable(tools / "agent-check", 'request >> requests\nexit 75')

            def invoke(*args: str, **settings: str) -> int:
                return subprocess.run(
                    ["bash", str(REPO / "scripts/dune-local.sh"), *args],
                    cwd=root, env={**env, **settings}, capture_output=True, timeout=10,
                ).returncode

            self.assertEqual(invoke("build", MASC_DUNE_DRY_RUN="1"), 0)
            self.assertFalse((root / "requests").exists())
            self.assertEqual(invoke("build", MASC_OPAM_READ_LEASE_HELD="0",
                                    MASC_SKIP_OCAML_VERSION_CHECK="0",
                                    MASC_SKIP_DEPS_CHECK="0"), 75)
            self.assertFalse((root / "opam-calls").exists())
            for command in ("build", "test", "runtest", "exec"):
                self.assertEqual(invoke("--root", ".", command), 75)
            self.assertTrue((root / "requests").exists())
            self.assertFalse(child.exists())

            gate.write_text('#!/bin/sh\n[ "$1" = -- ] || exit 64\nshift\nexec "$@"\n')
            with (root / "worktree.lock").open("wb") as held:
                fcntl.flock(held, fcntl.LOCK_EX)
                self.assertEqual(invoke("build", MASC_DUNE_LOCK_HELD="0",
                                        DUNE_LOCAL_LOCK=held.name), 75)
            self.assertFalse(child.exists())

            args = ["build", "--root", ".", "target with spaces"]
            self.assertEqual(invoke(*args), 17)
            self.assertEqual((root / "argv").read_text().splitlines(), args)
            gate.write_text("#!/bin/sh\nexit 75\n")
            self.assertEqual(invoke("build", RUNNER_ENVIRONMENT="github-hosted"), 17)
            self.assertEqual(invoke("build", RUNNER_ENVIRONMENT="self-hosted"), 75)
            self.assertEqual(invoke("build", MASC_DUNE_OPERATIONAL_BUILD="1"), 17)
            self.assertEqual(invoke("runtest", MASC_DUNE_OPERATIONAL_BUILD="1"), 75)

    def test_dune_share_keeps_one_test_identity_across_checkouts(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            tools = root / "home/.local/bin"
            tools.mkdir(parents=True)
            env = dict(PATH=f"{tools}:{os.environ['PATH']}", HOME=str(root / "home"),
                       MASC_DUNE_LOCK_HELD="1", MASC_OPAM_READ_LEASE_HELD="1",
                       MASC_SKIP_DEPS_CHECK="1", MASC_SKIP_OCAML_VERSION_CHECK="1")
            executable(tools / "dune", 'ran >> launched\nprintf "%s\\n" "$@" > argv\nexit 17')
            gate = executable(tools / "agent-check",
                              'called >> gates\nprintf "%s\\n" "$@" > request\n'
                              '[ "$1" = --share ] && [ "$3" = -- ] || exit 64\n'
                              'shift 3\nexec "$@"')
            def invoke(repo: Path, *args: str, **settings: str):
                script = repo / "scripts/dune-local.sh"
                return subprocess.run(["bash", str(script), "--share", "fixture-v2", *args],
                                      cwd=repo, env={**env, **settings}, capture_output=True, timeout=10)

            requests = []
            for name in ("one", "other checkout"):
                repo = root / name
                (repo / "scripts").mkdir(parents=True)
                subprocess.run(["git", "init", "-q"], cwd=repo, env=env, check=True)
                script = repo / "scripts/dune-local.sh"
                shutil.copy2(REPO / "scripts/dune-local.sh", script)
                for args in (("build", "binary"), ("test", "--root", ".."),
                             ("test", "--build-dir=../elsewhere"), ("runtest", "--watch"),
                             ("runtest", "--auto-promote")):
                    self.assertEqual(invoke(repo, *args).returncode, 64)
                self.assertEqual(invoke(repo, "test", DUNE_ROOT="..").returncode, 64)
                self.assertEqual(invoke(repo, "test", DUNE_BUILD_DIR="../elsewhere").returncode, 64)
                self.assertFalse((repo / "launched").exists())
                result = invoke(repo, "runtest", "test with spaces")
                self.assertEqual(result.returncode, 17, result.stderr)
                self.assertEqual((repo / "argv").read_text().splitlines(),
                                 ["runtest", "--root", str(repo), "test with spaces"])
                self.assertEqual((repo / "gates").read_text().splitlines(), ["called"])
                requests.append((repo / "request").read_text().splitlines())
            self.assertEqual(requests[0], requests[1])
            self.assertEqual(requests[0], ["--share", "fixture-v2", "--", "./scripts/dune-local.sh",
                                            "runtest", "test with spaces"])
            gate.write_text("#!/bin/sh\nexit 75\n")
            self.assertEqual(invoke(repo, "test").returncode, 75)
            env["HOME"] = str(root / "unconfigured")
            self.assertEqual(invoke(repo, "test").returncode, 75)
            self.assertEqual((repo / "launched").read_text().splitlines(), ["ran"])

    def test_shared_host_distinguishes_development_from_server_operations(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            scripts = root / "scripts"
            scripts.mkdir()
            for script in (SCRIPT, REPO / "scripts/dune-local.sh", REPO / "scripts/release-companions.json"):
                shutil.copy2(script, scripts)
            shutil.copy2(REPO / "start-masc.sh", root)
            tools = root / "home/.local/bin"
            tools.mkdir(parents=True)
            calls = root / "calls"
            gate = executable(tools / "agent-check", 'slot >> "$CALLS"\nexit 75')
            executable(tools / "opam", "")
            executable(tools / "dune", 'dune >> "$CALLS"\nexit 17')
            executable(scripts / "build-music-studio.sh",
                       'music >> "$CALLS"\necho "$CARGO_BUILD_JOBS $RAYON_NUM_THREADS $GOMAXPROCS" > limits')
            design = executable(scripts / "build-design-studio.sh", 'design >> "$CALLS"')
            executable(scripts / "build-dashboard-if-needed.sh", 'dashboard >> "$CALLS"')
            prefix = root / "test prefix"
            start = ["start-masc.sh", "--base-path", str(root / "test workspace")]
            env = dict(PATH=f"{tools}:{os.environ['PATH']}", HOME=str(root / "home"),
                       CALLS=str(calls), DUNE_LOCAL_LOCK=str(root / "build.lock"),
                       MASC_OPAM_READ_LEASE_HELD="1", MASC_SKIP_DEPS_CHECK="1",
                       MASC_SKIP_OCAML_VERSION_CHECK="1", MASC_DASHBOARD_BUILD_BLOCKING="1")

            def run(args: list[str], code: int, expected: list[str]) -> None:
                calls.write_text("")
                result = subprocess.run(["bash", *args], cwd=root, env=env,
                                        timeout=10, capture_output=True, text=True)
                self.assertEqual(result.returncode, code, result.stderr)
                self.assertEqual(calls.read_text().splitlines(), expected)
                self.assertFalse(prefix.exists())

            run([*start, "--build-only"], 75, ["slot"])
            run([*start, "--stdio", "--build-only"], 75, ["slot"])
            # Operational calls reach Dune but cannot install or start on failure.
            install = ["scripts/install-local-build.sh", "--prefix", str(prefix)]
            run(install, 17, ["music", "design", "dune"])
            self.assertEqual((root / "limits").read_text().split(), ["2", "2", "2"])
            # Installing without the drawing engine must still try the binary build.
            executable(design, 'design >> "$CALLS"\nexit 1')
            env.update(CARGO_BUILD_JOBS="1", RAYON_NUM_THREADS="1", GOMAXPROCS="1")
            run(install, 17, ["music", "design", "dune"])
            self.assertEqual((root / "limits").read_text().split(), ["1", "1", "1"])
            run(start, 17, ["dashboard", "dune"])
            gate.write_text('#!/bin/sh\necho slot >> "$CALLS"\nshift\nexport SLOT_HELD=1\nexec "$@"\n')
            executable(tools / "dune", 'dune >> "$CALLS"\n[ "$DUNE_JOBS" = 2 ]')
            built = root / "_build/default/bin"
            built.mkdir(parents=True)
            executable(built / "main_eio.exe", 'server >> "$CALLS"\n'
                       '[ -z "$SLOT_HELD$MASC_DUNE_OPERATIONAL_BUILD" ]')
            run([*start, "--build-only"], 0, ["slot", "dune", "slot", "dashboard"])
            run(start, 0, ["dashboard", "dune", "server"])

    def test_dune_local_checks_mounts_on_both_sides_of_a_symlink(self):
        # A free host lock cannot rule out an active build in the Docker VM.
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            build = root / "store" / "build files"
            build.mkdir(parents=True)
            (build / ".lock").touch()
            checkout = root / "checkout"
            checkout.mkdir()
            worktree = root / "worktree"
            worktree.symlink_to(checkout)
            alias = worktree / "_build"
            alias.symlink_to(build)
            source = root / "mounted"
            source.symlink_to(build.parent)
            other = root / "store" / "build files-old"
            other.mkdir()
            executable(root / "lsof", "123")
            executable(root / "lockf", "free")
            docker = root / "docker"
            docker.write_text('#!/bin/sh\ncase "$1" in\n'
                              '  ps) echo abc ;;\n  inspect) echo "$MOUNT_SOURCE" ;;\n'
                              '  *) exit 1 ;;\nesac\n')
            docker.chmod(0o755)
            executable(root / "dune", "stub")
            for directory, mount, expected in (
                (alias, build, 75), (alias, build.parent, 75),
                (build, source, 75), (alias, source, 75),
                (alias, checkout, 75), (alias, other, 0),
            ):
                with self.subTest(directory=directory, mount=mount):
                    env = dict(PATH=f"{root}:{os.environ['PATH']}", HOME=str(root),
                               DUNE_BUILD_DIR=str(directory), MOUNT_SOURCE=str(mount),
                               MASC_DUNE_LOCK_HELD="1", MASC_OPAM_READ_LEASE_HELD="1",
                               MASC_SKIP_DEPS_CHECK="1", MASC_SKIP_OCAML_VERSION_CHECK="1",
                               MASC_DUNE_LOCK_DIAG="0")
                    result = subprocess.run(["bash", str(REPO / "scripts/dune-local.sh"), "build"],
                                            cwd=root, env=env, capture_output=True, text=True)
                    self.assertEqual(result.returncode, expected, result.stderr)

    def test_dune_local_takes_the_install_build_line(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            build = root / "build"
            build.mkdir()
            binaries(build)
            preflight_helper(build)
            # A dry run prints the Dune command and runs nothing, so the real
            # script is checked for taking these arguments without a switch.
            # The install also builds with pnpm and cargo. This checkout has
            # nothing for them, so they change no file of the real one.
            checkout = root / "checkout"
            for name in ("install-local-build.sh", "dune-local.sh", "check-runtime-deployment-preflight.sh",
                         "release-companions.json", "lib/install-dashboard-beside-binary.sh"):
                copy = checkout / "scripts" / name
                copy.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(REPO / "scripts" / name, copy)
            result = subprocess.run(["bash", str(checkout / "scripts/install-local-build.sh"),
                                     "--build-dir", str(build), "--prefix", str(root / "prefix"),
                                     "--base-path", str(workspace(root))],
                                    env=dict(os.environ, MASC_DUNE_DRY_RUN="1"),
                                    check=True, capture_output=True, text=True)
            self.assertIn("[dune-local] command: dune build --root", result.stderr)
            self.assertIn("./bin/masc_exec_ssh_bootstrap.exe", result.stderr)
            self.assertTrue((root / "prefix/masc").is_file())

    # #39224: the gate resolves its helper beside itself first, so a prefix
    # that holds only the server runs whatever helper was installed last. The
    # install must put the pair in the prefix with the server.
    def test_the_preflight_pair_is_installed_with_the_server(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            build = root / "build"
            build.mkdir()
            binaries(build)
            preflight_helper(build)
            prefix = root / "prefix"
            result = subprocess.run(["bash", str(SCRIPT), "--skip-build", "--build-dir", str(build),
                                     "--prefix", str(prefix),
                                     "--base-path", str(workspace(root))],
                                    check=True, capture_output=True, text=True)
            self.assertTrue((prefix / "masc-deployment-preflight-helper").is_file())
            self.assertTrue((prefix / "masc-check-runtime-deployment-preflight").is_file())
            self.assertIn("masc-deployment-preflight-helper", result.stdout)

    # A prefix that already holds an older pair from a previous install is not
    # touched when the install is refused for want of a helper: the stale gate
    # stays callable only with the server it was installed with (#39224).
    def test_no_helper_with_a_pre_existing_pair_refuses_and_installs_nothing(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            build = root / "build"
            build.mkdir()
            binaries(build)
            prefix = root / "prefix"
            prefix.mkdir()
            old_masc = executable(prefix / "masc", "old masc")
            old_gate = executable(prefix / "masc-check-runtime-deployment-preflight", "old gate")
            old_helper = executable(prefix / "masc-deployment-preflight-helper", "old helper")
            before_masc, before_gate, before_helper = (
                old_masc.read_text(), old_gate.read_text(), old_helper.read_text())
            result = subprocess.run(["bash", str(SCRIPT), "--skip-build", "--build-dir", str(build),
                                     "--prefix", str(prefix),
                                     "--base-path", str(workspace(root))],
                                    capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("is missing", result.stderr)
            self.assertIn("nothing installed", result.stderr)
            self.assertIn(str(build / "deployment_preflight_helper.exe"), result.stderr)
            self.assertEqual(old_gate.read_text(), before_gate, "stale gate was touched")
            self.assertEqual(old_helper.read_text(), before_helper, "stale helper was touched")
            self.assertEqual(old_masc.read_text(), before_masc,
                              "the server was replaced by an install that was refused")


if __name__ == "__main__":
    unittest.main()
