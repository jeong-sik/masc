"""Exercise the receiver and the originating desk with a real shared directory."""

from contextlib import closing
import hashlib
import json
from pathlib import Path
import random
import sys
import tempfile
import unittest

LIVE = Path(__file__).resolve().parents[2] / "addons/radio-live"
sys.path.insert(0, str(LIVE))
from booking import Office, connect
from exchange import packet, publish, response_path
from journal import Journal
from microphone import Microphone
from radio_plan import DAY, SLOT, identity
from selection import Library, video_id
from stage import Stage, exclusive
from voice_output import Recording

START = 1797087600
HOST = "radio-dj"


class Harness:
    def setUp(self):
        self.now = START + 50
        self.elapsed = 100
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.share = self.root / "share"
        db = self.enterContext(closing(connect(self.root / "office.sqlite")))
        self.office = Office(db, self.share, {HOST: "디제이"})
        self.mic = Microphone(self.office)
        self.invite = self.office.invite(None, HOST, list(range(12)), START, "outside", START)["ticket"]
        self.office.respond(HOST, self.invite, "accept", "진행 가능합니다.", START + 10)
        self.stage = Stage(self.share, self.office.plan, "rehearsal", clock=lambda: self.now,
                           monotonic=lambda: self.elapsed)
        self.library = Library()
        self.track, self.other, *rest = self.library.songs.values()
        self.journal = self.enterContext(closing(Journal(self.root, "rehearsal")))

    def advance(self, delta):
        self.now += delta
        self.elapsed += delta

    def open(self, seconds=60):
        return self.stage.open({"allow": ["play"], "songs": [self.track.candidate(1)]},
                               seconds=seconds, expected_start=START)

    def reply(self, call, track=None):
        self.mic.desk(HOST, int(self.now))
        song = track or self.track
        form = {"kind": "play", "consent": True, "story": "엔딩에 빗소리와 {song} 함께 들어볼까요?",
                "listen_for": "조용히 울리는 기타 소리를 따라가 보세요.", "track": song.video}
        self.mic.answer(HOST, call["ticket"], form, int(self.now))


class SelectionTests(Harness, unittest.TestCase):
    def test_request_and_conversation_drive_new_candidates(self):
        song = self.track
        self.assertEqual(video_id("https://youtu.be/" + song.video), song.video)
        self.assertIsNone(video_id("https://invalid.example/watch?v=" + song.video))
        self.assertIsNone(video_id("https://www.youtube.com/watch?v=" + song.video + "&v=" + self.other.video))
        self.assertEqual(self.library.find(song.public()["url"])[0]["artist"], song.artist)
        self.assertIn(song.video, [x["video"] for x in self.library.find(song.artist + " " + song.title)])
        key = identity("listener")
        self.journal.request(self.now, key, song.video)
        self.journal.request(self.now, key, song.video)
        self.assertEqual(self.journal.requests(self.now), {song.video: 1})
        with self.assertRaises(ValueError):
            self.journal.request(self.now, key, self.other.video)
        self.assertFalse(self.journal.requests(self.now + SLOT))
        self.assertEqual(self.journal.requests(self.now + DAY), {song.video: 1})
        kwargs = dict(previous=[self.other.video], requests=self.journal.requests(self.now),
                      blocked=set(), remaining=600)
        first = self.library.choices(**kwargs, randomizer=random.Random(1))
        second = self.library.choices(**kwargs, randomizer=random.Random(2))
        self.assertEqual(first[0], song.candidate(1))
        self.assertNotIn(self.other.video, [row["id"] for row in first])
        self.assertNotEqual(first, second)
        self.assertFalse(self.library.choices(**dict(kwargs, remaining=0)))

    def test_distinct_title_duplicates_are_detected_even_when_the_id_changed(self):
        data = json.loads((LIVE / "library.json").read_bytes())
        path = self.root / "shelf.json"
        path.write_text(json.dumps([data[0], dict(data[0], video=data[1]["video"])]))
        with self.assertRaises(ValueError):
            Library(path)

    def test_no_replay_after_transfer_withdrawal_or_clock_jump(self):
        call = self.open()
        self.reply(call)
        self.assertIn(self.track.title, self.stage.receive()["words"])
        with self.assertRaises(ValueError):
            self.open()
        self.stage.close()
        other = self.open()
        self.assertNotEqual(call["ticket"], other["ticket"])
        publish(response_path(self.share, other["ticket"]), packet(response_path(self.share, call["ticket"])))
        with self.assertRaises(ValueError):
            self.stage.receive()
        self.elapsed += 61
        self.assertIsNone(self.stage.receive())
        self.assertIsNone(packet(self.stage.mic))
        self.open()
        self.now -= 1
        self.assertFalse(self.stage.authorized())
        self.now += 1
        self.open()
        self.office.revoke(HOST, self.invite, self.now)
        self.assertFalse(self.stage.authorized())
        with self.assertRaises(ValueError):
            self.open()

    def test_only_one_producer_and_no_borrowed_voice(self):
        with exclusive(self.share):
            with self.assertRaises(BlockingIOError), exclusive(self.share):
                self.fail()
            call = self.open()
            self.reply(call)
            self.stage.mode = "live"
            self.assertIsNone(self.stage.receive())
            self.assertIsNone(packet(self.stage.mic))
        with exclusive(self.share):
            self.assertFalse(self.stage.authorized())

    def test_public_history_begins_after_speech_and_separates_actual_playback(self):
        j = self.journal
        call = self.open()
        key = call["ticket"]
        j.begin(call, self.office.plan.brief(START))
        self.reply(call)
        answer = self.stage.receive()
        self.stage.close()
        j.submit(answer)
        recording = Recording(b"samples", 4)
        recording.save(j.audio, key)
        self.assertEqual(hashlib.sha256((j.audio / (key + ".mp3")).read_bytes()).hexdigest(), recording.digest)
        j.announce(key, self.now, recording.seconds, recording.digest, len(recording.body))
        j.request(self.now, identity("listener"), self.track.video)
        with self.assertRaises(ValueError):
            j.finish(key, self.now, self.track)
        self.advance(4)
        with self.assertRaises(ValueError):
            j.finish(key, self.now, self.other)
        self.assertFalse(j.playlist()["tracks"])
        j.finish(key, self.now, self.track)
        with self.assertRaises(ValueError):
            j.finish(key, self.now, self.track)
        self.assertEqual(j.recent(self.now), [self.track.video])
        self.assertEqual(j.conversation(self.now)[0]["words"], answer["words"])
        self.assertEqual(j.playlist()["tracks"][0]["playback"], "cued")
        j.report(self.now - 1, key, "started")
        j.report(self.now, key, "unavailable")
        self.assertEqual(j.playlist()["tracks"][0]["playback"], "reported_error")
        j.report(self.now, key, "started")
        self.assertEqual(j.playlist()["tracks"][0]["playback"], "observed")
        self.assertFalse(j.requests(self.now))
        self.assertFalse(j.requests(self.now + DAY))
        j.vote(self.now, identity("vote"), "music")
        j.vote(self.now, identity("vote"), "music")
        self.assertEqual(j.archive(START)["votes"], {"music": 1})
        with closing(Journal(self.root, "live")) as public:
            self.assertFalse(public.playlist()["tracks"])
            self.assertFalse(public.archive(START)["breaks"])
        j.cut(key, self.now + 1, "hold")
        self.assertEqual(j.archive(START)["songs"][0]["until"], self.now + 1)

    def test_restart_does_not_approve_or_resume_a_submitted_record(self):
        call = self.open()
        self.journal.begin(call, self.office.plan.brief(START))
        self.reply(call)
        self.journal.submit(self.stage.receive())
        self.journal.interrupted(self.now)
        with self.assertRaises(ValueError):
            self.journal.announce(call["ticket"], self.now, 5, identity("stale"), 18)
        self.assertEqual(self.journal.archive(START)["breaks"][0]["status"], "cancelled")


if __name__ == "__main__":
    unittest.main()
