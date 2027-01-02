"""Compare the native station with independently populated station records.

The driver and reference station have separate folders. Compare every answer
and the contents of every table after the same sequence of requests.
"""

from __future__ import annotations

from collections.abc import Iterator
from contextlib import closing, contextmanager
from dataclasses import asdict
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
from unicodedata import normalize

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "radio"))

import test_radio_station_in_ocaml as stations  # noqa: E402
from hub import BroadcastHub  # noqa: E402
from models import (  # noqa: E402
    PlaybackMode, RequestStatus, SegmentKind, SegmentStatus, SignalKind, StationConfig, TrackSource, binding_id, identity,
)
from radio_fixture import MULTI_CHANNEL_TOML, _kst_ts  # noqa: E402
from radio_station_reference import read as read_station  # noqa: E402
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


def fixture_row(store: RadioStore, table: str, fields: dict, at: float) -> None:
    """Use fixture columns and SQLite defaults. Keep the driver out of the reference database."""
    row = {**fields, "updated_at": at}
    row["panelists_json"] = json.dumps(row.pop("panelists", []), ensure_ascii=False)
    columns, values = ", ".join(row), ", ".join("?" for _ in row)
    store.db.execute(f"INSERT OR REPLACE INTO {table} ({columns}) VALUES ({values})", tuple(row.values()))


def answer(store: RadioStore, request: Request) -> dict[str, object]:
    """Interpret generated records with the station's independent configuration reader."""
    try:
        match request:
            case ["open channel", dict() as entry, float() as at]:
                # The writer trims and composes labels. The stored-row reader
                # preserves them, including an explicitly supplied frequency.
                fields = {key: normalize("NFC", value.strip()) if isinstance(value, str) else value
                          for key, value in entry.items()}
                one, = StationConfig(channels=()).with_dynamic_channels([fields]).channels
                fixture_row(store, "dynamic_channels", {**fields, "frequency": one.frequency}, at)
                return {"ok": None}
            case ["close channel", str() as channel_id]:
                return {"ok": store.delete_dynamic_channel(channel_id)}
            case ["set timetable", str() as channel_id, list() as programmes, float() as at]:
                parsed = StationConfig.parse_show_slots(programmes)
                store.db.execute("DELETE FROM channel_slots WHERE channel_id=?", (channel_id,))
                for show in parsed:
                    fields = {key: value for key, value in asdict(show).items() if key not in NOT_KEPT}
                    fields["slot_index"] = fields.pop("index")
                    fixture_row(store, "channel_slots", {**fields, "channel_id": channel_id}, at)
                return {"ok": None}
            case ["clear timetable", str() as channel_id]:
                before = store.list_channel_slots(channel_id)
                store.db.execute("DELETE FROM channel_slots WHERE channel_id=?", (channel_id,))
                return {"ok": len(before.get(channel_id, []))}
            case ["station", str() as file, list() as instants]:
                config: StationConfig = read_station(Path(file)).with_dynamic_channels(store.list_dynamic_channels())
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

    def test_reopening_the_patch_desk_keeps_pending_and_direct_rounds_separate(self) -> None:
        ask(self.folder, [])
        with closing(RadioStore(self.folder)) as station, station.transaction():
            station.db.execute("""INSERT INTO radio_scripts
                (script_id,channel,author,programme,context_json,revision,state)
                VALUES ('morning','main','host','breakfast','{}',1,'in_review')""")
            station.db.execute("""INSERT INTO radio_script_versions
                (script_id,revision,copy_json,submitted_at) VALUES ('morning',1,'{}',1)""")
            station.db.execute("""INSERT INTO radio_script_patch_requests
                (script_id,revision,round,requested_at) VALUES ('morning',1,2,5)""")
            station.db.execute("""INSERT INTO radio_script_verdicts
                (request_id,script_id,revision,round,sources_json,asked_at)
                VALUES ('direct','morning',1,1,'[]',2)""")
        ask(self.folder, [])
        with closing(RadioStore(self.folder)) as reopened:
            def rounds():
                return [tuple(row) for row in reopened.db.execute(
                    """SELECT round, requested_at, request_id, asked_at FROM radio_script_patch_rounds
                         WHERE script_id='morning' AND revision=1 ORDER BY round""")]

            self.assertEqual(rounds(), [(1, None, "direct", 2.0), (2, 5.0, None, None)])
            reopened.db.execute("""INSERT INTO radio_script_verdicts
                (request_id,script_id,revision,round,sources_json,asked_at)
                VALUES ('through-patch','morning',1,2,'[]',6)""")
            self.assertEqual(rounds(), [(1, None, "direct", 2.0), (2, 5.0, "through-patch", 6.0)])

    def test_legacy_starts_and_a_private_invitation_survive_both_reopens(self) -> None:
        payload = {"channel": "main", "ask_id": "a1", "guest": "dee", "host": "ann"}
        line = binding_id("panel", "dee")
        files = ["latest", "oldest", "middle", "outside", "next"]
        with closing(RadioStore(self.folder)) as old:
            for name in files:
                clip = old.enqueue_segment(seg_id=name, kind=SegmentKind.SPOT, speaker="station",
                                           audio_file=name, duration=2.0, now=1.0)
                old.record_station_play(clip, "bumper", None, None)
            # Neither admission order nor the wall clock gives the actual starts.
            for name, at in (("outside", 40.0), ("oldest", 30.0), ("middle", 20.0), ("latest", 10.0)):
                self.assertIsNotNone(old.start_segment(name, at))
                old.finish_segment(name, now=at + 2)
            old.enqueue_segment(channel="side", seg_id="silent", kind=SegmentKind.SPOT, duration=2.0, now=1.0)
            # Neither a different channel's start nor an unplayed row is evidence.
            old.set_meta("playout_tail:side", json.dumps(["latest", "silent"]))
            message = old.enqueue_signal(binding=line, kind=SignalKind.PANEL_ASK, payload=payload,
                                         dedup_key="ask:a1", now=12.0)
            old.db.executescript("""
                DROP INDEX idx_segments_notice;
                DROP INDEX idx_segments_start_seq;
                ALTER TABLE segments DROP COLUMN start_seq;
                ALTER TABLE signals DROP COLUMN return_binding;
                ALTER TABLE signals DROP COLUMN live_retry_base;
                ALTER TABLE signals DROP COLUMN reserved;
            """)

        starts = {"outside": 0, "oldest": 1, "middle": 2, "latest": 3, "next": 0, "silent": 0}
        with closing(RadioStore(self.folder)) as upgraded:
            self.assertEqual(dict(upgraded.db.execute("SELECT id, start_seq FROM segments")), starts)
            self.assertEqual(list(upgraded.notice_order("main", files)), ["outside", "oldest", "middle", "latest"])
            with self.assertRaises(sqlite3.IntegrityError):
                upgraded.db.execute("UPDATE segments SET start_seq=1 WHERE id='latest'")
            self.assertIsNotNone(upgraded.start_segment("next", 5.0))
            starts["next"] = 4

        # Even with zero attempts the original invitation may have reached
        # the guest. Claiming it must not replace the first payload.
        due = {"id": message, "line": line, "kind": SignalKind.PANEL_ASK.value, "payload": payload,
               "attempts": 0, "unsent": False, "next": 12.0, "stopped": None, "receipt": None}
        replacement = {**payload, "prepare": True}
        self.assertEqual(ask(self.folder, [
            ["due", [line], False, 1, 12.0],
            ["due", [], False, 1, 12.0],
            ["claim", message, True, 0, replacement],
            ["claim", message, False, 0, replacement],
            ["delivered", message, "received", 13.0],
        ]), [{"ok": []}, {"ok": [due]}, {"ok": False}, {"ok": True}, {"ok": True}])

        with closing(RadioStore(self.folder)) as resumed:
            self.assertEqual(dict(resumed.db.execute("SELECT id, start_seq FROM segments")), starts)
            playing = resumed.current_segment()
            assert playing is not None
            self.assertEqual(playing["id"], "next")
            self.assertEqual(resumed.due_signals(14.0), [])
            saved = resumed.db.execute("SELECT * FROM signals WHERE id=?", (message,)).fetchone()
            self.assertEqual(json.loads(saved["payload_json"]), payload)
            self.assertEqual((saved["return_binding"], saved["live_retry_base"], saved["reserved"]), (None, None, 0))
            self.assertEqual((saved["receipt_id"], saved["delivered_at"]), ("received", 13.0))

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

    def test_opening_normalizes_the_frequency_only_at_write_time(self) -> None:
        ours, theirs = self.folder / "native", self.folder / "fixture"
        requests = [
            ["open channel", {"id": "pop", "name": "Pop", "frequency": " Cafe\u0301 "}, 1.0],
            ["open channel", {"id": "jazz", "name": "Music"}, 2.0],
        ]
        with closing(RadioStore(theirs)) as store:
            self.assertEqual([answer(store, request) for request in requests], [{"ok": None}] * 2)
        self.assertEqual(ask(ours, requests), [{"ok": None}] * 2)
        for folder in (ours, theirs):
            with closing(RadioStore(folder)) as store:
                self.assertEqual(dict(store.db.execute("SELECT id, frequency FROM dynamic_channels")),
                                 {"pop": "Café", "jazz": "JAZZ"})

    def test_the_same_work_leaves_the_same_records(self) -> None:
        rng = random.Random(62_100)
        done: dict[str, int] = {}
        revisions: set[tuple[object, object]] = set()
        refused = 0
        for number in range(FOLDERS):
            requests = self.scenario(rng, number)
            ours, theirs = self.folder / f"ocaml-{number}", self.folder / f"python-{number}"
            with closing(RadioStore(theirs)) as store:
                expected = [answer(store, request) for request in requests]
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


class QueuedChannel:
    """Admit recordings at a common timestamp so the queue has to use their actual admission order."""

    def __init__(self, store: RadioStore, channel: str, host: str, at: float) -> None:
        self.store, self.channel, self.host, self.at = store, channel, host, at

    def voice(self, *, thread: str | None = None) -> str:
        return self.store.enqueue_segment(channel=self.channel, kind=SegmentKind.VOICE, duration=6,
                                          text="On air", speaker=self.host, thread_id=thread, now=self.at)["id"]

    def song(self, track: str, *, intro: str | None = None) -> dict:
        self.store.upsert_track(track_id=track, source=TrackSource.YOUTUBE, artist="Band", title=track,
                                seconds=120, now=self.at)
        piece = self.store.enqueue_segment(channel=self.channel, speaker=self.host, kind=SegmentKind.TRACK,
                                           track_id=track, duration=120, now=self.at)
        if intro is not None:
            self.store.attach_intro(piece["id"], intro)
        return piece

    def reviewed_pick(self, track: str, *, previous: str | None = None) -> tuple[str, str]:
        intro = self.voice()
        song = self.song(track, intro=intro)["id"]
        # Seed the released pair. The previous draft did not refer to the preceding recording.
        script = identity("script", intro)
        self.store.db.execute(
            """INSERT INTO radio_scripts(script_id, channel, author, programme, context_json, revision,
                                         state, voice_segment_id, track_segment_id)
               VALUES(?, ?, ?, ?, '{}', 2, 'queued', ?, ?)""",
            (script, self.channel, self.host, identity("programme", self.channel), intro, song))
        self.store.db.execute(
            """INSERT INTO radio_script_versions(script_id, revision, copy_json, submitted_at, reviewer, decision)
               VALUES(?1, 1, ?2, ?3, 'editor', 'revise'), (?1, 2, ?4, ?3, 'editor', 'approve')""",
            (script, json.dumps({"track_id": track}), self.at,
             json.dumps({"track_id": track, "previous_segment_id": previous})))
        return intro, song

    def request(self, song: dict) -> str:
        from radio_fixture import seed_request

        request = seed_request(self.store, channel=self.channel, listener_name="Listener", query_text="Song",
                                                  track_id=song["track_id"], now=self.at)
        self.store.attach_listener_request(request["id"], song)
        return request["id"]

    def order(self) -> list[str]:
        with self.store.playout_queue(self.channel) as rows:
            return [row["id"] for row in rows]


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

    def check_queues(self, **expected: list[str]) -> None:
        before = self.contents(self.state)
        replies = ask_archive(self.state, [self.observation(channel=channel) for channel in expected])
        for (channel, order), reply in zip(expected.items(), replies, strict=True):
            with self.subTest(channel=channel):
                view = self.view(reply)
                self.assertEqual(view["channel"], channel)
                self.assertEqual(view["queue"], order)
        self.assertEqual(self.contents(self.state), before)

    def test_request_passes_a_reviewed_pick_but_not_a_reference_to_the_previous_song(self) -> None:
        with archive_files(self.state) as (store, _):
            main = QueuedChannel(store, "main", "host-a", self.at)
            cinema = QueuedChannel(store, "cinema", "host-b", self.at)
            previous = QueuedChannel(store, "main", "host-a", self.at - 120).song("ABCDEFGHIJK")["id"]
            self.assertIsNotNone(store.start_segment(previous, self.at - 120))
            store.finish_segment(previous, now=self.at)
            linked = main.reviewed_pick("KJIHGFEDCBA", previous=previous)
            pick = main.reviewed_pick("01234567890")
            other = cinema.voice(thread="discussion")
            store.create_panel_ask(ask_segment_id=other, guest="guest-c", prompt="Which recording?", now=self.at)
            station = QueuedChannel(store, "cinema", "station", self.at)
            opening = station.voice()
            reserve = station.song("ZYXWVUTSRQP", intro=opening)["id"]
            started = store.start_segment(opening, self.at)
            self.assertIsNotNone(started)
            store.record_station_play(started, "reserve", None, None)
            store.reserve_before_panel("cinema", other, reserve)
            # Neither the other channel's conversation nor its reserve changes this insertion point.
            self.assertEqual(store.first_yielding_intro("main"), pick[0])
            intro = main.voice()
            song = main.song("UVWXYZABCDE", intro=intro)
            main.request(song)
            # Starting a later conversation closes the insertion point for future requests only.
            question = main.voice(thread="discussion")
            self.assertIsNone(store.first_yielding_intro("main"))
            order = [*linked, intro, song["id"], *pick, question]
            self.assertEqual(main.order(), order)
            self.assertEqual(cinema.order(), [reserve, other])
            self.assertTrue(store.queued_song("main", requested_only=True))
            self.assertFalse(store.queued_song("main", requested_only=True, excluding=(song["id"],)))
            self.assertTrue(store.queued_song("cinema"))
            self.assertFalse(store.queued_song("cinema", station_songs=False))
            self.assertFalse(store.queued_song("cinema", requested_only=True))

            page = store.queued_segments("main", limit=2, offset=3)
            self.assertEqual([row["id"] for row in page], [song["id"], pick[0]])
            self.assertEqual(page[0]["track"]["id"], song["track_id"])
            # Omit the introductions and give the IDs out of order. Filter the air order before paging.
            subset = (pick[1], other, song["id"], linked[1])
            page = store.queued_segments("main", only_ids=subset, limit=2, offset=1)
            self.assertEqual([row["id"] for row in page], [song["id"], pick[1]])
            self.assertEqual(store.queued_segments("main", only_ids=()), [])
        self.check_queues(main=order, cinema=[reserve, other])

    def test_heard_introductions_keep_their_songs_after_the_request_closes_or_a_pick_is_cancelled(self) -> None:
        with archive_files(self.state) as (store, _):
            main = QueuedChannel(store, "main", "host-a", self.at - 6)
            displaced = main.reviewed_pick("ABCDEFGHIJK")
            line = main.voice()
            intro = main.voice()
            song = main.song("01234567890", intro=intro)
            request = main.request(song)
            self.assertEqual(main.order(), [intro, song["id"], *displaced, line])
            self.assertIsNotNone(store.start_segment(intro, self.at - 6))
            self.assertTrue(store.update_listener_request(request, status=RequestStatus.DISMISSED, now=self.at - 1))
            for piece in displaced:
                store.finish_segment(piece, SegmentStatus.CANCELLED, now=self.at - 1)
            store.finish_segment(intro, now=self.at)
            after = [song["id"], line]
            self.assertEqual(main.order(), after)

            cinema = QueuedChannel(store, "cinema", "host-b", self.at - 1)
            announcing, first = cinema.reviewed_pick("KJIHGFEDCBA")
            self.assertIsNotNone(store.start_segment(announcing, self.at - 1))
            self.assertIsNone(store.first_yielding_intro("cinema"))
            next_intro = cinema.voice()
            second = cinema.song("UVWXYZABCDE", intro=next_intro)
            cinema.request(second)
            waiting = [first, next_intro, second["id"]]
            self.assertEqual(cinema.order(), waiting)
        self.check_queues(main=after, cinema=waiting)

    def test_a_request_cannot_pass_a_queued_conversation_even_on_a_filtered_page(self) -> None:
        with archive_files(self.state) as (store, _):
            main = QueuedChannel(store, "main", "host-a", self.at)
            earlier = main.reviewed_pick("ABCDEFGHIJK")
            question = main.voice(thread="discussion")
            live_intro = main.voice()
            live_song = main.song("KJIHGFEDCBA", intro=live_intro)["id"]
            self.assertIsNone(store.first_yielding_intro("main"))
            later = main.reviewed_pick("01234567890")
            self.assertEqual(store.first_yielding_intro("main"), later[0])
            request = main.song("UVWXYZABCDE")
            main.request(request)
            order = [*earlier, question, live_intro, live_song, request["id"], *later]
            self.assertEqual(main.order(), order)
            songs = store.queued_segments("main", only_ids=(request["id"], later[1], earlier[1], live_song))
            self.assertEqual([row["id"] for row in songs], [earlier[1], live_song, request["id"], later[1]])
        self.check_queues(main=order)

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
                self.assertEqual(view["queue"], [])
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
