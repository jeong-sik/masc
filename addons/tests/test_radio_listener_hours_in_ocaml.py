"""Compare the hourly tool with explicit sample rows and a fixed station clock.

The full wire frame is measured independently for both kinds of caller.
"""

from __future__ import annotations

from datetime import UTC, datetime
import json
from pathlib import Path
import shutil
import sys
import tempfile
import unittest
from zoneinfo import ZoneInfo

sys.path.insert(0, str(Path(__file__).resolve().parent))

import test_radio_store_in_ocaml as records  # noqa: E402

type Step = list[object]
type Fields = dict[str, object]
type Sample = tuple[str | None, int, int, int, int, int]

HOUR = 3600
PERIOD, TABS = 60, 8
CHANNELS = ["main", "cinema"]
OPERATOR = {"status": "confirmed", "io.github.jeong-sik/masc.observation-effect": "reads_only"}
ENVELOPE = {"jsonrpc": "2.0", "id": 1}
# The second 01:00 on this day in New York.
REPEATED = int(datetime(2026, 11, 1, 6, tzinfo=UTC).timestamp())


def size(page: dict, wrapper: Fields | None) -> int:
    """MCP includes both the structured result and a JSON text rendering of it."""
    content = {**wrapper, "result": page} if wrapper is not None else page
    message = {"type": "text", "text": json.dumps(content, ensure_ascii=False, allow_nan=False)}
    result = {"structuredContent": content, "isError": False, "content": [message]}
    frame = json.dumps({**ENVELOPE, "result": result}, ensure_ascii=False, allow_nan=False)
    return len((frame + "\n").encode("utf-8"))


@unittest.skipUnless(shutil.which(records.PROGRAM), f"{records.PROGRAM} is not built")
class ListenerHoursInOcaml(unittest.TestCase):
    def setUp(self) -> None:
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.home = Path(folder.name).resolve()
        self.ours = self.home / "ocaml"
        self.samples: list[Sample] = []
        self.when = float(REPEATED + 120)
        self.file = self.home / "station.toml"
        self.configure("America/New_York")

    def configure(self, timezone: str, *, on: bool = True) -> None:
        limits = f"listener_report_seconds = {PERIOD}\nlistener_tab_limit = {TABS}\n" if on else ""
        channels = "".join(f'[[channels]]\nid = "{name}"\nname = "{name.title()}"\n' for name in CHANNELS)
        self.file.write_text(f'[station]\ntimezone = "{timezone}"\n{limits}{channels}', encoding="utf-8")
        self.file.chmod(0o600)
        self.zone = ZoneInfo(timezone)

    def saved(self, *rows: Sample) -> None:
        commands: list[Step] = []
        for channel, at, samples, low, high, total in rows:
            values = f"{at},{samples},{low},{high},{total}"
            if channel is None:
                sql = f"INSERT INTO listener_station_samples VALUES({values})"
            else:
                sql = f"INSERT INTO listener_channel_samples VALUES('{channel}',{values})"
            commands.append(["run", sql])
        self.assertEqual(records.ask(self.ours, commands), [{"ok": 1} for _ in commands])
        self.samples.extend(rows)

    def page(self, args: dict, current: Fields | None = None) -> dict:
        """Render only the fixture rows visible in a valid request."""
        hours = {}
        for channel, at, samples, low, high, total in self.samples:
            if not 0 <= (self.when - at) // HOUR < args.get("hours", 24):
                continue
            if channel is not None and "channel" in args and channel != args["channel"]:
                continue
            local = datetime.fromtimestamp(at, self.zone)
            row = hours.setdefault(at, {"hour": local.isoformat(timespec="minutes"),
                                        "complete": at + HOUR <= self.when, "channels": {}})
            summary = {"samples": samples, "low": low, "high": high, "average": round(total / samples, 1)}
            if channel is None:
                row["station"] = summary
            else:
                row["channels"][channel] = summary
        nobody = {"listening": 0, "hidden": 0, "apple_music": 0, "station_audio": 0}
        return {"sample_seconds": PERIOD, "now": current if current is not None else nobody,
                "hours": [hours[at] for at in sorted(hours)]}

    def read(self, *requests: tuple[Fields, object], steps: list[tuple[Step, object]] | None = None) -> list[dict]:
        pending = [step for step, _ in steps or []]
        expected = [["ok", result] for _, result in steps or []]
        questions = [["listener hours", str(self.file), args, self.when, budget] for args, budget in requests]
        [answers] = records.ask(self.ours, [["audience", [*pending, *questions]]])
        self.assertEqual(answers["ok"][:len(pending)], expected)
        replies = answers["ok"][len(pending):]
        self.assertEqual(len(replies), len(questions))
        for reply in replies:
            self.assertEqual(reply[0], "ok", reply)
        return [payload for _, payload in replies]

    def compare(self, *requests: Fields, steps: list[tuple[Step, object]] | None = None,
                current: Fields | None = None) -> list[dict]:
        replies = self.read(*((args, None) for args in requests), steps=steps)
        for args, reply in zip(requests, replies, strict=True):
            self.assertEqual(reply, self.page(args, current), args)
        return replies

    def refusals(self, **groups: list[Fields]) -> None:
        cases = [(args, code) for code, queries in groups.items() for args in queries]
        replies = self.read(*((args, None) for args, _ in cases))
        for (args, code), reply in zip(cases, replies, strict=True):
            self.assertEqual(reply, {"code": code}, args)

    def test_the_channel_filters_only_detail_and_the_current_tabs_are_never_persisted(self) -> None:
        def tab(key: str, source: str, channel: str, hidden: bool, apple: bool) -> Step:
            body = {"receiver": key * 22, "listening": True, "apple": apple,
                    "hidden": hidden, "source": source, "channel": channel}
            return ["report", body, CHANNELS, PERIOD, TABS, self.when - 1.0]

        records.ask(self.ours, [])
        db = self.ours / "radio.sqlite3"
        expected = records.rows(db)
        limits = [PERIOD, TABS]
        steps = [(["sample", limits, CHANNELS, self.when - PERIOD * 3], None),
                 (tab("a", "station", "main", True, False), True),
                 (tab("b", "voice", "cinema", False, True), True),
                 (["sample", limits, CHANNELS, self.when], None)]
        self.samples = [(None, REPEATED, 1, 2, 2, 2), ("main", REPEATED, 1, 1, 1, 1),
                        ("cinema", REPEATED, 1, 1, 1, 1)]
        current = {"listening": 2, "hidden": 1, "apple_music": 1, "station_audio": 1}
        full, one = self.compare({}, {"channel": "cinema"}, steps=steps, current=current)
        self.assertEqual(one["now"], full["now"])
        [row] = one["hours"]
        self.assertEqual(row["station"]["low"], 2)
        self.assertEqual(row["channels"], {"cinema": {"samples": 1, "low": 1, "high": 1, "average": 1.0}})
        for channel, hour, count, low, high, total in self.samples:
            row = {"hour_start": hour, "samples": count, "low": low, "high": high, "total": total}
            if channel is not None:
                row["channel"] = channel
            table = "listener_station_samples" if channel is None else "listener_channel_samples"
            expected[table].append(json.dumps(row, sort_keys=True))
        expected["listener_channel_samples"].sort()
        self.assertEqual(records.rows(db), expected)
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
        self.saved((None, REPEATED + HOUR, 1, 9, 9, 9), ("retired", REPEATED - 23 * HOUR, 1, 1, 1, 1),
                   (None, REPEATED - 23 * HOUR, 1, 1, 1, 1), (None, REPEATED - 24 * HOUR, 1, 2, 2, 2),
                   (None, REPEATED - 167 * HOUR, 1, 3, 3, 3), (None, REPEATED - 168 * HOUR, 1, 4, 4, 4))
        default, week, empty = self.compare({}, {"hours": 168}, {"hours": 1})
        self.assertEqual([row["station"]["low"] for row in default["hours"]], [1])
        self.assertEqual(default["hours"][0]["channels"]["retired"]["high"], 1)
        self.assertEqual([row["station"]["low"] for row in week["hours"]], [3, 2, 1])
        self.assertEqual(empty["hours"], [])
        invalid_hours = [{"hours": value} for value in (0, 169, -1, True, 2.0, "2", None)]
        self.refusals(invalid_input=[*invalid_hours, {"channel": ""}, {"channel": None}],
                      refused=[{"channel": "absent"}, {"channel": "MAIN"}, {"channel": "retired"}],
                      invalid_fields=[{"typo": 1}])

    def test_field_names_then_station_policy_then_values_then_channel(self) -> None:
        bad_values = [{"hours": 0}, {"hours": None}, {"channel": ""}, {"channel": None},
                      {"hours": False, "channel": "absent"}]
        extras = [{"typo": 1}, {"typo": None, "hours": 0}]
        self.refusals(invalid_input=bad_values, invalid_fields=extras)
        self.configure("Asia/Seoul", on=False)
        self.refusals(listener_counts_off=[{}, {"channel": "absent"}, *bad_values], invalid_fields=extras)

    def test_the_longest_suffix_is_measured_inside_the_actual_frame(self) -> None:
        self.saved(*[(None, REPEATED - i * HOUR, 1, i, i, i) for i in range(12)])
        args = {"hours": 12}
        full = self.page(args)
        pages = [full, *({**full, "hours": full["hours"][i:], "older_hours_omitted": i} for i in range(1, 12))]
        cases, expected = [], []
        for wrapper in (None, OPERATOR):
            lengths = [size(page, wrapper) for page in pages]
            for kept in (1, 2, 11, 12):
                exact = lengths[12 - kept]
                for limit in (exact, exact - 1):
                    # When even one row is too large the caller must see the original oversize page.
                    fitting = [page for page, n in zip(pages, lengths, strict=True) if n <= limit]
                    wanted = max(fitting, key=lambda page: len(page["hours"]), default=full)
                    if limit == exact:
                        self.assertEqual(len(wanted["hours"]), kept)
                    elif kept == 1:
                        self.assertEqual(wanted, full)
                    expected.append(wanted)
                    cases.append((args, [limit, wrapper]))
        self.assertEqual(self.read(*cases), expected)


if __name__ == "__main__":
    unittest.main()
