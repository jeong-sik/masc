"""The OCaml station keeps its records as the Python station does.

radio-store-driver (lib/radio_store/test/radio_store_driver.ml) and store.py do
the same random work, each in a folder of its own. Every answer must be the same,
and at the end the two files must hold the same tables and rows.
"""

from __future__ import annotations

import json
from pathlib import Path
import random
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "radio"))

import test_radio_station_in_ocaml as stations  # noqa: E402
from models import StationConfig  # noqa: E402
from store import RadioStore  # noqa: E402

PROGRAM = "radio-store-driver"
FOLDERS = 24
STEPS = 30
ANSWER_SECONDS = 120
# What a timetable set on the air cannot say: the records have no column for it.
NOT_KEPT = ("audience", "aim", "direction", "lens")
GUESTS = ("guest-a", "guest-b", "guest-c", "guest-d")
DRAWN = ("radio_studio", "nonce")
CHANNELS = ("ch-0", "ch-1", "main", "pop-0", "pop-1")

type Request = list[object]


def shape(path: Path) -> tuple[dict[tuple[str, str], tuple[object, ...]], dict[str, str]]:
    """The columns of every table, and the text of every index and trigger."""
    db = sqlite3.connect(path)
    try:
        named = "name NOT LIKE 'sqlite_%'"
        tables = [row[0] for row in db.execute(f"SELECT name FROM sqlite_schema WHERE type='table' AND {named}")]
        columns = {(table, row[1]): tuple(row[2:6]) for table in tables
                   for row in db.execute(f"PRAGMA table_info({table})")}
        others = {row[0]: " ".join(row[1].split()) for row in db.execute(
            f"SELECT name, sql FROM sqlite_schema WHERE type<>'table' AND sql IS NOT NULL AND {named}")}
        return columns, others
    finally:
        db.close()


def rows(path: Path) -> dict[str, list[str]]:
    """Every row, without the studio's number, which each side draws for itself."""
    db = sqlite3.connect(path)
    try:
        db.row_factory = sqlite3.Row
        tables = [row[0] for row in db.execute(
            "SELECT name FROM sqlite_schema WHERE type='table' AND name NOT LIKE 'sqlite_%'")]
        return {table: sorted(json.dumps({key: row[key] for key in row.keys() if (table, key) != DRAWN},
                                         sort_keys=True) for row in db.execute(f"SELECT * FROM {table}"))
                for table in tables}
    finally:
        db.close()


def ask(state: Path, requests: list[Request]) -> list[dict[str, object]]:
    """What the OCaml station answers after it did all of this to one folder."""
    lines = "".join(json.dumps(request, ensure_ascii=False) + "\n" for request in requests)
    done = subprocess.run([PROGRAM, str(state)], input=lines, capture_output=True, text=True,
                          timeout=ANSWER_SECONDS, check=False)
    if done.returncode != 0:
        raise AssertionError(done.stderr)
    return [json.loads(line) for line in done.stdout.splitlines()]


def channel(rng: random.Random) -> Request:
    """A channel to open on the air. One in ten breaks a rule."""
    start, end = rng.choice(((0, 24), (0, 24), (6, 12), (20, 24)))
    entry: dict[str, object] = {"id": "ch-0" if rng.random() < 0.05 else rng.choice(("pop-0", "pop-1")),
                                "name": rng.choice(stations.WORDS), "start_hour": start, "end_hour": end,
                                "enabled": rng.random() < 0.9}
    if rng.random() < 0.7:
        entry["host"] = rng.choice(GUESTS)
    if rng.random() < 0.3:
        entry["panelists"] = stations.some(rng, stations.KEEPERS, 2)
    for key in ("description", "title", "concept", "topic", "sound", "frequency"):
        if rng.random() < 0.3:
            entry[key] = rng.choice((*stations.WORDS, ""))
    if rng.random() < 0.1:
        entry.update(rng.choice(({"id": "No Slug"}, {"name": " "}, {"host": "a..b"}, {"end_hour": start},
                                 {"end_hour": 25}, {"title": "x" * 121}, {"panelists": ["two words"]})))
    return ["open channel", entry, float(rng.randint(1, 5))]


def timetable(rng: random.Random) -> Request:
    programmes = [{key: value for key, value in show.items() if key not in NOT_KEPT}
                  for show in stations.shows(rng, GUESTS, list(stations.KEEPERS[:2]))]
    if programmes and rng.random() < 0.1:
        rng.choice(programmes).update(rng.choice(({"start_hour": 24}, {"title": ""}, {"index": 1000}, {"no such": 1})))
    return ["set timetable", rng.choice(CHANNELS), programmes, float(rng.randint(1, 5))]


def answer(store: RadioStore, request: Request) -> dict[str, object]:
    """What the Python station does and says."""
    try:
        match request:
            case ["open channel", dict() as entry, float() as at]:
                store.upsert_dynamic_channel(channel_id=entry["id"], now=at,
                                             **{key: value for key, value in entry.items() if key != "id"})
                return {"ok": None}
            case ["close channel", str() as channel_id]:
                return {"ok": store.delete_dynamic_channel(channel_id)}
            case ["set timetable", str() as channel_id, list() as programmes, float() as at]:
                store.replace_channel_slots(channel_id, programmes, now=at)
                return {"ok": None}
            case ["clear timetable", str() as channel_id]:
                return {"ok": store.clear_channel_slots(channel_id)}
            case ["station", str() as file, list() as instants]:
                config = StationConfig.load(Path(file)).with_dynamic_channels(store.list_dynamic_channels())
                config = config.with_channel_slots(store.list_channel_slots(), strict_unknown=False)
                return {"ok": {"revision": config.revision, "instants": [
                    {"at": at, "channels": [stations.on_air(config, one, at) for one in config.channels]}
                    for at in instants]}}
            case _:
                raise AssertionError(f"not a request: {request}")
    except ValueError as error:
        return {"refused": str(error)}


def named(said: dict[str, object]) -> object:
    """The revision that names a station with these settings, channels and timetables."""
    meaning = said.get("ok")
    return meaning.get("revision") if isinstance(meaning, dict) else None


def comparable(said: dict[str, object]) -> dict[str, object]:
    """Without the wording of a refusal and what only the OCaml station says.

    Python writes the settings that a file leaves out into the revision once a
    channel or a timetable is added on the air, and OCaml never does. Nothing
    keeps a revision, so the two need not be the same text.
    """
    if "refused" in said:
        return {"refused": True}
    meaning = said["ok"]
    if isinstance(meaning, dict) and "instants" in meaning:
        meaning.pop("settings", None)
        meaning.pop("revision", None)
        for instant in meaning["instants"]:
            for one in instant["channels"]:
                if one["previous"]:
                    one["previous"].pop("end", None)
    return said


@unittest.skipUnless(shutil.which(PROGRAM), f"{PROGRAM} is not built")
class StoreInOcaml(unittest.TestCase):
    def setUp(self) -> None:
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name).resolve()

    def test_each_side_takes_the_file_the_other_made(self) -> None:
        ours, theirs = self.folder / "ocaml", self.folder / "python"
        ask(ours, [])
        RadioStore(theirs).close()
        made = shape(theirs / "radio.sqlite3")
        self.assertEqual(shape(ours / "radio.sqlite3"), made)
        ask(theirs, [])
        RadioStore(ours).close()
        self.assertEqual(shape(ours / "radio.sqlite3"), made)
        self.assertEqual(rows(ours / "radio.sqlite3"), rows(theirs / "radio.sqlite3"))

    def scenario(self, rng: random.Random, number: int) -> list[Request]:
        requests: list[Request] = []
        for step in range(STEPS):
            drawn = rng.random()
            if drawn < 0.25:
                requests.append(channel(rng))
            elif drawn < 0.5:
                requests.append(timetable(rng))
            elif drawn < 0.55:
                requests.append(["close channel", rng.choice(CHANNELS)])
            elif drawn < 0.6:
                requests.append(["clear timetable", rng.choice(CHANNELS)])
            else:
                path = self.folder / f"{number}-{step}.toml"
                path.write_text(stations.document(stations.station(rng)), encoding="utf-8")
                path.chmod(0o600)
                asked: Request = ["station", str(path), [rng.randrange(1_262_304_000, 2_524_608_000) for _ in range(4)]]
                requests.extend([asked] * rng.randint(1, 2))
        return requests

    def test_the_same_work_leaves_the_same_records(self) -> None:
        rng = random.Random(62_100)
        done: dict[str, int] = {}
        revisions: set[tuple[object, object]] = set()
        refused = 0
        for number in range(FOLDERS):
            requests = self.scenario(rng, number)
            ours, theirs = self.folder / f"ocaml-{number}", self.folder / f"python-{number}"
            store = RadioStore(theirs)
            expected = [answer(store, request) for request in requests]
            store.close()
            for request, wanted, said in zip(requests, expected, ask(ours, requests), strict=True):
                if request[0] == "station" and "ok" in wanted:
                    revisions.add((named(wanted), named(said)))
                with self.subTest(folder=number, request=request, python=wanted.get("refused"),
                                  ocaml=said.get("refused")):
                    self.assertEqual(comparable(said), comparable(wanted))
                refused += "refused" in wanted
                done[str(request[0])] = done.get(str(request[0]), 0) + ("ok" in wanted)
            self.assertEqual(rows(ours / "radio.sqlite3"), rows(theirs / "radio.sqlite3"), number)
        # One station has one revision on each side, and another station another.
        self.assertEqual([len(set(side)) for side in zip(*revisions, strict=True)], [len(revisions)] * 2)
        # The comparison means something only while most of the work is done.
        self.assertGreater(done["station"], FOLDERS * 4)
        self.assertGreater(min(done.values()), 10)
        self.assertGreater(refused, FOLDERS)


if __name__ == "__main__":
    unittest.main()
