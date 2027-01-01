#!/usr/bin/env python3
"""A local install hands the workspace's radio station to its own upgrade step."""
from pathlib import Path
import tempfile
import unittest

import test_install_local_build as local_build
import test_install_local_build_pele as pele

# Stands in for scripts/install-radio.py, which publishes only from a merged
# checkout: it writes its arguments beside the checkout, one a line.
FAKE_UPGRADE = ('import pathlib, sys\n'
                'pathlib.Path(__file__).parents[1].joinpath("radio-calls").write_text("\\n".join(sys.argv[1:]))\n'
                'sys.exit({status!r})\n')


class RadioFollows(unittest.TestCase):
    def install(self, root, *, declared, status=0):
        repo, build = pele.checkout(root, installer_status=0)
        (repo / "scripts/install-radio.py").write_text(FAKE_UPGRADE.format(status=status))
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
            env=local_build.unnamed_env(root), capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((prefix / "masc-tui").read_bytes(), (build / "masc_tui.exe").read_bytes())
        calls = repo / "radio-calls"
        return result, build, base, calls.read_text().splitlines() if calls.exists() else None

    def test_an_installed_station_is_upgraded_with_the_programs_of_the_build(self):
        with tempfile.TemporaryDirectory() as temporary:
            result, build, base, call = self.install(Path(temporary).resolve(), declared=True)
            self.assertEqual(call, ["upgrade", "--base-path", str(base),
                                    "--patchbay-worker", str(build / "masc_addon_worker.exe"),
                                    "--decide", str(build / "masc_radio_decide.exe"),
                                    "--recording", str(build / "masc_radio_recording.exe")])
            self.assertNotIn("radio station", result.stderr)

    def test_a_workspace_without_a_station_is_given_none(self):
        with tempfile.TemporaryDirectory() as temporary:
            self.assertIsNone(self.install(Path(temporary).resolve(), declared=False)[3])

    # The binaries are installed by then, so the station only gets a warning.
    def test_a_station_that_stays_is_reported_and_the_install_succeeds(self):
        with tempfile.TemporaryDirectory() as temporary:
            result, _, _, call = self.install(Path(temporary).resolve(), declared=True,
                                              status="The installed radio stays as it is.")
            self.assertEqual(call[0], "upgrade")
            self.assertIn("The installed radio stays as it is.", result.stderr)
            self.assertIn("WARN the radio station", result.stderr)


if __name__ == "__main__":
    unittest.main()
