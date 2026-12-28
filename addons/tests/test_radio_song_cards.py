"""A host, a guest and a reviewer read the same notes about a song, through the station's own tools."""

from __future__ import annotations

import asyncio
from pathlib import Path
import sqlite3
import sys
import unittest
from unittest import mock

TESTS_DIR = Path(__file__).resolve().parent
sys.path[:0] = [str(TESTS_DIR), str(TESTS_DIR.parent / "radio"), str(TESTS_DIR.parent)]

import song_cards  # noqa: E402
from song_cards import CardState, SongCards  # noqa: E402
from song_notes import KEEP_SECONDS, NotesShelf, Song, look_up  # noqa: E402
from song_sources import Unanswered, cover_url  # noqa: E402
from models import SegmentKind, SegmentStatus, TrackSource  # noqa: E402
from search import TrackSearcher  # noqa: E402
from worker import RadioWorker  # noqa: E402
from radio_script_desk_case import EDITOR, ScriptDeskCase  # noqa: E402
# Kept as a module, so that this file does not run its tests again.
import test_radio_song_notes as notes  # noqa: E402

LANGUAGES = ("ko", "en")


class OddServices(notes.Services):
    """MusicBrainz credits a performer in a way that the station does not know."""

    def __call__(self, url: str):
        answer = super().__call__(url)
        return {"recordings": [{"artist-credit": ["The Jam"]}]} if "/ws/2/isrc/" in url else answer


class SongCardTests(ScriptDeskCase):
    async def asyncSetUp(self):
        await super().asyncSetUp()
        self.worker = RadioWorker(self.store, self.cfg_live, TrackSearcher(self.store, allow_youtube=False), self.air)
        self.other = self.track
        self.track = self.store.upsert_track(
            track_id=notes.VIDEO, source=TrackSource.YOUTUBE, artist="The Jam", title="Town Called Malice",
            seconds=170, isrc=notes.ISRC)
        self.speech["track_id"] = self.track["id"]
        self.shelf = NotesShelf(self.root / "song-notes.sqlite3")
        self.cards = self.air.song_cards = SongCards(self.store.db, self.shelf)
        self.services = notes.Services()

    def collect(self):
        look_up(self.shelf, Song(notes.VIDEO, notes.ISRC), LANGUAGES, self.now,
                fetch=self.services, pictures=lambda _: notes.JPEG)

    def aired(self, track, at, status=SegmentStatus.FINISHED):
        seg = self.store.enqueue_segment(channel="main", kind=SegmentKind.TRACK, duration=5.0,
                                         track_id=track["id"], now=at)
        self.store.start_segment(seg["id"], at)
        self.store.finish_segment(seg["id"], status, at + 5)

    async def looked_up(self, *, turns, fetch=None, pictures=None):
        """Runs the station's loop for a number of rests. Each rest lasts one look."""
        rests = []

        async def rest():
            rests.append(len(self.services.asked))
            if len(rests) == turns:
                raise asyncio.CancelledError
            self.now += song_cards.LOOK_SECONDS

        with mock.patch.object(self.cards, "rest", rest), \
                mock.patch.object(song_cards, "paced", lambda fetch: fetch), \
                self.assertRaises(asyncio.CancelledError):
            await song_cards.notes_loop(self.cards, languages=lambda: LANGUAGES, clock=lambda: self.now,
                                        fetch=self.services if fetch is None else fetch,
                                        pictures=(lambda _: notes.JPEG) if pictures is None else pictures)
        return rests

    async def test_a_search_collects_what_a_host_then_reads(self):
        before = await self.call("host-a", "radio_song_notes", track_id=self.track["id"])
        self.assertEqual(before["state"], CardState.NOT_LOOKED_UP)
        self.assertEqual(self.services.asked, [])

        found = await self.call("host-a", "radio_search", query="Town Called Malice", source="catalog", channel="main")
        self.assertIn(self.track["id"], [one["id"] for one in found["tracks"]])
        waiting = await self.call("host-a", "radio_song_notes", track_id=self.track["id"])
        self.assertEqual((waiting["state"], self.services.asked), (CardState.LOOKING_UP, []))

        await self.looked_up(turns=1)
        card = await self.call("host-a", "radio_song_notes", track_id=self.track["id"])
        self.assertEqual((card["state"], card["artist"], card["title"]), ("ready", "The Jam", "Town Called Malice"))
        self.assertEqual(card["made_by"], {
            "people": [{"name": "Bruce Foxton", "parts": ["instrument (bass guitar)"]},
                       {"name": "Paul Weller", "parts": ["vocal", "writer"]}],
            "sources": [f"https://musicbrainz.org/isrc/{notes.ISRC}", f"https://musicbrainz.org/work/{notes.WORK}"]})
        self.assertEqual((len(card["performer"]["albums"]), card["performer"]["source"]),
                         (2, f"https://musicbrainz.org/artist/{notes.ARTIST}"))
        self.assertEqual([one["text"] for one in card["song_article"]["sections"]],
                         ["A 1982 single.", "Weller wrote it about Woking.", "It opens a film."])
        self.assertEqual(card["performer"]["article"]["sections"][1]["text"], "Weller left in 1982.")
        self.assertIs(card["untrusted_content"], True)

    async def test_the_latest_search_is_looked_up_first_and_a_silent_service_is_asked_again(self):
        other = self.store.upsert_track(track_id="0123456789a", source=TrackSource.YOUTUBE, artist="B", title="C",
                                        seconds=100, isrc="GBAKW8201005")
        self.store.enqueue_segment(channel="main", kind=SegmentKind.TRACK, duration=5.0, track_id=other["id"], now=self.now)
        self.cards.look_for([self.track["id"]])
        self.assertEqual(self.cards.ahead(self.now), [Song(notes.VIDEO, notes.ISRC), Song("0123456789a", "GBAKW8201005")])

        self.services.silent = ("musicbrainz.org",)
        with self.assertLogs("radio.song_cards", "INFO"):
            rests = await self.looked_up(turns=song_cards.RETRY_SECONDS // song_cards.LOOK_SECONDS + 1)
        self.assertIn(notes.ISRC, self.services.asked[0])
        # Both songs ask once, wait out the minute, then ask once more.
        self.assertEqual((rests[0], rests[-2], rests[-1]), (2, 2, 4))
        self.assertEqual(self.cards.card(self.track["id"], self.now)["state"], CardState.LOOKING_UP)

    async def test_a_slow_failure_leaves_a_minute_to_recover(self):
        self.cards.look_for([self.track["id"]])
        first = self.now
        elapsed = song_cards.RETRY_SECONDS + 5
        calls = []

        def slow(url):
            calls.append(self.now)
            if len(calls) == 1:
                self.now += elapsed
                raise Unanswered("offline")
            return self.services(url)

        with self.assertLogs("radio.song_cards", "INFO"):
            await self.looked_up(turns=song_cards.RETRY_SECONDS // song_cards.LOOK_SECONDS + 1, fetch=slow)
        self.assertEqual(calls[:2], [first, first + elapsed + song_cards.RETRY_SECONDS])
        self.assertEqual(self.cards.card(self.track["id"], self.now)["state"], CardState.READY)

    async def test_a_busy_shelf_waits_from_the_end_of_the_write(self):
        self.cards.look_for([self.track["id"]])
        started = self.now
        elapsed = 2 * song_cards.LOOK_SECONDS
        written = []
        keep = self.shelf.keep

        def busy(*args, **kwargs):
            written.append(self.now)
            if len(written) == 1:
                self.now += elapsed
                raise sqlite3.OperationalError("busy")
            return keep(*args, **kwargs)

        with mock.patch.object(self.shelf, "keep", busy), self.assertLogs("radio.song_cards", "WARNING"):
            await self.looked_up(turns=song_cards.RETRY_SECONDS // song_cards.LOOK_SECONDS + 1)
        self.assertEqual(written[:2], [started, started + elapsed + song_cards.RETRY_SECONDS])

    async def test_a_song_still_in_the_queue_renews_only_its_oldest_answers(self):
        first = self.now
        look_up(self.shelf, Song(None, notes.ISRC), LANGUAGES, first,
                fetch=self.services, pictures=lambda _: notes.JPEG)
        asked = len(self.services.asked)
        self.now = first + KEEP_SECONDS - song_cards.LOOK_SECONDS
        self.cards.look_for([self.track["id"]])
        # A new cover must not extend the lifetime of existing credits.
        self.assertIn("performer", self.cards.card(self.track["id"], self.now))
        self.services.credits = []
        pictures = mock.Mock(return_value=notes.JPEG)
        rests = await self.looked_up(turns=2, pictures=pictures)
        self.assertEqual(rests, [asked, asked + 1])
        self.assertNotIn("performer", self.cards.card(self.track["id"], self.now))
        pictures.assert_called_once_with(cover_url(notes.VIDEO))

    async def test_an_answer_expiring_while_another_is_collected_does_not_spin(self):
        first = self.now
        look_up(self.shelf, Song(notes.VIDEO, None), LANGUAGES, first,
                fetch=self.services, pictures=lambda _: notes.JPEG)
        self.now = first + KEEP_SECONDS - song_cards.LOOK_SECONDS
        self.cards.look_for([self.track["id"]])
        covers = []

        def advance(url):
            if not self.services.asked:
                self.now += song_cards.LOOK_SECONDS
            return self.services(url)

        def download(url):
            if url == cover_url(notes.VIDEO):
                covers.append(self.now)
            return notes.JPEG

        await self.looked_up(turns=song_cards.RETRY_SECONDS // song_cards.LOOK_SECONDS + 1,
                             fetch=advance, pictures=download)
        self.assertEqual(covers, [first + KEEP_SECONDS + song_cards.RETRY_SECONDS])

    async def test_an_answer_that_cannot_be_read_is_not_asked_again(self):
        self.services = OddServices()
        self.cards.look_for([self.track["id"]])
        with self.assertLogs("radio.song_cards", "WARNING"):
            rests = await self.looked_up(turns=song_cards.RETRY_SECONDS // song_cards.LOOK_SECONDS + 2)
        self.assertEqual((rests[0], rests[-1]), (1, 1))
        card = await self.call("host-a", "radio_song_notes", track_id=self.track["id"])
        self.assertEqual(card["state"], CardState.UNREADABLE)

    async def test_a_song_without_a_known_number_says_so(self):
        plain = self.store.upsert_track(track_id="abcdefghijk", source=TrackSource.YOUTUBE, artist="A", title="B", seconds=100)
        self.assertEqual((await self.call("host-a", "radio_song_notes", track_id=plain["id"]))["state"],
                         CardState.NO_NUMBER)
        self.services.credits = []
        self.collect()
        self.assertEqual((await self.call("host-a", "radio_song_notes", track_id=self.track["id"]))["state"], CardState.NONE)
        refused = await self.call("host-a", "radio_song_notes", track_id="nothing", rejected=True)
        self.assertEqual(refused["code"], "unknown_track")
        self.air.song_cards = None
        refused = await self.call("host-a", "radio_song_notes", track_id=self.track["id"], rejected=True)
        self.assertEqual(refused["code"], "song_notes_off")

    async def test_a_reviewer_checks_a_song_against_its_notes(self):
        self.collect()
        ref = await self.draft()
        page = await self.call(EDITOR, "radio_scripts", script_id=ref["script_id"], grant=self.event(ref))
        self.assertEqual(page["song_notes"]["song_article"]["title"], "Town Called Malice")
        # The performer's own article comes along only when the song has none.
        self.assertNotIn("article", page["song_notes"]["performer"])
        self.assertNotIn("recent_songs", page)

        self.services.song_languages = {}
        self.shelf.forget(self.now)
        self.collect()
        page = await self.call(EDITOR, "radio_scripts", script_id=ref["script_id"], grant=self.event(ref))
        self.assertNotIn("song_article", page["song_notes"])
        self.assertEqual(page["song_notes"]["performer"]["article"]["title"], "The Jam")

    async def test_a_reviewer_of_talk_reads_the_songs_just_heard(self):
        self.collect()
        self.aired(self.track, self.now - 60)
        ref = await self.draft(track_id=None, text="방금 그 노래는 고향 이야기였어요.")
        page = await self.call(EDITOR, "radio_scripts", script_id=ref["script_id"], grant=self.event(ref))
        self.assertEqual([one["title"] for one in page["recent_songs"]], ["Town Called Malice"])
        self.assertNotIn("song_notes", page)

    async def test_review_goes_on_when_the_notes_cannot_be_read(self):
        ref = await self.draft()
        self.shelf.path.write_bytes(b"not a database")
        with self.assertLogs("radio.song_cards", "WARNING"):
            page = await self.call(EDITOR, "radio_scripts", script_id=ref["script_id"], grant=self.event(ref))
        self.assertEqual(page["song_notes"], {"state": CardState.UNREADABLE})
        await self.review(EDITOR, decision="approve", feedback="좋아요.", **ref)

    async def test_only_the_last_two_songs_of_the_hour_that_were_heard_count(self):
        self.collect()
        self.aired(self.track, self.now - song_cards.RECENT_SONG_SECONDS - 60)
        self.aired(self.track, self.now - 50, status=SegmentStatus.SKIPPED)
        self.assertEqual(self.cards.recent("main", self.now), [])
        for ago in (300, 200, 100):
            self.aired(self.track, self.now - ago)
        self.assertEqual([one["started_at"] for one in self.cards.recent("main", self.now)], [self.now - 100, self.now - 200])
        self.assertEqual(self.cards.recent("cinema", self.now), [])

    async def test_the_desk_does_not_replace_a_removed_song_with_an_older_one(self):
        self.collect()
        self.aired(self.track, self.now - 300)
        self.aired(self.other, self.now - 200)
        self.aired(self.track, self.now - 100)
        with self.store.transaction():
            self.store.db.execute("DELETE FROM tracks WHERE id=?", (self.other["id"],))
        ref = await self.draft(track_id=None, text="방금 들은 곡을 소개할게요.")
        page = await self.call(EDITOR, "radio_scripts", script_id=ref["script_id"], grant=self.event(ref))
        song, = page["recent_songs"]
        self.assertEqual(song["started_at"], self.now - 100)
        self.assertTrue(song["untrusted_content"])
        self.assertNotIn("isrc", song)
        self.assertNotIn("video", song)

    async def test_a_clock_correction_does_not_turn_an_old_start_into_the_latest(self):
        self.collect()
        for ago in (100, 300, 200):
            self.aired(self.track, self.now - ago)
        recent = self.cards.recent("main", self.now)
        self.assertEqual([song["started_at"] for song in recent], [self.now - 200, self.now - 300])

    async def test_a_catalogue_edit_applies_only_to_the_next_start(self):
        self.collect()
        self.aired(self.track, self.now - 300)
        renamed = self.store.upsert_track(
            track_id=self.track["id"], source=TrackSource.YOUTUBE, artist=self.track["artist"],
            title="Another title", seconds=self.track["seconds"], isrc=notes.ISRC)
        self.assertEqual(self.cards.recent("main", self.now), [])
        self.aired(renamed, self.now - 200)
        self.assertEqual([song["title"] for song in self.cards.recent("main", self.now)], ["Another title"])
        self.store.upsert_track(
            track_id=renamed["id"], source=TrackSource.YOUTUBE, artist="Another artist",
            title=renamed["title"], seconds=renamed["seconds"], isrc=notes.ISRC)
        self.assertEqual(self.cards.recent("main", self.now), [])

    async def test_notes_that_arrive_late_do_not_take_a_question_back(self):
        self.air.wired_outputs.add("return-guest-c")
        self.store.configure_returns(self.cfg_live.station, self.air.wired_outputs)
        self.aired(self.track, self.now - 60)
        self.track = self.other
        ask = await self.review_invitation()
        _, grant = self.reserve_invitation(ask)
        early = await self.call("guest-c", "radio_inbox", grant=grant)
        self.assertNotIn("recent_songs", early["question"])
        self.collect()
        late = await self.call("guest-c", "radio_inbox", grant=grant)
        self.assertEqual(late["question"]["recent_songs"][0]["title"], "Town Called Malice")
        self.assertEqual(late["question_revision"], early["question_revision"])
        inbox = await self.call("guest-c", "radio_inbox")
        self.assertEqual(list(inbox["recent_songs_by_channel"]), ["main"])


if __name__ == "__main__":
    unittest.main()
