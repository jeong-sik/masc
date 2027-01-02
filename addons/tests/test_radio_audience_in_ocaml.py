"""Compare the station with raw listening intervals and snapshots of active tabs.

Restarts discard open intervals and the sampling warm-up. The reference keeps
only confirmed intervals and raw sample sizes across runs and sums them on read.
"""

from __future__ import annotations

from collections import Counter, defaultdict
from collections.abc import Iterator
from itertools import pairwise
import json
from math import ceil
from pathlib import Path
import random
import shutil
import sqlite3
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))

import test_radio_store_in_ocaml as records  # noqa: E402

FOLDERS = 20
RUNS = 3
STEPS = 90
HOUR = 3600
MORNING = 1_800_000_000
APART = 2.0 ** -20
PERIODS_BEFORE_GONE = 3
ENABLED = ("main", "pop")
SOURCES = ("idle", "voice", "station", "youtube", "local", "spotify", "apple_music", "soundcloud", "vault")
RECEIVERS = tuple(f"receiver_{number}-abcdefghijk"[:22] for number in range(8))

type Step = list[object]


def hour_start(at: float) -> int:
    return int(at) // HOUR * HOUR


class Report(dict):
    """The generator records the expected validity outside the JSON body."""

    valid = True


class Observations:
    def __init__(self) -> None:
        self.spans: list[tuple[float, float, Report]] = []
        self.samples: defaultdict[tuple[int, str | None], list[int]] = defaultdict(list)
        self.tabs: dict[str, tuple[float, Report]] = {}
        self.warm_until: float | None = None

    def restart(self) -> None:
        self.tabs.clear()
        self.warm_until = None

    def active(self, now: float, period: int) -> dict[str, tuple[float, Report]]:
        return {key: tab for key, tab in self.tabs.items() if now - tab[0] <= period * PERIODS_BEFORE_GONE}

    def answer(self, step: Step) -> list[object]:
        match step:
            case ["report", Report() as body, _, int() as period, int() as limit, float() as now]:
                if not body.valid:
                    return ["refused"]
                key = body["receiver"]
                live = self.active(now, period)
                if body["listening"] and key not in live and len(live) >= limit:
                    return ["ok", False]
                if key in live:
                    start, prior = live.pop(key)
                    if start < now:
                        self.spans.append((start, now, prior))
                if body["listening"]:
                    live[key] = now, body
                self.tabs = live
                return ["ok", True]
            case ["counts", int() as period, _, float() as now]:
                tabs = [body for _, body in self.active(now, period).values()]
                return ["ok", [len(tabs), sum(tab["hidden"] for tab in tabs), sum(tab["apple"] for tab in tabs),
                               sum(tab["source"] == "station" for tab in tabs)]]
            case ["sample", None, _, _]:
                self.restart()
                return ["ok", None]
            case ["sample", [int() as period, _], list() as channels, float() as now]:
                self.tabs = self.active(now, period)
                if self.warm_until is None:
                    self.warm_until = now + period * PERIODS_BEFORE_GONE
                if now >= self.warm_until:
                    hour = hour_start(now)
                    heard = Counter(body["channel"] for _, body in self.tabs.values())
                    self.samples[hour, None].append(len(self.tabs))
                    for channel in set(channels) | heard.keys():
                        self.samples[hour, channel].append(heard[channel])
                return ["ok", None]
            case ["hours", int() as first, int() as last]:
                station, channels = [], {}
                for channel, at, n, low, high, total in self.ranges():
                    if first <= at <= last:
                        rows = station if channel is None else channels.setdefault(channel, [])
                        rows.append([at, n, low, high, total, total / n])
                return ["ok", [station, channels]]
            case ["hour start", float() as at]:
                return ["ok", hour_start(at)]
            case _:
                raise AssertionError(f"not a step: {step}")

    def ranges(self) -> Iterator[tuple[str | None, int, int, int, int, int]]:
        for hour, channel in sorted(self.samples, key=lambda key: key[0]):
            counts = self.samples[hour, channel]
            yield channel, hour, len(counts), min(counts), max(counts), sum(counts)

    def rows(self) -> dict[str, list[str]]:
        # Each tab contributes its own time, including overlaps with other tabs.
        elapsed = defaultdict(float)
        for start, stop, prior in self.spans:
            cuts = range(hour_start(start) + HOUR, ceil(stop), HOUR)
            for left, right in pairwise([start, *cuts, stop]):
                elapsed[prior["channel"], hour_start(left), int(prior["hidden"]),
                        int(prior["apple"]), prior["source"]] += right - left
        rows = {"listener_hours": [], "listener_station_samples": [], "listener_channel_samples": []}
        for (channel, at, hidden, apple, source), seconds in elapsed.items():
            rows["listener_hours"].append({"channel": channel, "hour_start": at, "hidden": hidden,
                                           "apple": apple, "source": source, "seconds": seconds})
        for channel, at, n, low, high, total in self.ranges():
            row = {"hour_start": at, "samples": n, "low": low, "high": high, "total": total}
            if channel is None:
                rows["listener_station_samples"].append(row)
            else:
                rows["listener_channel_samples"].append({"channel": channel, **row})
        return {table: sorted(json.dumps(row, sort_keys=True) for row in items) for table, items in rows.items()}


@unittest.skipUnless(shutil.which(records.PROGRAM), f"{records.PROGRAM} is not built")
class AudienceInOcaml(unittest.TestCase):
    def setUp(self) -> None:
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name).resolve()

    def test_the_same_reports_leave_the_same_hours(self) -> None:
        rng = random.Random(65_100)
        done: dict[str, int] = {}
        records.ask(self.folder / "blank", [])
        blank = records.rows(self.folder / "blank" / "radio.sqlite3")
        for folder in range(FOLDERS):
            ours = self.folder / f"ocaml-{folder}"
            observed = Observations()
            work = Work(rng)
            runs = [work.run() for _ in range(RUNS)]
            expected = []
            for run in runs:
                observed.restart()
                expected.append([observed.answer(step) for step in run])
            said = records.ask(ours, [["audience", run] for run in runs])
            for run, wanted, reply in zip(runs, expected, said, strict=True):
                for step, one, other in zip(run, wanted, reply["ok"], strict=True):
                    with self.subTest(folder=folder, step=step):
                        self.assertEqual(other, one)
                    count(done, step, one)
            self.assertEqual(records.rows(ours / "radio.sqlite3"), blank | observed.rows(), folder)
        self.assertEqual(set(done), {"report: counted", "report: full", "report: refused", "sample", "hour start",
                                     "hours: none", "hours: some", "counts: none", "counts: some"})
        self.assertGreater(min(done.values()), 10, done)

    def test_a_report_that_was_not_written_is_added_by_the_next_one(self) -> None:
        """The second hour of a report cannot be written, until the station has counted once."""
        hour, period = float(MORNING), 600
        state = self.folder / "ocaml"
        records.ask(state, [])
        db = sqlite3.connect(state / "radio.sqlite3")
        db.execute(f"""CREATE TRIGGER no_room BEFORE INSERT ON listener_hours WHEN NEW.hour_start = {MORNING}
                       AND NOT EXISTS (SELECT 1 FROM listener_station_samples)
                       BEGIN SELECT RAISE(ABORT, 'no room'); END""")
        db.close()
        body = {"receiver": RECEIVERS[0], "channel": "main", "listening": True, "hidden": False, "apple": False,
                "source": "voice"}
        limits: list[object] = [period, 5]
        begun = hour - 1260.0
        [said] = records.ask(state, [["audience", [
            ["sample", limits, ["main"], begun],
            ["report", body, ["main"], *limits, hour - 60.0],
            ["report", body, ["main"], *limits, hour + 60.0],
            ["sample", limits, ["main"], begun + period * PERIODS_BEFORE_GONE],
            ["report", body, ["main"], *limits, hour + 560.0]]]])
        self.assertEqual(said["ok"], [["ok", None], ["ok", True], ["refused"], ["ok", None], ["ok", True]])
        db = sqlite3.connect(state / "radio.sqlite3")
        self.addCleanup(db.close)
        written = db.execute("SELECT hour_start, seconds FROM listener_hours ORDER BY hour_start").fetchall()
        self.assertEqual(written, [(MORNING - HOUR, 60.0), (MORNING, 560.0)])


def count(done: dict[str, int], step: Step, wanted: list[object]) -> None:
    """How often each step had each of its answers."""
    kind = str(step[0])
    if wanted == ["refused"]:
        kind = f"{kind}: refused"
    elif kind == "report":
        kind = f"{kind}: {'counted' if wanted[1] else 'full'}"
    elif kind == "hours":
        kind = f"{kind}: {'some' if wanted[1] != [[], {}] else 'none'}"
    elif kind == "counts":
        kind = f"{kind}: {'some' if wanted[1] != [0, 0, 0, 0] else 'none'}"
    done[kind] = done.get(kind, 0) + 1


class Work:
    """Receivers come, play, fall silent and leave, near the end of an hour."""

    def __init__(self, rng: random.Random) -> None:
        self.rng = rng
        self.clock = MORNING - rng.randint(0, 900) - rng.randint(0, 9) * APART
        self.period = rng.choice((60, 61, 600))
        self.tabs = rng.randint(1, 7)

    def run(self) -> list[Step]:
        """The final report follows a backwards clock adjustment just after sampling."""
        steps = [self.step() for _ in range(STEPS)]
        limits: list[object] = [self.period, self.tabs]
        back = self.clock - self.rng.choice((APART, 2.0, float(HOUR)))
        return [*steps, ["sample", limits, list(ENABLED), self.clock],
                ["report", self.body(), list(ENABLED), *limits, back]]

    def step(self) -> Step:
        rng = self.rng
        gone = self.period * PERIODS_BEFORE_GONE
        self.clock += rng.choice((0.0, APART, 1.25, 20.0, 20.0, self.period, self.period / 2,
                                  rng.choice((gone, gone + APART, gone - APART, float(HOUR)))))
        limits: list[object] = [self.period, self.tabs]
        match rng.choices(("report", "counts", "sample", "hours", "hour start"), (60, 10, 22, 6, 2))[0]:
            case "report":
                return ["report", self.body(), list(ENABLED), *limits, self.clock]
            case "counts":
                return ["counts", *limits, self.clock]
            case "sample":
                return ["sample", None if rng.random() < 0.03 else limits,
                        rng.sample(ENABLED, rng.randint(0, 2)), self.clock]
            case "hours":
                last = hour_start(self.clock) - rng.randint(0, 1) * HOUR
                return ["hours", last - rng.randint(-1, 2) * HOUR, last]
            case _:
                hour = float(hour_start(self.clock))
                return ["hour start", rng.choice((self.clock, hour, hour + HOUR - APART))]

    def body(self) -> Report:
        rng = self.rng
        body = Report(receiver=rng.choice(RECEIVERS), channel=rng.choice(ENABLED), listening=rng.random() < 0.85,
                      hidden=rng.random() < 0.4, apple=rng.random() < 0.3, source=rng.choice(SOURCES))
        if rng.random() < 0.15:
            self.spoil(body)
        return body

    def spoil(self, body: Report) -> None:
        """A stop may name a channel that is no longer enabled."""
        rng = self.rng
        body.valid = False
        match rng.randrange(8):
            case 0:
                del body[rng.choice(tuple(body))]
            case 1:
                body["name"] = "somebody"
            case 2:
                body["receiver"] = rng.choice((str(body["receiver"])[1:], f"{body['receiver']}a", "", 22,
                                               str(body["receiver"])[1:] + rng.choice("+ \n가")))
            case 3 | 4:
                body["channel"] = rng.choice(("off", "", None))
                body.valid = body["channel"] == "off" and not body["listening"]
            case 5:
                body["source"] = rng.choice(("radio", "", "Idle", None))
            case _:
                body[rng.choice(("listening", "hidden", "apple"))] = rng.choice((0, 1, None, "true"))


if __name__ == "__main__":
    unittest.main()
