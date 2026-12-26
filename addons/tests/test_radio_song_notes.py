"""What a listener can read about a song, from the services' answers to the page."""

from __future__ import annotations

import asyncio
from datetime import datetime
from io import BytesIO
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock
import urllib.error
from urllib.parse import parse_qs, urlsplit
from zoneinfo import ZoneInfo

TESTS_DIR = Path(__file__).resolve().parent
sys.path[:0] = [str(TESTS_DIR), str(TESTS_DIR.parent / "radio"), str(TESTS_DIR.parent)]

from aiohttp.test_utils import TestClient, TestServer, unused_port  # noqa: E402

import song_notes  # noqa: E402
from song_notes import NotesShelf, Picture, Song, Unanswered  # noqa: E402
from air import AirEngine, LocalPlayback  # noqa: E402
from models import LiveConfig, SegmentKind, SegmentStatus, TrackSource  # noqa: E402
from search import TrackSearcher  # noqa: E402
from store import RadioStore  # noqa: E402
from test_radio_web import SAMPLE_STATION_TOML, FakeVoice, radio_web  # noqa: E402

ISRC = "GBAKW8201004"
ARTIST = "23228f18-01d5-493e-94ce-cfcde82a8db2"
VIDEO = "YfpRm-p7qlY"
ENTITY = "Q507327"
JPEG = Picture("image/jpeg", b"\xff\xd8\xff picture")
PHOTO_URL = "https://upload.wikimedia.org/photo.jpg"


class Services:
    """MusicBrainz, Wikidata and Wikipedia, each answer in the shape the real one has."""

    def __init__(self):
        self.asked: list[str] = []
        self.silent: tuple[str, ...] = ()
        self.credits = [[ARTIST]]
        self.languages = {"kowiki": "더 잼", "enwiki": "The Jam"}
        self.licence = {"Artist": {"value": '<a href="//x">Some&amp;one</a>'}, "LicenseShortName": {"value": "CC BY 2.0"}}
        self.releases = [
            ("Second", "Album", [], "1978-11-03"), ("First", "Album", [], "1977"),
            ("On Stage", "Album", ["Live"], "1982-12-10"), ("Undated", "Album", [], ""),
        ]

    def __call__(self, url: str):
        self.asked.append(url)
        where, query = urlsplit(url), {key: values[0] for key, values in parse_qs(urlsplit(url).query).items()}
        if any(part in url for part in self.silent):
            return None
        if where.path.startswith("/ws/2/isrc/"):
            return {"recordings": [{"artist-credit": [{"artist": {"id": one}} for one in credit]} for credit in self.credits]}
        if where.path.startswith("/ws/2/artist/"):
            return {"name": "The Jam", "relations": [
                {"type": "official homepage", "ended": False, "url": {"resource": "https://example.com"}},
                {"type": "wikidata", "ended": False, "url": {"resource": f"https://www.wikidata.org/wiki/{ENTITY}"}},
            ]}
        if where.path == "/ws/2/release-group":
            start = int(query["offset"])
            return {"release-group-count": len(self.releases), "release-groups": [
                {"title": title, "primary-type": kind, "secondary-types": extra, "first-release-date": date}
                for title, kind, extra, date in self.releases[start:start + int(query["limit"])]]}
        if where.hostname == "www.wikidata.org":
            wanted = query["sitefilter"].split("|")
            return {"entities": {ENTITY: {"sitelinks": {
                site: {"title": title} for site, title in self.languages.items() if site in wanted}}}}
        if query["prop"] == "imageinfo":
            return {"query": {"pages": [{"imageinfo": [{
                "thumburl": PHOTO_URL, "descriptionurl": "https://commons.wikimedia.org/wiki/File:Jam.jpg",
                "extmetadata": self.licence}]}]}}
        return {"query": {"pages": [{
            "extract": "A band from Woking. They made six albums.\nA second paragraph.",
            "fullurl": f"https://{where.hostname}/wiki/The_Jam", "pageimage": "Jam.jpg"}]}}


class SongNotesLookupTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.shelf = NotesShelf(Path(tmp.name) / "notes.sqlite3")
        self.services = Services()
        self.pictures: list[str] = []

    def look_up(self, song=Song(VIDEO, ISRC), now=1000.0, picture=JPEG):
        def fetch_picture(url):
            self.pictures.append(url)
            return picture

        song_notes.look_up(self.shelf, song, ("ko", "en"), now, fetch=self.services, pictures=fetch_picture)

    def kept(self, key, since=0.0):
        return self.shelf.answers([key], since).get(key, "nothing kept")

    def test_an_artist_page_carries_its_source_and_the_photo_its_credit(self):
        self.look_up()
        self.assertEqual(self.kept(f"artist:{ARTIST}"), {
            "name": "The Jam",
            "about": {
                "text": "A band from Woking. They made six albums.", "licence": "CC BY-SA 4.0",
                "source": "https://ko.wikipedia.org/wiki/The_Jam",
                "photo": {"source": "https://commons.wikimedia.org/wiki/File:Jam.jpg", "credit": "Some&one · CC BY 2.0",
                          "key": song_notes.picture_key(PHOTO_URL)},
            },
            "albums": [{"title": "First", "year": 1977}, {"title": "Second", "year": 1978}],
        })
        self.assertEqual(self.shelf.picture(self.kept(f"cover:{VIDEO}")), JPEG)

    def test_what_is_kept_is_not_asked_again_until_it_is_old(self):
        self.look_up()
        asked = len(self.services.asked)
        self.look_up(now=2000.0)
        self.assertEqual((len(self.services.asked), len(self.pictures)), (asked, 2))
        self.look_up(now=1001.0 + song_notes.KEEP_SECONDS)
        self.assertEqual((len(self.services.asked), len(self.pictures)), (asked * 2, 4))
        self.shelf.forget(1000.0 + song_notes.KEEP_SECONDS)
        self.assertEqual(self.shelf.picture(song_notes.picture_key(PHOTO_URL)), JPEG)
        self.shelf.forget(1001.0 + song_notes.KEEP_SECONDS)
        self.assertIsNone(self.shelf.picture(song_notes.picture_key(PHOTO_URL)))

    def test_a_silent_service_leaves_its_own_answer_open_and_keeps_the_rest(self):
        self.services.silent = ("wikipedia.org",)
        with self.assertRaises(Unanswered):
            self.look_up()
        self.assertEqual(self.kept(f"isrc:{ISRC}"), ARTIST)
        self.assertEqual(self.kept(f"artist:{ARTIST}"), "nothing kept")
        self.services.silent = ()
        self.look_up()
        self.assertEqual(self.kept(f"artist:{ARTIST}")["name"], "The Jam")

    def test_a_number_that_names_two_artists_names_nobody(self):
        self.services.credits = [[ARTIST], ["f" * 8 + ARTIST[8:]]]
        self.look_up()
        self.assertIsNone(self.kept(f"isrc:{ISRC}"))
        self.assertEqual(len(self.services.asked), 1)

    def test_a_guest_on_the_recording_is_not_the_artist(self):
        self.services.credits = [[ARTIST, "f" * 8 + ARTIST[8:]]]
        self.look_up()
        self.assertEqual(self.kept(f"isrc:{ISRC}"), ARTIST)

    def test_the_page_is_in_english_when_the_stations_language_has_none(self):
        del self.services.languages["kowiki"]
        self.look_up()
        self.assertEqual(self.kept(f"artist:{ARTIST}")["about"]["source"], "https://en.wikipedia.org/wiki/The_Jam")

    def test_a_photo_needs_both_a_maker_and_a_free_licence(self):
        credited = self.services.licence
        for licence in (
            {},
            {"Artist": credited["Artist"]},
            {"LicenseShortName": credited["LicenseShortName"]},
            {**credited, "Artist": {"value": None}},
            {**credited, "Artist": {"value": "<span>&nbsp;</span>"}},
            {**credited, "NonFree": {"value": "true"}},
        ):
            with self.subTest(licence=licence):
                self.services.licence = licence
                found = song_notes.artist_notes(self.services, ARTIST, ("en",))
                self.assertIsNone(found["about"]["photo"])
                self.assertTrue(found["about"]["text"])

    def test_albums_come_from_every_page_or_not_at_all(self):
        page = song_notes.MUSICBRAINZ_PAGE
        self.services.releases = [(f"Album {n}", "Album", [], f"{1900 + n // 10}") for n in range(page + 5)]
        self.assertEqual(len(song_notes.albums(self.services, ARTIST)), page + 5)
        self.services.releases = [("One", "Album", [], "1990")] * (page * song_notes.MAX_ALBUM_PAGES + 1)
        self.assertEqual(song_notes.albums(self.services, ARTIST), [])

    def test_the_opening_ends_with_a_whole_sentence(self):
        self.assertEqual(song_notes.opening("One.  Two.\nThree.", 40), "One. Two.")
        self.assertEqual(song_notes.opening("One is short. Two is much longer than that.", 20), "One is short.")
        self.assertEqual(song_notes.opening("No full stop anywhere in this line", 14), "No full stop…")

    def test_a_busy_catalogue_is_asked_again_a_gap_apart(self):
        clock, waits, answers = [0.0], [], [None, None, {"ok": 1}]

        def sleep(seconds):
            waits.append(seconds)
            clock[0] += seconds

        ask = song_notes.paced(lambda url: answers.pop(0), sleep=sleep, clock=lambda: clock[0])
        self.assertEqual(ask(f"{song_notes.MUSICBRAINZ}/isrc/{ISRC}"), {"ok": 1})
        self.assertEqual(waits, [0.0, song_notes.MUSICBRAINZ_GAP_SECONDS, song_notes.MUSICBRAINZ_GAP_SECONDS])
        answers[:] = [None] * song_notes.MUSICBRAINZ_TRIES + ["never reached"]
        self.assertIsNone(ask(f"{song_notes.MUSICBRAINZ}/isrc/{ISRC}"))
        self.assertEqual(answers, ["never reached"])
        self.assertEqual(ask(song_notes.WIKIDATA), "never reached")

    def test_a_picture_is_taken_only_from_known_hosts_and_only_when_it_is_one(self):
        cover = song_notes.cover_url(VIDEO)
        with mock.patch.object(song_notes._NO_REDIRECT_OPENER, "open") as opened:
            for url in ("http://i.ytimg.com/a.jpg", "https://example.com/a.jpg", "https://i.ytimg.com.example.com/a.jpg"):
                self.assertIsNone(song_notes.fetch_picture(url))
            opened.assert_not_called()
            opened.return_value = BytesIO(JPEG.body)
            self.assertEqual(song_notes.fetch_picture(cover), JPEG)
            opened.return_value = BytesIO(b"<svg onload=...>")
            self.assertIsNone(song_notes.fetch_picture(cover))
            opened.return_value = BytesIO(JPEG.body + b"x" * song_notes.MAX_PICTURE_BYTES)
            self.assertIsNone(song_notes.fetch_picture(cover))
            opened.side_effect = urllib.error.HTTPError(cover, 404, "gone", {}, None)
            self.assertIsNone(song_notes.fetch_picture(cover))
            for error in (urllib.error.HTTPError(cover, 503, "busy", {}, None), TimeoutError()):
                opened.side_effect = error
                with self.assertRaises(Unanswered):
                    song_notes.fetch_picture(cover)

    def test_the_stations_language_comes_first(self):
        self.assertEqual(song_notes.reading_languages("ko-KR"), ("ko", "en"))
        self.assertEqual(song_notes.reading_languages("en"), ("en",))
        self.assertEqual(song_notes.reading_languages("../x"), ("en",))


class SongNotesPageTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        data = root / "data"
        data.mkdir(mode=0o700)
        station = data / "station.toml"
        station.write_text(SAMPLE_STATION_TOML, encoding="utf-8")
        os.chmod(station, 0o600)
        self.now = datetime(2026, 6, 15, 16, 20, tzinfo=ZoneInfo("Asia/Seoul")).timestamp()
        self.store = RadioStore(root / "state")
        self.addCleanup(self.store.close)
        config = LiveConfig(data, dynamic_provider=self.store.list_dynamic_channels)
        self.air = AirEngine(self.store, config, FakeVoice(self.store.audio_dir),
                             local_playback=LocalPlayback(enabled=False), clock=lambda: self.now)
        self.addAsyncCleanup(self.air.shutdown)
        self.shelf = NotesShelf(data / "song-notes.sqlite3")
        self.track = self.store.upsert_track(
            track_id=VIDEO, source=TrackSource.YOUTUBE, artist="The Jam", title="Town Called Malice",
            seconds=170, isrc=ISRC)
        port = unused_port()
        app = radio_web.build_app(
            self.store, config, TrackSearcher(self.store, allow_youtube=False), self.air,
            allowed_origin=f"http://127.0.0.1:{port}", local_only=True, notes=self.shelf)
        server = TestServer(app, port=port)
        await server.start_server(auto_decompress=False)
        self.client = TestClient(server)
        self.addAsyncCleanup(self.client.close)

    def aired(self, kind, at, *, words=None, speaker="host-a", status=SegmentStatus.FINISHED, track=None):
        voice = kind is SegmentKind.VOICE
        seg = self.store.enqueue_segment(
            channel="main", kind=kind, duration=5.0, speaker=speaker, speaker_name="Host Alpha", text=words,
            audio_file="intro.mp3" if voice else None, track_id=None if voice else (track or self.track)["id"],
            programme_key="a" * 64, now=at)
        self.store.start_segment(seg["id"], at)
        if status is not SegmentStatus.PLAYING:
            self.store.finish_segment(seg["id"], status, at + 5)
        return seg["id"]

    def keep(self):
        song_notes.look_up(self.shelf, Song(VIDEO, ISRC), ("ko", "en"), self.now, fetch=Services(), pictures=lambda _: JPEG)

    async def page(self, segment):
        reply = await self.client.get(f"/notes/{segment}")
        return await reply.json() if reply.status == 200 else reply.status

    async def test_the_station_keeps_the_artist_page_and_cover_without_fetching_an_uncredited_photo(self):
        services = Services()
        del services.licence["Artist"]
        pictures = mock.Mock(return_value=JPEG)
        song_notes.look_up(self.shelf, Song(VIDEO, ISRC), ("ko", "en"), self.now, fetch=services, pictures=pictures)
        pictures.assert_called_once_with(song_notes.cover_url(VIDEO))
        self.assertIsNone(self.shelf.picture(song_notes.picture_key(PHOTO_URL)))

        song = self.aired(SegmentKind.TRACK, self.now - 10)
        page = await self.page(song)
        self.assertTrue(page["artist"]["about"]["text"])
        self.assertIsNone(page["artist"]["about"]["photo"])
        cover = await self.client.get(page["cover"])
        self.assertEqual((cover.status, await cover.read()), (200, JPEG.body))

    async def test_a_song_opens_its_story_its_artist_and_its_earlier_plays(self):
        self.keep()
        earlier = self.aired(SegmentKind.TRACK, self.now - 3000)
        self.aired(SegmentKind.TRACK, self.now - 2000, status=SegmentStatus.SKIPPED)
        intro = self.aired(SegmentKind.VOICE, self.now - 20, words="The mill town behind this song.")
        song = self.aired(SegmentKind.TRACK, self.now - 10, status=SegmentStatus.PLAYING)
        self.store.attach_intro(song, intro)

        page = await self.page(song)
        self.assertEqual((page["title"], page["performer"]), ("Town Called Malice", "The Jam"))
        self.assertEqual(page["story"], {"speaker": "Host Alpha", "text": "The mill town behind this song."})
        self.assertEqual(page["plays"], {"count": 1, "recent": [
            {"title": "Town Called Malice", "started_at": self.now - 3000}]})
        self.assertEqual(page["artist"]["name"], "The Jam")
        for address in (page["cover"], page["artist"]["about"]["photo"]["url"]):
            picture = await self.client.get(address)
            self.assertEqual((picture.status, picture.content_type, await picture.read()), (200, "image/jpeg", JPEG.body))
            self.assertEqual(picture.headers["X-Content-Type-Options"], "nosniff")

        listed = await (await self.client.get("/playlist?ch=main")).json()
        self.assertEqual({item["id"]: item["cover"] for item in listed["items"] if item["id"] == earlier},
                         {earlier: page["cover"]})

        # A line taken back leaves the page too.
        self.store.db.execute("UPDATE segments SET text=NULL WHERE id=?", (intro,))
        self.assertIsNone((await self.page(song))["story"])

    async def test_a_station_announcement_is_not_the_songs_story(self):
        intro = self.aired(SegmentKind.VOICE, self.now - 20, words="Next, The Jam.", speaker="station")
        song = self.aired(SegmentKind.TRACK, self.now - 10)
        self.store.attach_intro(song, intro)
        self.assertIsNone((await self.page(song))["story"])

    async def test_a_listener_reads_only_what_is_kept(self):
        song = self.aired(SegmentKind.TRACK, self.now - 10)
        with mock.patch.object(song_notes._NO_REDIRECT_OPENER, "open") as opened:
            page = await self.page(song)
            opened.assert_not_called()
        self.assertEqual((page["cover"], page["artist"]), (None, None))
        self.assertEqual((await self.client.get(f"/notes/pictures/{'0' * 64}")).status, 404)

    async def test_one_address_cannot_ask_for_pictures_without_end(self):
        address = f"/notes/pictures/{'0' * 64}"
        answers = [(await self.client.get(address)).status for _ in range(241)]
        self.assertEqual(answers, [404] * 240 + [429])

    async def test_only_a_song_that_aired_this_week_opens(self):
        waiting = self.store.enqueue_segment(
            channel="main", kind=SegmentKind.TRACK, duration=5.0, track_id=self.track["id"], now=self.now)["id"]
        talk = self.aired(SegmentKind.VOICE, self.now - 30, words="Not a song.")
        old = self.aired(SegmentKind.TRACK, self.now - 8 * 86400)
        for refused in (waiting, talk, old, "f" * 64):
            self.assertEqual(await self.page(refused), 404)

    async def test_only_a_linked_recording_can_supply_another_services_cover(self) -> None:
        self.keep()
        apple = self.store.upsert_track(track_id="apple:1440857781", source=TrackSource.APPLE_MUSIC, artist="The Jam",
                                        title="Town Called Malice", seconds=170, isrc=ISRC)
        song = self.aired(SegmentKind.TRACK, self.now - 10, track=apple, status=SegmentStatus.PLAYING)
        # Matching title, artist and ISRC alone do not establish a recording link.
        self.assertEqual(song_notes.songs_ahead(self.store.db), [Song(None, ISRC)])
        self.assertIsNone((await self.page(song))["cover"])

        self.store.link_recordings(f"isrc:{ISRC}", [VIDEO, apple["id"]], isrc=ISRC)
        self.assertEqual(song_notes.songs_ahead(self.store.db), [Song(VIDEO, ISRC)])
        self.assertEqual((await self.page(song))["cover"], song_notes.picture_path(self.shelf.answers(
            [f"cover:{VIDEO}"], 0.0)[f"cover:{VIDEO}"]))

    async def test_listings_survive_an_unreadable_notes_database(self) -> None:
        intro = self.aired(SegmentKind.VOICE, self.now - 20, words="The next song.")
        song = self.aired(SegmentKind.TRACK, self.now - 10)
        self.shelf.path.write_bytes(b"invalid database")
        for path, expected in (("/playlist", [song]), (f"/replays/{'a' * 64}", [intro, song])):
            with self.subTest(path=path), self.assertLogs("radio.song_notes", "WARNING"):
                reply = await self.client.get(f"{path}?ch=main")
                self.assertEqual(reply.status, 200)
                listed = await reply.json()
                self.assertEqual([item["id"] for item in listed["items"]], expected)
                self.assertNotIn("cover", listed["items"][-1])

    async def test_the_station_reads_ahead_and_waits_before_it_asks_a_silent_service_again(self):
        self.store.enqueue_segment(channel="main", kind=SegmentKind.TRACK, duration=5.0, track_id=self.track["id"], now=self.now)
        services, waits = Services(), []
        services.silent = ("musicbrainz.org",)
        moves = [0.0, song_notes.RETRY_SECONDS + 1, 0.0]

        async def sleep(seconds):
            waits.append((seconds, len(services.asked)))
            if not moves:
                raise asyncio.CancelledError
            if step := moves.pop(0):
                self.now += step
                services.silent = ()

        with mock.patch.object(song_notes.asyncio, "sleep", sleep), \
                mock.patch.object(song_notes, "paced", lambda fetch: fetch), self.assertLogs("radio.song_notes", "INFO"):
            with self.assertRaises(asyncio.CancelledError):
                await song_notes.notes_loop(self.store.db, self.shelf, languages=lambda: ("en",),
                                            clock=lambda: self.now, fetch=services, pictures=lambda _: JPEG)
        asked = [count for _, count in waits]
        self.assertEqual(asked[:2], [1, 1])
        self.assertGreater(asked[2], 1)
        self.assertEqual(asked[2], asked[3])
        self.assertEqual(self.shelf.answers([f"artist:{ARTIST}"], 0.0)[f"artist:{ARTIST}"]["name"], "The Jam")


if __name__ == "__main__":
    unittest.main()
