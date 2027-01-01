#!/usr/bin/env python3
"""A local install pairs the server with a shim from its checkout or a CI artifact."""
from contextlib import ExitStack
import fcntl
import hashlib
import os
from pathlib import Path
import platform
import shutil
import signal
import stat
import subprocess
import tempfile
import time
import unittest

import test_install_local_build as local_build

SCRIPT = local_build.SCRIPT
ARM64 = "masc-exec-shim-linux-arm64"
OLD_SHIM = b"shim of an older release\n"
# The source identity the fixture build declares. Its own value, so a test
# cannot pass by agreeing with this checkout's Source_identity.current.
BUILD_SOURCE = "a" * 40 + "/clean"
# A release cut from another source.
OTHER_SOURCE = "b" * 40 + "/modified:" + "c" * 40
# The source of a later commit, for a second rebuild.
LATER_SOURCE = "d" * 40 + "/clean"
PREVIOUS = "masc-exec-shim.previous"
# ELF e_machine values (offset 18, little-endian).
EM_AARCH64 = 0xB7
EM_X86_64 = 0x3E
EM_ARM = 0x28
GUEST_ARCHES = ((EM_AARCH64, "arm64"), (EM_X86_64, "amd64"))
BY_HAND = "scripts/remote-ssh/build-shim.sh --arch"

# Stands in for scripts/remote-ssh/build-shim.sh, which needs an engine. It
# records the directory it runs in and its arguments as one line in
# build-shim-calls at the checkout root. Like the real script it writes to
# <checkout>/<--out>/masc-exec-shim-linux-<arch>, so an --out that is not
# relative to the checkout leaves nothing there. It copies the shim the case
# put at fixture-shim-<arch>, and fails as a Docker that is not running when
# fixture-build-fails exists. --check-engine fails while fixture-engine-stopped
# exists.
FAKE_BUILD_SHIM = '''#!/bin/sh
top=$(pwd -P)
printf '%s %s\\n' "$top" "$*" >> "$(dirname "$0")/../../build-shim-calls"
arch=""
out=""
while [ $# -gt 0 ]; do
  case "$1" in
    --arch) arch=$2; shift 2 ;;
    --out) out=$2; shift 2 ;;
    --check-engine) [ ! -f "$top/fixture-engine-stopped" ]; exit ;;
    *) echo "unexpected argument $1" >&2; exit 2 ;;
  esac
done
if [ -f "$top/fixture-build-fails" ]; then
  echo "fixture: Cannot connect to the Docker daemon" >&2
  exit 1
fi
cp "$top/fixture-shim-$arch" "$top/$out/masc-exec-shim-linux-$arch"
'''

# Stands in for lib/build_commit/probe-commit.sh, which asks git. With
# --print-env it prints the lines for the source written in
# fixture-checkout-source at the checkout root, and fails as a checkout with no
# source identity when that file is missing.
FAKE_PROBE = '''#!/bin/sh
[ "$1" = --print-env ] || { echo "unexpected arguments $*" >&2; exit 2; }
top=$(pwd -P)
[ -f "$top/fixture-checkout-source" ] || { echo "fixture: no source identity" >&2; exit 2; }
source=$(cat "$top/fixture-checkout-source")
printf 'MASC_BUILD_COMMIT=%s\\n' "${source%%/*}"
printf 'MASC_BUILD_COMMIT_UNIX_TS=0\\n'
printf 'MASC_BUILD_SOURCE_STATE=%s\\n' "${source#*/}"
'''


# The literal a binary built from [source] carries (RFC
# host-and-shim-share-one-build-identity).
def declaring(source):
    return f"MASC_SOURCE_IDENTITY={source};".encode()


def sha256(content):
    return hashlib.sha256(content).hexdigest()


# The server binary links the same Source_identity as the shim, so it carries
# the same declaration; [source] None is a build that carries none.
def server_declaring(build, source=BUILD_SOURCE):
    server = build / "main_eio.exe"
    declaration = "" if source is None else f"# {declaring(source).decode()}\n"
    server.write_text(f"#!/bin/sh\n{declaration}")
    server.chmod(0o755)


# A build whose server declares [source].
# [unnamed_workspace] is what the helper answers when --base-path is not given.
def build_naming(root, source=BUILD_SOURCE, unnamed_workspace=None):
    build = root / "build"
    build.mkdir()
    local_build.binaries(build)
    server_declaring(build, source)
    local_build.preflight_helper(build, unnamed_workspace=unnamed_workspace)
    return build


# The sidecar the release installer writes: the release's SHA256SUMS line for
# the asset it installed.
def sidecar_line(content, asset=ARM64):
    return f"{sha256(content)}  {asset}\n"


def shim_artifact(root, content, asset=ARM64):
    directory = root / "CI shim bundle"
    directory.mkdir()
    (directory / asset).write_bytes(content)
    (directory / "SHA256SUMS").write_text(
        sidecar_line(content, asset) + sidecar_line(b'{}', "build-receipt.json"))
    return directory


# The workspace's shim directory as the release installer leaves it: the
# binary, and beside it the sidecar. Without [sidecar] it is what
# scripts/remote-ssh/build-shim.sh leaves: a source build.
def workspace_with_shim(root, content=OLD_SHIM, sidecar: str | None = sidecar_line(OLD_SHIM)):
    base = local_build.workspace(root)
    directory = base / ".masc/microvm/shim"
    directory.mkdir(parents=True)
    shim = directory / "masc-exec-shim"
    shim.write_bytes(content)
    shim.chmod(0o755)
    if sidecar is not None:
        (directory / "masc-exec-shim.sha256").write_text(sidecar)
    return base, shim, directory / "masc-exec-shim.sha256"


def shim_directory(shim):
    return sorted(path.name for path in shim.parent.iterdir())


PAIR = ["masc-exec-shim", "masc-exec-shim.sha256"]


# The first bytes of a 64-bit ELF executable for [machine], then the source
# declaration a shim of [source] carries, or none when [source] is None.
def elf(machine, source, little_endian=True):
    data = 1 if little_endian else 2
    order = "little" if little_endian else "big"
    header = (b"\x7fELF" + bytes([2, data, 1, 0]) + bytes(8)
              + (2).to_bytes(2, order) + machine.to_bytes(2, order))
    declaration = b"" if source is None else declaring(source)
    return header + declaration + b"\nshim\n"


# A git checkout that holds the real install-local-build.sh, the stand-in
# build-shim.sh, which builds [built] for each guest architecture, and the
# stand-in probe, which says the checkout is [source]. The install reads a
# checkout's source only at the top of a git work tree.
def checkout(root, built=lambda machine: elf(machine, BUILD_SOURCE), build_fails=False,
             source: str | None = BUILD_SOURCE):
    repo = root / "checkout"
    scripts = repo / "scripts"
    (scripts / "lib").mkdir(parents=True)
    subprocess.run(["git", "init", "--quiet", str(repo)], check=True)
    (scripts / "remote-ssh").mkdir()
    shutil.copy2(local_build.SCRIPT, scripts / local_build.SCRIPT.name)
    shutil.copy2(local_build.REPO / "scripts/release-companions.json", scripts / "release-companions.json")
    shutil.copy2(local_build.REPO / "scripts/lib/install-dashboard-beside-binary.sh", scripts / "lib")
    local_build.executable(scripts / "check-runtime-deployment-preflight.sh", "fixture-preflight")
    stub = scripts / "remote-ssh/build-shim.sh"
    stub.write_text(FAKE_BUILD_SHIM)
    stub.chmod(0o755)
    probe = repo / "lib/build_commit/probe-commit.sh"
    probe.parent.mkdir(parents=True)
    probe.write_text(FAKE_PROBE)
    if source is not None:
        (repo / "fixture-checkout-source").write_text(source)
    for machine, arch in GUEST_ARCHES:
        (repo / f"fixture-shim-{arch}").write_bytes(built(machine))
    if build_fails:
        (repo / "fixture-build-fails").touch()
    return repo


# The install's environment, with a hooks directory first on PATH where a
# case can put a stand-in for a program the script runs.
def hooked_env(root):
    hooks = root / "hooks"
    hooks.mkdir(exist_ok=True)
    env = local_build.unnamed_env(root)
    env["PATH"] = str(hooks) + os.pathsep + env["PATH"]
    return env


# An mv that refuses the one rename whose source and target match the shell
# patterns [source] and [target], and is the real mv for every other.
# hooked_env puts the hooks directory first on PATH.
def refusing_mv(root, source, target):
    hooks = root / "hooks"
    hooks.mkdir(exist_ok=True)
    mv = hooks / "mv"
    mv.write_text(f'''#!/bin/sh
for target; do :; done
case "$1 -> $target" in
  {source}" -> "{target}) echo "fixture: mv refused" >&2; exit 1 ;;
esac
exec {shutil.which("mv")} "$@"
''')
    mv.chmod(0o755)


def refusing_publish(repo, source, target):
    helper = repo / "scripts/lib/install-dashboard-beside-binary.sh"
    helper.chmod(helper.stat().st_mode | stat.S_IWUSR)
    with helper.open("a") as script:
        script.write(f"""
dashboard_install_replace() {{
  case "$1 -> $2" in {source}" -> "{target}) return 1 ;; esac
  "$preflight_helper" install-replace -- "$1" "$2"
}}
""")


# An mv that sends [signal] to the shell that called it, the subshell of the
# step, before each rename whose source and target match one of the shell
# pattern pairs in [renames]. It then waits, so a shell that runs its cleanup
# the moment the signal arrives runs it beside a rename that has not happened
# yet. It is the real mv for every other rename.
def signalling_mv(root, signal, renames):
    hooks = root / "hooks"
    hooks.mkdir(exist_ok=True)
    mv = hooks / "mv"
    arms = "\n".join(f'  {source}" -> "{target}) kill -{signal} "$PPID"; sleep 0.3 ;;'
                     for source, target in renames)
    mv.write_text(f'''#!/bin/sh
for target; do :; done
case "$1 -> $target" in
{arms}
esac
exec {shutil.which("mv")} "$@"
''')
    mv.chmod(0o755)


# The shells a host runs the script with: the bash first on PATH and, where
# that is another program, /bin/bash (3.2 on macOS).
def shells():
    found = {}
    for candidate in (shutil.which("bash"), "/bin/bash"):
        if candidate and Path(candidate).exists():
            found.setdefault(os.path.realpath(candidate), candidate)
    return list(found.values())


# Without [base] the install names no workspace, as the operator's own call
# does.
def install(root, repo, build, base, *more, shell="bash"):
    named = [] if base is None else ["--base-path", str(base)]
    return subprocess.run(
        [shell, str(repo / "scripts" / local_build.SCRIPT.name), "--skip-build",
         "--build-dir", str(build), "--prefix", str(root / "prefix"),
         *named, *more],
        env=hooked_env(root), cwd=root, capture_output=True, text=True)


def build_calls(repo):
    calls = repo / "build-shim-calls"
    return calls.read_text().splitlines() if calls.exists() else []


# What install-local-build left of its build directories in the checkout.
def leftover_builds(repo):
    out = repo / "dist/remote-ssh"
    return sorted(p.name for p in out.iterdir()) if out.exists() else []


class CheckoutGuestShim(unittest.TestCase):
    # A refused install changes nothing: the shim still holds [content] and
    # has no company, the checkout keeps no build directory, and no binary
    # was installed.
    def refused(self, content, result, root, repo, shim):
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("nothing installed", result.stderr)
        self.assertEqual(shim.read_bytes(), content)
        self.assertEqual(shim_directory(shim), ["masc-exec-shim"])
        self.assertEqual(leftover_builds(repo), [])
        self.assertFalse((root / "prefix").exists(),
                         "the server was replaced beside a shim it refuses")

    def test_a_failed_server_publish_restores_shim_checksum_and_previous_copy(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            repo = checkout(root)
            old = elf(EM_AARCH64, OTHER_SOURCE)
            base, shim, sidecar = workspace_with_shim(root, content=old, sidecar=sidecar_line(old))
            previous = shim.parent / PREVIOUS
            previous.write_bytes(b"earlier shim")
            prefix = root / "prefix"
            prefix.mkdir()
            server = local_build.executable(prefix / "masc", "original server")
            before = {path: path.read_bytes() for path in (server, shim, sidecar, previous)}

            refusing_publish(repo, "*", "*/prefix/masc")
            result = install(root, repo, build_naming(root), base)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("could not publish the server", result.stderr)
            self.assertEqual(len(build_calls(repo)), 1)
            for path, content in before.items():
                self.assertEqual(path.read_bytes(), content, str(path))
            self.assertEqual(shim_directory(shim), sorted([*PAIR, PREVIOUS]))

    def test_another_prefix_waits_for_the_workspace_shim_rollback(self):
        with tempfile.TemporaryDirectory() as temporary, ExitStack() as children:
            root = Path(temporary).resolve()
            old = elf(EM_AARCH64, OTHER_SOURCE)
            base, shim, sidecar = workspace_with_shim(root, content=old, sidecar=sidecar_line(old))
            first, second = root / "first", root / "second"

            def launch(directory, source):
                # Distinct checkouts, build locks (fd 7) and prefix parents
                # (fd 9) leave only the live shim directory (fd 8) in common.
                repo = checkout(directory)
                build = build_naming(directory, source)
                artifact = shim_artifact(directory, elf(EM_AARCH64, source))
                if directory == first:
                    lib = repo / "scripts/lib/install-dashboard-beside-binary.sh"
                    lib.chmod(lib.stat().st_mode | stat.S_IWUSR)
                    with lib.open("a") as script:
                        script.write("""
dashboard_install_replace() {
  if [ "$2" = "$prefix/masc" ]; then
    rm "$build_dir/deployment_preflight_helper.exe"
    return 1
  fi
  if [ "$2" = "$workspace_shim_dir/masc-exec-shim" ]; then
    : > "$repo/restoring"
    read -r release || return 1
  fi
  "$preflight_helper" install-replace -- "$1" "$2"
}
""")
                else:
                    # The prefix does not exist until after the parent lock.
                    # Observe the second request, then run the actual helper.
                    helper = build / "deployment_preflight_helper.exe"
                    helper.write_text("""#!/bin/sh
if [ "$1" = install-lock ] && [ -d "$FIXTURE_ROOT/prefix" ]; then
  : > "$FIXTURE_ROOT/checkout/requested"
fi
""" + helper.read_text())
                env = dict(hooked_env(directory), FIXTURE_ROOT=str(directory),
                           DUNE_LOCAL_LOCK=str(directory / "build.lock"),
                           MASC_DUNE_LOCK_HELD="0", MASC_DUNE_DRY_RUN="0", MASC_INSTALL_VIEW="plain")
                child = children.enter_context(subprocess.Popen(
                    ["bash", repo / "scripts" / SCRIPT.name, "--skip-build", "--build-dir", build,
                     "--prefix", directory / "prefix", "--base-path", base,
                     "--guest-shim-artifact", artifact, "--no-document-image", "--workspace-pool", "off"],
                    env=env, cwd=directory, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                    stderr=subprocess.PIPE, text=True))
                children.callback(child.kill)
                return child

            def wait_for(child, path):
                deadline = time.monotonic() + 15
                while not path.exists() and child.poll() is None and time.monotonic() < deadline:
                    time.sleep(0.02)
                self.assertTrue(path.exists(), f"installer did not reach {path}")

            reverting = launch(first, BUILD_SOURCE)
            wait_for(reverting, first / "checkout/restoring")
            self.assertFalse((first / "build/deployment_preflight_helper.exe").exists())
            outsider = os.open(shim.parent, os.O_RDONLY)
            children.callback(os.close, outsider)
            with self.assertRaises(BlockingIOError):
                fcntl.flock(outsider, fcntl.LOCK_EX | fcntl.LOCK_NB)
            contender = launch(second, LATER_SOURCE)
            wait_for(contender, second / "checkout/requested")
            self.assertIsNone(contender.poll())
            self.assertFalse((second / "prefix/masc").exists())
            self.assertEqual(shim.read_bytes(), elf(EM_AARCH64, BUILD_SOURCE))
            _, err = reverting.communicate("resume\n", timeout=20)
            self.assertEqual(reverting.returncode, 1, err)
            _, err = contender.communicate(timeout=20)
            self.assertEqual(contender.returncode, 0, err)
            fcntl.flock(outsider, fcntl.LOCK_EX | fcntl.LOCK_NB)
            self.assertFalse((first / "prefix").exists())
            self.assertEqual((second / "prefix/masc").read_bytes(), (second / "build/main_eio.exe").read_bytes())
            self.assertEqual((shim.parent / PREVIOUS).read_bytes(), old)
            self.assertEqual(shim.read_bytes(), elf(EM_AARCH64, LATER_SOURCE))
            self.assertEqual(sidecar.read_text(), sidecar_line(shim.read_bytes()))
            self.assertEqual(shim_directory(shim), sorted([*PAIR, PREVIOUS]))

    def test_term_to_the_installer_pid_rolls_back_with_the_build_lock(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            repo = checkout(root)
            old = elf(EM_AARCH64, OTHER_SOURCE)
            recorded = sidecar_line(old)
            base, shim, sidecar = workspace_with_shim(root, content=old, sidecar=recorded)
            build = build_naming(root)
            prefix = root / "prefix"
            stub = repo / "scripts/remote-ssh/build-shim.sh"
            stub.write_text(stub.read_text().replace(
                'cp "$top/fixture-shim-$arch"',
                'touch "$top/fixture-ready"\n'
                'while [ ! -e "$top/fixture-release" ]; do sleep 0.02; done\n'
                'cp "$top/fixture-shim-$arch"',
            ))
            env = hooked_env(root)
            for override in ("MASC_DUNE_LOCK_HELD", "MASC_DUNE_DRY_RUN"):
                env.pop(override, None)
            env["DUNE_LOCAL_LOCK"] = str(root / "build.lock")
            command = ["bash", str(repo / "scripts" / SCRIPT.name), "--skip-build",
                       "--build-dir", str(build), "--prefix", str(prefix), "--base-path", str(base)]
            with subprocess.Popen(command, cwd=root, env=env, stdout=subprocess.PIPE,
                                  stderr=subprocess.PIPE, text=True) as installer:
                try:
                    deadline = time.monotonic() + 10
                    ready = repo / "fixture-ready"
                    while not ready.exists() and installer.poll() is None and time.monotonic() < deadline:
                        time.sleep(0.02)
                    self.assertTrue(ready.exists(), "install did not reach shim preparation")
                    installer.send_signal(signal.SIGTERM)
                finally:
                    (repo / "fixture-release").touch()
                    _, stderr = installer.communicate(timeout=20)
            self.assertEqual(installer.returncode, 143, stderr)
            self.assertEqual(shim.read_bytes(), old)
            self.assertEqual(sidecar.read_text(), recorded)
            self.assertEqual(shim_directory(shim), PAIR)
            self.assertFalse(prefix.exists())

    def test_a_shim_of_this_build_is_kept_and_nothing_is_built(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            repo = checkout(root)
            current = elf(EM_AARCH64, BUILD_SOURCE)
            base, shim, _ = workspace_with_shim(root, content=current, sidecar=None)
            inode = shim.stat().st_ino
            result = install(root, repo, build_naming(root), base)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(build_calls(repo), [])
            self.assertEqual(shim.stat().st_ino, inode, "a current shim was replaced")
            self.assertEqual(shim_directory(shim), ["masc-exec-shim"])
            self.assertIn(f"already declares this build's source identity {BUILD_SOURCE}",
                          result.stdout)
            self.assertTrue((root / "prefix/masc").is_file())

    def test_a_workspace_without_a_shim_is_given_none(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            repo = checkout(root)
            base = local_build.workspace(root)
            result = install(root, repo, build_naming(root), base)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(build_calls(repo), [])
            self.assertFalse((base / ".masc/microvm").exists())
            self.assertNotIn("guest exec shim", result.stdout + result.stderr)

    def test_a_ci_artifact_replaces_the_shim_without_a_builder_or_matching_checkout(self):
        for machine, arch in GUEST_ARCHES:
            with self.subTest(arch=arch), tempfile.TemporaryDirectory() as temporary:
                root = Path(temporary).resolve()
                repo = checkout(root, build_fails=True, source=OTHER_SOURCE)
                old = elf(machine, OTHER_SOURCE)
                asset = f"masc-exec-shim-linux-{arch}"
                base, shim, sidecar = workspace_with_shim(root, old, sidecar_line(old, asset))
                current = elf(machine, BUILD_SOURCE)
                bundle = shim_artifact(root, current, asset)
                result = install(root, repo, build_naming(root), base,
                                 "--guest-shim-artifact", bundle.name)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(build_calls(repo), [])
                self.assertEqual(shim.read_bytes(), current)
                self.assertTrue(os.access(shim, os.X_OK))
                self.assertEqual(sidecar.read_text(), sidecar_line(current, asset))
                self.assertEqual((shim.parent / PREVIOUS).read_bytes(), old)
                self.assertTrue((root / "prefix/masc").is_file())
                again = install(root, repo, root / "build", base,
                                "--guest-shim-artifact", bundle.name)
                self.assertEqual(again.returncode, 0, again.stderr)
                self.assertEqual(build_calls(repo), [])
                self.assertEqual((shim.parent / PREVIOUS).read_bytes(), old)

    def test_a_ci_artifact_provisions_the_first_shim(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            repo = checkout(root, build_fails=True)
            base = local_build.workspace(root)
            machine, arch = (GUEST_ARCHES[0] if platform.system() == "Darwin"
                             or platform.machine() in ("arm64", "aarch64") else GUEST_ARCHES[1])
            asset = f"masc-exec-shim-linux-{arch}"
            current = elf(machine, BUILD_SOURCE)
            bundle = shim_artifact(root, current, asset)
            result = install(root, repo, build_naming(root), base,
                             "--guest-shim-artifact", str(bundle))
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(build_calls(repo), [])
            shim = base / ".masc/microvm/shim/masc-exec-shim"
            self.assertEqual(shim.read_bytes(), current)
            self.assertEqual(shim_directory(shim), PAIR)
            self.assertEqual(shim.with_suffix(".sha256").read_text(), sidecar_line(current, asset))

    def test_invalid_or_unpublishable_ci_artifacts_leave_the_installed_pair(self):
        for problem in ("source", "architecture", "checksum", "no_checksum", "publish_checksum"):
            with self.subTest(problem=problem), tempfile.TemporaryDirectory() as temporary:
                root = Path(temporary).resolve()
                repo = checkout(root, build_fails=True)
                old = elf(EM_AARCH64, OTHER_SOURCE)
                base, shim, sidecar = workspace_with_shim(root, old, sidecar_line(old))
                previous = shim.parent / PREVIOUS
                previous.write_bytes(b"previous shim")
                prefix = root / "prefix"
                prefix.mkdir()
                server = local_build.executable(prefix / "masc", "original server")
                before = {path: path.read_bytes() for path in (server, shim, sidecar, previous)}
                machine = EM_X86_64 if problem == "architecture" else EM_AARCH64
                source = OTHER_SOURCE if problem == "source" else BUILD_SOURCE
                bundle = shim_artifact(root, elf(machine, source))
                if problem == "checksum":
                    with (bundle / ARM64).open("ab") as binary:
                        binary.write(b"tampered")
                elif problem == "no_checksum":
                    (bundle / "SHA256SUMS").write_text(sidecar_line(b'{}', "build-receipt.json"))
                elif problem == "publish_checksum":
                    refusing_publish(repo, "*/masc-exec-shim.sha256.partial.*", "*/masc-exec-shim.sha256")
                result = install(root, repo, build_naming(root), base,
                                 "--guest-shim-artifact", str(bundle))
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(build_calls(repo), [])
                for path, content in before.items():
                    self.assertEqual(path.read_bytes(), content, str(path))
                self.assertEqual(shim_directory(shim), sorted([*PAIR, PREVIOUS]))

    # The browser Add-on programs are checked before the shim step, so a
    # refused install leaves the shim, its sidecar and the prefix as they were.
    def test_invalid_browser_addon_inputs_leave_installed_programs_and_guest_shim_untouched(self):
        for program in local_build.BROWSER_ADDON_PROGRAMS:
            for invalid in ("missing", "not_executable", "directory"):
                with self.subTest(program=program, invalid=invalid), tempfile.TemporaryDirectory() as temporary:
                    root = Path(temporary).resolve()
                    repo = checkout(root)
                    base, shim, sidecar = workspace_with_shim(root)
                    build = build_naming(root)
                    for name in local_build.BROWSER_ADDON_PROGRAMS:
                        local_build.executable(build / f"{name}.exe", name)
                    bad = build / f"{program}.exe"
                    if invalid == "not_executable":
                        bad.chmod(0o600)
                    else:
                        bad.unlink()
                        if invalid == "directory":
                            bad.mkdir()
                    prefix = root / "prefix"
                    prefix.mkdir()
                    old_server = local_build.executable(prefix / "masc", "old-server")
                    old_worker = local_build.executable(prefix / "masc-browser-addon-worker", "old-worker")
                    before = {p: p.read_bytes() for p in (shim, sidecar, old_server, old_worker)}
                    result = install(root, repo, build, base)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn(str(bad), result.stderr)
                    for path, content in before.items():
                        self.assertEqual(path.read_bytes(), content, str(path))
                    self.assertEqual(build_calls(repo), [])
                    self.assertEqual(local_build.helper_calls(build), [])
                    self.assertEqual(local_build.addon_calls(prefix), [])

    def test_help_exits_without_installing(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            prefix = root / "prefix"
            result = subprocess.run(
                ["bash", str(SCRIPT), "--prefix", str(prefix), "--skip-build", "--help"],
                env={**os.environ, "HOME": temporary}, capture_output=True, text=True,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertFalse(prefix.exists())

    # The architecture is the old shim's, read from its ELF header, and the
    # old shim stays beside the new one as the one previous copy.
    def test_a_shim_of_another_source_is_rebuilt_from_the_checkout_with_a_previous_copy(self):
        for (machine, arch), old_source in ((arch, source) for arch in GUEST_ARCHES
                                            for source in (OTHER_SOURCE, None)):
            with self.subTest(arch=arch, old_source=old_source), \
                    tempfile.TemporaryDirectory() as temporary:
                root = Path(temporary).resolve()
                repo = checkout(root)
                old = elf(machine, old_source)
                base, shim, sidecar = workspace_with_shim(root, content=old, sidecar=None)
                result = install(root, repo, build_naming(root), base)
                self.assertEqual(result.returncode, 0, result.stderr)
                [call] = build_calls(repo)
                self.assertTrue(call.startswith(
                    f"{repo} --arch {arch} --out dist/remote-ssh/install-local-build."), call)
                self.assertEqual(shim.read_bytes(), elf(machine, BUILD_SOURCE))
                self.assertTrue(os.access(shim, os.X_OK),
                                "the guest cannot run a shim without the execute bit")
                self.assertFalse(sidecar.exists(), "a source-built shim was given a sidecar")
                self.assertEqual(shim_directory(shim), ["masc-exec-shim", PREVIOUS])
                self.assertEqual((shim.parent / PREVIOUS).read_bytes(), old)
                self.assertEqual(leftover_builds(repo), [])
                self.assertIn(f"installed the {arch} guest exec shim built from {repo}",
                              result.stdout)
                self.assertTrue((root / "prefix/masc").is_file())

    # The operator's own call names no workspace: the shim rebuilt is the one
    # in the workspace masc would use.
    def test_an_install_that_names_no_workspace_rebuilds_the_shim_of_the_one_masc_resolves(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            repo = checkout(root)
            machine, arch = GUEST_ARCHES[0]
            old = elf(machine, OTHER_SOURCE)
            base, shim, _ = workspace_with_shim(root, content=old, sidecar=None)
            build = build_naming(root, unnamed_workspace=(base, "persisted_default"))
            result = install(root, repo, build, None)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(len(build_calls(repo)), 1, build_calls(repo))
            self.assertEqual(shim.read_bytes(), elf(machine, BUILD_SOURCE))
            self.assertEqual((shim.parent / PREVIOUS).read_bytes(), old)
            self.assertIn(f"installed the {arch} guest exec shim built from {repo}",
                          result.stdout)

    # A second rebuild replaces the previous copy instead of adding one, and
    # copies other hands left in the directory stay as they are.
    def test_two_rebuilds_keep_one_previous_copy_and_leave_hand_copies(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            repo = checkout(root)
            old = elf(EM_AARCH64, OTHER_SOURCE)
            base, shim, _ = workspace_with_shim(root, content=old, sidecar=None)
            hand_copies = {shim.parent / "masc-exec-shim.bak-20261118T234400Z": b"hand swap\n",
                           shim.parent / "masc-exec-shim.sha256.20261118": b"old sidecar\n"}
            for path, content in hand_copies.items():
                path.write_bytes(content)
            first = install(root, repo, build_naming(root), base)
            self.assertEqual(first.returncode, 0, first.stderr)
            self.assertEqual((shim.parent / PREVIOUS).read_bytes(), old)
            later = root / "later"
            later.mkdir()
            (repo / "fixture-shim-arm64").write_bytes(elf(EM_AARCH64, LATER_SOURCE))
            (repo / "fixture-checkout-source").write_text(LATER_SOURCE)
            second = install(root, repo, build_naming(later, source=LATER_SOURCE), base)
            self.assertEqual(second.returncode, 0, second.stderr)
            self.assertEqual(len(build_calls(repo)), 2)
            self.assertEqual(shim.read_bytes(), elf(EM_AARCH64, LATER_SOURCE))
            self.assertEqual((shim.parent / PREVIOUS).read_bytes(), elf(EM_AARCH64, BUILD_SOURCE))
            self.assertEqual(shim_directory(shim),
                             sorted(["masc-exec-shim", PREVIOUS, *(p.name for p in hand_copies)]))
            for path, content in hand_copies.items():
                self.assertEqual(path.read_bytes(), content, str(path))

    # The engine is not running. The helper the last install left says that the
    # workspace's shim must be rebuilt, so the install stops before Dune. A shim
    # of this checkout needs no engine, and without that helper nobody knows
    # yet: both builds start. The stand-in for Dune ends the install.
    def test_an_engine_that_is_not_running_stops_the_install_before_the_build(self):
        for shim_source, helper, builds in ((OTHER_SOURCE, True, False), (None, True, False),
                                            (BUILD_SOURCE, True, True), (OTHER_SOURCE, False, True)):
            with self.subTest(shim_source=shim_source, helper=helper), \
                    tempfile.TemporaryDirectory() as temporary:
                root = Path(temporary).resolve()
                repo = checkout(root)
                (repo / "fixture-engine-stopped").touch()
                dune = repo / "scripts/dune-local.sh"
                dune.write_text(f"#!/bin/sh\ntouch '{root}/dune-ran'\nexit 9\n")
                dune.chmod(0o755)
                old = elf(EM_AARCH64, shim_source)
                base, shim, _ = workspace_with_shim(root, content=old, sidecar=None)
                prefix = root / "prefix"
                prefix.mkdir()
                if helper:
                    local_build.preflight_helper(prefix).rename(prefix / "masc-deployment-preflight-helper")
                result = subprocess.run(
                    ["bash", str(repo / "scripts" / local_build.SCRIPT.name), "--prefix", str(prefix),
                     "--base-path", str(base)],
                    env=dict(hooked_env(root), MASC_DUNE_LOCK_HELD="1"), cwd=root, capture_output=True, text=True)
                self.assertEqual((root / "dune-ran").exists(), builds, result.stderr)
                self.assertEqual(result.returncode, 9 if builds else 1, result.stderr)
                self.assertEqual(shim.read_bytes(), old)
                self.assertFalse((prefix / "masc").exists())

    # Docker is not running: the shim, the prefix and the checkout stay as
    # they were, and the refusal says how to build the shim by hand.
    def test_a_failed_build_installs_nothing(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            repo = checkout(root, build_fails=True)
            old = elf(EM_AARCH64, OTHER_SOURCE)
            base, shim, _ = workspace_with_shim(root, content=old, sidecar=None)
            result = install(root, repo, build_naming(root), base)
            self.refused(old, result, root, repo, shim)
            self.assertEqual(len(build_calls(repo)), 1)
            self.assertIn("Cannot connect to the Docker daemon", result.stderr)
            self.assertIn("build-shim.sh --arch arm64 failed", result.stderr)
            self.assertIn(f"so no shim was built for {shim}", result.stderr)
            self.assertIn(f"{BY_HAND} arm64 && install -m 755 dist/remote-ssh/masc-exec-shim-linux-arm64",
                          result.stderr)
            # Docker is what a host without microVM Keepers is least likely to
            # have, so the refusal says the shim can go instead.
            self.assertIn(f"A workspace that runs no microVM Keeper needs no shim: remove {shim} and install again.",
                          result.stderr)
            # printf %q escapes the space in the fixture's workspace path.
            quoted = str(shim).replace(" ", "\\ ")
            self.assertIn(f"&& mv {quoted}.partial {quoted}", result.stderr)
            # The command ends the message: a period after it was copied into
            # the shell as part of the shim's name.
            self.assertTrue(result.stderr.rstrip("\n").endswith(f"&& mv {quoted}.partial {quoted}"),
                            result.stderr)

    # 2026-12-02: another session pulled the shared checkout a minute into the
    # Dune build, so main_eio.exe declared the commit before the pull and the
    # checkout the one after it. The install prepared a builder image and
    # built a shim for ten minutes before the identity check refused it. A
    # checkout that is not the server's source, or that declares none, is
    # refused before build-shim.sh runs, and the refusal names --from.
    def test_a_checkout_that_is_not_the_servers_source_is_refused_before_any_build(self):
        for label, source in (("moved checkout", LATER_SOURCE), ("no identity", None)):
            with self.subTest(label), tempfile.TemporaryDirectory() as temporary:
                root = Path(temporary).resolve()
                repo = checkout(root, source=source)
                old = elf(EM_AARCH64, OTHER_SOURCE)
                base, shim, _ = workspace_with_shim(root, content=old, sidecar=None)
                result = install(root, repo, build_naming(root), base)
                self.refused(old, result, root, repo, shim)
                self.assertEqual(build_calls(repo), [])
                if source is None:
                    self.assertIn(f"{repo} declares no source identity", result.stderr)
                else:
                    self.assertIn(f"rebuilt to declare {BUILD_SOURCE}", result.stderr)
                    self.assertIn(f"but {repo} is now {source}", result.stderr)
                    # The command keeps the operator's options and drops the
                    # ones that name another build.
                    # printf %q escapes the space in the fixture's workspace path.
                    quoted_base = str(base).replace(" ", "\\ ")
                    self.assertIn(f"--from origin/main --prefix {root / 'prefix'} --base-path {quoted_base}",
                                  result.stderr)
                    self.assertNotIn("--from origin/main --skip-build", result.stderr)
                self.assertIn(f"remove {shim} and install again", result.stderr)

    # The checkout changed after the identity check passed: its shim would be
    # refused like the old one.
    def test_a_built_shim_of_another_source_installs_nothing(self):
        for label, source in (("another source", OTHER_SOURCE), ("no declaration", None)):
            with self.subTest(label), tempfile.TemporaryDirectory() as temporary:
                root = Path(temporary).resolve()
                repo = checkout(root, built=lambda machine, source=source: elf(machine, source))
                old = elf(EM_AARCH64, OTHER_SOURCE)
                base, shim, _ = workspace_with_shim(root, content=old, sidecar=None)
                result = install(root, repo, build_naming(root), base)
                self.refused(old, result, root, repo, shim)
                declared = "none" if source is None else source
                self.assertIn(f"declares {declared} instead", result.stderr)

    # 2026-11-21: a release shim with its sidecar was put under a checkout
    # server. The install left it alone and ended 0 at least fourteen times,
    # every restarted server refused it, and three microVM Keepers ran
    # no guest command for 73 hours. The sidecar says where the bytes came
    # from; whether this build's server runs them is the identity they declare.
    def test_a_release_shim_of_another_source_is_rebuilt_and_loses_its_sidecar(self):
        for (machine, arch), old_source in ((arch, source) for arch in GUEST_ARCHES
                                            for source in (OTHER_SOURCE, None)):
            with self.subTest(arch=arch, old_source=old_source), \
                    tempfile.TemporaryDirectory() as temporary:
                root = Path(temporary).resolve()
                repo = checkout(root)
                old = elf(machine, old_source)
                base, shim, sidecar = workspace_with_shim(
                    root, content=old, sidecar=sidecar_line(old))
                result = install(root, repo, build_naming(root), base)
                self.assertEqual(result.returncode, 0, result.stderr)
                [call] = build_calls(repo)
                self.assertTrue(call.startswith(
                    f"{repo} --arch {arch} --out dist/remote-ssh/install-local-build."), call)
                self.assertEqual(shim.read_bytes(), elf(machine, BUILD_SOURCE))
                self.assertFalse(sidecar.exists(),
                                 "the sidecar of the replaced shim stayed beside a shim it does not describe")
                self.assertEqual(shim_directory(shim), ["masc-exec-shim", PREVIOUS])
                self.assertEqual((shim.parent / PREVIOUS).read_bytes(), old)
                self.assertIn(f"{sidecar} described the replaced shim and was removed", result.stdout)
                self.assertTrue((root / "prefix/masc").is_file())

    # The sidecar still describes these bytes, so it stays with them.
    # The server trims the sidecar and reads what precedes the first space, so
    # a digest alone, or one after a blank line, verifies the shim as well.
    def test_a_release_shim_of_this_build_keeps_its_sidecar_and_nothing_is_built(self):
        current = elf(EM_AARCH64, BUILD_SOURCE)
        digest = sha256(current)
        for label, recorded in (
                ("the release line", sidecar_line(current)),
                ("the digest alone", digest),
                ("after a blank line", f"\n\t{digest} \n")):
            with self.subTest(label), tempfile.TemporaryDirectory() as temporary:
                root = Path(temporary).resolve()
                repo = checkout(root)
                base, shim, sidecar = workspace_with_shim(root, content=current, sidecar=recorded)
                inode = shim.stat().st_ino
                result = install(root, repo, build_naming(root), base)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(build_calls(repo), [])
                self.assertEqual(shim.stat().st_ino, inode, "a current shim was replaced")
                self.assertEqual(sidecar.read_text(), recorded)
                self.assertEqual(shim_directory(shim), PAIR)
                self.assertTrue((root / "prefix/masc").is_file())

    # A shim built from this checkout was put over a release shim by hand and
    # the sidecar stayed. The identity is this build's, and the server still
    # refuses the pair (microvm_shim_hash_mismatch) because the sidecar names
    # the release bytes that are gone.
    def test_a_shim_of_this_build_loses_a_sidecar_that_names_other_bytes(self):
        for label, written in (
                ("the sha256 of other bytes", sidecar_line(elf(EM_AARCH64, OTHER_SOURCE))),
                ("no sha256", "not a checksum line\n"),
                ("non-ASCII digest", "\u00e9 invalid\n"),
                ("empty", "")):
            with self.subTest(label), tempfile.TemporaryDirectory() as temporary:
                root = Path(temporary).resolve()
                repo = checkout(root)
                current = elf(EM_AARCH64, BUILD_SOURCE)
                base, shim, sidecar = workspace_with_shim(root, content=current, sidecar=written)
                inode = shim.stat().st_ino
                result = install(root, repo, build_naming(root), base)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(build_calls(repo), [])
                self.assertEqual(shim.stat().st_ino, inode, "a current shim was replaced")
                self.assertFalse(sidecar.exists(), "a sidecar the server refuses the shim for stayed")
                self.assertEqual(shim_directory(shim), ["masc-exec-shim"])
                self.assertIn(f"removed {sidecar}", result.stdout)
                if label == "non-ASCII digest":
                    self.assertIn("which named '\ufffd\ufffd'", result.stdout)
                self.assertTrue((root / "prefix/masc").is_file())

    # A refused rebuild leaves the pair as it was: the server in place still
    # runs that shim, and no new server is put beside it.
    def test_a_failed_build_leaves_a_release_shim_and_its_sidecar(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            repo = checkout(root, build_fails=True)
            old = elf(EM_AARCH64, OTHER_SOURCE)
            recorded = sidecar_line(old)
            base, shim, sidecar = workspace_with_shim(root, content=old, sidecar=recorded)
            result = install(root, repo, build_naming(root), base)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("nothing installed", result.stderr)
            self.assertEqual(shim.read_bytes(), old)
            self.assertEqual(sidecar.read_text(), recorded)
            self.assertEqual(shim_directory(shim), PAIR)
            self.assertEqual(leftover_builds(repo), [])
            self.assertFalse((root / "prefix").exists(),
                             "the server was replaced beside a shim it refuses")
            # A shim put in place by hand beside the old sidecar would be
            # refused for its sha256, so the command removes the sidecar first.
            quoted = str(shim).replace(" ", "\\ ")
            self.assertIn(f"&& rm -f {quoted}.sha256 && mv {quoted}.partial {quoted}", result.stderr)

    # The two renames that touch the pair. When either is refused the install
    # stops with the release shim, its sidecar, and its previous-copy state.
    def test_a_refused_rename_leaves_a_release_shim_with_its_sidecar(self):
        for label, source, target, said in (
                ("the sidecar is not set aside", "*/masc-exec-shim.sha256", "*",
                 "could not be set aside"),
                ("the built shim is not renamed", "*/masc-exec-shim.partial.*", "*/masc-exec-shim",
                 "could not be renamed")):
            with self.subTest(label), tempfile.TemporaryDirectory() as temporary:
                root = Path(temporary).resolve()
                repo = checkout(root)
                old = elf(EM_AARCH64, OTHER_SOURCE)
                recorded = sidecar_line(old)
                base, shim, sidecar = workspace_with_shim(root, content=old, sidecar=recorded)
                refusing_mv(root, source, target)
                result = install(root, repo, build_naming(root), base)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("fixture: mv refused", result.stderr)
                self.assertIn(said, result.stderr)
                self.assertIn("nothing installed", result.stderr)
                self.assertEqual(shim.read_bytes(), old)
                self.assertEqual(sidecar.read_text(), recorded)
                self.assertEqual(shim_directory(shim), PAIR)
                self.assertEqual(leftover_builds(repo), [])
                self.assertFalse((root / "prefix").exists(),
                                 "the server was replaced beside a shim it refuses")

    # A signal reaches the step while one of the two renames that touch the
    # pair is under way. With only an EXIT trap, bash 5 ran the cleanup at once
    # on SIGTERM, beside a rename still to happen, and left the new shim beside
    # the old sidecar, the pair the server refuses; bash 3.2 ran no cleanup on
    # SIGTERM and SIGHUP and left the sidecar under its set-aside name. The
    # install ends with the signal's status and replaces no server. A second
    # signal, sent while the cleanup puts the sidecar back, does not cut the
    # cleanup short.
    def test_a_signal_during_either_rename_leaves_a_pair_the_server_accepts(self):
        set_aside = ("*/masc-exec-shim.sha256", "*")
        put_back = ("*/masc-exec-shim.sha256.replaced.*", "*/masc-exec-shim.sha256")
        swap = ("*/masc-exec-shim.partial.*", "*/masc-exec-shim")
        cases = (
            ("the sidecar is being set aside", [set_aside]),
            ("the built shim is being renamed", [swap]),
            ("the sidecar is being set aside, and again while it is put back", [set_aside, put_back]))
        for shell in shells():
            for signal, status in (("HUP", 129), ("INT", 130), ("TERM", 143)):
                for label, renames in cases:
                    with self.subTest(shell=shell, signal=signal, during=label), \
                            tempfile.TemporaryDirectory() as temporary:
                        root = Path(temporary).resolve()
                        repo = checkout(root)
                        old = elf(EM_AARCH64, OTHER_SOURCE)
                        recorded = sidecar_line(old)
                        base, shim, sidecar = workspace_with_shim(
                            root, content=old, sidecar=recorded)
                        signalling_mv(root, signal, renames)
                        result = install(root, repo, build_naming(root), base, shell=shell)
                        self.assertEqual(result.returncode, status, result.stderr)
                        self.assertEqual(shim.read_bytes(), old)
                        self.assertEqual(shim_directory(shim), PAIR)
                        self.assertEqual(sidecar.read_text(), recorded)
                        self.assertEqual(leftover_builds(repo), [])
                        self.assertFalse((root / "prefix").exists(),
                                         "the server was replaced by an install a signal ended")

    # No guess from this shell: an architecture the header does not name is
    # refused before anything is built.
    def test_an_unknown_guest_architecture_installs_nothing(self):
        for label, content, found in (
                ("not an ELF file", b"#!/bin/sh\n" + declaring(OTHER_SOURCE), "not an ELF file"),
                ("short header", b"\x7fELF\x02\x01", "not an ELF file"),
                ("32-bit ARM", elf(EM_ARM, OTHER_SOURCE), "ELF machine 0x28"),
                ("big-endian", elf(EM_AARCH64, OTHER_SOURCE, little_endian=False),
                 "not a little-endian ELF file")):
            with self.subTest(label), tempfile.TemporaryDirectory() as temporary:
                root = Path(temporary).resolve()
                repo = checkout(root)
                base, shim, _ = workspace_with_shim(root, content=content, sidecar=None)
                result = install(root, repo, build_naming(root), base)
                self.refused(content, result, root, repo, shim)
                self.assertEqual(build_calls(repo), [])
                self.assertIn(f"names no guest architecture this install can build ({found})",
                              result.stderr)
                self.assertIn(f"{BY_HAND} ARCH &&", result.stderr)
                self.assertIn("ARCH is arm64 or amd64", result.stderr)

    # A server without its own declaration refuses every shim, so a workspace
    # that runs microVM Keepers cannot take it.
    def test_a_build_that_declares_no_source_installs_nothing(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            repo = checkout(root)
            old = elf(EM_AARCH64, OTHER_SOURCE)
            base, shim, _ = workspace_with_shim(root, content=old, sidecar=None)
            result = install(root, repo, build_naming(root, source=None), base)
            self.refused(old, result, root, repo, shim)
            self.assertEqual(build_calls(repo), [])
            self.assertIn("does not declare exactly one source identity (found: none)", result.stderr)


if __name__ == "__main__":
    unittest.main()
