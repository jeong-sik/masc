"""Validate the operator's interpretation of applied station routes and log pages."""

import importlib.util
from pathlib import Path
import unittest
from unittest.mock import Mock

PATH = Path(__file__).resolve().parents[2] / "scripts/radio-station.py"
SPEC = importlib.util.spec_from_file_location("radio_station_cli", PATH)
cli = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(cli)


class TestStationOperator(unittest.TestCase):
    def test_inspect_targets_and_immediate_wake(self):
        line = {"fromJack": "addon:radio-station/radio-station.out.page-alice", "toJack": "keeper:alice.in.inbox",
                "wake": "NOW", "whenFilter": "any", "gate": None, "fromJackProduced": True}
        outputs = ["air", "page-alice"]
        self.assertEqual(cli.routes(outputs, [line]), [])
        for patch in ([], [line, line], [{**line, "wake": "NEXT"}], [{**line, "gate": "review"}],
                      [{**line, "toJack": "keeper:bob.in.inbox"}], [{**line, "fromJackProduced": False}]):
            self.assertTrue(cli.routes(outputs, patch))
        self.assertTrue(cli.routes([*outputs, "page-bob"], [line]))
        self.assertIsNone(cli.skill_reference({"surfaces": [{"reference": {"identity": {
            "sourceId": "user-home", "packageId": "radio-station", "name": "radio-station"}}}]}))

    def test_reassemble_script_and_reminders(self):
        operator = cli.Operator.__new__(cli.Operator)
        first = {"history": 0, "pages": 0, "draft": True}
        second = {"history": 3, "pages": 0}
        operator.call = Mock(side_effect=[
            {"edition": {"revision": 2}, "history": [], "pages": [], "next_cursor": first},
            {"draft": {"topic": "sample"}, "history": [1, 3], "pages": [], "next_cursor": second},
            {"history": [4], "pages": [10]},
        ])
        self.assertEqual(operator.log(123), {"edition": {"revision": 2}, "history": [1, 3, 4],
                                             "draft": {"topic": "sample"}, "pages": [10]})
        operator.call.assert_called_with("station_log", start=123, cursor=second)

    def test_no_progress_from_authority_is_an_error(self):
        operator = cli.Operator.__new__(cli.Operator)
        page = {"history": [], "pages": [], "next_cursor": {"history": 1, "pages": 2}}
        operator.call = Mock(side_effect=[dict(page), dict(page)])
        with self.assertRaises(ValueError):
            operator.log(123)
