"""The broadcast clock's observations, decision protocol and child process."""

import asyncio
import errno
import math
from pathlib import Path
import select
import shutil
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "radio"))
from clock_decider import Decider
from clock_model import (Action, Air, Head, Occurrence, Panel, Refusal, Regime, Request, Slot, SongEnding, SongQuestion,
                         Unanswered, World, answer, names_line, same_names, song_ending)


TIMEOUT = 5


def world(**changes) -> World:
    values = dict(regime=Regime.LIVE, occurrence=None, slot=Slot.HOSTED, head=Head.NONE, turn=False,
                  panel=Panel.NONE, air=Air.NOTHING, left=600, opening=None, song=180, news=None, report=None,
                  part=None, ambience=False, listener=False)
    values.update(changes)
    return World(**values)


class ClockModelTests(unittest.TestCase):
    def test_a_request_writes_every_key_once(self):
        line = Request(4, world(occurrence=Occurrence(5, True))).line()
        self.assertEqual(line, '{"served":4,"world":{"regime":"live","occurrence":{"slot":5,"paid":true},'
                               '"slot":"hosted","head":"none","turn":false,"panel":"none","air":"nothing",'
                               '"left":600,"opening":null,"song":180,"news":null,"report":null,"part":null,'
                               '"ambience":false,"listener":false}}')

    def test_negative_seconds_are_not_a_world(self):
        for changes in ({"left": -1}, {"song": -1}, {"occurrence": None, "part": -3}):
            with self.subTest(changes=changes), self.assertRaises(ValueError):
                world(**changes)
        with self.assertRaises(ValueError):
            Request(-1, world())

    def test_an_answer_is_an_action_or_a_refusal(self):
        self.assertIs(answer('{"action":"song"}'), Action.SONG)
        self.assertEqual(answer('{"error":"request has no served"}'), Refusal("request has no served"))
        for line in ('{"action":"report","action":"song"}', '{"action":"dance"}', '{"action":"song","error":"x"}', "[]", "song", ""):
            with self.subTest(line=line):
                self.assertIsInstance(answer(line), Refusal)

    def test_the_end_of_a_song_is_two_instants_or_a_refusal(self):
        self.assertEqual(SongQuestion(1000, 0, 10, 180, 60, 9000, None, (1100,)).line(),
                         '{"song":{"now":1000,"served":0,"intro":10,"length":180,"least":60,"day":9000,'
                         '"closing":null,"booked":[1100]}}')
        self.assertEqual(song_ending('{"plan":{"ends_at":1100,"clip":null}}'), SongEnding(1100, None))
        self.assertEqual(song_ending('{"plan":{"ends_at":1050,"clip":1050}}'), SongEnding(1050, 1050))
        for line in ('{"plan":{"ends_at":1100}}', '{"plan":{"ends_at":true,"clip":null}}', '{"plan":{"ends_at":1.5,"clip":null}}',
                     '{"plan":{"ends_at":1,"clip":null,"at":2}}', '{"action":"song"}', '{"error":"song has no now"}'):
            with self.subTest(line=line):
                self.assertIsInstance(song_ending(line), Refusal)

    def test_the_names_line_is_read_whole(self):
        self.assertTrue(same_names(names_line()))
        self.assertFalse(same_names(names_line().replace('"listener"', '"listeners"')))
        self.assertFalse(same_names("not json"))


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
        request = store.add_listener_request(channel="main", listener_name="listener", query_text="Song", now=at)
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
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.dir = Path(work.name)

    def program(self, body: str) -> str:
        path = self.dir / f"decide-{len(list(self.dir.iterdir()))}"
        path.write_text(f"#!{sys.executable}\nimport json, os, sys, time\nNAMES = {names_line()!r}\n{body}\n")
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
               "    print('{\"action\":\"song\"}', flush=True)")

    BY_STATE = ("print(NAMES, flush=True)\n"
                "for line in sys.stdin:\n"
                "    action = 'song' if json.loads(line)['served'] == 0 else 'silence'\n"
                "    print(json.dumps({'action':action}), flush=True)")

    async def test_each_answer_belongs_to_the_question_before_it(self):
        decider = self.decider(self.BY_STATE)
        self.assertIs(decider.ask(Request(0, world()), TIMEOUT), Unanswered.STARTING)
        first = await self.settle(decider)
        self.assertEqual([decider.ask(Request(served, world()), TIMEOUT) for served in (0, 1, 0)],
                         [Action.SONG, Action.SILENCE, Action.SONG])
        self.assertIs(decider.ready(), first)

    async def test_nothing_else_in_the_station_runs_between_a_question_and_its_answer(self):
        decider = self.decider("print(NAMES, flush=True)\nfor line in sys.stdin:\n    time.sleep(0.05)\n"
                               "    print('{\"action\":\"song\"}', flush=True)")
        await self.settle(decider)
        ran = []
        asyncio.get_running_loop().call_soon(ran.append, "other work")
        self.assertIs(decider.ask(Request(0, world()), TIMEOUT), Action.SONG)
        self.assertEqual(ran, [])
        await asyncio.sleep(0)
        self.assertEqual(ran, ["other work"])

    async def test_a_question_never_waits_for_a_program_that_is_starting(self):
        decider = self.decider("sys.stdin.read()")
        began = time.monotonic()
        for _ in range(20):
            self.assertIs(decider.ask(Request(0, world()), TIMEOUT), Unanswered.STARTING)
        self.assertLess(time.monotonic() - began, TIMEOUT)

    async def test_a_late_answer_is_missing_and_never_answers_the_next_question(self):
        body = ("again = os.path.exists(__file__ + '.once')\nopen(__file__ + '.once', 'w').close()\n"
                "print(NAMES, flush=True)\n"
                "for line in sys.stdin:\n    again or time.sleep(0.3)\n"
                "    print(json.dumps({'action': 'silence' if again else 'song'}), flush=True)")
        decider = self.decider(body)
        first = await self.settle(decider)
        began = time.monotonic()
        self.assertIs(decider.ask(Request(0, world()), 0.1), Unanswered.LATE)
        self.assertGreaterEqual(time.monotonic() - began, 0.1)
        self.assertIs(decider.ask(Request(0, world()), 0.1), Unanswered.STARTING)
        self.assertIsNot(await self.settle(decider), first)
        # The first program's `song` would arrive here if its pipe were still in use.
        await asyncio.sleep(0.3)
        self.assertIs(decider.ask(Request(0, world()), TIMEOUT), Action.SILENCE)
        self.assertIsNotNone(first.process.returncode)

    async def test_the_budget_covers_a_reply_that_arrives_in_pieces(self):
        decider = self.decider("print(NAMES, flush=True)\nsys.stdin.readline()\n"
                               "for part in '{\"action\":\"song\"}':\n    print(part, end='', flush=True)\n"
                               "    time.sleep(0.05)\nprint(flush=True)\nsys.stdin.read()")
        await self.settle(decider)
        began = time.monotonic()
        self.assertIs(decider.ask(Request(0, world()), 0.2), Unanswered.LATE)
        # The 17 pieces alone take 0.85 seconds.
        self.assertLess(time.monotonic() - began, 0.85)

    async def test_an_incomplete_reply_is_missing_and_the_program_starts_again(self):
        for name, body in {
            "exits": "sys.stdin.readline()",
            "exits inside its reply": "sys.stdin.readline()\nsys.stdout.write('{\"action\":\"song\"}')",
            "never ends its line": "sys.stdin.readline()\nwhile True:\n    sys.stdout.write(NAMES)",
        }.items():
            with self.subTest(name):
                decider = self.decider("print(NAMES, flush=True)\n" + body)
                first = await self.settle(decider)
                self.assertIs(decider.ask(Request(0, world()), TIMEOUT), Unanswered.EXITED)
                self.assertIs(decider.ask(Request(0, world()), TIMEOUT), Unanswered.STARTING)
                self.assertIsNot(await self.settle(decider), first)

    async def test_two_lines_for_one_question_are_not_an_answer(self):
        decider = self.decider("print(NAMES, flush=True)\nfor line in sys.stdin:\n"
                               "    sys.stdout.write('{\"action\":\"song\"}\\n{\"action\":\"queue\"}\\n')\n"
                               "    sys.stdout.flush()")
        await self.settle(decider)
        self.assertIsInstance(decider.ask(Request(0, world()), TIMEOUT), Refusal)

    async def test_a_line_nobody_asked_for_never_answers_the_next_question(self):
        say = "print('{\"action\":\"%s\"}', flush=True)\n"
        decider = self.decider("print(NAMES, flush=True)\nsys.stdin.readline()\n" + say % "song"
                               + "while not os.path.exists(__file__ + '.go'):\n    time.sleep(0.005)\n"
                               + say % "queue" + "sys.stdin.read()")
        first = await self.settle(decider)
        self.assertIs(decider.ask(Request(0, world()), TIMEOUT), Action.SONG)
        Path(decider.program + ".go").touch()
        await asyncio.to_thread(select.select, [first.link], [], [], TIMEOUT)
        self.assertIs(decider.ask(Request(0, world()), TIMEOUT), Unanswered.EXITED)
        self.assertIsNot(await self.settle(decider), first)

    async def test_a_silent_program_is_replaced_after_its_greeting_time(self):
        body = ("again = os.path.exists(__file__ + '.once')\nopen(__file__ + '.once', 'w').close()\n"
                "again and print(NAMES, flush=True)\nfor line in sys.stdin:\n"
                "    print('{\"action\":\"song\"}', flush=True)")
        decider = self.decider(body, greeting_timeout=1.0)
        self.assertIs(decider.ready(), Unanswered.STARTING)
        async with asyncio.timeout(TIMEOUT):
            while not Path(decider.program + ".once").exists():
                await asyncio.sleep(0.005)
        await self.settle(decider)
        self.assertIs(decider.ask(Request(0, world()), TIMEOUT), Action.SONG)

    async def test_a_program_that_cannot_serve_is_never_started_again(self):
        other = "print(NAMES.replace('listener', 'listeners'), flush=True)\nsys.stdin.read()"
        for name, program, reason in (
            ("missing", str(self.dir / "missing"), Unanswered.NOT_RUNNABLE),
            ("says nothing", self.program("pass"), Unanswered.NOT_RUNNABLE),
            ("stops inside its names", self.program("sys.stdout.write(NAMES)"), Unanswered.NOT_RUNNABLE),
            ("other names", self.program(other), Unanswered.OTHER_NAMES),
        ):
            with self.subTest(name):
                decider = Decider(program)
                self.addAsyncCleanup(decider.close)
                self.assertIs(await self.settle(decider), reason)
                with patch("clock_decider.subprocess.Popen") as launch:
                    self.assertIs(decider.ask(Request(0, world()), TIMEOUT), reason)
                launch.assert_not_called()

    async def test_a_start_that_fails_for_now_is_tried_again(self):
        decider = self.decider(self.ANSWERS)
        with patch("clock_decider.subprocess.Popen", side_effect=OSError(errno.EAGAIN, "busy")):
            self.assertIs(decider.ask(Request(0, world()), TIMEOUT), Unanswered.STARTING)
        await self.settle(decider)
        self.assertIs(decider.ask(Request(0, world()), TIMEOUT), Action.SONG)

    async def test_closing_stops_the_program_and_no_later_question_starts_one(self):
        for starting in (True, False):
            with self.subTest(starting=starting):
                decider = Decider(self.program(self.ANSWERS))
                child = decider.ready() if starting else await self.settle(decider)
                process = decider._state.child.process if starting else child.process
                await asyncio.wait_for(decider.close(), TIMEOUT)
                self.assertIsNotNone(process.returncode)
                self.assertIs(decider.ask(Request(0, world()), TIMEOUT), Unanswered.EXITED)


if __name__ == "__main__":
    unittest.main()
