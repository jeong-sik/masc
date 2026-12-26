"""The hourly tool reads the same listener records in Python and OCaml.

The worker clock and the stored samples are explicit. The frame bounds below
come from encoding actual replies for both kinds of caller.
"""

from __future__ import annotations

from datetime import UTC, datetime
from pathlib import Path
import shutil
import sys
import tempfile
from types import SimpleNamespace
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "radio"))

from inputs import Refusal, fields  # noqa: E402
from listener_tally import SECONDS_PER_HOUR as HOUR  # noqa: E402
from models import StationConfig  # noqa: E402
import radio_mcp  # noqa: E402
from radio_tools import TOOL_SPECS  # noqa: E402
from station_status import listeners_payload  # noqa: E402
import test_radio_audience_in_ocaml as audience  # noqa: E402
import test_radio_store_in_ocaml as records  # noqa: E402
from store import RadioStore  # noqa: E402

type Step = audience.Step
type Fields = dict[str, object]

PERIOD, TABS = 60, 8
CHANNELS = ["main", "cinema"]
OPERATOR = {"status": "confirmed", "io.github.jeong-sik/masc.observation-effect": "reads_only"}
ENVELOPE = {"jsonrpc": "2.0", "id": 1}
# The second 01:00 on this day in New York.
REPEATED = int(datetime(2026, 11, 1, 6, tzinfo=UTC).timestamp())


def framed(page: Fields, wrapper: Fields | None) -> dict:
    return radio_mcp.tool_result({**wrapper, "result": page} if wrapper is not None else page)


def size(reply: dict) -> int:
    return len(radio_mcp.frame_bytes({**ENVELOPE, "result": reply}))


@unittest.skipUnless(shutil.which(records.PROGRAM), f"{records.PROGRAM} is not built")
class ListenerHoursInOcaml(unittest.TestCase):
    def setUp(self) -> None:
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.home = Path(folder.name).resolve()
        self.ours = self.home / "ocaml"
        self.store = RadioStore(self.home / "python")
        self.addCleanup(self.store.close)
        self.station = audience.Station(self.store)
        self.when = float(REPEATED + 120)
        self.file = self.home / "station.toml"
        self.configure("America/New_York")

    def configure(self, timezone: str, *, on: bool = True) -> None:
        limits = f"listener_report_seconds = {PERIOD}\nlistener_tab_limit = {TABS}\n" if on else ""
        channels = "".join(f'[[channels]]\nid = "{name}"\nname = "{name.title()}"\n' for name in CHANNELS)
        self.file.write_text(f'[station]\ntimezone = "{timezone}"\n{limits}{channels}', encoding="utf-8")
        self.file.chmod(0o600)
        self.config = StationConfig.load(self.file)

    def saved(self, *rows: tuple[str | None, int, int, int, int, int]) -> None:
        commands: list[Step] = []
        for channel, at, samples, low, high, total in rows:
            values = f"{at},{samples},{low},{high},{total}"
            if channel is None:
                sql = f"INSERT INTO listener_station_samples VALUES({values})"
            else:
                sql = f"INSERT INTO listener_channel_samples VALUES('{channel}',{values})"
            self.store.db.execute(sql)
            commands.append(["run", sql])
        self.assertEqual(records.ask(self.ours, commands), [{"ok": 1} for _ in commands])

    def python(self, args: Fields) -> dict:
        air = SimpleNamespace(clock=lambda: self.when, config=SimpleNamespace(station=self.config),
                              store=SimpleNamespace(listeners=self.station.tally))
        try:
            fields(args, (), TOOL_SPECS["radio_listeners"][1]["properties"].keys())
            return listeners_payload(air, args)
        except Refusal as why:
            return {"code": why.code}
        except ValueError:
            return {"code": "refused"}

    def read(self, *requests: tuple[Fields, object], steps: list[Step] | None = None) -> list[dict]:
        pending = steps or []
        expected = [self.station.answer(step) for step in pending]
        questions = [["listener hours", str(self.file), args, self.when, budget] for args, budget in requests]
        [answers] = records.ask(self.ours, [["audience", [*pending, *questions]]])
        self.assertEqual(answers["ok"][:len(pending)], expected)
        replies = answers["ok"][len(pending):]
        self.assertEqual(len(replies), len(questions))
        for reply in replies:
            self.assertEqual(reply[0], "ok", reply)
        return [payload for _, payload in replies]

    def compare(self, *requests: Fields, steps: list[Step] | None = None) -> list[dict]:
        replies = self.read(*((args, None) for args in requests), steps=steps)
        for args, reply in zip(requests, replies, strict=True):
            self.assertEqual(reply, self.python(args), args)
        return replies

    def test_the_channel_filters_only_detail_and_the_current_tabs_are_never_persisted(self) -> None:
        def tab(index: int, source: str, channel: str) -> Step:
            body = {"receiver": audience.RECEIVERS[index], "listening": True, "apple": index == 0,
                    "hidden": index == 0, "source": source, "channel": channel}
            return ["report", body, CHANNELS, PERIOD, TABS, self.when - 1.0]

        limits = [PERIOD, TABS]
        steps = [["sample", limits, CHANNELS, self.when - PERIOD * audience.PERIODS_BEFORE_GONE],
                 tab(0, "station", "main"), tab(1, "voice", "cinema"),
                 ["sample", limits, CHANNELS, self.when]]
        full, one = self.compare({}, {"channel": "cinema"}, steps=steps)
        self.assertEqual(one["now"], {"listening": 2, "hidden": 1, "apple_music": 1, "station_audio": 1})
        self.assertEqual(one["now"], full["now"])
        [row] = one["hours"]
        self.assertEqual(row["station"]["low"], 2)
        self.assertEqual(row["channels"], {"cinema": {"samples": 1, "low": 1, "high": 1, "average": 1.0}})
        self.assertEqual(records.rows(self.ours / "radio.sqlite3"), records.rows(self.home / "python" / "radio.sqlite3"))
        self.station = audience.Station(self.store)
        [again] = self.compare({})
        self.assertEqual(again["now"]["listening"], 0)
        self.assertEqual(again["hours"], full["hours"])

    def test_repeated_hours_missing_samples_and_the_exact_turn_of_the_hour(self) -> None:
        self.saved((None, REPEATED - HOUR, 4, 0, 2, 5), ("main", REPEATED - HOUR, 4, 0, 2, 5),
                   ("cinema", REPEATED, 1, 0, 0, 0), (None, REPEATED - 3 * HOUR, 1, 0, 0, 0))
        self.when = float(REPEATED)
        page, only, short = self.compare({"hours": 3}, {"hours": 3, "channel": "main"}, {"hours": 1})
        first, second = page["hours"]
        self.assertEqual((first["hour"], second["hour"]), ("2026-11-01T01:00-04:00", "2026-11-01T01:00-05:00"))
        self.assertTrue(first["complete"])
        self.assertFalse(second["complete"])
        self.assertEqual(first["station"]["average"], 1.2)
        self.assertNotIn("station", second)
        self.assertEqual(second["channels"]["cinema"]["low"], 0)
        self.assertEqual(only["hours"], [first])
        self.assertEqual(short["hours"], [second])
        self.configure("Asia/Kathmandu")
        [local] = self.compare({"hours": 1})
        self.assertEqual(local["hours"][0]["hour"], "2026-11-01T11:45+05:45")

    def test_the_bounds_and_refusal_codes(self) -> None:
        self.saved((None, REPEATED - 23 * HOUR, 1, 1, 1, 1), (None, REPEATED - 24 * HOUR, 1, 2, 2, 2),
                   (None, REPEATED - 167 * HOUR, 1, 3, 3, 3), (None, REPEATED - 168 * HOUR, 1, 4, 4, 4))
        default, week, empty = self.compare({}, {"hours": 168}, {"hours": 1})
        self.assertEqual([row["station"]["low"] for row in default["hours"]], [1])
        self.assertEqual([row["station"]["low"] for row in week["hours"]], [3, 2, 1])
        self.assertEqual(empty["hours"], [])
        refused = self.compare(*({"hours": value} for value in (0, 169, -1, True, 2.0, "2", None)),
                               {"channel": "absent"}, {"channel": ""}, {"channel": None}, {"channel": "MAIN"},
                               {"typo": 1})
        self.assertTrue(all("code" in reply for reply in refused))

    def test_field_names_then_station_policy_then_values_then_channel(self) -> None:
        bad_values = [{"hours": 0}, {"hours": None}, {"channel": ""}, {"channel": None},
                      {"hours": False, "channel": "absent"}]
        extras = [{"typo": 1}, {"typo": None, "hours": 0}]
        self.assertEqual(self.compare(*bad_values), [{"code": "invalid_input"}] * len(bad_values))
        self.assertEqual(self.compare(*extras), [{"code": "invalid_fields"}] * len(extras))
        self.configure("Asia/Seoul", on=False)
        queries = [{}, {"channel": "absent"}, *bad_values]
        self.assertEqual(self.compare(*queries), [{"code": "listener_counts_off"}] * len(queries))
        self.assertEqual(self.compare(*extras), [{"code": "invalid_fields"}] * len(extras))

    def test_the_longest_suffix_is_measured_inside_the_actual_frame(self) -> None:
        self.saved(*[(None, REPEATED - i * HOUR, 1, i, i, i) for i in range(12)])
        args = {"hours": 12}
        full = self.python(args)
        cases, expected = [], []
        for wrapper in (None, OPERATOR):
            complete = framed(full, wrapper)
            for kept in (1, 2, 11, 12):
                suffix = ({**full, "hours": full["hours"][-kept:], "older_hours_omitted": 12 - kept}
                          if kept < 12 else full)
                exact = size(framed(suffix, wrapper))
                for limit in (exact, exact - 1):
                    reply = complete
                    if size(reply) > limit:
                        reply = radio_mcp._newest_hours(ENVELOPE, reply, limit, operator=wrapper is not None)
                    content = reply["structuredContent"]
                    wanted = content["result"] if wrapper else content
                    if limit == exact:
                        self.assertEqual(wanted, suffix)
                    elif kept == 1:
                        self.assertEqual(wanted, full)
                    expected.append(wanted)
                    cases.append((args, [limit, wrapper]))
        self.assertEqual(self.read(*cases), expected)


if __name__ == "__main__":
    unittest.main()
