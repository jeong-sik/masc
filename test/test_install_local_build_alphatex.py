#!/usr/bin/env python3
"""A local install refreshes the Music companion its prefix already holds (#57537)."""
import json
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

import test_install_local_build as local_build

# Stands in for scripts/install-alphatex.sh, which needs Node.js and pnpm: it
# appends its arguments and the MASC_BASE_PATH it was given, as one JSON
# object per line, to alphatex-calls at the checkout root, and exits with the
# status the case names.
FAKE_INSTALLER = ('#!/bin/sh\n'
                  'printf "%s\\n" "$@" > "$(dirname "$0")/../alphatex-args"\n'
                  'python3 - "$(dirname "$0")/.." "${{MASC_BASE_PATH-}}" "${{MASC_BASE_PATH+set}}" <<"PY"\n'
                  'import json, pathlib, sys\n'
                  'root = pathlib.Path(sys.argv[1])\n'
                  'args = (root / "alphatex-args").read_text().splitlines()\n'
                  'base = sys.argv[2] if sys.argv[3] else None\n'
                  'with open(root / "alphatex-calls", "a") as calls:\n'
                  '    calls.write(json.dumps({{"args": args, "MASC_BASE_PATH": base}}) + "\\n")\n'
                  'PY\n'
                  'exit {status}\n')

# Stands in for scripts/install-music-studio-lane.py: it appends its arguments
# as one JSON list per line to lane-calls at the checkout root and exits with
# the status the case names.
FAKE_LANE = ('import json, pathlib, sys\n'
             'calls = pathlib.Path(__file__).resolve().parent.parent / "lane-calls"\n'
             'with open(calls, "a") as out:\n'
             '    out.write(json.dumps(sys.argv[1:]) + "\\n")\n'
             'sys.exit({status})\n')


# A checkout that holds the real install-local-build.sh and the stand-in
# installers, and a build whose helper accepts the workspace.
def checkout(root, installer_status=0, lane_status=0):
    repo = root / "checkout"
    scripts = repo / "scripts"
    (scripts / "lib").mkdir(parents=True)
    shutil.copy2(local_build.SCRIPT, scripts / local_build.SCRIPT.name)
    shutil.copy2(local_build.REPO / "scripts/lib/install-dashboard-beside-binary.sh", scripts / "lib")
    local_build.executable(scripts / "check-runtime-deployment-preflight.sh", "fixture-preflight")
    installer = scripts / "install-alphatex.sh"
    installer.write_text(FAKE_INSTALLER.format(status=installer_status))
    installer.chmod(0o755)
    (scripts / "install-music-studio-lane.py").write_text(FAKE_LANE.format(status=lane_status))
    build = root / "build"
    build.mkdir()
    local_build.binaries(build)
    local_build.preflight_helper(build)
    return repo, build


def install(root, repo, build, prefix, base_path, env=None):
    return subprocess.run(
        ["bash", str(repo / "scripts" / local_build.SCRIPT.name), "--skip-build",
         "--build-dir", str(build), "--prefix", str(prefix),
         "--base-path", str(base_path)],
        env=env or local_build.unnamed_env(root), capture_output=True, text=True)


def calls(repo, name):
    path = repo / name
    return [json.loads(line) for line in path.read_text().splitlines()] if path.exists() else []


# A workspace that holds a .masc, where a declaration can live.
def configured_workspace(root):
    workspace = local_build.workspace(root)
    (workspace / ".masc").mkdir()
    return workspace


# A prefix whose masc-alphatex links into a bundle, as the installer leaves
# it; with bundle=False the bundle the link names is gone.
def prefix_with_companion(root, bundle=True):
    prefix = root / "prefix"
    prefix.mkdir()
    target = root / "share/masc/alphatex/older/viewer.mjs"
    if bundle:
        target.parent.mkdir(parents=True)
        local_build.executable(target, "older-companion")
    (prefix / "masc-alphatex").symlink_to(target)
    return prefix


def lane_call(workspace, prefix):
    return ["--base-path", str(workspace), "--companion", str(prefix / "masc-alphatex"), "--update-existing"]


class MusicCompanionRefresh(unittest.TestCase):
    def test_a_prefix_with_the_companion_gets_the_checkouts_and_the_workspace_follows(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            repo, build = checkout(root)
            prefix = prefix_with_companion(root)
            workspace = configured_workspace(root)
            result = install(root, repo, build, prefix, workspace)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(calls(repo, "alphatex-calls"),
                             [{"args": ["--prefix", str(prefix)], "MASC_BASE_PATH": None}])
            self.assertEqual(calls(repo, "lane-calls"), [lane_call(workspace, prefix)])

    # The link is the record of an install, so one whose bundle was removed
    # is refreshed too.
    def test_a_link_to_a_removed_bundle_is_refreshed(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            repo, build = checkout(root)
            prefix = prefix_with_companion(root, bundle=False)
            workspace = configured_workspace(root)
            result = install(root, repo, build, prefix, workspace)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(len(calls(repo, "alphatex-calls")), 1)
            self.assertEqual(calls(repo, "lane-calls"), [lane_call(workspace, prefix)])

    # A workspace that does not exist yet holds no declaration to refresh,
    # and the MASC_BASE_PATH the install was started with names a workspace
    # it did not resolve, so the bundle install is not given that either.
    def test_a_workspace_that_does_not_exist_yet_refreshes_no_declaration(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            repo, build = checkout(root)
            prefix = prefix_with_companion(root)
            other = configured_workspace(root)
            env = local_build.unnamed_env(root)
            env["MASC_BASE_PATH"] = str(other)
            result = install(root, repo, build, prefix, root / "new workspace", env=env)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(calls(repo, "alphatex-calls"),
                             [{"args": ["--prefix", str(prefix)], "MASC_BASE_PATH": None}])
            self.assertEqual(calls(repo, "lane-calls"), [])

    # A directory without .masc has no declaration either.
    def test_a_workspace_without_masc_refreshes_no_declaration(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            repo, build = checkout(root)
            prefix = prefix_with_companion(root)
            result = install(root, repo, build, prefix, local_build.workspace(root))
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(len(calls(repo, "alphatex-calls")), 1)
            self.assertEqual(calls(repo, "lane-calls"), [])

    def test_a_prefix_without_the_companion_is_given_none(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            repo, build = checkout(root)
            prefix = root / "prefix"
            result = install(root, repo, build, prefix, configured_workspace(root))
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(calls(repo, "alphatex-calls"), [])
            self.assertEqual(calls(repo, "lane-calls"), [])
            self.assertFalse((prefix / "masc-alphatex").is_symlink())
            self.assertIn("no masc-alphatex", result.stdout)

    # The binaries are installed before the companion step, so its failure is
    # reported and the install still succeeds. The bundle install may have
    # moved the link before it stopped, so the declaration still follows it.
    def test_a_failed_companion_install_is_reported_and_the_declaration_follows_the_link(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            repo, build = checkout(root, installer_status=7)
            prefix = prefix_with_companion(root)
            workspace = configured_workspace(root)
            result = install(root, repo, build, prefix, workspace)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(len(calls(repo, "alphatex-calls")), 1)
            self.assertEqual(calls(repo, "lane-calls"), [lane_call(workspace, prefix)])
            self.assertEqual((prefix / "masc-tui").read_bytes(), (build / "masc_tui.exe").read_bytes())
            self.assertIn("install-alphatex.sh exited with status 7", result.stderr)

    # A declaration that cannot be refreshed is reported apart from the
    # bundle, which was refreshed.
    def test_a_failed_declaration_refresh_is_reported_apart_from_the_bundle(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            repo, build = checkout(root, lane_status=4)
            prefix = prefix_with_companion(root)
            workspace = configured_workspace(root)
            result = install(root, repo, build, prefix, workspace)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("refreshed masc-alphatex", result.stdout)
            self.assertIn("install-music-studio-lane.py exited with status 4", result.stderr)
            self.assertNotIn("install-alphatex.sh exited", result.stderr)


if __name__ == "__main__":
    unittest.main()
