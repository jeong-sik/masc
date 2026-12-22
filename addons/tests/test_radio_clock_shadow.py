"""Stage 1 of RFC #60381: the clock records the model's choice beside its own and airs as before."""

import asyncio
from dataclasses import replace
import errno
import io
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import AsyncMock, patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
from test_radio_addon import FakeVoice, MULTI_CHANNEL_TOML, _kst_ts
from air import AirEngine
from clock_decider import Decider
from clock_model import Action, Air, Deadline, Head, Occurrence, Request, Unanswered, names_line
from clock_shadow import LOG_NAME, ClockShadow
from clock_state import playing, station_air, taken, world
from models import ControlCommand, FillSource, LiveConfig, PlayPurpose, SegmentKind, TrackSource
from store import RadioStore


class MaterialTests(unittest.TestCase):
    def test_the_slot_and_purpose_distinguish_a_reading_break(self):
        normal = PlayPurpose.TRANSITION
        self.assertIs(station_air(SegmentKind.SPOT, "ad", 0.0, normal), Air.TIMED)
        self.assertIs(station_air(SegmentKind.SPOT, "ad", None, normal), Air.READING)
        self.assertIs(station_air(SegmentKind.SPOT, "campaign", None, normal), Air.READING)
        self.assertIs(station_air(SegmentKind.SPOT, "signal", None, normal), Air.SONG)
        self.assertIs(station_air(SegmentKind.SPOT, "signal", None, PlayPurpose.READING_BREAK), Air.READING)
        self.assertIs(station_air(SegmentKind.SPOT, "weather", None, normal), Air.REPORT)
        self.assertIs(station_air(SegmentKind.SPOT, "handover", None, normal), Air.TIMED)
        with self.assertRaises(ValueError):
            station_air(SegmentKind.SPOT, "weather", None, PlayPurpose.READING_BREAK)
        self.assertIs(station_air(SegmentKind.VOICE, "reserve", None, normal), Air.SONG)
        with self.assertRaises(ValueError):
            station_air(SegmentKind.TRACK, "handover", None, normal)
        with self.assertRaises(KeyError):
            station_air(SegmentKind.SPOT, "missing", None, normal)


class ClockShadowTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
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
        self.asked = self.home / "asked.jsonl"
        program = self.home / "decide"
        # Answers `queue` to every state and keeps each request line.
        program.write_text(f"#!{sys.executable}\nimport sys\nprint({names_line()!r}, flush=True)\n"
                           f"with open({str(self.asked)!r}, 'a') as out:\n"
                           "    for line in sys.stdin:\n"
                           "        out.write(line); out.flush()\n"
                           "        print('{\"action\":\"queue\"}', flush=True)\n")
        program.chmod(0o700)
        self.air.shadow = ClockShadow(Decider(str(program)), self.home / "state")
        await self.air.shadow.decider.start()

    async def lines(self, channel="main"):
        await self.air.shadow.settled()
        path = self.home / "state" / LOG_NAME
        rows = [json.loads(line) for line in path.read_text().splitlines()] if path.exists() else []
        return [row for row in rows if row["channel"] == channel]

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
              self.store.observe_queue("main") as (ids, items)):
            self.assertEqual(ids, {old["id"]})
            self.assertEqual([row["id"] for row in items], [old["id"]])
        new, = added
        with self.store.transaction():
            with self.store.observe_queue("main") as (ids, items):
                self.assertEqual(ids, {old["id"], new["id"]})
                self.assertEqual(next(items)["id"], old["id"])
            self.assertTrue(self.store.db.in_transaction)
        self.assertFalse(self.store.db.in_transaction)

    async def test_decision_and_observed_start_find_the_playable_head_after_a_stale_page(self):
        track = self.store.upsert_track(track_id="ABCDEFGHIJK", source=TrackSource.YOUTUBE,
                                        artist="하늘", title="먼 바다", seconds=221)
        station = self.air.config.station
        channel = next(ch for ch in station.channels if ch.id == "main")
        for i in range(100):
            self.store.enqueue_segment(channel=channel.id, kind=SegmentKind.VOICE, text="old", duration=5,
                                       speaker="host-b", programme_key="prior", now=self.now - i)
        song = self.store.enqueue_segment(channel=channel.id, kind=SegmentKind.TRACK, speaker="host-a",
                                          track_id=track["id"], duration=221, now=self.now)
        before = self.store.db.total_changes
        reading = world(self.air, channel, station, self.now, None, None)
        self.assertEqual(self.store.db.total_changes, before)
        self.assertIs(reading.world.head, Head.READY)
        await self.air.tick()
        self.assertEqual(self.store.current_segment(channel.id)["id"], song["id"])
        event = (await self.lines())[-1]
        self.assertEqual((event["started"]["air"], event["python"]), ("song", "queue"))

    async def test_a_presenter_line_is_recorded_with_the_model_choice_and_the_state(self):
        await self.air.speak(actor="host-a", channel="main", text="오늘 첫 곡 전에 한마디 할게요.", consent=True)
        await self.air.tick()
        started = self.store.current_segment("main")
        self.assertEqual(started["kind"], SegmentKind.VOICE)
        first = (await self.lines())[0]
        self.assertEqual((first["python"], first["model"]), ("queue", "queue"))
        self.assertEqual(first["started"]["id"], started["id"])
        state = first["world"]
        self.assertEqual((state["regime"], state["slot"], state["head"], state["air"], state["panel"]),
                         ("live", "hosted", "ready", "nothing", "none"))
        sent = json.loads(self.asked.read_bytes().splitlines()[0])
        self.assertEqual(sent, {"served": first["served"], "world": first["world"]})

    async def test_an_interrupted_tick_reaps_its_answer_and_keeps_the_original_failure(self):
        shadow = self.air.shadow
        entered, retired = asyncio.Event(), asyncio.Event()

        async def pending(request, timeout):
            entered.set()
            try:
                await asyncio.Future()
            finally:
                retired.set()

        async def interrupted(channel, station, now):
            shadow.before(self.air, channel, station, now, None)
            await entered.wait()
            raise LookupError("no playout")

        with (patch.object(shadow.decider, "ask", pending),
              patch.object(self.air, "_tick_channel", interrupted)):
            with self.assertRaisesRegex(LookupError, "no playout"):
                await self.air.tick()
            await shadow.settled()
        self.assertTrue(retired.is_set())
        gap, = await self.lines()
        self.assertEqual((gap["state_error"], gap["step"]), ("LookupError", "tick"))
        self.now += 1
        await self.air.tick()
        self.assertIn("model", (await self.lines())[-1])

    async def queue_after_silence(self):
        await self.air.tick()
        await self.air.shadow.settled()
        self.assertIsNone(self.store.current_segment("main"))
        self.now += 1
        track = self.store.upsert_track(track_id="ABCDEFGHIJK", source=TrackSource.YOUTUBE,
                                        artist="하늘", title="먼 바다", seconds=221)
        song = self.store.enqueue_segment(channel="main", kind=SegmentKind.TRACK, speaker="host-a",
                                          track_id=track["id"], duration=221, now=self.now)
        return song

    async def test_partial_clock_start_is_not_reported_as_a_tool_between_ticks(self):
        song = await self.queue_after_silence()
        with patch.object(self.air, "_queued_start", side_effect=LookupError("after start")):
            with self.assertRaisesRegex(LookupError, "after start"):
                await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["id"], song["id"])
        self.now += 1
        await self.air.tick()
        rows = await self.lines()
        self.assertTrue(any(row.get("state_error") == "LookupError" for row in rows))
        self.assertFalse(any("between_ticks" in row for row in rows))
        self.assertEqual(rows[-1]["python"], "continue")

    async def test_failed_end_observation_cannot_leave_a_stale_baseline(self):
        shadow = self.air.shadow
        await self.queue_after_silence()
        seen = shadow._see

        def fail_at_end(channel, segment):
            if channel == "main" and segment is not None:
                raise LookupError("cannot observe the end")
            seen(channel, segment)

        with patch.object(shadow, "_see", fail_at_end):
            await self.air.tick()
        self.assertIsNotNone(self.store.current_segment("main"))
        self.now += 1
        await self.air.tick()
        rows = await self.lines()
        self.assertTrue(any(row.get("step") == "record" for row in rows))
        self.assertFalse(any("between_ticks" in row for row in rows))

    async def test_cancelling_a_tick_does_not_publish_an_unobserved_choice(self):
        shadow = self.air.shadow
        entered = asyncio.Event()

        async def pending(channel, station, now):
            shadow.before(self.air, channel, station, now, None)
            entered.set()
            await asyncio.Future()

        with patch.object(self.air, "_tick_channel", pending):
            tick = asyncio.create_task(self.air.tick())
            await entered.wait()
            tick.cancel()
            with self.assertRaises(asyncio.CancelledError):
                await tick
        gap, = await self.lines()
        self.assertEqual((gap["state_error"], gap["step"]), ("CancelledError", "tick"))
        self.assertNotIn("model", gap)

    async def test_record_failure_retires_the_outstanding_decision(self):
        shadow = self.air.shadow
        station = self.air.config.station
        channel = next(ch for ch in station.channels if ch.id == "main")
        entered, retired = asyncio.Event(), asyncio.Event()

        async def pending(request, timeout):
            entered.set()
            try:
                await asyncio.Future()
            finally:
                retired.set()

        with patch.object(shadow.decider, "ask", pending):
            shadow.before(self.air, channel, station, self.now, None)
            await entered.wait()
            with patch("clock_shadow.taken", side_effect=ValueError("lost start")):
                shadow.after(self.air, channel.id, self.now)
            await shadow.settled()
        self.assertTrue(retired.is_set())
        fault, = await self.lines()
        self.assertEqual((fault["state_error"], fault["step"]), ("ValueError", "record"))

    async def test_cancelling_a_waiter_keeps_the_observation(self):
        shadow = self.air.shadow
        station = self.air.config.station
        channel = next(ch for ch in station.channels if ch.id == "main")
        entered, release = asyncio.Event(), asyncio.Event()

        async def delayed(request, timeout):
            entered.set()
            await release.wait()
            return Action.QUEUE

        with patch.object(shadow.decider, "ask", delayed):
            shadow.before(self.air, channel, station, self.now, None)
            shadow.after(self.air, channel.id, self.now)
            await entered.wait()
            waiter = asyncio.create_task(shadow.settled())
            try:
                await asyncio.sleep(0)
                waiter.cancel()
                with self.assertRaises(asyncio.CancelledError):
                    await waiter
            finally:
                release.set()
        record, = await self.lines()
        self.assertEqual(record["model"], "queue")

    async def test_one_channel_records_the_cut_between_two_reversed_replies(self):
        shadow = self.air.shadow
        st = self.air.config.station
        ch = next(ch for ch in st.channels if ch.id == "main")
        first, second, release = asyncio.Event(), asyncio.Event(), asyncio.Event()

        async def reversed_answers(request, timeout):
            if not first.is_set():
                first.set()
                await release.wait()
                return Action.QUEUE
            second.set()
            return Action.SILENCE

        segment = self.store.enqueue_segment(kind=SegmentKind.VOICE, duration=30, now=self.now)
        with patch.object(shadow.decider, "ask", reversed_answers):
            try:
                shadow.before(self.air, ch, st, self.now, None)
                self.store.start_segment(segment["id"], self.now)
                shadow.after(self.air, ch.id, self.now)
                await first.wait()
                self.store.finish_segment(segment["id"], now=self.now + 1)
                shadow.between(self.air, ch.id, self.now + 1)
                shadow.before(self.air, ch, st, self.now + 2, None)
                shadow.after(self.air, ch.id, self.now + 2)
                await second.wait()
                shadow._error(self.now + 3, "main", "read", ValueError("gap"))
                shadow._error(self.now + 3, "cinema", "read", OSError("remote channel"))
                # An unresolved main answer must not delay the other station.
                other = [json.loads(line) for line in shadow.path.read_text().splitlines()]
                self.assertTrue(any(row.get("state_error") == "OSError" for row in other))
            finally:
                release.set()
        rows = await self.lines()
        self.assertEqual([row["at"] for row in rows], [self.now + i for i in range(4)])
        self.assertEqual(rows[0]["model"], "queue")
        self.assertEqual(rows[1]["between_ticks"]["was"], segment["id"])
        self.assertEqual(rows[2]["model"], "silence")
        self.assertEqual(rows[3]["state_error"], "ValueError")

    async def test_a_pair_is_recorded_once_until_it_changes(self):
        await self.air.speak(actor="host-a", channel="main", text="잠깐 이야기하고 갈게요.", consent=True)
        # Compression depends on receiving the same answer. Keep the
        # playout, start observation, and log writer real, and supply an
        # invariant reply even if the host is slower than a radio tick.
        with patch.object(self.air.shadow.decider, "ask", new_callable=AsyncMock,
                          return_value=Action.QUEUE):
            await self.air.tick()
            for _ in range(3):
                self.now += 1
                await self.air.tick()
        self.assertEqual([(row["python"], row["model"]) for row in (await self.lines())],
                         [("queue", "queue"), ("continue", "queue")])

    async def test_a_missed_deadline_and_recovery_are_distinct_pairs(self):
        shadow = self.air.shadow
        station = self.air.config.station
        channel = next(ch for ch in station.channels if ch.id == "main")
        replies = [Action.QUEUE, Unanswered.LATE, Unanswered.LATE, Unanswered.STARTING, Action.QUEUE]
        with patch.object(shadow.decider, "ask", new_callable=AsyncMock, side_effect=replies):
            for _ in replies:
                shadow.before(self.air, channel, station, self.now, None)
                shadow.after(self.air, channel.id, self.now)
        self.assertEqual([row["model"] for row in (await self.lines())],
                         ["queue", {"unanswered": "late"}, {"unanswered": "starting"}, "queue"])

    async def test_timed_agreement_keeps_each_occurrence_and_start(self):
        shadow = self.air.shadow
        station = self.air.config.station
        channel = next(ch for ch in station.channels if ch.id == "main")
        reading = world(self.air, channel, station, self.now, None, None)
        with patch.object(shadow.decider, "ask", new_callable=AsyncMock, return_value=Action.TIMED):
            for slot, paid, item, label in (
                    (10, True, "a", "ad"), (10, True, "a", "ad"),
                    (10, True, "b", "bumper"), (10, False, "b", "bumper"),
                    (20, False, "b", "bumper"), (20, False, "c", "bumper")):
                state = replace(reading.world, occurrence=Occurrence(slot, paid))
                with patch("clock_shadow.world", return_value=replace(reading, world=state)):
                    shadow.before(self.air, channel, station, self.now, None)
                current = {"id": item, "kind": SegmentKind.SPOT, "title": "station", "channel": channel.id,
                           "ends_at": self.now + 10, "is_panel": False}
                start = (label, slot if label == "ad" else None, PlayPurpose.TRANSITION)
                with (patch.object(self.store, "current_segment", return_value=current),
                      patch.object(self.store, "station_play", return_value=start)):
                    shadow.after(self.air, channel.id, self.now)
                await shadow.settled()
                self.now += 1
        rows = await self.lines()
        self.assertEqual([(r["world"]["occurrence"]["slot"], r["world"]["occurrence"]["paid"],
                           r["started"]["id"], r["started"]["station"]) for r in rows],
                         [(10, True, "a", "ad"), (10, True, "b", "bumper"), (10, False, "b", "bumper"),
                          (20, False, "b", "bumper"), (20, False, "c", "bumper")])

    def test_the_store_distinguishes_a_station_fill_from_an_ordinary_spot(self):
        for index, (fill, file, expected) in enumerate((
                (None, "custom.mp3", Air.QUEUE),
                (FillSource.STANDBY, "spot-1.mp3", Air.TIMED),
                (FillSource.STATION, "spot-2.mp3", Air.TIMED))):
            with self.subTest(fill=fill):
                sid = f"spot-{index}"
                at = self.now + 10 * index
                self.store.enqueue_segment(seg_id=sid, kind=SegmentKind.SPOT, duration=5,
                                           speaker="station", audio_file=file, now=at)
                self.store.start_segment(sid, at, fill=fill)
                segment = self.store.current_segment()
                try:
                    self.assertEqual(segment["id"], sid)
                    self.assertIs(playing(self.air, segment).air, expected)
                finally:
                    self.store.finish_segment(sid, now=at + 5)

    async def test_choice_and_material_come_from_one_station_play(self):
        shadow = self.air.shadow
        station = self.air.config.station
        channel = next(ch for ch in station.channels if ch.id == "main")
        shadow.before(self.air, channel, station, self.now, None)
        current = {"id": "clip", "kind": SegmentKind.SPOT, "title": "weather", "channel": "main",
                   "ends_at": self.now + 30, "is_panel": False}
        plays = [(name, None, PlayPurpose.TRANSITION) for name in ("weather", "original", "bumper")]
        with (patch.object(self.store, "current_segment", return_value=current),
              patch.object(self.store, "station_play", side_effect=plays)):
            shadow.after(self.air, channel.id, self.now)
        item, = await self.lines()
        self.assertEqual((item["python"], item["started"]["air"], item["started"]["station"]),
                         ("report", "report", "weather"))

    async def test_countdown_is_recorded_only_when_it_changes_a_difference(self):
        shadow = self.air.shadow
        station = self.air.config.station
        channel = next(ch for ch in station.channels if ch.id == "main")
        reading = world(self.air, channel, station, self.now, None, None)
        with patch.object(shadow.decider, "ask", new_callable=AsyncMock, return_value=Action.REPORT):
            for left in (199, 198, 200, 201):
                state = replace(reading.world, left=left, song=200, report=30)
                tick = replace(reading, world=state, bound=Deadline.TIMED_MINUTE, asked_ahead=False)
                with patch("clock_shadow.world", return_value=tick):
                    shadow.before(self.air, channel, station, self.now, None)
                    current = {"id": "song", "kind": SegmentKind.TRACK, "title": "track", "is_panel": False,
                               "channel": channel.id, "ends_at": self.now + 200}
                    with patch.object(self.store, "current_segment", return_value=current):
                        shadow.after(self.air, channel.id, self.now)
                await shadow.settled()
                self.now += 1
        observations = await self.lines()
        self.assertEqual([(row["world"]["left"], row["world"]["song"]) for row in observations],
                         [(199, 200), (200, 200)])
        self.assertTrue(all(row["bound"] == "timed_minute" and row["python"] == "song"
                            and row["model"] == "report" for row in observations))

    async def test_partial_write_then_disk_full_preserves_the_gap_on_its_own_line(self):
        shadow = self.air.shadow
        original = Path.open
        cut = None
        full = True

        class Partial(io.FileIO):
            def write(self, data):
                nonlocal cut
                if cut is None:
                    # Stop inside the first UTF-8 character of the title.
                    cut = bytes(data).split("곡".encode(), 1)[0] + "곡".encode()[:1]
                    return super().write(cut)
                if full:
                    raise OSError(errno.ENOSPC, "disk full")
                return super().write(data)

        def open_log(path, mode, *args, **kwargs):
            if path != shadow.path:
                return original(path, mode, *args, **kwargs)
            raw = Partial(path, "a+")
            return raw if "b" in mode else io.TextIOWrapper(io.BufferedWriter(raw))

        at = self.now
        with patch.object(Path, "open", open_log):
            with self.assertRaises(OSError) as caught:
                shadow._write({"title": "곡" * io.DEFAULT_BUFFER_SIZE})
            shadow._error(at, "main", "record", caught.exception)
        full = False
        self.now += 1
        await self.air.tick()
        await shadow.settled()
        damaged, fault, *later = shadow.path.read_bytes().splitlines()
        self.assertEqual(damaged, cut)
        with self.assertRaises(ValueError):
            json.loads(damaged)
        self.assertEqual(json.loads(fault), {"at": at, "channel": "main", "state_error": "OSError",
                                             "step": "record"})
        pairs = [json.loads(raw) for raw in later]
        self.assertTrue(any("model" in row and row["channel"] == "main" for row in pairs))
        self.assertFalse(any("state_error" in row for row in pairs))

    async def test_recovery_finishes_only_the_matching_fault_when_just_its_newline_was_lost(self):
        class LostNewline(io.FileIO):
            def write(self, data):
                if len(data) == 1:
                    raise OSError(errno.ENOSPC, "disk full")
                return super().write(data[:-1])

        for i, prefix in enumerate((b"", b"{}\n", b"broken")):
            with self.subTest(prefix=prefix):
                folder = self.home / str(i)
                folder.mkdir()
                shadow = ClockShadow(Decider("unused"), folder)
                shadow.path.write_bytes(prefix)
                # Inject the failure after opening. The incomplete prefix case
                # checks that an arbitrary matching suffix cannot count as a fault.
                shadow._file = LostNewline(shadow.path, "a+")
                shadow._error(self.now, "main", "record", OSError("write"))
                await shadow.close()
                raw = shadow.path.read_bytes()
                self.assertTrue(raw.startswith(prefix))
                *prior, fault = raw.splitlines(keepends=True)
                if prefix and not prefix.endswith(b"\n"):
                    damaged, = prior
                    with self.assertRaises(ValueError):
                        json.loads(damaged)
                else:
                    self.assertEqual(b"".join(prior), prefix)
                self.assertEqual(json.loads(fault), {"at": self.now, "channel": "main", "state_error": "OSError",
                                                     "step": "record"})
                self.assertTrue(raw.endswith(b"\n"))

    async def test_reopening_a_truncated_log_starts_a_new_line_without_inventing_a_fault(self):
        shadow = self.air.shadow
        shadow.path.write_bytes(b'{"at":1,"channel":"main"')
        await self.air.tick()
        await shadow.settled()
        damaged, *later = shadow.path.read_bytes().splitlines()
        self.assertEqual(damaged, b'{"at":1,"channel":"main"')
        pairs = [json.loads(raw) for raw in later]
        self.assertEqual({row["channel"] for row in pairs if "model" in row}, {"main", "cinema"})
        self.assertFalse(any("state_error" in row for row in pairs))

    async def test_failed_write_leaves_the_same_fault_recordable(self):
        shadow = self.air.shadow
        with patch("clock_shadow.world", side_effect=KeyError("state")):
            with patch.object(shadow, "_write", side_effect=OSError("no space")):
                await self.air.tick()
            self.now += 1
            await self.air.tick()
        self.assertEqual([row.get("state_error") for row in await self.lines()], ["KeyError"])

    async def test_write_gap_is_visible_before_the_next_successful_choice(self):
        shadow = self.air.shadow
        with patch.object(shadow, "_write", side_effect=OSError("no space")):
            await self.air.tick()
            await shadow.settled()
        first = self.now
        self.now += 1
        await self.air.tick()
        rows = await self.lines()
        self.assertEqual(rows[0].get("state_error"), "OSError")
        self.assertEqual(rows[0]["at"], first)
        self.assertIn("model", rows[1])
        written = [json.loads(raw) for raw in shadow.path.read_bytes().splitlines()]
        self.assertEqual({row["channel"] for row in written if "state_error" in row}, {"main", "cinema"})

    async def test_write_gap_is_visible_when_the_next_record_is_a_tool_cut(self):
        shadow = self.air.shadow
        await self.air.speak(actor="host-a", channel="main", text="오늘 소식입니다.", consent=True)
        with patch.object(shadow, "_write", side_effect=OSError("no space")):
            await self.air.tick()
            await shadow.settled()
        await self.air.control(actor=None, command=ControlCommand.STOP, channel="main")
        shadow.between(self.air, "main", self.now + 1)
        rows = await self.lines()
        self.assertEqual(rows[0].get("state_error"), "OSError")
        self.assertIn("between_ticks", rows[1])

    async def test_shutdown_attempts_to_record_a_gap_without_another_tick(self):
        shadow = self.air.shadow
        with patch.object(shadow, "_write", side_effect=OSError("no space")):
            await self.air.tick()
            await shadow.settled()
        await shadow.close()
        self.assertEqual([row.get("state_error") for row in await self.lines()], ["OSError"])

    async def test_a_tool_cut_between_ticks_is_recorded_and_the_stop_holds_the_channel(self):
        await self.air.speak(actor="host-a", channel="main", text="이 말은 끝까지 못 갑니다.", consent=True)
        await self.air.tick()
        cut = self.store.current_segment("main")["id"]
        await self.air.control(actor=None, command=ControlCommand.STOP, channel="main")
        self.now += 1
        await self.air.tick()
        between = [row["between_ticks"] for row in (await self.lines()) if "between_ticks" in row]
        self.assertEqual(between[0]["was"], cut)
        self.assertEqual((await self.lines())[-1]["world"]["regime"], "held")

    async def test_a_fault_in_the_shadow_is_recorded_and_the_clock_still_airs(self):
        await self.air.speak(actor="host-a", channel="main", text="그림자가 넘어져도 방송은 나갑니다.", consent=True)
        with patch("clock_shadow.world", side_effect=KeyError("state")):
            await self.air.tick()
            self.now += 1
            await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["kind"], SegmentKind.VOICE)
        # A fault that repeats every tick is written once.
        self.assertEqual([row.get("state_error") for row in (await self.lines()) if "state_error" in row],
                         ["KeyError"])

    async def test_a_song_after_its_introduction_is_read_once_the_introduction_has_ended(self):
        track = self.store.upsert_track(track_id="ABCDEFGHIJK", source=TrackSource.YOUTUBE,
                                        artist="하늘", title="먼 바다", seconds=221)
        await self.air.speak(actor="host-a", channel="main", text="이어서 {song}.", consent=True,
                             track_id=track["id"])
        await self.air.tick()
        self.now = self.store.current_segment("main")["ends_at"]
        await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["track_id"], track["id"])
        last = (await self.lines())[-1]
        self.assertEqual((last["python"], last["world"]["head"], last["world"]["air"]),
                         ("queue", "continues", "nothing"))

    async def test_the_tick_never_waits_for_the_answer(self):
        answered = asyncio.Event()

        class Slow(Decider):
            async def ask(self, request: Request, timeout: float):
                await answered.wait()
                return Action.QUEUE

        self.air.shadow = ClockShadow(Slow("unused"), self.home / "state")
        await self.air.speak(actor="host-a", channel="main", text="답을 기다리지 않습니다.", consent=True)
        await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["kind"], SegmentKind.VOICE)
        self.assertFalse((self.home / "state" / LOG_NAME).exists())
        answered.set()
        self.assertEqual([(row["python"], row["model"]) for row in (await self.lines())],
                         [("queue", "queue"), ("continue", "queue")])

    def test_the_clock_choice_is_read_from_the_segment_before_and_after(self):
        playing = {"id": "a", "ends_at": self.now + 30}
        ended = {"id": "a", "ends_at": self.now - 1}
        queued = {"id": "b", "ends_at": self.now + 30, "is_panel": 0, "channel": "main",
                  "kind": SegmentKind.VOICE}
        reply = {**queued, "is_panel": 1}
        self.assertIs(taken(self.air, playing, playing, self.now, frozenset()).action, Action.CONTINUE)
        self.assertIs(taken(self.air, playing, None, self.now, frozenset()).action, Action.STOP)
        self.assertIs(taken(self.air, ended, None, self.now, frozenset()).action, Action.SILENCE)
        self.assertIs(taken(self.air, None, None, self.now, frozenset()).action, Action.SILENCE)
        self.assertIs(taken(self.air, None, queued, self.now, frozenset({"b"})).action, Action.QUEUE)
        self.assertIs(taken(self.air, playing, reply, self.now, frozenset({"b"})).action, Action.PANEL)


if __name__ == "__main__":
    unittest.main()
