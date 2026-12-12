"""Exercise the receiver and the originating desk with a real shared directory."""

from contextlib import closing
import asyncio
from unittest.mock import AsyncMock, patch
import hashlib
import json
from pathlib import Path
import random
import sys
import tempfile
import unittest
from unittest.mock import patch

LIVE = Path(__file__).resolve().parents[2] / "addons/radio-live"
sys.path.insert(0, str(LIVE))
from booking import Office, connect
from exchange import packet, publish, response_path
from journal import Journal
from microphone import Microphone
from radio_plan import DAY, SLOT, identity
from selection import Library, video_id
from stage import Stage, exclusive
from voice_output import Recording, Voice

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
    def test_no_house_music_or_broken_audio(self):
        rows = json.loads((LIVE / "library.json").read_bytes())
        path = self.root / "invalid.json"
        for bad in ({"source": "house"}, {"channel": ""}, {"source": "reserve"}):
            path.write_text(json.dumps([{**rows[0], **bad}]))
            with self.assertRaises(ValueError):
                Library(path)
        voice = Voice("python3", self.root, "ffmpeg", "F2")
        for frame in (b"", bytes([255])+bytes(191), bytes.fromhex("fffb84c4")+bytes(188)):
            with patch("voice_output.pipe", new=AsyncMock(side_effect=[b"wav", frame])):
                with self.assertRaises(ValueError):
                    asyncio.run(voice.produce("테스트"))

    def test_previous_show_does_not_silence_a_short_remaining_window(self):
        shortest = min(self.library.songs.values(), key=lambda s: s.seconds)
        offered = self.library.choices(previous=[], requests={}, blocked=set(), remaining=shortest.seconds,
                                       prior_programme=self.library.songs)
        self.assertTrue(offered)
        self.assertTrue(all(row["seconds"] <= shortest.seconds for row in offered))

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

    def test_programme_sound_surfaces_relevant_records_but_does_not_displace_requests(self):
        args = dict(previous=[], requests={}, blocked=set(), remaining=SLOT)
        pick = self.library.choices(**args, sound="소울 · 재즈", randomizer=random.Random(2))
        jazz = {s.video for s in self.library.songs.values() if any(tag.endswith(("소울", "재즈")) for tag in s.tags)}
        self.assertTrue(jazz)
        self.assertEqual({song["id"] for song in pick[:len(jazz)]}, jazz)
        self.assertNotIn(self.track.video, jazz)
        args["requests"] = {self.track.video: 1}
        with_request = self.library.choices(**args, sound="소울 · 재즈", randomizer=random.Random(3))
        self.assertEqual(with_request[0], self.track.candidate(1))
        self.assertNotEqual(pick[1:], with_request[1:])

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

    def test_rehearsal_cannot_enter_the_live_archive_or_borrow_a_real_ticket(self):
        call = self.open()
        self.reply(call)
        answer = self.stage.receive()
        self.stage.close()
        programme = self.office.plan.brief(START)
        with closing(Journal(self.root, "live")) as public:
            with self.assertRaises(ValueError):
                public.begin(call, programme)
            with self.assertRaises(ValueError):
                public.begin(dict(call, mode="live"), programme)
            with self.assertRaises(ValueError):
                public.submit(answer)
            self.assertFalse(public.archive(START)["breaks"])
            self.stage.mode = "live"
            live = self.open()
            with self.assertRaises(ValueError):
                public.begin(live, self.office.plan.brief(START + SLOT))
            public.begin(live, programme)
            with self.assertRaises(ValueError):
                public.submit(dict(answer, ticket=live["ticket"]))
            self.reply(live)
            response = self.stage.receive()
            for field, value in (("host", "other"), ("start", START + SLOT), ("invitation", identity("old")),
                                 ("format", identity("old")), ("issued", live["issued"] - 1),
                                 ("deadline", live["deadline"] + 1), ("submitted", live["deadline"]),
                                 ("submitted", live["issued"] - 1), ("next", self.other.candidate(0))):
                with self.subTest(field=field), self.assertRaises(ValueError):
                    public.submit(dict(response, **{field: value}))
            self.assertEqual(public.archive(START)["breaks"][0]["status"], "awaiting")
            public.submit(response)
            self.assertEqual(public.archive(START)["breaks"][0]["status"], "submitted")

    def test_withdrawal_while_reading_a_response_prevents_delivery(self):
        call = self.open()
        self.reply(call)

        def revoke(path):
            result = packet(path)
            self.office.revoke(HOST, self.invite, self.now)
            return result

        with patch("stage.packet", revoke):
            self.assertIsNone(self.stage.receive())
        self.assertIsNone(self.stage.call)

    def test_waiting_past_the_deadline_does_not_allow_speech(self):
        issued = self.now
        key = self.submitted()
        with self.assertRaises(ValueError):
            self.journal.announce(key, issued + 60, 4, identity("voice"), 128)

    def test_failed_open_does_not_leave_a_live_microphone(self):
        def fail_sync(path, data):
            publish(path, data)
            if data is not None:
                raise OSError("directory sync failed")

        with patch("stage.publish", fail_sync), self.assertRaises(OSError):
            self.open()
        self.assertIsNone(self.stage.call)
        self.assertIsNone(packet(self.stage.mic))
        self.assertTrue(self.open())

    def submitted(self):
        call = self.open()
        self.journal.begin(call, self.office.plan.brief(START))
        self.advance(1)
        self.reply(call)
        self.journal.submit(self.stage.receive())
        self.stage.close()
        return call["ticket"]

    def test_archive_links_a_previous_days_request_to_the_actual_placement(self):
        j = self.journal
        yesterday, today = self.now - DAY, self.now
        j.request(yesterday, identity("held"), self.track.video)
        j.request(yesterday + 1, identity("waiting"), self.other.video)
        j.request(today, identity("current"), self.track.video)
        key = self.submitted()
        j.announce(key, self.now, 4, identity("voice"), 128)
        j.finish(key, self.now + 4, self.track)
        prior, current = j.archive(START - DAY), j.archive(START)
        self.assertEqual([r["at"] for r in prior["requests"]], [yesterday, yesterday + 1])
        self.assertEqual(current["requests"], [{"at": today, "selection": self.track.video, "taken_by": key}])
        self.assertEqual(prior["fulfilled_requests"], [])
        self.assertEqual(current["fulfilled_requests"], [
            {"start": START - DAY, "at": yesterday, "selection": self.track.video, "taken_by": key},
            {"start": START, "at": today, "selection": self.track.video, "taken_by": key}])

    def test_archive_keeps_boundary_decisions_on_the_clock_and_with_their_microphone(self):
        j = self.journal
        key = self.submitted()
        j.note(self.now, "submitted", key)
        j.note(self.now, "studio_open")
        j.cancel(key, START + SLOT, "programme_change")
        prior, following = j.archive(START), j.archive(START + SLOT)
        self.assertEqual([d["action"] for d in prior["decisions"]], ["submitted", "studio_open"])
        self.assertEqual(following["decisions"], [{"at": START + SLOT, "action": "programme_change", "ticket": key}])
        self.assertEqual(prior["ticket_decisions"], [
            {"start": START, "at": self.now, "action": "submitted", "ticket": key},
            {"start": START + SLOT, "at": START + SLOT, "action": "programme_change", "ticket": key}])
        self.assertEqual(following["ticket_decisions"], [])

    def test_late_introduction_or_delayed_song_cannot_cross_the_handover(self):
        journal = self.journal
        end = START + SLOT
        latest = end - self.track.seconds - 4
        self.advance(latest - self.now - 5)
        key = self.submitted()
        for now in (self.now - 1, latest + 1, end - 1):
            with self.subTest(now=now), self.assertRaises(ValueError):
                journal.announce(key, now, 4, identity("voice"), 128)
        journal.announce(key, latest, 4, identity("voice"), 128)
        with self.assertRaises(ValueError):
            journal.finish(key, latest + 5, self.track)
        self.assertFalse(journal.playlist()["tracks"])
        journal.finish(key, latest + 4, self.track)
        self.assertEqual(journal.archive(START)["songs"][0]["until"], end)
        # A preexisting bad row cannot authorize a report from a different shift.
        with journal.db:
            journal.db.execute("UPDATE music SET until=?", (end + 10,))
        journal.report(end, key, "started")
        self.assertEqual(journal.playlist()["tracks"][0]["playback"], "cued")

    def test_interrupt_after_a_rollback_only_cuts_the_active_song(self):
        j = self.journal
        first = self.submitted()
        j.announce(first, self.now, 4, identity("first"), 128)
        self.advance(4)
        j.finish(first, self.now, self.track)
        with self.assertRaises(ValueError):
            j.end_music(first, self.now)
        self.advance(self.track.seconds)
        j.end_music(first, self.now)
        original, = j.archive(START)["songs"]
        second = self.submitted()
        j.announce(second, self.now, 4, identity("second"), 128)
        self.advance(4)
        j.finish(second, self.now, self.track)
        with closing(Journal(self.root, "rehearsal")) as restarted:
            restarted.interrupted(START + 12)
            old, active = restarted.archive(START)["songs"]
            self.assertEqual(old, original)
            self.assertEqual(active["until"], active["placed"])
            restarted.cut(first, START + 12, "late cut")
            self.assertEqual(restarted.archive(START)["songs"][0], original)

    def test_vote_identifier_never_changes_its_choice_or_shift(self):
        key = identity("vote")
        self.journal.vote(self.now, key, "talk")
        self.journal.vote(self.now + 1, key, "talk")
        with self.assertRaises(ValueError):
            self.journal.vote(self.now + 1, key, "music")
        with self.assertRaises(ValueError):
            self.journal.vote(self.now + SLOT, key, "talk")
        self.assertEqual(self.journal.votes(self.now), {"talk": 1})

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
