"""The OCaml station keeps its records as the Python station does.

radio-store-driver (lib/radio_store/test/radio_store_driver.ml) and store.py do
the same random work, each in a folder of its own. Every answer must be the same,
and at the end the two files must hold the same tables and rows.
"""

from __future__ import annotations

from collections.abc import Iterator
from contextlib import closing, contextmanager
import hashlib
import json
from pathlib import Path
import random
import select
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
from hub import BroadcastHub  # noqa: E402
from models import PlaybackMode, StationConfig  # noqa: E402
from radio_fixture import MULTI_CHANNEL_TOML, _kst_ts  # noqa: E402
from stage import StageDirector  # noqa: E402
from store import RadioStore  # noqa: E402

PROGRAM = "radio-store-driver"
FOLDERS = 24
STEPS = 30
ANSWER_SECONDS = 120
# What a timetable set on the air cannot say: the records have no column for it.
NOT_KEPT = ("audience", "aim", "direction", "lens")
GUESTS = ("guest-a", "guest-b", "guest-c", "guest-d")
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
    """Every row of every table."""
    db = sqlite3.connect(path)
    try:
        db.row_factory = sqlite3.Row
        tables = [row[0] for row in db.execute(
            "SELECT name FROM sqlite_schema WHERE type='table' AND name NOT LIKE 'sqlite_%'")]
        return {table: sorted(json.dumps(dict(row), sort_keys=True) for row in db.execute(f"SELECT * FROM {table}"))
                for table in tables}
    finally:
        db.close()


def _ask(command: list[str], requests: list[Request]) -> list[dict[str, object]]:
    lines = "".join(json.dumps(request, ensure_ascii=False) + "\n" for request in requests)
    done = subprocess.run(command, input=lines, capture_output=True, text=True,
                          timeout=ANSWER_SECONDS, check=False)
    if done.returncode != 0:
        raise AssertionError(done.stderr)
    return [json.loads(line) for line in done.stdout.splitlines()]


def ask(state: Path, requests: list[Request]) -> list[dict[str, object]]:
    """What the OCaml station answers after it did all of this to one folder."""
    return _ask([PROGRAM, str(state)], requests)


def ask_archive(state: Path, requests: list[Request]) -> list[dict[str, object]]:
    """Read every observation through the same pair of offline connections."""
    return _ask([PROGRAM, "--archive", str(state)], requests)


@contextmanager
def archive_files(state: Path) -> Iterator[tuple[RadioStore, sqlite3.Connection]]:
    """Seed a private station. Leave two closed, standalone backups in state."""
    state.mkdir(mode=0o700, parents=True, exist_ok=True)
    if state.is_symlink() or any(state.iterdir()):
        raise ValueError("Use an empty private directory for the station copies")
    with (tempfile.TemporaryDirectory() as source,
          closing(RadioStore(Path(source))) as store, BroadcastHub(Path(source)) as hub):
        yield store, hub.db
        store.db.commit()
        hub.db.commit()
        for live, name in ((store.db, store.db_path.name), (hub.db, hub.db_path.name)):
            path = state / name
            path.touch(mode=0o600, exist_ok=False)
            with closing(sqlite3.connect(path)) as copy:
                live.backup(copy)
                if copy.execute("PRAGMA journal_mode=DELETE").fetchone() != ("delete",):
                    raise AssertionError(f"Could not finish the standalone backup of {name}")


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


@unittest.skipUnless(shutil.which(PROGRAM), f"{PROGRAM} is not built")
class ClockArchiveInOcaml(unittest.TestCase):
    def setUp(self) -> None:
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name).resolve()
        self.state = self.folder / "copies"
        self.at = _kst_ts(16, 12)

    def cue(self, hub: sqlite3.Connection) -> dict:
        stage = StageDirector(hub, clock=lambda: self.at)
        return stage.cue("host-a", {
            "channel": "main", "mode": "audio", "title": "Opening", "duration": 12,
            "apple_music": "112244", "request_id": "opening",
        })

    def observation(self, seconds: float = 0, channel: str = "main") -> Request:
        return ["observe", MULTI_CHANNEL_TOML, channel, self.at + seconds]

    def view(self, reply: dict[str, object]) -> dict[str, object]:
        observed = reply.get("ok")
        if not isinstance(observed, dict):
            self.fail(f"Expected a station observation, received {reply!r}")
        return observed

    @staticmethod
    def contents(state: Path):
        """Detect a write, replacement, or sidecar created and removed during a read."""
        if not state.exists():
            return None
        entries = {}
        for item in state.iterdir():
            info = item.lstat()
            if item.is_symlink():
                value = item.readlink()
            else:
                with item.open("rb") as stream:
                    value = hashlib.file_digest(stream, "sha256").digest()
            entries[item.name] = (info.st_ino, info.st_mode, info.st_mtime_ns, info.st_ctime_ns, value)
        return state.stat().st_mtime_ns, entries

    def rejected(self, state: Path) -> None:
        before = self.contents(state)
        done = subprocess.run([PROGRAM, "--archive", str(state)],
                              input=json.dumps(self.observation()) + "\n",
                              capture_output=True, text=True, timeout=ANSWER_SECONDS, check=False)
        self.assertEqual(done.returncode, 1, done.stderr)
        self.assertEqual(done.stdout, "")
        self.assertTrue(done.stderr.strip())
        self.assertEqual(self.contents(state), before)

    def test_cue_holds_only_its_channel_until_its_end_without_writing(self) -> None:
        with archive_files(self.state) as (_, hub):
            self.cue(hub)
        before = self.contents(self.state)
        requests = [
            self.observation(-0.5), self.observation(), self.observation(1, "cinema"),
            self.observation(11.5), self.observation(12),
        ]
        # The general driver's queries and commands do not belong to this connection.
        query, command, *seen = ask_archive(self.state, [
            ["count"], ["open channel", {"id": "extra", "name": "Extra"}, self.at], *requests,
        ])
        self.assertEqual(set(query), {"refused"})
        self.assertEqual(set(command), {"refused"})
        for request, reply, sounding in zip(requests, seen, [False, True, False, True, False], strict=True):
            with self.subTest(channel=request[2], at=request[3]):
                view = self.view(reply)
                self.assertEqual((view["channel"], view["at"]), (request[2], request[3]))
                self.assertIs(view["stage_audio"], sounding)
                self.assertEqual(view["regime"], "held" if sounding else "live")
        self.assertEqual(self.contents(self.state), before)

    def test_off_air_station_stays_off_with_an_audible_cue(self) -> None:
        with archive_files(self.state) as (store, hub):
            self.cue(hub)
            store.set_mode(PlaybackMode.OFF, now=self.at)
        [reply] = ask_archive(self.state, [self.observation()])
        view = self.view(reply)
        self.assertIs(view["stage_audio"], True)
        self.assertEqual(view["regime"], "off")

    def test_pending_stop_blocks_the_observation_without_recovering_either_copy(self) -> None:
        with archive_files(self.state) as (store, hub):
            cue = self.cue(hub)
            key = "stage_clear_v1:" + cue["id"]
            receipt = json.dumps(["main", str(self.at + 1)])
            store.set_meta(key, receipt)
        before = self.contents(self.state)
        first, second = ask_archive(self.state, [self.observation(2), self.observation(3)])
        for reply in (first, second):
            self.assertEqual(set(reply), {"refused"})
        self.assertEqual(self.contents(self.state), before)
        with closing(sqlite3.connect((self.state / "radio.sqlite3").as_uri() + "?mode=ro", uri=True)) as db:
            self.assertEqual(db.execute("SELECT value FROM meta WHERE key=?", (key,)).fetchone(), (receipt,))
        with closing(sqlite3.connect((self.state / "broadcast.sqlite3").as_uri() + "?mode=ro", uri=True)) as db:
            end = db.execute("SELECT until FROM stage_cues WHERE cue_id=?", (cue["id"],)).fetchone()
            self.assertEqual(end, (self.at + 12,))

    def test_missing_unsafe_and_foreign_files_are_never_initialized(self) -> None:
        self.rejected(self.state)
        with archive_files(self.state):
            pass
        self.state.chmod(0o755)
        self.rejected(self.state)
        self.state.chmod(0o700)
        directory_link = self.folder / "alias"
        directory_link.symlink_to(self.state, target_is_directory=True)
        self.rejected(directory_link)
        for name in ("radio.sqlite3", "broadcast.sqlite3"):
            with self.subTest(file=name):
                file = self.state / name
                other = self.folder / name
                other.hardlink_to(file)
                self.rejected(self.state)
                other.unlink()
                file.rename(other)
                self.rejected(self.state)
                file.symlink_to(other)
                self.rejected(self.state)
                file.unlink()
                other.rename(file)
        [restored] = ask_archive(self.state, [self.observation()])
        self.assertIs(self.view(restored)["stage_audio"], False)
        # The station file is valid but the second database has the wrong schema.
        shutil.copyfile(self.state / "radio.sqlite3", self.state / "broadcast.sqlite3")
        self.rejected(self.state)

    def test_each_wal_header_is_refused_before_sqlite_can_create_a_sidecar(self) -> None:
        for name in ("radio.sqlite3", "broadcast.sqlite3"):
            with self.subTest(file=name):
                state = self.folder / name
                with archive_files(state):
                    pass
                with closing(sqlite3.connect(state / name)) as db:
                    self.assertEqual(db.execute("PRAGMA journal_mode=WAL").fetchone(), ("wal",))
                self.assertEqual({item.name for item in state.iterdir()}, {"radio.sqlite3", "broadcast.sqlite3"})
                self.rejected(state)

    def test_journals_and_dangling_sidecar_links_are_preserved(self) -> None:
        with archive_files(self.state):
            pass
        for name in ("radio.sqlite3", "broadcast.sqlite3"):
            for suffix in ("-journal", "-wal", "-shm"):
                with self.subTest(file=name, sidecar=suffix):
                    sidecar = self.state / (name + suffix)
                    if suffix == "-shm":
                        sidecar.symlink_to(self.folder / "missing")
                    else:
                        sidecar.touch(mode=0o600)
                    self.rejected(self.state)
                    sidecar.unlink()
        [restored] = ask_archive(self.state, [self.observation()])
        self.assertIs(self.view(restored)["stage_audio"], False)

    def test_replacing_either_open_file_invalidates_the_next_observation(self) -> None:
        with archive_files(self.state) as (_, hub):
            self.cue(hub)
        packet = json.dumps(self.observation()) + "\n"
        for name in ("radio.sqlite3", "broadcast.sqlite3"):
            with (self.subTest(file=name),
                  subprocess.Popen([PROGRAM, "--archive", str(self.state)], stdin=subprocess.PIPE,
                                   stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True) as process):
                try:
                    assert process.stdin is not None and process.stdout is not None
                    process.stdin.write(packet)
                    process.stdin.flush()
                    ready, _, _ = select.select([process.stdout], [], [], ANSWER_SECONDS)
                    self.assertTrue(ready, "No first observation")
                    first = json.loads(process.stdout.readline())
                    self.assertIs(self.view(first)["stage_audio"], True)
                    # Replace the inode without changing any of the data.
                    file = self.state / name
                    replacement = self.folder / "replacement"
                    shutil.copy2(file, replacement)
                    replacement.replace(file)
                    before = self.contents(self.state)
                    after, error = process.communicate(packet, timeout=ANSWER_SECONDS)
                finally:
                    if process.poll() is None:
                        process.kill()
                        process.communicate()
                self.assertEqual(process.returncode, 0, error)
                self.assertEqual(set(json.loads(after)), {"refused"})
                self.assertEqual(self.contents(self.state), before)


if __name__ == "__main__":
    unittest.main()
