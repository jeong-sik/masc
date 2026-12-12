"""Audio reaching a consumer, including a missing file and off-air time."""

from contextlib import closing
from dataclasses import replace
import asyncio
import hashlib
import json
from pathlib import Path
import sqlite3
import sys
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).parent))
from test_radio_station import StationFixture, submission
from broadcast import Station
from dial import Dial
from editorial import script
from inputs import Refusal
from newsroom import Newsroom
from reel import AudioError, Clip, FRAME_BYTES, RATE, ROUND_FRAMES, Reel
from station_worker import Worker
from studio import Studio
from transmitter import Transmitter


def tone(directory, sample, name, *, actor=None, step=None, frames=RATE):
    pcm = sample.to_bytes(2, byteorder="little", signed=True) * 2 * frames
    digest = hashlib.sha256(pcm).hexdigest()
    (directory / (digest + ".pcm")).write_bytes(pcm)
    return Clip(digest, frames, name, actor, step)


class TestOutput(StationFixture):
    def setUp(self):
        super().setUp()
        self.music = self.root / "music"
        self.music.mkdir()
        for i, song in enumerate(self.library):
            song["clip"] = vars(tone(self.music, i + 1, song["track_id"]))
        (self.music / "index.json").write_text(json.dumps(self.library))
        self.studio = Studio(self.lineup, self.music, self.root, "unused")
        self.transmitter = Transmitter(self.room, self.studio, self.studio.warm())
        self.row = self.advance()
        self.rounds = []
        for i, group in enumerate(script(self.lineup, json.loads(self.row["draft"]))):
            self.rounds.append([tone(self.root, (j + 1) * 10 + i, actor, actor=actor, step=step)
                                for j, (step, actor, _) in enumerate(group)])
        self.reel = Reel.episode(self.rounds, [self.studio.tracks["orbit"], self.studio.tracks["platform"]])
        digest = self.reel.save(self.root)
        self.room.rendered(self.start, self.row["revision"], self.now, reel=digest)
        self.studio.warm([digest])

    def test_complete_two_hours_including_next_handover(self):
        labels = {}
        frames = 0

        def hear(packet):
            nonlocal frames
            self.assertEqual(len(packet.pcm), RATE * FRAME_BYTES)
            self.assertNotEqual(packet.pcm[:4], b"\0" * FRAME_BYTES)
            labels[packet.second - self.start] = packet.label
            frames += len(packet.pcm) // FRAME_BYTES

        for second in range(7200):
            self.transmitter.emit(self.start + second, hear)
        self.assertEqual(frames, 317520000)
        for start in range(0, 7200, 1800):
            self.assertEqual(labels[start], "fm-dawn")
            self.assertEqual(labels[start + 1799], "fm-dawn")
            self.assertTrue({"orbit", "platform", "fm-union", "fm-shop"} <=
                            {labels[n] for n in range(start, start + 1800)})
        self.assertTrue(self.transmitter.coverage(self.start, self.start + 7200)["full_show_emitted"])
        self.transmitter.emit(self.start + 7200, hear)
        self.assertEqual(labels[7200], "orbit")
        self.assertEqual(self.transmitter.latest.source, "reserve")

    def test_truncated_speech_and_failed_reserve_cannot_make_a_hole(self):
        heard = []
        self.transmitter.emit(self.start, heard.append)
        self.studio.bank.path(self.rounds[0][1]).write_bytes(b"")
        second = 1 + self.reel.cues[1].duration // RATE
        self.transmitter.emit(self.start + second, heard.append)
        for clip in self.studio.tracks.values():
            self.studio.bank.path(clip).unlink()
        self.transmitter.emit(self.start + second + 1, heard.append)
        self.assertEqual([p.source for p in heard], ["show", "reserve", "memory"])
        self.assertEqual(heard[-1].pcm, b"\x01\x00\x01\x00" * RATE)
        history = self.room.log(self.start)["history"]
        self.assertEqual([e["body"]["reason"] for e in history if e["action"] == "fallback"],
                         ["clip_truncated", "clip_unavailable"])

    def test_resume_and_missed_slot_are_observable_not_replayed(self):
        heard = []
        self.transmitter.emit(self.start, heard.append)
        self.transmitter.emit(self.start, heard.append)
        self.now = self.start + 1800
        self.restart()
        resumed = Transmitter(self.room, self.studio, self.studio.warm())
        resumed.emit(self.start - 1, heard.append)
        resumed.emit(self.now, heard.append)
        self.assertEqual([p.second for p in heard], [self.start, self.now])
        self.assertEqual(heard[-1].pcm[:2], (11).to_bytes(2, "little"))
        self.now = self.start + 14405
        resumed.emit(self.now, heard.append)
        grid = resumed.grid(self.start, self.now)
        self.assertEqual([slot["unobserved_seconds"] for slot in grid[:3]], [7198, 7200, 5])
        self.assertEqual(resumed.coverage(self.start + 7200, self.now)["outages"],
                         [{"first": self.start + 7200, "until": self.start + 14400}])
        self.assertFalse(resumed.coverage(self.start, self.now)["full_show_emitted"])

    def test_clock_rollback_survives_a_restart_without_replaying_or_opening_old_slots(self):
        last = self.start + 10
        self.now = last
        station = self.station()
        station.tick()
        station.tick()
        self.assertIsNone(station.fault)  # A submission can wake us twice in the same second.
        self.now -= 86400
        past = next(iter(self.lineup.preparation(self.now)))
        self.assertIsNone(self.room.lookup(past))
        station.tick()
        station.tick()
        self.assertEqual(station.status()["fault"], "station_clock_rollback")
        self.assertEqual([p.second for p in station.dial.received], [last])
        dial = Dial(0)
        self.addCleanup(dial.close)
        restarted = Station(self.room, self.studio, dial, self.root, 0, clock=lambda: self.now)
        asyncio.run(restarted.start())
        self.assertIsNone(self.room.lookup(past))
        self.assertFalse(dial.buffer)
        self.assertEqual(restarted.status()["fault"], "station_clock_rollback")
        self.now = last
        restarted.tick()
        self.assertFalse(dial.buffer)
        self.assertEqual(restarted.fault, "station_clock_rollback")
        self.now += 1
        restarted.tick()
        self.assertIsNone(restarted.fault)
        self.assertEqual(dial.now["second"], last + 1)
        log = restarted.log(self.start)
        self.assertEqual(log["coverage"]["emitted_seconds"], 2)
        self.assertEqual(log["coverage"]["outages"], [])
        events = [e for e in log["history"] if e["action"] == "clock_rollback"]
        self.assertEqual([(e["at"], e["body"]["resume_at"]) for e in events], [(last - 86400, last + 1)])

    def test_clock_report_remembers_a_packet_whose_receipt_failed(self):
        station = self.station()
        self.now = self.start
        station.tick()
        self.room.db.execute("""CREATE TRIGGER reject_receipt BEFORE INSERT ON transmissions
                                BEGIN SELECT RAISE(ABORT, 'receipt failed'); END""")
        self.now += 10
        station.tick()
        self.room.db.execute("DROP TRIGGER reject_receipt")
        self.now -= 6
        station.tick()
        self.assertEqual(station.fault, "station_clock_rollback")
        restarted = self.station()
        restarted.air = Transmitter(self.room, self.studio, self.studio.warm())
        for self.now in (self.start + 4, self.start + 10):
            restarted.tick()
            self.assertFalse(restarted.dial.received)
            self.assertEqual(restarted.fault, "station_clock_rollback")
        self.now += 1
        restarted.tick()
        self.assertEqual([p.second for p in restarted.dial.received], [self.start + 11])
        self.assertEqual(restarted.log(self.start)["coverage"]["outages"],
                         [{"first": self.start + 1, "until": self.start + 11}])

    def test_clock_report_waits_for_the_journal_without_recovering_old_audio(self):
        self.transmitter.emit(self.start, lambda packet: None)
        # Only the saved cursor is available in this worker.
        station = self.station()
        station.air = Transmitter(self.room, self.studio, self.studio.warm())
        self.now = self.start - 5
        with closing(sqlite3.connect(self.root / "station.db")) as writer:
            writer.execute("BEGIN IMMEDIATE")
            station.tick()
            self.assertEqual(station.fault, "station_clock_rollback")
            self.assertEqual(station.dial.received, [])
            writer.rollback()
        self.now = self.start + 1
        station.tick()
        self.assertEqual([p.second for p in station.dial.received], [self.now])
        self.assertIsNone(station.fault)
        self.assertEqual([e["at"] for e in station.log(self.start)["history"]
                          if e["action"] == "clock_rollback"], [self.start - 5])

    def test_restart_across_an_unopened_slot_has_a_read_only_log(self):
        missed = self.start + 7200
        self.transmitter.emit(self.start, lambda _: None)
        self.now = missed + 7200
        self.restart()
        self.transmitter = Transmitter(self.room, self.studio, self.studio.warm())
        self.transmitter.emit(self.now, lambda _: None)
        station = self.station()
        worker = Worker(station, 32768)
        self.assertIsNone(self.room.lookup(missed))
        changes = self.room.db.total_changes
        grid = worker.dispatch(None, "station_grid", {"at": missed})["editions"]
        self.assertEqual(grid[0]["phase"], "unobserved")
        self.assertEqual(grid[0]["unobserved_seconds"], 7200)
        log = worker.dispatch(None, "station_log", {"start": missed})
        self.assertEqual(log, station.log(missed))
        self.assertEqual(log["edition"]["phase"], "unobserved")
        self.assertIsNone(log["edition"]["feed"])
        self.assertEqual((log["draft"], log["history"], log["pages"]), ({}, [], []))
        self.assertEqual(log["coverage"]["outages"], [{"first": missed, "until": self.now}])
        self.assertEqual(log["coverage"]["spans"], [])
        self.assertEqual(self.room.db.total_changes, changes)

    def test_recovery_pages_only_current_management_for_an_old_missing_reel(self):
        heard = []
        self.transmitter.emit(self.start, heard.append)
        sealed = self.room.log(self.start)["edition"]
        (self.root / (self.room.get(self.start)["reel"] + ".json")).unlink()
        self.lineup = replace(self.lineup, name="새 채널")
        self.now = self.start + 1
        self.restart()
        resumed = Transmitter(self.room, self.studio, self.studio.warm())
        resumed.emit(self.now, heard.append)
        self.assertEqual(heard[-1].source, "reserve")
        self.assertEqual({p["keeper"] for p in self.outbound()}, {"fm-calendar", "fm-chief"})

        self.lineup = replace(self.lineup, desks={**self.lineup.desks, "director": "fm-chief-next"})
        self.now += 1
        self.restart()
        resumed = Transmitter(self.room, self.studio, self.studio.warm())
        resumed.emit(self.now, heard.append)
        self.assertEqual(self.room.log(self.start)["edition"], sealed)
        self.assertEqual(sorted(p["keeper"] for p in self.outbound()), ["fm-calendar", "fm-chief-next"])
        for page in self.outbound():
            self.room.receipt(page["delivery"], self.now, "webhook:confirmed")
        self.room.take(self.now)
        self.assertEqual(self.outbound(), [])
        pages = self.room.log(self.start)["pages"]
        self.assertEqual({p["keeper"] for p in pages if p["purpose"] == "substitute"},
                         {"fm-calendar", "fm-chief", "fm-chief-next"})

    def test_same_volume_cannot_start_a_competing_slot(self):
        self.transmitter.emit(self.start, lambda packet: None)
        shifted = replace(self.lineup, epoch=self.lineup.epoch + 3600)
        with self.assertRaises(Refusal) as problem:
            Newsroom(self.room.db, shifted, self.library)
        self.assertEqual(problem.exception.code, "clock_alignment")
        self.lineup = replace(self.lineup, epoch=self.lineup.epoch + 7200)
        self.now = self.start + 1
        self.restart()
        resumed = Transmitter(self.room, self.studio, self.studio.warm())
        resumed.emit(self.now, lambda packet: None)
        self.assertEqual(resumed.coverage(self.start, self.now)["primary_seconds"], 2)
        self.assertEqual(self.room.db.execute("SELECT count(*) FROM editions WHERE feed IS NOT NULL").fetchone()[0], 1)

    def test_published_packet_is_not_repeated_after_receipt_failure(self):
        heard = []
        self.transmitter.emit(self.start, heard.append)
        second = self.start + 2
        self.room.db.execute("""CREATE TRIGGER reject_receipt BEFORE INSERT ON transmissions
                                BEGIN SELECT RAISE(ABORT, 'receipt failed'); END""")
        with self.assertRaises(sqlite3.IntegrityError):
            self.transmitter.emit(second, heard.append)
        self.room.db.execute("DROP TRIGGER reject_receipt")
        self.transmitter.emit(second, heard.append)
        self.transmitter.emit(second + 1, heard.append)
        self.assertEqual([p.second for p in heard], [self.start, second, second + 1])
        coverage = self.transmitter.coverage(self.start, second + 1)
        self.assertEqual((coverage["emitted_seconds"], coverage["unobserved_seconds"]), (2, 2))
        self.assertEqual(coverage["outages"], [{"first": self.start + 1, "until": second + 1}])

    def station(self):
        class Monitor:
            def __init__(self):
                self.received = []

            def pause_until(self, second):
                self.resume_at = second

            def publish(self, packet):
                self.received.append(packet)

            def describe(self, packet, state):
                if self.received[-1] is packet:
                    self.now = state

        station = Station(self.room, self.studio, Monitor(), self.root, 0, clock=lambda: self.now)
        station.air = self.transmitter
        return station

    def test_handoff_while_webhook_acknowledgement_is_in_flight(self):
        async def send():
            received, respond = asyncio.Event(), asyncio.Event()

            async def deliver(*args):
                received.set()
                await respond.wait()
                return "webhook:confirmed"

            station = self.station()
            self.now = self.start
            self.room.tick(self.now)
            task = self.room.desk("fm-calendar", self.now)["assignments"][0]
            start = task["start"]
            with patch("broadcast.deliver", deliver):
                await station.reconcile()
                await received.wait()
                self.assertIsNotNone(self.room.log(start)["pages"][0]["attempted"])
                self.room.submit("fm-calendar", submission(task), self.now)
                await station.reconcile()
                respond.set()
                await asyncio.gather(*station.jobs.values())
            self.assertEqual(self.room.log(start)["pages"][0]["event"], "webhook:confirmed")
            self.assertFalse(self.room.outbound(self.now))

        asyncio.run(send())

    def test_shutdown_while_retiring_a_render_never_starts_more_work(self):
        async def shutdown():
            started, cleaning = asyncio.Event(), asyncio.Event()
            outstanding = asyncio.Event()
            sent = []

            async def stale_render():
                started.set()
                try:
                    await outstanding.wait()
                finally:
                    cleaning.set()
                    await outstanding.wait()

            async def notice(page):
                sent.append(page["delivery"])
                operating.cancel()  # Stop the test if shutdown incorrectly launched a new job.

            self.now = self.start
            self.room.tick(self.now)
            self.assertTrue(self.room.outbound(self.now))
            station = self.station()
            station.notify = notice
            stale = asyncio.create_task(stale_render())
            station.jobs[("render", self.start, 0)] = stale
            await started.wait()
            operating = asyncio.create_task(station.operate())
            await cleaning.wait()
            operating.cancel()
            with self.assertRaises(asyncio.CancelledError):
                await operating
            self.assertTrue(stale.cancelled())
            self.assertEqual(station.jobs, {})
            self.assertEqual(sent, [])

        asyncio.run(shutdown())

    def fail_handover_read(self, station):
        def deny(action, table, *_):
            if action == sqlite3.SQLITE_READ and table == "transmissions":
                return sqlite3.SQLITE_DENY
            return sqlite3.SQLITE_OK

        self.room.db.set_authorizer(deny)
        try:
            station.tick()
        finally:
            self.room.db.set_authorizer(None)
        self.assertEqual(station.fault, "station_storage_unavailable")
        self.assertEqual(station.dial.now["source"], "memory")
        self.assertIsNone(station.dial.now["edition"])

    def test_first_handover_retries_after_a_failed_read(self):
        station = self.station()
        self.now = self.start
        self.fail_handover_read(station)
        station.tick()
        self.now += 1
        station.tick()
        self.assertEqual([p.source for p in station.dial.received], ["memory", "show"])
        self.assertEqual(station.dial.now["edition"]["start"], self.start)
        coverage = station.log(self.start)["coverage"]
        self.assertEqual((coverage["primary_seconds"], coverage["unobserved_seconds"]), (1, 1))

    def test_handover_read_failure_never_pairs_a_new_take_with_the_old_reel(self):
        station = self.station()
        self.now = self.start + 7199
        station.tick()
        self.now += 1
        self.fail_handover_read(station)
        self.assertEqual(self.room.get(self.now)["feed"], "reserve")
        station.tick()
        self.now += 1
        station.tick()
        self.assertEqual([p.source for p in station.dial.received], ["show", "memory", "reserve"])
        self.assertEqual(station.dial.now["edition"]["start"], self.start + 7200)
        coverage = station.log(self.start + 7200)["coverage"]
        self.assertEqual((coverage["primary_seconds"], coverage["unobserved_seconds"]), (0, 1))

    def test_fallback_journal_failure_does_not_commit_partial_handover(self):
        station = self.station()
        (self.root / (self.room.get(self.start)["reel"] + ".json")).unlink()
        self.now = self.start
        self.room.db.execute("""CREATE TRIGGER reject_fallback BEFORE INSERT ON history
                                WHEN NEW.action='fallback' BEGIN SELECT RAISE(ABORT, 'journal failed'); END""")
        station.tick()
        self.room.db.execute("DROP TRIGGER reject_fallback")
        self.now += 1
        station.tick()
        self.assertEqual([p.source for p in station.dial.received], ["memory", "reserve"])
        self.assertEqual([e["body"]["source"] for e in station.log(self.start)["history"]
                          if e["action"] == "fallback"], ["reserve"])

    def test_failed_receipt_keeps_the_actual_primary_packet_on_the_monitor(self):
        station = self.station()
        self.now = self.start
        self.room.db.execute("""CREATE TRIGGER reject_receipt BEFORE INSERT ON transmissions
                                BEGIN SELECT RAISE(ABORT, 'receipt failed'); END""")
        station.tick()
        self.room.db.execute("DROP TRIGGER reject_receipt")
        station.tick()
        self.assertEqual([p.source for p in station.dial.received], ["show"])
        self.assertEqual(station.dial.now["source"], "show")
        self.assertEqual(station.dial.now["edition"]["start"], self.start)
        self.assertEqual(station.log(self.start)["coverage"]["unobserved_seconds"], 1)
        self.now += 1
        station.tick()
        self.assertIsNone(station.fault)
        self.assertEqual(station.log(self.start)["coverage"]["primary_seconds"], 1)

    def test_writer_lock_uses_emergency_audio_and_leaves_a_measurement_gap(self):
        station = self.station()
        self.now = self.start
        with closing(sqlite3.connect(self.root / "station.db")) as writer:
            writer.execute("BEGIN IMMEDIATE")
            station.tick()
            self.assertEqual(station.fault, "station_storage_unavailable")
            self.assertEqual(station.dial.now["source"], "memory")
            writer.rollback()
        station.tick()
        self.now += 1
        station.tick()
        self.assertEqual([p.source for p in station.dial.received], ["memory", "show"])
        coverage = station.log(self.start)["coverage"]
        self.assertEqual((coverage["primary_seconds"], coverage["unobserved_seconds"]), (1, 1))

    def test_interleaved_reads_cross_fades_and_speech_without_drift(self):
        song = tone(self.music, 1000, "long", frames=3 * RATE)
        self.studio.bank.verify(song)
        tape = Reel.episode(self.rounds, [song])
        boundary = RATE + tape.cues[1].duration
        whole = tape.read(self.studio.bank, boundary - RATE, RATE * 2)
        cut = RATE - 317
        pieces = (tape.read(self.studio.bank, boundary - RATE, cut) +
                  tape.read(self.studio.bank, boundary - RATE + cut, RATE * 2 - cut))
        self.assertEqual(whole, pieces)
        self.assertEqual(whole[-4:], b"\x14\x00\x14\x00")
        self.assertEqual(tape.locate(ROUND_FRAMES)[0], self.rounds[1][0])
        self.rounds[0][0] = Clip("a" * 64, ROUND_FRAMES, "dj", "dj", self.rounds[0][0].step)
        with self.assertRaises(AudioError):
            Reel.episode(self.rounds, [song])


if __name__ == "__main__":
    unittest.main()
