"""The OCaml station counts its listeners as the Python station does.

As in test_radio_store_in_ocaml.py, radio-store-driver and listener_tally.py do
the same random work in a folder each, and must answer alike and leave the same
rows. A part of the work is what one run of the station does: the next part
starts with nobody in memory, and with the hours of the one before.
"""

from __future__ import annotations

from pathlib import Path
import random
import shutil
import sqlite3
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "radio"))

import test_radio_store_in_ocaml as records  # noqa: E402
from listener_tally import (  # noqa: E402
    PERIODS_BEFORE_GONE, Admission, HourRange, ListenerSampler, ListenerTally, ReceiverSource, hour_start,
    parse_report,
)
from models import ListenerLimits  # noqa: E402
from store import RadioStore  # noqa: E402

FOLDERS = 20
RUNS = 3
STEPS = 90
HOUR = 3600
MORNING = 1_800_000_000
APART = 2.0 ** -20
ENABLED = ("main", "pop")
RECEIVERS = tuple(f"receiver_{number}-abcdefghijk"[:22] for number in range(8))

type Step = list[object]
type Body = dict[str, object]


class Station:
    """One run of the Python station, as far as it counts listeners."""

    def __init__(self, store: RadioStore) -> None:
        self.store = store
        self.tally = ListenerTally(store.db, store.transaction)
        self.sampler = ListenerSampler()

    def answer(self, step: Step) -> list[object]:
        try:
            return ["ok", self.said(step)]
        except ValueError:
            return ["refused"]

    def said(self, step: Step) -> object:
        match step:
            case ["report", dict() as body, list() as enabled, int() as period, int() as tabs, float() as now]:
                def channel(name: str) -> str:
                    if name not in enabled:
                        raise ValueError("no such channel")
                    return name
                return self.tally.report(parse_report(body, channel), now=now,
                                         limits=ListenerLimits(period, tabs)) is Admission.COUNTED
            case ["counts", int() as period, int(), float() as now]:
                counts = self.tally.counts(now=now, period=period)
                return [counts.listening, counts.hidden, counts.apple, counts.station]
            case ["sample", limits, list() as channels, float() as now]:
                self.sampler.tick(self.tally, ListenerLimits(*limits) if limits else None, channels, now)
                if not limits:
                    # Python keeps the receivers while it does not count, and OCaml forgets them.
                    self.tally = ListenerTally(self.store.db, self.store.transaction)
                return None
            case ["hours", int() as first, int() as last]:
                return [[numbers(one) for one in self.tally.station_hours(first=first, last=last)],
                        {channel: [numbers(one) for one in there]
                         for channel, there in self.tally.channel_hours(first=first, last=last).items()}]
            case ["hour start", float() as at]:
                return hour_start(at)
            case _:
                raise AssertionError(f"not a step: {step}")


def numbers(one: HourRange) -> list[object]:
    return [one.hour_start, one.samples, one.low, one.high, one.total, one.average]


@unittest.skipUnless(shutil.which(records.PROGRAM), f"{records.PROGRAM} is not built")
class AudienceInOcaml(unittest.TestCase):
    def setUp(self) -> None:
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name).resolve()

    def test_the_same_reports_leave_the_same_hours(self) -> None:
        rng = random.Random(65_100)
        done: dict[str, int] = {}
        for folder in range(FOLDERS):
            ours, theirs = self.folder / f"ocaml-{folder}", self.folder / f"python-{folder}"
            store = RadioStore(theirs)
            try:
                work = Work(rng)
                runs = [work.run() for _ in range(RUNS)]
                expected = [[station.answer(step) for step in run]
                            for run in runs for station in [Station(store)]]
            finally:
                store.close()
            said = records.ask(ours, [["audience", run] for run in runs])
            for run, wanted, reply in zip(runs, expected, said, strict=True):
                for step, one, other in zip(run, wanted, reply["ok"], strict=True):
                    with self.subTest(folder=folder, step=step):
                        self.assertEqual(other, one)
                    count(done, step, one)
            self.assertEqual(records.rows(ours / "radio.sqlite3"), records.rows(theirs / "radio.sqlite3"), folder)
        # The comparison means something only while the work is done and finds something.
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
        """The clock moves back only for the last report of a run, right after a sample. Python forgets a silent
        receiver when it next looks at the oldest report, and OCaml asks the clock each time, so later on they
        would not agree about one that is silent now and was not at the earlier time."""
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

    def body(self) -> Body:
        rng = self.rng
        body: Body = {"receiver": rng.choice(RECEIVERS), "channel": rng.choice(ENABLED),
                      "listening": rng.random() < 0.85, "hidden": rng.random() < 0.4, "apple": rng.random() < 0.3,
                      "source": rng.choice(tuple(ReceiverSource)).value}
        if rng.random() < 0.15:
            self.spoil(body)
        return body

    def spoil(self, body: Body) -> None:
        """What another program may send. A receiver that stops may name a channel that is off."""
        rng = self.rng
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
            case 5:
                body["source"] = rng.choice(("radio", "", "Idle", None))
            case _:
                body[rng.choice(("listening", "hidden", "apple"))] = rng.choice((0, 1, None, "true"))


if __name__ == "__main__":
    unittest.main()
