#!/usr/bin/env python3
"""Parity and dynamic SSOT tests for release companion lists in install scripts.

Verifies that:
- scripts/install.sh's standalone uninstall list and install_release_companion
  calls stay in lockstep with scripts/release-companions.json, and its source
  uninstall list covers install-local-build.sh's machine workers.
- scripts/install-local-build.sh derives primary and companion build targets
  and installation copies directly from scripts/release-companions.json, picks
  up newly added manifest companions without script edits, and fails closed
  when the manifest is missing or malformed.
"""
from __future__ import annotations

import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import unittest

REPO = Path(__file__).resolve().parents[2]
MANIFEST = REPO / "scripts/release-companions.json"
INSTALL_SH = REPO / "scripts/install.sh"
LOCAL_INSTALL_SH = REPO / "scripts/install-local-build.sh"
DASHBOARD_LIB = REPO / "scripts/lib/install-dashboard-beside-binary.sh"
PREFLIGHT_SCRIPT = REPO / "scripts/check-runtime-deployment-preflight.sh"
BROWSER_ADDON_ASSETS = frozenset({"masc-native-addon-launcher", "masc-browser-addon-worker"})


def _load_manifest(path: Path = MANIFEST) -> tuple[list[dict], list[str], set[str], list[str]]:
    data = json.loads(path.read_text(encoding="utf-8"))
    if data.get("schema") != "masc.release-companions.v1":
        raise AssertionError(f"{path}: unexpected schema {data.get('schema')!r}")
    entries = data["executables"]
    names = [entry["asset_name"] for entry in entries]
    companions = {entry["asset_name"] for entry in entries if entry["kind"] == "companion"}
    dune_targets = [entry["build_target"] for entry in entries if entry["builder"] == "dune"]
    return entries, names, companions, dune_targets


def _executable(path: Path, body: str = "echo ok") -> Path:
    path.write_text(f"#!/bin/sh\n{body}\n", encoding="utf-8")
    path.chmod(0o755)
    return path


def _preflight_helper(build: Path) -> Path:
    path = build / "deployment_preflight_helper.exe"
    path.write_text(
        "#!/bin/sh\n"
        'case "$1" in\n'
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


def _fixture_checkout(root: Path, manifest_data: dict) -> tuple[Path, Path]:
    checkout = root / "checkout"
    scripts = checkout / "scripts"
    (scripts / "lib").mkdir(parents=True)
    shutil.copy2(LOCAL_INSTALL_SH, scripts / "install-local-build.sh")
    shutil.copy2(DASHBOARD_LIB, scripts / "lib/install-dashboard-beside-binary.sh")
    shutil.copy2(PREFLIGHT_SCRIPT, scripts / "check-runtime-deployment-preflight.sh")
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
    maxDiff = None

    def test_install_sh_matches_release_companions_manifest_and_machine_workers(self):
        _, manifest_names, manifest_companions, _ = _load_manifest()
        install_text = INSTALL_SH.read_text(encoding="utf-8")

        uninstall_match = re.search(
            r"^uninstall_masc\(\) \{.*?^  for name in ([^;]+); do", install_text, re.S | re.M
        )
        self.assertIsNotNone(uninstall_match, "missing release uninstall loop in scripts/install.sh")
        assert uninstall_match is not None
        uninstall_names = uninstall_match.group(1).split()
        self.assertEqual(len(uninstall_names), len(set(uninstall_names)))
        self.assertEqual(sorted(uninstall_names), sorted(manifest_names))

        assets = dict(re.findall(r'^([A-Z_]+)="([a-z0-9-]+)-\$PLATFORM_SUFFIX"$', install_text, re.M))
        destinations = dict(re.findall(r'^([A-Z_]+)="\$PREFIX/([a-z0-9-]+)"$', install_text, re.M))
        installed_companions: list[str] = []
        for asset_var, dest_var in re.findall(
            r'^install_release_companion "\$([A-Z_]+)" "\$([A-Z_]+)"$', install_text, re.M
        ):
            self.assertIn(asset_var, assets, f"undefined asset var {asset_var}")
            self.assertIn(dest_var, destinations, f"undefined dest var {dest_var}")
            self.assertEqual(assets[asset_var], destinations[dest_var])
            installed_companions.append(destinations[dest_var])
        self.assertEqual(len(installed_companions), len(set(installed_companions)))
        self.assertEqual(set(installed_companions), manifest_companions)

        # Ensure install.sh's source-checkout uninstall list covers every machine worker
        # declared by install-local-build.sh.
        local_text = LOCAL_INSTALL_SH.read_text(encoding="utf-8")
        mw_match = re.search(r"^machine_worker_programs=\(([^)]+)\)", local_text, re.M)
        self.assertIsNotNone(mw_match)
        assert mw_match is not None
        machine_worker_assets = {name.replace("_", "-") for name in mw_match.group(1).split()}
        source_loops = re.findall(r"^  for name in ([^;]+); do", install_text, re.M)
        self.assertGreaterEqual(len(source_loops), 2)
        source_uninstall = set(source_loops[1].split())
        self.assertTrue(
            machine_worker_assets.issubset(source_uninstall),
            f"install.sh source uninstall {sorted(source_uninstall)} misses {sorted(machine_worker_assets)}",
        )

    def test_install_local_build_print_build_targets_matches_manifest(self):
        entries, _, _, dune_targets = _load_manifest()
        env = dict(os.environ)

        default = subprocess.run(
            ["bash", str(LOCAL_INSTALL_SH), "--print-build-targets"],
            env=env, capture_output=True, text=True, check=True,
        )
        default_targets = [line.removeprefix("./") for line in default.stdout.splitlines()]
        self.assertEqual(len(default_targets), len(set(default_targets)))
        self.assertEqual(set(default_targets), set(dune_targets))

        no_browser = subprocess.run(
            ["bash", str(LOCAL_INSTALL_SH), "--print-build-targets", "--no-browser-addon"],
            env=env, capture_output=True, text=True, check=True,
        )
        no_browser_targets = [line.removeprefix("./") for line in no_browser.stdout.splitlines()]
        expected_no_browser = [
            entry["build_target"]
            for entry in entries
            if entry["builder"] == "dune" and entry["asset_name"] not in BROWSER_ADDON_ASSETS
        ]
        self.assertEqual(no_browser_targets, expected_no_browser)

    def test_install_local_build_dynamically_honors_manifest_additions(self):
        base_manifest = json.loads(MANIFEST.read_text(encoding="utf-8"))
        mutated = json.loads(json.dumps(base_manifest))
        mutated["executables"].extend([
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
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            checkout, build = _fixture_checkout(root, mutated)
            _executable(checkout / "scripts/extra-script.sh", "echo extra-script")
            script = checkout / "scripts/install-local-build.sh"

            targets_out = subprocess.check_output(
                ["bash", str(script), "--print-build-targets"], text=True
            ).splitlines()
            self.assertIn("./bin/masc_extra_tool.exe", targets_out)

            # Missing the newly declared Dune companion must fail closed before installing anything.
            (build / "masc_extra_tool.exe").unlink()
            missing_prefix = root / "prefix-missing"
            base = root / "new-workspace"
            failed = subprocess.run(
                [
                    "bash", str(script), "--skip-build", "--build-dir", str(build),
                    "--prefix", str(missing_prefix), "--base-path", str(base),
                ],
                env=dict(os.environ, MASC_DUNE_LOCK_HELD="1"),
                capture_output=True, text=True,
            )
            self.assertNotEqual(failed.returncode, 0)
            self.assertIn("masc_extra_tool.exe", failed.stderr)
            self.assertFalse(missing_prefix.exists())

            # Restoring the companion installs both new manifest entries automatically.
            _executable(build / "masc_extra_tool.exe", "echo extra-tool")
            prefix = root / "prefix-ok"
            ok = subprocess.run(
                [
                    "bash", str(script), "--skip-build", "--build-dir", str(build),
                    "--prefix", str(prefix), "--base-path", str(base),
                ],
                env=dict(os.environ, MASC_DUNE_LOCK_HELD="1"),
                capture_output=True, text=True,
            )
            self.assertEqual(ok.returncode, 0, ok.stderr)
            self.assertEqual(
                (prefix / "masc-extra-tool").read_bytes(),
                (build / "masc_extra_tool.exe").read_bytes(),
            )
            self.assertEqual(
                (prefix / "masc-extra-script").read_bytes(),
                (checkout / "scripts/extra-script.sh").read_bytes(),
            )
            self.assertIn("masc-extra-tool", ok.stdout)
            self.assertIn("masc-extra-script", ok.stdout)

    def test_install_local_build_fails_closed_on_missing_or_invalid_manifest(self):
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
