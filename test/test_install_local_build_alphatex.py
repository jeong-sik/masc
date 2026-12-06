#!/usr/bin/env python3
"""A local install refreshes the Music companion its prefix already holds (#57537)."""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

import test_install_local_build as local_build

# Stands in for scripts/install-alphatex.sh, which needs Node.js and pnpm: it
# appends its arguments, one per line and then an "end" line, to
# alphatex-calls at the checkout root and exits with the status the case names.
FAKE_INSTALLER = ('#!/bin/sh\n'
                  'calls="$(dirname "$0")/../alphatex-calls"\n'
                  'printf "%s\\n" "$@" end >> "$calls"\n'
                  'exit {status}\n')


# A checkout that holds the real install-local-build.sh and the stand-in
# installer, and a build whose helper accepts the workspace.
def checkout(root, installer_status):
    repo = root / "checkout"
    scripts = repo / "scripts"
    (scripts / "lib").mkdir(parents=True)
    shutil.copy2(local_build.SCRIPT, scripts / local_build.SCRIPT.name)
    shutil.copy2(local_build.REPO / "scripts/lib/install-dashboard-beside-binary.sh", scripts / "lib")
    local_build.executable(scripts / "check-runtime-deployment-preflight.sh", "fixture-preflight")
    installer = scripts / "install-alphatex.sh"
    installer.write_text(FAKE_INSTALLER.format(status=installer_status))
    installer.chmod(0o755)
    build = root / "build"
    build.mkdir()
    local_build.binaries(build)
    local_build.preflight_helper(build)
    return repo, build


def install(root, repo, build, prefix, base_path):
    return subprocess.run(
        ["bash", str(repo / "scripts" / local_build.SCRIPT.name), "--skip-build",
         "--build-dir", str(build), "--prefix", str(prefix),
         "--base-path", str(base_path)],
        env=local_build.unnamed_env(root), capture_output=True, text=True)


# Each call as the list of its arguments.
def installer_calls(repo):
    calls = repo / "alphatex-calls"
    if not calls.exists():
        return []
    found, current = [], []
    for line in calls.read_text().splitlines():
        if line == "end":
            found.append(current)
            current = []
        else:
            current.append(line)
    return found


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


class MusicCompanionRefresh(unittest.TestCase):
    def test_a_prefix_with_the_companion_gets_the_checkouts_and_the_workspace_follows(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            repo, build = checkout(root, installer_status=0)
            prefix = prefix_with_companion(root)
            workspace = local_build.workspace(root)
            result = install(root, repo, build, prefix, workspace)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(installer_calls(repo),
                             [["--prefix", str(prefix), "--base-path", str(workspace)]])

    # The link is the record of an install, so one whose bundle was removed
    # is refreshed too.
    def test_a_link_to_a_removed_bundle_is_refreshed(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            repo, build = checkout(root, installer_status=0)
            prefix = prefix_with_companion(root, bundle=False)
            workspace = local_build.workspace(root)
            result = install(root, repo, build, prefix, workspace)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(installer_calls(repo),
                             [["--prefix", str(prefix), "--base-path", str(workspace)]])

    # A workspace that does not exist yet holds no declaration to refresh.
    def test_a_workspace_that_does_not_exist_yet_is_not_named(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            repo, build = checkout(root, installer_status=0)
            prefix = prefix_with_companion(root)
            result = install(root, repo, build, prefix, root / "new workspace")
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(installer_calls(repo), [["--prefix", str(prefix)]])

    def test_a_prefix_without_the_companion_is_given_none(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            repo, build = checkout(root, installer_status=0)
            prefix = root / "prefix"
            result = install(root, repo, build, prefix, local_build.workspace(root))
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(installer_calls(repo), [])
            self.assertFalse((prefix / "masc-alphatex").is_symlink())
            self.assertIn("no masc-alphatex", result.stdout)

    # The binaries are installed before the companion step, so its failure is
    # reported and the install still succeeds.
    def test_a_failed_companion_install_is_reported_and_keeps_the_binaries(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            repo, build = checkout(root, installer_status=7)
            prefix = prefix_with_companion(root)
            workspace = local_build.workspace(root)
            result = install(root, repo, build, prefix, workspace)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(len(installer_calls(repo)), 1)
            self.assertEqual((prefix / "masc-tui").read_bytes(), (build / "masc_tui.exe").read_bytes())
            self.assertIn("masc-alphatex", result.stderr)
            self.assertIn("status 7", result.stderr)


if __name__ == "__main__":
    unittest.main()
