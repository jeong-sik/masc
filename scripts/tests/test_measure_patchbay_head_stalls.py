"""Synthetic retained records for the patchbay head-stall report."""

import importlib.util
import json
import sys
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from io import StringIO
from pathlib import Path
from unittest.mock import patch

SCRIPT = Path(__file__).resolve().parents[1] / "measure-patchbay-head-stalls.py"
spec = importlib.util.spec_from_file_location("measure_patchbay_head_stalls", SCRIPT)
if spec is None or spec.loader is None:
    raise ImportError(str(SCRIPT))
measure = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = measure
spec.loader.exec_module(measure)
START = measure.moment("2026-12-15")
KEEPER = {"kind": "keeper", "name": "reader", "wake": "carry"}


def passage(at, event, receiver, *, refused=False, patch_id="alpha"):
    outcome = {"kind": "refused", "detail": "busy"} if refused else {"kind": "delivered", "row_id": None}
    return json.dumps({"at": START + at, "patch_id": patch_id, "cable_id": "inbox",
                       "event": {"source": "goal:fixture", "event_id": event},
                       "receiver": receiver, "outcome": outcome})


class Stalls(unittest.TestCase):
    def test_distinct_patch_cables_and_addon_runs(self):
        for kind in ("addon_refresh", "addon_act"):
            with self.subTest(kind=kind):
                addon = {"kind": kind, "installation_id": "cart", "run_id": "first"}
                if kind == "addon_act":
                    addon["action_id"] = "save"
                lines = [passage(1, "head", KEEPER, refused=True),
                         passage(1, "head", addon, refused=True, patch_id="addon"),
                         passage(120, "head", KEEPER, refused=True, patch_id="beta"),
                         passage(240, "head", KEEPER),
                         passage(241, "same", addon),
                         passage(242, "other", dict(addon, run_id="second"))]
                rows = {"head": measure.Arrival(1, START), "same": measure.Arrival(2, START + 60),
                        "other": measure.Arrival(3, START + 61)}
                report = measure.measure(map(measure.parse_line, lines), {measure.Store.GOALS: rows}, 180, START)
                self.assertEqual(report.late_behind, 1)
                self.assertEqual([item.event_id for item in report.heads[0].behind], ["other"])
                self.assertEqual({r.cable_id for r in report.heads[0].refusals},
                                 {"alpha/inbox", "beta/inbox", "addon/inbox"})

    def test_a_late_first_pass_can_be_followed_by_a_refusal_stall(self):
        other = dict(KEEPER, name="other")
        lines = [passage(240, "first", KEEPER, refused=True), passage(480, "first", KEEPER),
                 passage(481, "second", KEEPER, refused=True), passage(720, "second", other),
                 passage(721, "tail", other)]
        rows = {name: measure.Arrival(i, START + i * 10)
                for i, name in enumerate(("first", "second", "tail"))}
        report = measure.measure(map(measure.parse_line, lines), {measure.Store.GOALS: rows}, 180, START)
        self.assertEqual(len(report.heads), 2)
        self.assertEqual(report.late_behind, 2)  # The tail waited for both heads.
        self.assertEqual([(event.event_id, seconds) for event, _, seconds in report.late_without_head],
                         [("first", 240)])

    def test_until_excludes_next_day_but_keeps_partial_days(self):
        with tempfile.TemporaryDirectory() as base:
            month = Path(base) / ".masc" / "patchbay-passages" / "2026-12"
            month.mkdir(parents=True)
            (month / "15.jsonl").write_text(passage(5, "head", KEEPER) + "\n", encoding="utf-8")
            (month / "16.jsonl").write_text('{"at":', encoding="utf-8")
            for until, expected in [("2026-12-16", 0), ("2026-12-16T09:00:00+09:00", 0),
                                    ("2026-12-16T00:00:01Z", 1), ("2026-12-15", 2),
                                    ("2026-12-15T00:00:05Z", 2), ("2026-12-15T00:00:06Z", 0)]:
                with self.subTest(until=until), redirect_stdout(StringIO()), redirect_stderr(StringIO()):
                    with patch.object(sys, "argv", [str(SCRIPT), "--base", base, "--until", until]):
                        self.assertEqual(measure.main(), expected)


if __name__ == "__main__":
    unittest.main()
