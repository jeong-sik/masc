"""Compare the clock's inputs with what the station actually plays and persists."""

import asyncio
import math
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
from radio_fixture import FakeVoice, MULTI_CHANNEL_TOML, _kst_ts
from air import AirEngine
from clock_model import Action, Air, Head, Panel, Regime, Slot
from clock_state import observe_queue, station_air, taken, whole, world
from models import (
    AskState, ControlCommand, FillSource, LiveConfig, PlayPurpose, ReplyDecision,
    SegmentKind, SegmentStatus, TrackSource,
)
from store import RadioStore
from voice import DialogueChime


class WholeSecondsTests(unittest.TestCase):
    def test_a_length_ends_by_the_deadline_exactly_when_it_does_on_air(self):
        for length, until in ((22.5, 22.8), (22.8, 22.8), (22.9, 22.8), (23, 22.8), (22, 22.8), (0.4, 0.5), (3, -1)):
            with self.subTest(length=length, until=until):
                left = max(0, math.floor(until))
                self.assertEqual(whole(length, until) <= left, length <= until)


class ClockTransitionTests(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name)
        config = self.home / "station.toml"
        config.write_text(MULTI_CHANNEL_TOML)
        config.chmod(0o600)
        self.now = _kst_ts(16, 12)
        self.store = RadioStore(self.home / "state")
        self.addCleanup(self.store.close)
        self.air = AirEngine(self.store, LiveConfig(self.home), FakeVoice(self.store.audio_dir),
                             clock=lambda: self.now)
        self.addAsyncCleanup(self.air.shutdown)

    def observe(self, channel="main", *, ended=None):
        station = self.air.config.station
        return world(self.air, station.channel(channel), station, self.now, ended, None)

    def track(self):
        return self.store.upsert_track(track_id="ABCDEFGHIJK", source=TrackSource.YOUTUBE,
                                       artist="하늘", title="먼 바다", seconds=221)

    def queue_song(self):
        track = self.track()
        return self.store.enqueue_segment(kind=SegmentKind.TRACK, speaker="host-a",
                                          track_id=track["id"], duration=track["seconds"], now=self.now)

    def test_observation_keeps_queue_order_and_membership_in_the_same_read(self):
        writer = RadioStore(self.home / "state")
        self.addCleanup(writer.close)
        old = writer.enqueue_segment(kind=SegmentKind.VOICE, duration=5, now=self.now)
        order = self.store._ordered_queue
        added = []

        def insert_before_second_read(*args, **kwargs):
            added.append(writer.enqueue_segment(kind=SegmentKind.VOICE, duration=5, now=self.now))
            return order(*args, **kwargs)

        with (patch.object(self.store, "_ordered_queue", side_effect=insert_before_second_read),
              observe_queue(self.store, "main") as (ids, items)):
            self.assertEqual(ids, {old["id"]})
            self.assertEqual([row["id"] for row in items], [old["id"]])
        new, = added
        with self.store.transaction():
            with observe_queue(self.store, "main") as (ids, items):
                self.assertEqual(ids, {old["id"], new["id"]})
                self.assertEqual(next(items)["id"], old["id"])
            self.assertTrue(self.store.db.in_transaction)
        self.assertFalse(self.store.db.in_transaction)

    async def test_playout_reaches_the_song_beyond_a_full_page_of_stale_lines(self):
        stale = set()
        for age in range(1, 101):
            line = self.store.enqueue_segment(kind=SegmentKind.VOICE, text="old", duration=5,
                                              speaker="host-b", programme_key="prior", now=self.now - age)
            stale.add(line["id"])
        song = self.queue_song()
        self.assertEqual({row["id"] for row in self.store.queued_segments(limit=100)}, stale)
        before = self.store.db.total_changes
        reading = self.observe()
        self.assertEqual(self.store.db.total_changes, before)
        self.assertEqual(reading.queued, stale | {song["id"]})
        self.assertIs(reading.world.head, Head.READY)

        await self.air.tick()
        current = self.store.current_segment()
        self.assertEqual(current["id"], song["id"])
        self.assertEqual({self.store.get_segment(sid)["status"] for sid in stale}, {SegmentStatus.CANCELLED})
        choice = taken(self.air, reading.before, current, self.now, reading.queued)
        self.assertEqual((choice.action, choice.started.air), (Action.QUEUE, Air.SONG))

    async def test_cancelling_playout_keeps_the_committed_presenter_line_for_the_next_tick(self):
        entered = asyncio.Event()

        async def pending(channel, station, now):
            entered.set()
            await asyncio.Future()

        with patch.object(self.air, "_tick_channel", pending):
            async with asyncio.TaskGroup() as tasks:
                turn = tasks.create_task(self.air.speak(
                    actor="host-a", channel="main", text="오늘 첫 곡 전에 한마디 할게요.", consent=True,
                ))
                await asyncio.wait_for(entered.wait(), timeout=5)
                line = self.store.next_queued("main")
                turn.cancel()
                with self.assertRaises(asyncio.CancelledError):
                    await turn

        reading = self.observe()
        state = reading.world
        self.assertIsNone(reading.before)
        self.assertEqual(reading.queued, {line["id"]})
        self.assertEqual((state.regime, state.slot, state.head, state.air, state.panel),
                         (Regime.LIVE, Slot.HOSTED, Head.READY, Air.NOTHING, Panel.NONE))
        await self.air.tick()
        current = self.store.current_segment()
        self.assertEqual((current["id"], current["kind"]), (line["id"], SegmentKind.VOICE))
        self.assertIsNone(self.store.next_queued("main"))
        self.assertIs(taken(self.air, reading.before, current, self.now, reading.queued).action, Action.QUEUE)

    async def test_interrupted_start_rolls_back_the_song_but_keeps_its_finished_introduction(self):
        track = self.track()
        turn = await self.air.speak(actor="host-a", channel="main", text="이어서 {song}.", consent=True,
                                    track_id=track["id"])
        intro = self.store.current_segment()
        song_id = turn["track_segment"]["id"]
        self.assertEqual(intro["id"], turn["voice_segment"]["id"])
        self.assertEqual(self.store.intro_of(song_id), intro["id"])
        self.now = intro["ends_at"]
        start = self.air.scripts.start_item
        failure = LookupError("interrupted before commit")

        def interrupt(segment, now, *, until):
            started = start(segment, now, until=until)
            self.assertEqual(started["id"], song_id)
            self.assertEqual(self.store.current_segment()["id"], song_id)
            raise failure

        with patch.object(self.air.scripts, "start_item", interrupt), self.assertRaises(LookupError) as caught:
            await self.air.tick()
        self.assertIs(caught.exception, failure)
        self.assertFalse(self.store.db.in_transaction)
        self.assertEqual(self.store.get_segment(intro["id"])["status"], SegmentStatus.FINISHED)
        self.assertIsNone(self.store.current_segment())
        queued = self.store.next_queued("main")
        self.assertEqual((queued["id"], queued["started_at"]), (song_id, None))

        reading = self.observe(ended=intro)
        self.assertEqual((reading.world.head, reading.world.air), (Head.CONTINUES, Air.NOTHING))
        await self.air.tick()
        current = self.store.current_segment()
        self.assertEqual((current["id"], current["track_id"]), (song_id, track["id"]))
        self.assertIs(taken(self.air, reading.before, current, self.now, reading.queued).action, Action.QUEUE)

    async def test_failure_after_commit_does_not_restart_the_song(self):
        idle = self.observe()
        await self.air.tick()
        self.assertIsNone(self.store.current_segment())
        self.assertIs(taken(self.air, idle.before, None, self.now, idle.queued).action, Action.SILENCE)
        self.now += 1
        song = self.queue_song()
        failure = LookupError("interrupted after commit")
        with patch.object(self.air, "_queued_start", side_effect=failure), self.assertRaises(LookupError) as caught:
            await self.air.tick()
        self.assertIs(caught.exception, failure)
        self.assertFalse(self.store.db.in_transaction)
        started = self.store.current_segment()
        self.assertEqual((started["id"], started["started_at"]), (song["id"], self.now))
        self.now += 1
        reading = self.observe()
        self.assertIs(reading.world.air, Air.SONG)
        await self.air.tick()
        current = self.store.current_segment()
        self.assertEqual((current["id"], current["started_at"], current["ends_at"]),
                         (song["id"], started["started_at"], started["ends_at"]))
        self.assertIsNone(self.store.next_queued("main"))
        self.assertIs(taken(self.air, reading.before, current, self.now, reading.queued).action, Action.CONTINUE)

    async def test_question_waits_past_the_chime_until_the_guest_answers(self):
        cue = self.air.dialogue_chime = DialogueChime(b"station-id", 3.0)
        turn = await self.air.speak(actor="host-a", channel="main", text="그날은 어땠나요?",
                                    consent=True, ask_guest="guest-c")
        ask_id = turn["panel_ask"]["ask_id"]
        question = self.store.current_segment()
        self.assertEqual(question["id"], turn["voice_segment"]["id"])
        self.now = question["ends_at"]
        await self.air.tick()
        chime = self.store.current_segment()
        self.assertEqual((chime["id"], chime["kind"]), (cue.segment_id(question["id"]), SegmentKind.SPOT))
        self.now = chime["ends_at"]
        await self.air.tick()
        waiting = self.observe(ended=chime)
        self.assertIsNone(waiting.before)
        self.assertEqual((waiting.world.panel, waiting.world.air), (Panel.WAITING, Air.NOTHING))
        self.assertEqual(self.store.count_open_panel_asks("main"), 1)
        self.assertEqual(self.store.get_panel_ask(ask_id)["state"], AskState.OPEN)
        self.assertIs(taken(self.air, chime, waiting.before, self.now, waiting.queued).action, Action.SILENCE)

        admitted = []
        answer = await self.air.panel_reply(
            actor="guest-c", ask_id=ask_id, decision=ReplyDecision.ACCEPT, consent=True,
            text="비가 많이 온 날이었어요.", mark_effect=lambda: admitted.append(self.observe()),
        )
        ready, = admitted
        self.assertIs(ready.world.panel, Panel.ANSWER_READY)
        current = self.store.current_segment()
        self.assertEqual(current["id"], answer["segment"]["id"])
        ask = self.store.get_panel_ask(ask_id)
        self.assertEqual((ask["state"], ask["reply_segment_id"]), (AskState.ANSWERED, current["id"]))
        self.assertEqual(self.store.count_open_panel_asks("main"), 0)
        self.assertIn(current["id"], ready.queued)
        choice = taken(self.air, ready.before, current, self.now, ready.queued)
        self.assertEqual((choice.action, choice.started.air), (Action.PANEL, Air.PANEL))

    async def test_stop_cuts_the_line_and_holds_only_that_channel_until_the_deadline(self):
        await self.air.speak(actor="host-a", channel="main", text="이 말은 끝까지 못 갑니다.", consent=True)
        await self.air.speak(actor="host-b", channel="cinema", text="영화 소식입니다.", consent=True)
        line = self.store.current_segment()
        other = self.store.current_segment("cinema")
        song = self.queue_song()
        stopped = await self.air.control(actor=None, command=ControlCommand.STOP, channel="main")
        self.assertEqual(stopped["stopped"], line["id"])
        self.assertEqual(self.store.get_segment(line["id"])["status"], SegmentStatus.SKIPPED)
        self.assertEqual(self.store.get_segment(song["id"])["status"], SegmentStatus.CANCELLED)
        self.assertEqual(self.store.stopped_at("main"), self.now)
        self.assertIs(taken(self.air, line, self.store.current_segment(), self.now, frozenset()).action, Action.STOP)

        release = self.now + self.air.config.station.idle_spot_delay_seconds
        self.now += 1
        await self.air.tick()
        self.assertIsNone(self.store.current_segment())
        self.assertIs(self.observe().world.regime, Regime.HELD)
        self.assertEqual(self.store.current_segment("cinema")["id"], other["id"])
        self.assertIs(self.observe("cinema").world.regime, Regime.LIVE)
        self.now = release
        self.assertIs(self.observe().world.regime, Regime.LIVE)

    def station_start(self, kind, fill, category, slot=None, purpose=PlayPurpose.TRANSITION):
        # The same title gives no clue to the source or purpose of the recording.
        queued = self.store.enqueue_segment(kind=kind, duration=5, title="Station", speaker="station", now=self.now)
        started = self.store.start_segment(queued["id"], self.now, fill=fill)
        if category is not None:
            self.store.record_station_play(started, category, slot, None, purpose=purpose)
        return self.store.current_segment()

    def test_source_slot_and_purpose_distinguish_identically_named_recordings(self):
        normal = PlayPurpose.TRANSITION
        station = FillSource.STATION
        for kind, fill, category, slot, purpose, action, material in (
                (SegmentKind.SPOT, None, None, None, normal, Action.QUEUE, Air.QUEUE),
                (SegmentKind.SPOT, FillSource.STANDBY, None, None, normal, Action.TIMED, Air.TIMED),
                (SegmentKind.SPOT, station, None, None, normal, Action.TIMED, Air.TIMED),
                (SegmentKind.SPOT, station, "ad", 0.0, normal, Action.TIMED, Air.TIMED),
                (SegmentKind.SPOT, station, "ad", None, normal, Action.READ, Air.READING),
                (SegmentKind.SPOT, station, "campaign", None, normal, Action.READ, Air.READING),
                (SegmentKind.SPOT, station, "signal", None, normal, Action.SONG, Air.SONG),
                (SegmentKind.SPOT, station, "signal", None, PlayPurpose.READING_BREAK, Action.READ, Air.READING),
                (SegmentKind.SPOT, station, "handover", None, normal, Action.TIMED, Air.TIMED),
                (SegmentKind.VOICE, None, "reserve", None, normal, Action.SONG, Air.SONG)):
            with self.subTest(fill=fill, category=category, slot=slot, purpose=purpose):
                current = self.station_start(kind, fill, category, slot, purpose)
                choice = taken(self.air, None, current, self.now, frozenset())
                self.assertEqual((choice.action, choice.started.air, choice.started.station),
                                 (action, material, category))
                self.now = current["ends_at"]
                self.store.finish_segment(current["id"], now=self.now)

    def test_invalid_station_material_is_rejected(self):
        with self.assertRaises(ValueError):
            station_air(SegmentKind.SPOT, "weather", None, PlayPurpose.READING_BREAK)
        with self.assertRaises(ValueError):
            station_air(SegmentKind.TRACK, "handover", None, PlayPurpose.TRANSITION)
        with self.assertRaises(KeyError):
            station_air(SegmentKind.SPOT, "missing", None, PlayPurpose.TRANSITION)

    def test_action_and_material_use_the_same_station_play_even_if_the_record_changes(self):
        current = self.station_start(SegmentKind.SPOT, FillSource.STATION, "weather")
        read = self.store.station_play

        def read_then_change(segment_id):
            play = read(segment_id)
            self.store.db.execute("UPDATE station_plays SET category='bumper' WHERE segment_id=?", (segment_id,))
            return play

        with patch.object(self.store, "station_play", read_then_change):
            first = taken(self.air, None, current, self.now, frozenset())
        self.assertEqual((first.action, first.started.air, first.started.station),
                         (Action.REPORT, Air.REPORT, "weather"))
        second = taken(self.air, None, current, self.now, frozenset())
        self.assertEqual((second.action, second.started.air, second.started.station),
                         (Action.TIMED, Air.TIMED, "bumper"))


if __name__ == "__main__":
    unittest.main()
