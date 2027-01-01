"""Check the station identities used by the CLI without a built worker.

Retention itself runs against real release trees in
lib/radio_install/test/test_radio_retention.ml. The installed command and
its release policy are exercised in addons/tests/test_radio_publication.py.
"""

import importlib.util
from pathlib import Path
import sys
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path[:0] = [str(ROOT / "addons"), str(ROOT / "addons/radio")]
import models

spec = importlib.util.spec_from_file_location("radio_ctl", ROOT / "scripts/radio-ctl.py")
assert spec is not None and spec.loader is not None
radio_ctl = importlib.util.module_from_spec(spec)
spec.loader.exec_module(radio_ctl)


class InstalledStationTests(unittest.TestCase):
    def test_station_and_operator_reject_the_same_invalid_installation_names(self):
        self.assertIs(radio_ctl.SLUG_RE, models.SLUG_RE)
        self.assertIs(radio_ctl.HANDLE_RE, models.HANDLE_RE)
        for valid in ("main", "late-night-2", "a" * 64):
            self.assertEqual(radio_ctl._slug(valid, "installation"), models.slug(valid, "installation"))
        for invalid in ("bad_slug", "bad-", "a--b", "a" * 65):
            with self.subTest(name=invalid):
                with self.assertRaises(ValueError):
                    models.slug(invalid, "installation")
                with self.assertRaises(radio_ctl.RadioCtlError):
                    radio_ctl._slug(invalid, "installation")

    def test_a_retained_package_cannot_be_mistaken_for_the_active_station(self):
        station = {"id": "radio", "run_id": "radio", "enabled": True,
                   "source_path": "radio.toml", "instance_id": "current",
                   "applied_revision": "next", "desired_revision": "next",
                   "application": {"kind": "applied", "instance_id": "current"},
                   "package": {"id": "radio", "revision": "active"}}
        instance = {"addon_id": "radio", "run_id": "radio", "instance_id": "current",
                    "incarnation": "current", "runtime_presence": "live", "phase": {"kind": "attached"},
                    "configuration": {"id": "radio", "revision": "next", "source_path": "radio.toml"},
                    "package": dict(station["package"])}
        inventory = {"configuration": {"complete": True, "declarations": [station]}, "instances": [instance]}
        self.assertIs(radio_ctl.find_applied_instance(inventory, "radio"), instance)
        instance["package"]["revision"] = "retained"
        with self.assertRaises(radio_ctl.RadioCtlError):
            radio_ctl.find_applied_instance(inventory, "radio")


if __name__ == "__main__":
    unittest.main()
