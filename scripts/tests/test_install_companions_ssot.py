#!/usr/bin/env python3
"""Exercise local companion selection and replacement in an isolated checkout.

test_release_companion_consistency.py covers the default Dune targets and
the release install and uninstall lists.
"""
from __future__ import annotations

import json
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import sys
import tempfile
import unittest

REPO = Path(__file__).resolve().parents[2]
MANIFEST = REPO / "scripts/release-companions.json"
INSTALL_SH = REPO / "scripts/install.sh"
LOCAL_INSTALL_SH = REPO / "scripts/install-local-build.sh"
DASHBOARD_LIB = REPO / "scripts/lib/install-dashboard-beside-binary.sh"
PREFLIGHT_SCRIPT = REPO / "scripts/check-runtime-deployment-preflight.sh"
BROWSER_ADDON_ASSETS = frozenset({"masc-native-addon-launcher", "masc-browser-addon-worker"})


def _executable(path: Path, body: str = "echo ok") -> Path:
    path.write_text(f"#!/bin/sh\n{body}\n", encoding="utf-8")
    path.chmod(0o755)
    return path


def _preflight_helper(build: Path) -> Path:
    # The companion-list job runs without OCaml binaries. Its fixture has no
    # Dashboard or guest. Use real filesystem operations for the publish
    # steps. The install suites under test/dune invoke the built helper.
    python = shlex.quote(sys.executable)
    path = build / "deployment_preflight_helper.exe"
    path.write_text(
        "#!/bin/sh\n"
        'case "$1" in\n'
        '  install-workspace-kind)\n'
        '    if [ -d "$3" ]; then echo directory\n'
        '    elif [ ! -e "$3" ] && [ ! -L "$3" ] && [ -d "${3%/*}" ]; then echo absent\n'
        '    else exit 1; fi ;;\n'
        '  dashboard-source-identity)\n'
        '    for root; do :; done\n'
        '    [ ! -e "$root" ] && [ ! -L "$root" ] && exit 2; exit 3 ;;\n'
        f"  install-lock) exec {python} -I -c 'import fcntl; fcntl.flock(8, fcntl.LOCK_EX)' 8<&0 </dev/null ;;\n"
        f"  install-replace) exec {python} -I -c 'import os,sys; os.replace(*sys.argv[1:])' \"$3\" \"$4\" ;;\n"
        "  build-commit) echo fixture-commit ;;\n"
        "  durable-filenames) printf 'snapshot=s.json\\nwal=w.jsonl\\n' ;;\n"
        "  resolve-workspace)\n"
        '    if [ "$2" = --base-path ]; then\n'
        "      printf 'workspace=resolved\\nroot=%s\\nsource=explicit_cli\\n' \"$3\"\n"
        "    else printf 'workspace=none\\n'; fi ;;\n"
        "  validate-runtime-config) exit 0 ;;\n"
        '  *) echo "unexpected helper call: $*" >&2; exit 2 ;;\n'
        "esac\n",
        encoding="utf-8",
    )
    path.chmod(0o755)
    return path


def _fixture_checkout(root: Path) -> tuple[Path, Path]:
    checkout = root / "checkout"
    scripts = checkout / "scripts"
    (scripts / "lib").mkdir(parents=True)
    shutil.copy2(LOCAL_INSTALL_SH, scripts / "install-local-build.sh")
    shutil.copy2(DASHBOARD_LIB, scripts / "lib/install-dashboard-beside-binary.sh")
    # Use different source names for the server and the gate.
    shutil.copy2(PREFLIGHT_SCRIPT, scripts / "fixture-gate.sh")
    manifest_data = json.loads(MANIFEST.read_text(encoding="utf-8"))
    for entry in manifest_data["executables"]:
        if entry["kind"] == "primary":
            entry["build_target"] = "bin/fixture_server.exe"
        elif entry["asset_name"] == "masc-check-runtime-deployment-preflight":
            entry["build_target"] = "scripts/fixture-gate.sh"
    manifest_data["executables"].extend([
        {
            "asset_name": "masc-extra-tool",
            "build_target": "bin/masc_extra_tool.exe",
            "kind": "companion",
            "builder": "dune",
            "macos_notice": True,
            "glibc_checked": True,
            "otool_checked": True,
        },
        {
            "asset_name": "masc-extra-script",
            "build_target": "scripts/extra-script.sh",
            "kind": "companion",
            "builder": "script",
            "macos_notice": False,
            "glibc_checked": False,
            "otool_checked": False,
        },
    ])
    (scripts / "release-companions.json").write_text(
        json.dumps(manifest_data, indent=2) + "\n", encoding="utf-8"
    )
    build = root / "build"
    build.mkdir()
    _preflight_helper(build)
    for entry in manifest_data["executables"]:
        if entry["builder"] == "dune":
            exe_name = Path(entry["build_target"]).name
            if exe_name != "deployment_preflight_helper.exe":
                _executable(build / exe_name, f"echo {entry['asset_name']}")
    return checkout, build


class InstallScriptsCompanionsSsotTests(unittest.TestCase):
    def test_optional_workers_follow_the_requested_build(self) -> None:
        entries = json.loads(MANIFEST.read_text(encoding="utf-8"))["executables"]
        dune = tuple(entry for entry in entries if entry["builder"] == "dune")

        def targets(option: str) -> list[str]:
            output = subprocess.check_output(
                ["bash", str(LOCAL_INSTALL_SH), "--print-build-targets", option], text=True
            )
            return [line.removeprefix("./") for line in output.splitlines()]

        self.assertEqual(
            targets("--no-browser-addon"),
            [entry["build_target"] for entry in dune if entry["asset_name"] not in BROWSER_ADDON_ASSETS],
        )
        workers = set(targets("--machine-workers")) - {entry["build_target"] for entry in dune}
        self.assertTrue(workers)
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            prefix = root / "bin"
            prefix.mkdir()
            for target in workers:
                (prefix / Path(target).stem.replace("_", "-")).write_bytes(b"worker")
            subprocess.run(
                ["bash", str(INSTALL_SH), "--uninstall", "--prefix", str(prefix)],
                env={"HOME": str(root), "PATH": os.environ["PATH"]}, cwd=root,
                capture_output=True, text=True, check=True,
            )
            self.assertEqual(list(prefix.iterdir()), [])

    def test_install_local_build_dynamically_honors_manifest_additions(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            checkout, build = _fixture_checkout(root)
            script = checkout / "scripts/install-local-build.sh"
            extra = checkout / "scripts/extra-script.sh"
            tool = build / "masc_extra_tool.exe"
            base = root / "workspace"
            prefix = root / "bin"

            def install() -> subprocess.CompletedProcess[str]:
                return subprocess.run(
                    ["bash", str(script), "--skip-build", "--build-dir", str(build),
                     "--prefix", str(prefix), "--base-path", str(base)],
                    cwd=root, capture_output=True, text=True,
                    env={"HOME": str(root), "PATH": os.environ["PATH"], "MASC_DUNE_LOCK_HELD": "1"},
                )

            targets = subprocess.check_output(["bash", str(script), "--print-build-targets"], text=True)
            self.assertIn("./bin/masc_extra_tool.exe", targets.splitlines())
            _executable(extra, "echo extra-script")
            saved_tool = tool.rename(root / tool.name)
            failed = install()
            self.assertNotEqual(failed.returncode, 0)
            self.assertIn(tool.name, failed.stderr)
            self.assertFalse(prefix.exists())
            saved_tool.rename(tool)

            # A new workspace needs no runtime check. It still needs all scripts.
            prefix.mkdir()
            old = {"masc": b"old server", "masc-addon-worker": b"old worker"}
            for name, content in old.items():
                (prefix / name).write_bytes(content)
            saved_script = extra.rename(root / extra.name)
            failed = install()
            self.assertNotEqual(failed.returncode, 0)
            self.assertIn(extra.name, failed.stderr)
            self.assertEqual({file.name: file.read_bytes() for file in prefix.iterdir()}, old)

            saved_script.rename(extra)
            base.mkdir()
            result = install()
            self.assertEqual(result.returncode, 0, result.stderr)
            for asset, source in (
                ("masc", build / "fixture_server.exe"),
                ("masc-addon-worker", build / "masc_addon_worker.exe"),
                ("masc-check-runtime-deployment-preflight", checkout / "scripts/fixture-gate.sh"),
                ("masc-extra-tool", tool),
                ("masc-extra-script", extra),
            ):
                self.assertEqual((prefix / asset).read_bytes(), source.read_bytes(), asset)

    def test_target_query_needs_only_one_complete_manifest(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            scripts = root / "scripts"
            scripts.mkdir()
            script = shutil.copy2(LOCAL_INSTALL_SH, scripts)
            manifest = scripts / MANIFEST.name
            tools = root / "tools"
            tools.mkdir()
            for tool in ("bash", "dirname", "uname", "sysctl", "sw_vers", "jq"):
                if binary := shutil.which(tool):
                    (tools / tool).symlink_to(binary)
            prefix, lock = root / "prefix", root / "build.lock"
            env = {"HOME": str(root), "PATH": str(tools), "DUNE_LOCAL_LOCK": str(lock)}

            def query(data: str) -> subprocess.CompletedProcess[str]:
                manifest.write_text(data, encoding="utf-8")
                return subprocess.run(
                    ["bash", script, "--print-build-targets", "--prefix", str(prefix)],
                    env=env, cwd=root, text=True, capture_output=True,
                )

            data = json.loads(MANIFEST.read_text(encoding="utf-8"))
            entries = data["executables"]
            extra = dict(kind="companion", builder="dune", asset_name="demo", build_target=r"bin/demo\test.exe")
            entries.append(extra)
            result = query(json.dumps(data))
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("./" + extra["build_target"], result.stdout.splitlines())
            self.assertFalse((root / "_build").exists())
            self.assertFalse(lock.exists())
            self.assertFalse(prefix.exists())
            for change in (
                {"kind": "primary"}, {"builder": ["dune"]}, {"asset_name": "masc"},
                {"asset_name": "nested/tool"}, {"asset_name": "two\tfields"}, {"asset_name": "a\0b"},
                {"build_target": entries[0]["build_target"]}, {"build_target": "bin/subdir/demo.exe"},
                {"build_target": "/bin/demo.exe"}, {"build_target": "bin/tool\nnext.exe"},
                {"builder": "script", "build_target": "scripts/../demo.sh"}, {"builder": "cargo"},
            ):
                with self.subTest(change=change):
                    entries[-1] = {**extra, **change}
                    result = query(json.dumps(data))
                    self.assertEqual(result.returncode, 2, result.stderr)
                    self.assertEqual(result.stdout, "")
            for invalid in ("", MANIFEST.read_text(encoding="utf-8") + "\n{}"):
                result = query(invalid)
                self.assertEqual(result.returncode, 2, result.stderr)
                self.assertEqual(result.stdout, "")

    def test_install_local_build_fails_closed_on_missing_or_invalid_manifest(self) -> None:
        for case in ("missing", "bad_json", "bad_schema"):
            with self.subTest(case=case), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp).resolve()
                checkout = root / "checkout"
                scripts = checkout / "scripts"
                scripts.mkdir(parents=True)
                shutil.copy2(LOCAL_INSTALL_SH, scripts / "install-local-build.sh")
                manifest = scripts / "release-companions.json"
                if case == "bad_json":
                    manifest.write_text("{not json\n", encoding="utf-8")
                elif case == "bad_schema":
                    manifest.write_text('{"schema":"wrong","executables":[]}\n', encoding="utf-8")
                prefix = root / "prefix"
                result = subprocess.run(
                    ["bash", str(scripts / "install-local-build.sh"), "--print-build-targets",
                     "--prefix", str(prefix)],
                    capture_output=True, text=True,
                )
                self.assertEqual(result.returncode, 2, result.stderr)
                self.assertIn("nothing installed", result.stderr)
                self.assertFalse(prefix.exists())


if __name__ == "__main__":
    unittest.main()
