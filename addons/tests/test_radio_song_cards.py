"""A host, a guest and a reviewer read the station researcher's song cards.

In radio_lookup_cases.ml, priority and timing exercise the live queue and retries.
The slow_failure and expired_on_arrival cases advance the collector's own clock.
The service tests in test_radio_song_notes.py cover failed writes and malformed
replies. Here the real desk sees the same mock time as the station.
"""

from __future__ import annotations

import asyncio
import json
from pathlib import Path
import sys
import unittest
from unittest import mock

TESTS_DIR = Path(__file__).resolve().parent
sys.path[:0] = [str(TESTS_DIR), str(TESTS_DIR.parent / "radio"), str(TESTS_DIR.parent)]

from song_cards import NotesUnavailable, References, SongCards  # noqa: E402
from models import SegmentKind, SegmentStatus, TrackSource  # noqa: E402
from search import TrackSearcher  # noqa: E402
from worker import RadioWorker  # noqa: E402
from radio_script_desk_case import EDITOR, STATION, ScriptDeskCase  # noqa: E402
from test_radio_store_in_ocaml import PROGRAM  # noqa: E402
# Kept as a module, so that this file does not run its tests again.
import test_radio_song_notes as notes  # noqa: E402


class StationCards(SongCards):
    """The desk keeps its queue between frames without polling external services."""

    def __init__(self, state, directory, clock):
        super().__init__(PROGRAM, state, directory, "ko-KR")
        self._arguments = ("--song-desk", str(state), str(directory))
        self.clock = clock

    async def _exchange(self, question):
        return await super()._exchange([self.clock(), question])


class SongCardTests(ScriptDeskCase):
    async def asyncSetUp(self):
        await super().asyncSetUp()
        search = TrackSearcher(self.store, allow_youtube=False, allow_live_network=False)
        self.worker = RadioWorker(self.store, self.cfg_live, search, self.air)
        self.other = self.track
        self.track = self.store.upsert_track(
            track_id=notes.VIDEO, source=TrackSource.YOUTUBE, artist="The Jam", title="Town Called Malice",
            seconds=170, isrc=notes.ISRC)
        self.speech["track_id"] = self.track["id"]
        self.shelf = notes.NotesShelf(self.root / "song-notes.sqlite3")
        self.cards = self.air.song_cards = StationCards(self.store.state_dir, self.root, lambda: self.now)
        self.addAsyncCleanup(self.cards.close)
        self.services = notes.Services()

    def collect(self, *, at=None, **options):
        result = notes.collect(self.shelf, self.now if at is None else at, services=self.services, **options)
        self.assertIn("valid_until", result)
        return result["valid_until"]

    def aired(self, track, at, status=SegmentStatus.FINISHED):
        seg = self.store.enqueue_segment(channel="main", kind=SegmentKind.TRACK, duration=5.0,
                                         track_id=track["id"], now=at)
        self.store.start_segment(seg["id"], at)
        self.store.finish_segment(seg["id"], status, at + 5)

    def before_return(self, change):
        """Change station state after the real desk has read it but before the caller sees it."""
        exchange = self.cards._exchange

        async def delayed(question):
            reply = await exchange(question)
            change()
            return reply

        return mock.patch.object(self.cards, "_exchange", side_effect=delayed)

    async def check_failure(self, question, expected):
        request = self.cards.request_until
        replies = []

        async def receive(line, deadline):
            reply = await request(line, deadline)
            replies.append(json.loads(reply))
            return reply

        with mock.patch.object(self.cards, "request_until", side_effect=receive), self.assertRaises(NotesUnavailable):
            await self.cards._exchange(question)
        self.assertEqual(replies, [expected])

    async def test_a_search_requests_the_song_and_the_host_reads_the_collected_card(self):
        before = await self.call("host-a", "radio_song_notes", track_id=notes.VIDEO)
        self.assertEqual(before["state"], "not_looked_up")
        found = await self.call("host-a", "radio_search", query="Town Called Malice", source="catalog", channel="main")
        self.assertIn(notes.VIDEO, [one["id"] for one in found["tracks"]])
        waiting = await self.call("host-a", "radio_song_notes", track_id=notes.VIDEO)
        self.assertEqual(waiting["state"], "looking_up")

        self.collect()
        card = await self.call("host-a", "radio_song_notes", track_id=notes.VIDEO)
        self.assertEqual(card["track_id"], notes.VIDEO)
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

    async def test_whole_search_is_validated_before_any_song_is_requested(self):
        malformed = [
            ["search", [notes.VIDEO, "not-an-id"]],
            ["search", [notes.VIDEO, None]],
            ["search", [notes.VIDEO], True],
            ["card", notes.VIDEO, 1],
            ["recent", "not a channel"],
            ["collect", notes.VIDEO],
        ]
        for question in malformed:
            with self.subTest(question=question):
                await self.check_failure(question, {"refused": "invalid_frame"})
        self.assertEqual((await self.cards.card(notes.VIDEO))["state"], "not_looked_up")

        # A bad second catalogue row also keeps the first song out of the queue.
        with self.store.transaction():
            self.store.db.execute("UPDATE tracks SET artist=? WHERE id=?", (b"invalid artist", self.other["id"]))
        await self.check_failure(["search", [notes.VIDEO, self.other["id"]]], {"unavailable": "read"})
        self.assertEqual((await self.cards.card(notes.VIDEO))["state"], "not_looked_up")
        await self.cards.look_for([notes.VIDEO])
        self.assertEqual((await self.cards.card(notes.VIDEO))["state"], "looking_up")

    async def test_search_uses_distinct_known_songs_in_request_order(self):
        others = [self.store.upsert_track(
            track_id=f"0123456789{i}", source=TrackSource.YOUTUBE, artist="Guest", title=f"Song {i}",
            seconds=100, isrc=f"GBAKW820100{i}")["id"] for i in (1, 2, 3)]
        absent = "apple:123456"
        self.assertIsNone(await self.cards.card(absent))
        self.assertIsNone(await self.cards._exchange(["search", []]))
        await self.cards.look_for([absent, notes.VIDEO, notes.VIDEO, *others])
        states = [(await self.cards.card(track))["state"] for track in [notes.VIDEO, *others]]
        self.assertEqual(states, ["looking_up", "looking_up", "looking_up", "not_looked_up"])

    async def test_the_reader_rejects_wrong_ids_hidden_fields_and_unmarked_outside_material(self):
        self.collect()
        card = await self.cards.card(notes.VIDEO)
        self.assertEqual(card["state"], "ready")
        for change in ({"track_id": self.other["id"]}, {"untrusted_content": False}, {"video": notes.VIDEO}):
            with self.subTest(change=change):
                reply = json.dumps({"ok": {**card, **change}}).encode() + b"\n"
                with mock.patch.object(self.cards, "request_until", return_value=reply):
                    with self.assertRaises(NotesUnavailable):
                        await self.cards.card(notes.VIDEO)
        self.aired(self.track, self.now - 60)
        song, = await self.cards.recent("main")
        mixed = json.dumps({"ok": [song, {**song, "started_at": True}]}).encode() + b"\n"
        with mock.patch.object(self.cards, "request_until", return_value=mixed):
            with self.assertRaises(NotesUnavailable):
                await self.cards.recent("main")

    async def test_a_song_still_in_the_queue_renews_only_its_oldest_answers(self):
        expiry = self.now + notes.KEEP_SECONDS
        self.assertEqual(self.collect(video=None), expiry)
        asked = len(self.services.asked)
        self.now = expiry - 1
        await self.cards.look_for([notes.VIDEO])
        self.assertIn("performer", await self.cards.card(notes.VIDEO))
        self.services.credits = []
        pictures = mock.Mock(return_value=notes.JPEG)
        self.assertEqual(self.collect(pictures=pictures), expiry)
        self.assertEqual(len(self.services.asked), asked)
        self.now = expiry
        self.assertEqual((await self.cards.card(notes.VIDEO))["state"], "looking_up")
        self.assertEqual(self.collect(pictures=pictures), expiry - 1 + notes.KEEP_SECONDS)
        self.assertEqual(len(self.services.asked), asked + 1)
        pictures.assert_called_once_with(notes.COVER_URL)
        renewed = await self.cards.card(notes.VIDEO)
        self.assertEqual(renewed["state"], "none")
        self.assertNotIn("performer", renewed)

    async def test_a_song_without_a_known_number_says_so(self):
        plain = await self.call("host-a", "radio_song_notes", track_id=self.other["id"])
        self.assertEqual(plain["state"], "no_number")
        self.services.credits = []
        self.collect()
        self.assertEqual((await self.call("host-a", "radio_song_notes", track_id=notes.VIDEO))["state"], "none")
        for track in ("nothing", "apple:123456"):
            refused = await self.call("host-a", "radio_song_notes", track_id=track, rejected=True)
            self.assertEqual(refused["code"], "unknown_track")
        self.air.song_cards = None
        refused = await self.call("host-a", "radio_song_notes", track_id=notes.VIDEO, rejected=True)
        self.assertEqual(refused["code"], "song_notes_off")

    async def test_a_stopped_researcher_does_not_break_search_or_return_old_material(self):
        self.collect()
        self.assertEqual((await self.cards.card(notes.VIDEO))["state"], "ready")
        await self.cards.close()
        self.assertFalse(self.cards.running)
        found = await self.call("host-a", "radio_search", query="Town Called Malice", source="catalog", channel="main")
        self.assertIn(notes.VIDEO, [track["id"] for track in found["tracks"]])
        card = await self.call("host-a", "radio_song_notes", track_id=notes.VIDEO)
        self.assertEqual(card, {"track_id": notes.VIDEO, "artist": "The Jam",
                                "title": "Town Called Malice", "state": "unavailable"})

    async def test_a_stalled_reader_has_one_deadline_for_the_whole_view(self):
        references = References(self.cards, self.store.get_track)
        references.card(self.track)
        references.card(self.other)
        references.recent("main")

        async def stall(*args, **kwargs):
            await asyncio.Event().wait()

        with mock.patch("song_cards.HOST_PIPE_TIMEOUT_SECONDS", 0.1), \
                mock.patch.object(self.cards, "card", side_effect=stall) as read, \
                mock.patch.object(self.cards, "recent") as channels:
            await asyncio.wait_for(references.read(), 3)
        read.assert_awaited_once()
        channels.assert_not_awaited()
        for track in (self.track, self.other):
            self.assertEqual(references.card(track), {"state": "unavailable"})
        self.assertIsNone(references.recent("main"))

    async def test_the_host_must_still_be_on_the_roster_after_the_exchange(self):
        def remove_host():
            self.cfg.write_text(STATION.replace("host-a", "host-x"))
            self.cfg_live.reload_strict()

        for tool, args in [
            ("radio_song_notes", {"track_id": notes.VIDEO}),
            ("radio_search", {"query": "Town Called Malice", "source": "catalog", "channel": "main"}),
        ]:
            with self.subTest(tool=tool):
                self.cfg.write_text(STATION)
                self.cfg_live.reload_strict()
                with self.before_return(remove_host) as read:
                    result = await self.call("host-a", tool, rejected=True, **args)
                read.assert_awaited_once()
                self.assertEqual(result["code"], "unauthorized_participant")
                self.assertNotIn("tracks", result)
                self.assertNotIn("title", result)

    async def test_a_withdrawn_review_cannot_read_the_draft_after_waiting_for_the_card(self):
        ref = await self.draft()
        grant = self.event(ref)
        with self.before_return(lambda: self.air.scripts.cancel("host-a", **ref)) as read:
            denied = await self.call(EDITOR, "radio_scripts", grant=grant, rejected=True)
        read.assert_awaited_once()
        self.assertEqual(denied["code"], "refused")
        self.assertNotIn("history", denied)
        self.assertNotIn("song_notes", denied)

    def rename(self, title):
        return self.store.upsert_track(
            track_id=notes.VIDEO, source=TrackSource.YOUTUBE, artist=self.track["artist"],
            title=title, seconds=self.track["seconds"], isrc=notes.ISRC)

    async def test_a_relabelled_recording_cannot_inherit_an_in_flight_card(self):
        self.collect()
        with self.before_return(lambda: self.rename("Another title")) as read:
            card = await self.call("host-a", "radio_song_notes", track_id=notes.VIDEO)
        read.assert_awaited_once()
        self.assertEqual(card, {"track_id": notes.VIDEO, "artist": "The Jam",
                                "title": "Another title", "state": "unreadable"})
        self.rename(self.track["title"])
        ref = await self.draft()
        with self.before_return(lambda: self.rename("Updated title")) as read:
            page = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        read.assert_awaited_once()
        self.assertEqual(page["song_notes"], {"state": "unreadable"})

    async def test_a_reviewer_checks_a_song_against_its_notes(self):
        self.collect(at=self.now - notes.KEEP_SECONDS + 1)
        ref = await self.draft()
        page = await self.call(EDITOR, "radio_scripts", script_id=ref["script_id"], grant=self.event(ref))
        self.assertEqual(page["song_notes"]["song_article"]["title"], "Town Called Malice")
        # The performer's own article comes along only when the song has none.
        self.assertNotIn("article", page["song_notes"]["performer"])
        self.assertNotIn("recent_songs", page)

        self.services.song_languages = {}
        self.now += 1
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

    async def test_a_late_recent_list_keeps_only_the_still_matching_recordings(self):
        self.collect()
        other = self.store.upsert_track(
            track_id=self.other["id"], source=TrackSource.YOUTUBE, artist=self.track["artist"],
            title="Town Called Malice (single)", seconds=self.track["seconds"], isrc=notes.ISRC)
        self.aired(other, self.now - 120)
        self.aired(self.track, self.now - 60)
        ref = await self.draft(track_id=None, text="방금 들은 곡 이야기예요.")

        def remove():
            with self.store.transaction():
                self.store.db.execute("DELETE FROM tracks WHERE id=?", (notes.VIDEO,))

        for label, change in [("rename", lambda: self.rename("Another title")), ("remove", remove)]:
            with self.subTest(change=label):
                self.rename(self.track["title"])
                before = await self.cards.recent("main")
                self.assertEqual([row["track_id"] for row in before], [notes.VIDEO, other["id"]])
                with self.before_return(change) as read:
                    page = await self.call(EDITOR, "radio_scripts", script_id=ref["script_id"], grant=self.event(ref))
                read.assert_awaited_once()
                self.assertEqual([row["track_id"] for row in page["recent_songs"]], [other["id"]])

    async def test_review_goes_on_when_the_notes_cannot_be_read(self):
        ref = await self.draft()
        self.shelf.path.write_bytes(b"not a database")
        with self.assertLogs("radio.song_cards", "WARNING"):
            page = await self.call(EDITOR, "radio_scripts", script_id=ref["script_id"], grant=self.event(ref))
        self.assertEqual(page["song_notes"], {"state": "unavailable"})
        await self.review(EDITOR, decision="approve", feedback="좋아요.", **ref)

    async def test_only_the_last_two_starts_in_playout_order_within_the_hour_count(self):
        self.collect()
        self.aired(self.track, self.now - 3601)
        self.aired(self.track, self.now - 50, status=SegmentStatus.SKIPPED)
        self.assertEqual(await self.cards.recent("main"), [])
        # The clock moved back between the first and second starts.
        for ago in (100, 300, 200):
            self.aired(self.track, self.now - ago)
        recent = await self.cards.recent("main")
        self.assertEqual([one["started_at"] for one in recent], [self.now - 200, self.now - 300])
        self.assertEqual(await self.cards.recent("cinema"), [])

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

    async def test_a_catalogue_edit_applies_only_to_the_next_start(self):
        self.collect()
        self.aired(self.track, self.now - 300)
        renamed = self.rename("Another title")
        self.assertEqual(await self.cards.recent("main"), [])
        self.aired(renamed, self.now - 200)
        self.assertEqual([song["title"] for song in await self.cards.recent("main")], ["Another title"])
        self.store.upsert_track(
            track_id=renamed["id"], source=TrackSource.YOUTUBE, artist="Another artist",
            title=renamed["title"], seconds=renamed["seconds"], isrc=notes.ISRC)
        self.assertEqual(await self.cards.recent("main"), [])

    async def test_notes_that_arrive_late_do_not_take_a_question_back(self):
        self.air.wired_outputs.add("return-guest-c")
        self.store.configure_returns(self.cfg_live.station, self.air.wired_outputs)
        self.aired(self.track, self.now - 60)
        self.track = self.other
        ask = await self.review_invitation()
        _, grant = self.reserve_invitation(ask)
        early = await self.call("guest-c", "radio_inbox", grant=grant)
        self.assertNotIn("recent_songs", early["question"])
        self.assertNotIn("recent_songs_state", early["question"])
        with mock.patch.object(self.cards, "recent", side_effect=NotesUnavailable):
            missing = await self.call("guest-c", "radio_inbox", grant=grant)
            self.assertEqual(missing["question"]["recent_songs_state"], "unavailable")
            self.assertEqual(missing["question_revision"], early["question_revision"])
            inbox = await self.call("guest-c", "radio_inbox")
            self.assertEqual(inbox["recent_songs_unavailable"], ["main"])
            self.assertNotIn("recent_songs_by_channel", inbox)
        self.collect()
        late = await self.call("guest-c", "radio_inbox", grant=grant)
        self.assertEqual(late["question"]["recent_songs"][0]["title"], "Town Called Malice")
        self.assertEqual(late["question_revision"], early["question_revision"])
        inbox = await self.call("guest-c", "radio_inbox")
        self.assertEqual(list(inbox["recent_songs_by_channel"]), ["main"])

        # The wire was disconnected while the researcher was answering.
        with self.before_return(lambda: self.air.wired_outputs.remove(late["output"])) as read:
            recalled = await self.call("guest-c", "radio_inbox", grant=grant)
        read.assert_awaited_once()
        self.assertEqual(recalled["ask_id"], ask["ask_id"])
        self.assertNotIn("question", recalled)
        self.assertNotIn("question_revision", recalled)


if __name__ == "__main__":
    unittest.main()
