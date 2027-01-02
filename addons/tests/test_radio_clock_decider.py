"""The broadcast clock's observations, decision protocol and child process."""

import asyncio
from contextlib import asynccontextmanager
from dataclasses import asdict, replace
import errno
import json
import math
from pathlib import Path
import select
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
from radio_fixture import seed_request, FakeVoice, MULTI_CHANNEL_TOML, _kst_ts
from clock_decider import (Decider, Refusal, SongEnding, SongQuestion, Unanswered,
                           names, names_line, same_names, song_ending)
from fed_program import decode_decision
from clock_state import Action, Air, Deadline, Head, Panel, Regime, Request, Slot, World, channel_names


TIMEOUT = 5


def world(**changes) -> World:
    values = dict(regime=Regime.LIVE, occurrence=None, slot=Slot.HOSTED, head=Head.NONE, turn=False,
                  panel=Panel.NONE, air=Air.NOTHING, left=600, opening=None, song=180, news=None, report=None,
                  part=None, ambience=False, listener=False)
    values.update(changes)
    return World(**values)


class ClockModelTests(unittest.TestCase):
    def test_negative_seconds_are_not_a_world(self):
        for changes in ({"left": -1}, {"song": -1}, {"occurrence": None, "part": -3}):
            with self.subTest(changes=changes), self.assertRaises(ValueError):
                world(**changes)
        with self.assertRaises(ValueError):
            Request(-1, world())

    def test_the_end_of_a_song_is_two_instants_or_a_refusal(self):
        question = SongQuestion(1000, 0, 10, 180, 60, 9000, None, (1100,))
        self.assertEqual(decode_decision(question.line()), {"song": {
            "now": 1000, "served": 0, "intro": 10, "length": 180, "least": 60, "day": 9000,
            "closing": None, "booked": [1100],
        }})
        self.assertEqual(song_ending('{"plan":{"ends_at":1100,"clip":null}}'), SongEnding(1100, None))
        self.assertEqual(song_ending('{"plan":{"ends_at":1050,"clip":1050}}'), SongEnding(1050, 1050))
        self.assertEqual(song_ending('{"error":"song has no now"}'), Refusal("song has no now"))
        for line in ('{"plan":{"ends_at":1100}}', '{"plan":{"ends_at":true,"clip":null}}', '{"plan":{"ends_at":1.5,"clip":null}}',
                     '{"plan":{"ends_at":1,"clip":false}}', '{"plan":{"ends_at":1,"clip":null,"at":2}}',
                     '{"plan":{"ends_at":1100,"ends_at":1200,"clip":null}}',
                     '{"plan":{"ends_at":1100,"clip":null},"error":"x"}', '{"action":"song"}', "[]", "song", ""):
            with self.subTest(line=line):
                self.assertIsInstance(song_ending(line), Refusal)

    def test_the_names_line_is_read_whole(self):
        self.assertTrue(same_names(names_line()))
        incomplete = json.loads(names_line())
        incomplete["names"]["song"].remove("booked")
        self.assertFalse(same_names(json.dumps(incomplete)))
        self.assertFalse(same_names("not json"))

    @unittest.skipUnless(shutil.which("masc-radio-decide"), "masc-radio-decide is not built")
    def test_only_the_original_interface_accepts_channel_decisions(self):
        request = Request(4, world(left=300, song=200, ambience=True))
        song = SongQuestion(1000, 0, 10, 180, 60, 9000, None, (1100,))
        questions = json.dumps(asdict(request)) + "\n" + song.line() + "\n"

        def ask(*arguments):
            result = subprocess.run(["masc-radio-decide", *arguments], input=questions, text=True,
                                    capture_output=True, timeout=TIMEOUT, check=True)
            return result.stdout.splitlines()

        full, decision, plan = ask()
        self.assertEqual(decode_decision(full), {"names": {**channel_names(), **names()}})
        self.assertFalse(same_names(full))
        self.assertEqual(decode_decision(decision), {"action": Action.SONG})
        self.assertEqual(song_ending(plan), SongEnding(1100, None))

        live, refused, accepted = ask("--songs")
        self.assertTrue(same_names(live))
        self.assertEqual(set(decode_decision(refused)), {"error"})
        self.assertEqual(song_ending(accepted), SongEnding(1100, None))


@unittest.skipUnless(shutil.which("radio-store-driver"), "radio-store-driver is not built")
class ArchivePlaybackTests(unittest.IsolatedAsyncioTestCase):
    def seed(self, store, at):
        from models import FillSource, NewsroomKind, NewsroomStatus, PlayPurpose, SegmentKind, StandbyState
        from test_radio_reading_clock import book, cue_of

        cases = {}

        def start(channel, wanted, kind=SegmentKind.SPOT, *, category=None, slot=None,
                  purpose=PlayPurpose.TRANSITION, panel=False, fill=None, speaker="station"):
            # One playing segment per channel, with the same title regardless of its origin.
            queued = store.enqueue_segment(channel=channel, kind=kind, is_panel=panel, title="Evening",
                                           speaker=speaker, duration=30, now=at)
            piece = store.start_segment(queued["id"], at, fill=fill)
            self.assertIsNotNone(piece, channel)
            if category is not None:
                store.record_station_play(piece, category, slot, None, purpose=purpose)
            cases[channel] = wanted
            return piece

        start("main", Air.QUEUE)
        start("station-fill", Air.TIMED, fill=FillSource.STATION)
        start("standby-fill", Air.TIMED, fill=FillSource.STANDBY)
        start("panel", Air.PANEL, SegmentKind.VOICE, panel=True, speaker="guest")
        start("song", Air.SONG, SegmentKind.TRACK)
        start("reserve", Air.SONG, SegmentKind.VOICE, category="reserve")
        start("bulletin", Air.REPORT, category="weather", fill=FillSource.STATION)
        start("opening", Air.OPENING, category="opening")
        start("ad", Air.TIMED, category="ad", slot=0.0)
        start("unscheduled", Air.READING, category="ad")
        start("fallback", Air.SONG, category="signal", purpose=PlayPurpose.FALLBACK)
        start("chapter", Air.READING, category="signal", purpose=PlayPurpose.READING_BREAK)

        # The reading record takes priority over a station label.
        cue = cue_of((book("novel", "page"),), (), None)
        store.record_reading_play(start("book", Air.READING, category="bumper"), cue)
        track = start("book-song", Air.READING, SegmentKind.TRACK)
        store.set_meta("reading_song_segment:book-song", track["id"])
        spot = start("not-a-track", Air.QUEUE)
        store.set_meta("reading_song_segment:not-a-track", spot["id"])
        intro = start("preface", Air.READING)
        store.set_meta("reading_song:preface", f"{intro['id']}:previous:spotify:track:recording")
        other = start("previous", Air.QUEUE)
        store.set_meta("reading_song:previous", f"another:{other['id']}:recording")

        # A standby offer alone is not news. A direct story link remains
        # news even if the role lookup also finds an accepted standby offer.
        for channel, wanted in (("standby", Air.QUEUE), ("desk", Air.NEWS)):
            voice = start(channel, wanted, SegmentKind.VOICE, speaker="relief")
            offer = store.create_standby_offer(channel=channel, primary_host="host", relief_host="relief",
                                               slot_start=int(at), expires_at=at + 60, now=at)
            self.assertTrue(store.resolve_standby_offer(offer["id"], StandbyState.ACCEPTED,
                                                       accepted_segment_id=voice["id"], now=at))
        desk = store.current_segment("desk")
        for title in ("First article", "Second article"):
            store.create_newsroom_item(channel="desk", kind=NewsroomKind.BULLETIN, author="editor",
                                       title=title, body="Report", status=NewsroomStatus.AIRED,
                                       aired_segment_id=desk["id"], now=at)
        self.assertEqual(store.segment_roles([desk["id"]])[desk["id"]], "standby")

        # None means that both readers must refuse the active record.
        start("bad-category", None, category="weather-extra")
        start("bad-kind", None, SegmentKind.TRACK, category="handover")
        start("bad-break", None, category="weather", purpose=PlayPurpose.READING_BREAK)
        start("bad-panel", None, panel=True)
        bad = start("bad-purpose", None, category="signal")
        bad_role = start("bad-role", None)
        bad_end = start("bad-end", None)
        store.record_reading_play(bad_role, cue)
        store.record_reading_play(bad_end, cue)
        store.db.execute("UPDATE station_plays SET purpose='unknown' WHERE segment_id=?", (bad["id"],))
        store.db.execute("UPDATE reading_plays SET role='unknown' WHERE segment_id=?", (bad_role["id"],))
        store.db.execute("UPDATE reading_plays SET end_reason='unknown' WHERE segment_id=?", (bad_end["id"],))
        return cases

    async def test_the_closed_station_reports_the_same_sound_until_its_exact_end(self):
        from test_radio_store_in_ocaml import archive_files, ask_archive
        from air import AirEngine
        from clock_state import elapsed, playing
        from models import LiveConfig
        from radio_fixture import FakeVoice

        at = 1_800_000_000.25
        with tempfile.TemporaryDirectory() as folder:
            home = Path(folder)
            archive = home / "archive"
            requests, expected = [], []
            with archive_files(archive) as (store, _):
                cases = self.seed(store, at)
                source = "".join(f'[[channels]]\nid = "{key}"\nname = "{key}"\n' for key in cases)
                (home / "station.toml").write_text(source, encoding="utf-8")
                air = AirEngine(store, LiveConfig(home), FakeVoice(store.audio_dir), clock=lambda: at)
                try:
                    for channel, wanted in cases.items():
                        piece = store.current_segment(channel)
                        self.assertIsNotNone(piece, channel)
                        if wanted is None:
                            with self.assertRaises((KeyError, ValueError), msg=channel):
                                playing(air, piece)
                            sound = None
                        else:
                            sound = playing(air, piece).air
                            self.assertIs(sound, wanted, channel)
                        # An expired row still marked playing must not even
                        # need its material label to be understood.
                        for when in (piece["ends_at"] - 0.125, piece["ends_at"]):
                            requests.append(["observe", source, channel, when])
                            if elapsed(piece, when):
                                expected.append((Air.NOTHING, None))
                            else:
                                expected.append((sound, piece["id"]))
                finally:
                    await air.shutdown()

            replies = await asyncio.to_thread(ask_archive, archive, requests)
            for request, (sound, segment), reply in zip(requests, expected, replies, strict=True):
                _, _, channel, when = request
                with self.subTest(channel=channel, at=when):
                    if sound is None:
                        self.assertIn("refused", reply)
                        self.assertNotIn("ok", reply)
                    else:
                        self.assertEqual(reply, {"ok": {"channel": channel, "at": when, "air": sound.value,
                                                       "segment": segment, "stage_audio": False, "queue": [],
                                                       "regime": Regime.LIVE.value, "slot": Slot.HOSTLESS.value}})

    async def test_a_different_channels_ledger_cannot_authorize_a_decision(self):
        from test_radio_store_in_ocaml import archive_files, ask_archive

        at = 1_800_000_000.25
        with tempfile.TemporaryDirectory() as folder:
            archive = Path(folder) / "archive"
            with archive_files(archive) as (store, _):
                cases = self.seed(store, at)
                source = "".join(f'[[channels]]\nid = "{key}"\nname = "{key}"\n' for key in cases)
                # Some earlier clients looked up these links only by ID.
                # A native decision must also verify the channel.
                for table, channel in (("station_plays", "opening"), ("reading_plays", "book"),
                                       ("newsroom_items", "desk")):
                    changed = store.db.execute(f"UPDATE {table} SET channel='main' WHERE channel=?", (channel,))
                    self.assertGreater(changed.rowcount, 0)
            requests = [["decide", source, channel, at, ArchiveDecisionTests.devices()]
                        for channel in ("opening", "book", "desk", "song")]
            *errors, valid = await asyncio.to_thread(ask_archive, archive, requests)
            self.assertEqual(len(errors), 3)
            for refusal in errors:
                self.assertEqual(set(refusal), {"refused"})
            self.assertEqual(valid["ok"]["action"], "continue")

    def seed_queues(self, store, at):
        from models import AskState, SegmentKind

        def invite(channel, question):
            store.enqueue_segment(channel=channel, seg_id=question, kind=SegmentKind.VOICE, duration=30,
                                  speaker="host", thread_id=channel, now=at)
            return store.create_panel_ask(ask_segment_id=question, guest="guest", prompt="Why?", now=at)

        def reply(ask, name, ready):
            store.enqueue_segment(channel=ask["channel"], seg_id=name, kind=SegmentKind.VOICE, duration=5,
                                  is_panel=True, speaker="guest", thread_id=ask["thread_id"], now=ready)
            self.assertTrue(store.resolve_panel_ask(ask["id"], AskState.ANSWERED, reply_segment_id=name, now=ready))

        def song(channel, name):
            return store.enqueue_segment(channel=channel, seg_id=name, kind=SegmentKind.TRACK, duration=90, now=at)

        # Two turns on one thread, answered in reverse.
        first = invite("main", "first")
        song("main", "between")
        second = invite("main", "second")
        song("main", "after")
        reply(second, "second-reply", at)
        reply(first, "first-reply", at)
        store.enqueue_segment(channel="main", seg_id="unlinked", kind=SegmentKind.VOICE, duration=5,
                              is_panel=True, speaker="guest", thread_id="main", now=at)

        # The reserved entry goes even before an announced listener request.
        request = seed_request(store, channel="main", listener_name="listener", query_text="Song", now=at)
        store.enqueue_segment(channel="main", seg_id="intro", kind=SegmentKind.VOICE,
                              duration=5, speaker="host", now=at)
        store.attach_listener_request(request["id"], song("main", "requested"))
        store.attach_intro("requested", "intro")
        self.assertIsNotNone(store.start_segment("intro", at))
        store.finish_segment("intro", now=at + 5)
        song("main", "reserved")
        store.reserve_before_panel("main", "first", "reserved")

        # The actual cut is earlier than the recorded duration. The next
        # representable instant after it already belongs behind the song.
        end = at + 10
        for channel, ready in (("exact", end), ("late", math.nextafter(end, math.inf)),
                               ("advanced", end), ("legacy", end), ("legacy-tie", end)):
            ask = invite(channel, f"{channel}-question")
            song(channel, f"{channel}-song")
            self.assertIsNotNone(store.start_segment(ask["ask_segment_id"], at, until=end))
            store.finish_segment(ask["ask_segment_id"], now=end)
            reply(ask, f"{channel}-reply", ready)

        # Playout has moved on even if the clock went backwards. On an old
        # station without a tail, simultaneous starts use admission order.
        for channel, start in (("advanced", at - 2), ("legacy-tie", at)):
            name = f"{channel}-next"
            store.enqueue_segment(channel=channel, seg_id=name, kind=SegmentKind.SPOT, duration=1, now=start)
            self.assertIsNotNone(store.start_segment(name, start))
            store.finish_segment(name, now=start + 1)
        for channel in ("legacy", "legacy-tie"):
            store.db.execute("DELETE FROM meta WHERE key=?", (f"playout_tail:{channel}",))
            store.db.execute("UPDATE segments SET start_seq=0 WHERE channel=?", (channel,))

        # A later start elsewhere must not take the floor from either station.
        live = invite("live", "live-question")
        song("live", "live-song")
        self.assertIsNotNone(store.start_segment("live-question", end + 1))
        reply(live, "live-reply", end + 2)

        # A single timestamp, descending IDs and more than a full desk page.
        batch = [f"batch-{n:03d}" for n in range(101, 0, -1)]
        for name in batch:
            song("batch", name)
        return {
            "main": ["reserved", "requested", "first", "first-reply", "between",
                     "second", "second-reply", "after", "unlinked"],
            "live": ["live-reply", "live-song"],
            "exact": ["exact-reply", "exact-song"],
            "late": ["late-song", "late-reply"],
            "advanced": ["advanced-song", "advanced-reply"],
            "legacy": ["legacy-reply", "legacy-song"],
            "legacy-tie": ["legacy-tie-song", "legacy-tie-reply"],
            "batch": batch,
        }

    async def test_the_archive_keeps_the_whole_playout_order_for_each_channel(self):
        from test_radio_store_in_ocaml import archive_files, ask_archive

        at = 1_800_000_000.25
        with tempfile.TemporaryDirectory() as folder:
            archive = Path(folder) / "archive"
            with archive_files(archive) as (store, _):
                with store.transaction():
                    expected = self.seed_queues(store, at)
                for channel, ids in expected.items():
                    with self.subTest(channel=channel, reader="python"), store.playout_queue(channel) as queue:
                        self.assertEqual([piece["id"] for piece in queue], ids)

            source = "".join(f'[[channels]]\nid = "{key}"\nname = "{key}"\n' for key in expected)
            requests = [["observe", source, channel, at + 15] for channel in expected]
            replies = await asyncio.to_thread(ask_archive, archive, requests)
            for (channel, ids), reply in zip(expected.items(), replies, strict=True):
                with self.subTest(channel=channel, reader="ocaml"):
                    self.assertIn("ok", reply)
                    self.assertEqual(reply["ok"]["channel"], channel)
                    self.assertEqual(reply["ok"]["queue"], ids)


class DeciderProcessTests(unittest.IsolatedAsyncioTestCase):
    SONG = SongQuestion(now=1000, served=0, intro=10, length=180, least=60, day=9000, closing=None, booked=(1100,))
    PLAN = '{"plan":{"ends_at":1100,"clip":null}}'
    LATER = '{"plan":{"ends_at":1150,"clip":null}}'

    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.dir = Path(work.name)

    def program(self, body: str) -> str:
        path = self.dir / f"decide-{len(list(self.dir.iterdir()))}"
        path.write_text(f"#!{sys.executable}\nimport json, os, sys, time\nNAMES = {names_line()!r}\n"
                        f"PLAN = {self.PLAN!r}\nLATER = {self.LATER!r}\n{body}\n")
        path.chmod(0o700)
        return str(path)

    def decider(self, body: str, **options) -> Decider:
        decider = Decider(self.program(body), **options)
        self.addAsyncCleanup(decider.close)
        return decider

    async def settle(self, decider: Decider):
        """The program or the reason there is none, once it has finished starting."""
        async with asyncio.timeout(TIMEOUT):
            while (state := decider.ready()) is Unanswered.STARTING:
                await asyncio.sleep(0.005)
        return state

    ANSWERS = ("print(NAMES, flush=True)\n"
               "for line in sys.stdin:\n"
               "    at, = json.loads(line)['song']['booked']\n"
               "    print(json.dumps({'plan': {'ends_at': at, 'clip': None}}), flush=True)")

    async def test_each_answer_belongs_to_the_question_before_it(self):
        decider = self.decider(self.ANSWERS)
        self.assertIs(decider.ask_song(self.SONG, TIMEOUT), Unanswered.STARTING)
        first = await self.settle(decider)
        later = replace(self.SONG, booked=(1150,))
        self.assertEqual([decider.ask_song(question, TIMEOUT) for question in (self.SONG, later, self.SONG)],
                         [SongEnding(1100, None), SongEnding(1150, None), SongEnding(1100, None)])
        self.assertIs(decider.ready(), first)

    async def test_nothing_else_in_the_station_runs_between_a_question_and_its_answer(self):
        decider = self.decider("print(NAMES, flush=True)\nfor line in sys.stdin:\n    time.sleep(0.05)\n"
                               "    print(PLAN, flush=True)")
        await self.settle(decider)
        ran = []
        asyncio.get_running_loop().call_soon(ran.append, "other work")
        self.assertEqual(decider.ask_song(self.SONG, TIMEOUT), SongEnding(1100, None))
        self.assertEqual(ran, [])
        await asyncio.sleep(0)
        self.assertEqual(ran, ["other work"])

    async def test_a_question_never_waits_for_a_program_that_is_starting(self):
        decider = self.decider("sys.stdin.read()")
        began = time.monotonic()
        for _ in range(20):
            self.assertIs(decider.ask_song(self.SONG, TIMEOUT), Unanswered.STARTING)
        self.assertLess(time.monotonic() - began, TIMEOUT)

    async def test_a_late_answer_is_missing_and_never_answers_the_next_question(self):
        body = ("again = os.path.exists(__file__ + '.once')\nopen(__file__ + '.once', 'w').close()\n"
                "print(NAMES, flush=True)\n"
                "for line in sys.stdin:\n    again or time.sleep(0.3)\n"
                "    print(LATER if again else PLAN, flush=True)")
        decider = self.decider(body)
        first = await self.settle(decider)
        began = time.monotonic()
        self.assertIs(decider.ask_song(self.SONG, 0.1), Unanswered.LATE)
        self.assertGreaterEqual(time.monotonic() - began, 0.1)
        later = replace(self.SONG, booked=(1150,))
        self.assertIs(decider.ask_song(later, 0.1), Unanswered.STARTING)
        self.assertIsNot(await self.settle(decider), first)
        # The first program's earlier ending must never reach the next song.
        await asyncio.sleep(0.3)
        self.assertEqual(decider.ask_song(later, TIMEOUT), SongEnding(1150, None))
        self.assertIsNotNone(first.process.returncode)

    async def test_the_budget_covers_a_reply_that_arrives_in_pieces(self):
        pause = 0.05
        decider = self.decider("print(NAMES, flush=True)\nsys.stdin.readline()\n"
                               "for part in PLAN:\n    print(part, end='', flush=True)\n"
                               f"    time.sleep({pause})\nprint(flush=True)\nsys.stdin.read()")
        await self.settle(decider)
        began = time.monotonic()
        self.assertIs(decider.ask_song(self.SONG, 0.2), Unanswered.LATE)
        self.assertLess(time.monotonic() - began, len(self.PLAN) * pause)

    async def test_an_incomplete_reply_is_missing_and_the_program_starts_again(self):
        for name, body in {
            "exits": "sys.stdin.readline()",
            "exits inside its reply": "sys.stdin.readline()\nsys.stdout.write(PLAN)",
            "never ends its line": "sys.stdin.readline()\nwhile True:\n    sys.stdout.write(NAMES)",
        }.items():
            with self.subTest(name):
                decider = self.decider("print(NAMES, flush=True)\n" + body)
                first = await self.settle(decider)
                self.assertIs(decider.ask_song(self.SONG, TIMEOUT), Unanswered.EXITED)
                self.assertIs(decider.ask_song(self.SONG, TIMEOUT), Unanswered.STARTING)
                self.assertIsNot(await self.settle(decider), first)

    async def test_two_lines_for_one_question_are_not_an_answer(self):
        decider = self.decider("print(NAMES, flush=True)\nfor line in sys.stdin:\n"
                               "    sys.stdout.write(PLAN + '\\n' + LATER + '\\n')\n"
                               "    sys.stdout.flush()")
        await self.settle(decider)
        self.assertIsInstance(decider.ask_song(self.SONG, TIMEOUT), Refusal)

    async def test_a_line_nobody_asked_for_never_answers_the_next_question(self):
        decider = self.decider("print(NAMES, flush=True)\nsys.stdin.readline()\nprint(PLAN, flush=True)\n"
                               "while not os.path.exists(__file__ + '.go'):\n    time.sleep(0.005)\n"
                               "print(LATER, flush=True)\nsys.stdin.read()")
        first = await self.settle(decider)
        self.assertEqual(decider.ask_song(self.SONG, TIMEOUT), SongEnding(1100, None))
        Path(decider.program + ".go").touch()
        await asyncio.to_thread(select.select, [first.link], [], [], TIMEOUT)
        self.assertIs(decider.ask_song(self.SONG, TIMEOUT), Unanswered.EXITED)
        self.assertIsNot(await self.settle(decider), first)

    async def test_a_silent_program_is_replaced_on_demand_after_its_greeting_time(self):
        body = ("again = os.path.exists(__file__ + '.once')\nopen(__file__ + '.once', 'w').close()\n"
                "again and print(NAMES, flush=True)\nfor line in sys.stdin:\n"
                "    print(PLAN, flush=True)")
        decider = self.decider(body, greeting_timeout=1.0)
        self.assertIs(decider.ready(), Unanswered.STARTING)
        async with asyncio.timeout(TIMEOUT):
            while not Path(decider.program + ".once").exists():
                await asyncio.sleep(0.005)
        self.assertIs(await self.settle(decider), Unanswered.EXITED)
        self.assertIs(decider.ask_song(self.SONG, TIMEOUT), Unanswered.STARTING)
        await self.settle(decider)
        self.assertEqual(decider.ask_song(self.SONG, TIMEOUT), SongEnding(1100, None))

    async def test_a_damaged_error_does_not_supply_a_reason_or_consume_the_next_plan(self):
        decider = self.decider("print(NAMES, flush=True)\n"
                               "sys.stdin.readline()\n"
                               "os.write(1, b'{\"error\":\"untrusted \\xff\"}\\n')\n"
                               "sys.stdin.readline()\n"
                               "print(LATER, flush=True)\nsys.stdin.read()")
        first = await self.settle(decider)
        self.assertEqual(decider.ask_song(self.SONG, TIMEOUT), Refusal("the answer is not UTF-8 text"))
        later = replace(self.SONG, booked=(1150,))
        self.assertEqual(decider.ask_song(later, TIMEOUT), SongEnding(1150, None))
        self.assertIs(decider.ready(), first)

    async def test_a_program_that_cannot_serve_is_never_started_again(self):
        # The greeting covers both the question and the answer in field order.
        other = ("greeting = json.loads(NAMES)\ngreeting['names']['plan'].remove('clip')\n"
                 "print(json.dumps(greeting), flush=True)\nsys.stdin.read()")

        def reordered(section):
            greeting = json.loads(names_line())
            greeting["names"][section].reverse()
            return self.program(f"print({json.dumps(greeting)!r}, flush=True)\nsys.stdin.read()")

        for name, program, reason in (
            ("missing", str(self.dir / "missing"), Unanswered.NOT_RUNNABLE),
            ("says nothing", self.program("pass"), Unanswered.NOT_RUNNABLE),
            ("stops inside its names", self.program("sys.stdout.write(NAMES)"), Unanswered.NOT_RUNNABLE),
            ("other names", self.program(other), Unanswered.OTHER_NAMES),
            ("song order", reordered("song"), Unanswered.OTHER_NAMES),
            ("plan order", reordered("plan"), Unanswered.OTHER_NAMES),
        ):
            with self.subTest(name):
                decider = Decider(program)
                self.addAsyncCleanup(decider.close)
                self.assertIs(await self.settle(decider), reason)
                with patch("clock_decider.subprocess.Popen") as launch:
                    self.assertIs(decider.ask_song(self.SONG, TIMEOUT), reason)
                launch.assert_not_called()

    async def test_a_start_that_fails_for_now_is_tried_again(self):
        decider = self.decider(self.ANSWERS)
        with patch("clock_decider.subprocess.Popen", side_effect=OSError(errno.EAGAIN, "busy")) as launch:
            self.assertIs(decider.ask_song(self.SONG, TIMEOUT), Unanswered.EXITED)
            for _ in range(40):
                self.assertIs(decider.ready(), Unanswered.EXITED)
            launch.assert_called_once()
        self.assertIs(decider.ask_song(self.SONG, TIMEOUT), Unanswered.STARTING)
        await self.settle(decider)
        self.assertEqual(decider.ask_song(self.SONG, TIMEOUT), SongEnding(1100, None))

    async def test_a_greeting_alone_does_not_restart_a_program_on_idle_ticks(self):
        for code in (0, 1):
            with self.subTest(code=code):
                decider = self.decider(f"print(NAMES, flush=True)\nsys.exit({code})")
                self.assertIs(decider.ready(), Unanswered.STARTING)
                child = decider._state.child
                self.assertEqual(await asyncio.wait_for(asyncio.to_thread(child.process.wait), TIMEOUT), code)
                with patch.object(decider, "_launch", wraps=decider._launch) as launch:
                    for _ in range(40):
                        self.assertIs(decider.ready(), Unanswered.EXITED)
                    self.assertEqual(child.link.fileno(), -1)
                    launch.assert_not_called()
                    decider.program = self.program(self.ANSWERS)
                    self.assertIs(decider.ask_song(self.SONG, TIMEOUT), Unanswered.STARTING)
                    await self.settle(decider)
                    self.assertEqual(decider.ask_song(self.SONG, TIMEOUT), SongEnding(1100, None))
                    launch.assert_called_once()

    async def test_closing_stops_the_program_and_no_later_question_starts_one(self):
        for starting in (True, False):
            with self.subTest(starting=starting):
                decider = Decider(self.program(self.ANSWERS))
                child = decider.ready() if starting else await self.settle(decider)
                process = decider._state.child.process if starting else child.process
                await asyncio.wait_for(decider.close(), TIMEOUT)
                self.assertIsNotNone(process.returncode)
                self.assertIs(decider.ask_song(self.SONG, TIMEOUT), Unanswered.EXITED)

    @unittest.skipUnless(shutil.which("masc-radio-decide"), "masc-radio-decide is not built")
    async def test_live_playout_owns_the_decider_without_collecting_clock_logs(self):
        from air import AirEngine
        from clock_decider import Greeting
        from models import LiveConfig, PlaybackMode
        from store import RadioStore

        config = self.dir / "station.toml"
        config.write_text(MULTI_CHANNEL_TOML, encoding="utf-8")
        config.chmod(0o600)
        at = _kst_ts(16, 12)
        store = RadioStore(self.dir / "state")
        self.addCleanup(store.close)
        air = AirEngine(store, LiveConfig(self.dir), FakeVoice(store.audio_dir), clock=lambda: at)
        self.addAsyncCleanup(air.shutdown)
        decider = Decider(shutil.which("masc-radio-decide"), greeting_timeout=TIMEOUT)
        air.decider = decider
        previous = store.state_dir / "clock-shadow.jsonl"
        previous.write_bytes(b'{"legacy":true}\n')

        async def prepared():
            self.assertIsInstance(decider._state, Greeting)
            child = decider._state.child
            self.assertIs(await self.settle(decider), child)
            self.assertEqual(decider.ask_song(self.SONG, TIMEOUT), SongEnding(1100, None))
            return child

        store.set_mode(PlaybackMode.OFF, now=at)
        await air.tick(at)
        self.assertIsNone(decider._state)
        store.set_mode(PlaybackMode.LIVE)
        with patch("clock_decider.socket.socketpair", side_effect=OSError(errno.EMFILE, "No descriptors")) as link:
            await air.tick(at)
            await air.tick(at)
            link.assert_called_once()
        self.assertIs(decider.ask_song(self.SONG, TIMEOUT), Unanswered.STARTING)
        first = await prepared()
        first.process.terminate()
        await asyncio.wait_for(asyncio.to_thread(first.process.wait), TIMEOUT)
        await air.tick(at)
        second = await prepared()
        self.assertIsNot(first, second)
        self.assertEqual(first.link.fileno(), -1)
        self.assertEqual(previous.read_bytes(), b'{"legacy":true}\n')
        with patch.object(air.panel_mix, "drain", side_effect=OSError("failed to drain")):
            with self.assertRaises(OSError):
                await asyncio.wait_for(air.shutdown(), TIMEOUT)
        self.assertIsNotNone(second.process.returncode)
        self.assertIs(decider.ask_song(self.SONG, TIMEOUT), Unanswered.EXITED)


@unittest.skipUnless(shutil.which("radio-store-driver"), "radio-store-driver is not built")
class ArchiveDecisionTests(unittest.IsolatedAsyncioTestCase):
    @staticmethod
    def front(segment_id, *, private_question=False, voice_ready=False):
        return dict(id=segment_id, private_question=private_question, voice_ready=voice_ready)

    @staticmethod
    def devices(*, first=None, turn_running=False, recording_request=None, served=None, next_minute=None, outputs=()):
        """Facts supplied by the booth and the material selector before either clock runs."""
        return dict(turn_running=turn_running, recording_request=recording_request, first=first,
                    announced=None, chime=None, ambience=None, answer_by=None, next_minute=next_minute,
                    served=served, timed=None, opening=None, song=None, news=None, report=None, part=None,
                    outputs=sorted(outputs))

    @staticmethod
    def case(at, deadline, bound, *, inputs, slot=Slot.HOSTLESS, served=0, action=Action.SILENCE, start=None, **facts):
        wanted = world(slot=slot, left=int(deadline - at), song=None, **facts)
        return inputs, deadline, {"request": asdict(Request(served, wanted)), "bound": bound.value,
                                  "action": action.value, "start": start}

    @asynccontextmanager
    async def station_copy(self, source, at):
        """Take several readings of the same station before closing its two copies."""
        from air import AirEngine
        from models import LiveConfig
        from radio_fixture import FakeVoice
        from test_radio_store_in_ocaml import archive_files

        home = Path(self.enterContext(tempfile.TemporaryDirectory()))
        archive = home / "archive"
        (home / "station.toml").write_text(source, encoding="utf-8")
        with archive_files(archive) as (store, _):
            air = AirEngine(store, LiveConfig(home), FakeVoice(store.audio_dir), clock=lambda: at)
            try:
                yield archive, air
            finally:
                await air.shutdown()

    def reading(self, air, at, channel="main"):
        from clock_state import world as observe

        station = air.config.station
        before = air.store.db.total_changes
        reading = observe(air, station.channel(channel), station, at, None, None)
        self.assertEqual(air.store.db.total_changes, before)
        return Request(reading.served, reading.world)

    async def decisions(self, archive, requests):
        from test_radio_store_in_ocaml import ask_archive, ClockArchiveInOcaml

        before = ClockArchiveInOcaml.contents(archive)
        replies = await asyncio.to_thread(ask_archive, archive, requests)
        self.assertEqual(ClockArchiveInOcaml.contents(archive), before)
        return replies

    async def compare_observations(self, archive, cases):
        requests = [["decide", source, channel, at, inputs] for source, channel, at, inputs, _ in cases]
        replies = await self.decisions(archive, requests)
        for (_, channel, at, inputs, expected), reply in zip(cases, replies, strict=True):
            with self.subTest(channel=channel, at=at, inputs=inputs):
                if expected is None:
                    self.assertEqual(set(reply), {"refused"})
                else:
                    self.assertIn("ok", reply)
                    self.assertEqual(reply["ok"]["request"], asdict(expected))
        return replies

    def queue_case(self, source, air, channel, at, segment, head):
        from clock_state import _continues

        first = air.store.next_queued(channel)
        self.assertEqual(first["id"], segment)
        self.assertIs(_continues(air, first, at), head is Head.CONTINUES)
        observed = self.reading(air, at, channel)
        self.assertEqual(observed.world.head, head)
        offered = self.front(segment, voice_ready=air._voice_ready(first, observe=True))
        return source, channel, at, self.devices(first=offered), observed

    async def compare(self, source, at, arrange):
        from contextlib import AsyncExitStack, closing
        from air import AirEngine
        from clock_state import taken, world as observe
        from models import LiveConfig
        from radio_fixture import FakeVoice
        from stage import StageDirector
        from store import RadioStore
        from test_radio_store_in_ocaml import archive_files

        with tempfile.TemporaryDirectory() as folder:
            home = Path(folder)
            archive = home / "archive"
            (home / "station.toml").write_text(source, encoding="utf-8")
            with archive_files(archive) as (seed, hub), closing(RadioStore(home / "tick")) as store:
                stage = StageDirector(hub, clock=lambda: at)
                cases = arrange(seed, stage)
                requests = [["decide", source, channel, at, inputs] for channel, (inputs, _, _) in cases.items()]
                # Playout can consume the queue. Keep the archive at the instant before that tick.
                self.assertFalse(seed.db.in_transaction)
                seed.db.backup(store.db)
                air = AirEngine(store, LiveConfig(home), FakeVoice(store.audio_dir),
                                stage_active_fn=stage.has_audio, clock=lambda: at)
                async with AsyncExitStack() as cleanup:
                    cleanup.push_async_callback(air.shutdown)
                    station = air.config.station
                    for channel, (inputs, _, _) in cases.items():
                        if inputs["turn_running"]:
                            booth = await cleanup.enter_async_context(air._host_turn(channel, None))
                            booth.preparing_request = inputs["recording_request"]
                    before = store.db.total_changes
                    readings = {channel: observe(air, station.channel(channel), station, at, None, None)
                                for channel in cases}
                    self.assertEqual(store.db.total_changes, before)
                    await air.tick(at)
                    observed = {}
                    for channel, reading in readings.items():
                        after = air.current_air(station.channel(channel), at, observe=True)
                        choice = taken(air, reading.before, after, at, reading.queued)
                        if reading.world.regime is Regime.OFF:
                            with store.playout_queue(channel) as waiting:
                                self.assertEqual({line["id"] for line in waiting}, reading.queued, channel)
                        observed[channel] = {
                            "request": asdict(Request(reading.served, reading.world)), "bound": reading.bound.value,
                            "action": choice.action.value, "start": after["id"] if choice.started else None,
                        }

            replies = await self.decisions(archive, requests)
            for (channel, (_, deadline, wanted)), reply in zip(cases.items(), replies, strict=True):
                with self.subTest(channel=channel, clock="python"):
                    self.assertEqual(observed[channel], wanted)
                with self.subTest(channel=channel, clock="ocaml"):
                    self.assertEqual(reply, {"ok": {**observed[channel], "deadline": deadline}})

    async def test_live_programmes_at_one_cut(self):
        from models import REQUEST_HOLD_SECONDS, SegmentKind, programme_identity
        from radio_fixture import MULTI_CHANNEL_TOML, _kst_ts

        at = _kst_ts(16, 12) + 0.25
        midnight = _kst_ts(0, 0) + 86400
        hour, cinema_end = _kst_ts(17, 0), _kst_ts(18, 0)
        source = MULTI_CHANNEL_TOML + """
[[channels]]
id = "book"
name = "Reading"
[[channels.shows]]
title = "Chapter"
format = "reading"
start_hour = 16
end_hour = 17
[[channels]]
id = "gap"
name = "Between shows"
[[channels.shows]]
title = "Earlier chapter"
format = "reading"
start_hour = 15
end_hour = 16
"""
        for channel in ("stage", "stopped", "resumed", "fresh", "elapsed", "queue"):
            source += f'[[channels]]\nid = "{channel}"\nname = "{channel}"\n'

        def arrange(store, stage):
            stage.cue("host-a", {"channel": "stage", "mode": "audio", "title": "Scene", "duration": 12,
                                 "apple_music": "112244", "request_id": "opening"})
            # This station gives a stop ten seconds of quiet.
            store.set_meta("stopped_at:stopped", str(at - 9.875))
            store.set_meta("stopped_at:resumed", str(at - 10))

            def request(channel, submitted):
                return seed_request(store, channel=channel, listener_name="listener",
                                                  query_text="A song", now=submitted)["id"]

            expiry = at - REQUEST_HOLD_SECONDS
            request("book", at)
            request("fresh", expiry + 0.125)
            request("elapsed", expiry)
            # A queued answer or an actual recording can keep an older request's turn.
            store.enqueue_segment(channel="main", seg_id="intro", speaker="host-a", kind=SegmentKind.VOICE,
                                  duration=5, now=at - 5)
            self.assertIsNotNone(store.start_segment("intro", at - 5))
            store.finish_segment("intro", now=at)
            song = store.enqueue_segment(channel="main", seg_id="requested", speaker="host-a",
                                         kind=SegmentKind.TRACK, duration=180, now=at)
            store.attach_intro("requested", "intro")
            store.attach_listener_request(request("main", expiry - 1), song)
            store.enqueue_segment(channel="cinema", seg_id="score", speaker="host-b",
                                  kind=SegmentKind.TRACK, duration=180, now=at - 30)
            self.assertIsNotNone(store.start_segment("score", at - 30))
            programme = programme_identity("cinema", "Afternoon Cinema", int(_kst_ts(16, 0)),
                                           int(cinema_end), "host-b", None)
            recording = (programme, request("cinema", expiry - 1))
            store.enqueue_segment(channel="queue", seg_id="single", kind=SegmentKind.TRACK, duration=180, now=at)
            single = self.front("single")
            linked = self.front("requested")
            day = Deadline.DAY_END
            return {
                "main": self.case(at, midnight, day, inputs=self.devices(first=linked), slot=Slot.HOSTED,
                                  head=Head.CONTINUES, listener=True, action=Action.QUEUE, start="requested"),
                "cinema": self.case(at, cinema_end, Deadline.SLOT_END, slot=Slot.HOSTED, turn=True,
                                    inputs=self.devices(turn_running=True, recording_request=recording),
                                    listener=True, air=Air.SONG, action=Action.CONTINUE),
                "book": self.case(at, hour, Deadline.SLOT_END, inputs=self.devices(), slot=Slot.READING),
                "gap": self.case(at, hour, Deadline.SLOT_END, inputs=self.devices(), regime=Regime.HELD),
                "stage": self.case(at, midnight, day, inputs=self.devices(), regime=Regime.HELD),
                "stopped": self.case(at, midnight, day, inputs=self.devices(), regime=Regime.HELD),
                "resumed": self.case(at, midnight, day, inputs=self.devices()),
                "fresh": self.case(at, midnight, day, inputs=self.devices(), listener=True),
                "elapsed": self.case(at, midnight, day, inputs=self.devices()),
                "queue": self.case(at, midnight, day, inputs=self.devices(first=single),
                                   head=Head.READY, action=Action.QUEUE, start="single"),
            }

        await self.compare(source, at, arrange)

    async def test_queue_head_follows_the_last_actual_start_on_its_channel(self):
        from models import SegmentKind
        from radio_fixture import MULTI_CHANNEL_TOML, _kst_ts

        at = _kst_ts(16, 12)
        source = MULTI_CHANNEL_TOML + "".join(
            f'[[channels]]\nid = "{name}"\nname = "{name}"\n' for name in ("legacy", "crossed"))
        async with self.station_copy(source, at) as (archive, air):
            store = air.store

            def heard(channel, name, start):
                store.enqueue_segment(channel=channel, seg_id=name, kind=SegmentKind.VOICE, duration=1, now=start)
                self.assertIsNotNone(store.start_segment(name, start))
                store.finish_segment(name, now=start + 1)

            def song(channel, name, intro):
                line = store.enqueue_segment(channel=channel, seg_id=name, kind=SegmentKind.TRACK,
                                             duration=180, now=at - 30)
                store.attach_intro(line["id"], intro)
                return line

            # The clock went back between starts. The later admission is
            # also first in playout order once the request was announced.
            heard("main", "earlier", at - 2)
            heard("main", "intro", at - 10)
            store.enqueue_segment(channel="main", seg_id="second", kind=SegmentKind.TRACK, duration=60, now=at - 31)
            request = seed_request(store, channel="main", listener_name="listener", query_text="Song", now=at - 32)
            store.attach_listener_request(request["id"], song("main", "announced", "intro"))
            heard("cinema", "film-intro", at - 2)
            heard("cinema", "intervening", at - 10)
            song("cinema", "score", "film-intro")

            # Without a tail, equal timestamps are resolved by admission.
            heard("legacy", "z-older", at - 3)
            heard("legacy", "a-newer", at - 3)
            heard("legacy", "last-admission", at - 20)
            song("legacy", "old-song", "a-newer")
            store.db.execute("DELETE FROM meta WHERE key='playout_tail:legacy'")
            store.db.execute("UPDATE segments SET start_seq=0 WHERE channel='legacy'")

            # Even a matching foreign tail and reference cannot establish
            # that this channel just played the introduction.
            song("crossed", "wrong-channel", "intro")
            store.set_meta("playout_tail:crossed", store.get_meta("playout_tail:main"))
            cases = [
                self.queue_case(source, air, "main", at, "announced", Head.CONTINUES),
                self.queue_case(source, air, "main", at - 11, "announced", Head.READY),
                self.queue_case(source, air, "cinema", at, "score", Head.READY),
                self.queue_case(source, air, "legacy", at, "old-song", Head.CONTINUES),
                self.queue_case(source, air, "crossed", at, "wrong-channel", Head.READY),
            ]
            offered = self.front("announced")
            for wrong in (None, self.front("second"), {**offered, "continues": True}, {**offered, "continues": False}):
                cases.append((source, "main", at, self.devices(first=wrong), None))
        replies = await self.compare_observations(archive, cases)
        chosen = replies[0]["ok"]
        self.assertEqual((chosen["action"], chosen["start"]), (Action.QUEUE.value, "announced"))

    async def test_approved_back_announcement_continues_only_a_finished_song(self):
        from models import Delivery, SegmentKind, SegmentStatus
        from radio_fixture import MULTI_CHANNEL_TOML, _kst_ts
        from script_desk import Verdict

        at = _kst_ts(16, 12)
        cases = []
        async with self.station_copy(MULTI_CHANNEL_TOML, at) as (archive, air):
            store = air.store
            for channel, host, status, head in (("main", "host-a", SegmentStatus.FINISHED, Head.CONTINUES),
                                                ("cinema", "host-b", SegmentStatus.SKIPPED, Head.READY)):
                key = air._programme_key(air.config.station.channel(channel), at)
                song = store.enqueue_segment(channel=channel, kind=SegmentKind.TRACK, title="Hills", speaker=host,
                                             programme_key=key, duration=120, now=at - 10)
                playing = store.start_segment(song["id"], at - 10)
                draft = await air.speak(actor=host, channel=channel, text="We heard {previous_song}.",
                                        consent=True, delivery=Delivery.SCRIPTED)
                event = air.scripts._get(draft["script_id"])["review_event_id"]
                approved = await air.scripts.review("editor", draft["script_id"], draft["revision"], Verdict.APPROVE,
                                                    None, None, event, lambda: None)
                # Observe after the cut and before the clock starts the approved line.
                cut = playing["ends_at"] if status is SegmentStatus.FINISHED else at
                store.finish_segment(song["id"], status, now=cut)
                line = approved["voice_segment_id"]
                self.assertTrue(air.scripts.needs_previous_song(line))
                cases.append(self.queue_case(MULTI_CHANNEL_TOML, air, channel, cut, line, head))
        await self.compare_observations(archive, cases)

    async def test_expired_intro_needs_settlement_only_on_its_channel(self):
        from contextlib import closing
        from models import SegmentKind
        from radio_fixture import MULTI_CHANNEL_TOML, _kst_ts
        from store import RadioStore

        at = _kst_ts(16, 12)
        after = math.nextafter(at, math.inf)
        async with self.station_copy(MULTI_CHANNEL_TOML, at) as (archive, air):
            store = air.store
            for channel in ("main", "cinema"):
                store.enqueue_segment(channel=channel, seg_id=f"fresh-{channel}", kind=SegmentKind.TRACK,
                                      duration=60, now=at)
            # A stale pair behind a fresh head still needs the station's settlement.
            store.enqueue_segment(channel="main", seg_id="intro", kind=SegmentKind.VOICE, duration=2,
                                  now=store.queue_cutoff(at))
            store.enqueue_segment(channel="main", seg_id="attached", kind=SegmentKind.TRACK, duration=90, now=at)
            store.attach_intro("attached", "intro")
            self.assertFalse(store.has_expired_queue(at))
            self.assertTrue(store.has_expired_queue(after))
            with closing(RadioStore(archive.parent / "settlement")) as copy:
                store.db.backup(copy.db)
                with copy.transaction():
                    self.assertCountEqual(copy.expire_old_queue(after), ["intro", "attached"])
            cases = [
                self.queue_case(MULTI_CHANNEL_TOML, air, "main", at, "fresh-main", Head.READY),
                (MULTI_CHANNEL_TOML, "main", after, self.devices(first=self.front("fresh-main")), None),
                self.queue_case(MULTI_CHANNEL_TOML, air, "cinema", after, "fresh-cinema", Head.READY),
            ]
        await self.compare_observations(archive, cases)

    async def test_off_air_stops_playback_and_leaves_the_queue_alone(self):
        from models import PlaybackMode, SegmentKind
        from radio_fixture import _kst_ts

        at, minute, last = _kst_ts(16, 12) + 0.25, _kst_ts(16, 15), int(_kst_ts(15, 15))
        source = """
[station]
timezone = "Asia/Seoul"
timed_minutes = [15]
[[channels]]
id = "main"
name = "Playing"
[[channels]]
id = "waiting"
name = "Waiting"
"""

        def arrange(store, stage):
            store.enqueue_segment(channel="main", seg_id="notice", kind=SegmentKind.SPOT, duration=5, now=last)
            spot = store.start_segment("notice", last)
            self.assertIsNotNone(spot)
            store.record_station_play(spot, "ad", last, None)
            store.finish_segment("notice", now=last + 5)
            store.enqueue_segment(channel="main", seg_id="playing", kind=SegmentKind.TRACK, duration=90, now=at - 1)
            self.assertIsNotNone(store.start_segment("playing", at - 1))
            store.enqueue_segment(channel="waiting", seg_id="next", kind=SegmentKind.TRACK, duration=90, now=at)
            store.set_mode(PlaybackMode.OFF, now=at)
            first = self.front("next")
            return {
                "main": self.case(at, minute, Deadline.TIMED_MINUTE, regime=Regime.OFF, air=Air.SONG,
                                  inputs=self.devices(served=last, next_minute=minute), served=last, action=Action.STOP),
                "waiting": self.case(at, minute, Deadline.TIMED_MINUTE, regime=Regime.OFF, head=Head.READY,
                                     inputs=self.devices(first=first, next_minute=minute)),
            }

        await self.compare(source, at, arrange)

    async def test_exact_fit_and_deadline_ties_select_the_original_offer(self):
        from radio_fixture import MULTI_CHANNEL_TOML, _kst_ts
        from test_radio_store_in_ocaml import archive_files

        at = _kst_ts(16, 12) + 0.25
        boundary = at + 10.5
        minute = int(at) - 12 * 60
        offers = {**self.devices(next_minute=boundary), "answer_by": boundary,
                  "song": {"id": "reserved", "seconds": 10.5},
                  "news": {"id": "wire", "seconds": 10},
                  "report": {"id": "city", "seconds": 10.75}, "ambience": "rain"}
        timed = {"id": "booking", "slot": minute, "paid": True}
        cases = [
            ({}, "song", "reserved", "timed_minute"),
            ({"report": {"id": "local", "seconds": 10.5}}, "report", "local", "timed_minute"),
            ({"song": None}, "news", "wire", "timed_minute"),
            ({"answer_by": at + 9.5}, "ambience", "rain", "answer_window"),
            ({"answer_by": at + 9.5, "ambience": None}, "silence", None, "answer_window"),
            ({"opening": {"id": "welcome", "seconds": 4}}, "opening", "welcome", "timed_minute"),
            ({"timed": timed, "served": minute - 3600}, "timed", "booking", "timed_minute"),
            ({"timed": timed, "served": minute}, "song", "reserved", "timed_minute"),
            ({"announced": "promised", "timed": timed}, "queue", "promised", "timed_minute"),
            ({"chime": "reply"}, "queue", "reply", "timed_minute"),
        ]
        with tempfile.TemporaryDirectory() as folder:
            archive = Path(folder) / "copies"
            with archive_files(archive):
                pass
            requests = [["decide", MULTI_CHANNEL_TOML, "main", at, {**offers, **changes}]
                        for changes, *_ in cases]
            replies = await self.decisions(archive, requests)
            for (changes, action, start, bound), result in zip(cases, replies, strict=True):
                with self.subTest(changes=changes):
                    self.assertIn("ok", result)
                    cut = result["ok"]
                    self.assertEqual((cut["action"], cut["start"], cut["bound"]), (action, start, bound))
                    self.assertEqual(cut["deadline"], changes.get("answer_by", boundary))
            first = replies[0]["ok"]["request"]["world"]
            self.assertEqual((first["left"], first["song"], first["report"]), (10, 10, 11))

    async def invite(self, air, thread, guest, at, *, play=True):
        """Record independent invitations, including a second one before the first answer."""
        from models import SegmentKind

        station = air.config.station
        channel = station.channel("main")
        host = air.effective_host(channel, at, station.tz())[0]
        self.assertTrue(station.panel_allowed(channel, at, guest))
        self.assertNotIn(guest, air.busy_hosts(station, at, channel.id))
        audio, duration = await air.voice.synthesize(host, thread)
        line = air.store.enqueue_segment(channel=channel.id, speaker=host, kind=SegmentKind.VOICE,
                                         audio_file=audio, duration=duration, text=thread, thread_id=thread,
                                         programme_key=air._programme_key(channel, at), now=at)
        ask = air.store.create_panel_ask(ask_segment_id=line["id"], guest=guest, prompt=thread, now=at)
        if play:
            playing = air.store.start_segment(line["id"], at)
            self.assertIsNotNone(playing)
            air.store.finish_segment(line["id"], now=playing["ends_at"])
        return ask

    def panel_case(self, source, air, at, *waiting, queued=None, regime=Regime.LIVE):
        before = air.store.db.total_changes
        self.assertEqual([ask["id"] for ask in air.live_panel_questions("main", at)],
                         [ask["id"] for ask in waiting])
        self.assertIs(air._has_live_question("main", at), bool(waiting))
        observed = self.reading(air, at)
        self.assertIs(observed.world.regime, regime)
        self.assertIs(observed.world.panel, Panel.WAITING if waiting else Panel.NONE)
        first = None
        if queued is not None:
            line = air.store.next_queued("main")
            self.assertEqual(line["id"], queued["ask_segment_id"])
            first = self.front(line["id"], voice_ready=air._voice_ready(line, observe=True))
        self.assertIs(observed.world.head, Head.READY if queued is not None else Head.NONE)
        self.assertEqual(air.store.db.total_changes, before)
        return source, "main", at, self.devices(first=first), observed

    async def test_aired_question_keeps_the_floor_until_the_reply_deadline(self):
        from models import AskState, Delivery, SegmentStatus
        from radio_fixture import MULTI_CHANNEL_TOML, _kst_ts

        cases = []
        async with self.station_copy(MULTI_CHANNEL_TOML, _kst_ts(16, 12)) as (archive, air):
            turn = await air.speak(actor="host-a", channel="main", text="What did you hear?", consent=True,
                                   ask_guest="guest-c", delivery=Delivery.AD_LIB)
            playing = air.store.current_segment("main")
            self.assertEqual(playing["id"], turn["voice_segment"]["id"])
            await air.tick(playing["ends_at"])
            self.assertEqual(air.store.get_segment(playing["id"])["status"], SegmentStatus.FINISHED)
            question = air.store.get_panel_ask(turn["panel_ask"]["ask_id"])
            self.assertEqual(question["state"], AskState.OPEN)
            deadline = playing["started_at"] + air.config.station.panel_ask_timeout_seconds
            # A clock correction cannot undo the recorded start. No tick retires the invitation.
            for at in (playing["started_at"] - 1, math.nextafter(deadline, -math.inf)):
                cases.append(self.panel_case(MULTI_CHANNEL_TOML, air, at, question))
            cases.append(self.panel_case(MULTI_CHANNEL_TOML, air, deadline))
            # Even a correct answer about an aired question is not an input from the booth.
            early = playing["ends_at"]
            self.assertTrue(air.question_live(question, early))
            reported = {**self.devices(), "live_questions": [[question["id"], True]]}
            cases.append((MULTI_CHANNEL_TOML, "main", early, reported, None))
            cases.append((MULTI_CHANNEL_TOML, "main", deadline, reported, None))
        await self.compare_observations(archive, cases)

    async def test_only_aired_questions_hold_the_floor_and_only_while_live(self):
        from models import PlaybackMode
        from radio_fixture import MULTI_CHANNEL_TOML, _kst_ts

        at = _kst_ts(16, 12)
        for mode, second_aired in ((PlaybackMode.LIVE, True), (PlaybackMode.OFF, True), (PlaybackMode.LIVE, False)):
            async with self.station_copy(MULTI_CHANNEL_TOML, at) as (archive, air):
                one = await self.invite(air, "one", "guest-c", at - 20)
                two = await self.invite(air, "two", "guest-c", at - 10, play=second_aired)
                air.store.set_mode(mode, now=at)
                waiting = (one, two) if second_aired else (one,)
                queued = None if second_aired else two
                if mode is PlaybackMode.OFF:
                    waiting = ()
                regime = Regime.OFF if mode is PlaybackMode.OFF else Regime.LIVE
                case = self.panel_case(MULTI_CHANNEL_TOML, air, at, *waiting, queued=queued, regime=regime)
            reply, = await self.compare_observations(archive, [case])
            expected = (Action.SILENCE, None) if second_aired else (Action.QUEUE, two["ask_segment_id"])
            self.assertEqual((reply["ok"]["action"], reply["ok"]["start"]), expected)

    async def test_panel_duty_follows_the_actual_presenter_and_current_programme(self):
        from models import ShiftStatus
        from radio_fixture import _kst_ts

        def schedule(*, title="Studio", host="host-a", panel=("guest-c", "host-b"), cinema="Cinema"):
            return f"""
[station]
timezone = "Asia/Seoul"
[participants]
hosts = ["host-a", "host-b", "cover"]
standby_hosts = ["guest-c"]
panelists = ["guest-c", "host-b"]
[[channels]]
id = "main"
name = "First channel"
[[channels.shows]]
title = "{title}"
start_hour = 15
end_hour = 17
host = "{host}"
panelists = {json.dumps(panel)}
[[channels]]
id = "cinema"
name = "Second channel"
[[channels.shows]]
title = "{cinema}"
start_hour = 16
end_hour = 18
host = "host-b"
"""

        source = schedule()
        change = _kst_ts(16, 0)
        cases = []
        async with self.station_copy(source, change) as (archive, air):
            one = await self.invite(air, "one", "guest-c", change - 20)
            two = await self.invite(air, "two", "host-b", change - 10)
            station = air.config.station
            other = station.channel("cinema")
            show, start, end = other.current_show(change, station.tz())
            air.store.upsert_shift(channel=other.id, slot_start=start, slot_end=end, show_title=show.title,
                                   host=one["guest"], status=ShiftStatus.COMMITTED, now=start - 1)
            self.assertEqual(other.active_host(start, station.tz()), two["guest"])
            self.assertEqual(air.effective_host(other, start, station.tz())[0], one["guest"])
            # The replacement takes the other microphone at the hour. The second
            # invitation still counts even though the first one is no longer live.
            before = start - 0.125
            cases.append(self.panel_case(source, air, before, one, two))
            cases.append(self.panel_case(source, air, start, two))
            for revised, at, waiting in (
                (schedule(panel=("guest-c",)), before, (one,)),
                (schedule(panel=("guest-c",)), start, ()),
                (schedule(panel=("host-b",)), start, (two,)),
                (schedule(panel=()), start, ()),
                (schedule(host="cover"), start, ()),
                (schedule(title="New programme"), start, ()),
                # The booking does not carry over to a different programme at the same hour.
                (schedule(cinema="Concert", panel=("guest-c",)), start, (one,)),
                (schedule(cinema="Concert", panel=("host-b",)), start, ()),
            ):
                air.config.station_path.write_text(revised, encoding="utf-8")
                air.config.reload_strict()
                cases.append(self.panel_case(revised, air, at, *waiting))
        await self.compare_observations(archive, cases)

    @staticmethod
    def request_programme(*, title="Requests", host="host-a", language="ko", review=False, hold=90,
                          credit="Studio", direction="Keep the introduction short"):
        return f"""
[station]
timezone = "Asia/Seoul"
language = "{language}"
request_hold_seconds = {hold}
[participants]
hosts = ["host-a", "host-b"]
standby_hosts = ["cover"]
[[channels]]
id = "main"
name = "Listener radio"
[[channels.shows]]
title = "{title}"
host = "{host}"
credit = "{credit}"
direction = "{direction}"
start_hour = 16
end_hour = 18
review_panel_sources = {str(review).lower()}
"""

    async def request_draft(self, air, host, at, *, channel="main"):
        from models import Delivery, TrackSource

        # Only the draft can hold the floor. Its original listener request is already too old.
        expired = at - air.config.station.request_hold_seconds
        song = air.store.upsert_track(track_id="ABCDEFGHIJK", source=TrackSource.YOUTUBE,
                                      artist="Sky", title="Hills", seconds=140, now=expired - 2)
        request = seed_request(air.store, channel=channel, listener_name="listener", query_text="Hills",
                                                 track_id=song["id"], now=expired - 1)
        draft = await air.speak(actor=host, channel=channel, text="Here is {song}.", consent=True,
                                request_id=request["id"], track_id=song["id"], delivery=Delivery.SCRIPTED)
        self.assertFalse(air.store.has_pending_listener_request(channel, since=expired))
        self.assertTrue(air.store.has_pending_listener_request(channel))
        return air.scripts._get(draft["script_id"])

    async def test_a_request_sent_back_to_the_host_keeps_only_its_original_hold(self):
        from radio_fixture import _kst_ts
        from script_desk import State, Verdict

        source, at = self.request_programme(), _kst_ts(16, 12)
        cases = []
        async with self.station_copy(source, at) as (archive, air):
            draft = await self.request_draft(air, "host-a", at)
            returned = at + 20
            air.clock = lambda: returned
            await air.scripts.review("editor", draft["script_id"], 1, Verdict.REVISE, "Name the artist first.",
                                     None, draft["review_event_id"], lambda: None)
            # Keep the archive between the editor's decision and the author's resubmission.
            row = air.scripts._get(draft["script_id"])
            self.assertEqual((row["state"], row["decision"], row["revision"]), (State.CHANGES, Verdict.REVISE, 1))
            end = at + air.config.station.request_hold_seconds
            for when, held in ((returned, True), (math.nextafter(end, -math.inf), True), (end, False)):
                observed = self.reading(air, when)
                self.assertIs(observed.world.listener, held)
                cases.append((source, "main", when, self.devices(), observed))
        await self.compare_observations(archive, cases)

    async def test_only_a_reply_still_queued_on_the_request_channel_extends_the_hold(self):
        from models import RequestStatus, SegmentKind, SegmentStatus
        from radio_fixture import MULTI_CHANNEL_TOML, _kst_ts

        source = MULTI_CHANNEL_TOML + "".join(
            f'[[channels]]\nid = "{name}"\nname = "{name}"\n' for name in ("other", "playing", "finished"))
        at = _kst_ts(16, 12)
        cases = []
        async with self.station_copy(source, at) as (archive, air):
            store = air.store
            old = at - air.config.station.request_hold_seconds - 1
            # Cinema has another ready reply of its own. Only the linked ID counts.
            audio, seconds = await air.voice.synthesize("host-b", "For the listener")
            store.enqueue_segment(channel="cinema", kind=SegmentKind.VOICE, speaker="host-b",
                                  text="For the listener", audio_file=audio, duration=seconds, now=at)
            for channel, reply_channel, status, held, sound in (
                ("main", "main", SegmentStatus.QUEUED, True, Air.NOTHING),
                ("cinema", "other", SegmentStatus.QUEUED, False, Air.NOTHING),
                ("playing", "playing", SegmentStatus.PLAYING, False, Air.QUEUE),
                ("finished", "finished", SegmentStatus.FINISHED, False, Air.NOTHING),
            ):
                request = seed_request(store, channel=channel, listener_name="listener",
                                                     query_text="A dedication", now=old)
                audio, seconds = await air.voice.synthesize("host-a", "For the listener")
                reply = store.enqueue_segment(channel=reply_channel, kind=SegmentKind.VOICE, speaker="host-a",
                                              text="For the listener", audio_file=audio, duration=seconds, now=old + 1)
                if status is not SegmentStatus.QUEUED:
                    start = at - seconds if status is SegmentStatus.FINISHED else at - 1
                    self.assertIsNotNone(store.start_segment(reply["id"], start))
                    if status is SegmentStatus.FINISHED:
                        store.finish_segment(reply["id"], now=at)
                # Save the reference after any starts, so every request is still
                # pending. An already settled request would hide a bad queue check.
                self.assertTrue(store.update_listener_request(request["id"], status=RequestStatus.PENDING,
                                                              reply_segment_id=reply["id"], now=at))
                self.assertEqual(store.get_segment(reply["id"])["status"], status)
                self.assertTrue(store.has_pending_request(channel, reply["id"]))
                observed = self.reading(air, at, channel)
                self.assertIs(observed.world.listener, held, channel)
                self.assertIs(observed.world.air, sound, channel)
                queued = store.next_queued(channel)
                first = None
                if queued is not None:
                    self.assertIs(observed.world.head, Head.READY)
                    self.assertTrue(air._voice_ready(queued, observe=True))
                    first = self.front(queued["id"], voice_ready=True)
                cases.append((source, channel, at, self.devices(first=first), observed))
        await self.compare_observations(archive, cases)

    async def test_approved_pairs_archived_before_listener_links_were_saved_at_admission(self):
        from models import RequestStatus, SegmentKind, SegmentStatus
        from radio_fixture import MULTI_CHANNEL_TOML, _kst_ts
        from script_desk import Verdict

        source = MULTI_CHANNEL_TOML + '[[channels]]\nid = "other"\nname = "Other"\n'
        at = _kst_ts(16, 12)
        cases = []
        async with self.station_copy(source, at) as (archive, air):
            store, station = air.store, air.config.station
            hold = station.request_hold_seconds
            for channel, host, song_channel, reserved in (
                ("main", "host-a", "main", True), ("cinema", "host-b", "other", False),
            ):
                # Keep the introduction queued on the original channel in both cases.
                current = store.enqueue_segment(channel=channel, kind=SegmentKind.TRACK, speaker=host,
                                                programme_key=air._programme_key(station.channel(channel), at),
                                                duration=hold + 2, now=at - 1)
                self.assertIsNotNone(store.start_segment(current["id"], at - 1))
                draft = await self.request_draft(air, host, at, channel=channel)
                approved = await air.scripts.review("editor", draft["script_id"], 1, Verdict.APPROVE, None,
                                                    None, draft["review_event_id"], lambda: None)
                voice, song = approved["voice_segment_id"], approved["track_segment_id"]
                request, = store.list_listener_requests(channel=channel)
                self.assertEqual((request["status"], request["reply_segment_id"]), (RequestStatus.PENDING, song))
                self.assertEqual([row["id"] for row in store.queued_segments(channel)], [voice, song])

                # Earlier archives first linked the listener when the song started.
                # Only the script can identify the queued answer in that interval.
                store.db.execute("UPDATE listener_requests SET reply_segment_id=NULL WHERE id=?", (request["id"],))
                if song_channel != channel:
                    store.db.execute("UPDATE segments SET channel=? WHERE id=?", (song_channel, song))
                stored = store.get_segment(song)
                self.assertEqual((stored["channel"], stored["status"]), (song_channel, SegmentStatus.QUEUED))
                self.assertFalse(store.has_pending_listener_request(channel, since=at - hold))
                end = at + hold
                for when, held in ((math.nextafter(end, -math.inf), reserved), (end, False)):
                    case = self.queue_case(source, air, channel, when, voice, Head.READY)
                    self.assertIs(case[-1].world.listener, held, channel)
                    cases.append(case)
        await self.compare_observations(archive, cases)

    async def test_revising_a_listener_script_does_not_restart_its_hold(self):
        from models import binding_id
        from radio_fixture import _kst_ts
        from script_desk import Verdict

        # The slot start is inclusive. The end of the first submission's hold is exclusive.
        at = _kst_ts(16, 0)
        original = self.request_programme()
        cases = []
        async with self.station_copy(original, at) as (archive, air):
            draft = await self.request_draft(air, "host-a", at)
            script = draft["script_id"]
            air.clock = lambda: at + 20
            await air.scripts.review("editor", script, 1, Verdict.REVISE, "Name the artist first.", None,
                                     draft["review_event_id"], lambda: None)
            air.scripts.revise("host-a", script, 1, "Sky plays Hills for our listener.", True, None)
            row = air.scripts._get(script)
            self.assertEqual((row["revision"], row["submitted_at"]), (2, at + 20))
            end = draft["submitted_at"] + air.config.station.request_hold_seconds
            now = row["submitted_at"]
            back = binding_id("script", "host-a")
            other = binding_id("script", "host-b")
            both = {"script_review", back}
            for source, when, outputs, current, held in (
                (original, now, set(), True, True),
                (original, now, both, True, True),
                (original, now, {back}, False, False),
                (original, now, {"script_review"}, False, False),
                (original, now, {"script_review", other}, False, False),
                (self.request_programme(title="Concert"), now, both, False, False),
                (self.request_programme(host="host-b"), now, both, False, False),
                (self.request_programme(language="en"), now, both, False, False),
                (self.request_programme(credit="Guest studio"), now, both, False, False),
                # The private direction is outside the programme shown to listeners.
                (self.request_programme(direction="Mention the recording"), now, both, True, True),
                (self.request_programme(review=True), now, both, False, False),
                (self.request_programme(hold=20), now, both, True, False),
                (original, math.nextafter(end, -math.inf), both, True, True),
                (original, end, both, True, False),
            ):
                air.config.station_path.write_text(source, encoding="utf-8")
                air.config.reload_strict()
                air.wired_outputs = outputs
                self.assertIs(air.scripts._current(row, when), current)
                observed = self.reading(air, when)
                self.assertIs(observed.world.listener, held)
                cases.append((source, "main", when, self.devices(outputs=air.wired_outputs), observed))
            # Even a correct answer for the exact revision is not an equipment fact.
            for supplied in ([], [[script, 2, True]], [[script, 2, False]], [[script, 1, True]]):
                inputs = {**self.devices(outputs=both), "current_scripts": supplied}
                cases.append((original, "main", now, inputs, None))
        await self.compare_observations(archive, cases)

    async def tick_with_report(self, seed, at, report, outputs, held):
        """Try the same ready report on a private copy. A tick can withdraw a stale draft."""
        from contextlib import closing
        from air import AirEngine
        from clock_state import taken, world as observe
        from radio_fixture import FakeVoice
        from station_breaks import Rotation, StationBreaks, StationClip
        from store import RadioStore
        from traffic import read_plan

        with tempfile.TemporaryDirectory() as folder, closing(RadioStore(Path(folder))) as store:
            self.assertFalse(seed.store.db.in_transaction)
            seed.store.db.backup(store.db)
            air = AirEngine(store, seed.config, FakeVoice(store.audio_dir), clock=lambda: at, wired_outputs=outputs)
            try:
                plan = Path(folder) / "traffic.json"
                plan.write_text(json.dumps(dict(version=1, source="seoul_topis", channels=["main"], interval_minutes=5)))
                plan.chmod(0o600)
                air.traffic.home, air.traffic.plan = plan.parent, read_plan(plan.parent)
                audio, duration = report.filename, report.duration
                shutil.copy2(seed.store.audio_dir / audio, store.audio_dir / audio)
                air.traffic.latest = report
                # No fallback notice or music is scheduled at this cut.
                air.breaks = StationBreaks(store.audio_dir, [
                    StationClip("Notice", "Later", "notice.mp3", 5, None, Rotation(start=at + 60)),
                    StationClip("Song", "Later", "song.mp3", 60, 2, Rotation("original", start=at + 60)),
                ])
                station = air.config.station
                ch = station.channel("main")
                inputs = {**self.devices(outputs=air.wired_outputs), "report": {"id": audio, "seconds": duration}}
                before = store.db.total_changes
                reading = observe(air, ch, station, at, None, None)
                self.assertEqual(store.db.total_changes, before)
                self.assertEqual((reading.world.listener, reading.world.report), (held, duration))
                await air.tick(at)
                after = air.current_air(ch, at, observe=True)
                choice = taken(air, reading.before, after, at, reading.queued)
                started = after["audio_file"] if choice.started else None
                self.assertEqual((choice.action, started), (Action.SILENCE, None) if held else (Action.REPORT, audio))
                return inputs, {"request": asdict(Request(reading.served, reading.world)), "bound": reading.bound.value,
                                "deadline": ch.current_show(at, station.tz())[2], "action": choice.action.value,
                                "start": started}
            finally:
                await air.shutdown()

    async def test_a_cover_needs_review_and_their_own_return_to_hold_a_report(self):
        from models import binding_id
        from radio_fixture import _kst_ts
        from station_breaks import Rotation, StationClip

        source, at = self.request_programme(), _kst_ts(16, 12)
        back = binding_id("script", "cover")
        scheduled = binding_id("script", "host-a")
        ports = {"script_review", scheduled, back}
        requests, expected = [], []
        async with self.station_copy(source, at) as (archive, air):
            station = air.config.station
            show, start, end = station.channel("main").current_show(at, station.tz())
            shift = air.store.upsert_shift(channel="main", slot_start=start, slot_end=end, show_title=show.title,
                                           host="cover", now=at - 1)
            self.assertIsNotNone(shift["programme_booking_id"])
            row = await self.request_draft(air, "cover", at)
            self.assertTrue(air.scripts._current(row, at))
            audio, duration = await air.voice.synthesize("station", "Roads")
            report = StationClip("Roads", "Roads", audio, duration, None, Rotation("traffic", start=at, end=at + 60))
            for outputs, held in ((ports, True), (ports - {scheduled}, True),
                                  (ports - {back}, False), (ports - {"script_review"}, False)):
                inputs, outcome = await self.tick_with_report(air, at, report, outputs, held)
                requests.append(["decide", source, "main", at, inputs])
                expected.append({"ok": outcome})
        replies = await self.decisions(archive, requests)
        for request, actual, wanted in zip(requests, replies, expected, strict=True):
            with self.subTest(outputs=request[-1]["outputs"]):
                self.assertEqual(actual, wanted)

    async def test_rebooking_the_same_presenter_does_not_restore_the_old_script(self):
        from radio_fixture import _kst_ts

        source, at = self.request_programme(), _kst_ts(16, 12)
        async with self.station_copy(source, at) as (archive, air):
            station = air.config.station
            show, start, end = station.channel("main").current_show(at, station.tz())

            def book(host, when):
                return air.store.upsert_shift(channel="main", slot_start=start, slot_end=end, show_title=show.title,
                                              host=host, now=when)["programme_booking_id"]

            first = book("cover", at - 1)
            row = await self.request_draft(air, "cover", at)
            self.assertTrue(air.scripts._current(row, at))
            book("host-b", at + 1)
            self.assertNotEqual(book("cover", at + 2), first)
            self.assertFalse(air.scripts._current(row, at + 2))
            observed = self.reading(air, at + 2)
            self.assertFalse(observed.world.listener)
        await self.compare_observations(archive, [(source, "main", at + 2, self.devices(), observed)])

    async def test_an_approved_request_without_audio_remains_reserved_but_permits_fill(self):
        from radio_fixture import _kst_ts
        from script_desk import Verdict

        source, at = self.request_programme(), _kst_ts(16, 12)
        async with self.station_copy(source, at) as (archive, air):
            draft = await self.request_draft(air, "host-a", at)
            with patch.object(air.voice, "synthesize", return_value=(None, 0.0)):
                approved = await air.scripts.review("editor", draft["script_id"], 1, Verdict.APPROVE, None,
                                                    None, draft["review_event_id"], lambda: None)
            self.assertTrue(approved["awaiting_recording"])
            self.assertTrue(air.scripts.has_reserved_request("main", at))
            self.assertFalse(air.scripts.has_reserved_request("main", at, for_fill=True))
            observed = self.reading(air, at)
            self.assertFalse(observed.world.listener)
        await self.compare_observations(archive, [(source, "main", at, self.devices(), observed)])

    async def test_incomplete_or_contradictory_inputs_never_become_an_empty_station(self):
        from models import SegmentKind
        from radio_fixture import MULTI_CHANNEL_TOML, _kst_ts

        at = _kst_ts(16, 12)
        async with self.station_copy(MULTI_CHANNEL_TOML, at) as (archive, air):
            store = air.store
            store.enqueue_segment(channel="cinema", seg_id="other", kind=SegmentKind.TRACK, duration=5, now=at)
            audio, duration = await air.voice.synthesize("host-a", "Why?")
            programme = air._programme_key(air.config.station.channel("main"), at)
            line = store.enqueue_segment(channel="main", seg_id="ask", kind=SegmentKind.VOICE, speaker="host-a",
                                         programme_key=programme, thread_id="local", text="Why?", audio_file=audio,
                                         duration=duration, now=at)
            question = store.create_panel_ask(ask_segment_id="ask", guest="guest-c", prompt="Why?", now=at)
            live = air.question_live(question, at)
            ready = air._voice_ready(line, observe=True)
            self.assertFalse(live)
            self.assertTrue(ready)
            observed = self.reading(air, at)
            self.assertEqual((observed.world.panel, observed.world.head), (Panel.NONE, Head.READY))
        # Holding this same recording privately removes the offer to start it.
        # In neither case has the guest heard the question.
        private = Request(observed.served, replace(observed.world, head=Head.NONE))
        head = self.front(line["id"], private_question=True, voice_ready=ready)
        facts = self.devices(first=head)
        invalid = [{k: v for k, v in facts.items() if k != missing} for missing in facts]
        invalid += [{**facts, **bad} for bad in (
            {"stage_audio": False}, {"live_questions": []}, {"live_questions": [[question["id"], live]]},
            {"live_questions": [[question["id"], True]]},
            {"outputs": None}, {"outputs": "script_review"}, {"outputs": [""]}, {"outputs": [False]},
            {"outputs": ["script_review", "script_review"]}, {"first": {**head, "id": "other"}},
            {"first": {**head, "id": "missing"}}, {"first": {**head, "continues": "false"}},
            {"timed": {"id": "unpaid", "slot": -1, "paid": False}}, {"served": -1},
            {"report": {"id": "silence", "seconds": 0}}, {"recording_request": ["one"]},
            {"opening": {"id": "", "seconds": 4}}, {"answer_by": -1},
        )]
        cases = [(MULTI_CHANNEL_TOML, "main", at, fields, None) for fields in invalid]
        cases.append((MULTI_CHANNEL_TOML, "main", at, facts, private))
        released = {**facts, "first": {**head, "private_question": False}}
        cases.append((MULTI_CHANNEL_TOML, "main", at, released, observed))
        await self.compare_observations(archive, cases)


if __name__ == "__main__":
    unittest.main()
