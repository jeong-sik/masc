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
# appends its arguments, as one JSON object per line, to alphatex-calls at the
# checkout root, and exits with the status the case names.
FAKE_INSTALLER = ('#!/bin/sh\n'
                  'printf "%s\\n" "$@" > "$(dirname "$0")/../alphatex-args"\n'
                  'python3 - "$(dirname "$0")/.." <<"PY"\n'
                  'import json, pathlib, sys\n'
                  'root = pathlib.Path(sys.argv[1])\n'
                  'args = (root / "alphatex-args").read_text().splitlines()\n'
                  'with open(root / "alphatex-calls", "a") as calls:\n'
                  '    calls.write(json.dumps({{"args": args}}) + "\\n")\n'
                  'PY\n'
                  'exit {status}\n')

# A checkout that holds the real install-local-build.sh and the stand-in
# installer, and a build whose helper accepts the workspace.
def checkout(root, installer_status=0):
    repo = root / "checkout"
    scripts = repo / "scripts"
    (scripts / "lib").mkdir(parents=True)
    shutil.copy2(local_build.SCRIPT, scripts / local_build.SCRIPT.name)
    shutil.copy2(local_build.REPO / "scripts/release-companions.json", scripts / "release-companions.json")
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


def calls(repo, name):
    path = repo / name
    return [json.loads(line) for line in path.read_text().splitlines()] if path.exists() else []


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
    def test_a_prefix_with_the_companion_gets_the_checkouts(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            repo, build = checkout(root)
            prefix = prefix_with_companion(root)
            result = install(root, repo, build, prefix, local_build.workspace(root))
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(calls(repo, "alphatex-calls"), [{"args": ["--prefix", str(prefix)]}])

    # The link is the record of an install, so one whose bundle was removed
    # is refreshed too.
    def test_a_link_to_a_removed_bundle_is_refreshed(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            repo, build = checkout(root)
            prefix = prefix_with_companion(root, bundle=False)
            result = install(root, repo, build, prefix, local_build.workspace(root))
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(len(calls(repo, "alphatex-calls")), 1)

    def test_a_prefix_without_the_companion_is_given_none(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            repo, build = checkout(root)
            prefix = root / "prefix"
            result = install(root, repo, build, prefix, local_build.workspace(root))
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(calls(repo, "alphatex-calls"), [])
            self.assertFalse((prefix / "masc-alphatex").is_symlink())
            self.assertIn("no masc-alphatex", result.stdout)

    # The binaries are installed before the companion step, so its failure is
    # reported and the install still succeeds.
    def test_a_failed_companion_install_is_reported(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            repo, build = checkout(root, installer_status=7)
            prefix = prefix_with_companion(root)
            result = install(root, repo, build, prefix, local_build.workspace(root))
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(len(calls(repo, "alphatex-calls")), 1)
            self.assertEqual((prefix / "masc-tui").read_bytes(), (build / "masc_tui.exe").read_bytes())
            self.assertIn("install-alphatex.sh exited with status 7", result.stderr)


if __name__ == "__main__":
    unittest.main()
