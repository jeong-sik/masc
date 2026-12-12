"""Audio reaching a consumer, including a missing file and off-air time."""

from dataclasses import replace
import hashlib
import json
from pathlib import Path
import sqlite3
import sys
import unittest

sys.path.insert(0, str(Path(__file__).parent))
from test_radio_station import StationFixture
from editorial import script
from inputs import Refusal
from newsroom import Newsroom
from reel import AudioError, Clip, FRAME_BYTES, RATE, ROUND_FRAMES, Reel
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
