#!/usr/bin/env python3
"""A local install hands the workspace's radio station to its own upgrade step."""
from pathlib import Path
import tempfile
import unittest

import test_install_local_build as local_build
import test_install_local_build_pele as pele

# Capture every call, including the path used to start the worker. A copy
# installed in the prefix must not stand in for the worker of this build.
FAKE_WORKER = r'''#!/bin/sh
printf '%s\n' "$0" "$@" >> "$RADIO_TEST_CALLS"
if [ -n "$RADIO_TEST_FAILURE" ]; then
    printf '%s\n' "$RADIO_TEST_FAILURE" >&2
    exit 7
fi
'''


class RadioFollows(unittest.TestCase):
    def install(self, root, *, declared, failure=""):
        repo, build = pele.checkout(root, installer_status=0)
        worker = build / "masc_addon_worker.exe"
        worker.write_text(FAKE_WORKER)
        worker.chmod(0o755)
        calls = root / "radio-calls"
        env = local_build.unnamed_env(root)
        env.update(RADIO_TEST_CALLS=str(calls), RADIO_TEST_FAILURE=failure)
        base = root / "live workspace"
        if declared:
            declaration = base / ".masc/config/lane-addons/radio.toml"
            declaration.parent.mkdir(parents=True)
            declaration.write_text('id = "radio"\n')
        else:
            base.mkdir()
        prefix = root / "prefix"
        result = local_build.subprocess.run(
            ["bash", str(repo / "scripts" / local_build.SCRIPT.name), "--skip-build",
             "--build-dir", str(build), "--prefix", str(prefix), "--base-path", str(base)],
            env=env, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((prefix / "masc-tui").read_bytes(), (build / "masc_tui.exe").read_bytes())
        self.assertEqual((prefix / "masc-addon-worker").read_bytes(), worker.read_bytes())
        if declared:
            self.assertEqual(calls.read_text().splitlines(), [
                str(worker), "radio-install", "--checkout", str(repo), "upgrade",
                "--base-path", str(base), "--patchbay-worker", str(worker),
                "--decide", str(build / "masc_radio_decide.exe"),
                "--recording", str(build / "masc_radio_recording.exe"),
            ])
        else:
            self.assertFalse(calls.exists())
        return result

    def test_an_installed_station_is_upgraded_with_the_programs_of_the_build(self):
        with tempfile.TemporaryDirectory(prefix="radio build ") as temporary:
            result = self.install(Path(temporary).resolve(), declared=True)
            self.assertNotIn("radio station", result.stderr)

    def test_a_workspace_without_a_station_is_given_none(self):
        with tempfile.TemporaryDirectory() as temporary:
            self.install(Path(temporary).resolve(), declared=False)

    # The binaries are installed by then, so the station only gets a warning.
    def test_a_station_that_stays_is_reported_and_the_install_succeeds(self):
        with tempfile.TemporaryDirectory() as temporary:
            result = self.install(Path(temporary).resolve(), declared=True,
                                  failure="The installed radio stays as it is.")
            self.assertIn("The installed radio stays as it is.", result.stderr)
            self.assertIn("WARN the radio station", result.stderr)


if __name__ == "__main__":
    unittest.main()
