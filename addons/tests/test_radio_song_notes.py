"""What a listener can read about a song, from the services' answers to the page."""

from __future__ import annotations

from contextlib import closing
from datetime import datetime
from io import BytesIO
import os
from pathlib import Path
import sqlite3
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

import song_cards  # noqa: E402
import song_notes  # noqa: E402
import song_sources  # noqa: E402
from song_notes import NotesShelf, Song  # noqa: E402
from song_sources import Picture, Unanswered  # noqa: E402
from air import AirEngine, LocalPlayback  # noqa: E402
from live_voice import station_context  # noqa: E402
from models import LiveConfig, SegmentKind, SegmentStatus, TrackSource  # noqa: E402
from search import TrackSearcher  # noqa: E402
from store import RadioStore  # noqa: E402
from test_radio_web import SAMPLE_STATION_TOML, FakeVoice, radio_web  # noqa: E402

ISRC = "GBAKW8201004"
ARTIST = "23228f18-01d5-493e-94ce-cfcde82a8db2"
VIDEO = "YfpRm-p7qlY"
ENTITY = "Q507327"
WORK = "a4e1f0a5-0c0a-3d0d-8a5e-5a4d1d1b7c11"
SONG_ENTITY = "Q7829909"
JPEG = Picture("image/jpeg", b"\xff\xd8\xff picture")
PHOTO_URL = "https://upload.wikimedia.org/photo.jpg"


class Services:
    """MusicBrainz, Wikidata and Wikipedia, each answer in the shape the real one has."""

    def __init__(self):
        self.asked: list[str] = []
        self.silent: tuple[str, ...] = ()
        self.credits = [[ARTIST]]
        self.works = [WORK]
        self.languages = {"kowiki": "더 잼", "enwiki": "The Jam"}
        self.song_languages = {"kowiki": "타운 콜드 맬리스", "enwiki": "Town Called Malice"}
        self.articles = {
            "더 잼": "영국 밴드이다.", "The Jam": "A band from Woking.\n\n== Split ==\nWeller left in 1982.",
            "타운 콜드 맬리스": "1982년 노래이다.",
            "Town Called Malice": "A 1982 single.\n\n== Background ==\nWeller wrote it about Woking.\n\n"
                                  "== Charts ==\n\n\n== Legacy ==\nIt opens a film.",
        }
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
            played = [{"type": "instrument", "attributes": ["bass guitar"], "artist": {"name": "Bruce Foxton"}},
                      {"type": "vocal", "attributes": [], "artist": {"name": "Paul Weller"}}]
            return {"recordings": [{
                "artist-credit": [{"artist": {"id": one}} for one in credit],
                "relations": [*played, *({"type": "performance", "work": {"id": one}} for one in self.works)],
            } for credit in self.credits]}
        if where.path.startswith("/ws/2/work/"):
            return {"relations": [
                {"type": "writer", "attributes": [], "ended": False, "artist": {"name": "Paul Weller"}},
                {"type": "wikidata", "ended": False, "url": {"resource": f"https://www.wikidata.org/wiki/{SONG_ENTITY}"}},
            ]}
        if where.path.startswith("/ws/2/artist/"):
            return {"name": "The Jam", "relations": [
                {"type": "official homepage", "ended": False, "url": {"resource": "https://example.com"}},
                {"type": "wikidata", "ended": False, "url": {"resource": f"https://www.wikidata.org/wiki/{ENTITY}"}},
            ]}
        if where.path == "/ws/2/release-group":
            start = int(query["offset"])
            window = self.releases[start:start + int(query["limit"])]
            return {"release-group-count": len(self.releases), "release-group-offset": start, "release-groups": [
                {"id": f"00000000-0000-0000-0000-{index:012x}", "title": title,
                 "primary-type": kind, "secondary-types": extra, "first-release-date": date}
                for index, (title, kind, extra, date) in enumerate(window, start)]}
        if where.hostname == "www.wikidata.org":
            wanted, entity = query["sitefilter"].split("|"), query["ids"]
            titles = self.languages if entity == ENTITY else self.song_languages
            return {"entities": {entity: {"sitelinks": {
                site: {"title": title} for site, title in titles.items() if site in wanted}}}}
        if query["prop"] == "imageinfo":
            return {"query": {"pages": [{"imageinfo": [{
                "thumburl": PHOTO_URL, "descriptionurl": "https://commons.wikimedia.org/wiki/File:Jam.jpg",
                "extmetadata": self.licence}]}]}}
        if "exintro" not in query:
            title = query["titles"]
            return {"query": {"pages": [{"title": title, "extract": self.articles[title],
                                         "fullurl": f"https://{where.hostname}/wiki/{title.replace(' ', '_')}"}]}}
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
        self.assertEqual(self.kept(f"performer:{ARTIST}"), {
            "name": "The Jam",
            "about": {
                "text": "A band from Woking. They made six albums.", "licence": "CC BY-SA 4.0",
                "source": "https://ko.wikipedia.org/wiki/The_Jam",
                "photo": {"source": "https://commons.wikimedia.org/wiki/File:Jam.jpg", "credit": "Some&one · CC BY 2.0",
                          "key": song_notes.picture_key(PHOTO_URL)},
            },
            "article": {
                "title": "The Jam", "language": "en", "source": "https://en.wikipedia.org/wiki/The_Jam",
                "licence": "CC BY-SA 4.0", "left_out": [], "sections": [
                    {"heading": "", "text": "A band from Woking.", "whole": True},
                    {"heading": "Split", "text": "Weller left in 1982.", "whole": True}],
            },
            "albums": [{"title": "First", "year": 1977}, {"title": "Second", "year": 1978}],
        })
        self.assertEqual(self.shelf.picture(self.kept(f"cover:{VIDEO}"), 1000.0), (JPEG, 1000.0 + song_notes.KEEP_SECONDS))

    def test_what_is_kept_is_not_asked_again_until_it_is_old(self):
        self.look_up()
        asked = len(self.services.asked)
        self.look_up(now=2000.0)
        self.assertEqual((len(self.services.asked), len(self.pictures)), (asked, 2))
        self.look_up(now=1001.0 + song_notes.KEEP_SECONDS)
        self.assertEqual((len(self.services.asked), len(self.pictures)), (asked * 2, 4))
        self.shelf.forget(1000.0 + song_notes.KEEP_SECONDS)
        when = 1001.0 + song_notes.KEEP_SECONDS
        self.assertEqual(self.shelf.picture(song_notes.picture_key(PHOTO_URL), when), (JPEG, when + song_notes.KEEP_SECONDS))
        self.shelf.forget(1001.0 + song_notes.KEEP_SECONDS)
        self.assertIsNone(self.shelf.picture(song_notes.picture_key(PHOTO_URL), when))

    def test_an_answer_rejected_by_sqlite_does_not_replace_its_picture(self):
        song = Song(VIDEO, None)
        self.look_up(song)
        cover = self.kept(f"cover:{VIDEO}")
        with closing(sqlite3.connect(self.shelf.path)) as db, db:
            db.execute("""CREATE TRIGGER reject_answer BEFORE INSERT ON answers
                          BEGIN SELECT RAISE(ABORT, 'cannot publish answer'); END""")
        expired = 1000.0 + song_notes.KEEP_SECONDS
        replacement = Picture("image/gif", b"GIF89a new")
        with self.assertRaisesRegex(sqlite3.IntegrityError, "cannot publish answer"):
            self.look_up(song, now=expired, picture=replacement)
        self.assertEqual(self.shelf.picture(cover, expired - 1), (JPEG, expired))
        self.assertIsNone(self.shelf.picture(cover, expired))
        self.assertEqual(self.shelf.answers([f"cover:{VIDEO}"], 1000.0), {})

    def test_a_missing_cover_is_an_answer_until_it_expires(self):
        song = Song(VIDEO, None)
        self.look_up(song, picture=None)
        self.look_up(song, now=1001.0)
        self.assertIsNone(self.kept(f"cover:{VIDEO}"))
        self.assertEqual(self.pictures, [song_sources.cover_url(VIDEO)])
        self.look_up(song, now=1000.0 + song_notes.KEEP_SECONDS)
        self.assertEqual(self.kept(f"cover:{VIDEO}"), song_notes.picture_key(song_sources.cover_url(VIDEO)))

    def test_a_silent_service_leaves_its_own_answer_open_and_keeps_the_rest(self):
        self.services.silent = ("wikipedia.org",)
        with self.assertRaises(Unanswered):
            self.look_up()
        self.assertEqual(self.kept(f"recording:{ISRC}")["artist"], ARTIST)
        self.assertEqual((self.kept(f"work:{WORK}"), self.kept(f"performer:{ARTIST}")), ("nothing kept",) * 2)
        self.services.silent = ()
        self.look_up()
        self.assertEqual(self.kept(f"performer:{ARTIST}")["name"], "The Jam")

    def test_the_song_is_found_by_its_number_with_its_makers_and_its_longer_article(self):
        self.look_up()
        self.assertEqual(self.kept(f"recording:{ISRC}"), {"artist": ARTIST, "work": WORK, "people": [
            {"name": "Bruce Foxton", "parts": ["instrument (bass guitar)"]}, {"name": "Paul Weller", "parts": ["vocal"]}]})
        story = self.kept(f"work:{WORK}")
        self.assertEqual(story["people"], [{"name": "Paul Weller", "parts": ["writer"]}])
        self.assertEqual((story["article"]["language"], story["article"]["source"]),
                         ("en", "https://en.wikipedia.org/wiki/Town_Called_Malice"))
        # An empty section is a table that Wikipedia leaves out of its text.
        self.assertEqual([one["heading"] for one in story["article"]["sections"]], ["", "Background", "Legacy"])

    def test_a_medley_names_no_single_song(self):
        self.services.works = [WORK, "f" * 8 + WORK[8:]]
        self.look_up()
        self.assertIsNone(self.kept(f"recording:{ISRC}")["work"])
        self.assertEqual(self.kept(f"performer:{ARTIST}")["name"], "The Jam")
        self.assertFalse([url for url in self.services.asked if "/ws/2/work/" in url])

    def test_a_long_article_says_what_it_leaves_out(self):
        sentence = "Eleven words are in this sentence, so it can be cut. "
        long = f"{sentence * 40}\n\n== Making ==\n{sentence}\n=== Mixing ===\n" + "".join(
            f"{sentence * 40}\n\n== Cover {n} ==\n" for n in range(9)) + sentence
        found = song_sources.sections(long)
        lead, making, mixing, *_ = found["sections"]
        self.assertEqual((making["heading"], making["whole"]), ("Making", True))
        self.assertEqual((mixing["heading"], mixing["whole"], lead["whole"]), ("Making / Mixing", False, False))
        self.assertTrue(lead["text"].endswith("can be cut."))
        self.assertLessEqual(len(lead["text"]), song_sources.SECTION_LETTERS)
        self.assertLessEqual(sum(len(one["text"]) for one in found["sections"]), song_sources.ARTICLE_LETTERS)
        shown = [one["heading"] for one in found["sections"]]
        self.assertIn("Cover 0", shown)
        self.assertIn("Cover 7", found["left_out"])
        self.assertEqual(len(shown) + len(found["left_out"]), 12)

    def test_a_number_that_names_two_artists_names_nobody(self):
        self.services.credits = [[ARTIST], ["f" * 8 + ARTIST[8:]]]
        self.look_up()
        self.assertEqual(self.kept(f"recording:{ISRC}"), {"artist": None, "work": None, "people": []})
        self.assertEqual(len(self.services.asked), 1)

    def test_a_guest_on_the_recording_is_not_the_artist(self):
        self.services.credits = [[ARTIST, "f" * 8 + ARTIST[8:]]]
        self.look_up()
        self.assertEqual(self.kept(f"recording:{ISRC}")["artist"], ARTIST)

    def test_the_page_is_in_english_when_the_stations_language_has_none(self):
        del self.services.languages["kowiki"]
        self.look_up()
        self.assertEqual(self.kept(f"performer:{ARTIST}")["about"]["source"], "https://en.wikipedia.org/wiki/The_Jam")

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
                found = song_sources.artist_notes(self.services, ARTIST, ("en",))
                self.assertIsNone(found["about"]["photo"])
                self.assertTrue(found["about"]["text"])

    def test_albums_come_from_every_page_or_not_at_all(self):
        page = song_sources.MUSICBRAINZ_PAGE
        self.services.releases = [(f"Album {n}", "Album", [], f"{1900 + n // 10}") for n in range(page + 5)]
        self.assertEqual(len(song_sources.albums(self.services, ARTIST)), page + 5)
        self.services.releases = [("One", "Album", [], "1990")] * (page * song_sources.MAX_ALBUM_PAGES + 1)
        self.assertEqual(song_sources.albums(self.services, ARTIST), [])

    def test_only_distinct_release_groups_count_toward_a_complete_catalogue(self) -> None:
        first = {"id": ARTIST, "title": "Same", "primary-type": "Album", "first-release-date": "2010"}
        second = {**first, "id": WORK, "first-release-date": "2009"}

        def collect(last: dict[str, object]) -> list[dict[str, str | int]]:
            def fetch(url: str) -> dict[str, object]:
                offset = parse_qs(urlsplit(url).query)["offset"]
                if offset == ["0"]:
                    return {"release-group-count": 2, "release-group-offset": 0, "release-groups": [first]}
                self.assertEqual(offset, ["1"])
                return last

            return song_sources.albums(fetch, ARTIST)

        complete: dict[str, object] = {"release-group-count": 2, "release-group-offset": 1, "release-groups": [second]}
        expected = [{"title": "Same", "year": 2009}, {"title": "Same", "year": 2010}]
        self.assertEqual(collect(complete), expected)
        self.assertEqual(collect({**complete, "release-group-offset": None}), expected)
        self.assertEqual(collect({k: v for k, v in complete.items() if k != "release-group-offset"}), expected)
        for reason, change in (
            ("repeated id with a different title", {"release-groups": [{**first, "title": "New title"}]}),
            ("missing id", {"release-groups": [{k: v for k, v in second.items() if k != "id"}]}),
            ("invalid id", {"release-groups": [{**second, "id": "invalid"}]}),
            ("repeated offset", {"release-group-offset": 0}),
            ("count decreased", {"release-group-count": 1}),
            ("count increased", {"release-group-count": 3}),
            ("long final page", {"release-groups": [second, {**first, "id": "a" * 8 + ARTIST[8:]}]}),
            ("no progress", {"release-groups": []}),
        ):
            with self.subTest(reason=reason):
                self.assertEqual(collect({**complete, **change}), [])
        for malformed in ({"release-group-count": "2"}, {"release-group-offset": False},
                          {"release-groups": [None]}, {"release-groups": [{**second, "title": None}]}):
            with self.subTest(malformed=malformed), self.assertRaises(ValueError):
                collect({**complete, **malformed})

    def test_the_opening_ends_with_a_whole_sentence(self):
        self.assertEqual(song_sources.opening("One.  Two.\nThree.", 40), "One. Two.")
        self.assertEqual(song_sources.opening("One is short. Two is much longer than that.", 20), "One is short.")
        self.assertEqual(song_sources.opening("No full stop anywhere in this line", 14), "No full stop…")

    def test_an_unbroken_word_leaves_room_for_the_ellipsis(self) -> None:
        limit = song_sources.ABOUT_LETTERS
        self.assertEqual(song_sources.opening("한" * limit), "한" * limit)
        self.assertEqual(song_sources.opening("한" * (limit + 1)), "한" * (limit - 1) + "…")
        self.assertEqual(song_sources.opening("가나다", 1), "…")
        self.assertEqual(song_sources.opening("가나다", 0), "")
        size = song_sources.SECTION_LETTERS
        body = "가" * (size + 1)
        chapters = song_sources.ARTICLE_LETTERS // size
        rest = song_sources.ARTICLE_LETTERS % size
        text = "".join(f"== Part {n} ==\n{body}\n" for n in range(chapters))
        found = song_sources.sections(text + "== Last ==\n" + "나" * rest + "\n== More ==\n다")
        self.assertEqual(found["left_out"], ["More"])
        self.assertEqual(found["sections"][0]["text"], "가" * (size - 1) + "…")
        self.assertFalse(found["sections"][0]["whole"])
        self.assertEqual(found["sections"][-1], {"heading": "Last", "text": "나" * rest, "whole": True})

    def test_a_busy_catalogue_is_asked_again_a_gap_apart(self):
        clock, waits, answers = [0.0], [], [None, None, {"ok": 1}]

        def sleep(seconds):
            waits.append(seconds)
            clock[0] += seconds

        ask = song_sources.paced(lambda url: answers.pop(0), sleep=sleep, clock=lambda: clock[0])
        self.assertEqual(ask(f"{song_sources.MUSICBRAINZ}/isrc/{ISRC}"), {"ok": 1})
        self.assertEqual(waits, [0.0, song_sources.MUSICBRAINZ_GAP_SECONDS, song_sources.MUSICBRAINZ_GAP_SECONDS])
        answers[:] = [None] * song_sources.MUSICBRAINZ_TRIES + ["never reached"]
        self.assertIsNone(ask(f"{song_sources.MUSICBRAINZ}/isrc/{ISRC}"))
        self.assertEqual(answers, ["never reached"])
        self.assertEqual(ask(song_sources.WIKIDATA), "never reached")

    def test_a_picture_is_taken_only_from_known_hosts_and_only_when_it_is_one(self):
        cover = song_sources.cover_url(VIDEO)
        with mock.patch.object(song_sources._NO_REDIRECT_OPENER, "open") as opened:
            for url in ("http://i.ytimg.com/a.jpg", "https://example.com/a.jpg", "https://i.ytimg.com.example.com/a.jpg"):
                self.assertIsNone(song_sources.fetch_picture(url))
            opened.assert_not_called()
            opened.return_value = BytesIO(JPEG.body)
            self.assertEqual(song_sources.fetch_picture(cover), JPEG)
            opened.return_value = BytesIO(b"GIF8")
            self.assertIsNone(song_sources.fetch_picture(cover))
            opened.return_value = BytesIO(b"GIF87a picture")
            self.assertEqual(song_sources.fetch_picture(cover), Picture("image/gif", b"GIF87a picture"))
            opened.return_value = BytesIO(b"<svg onload=...>")
            self.assertIsNone(song_sources.fetch_picture(cover))
            opened.return_value = BytesIO(JPEG.body + b"x" * song_sources.MAX_PICTURE_BYTES)
            self.assertIsNone(song_sources.fetch_picture(cover))
            opened.side_effect = urllib.error.HTTPError(cover, 404, "gone", {}, None)
            self.assertIsNone(song_sources.fetch_picture(cover))
            for error in (urllib.error.HTTPError(cover, 503, "busy", {}, None), TimeoutError()):
                opened.side_effect = error
                with self.assertRaises(Unanswered):
                    song_sources.fetch_picture(cover)

    def test_the_stations_language_comes_first(self):
        self.assertEqual(song_cards.reading_languages("ko-KR"), ("ko", "en"))
        self.assertEqual(song_cards.reading_languages("en"), ("en",))
        self.assertEqual(song_cards.reading_languages("../x"), ("en",))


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
        pictures.assert_called_once_with(song_sources.cover_url(VIDEO))
        self.assertIsNone(self.shelf.picture(song_notes.picture_key(PHOTO_URL), self.now))

        song = self.aired(SegmentKind.TRACK, self.now - 10)
        page = await self.page(song)
        self.assertTrue(page["artist"]["about"]["text"])
        self.assertIsNone(page["artist"]["about"]["photo"])
        cover = await self.client.get(page["cover"])
        self.assertEqual((cover.status, await cover.read()), (200, JPEG.body))

    async def test_picture_cache_ends_at_expiry_even_without_a_sweep(self):
        self.keep()
        address = song_notes.picture_path(song_notes.picture_key(PHOTO_URL))
        fresh = await self.client.head(address)
        self.assertEqual((fresh.status, fresh.headers["Cache-Control"]), (200, "public, max-age=86400"))
        self.now += song_notes.KEEP_SECONDS - 1.5
        last = await self.client.get(address)
        self.assertEqual((last.status, await last.read(), last.headers["Cache-Control"]),
                         (200, JPEG.body, "public, max-age=1"))
        self.now += 1.5
        self.assertEqual((await self.client.head(address)).status, 404)
        self.assertEqual((await self.client.get(address)).status, 404)

    async def test_picture_reads_refuse_wrong_media_and_oversize_data(self):
        self.keep()
        key = song_notes.picture_key(PHOTO_URL)
        address = song_notes.picture_path(key)
        with closing(sqlite3.connect(self.shelf.path)) as db, db:
            db.execute("UPDATE pictures SET kind='image/png' WHERE key=?", (key,))
        with self.assertLogs("radio.web", "ERROR"):
            wrong = await self.client.get(address)
        self.assertEqual(wrong.status, 500)
        self.assertNotIn(JPEG.body, await wrong.read())
        with closing(sqlite3.connect(self.shelf.path)) as db, db:
            db.execute("UPDATE pictures SET body=zeroblob(?) WHERE key=?", (song_sources.MAX_PICTURE_BYTES + 1, key))
        self.assertEqual((await self.client.get(address)).status, 404)

    async def test_an_image_expiring_during_the_read_is_not_sent(self):
        self.keep()
        address = song_notes.picture_path(song_notes.picture_key(PHOTO_URL))
        read = self.shelf.picture

        def slow(key, now):
            result = read(key, now)
            self.now += song_notes.KEEP_SECONDS
            return result

        with mock.patch.object(self.shelf, "picture", slow):
            response = await self.client.get(address)
        self.assertEqual(response.status, 404)
        self.assertNotIn(JPEG.body, await response.read())

    async def test_a_backwards_clock_does_not_extend_the_last_fractional_second(self):
        self.keep()
        address = song_notes.picture_path(song_notes.picture_key(PHOTO_URL))
        read = self.shelf.picture
        self.now += song_notes.KEEP_SECONDS - 0.5

        def rewind(key, now):
            result = read(key, now)
            self.now -= 20
            return result

        with mock.patch.object(self.shelf, "picture", rewind):
            response = await self.client.head(address)
        self.assertEqual((response.status, response.headers["Cache-Control"]), (200, "public, max-age=0"))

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
        # The article in sections is for the people who speak, not for this page.
        self.assertEqual(set(page["artist"]), {"name", "about", "albums"})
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

    async def test_the_listener_sees_the_original_credits_even_after_the_track_is_removed(self):
        self.keep()
        first = self.aired(SegmentKind.TRACK, self.now - 30)
        self.assertIsNotNone((await self.page(first))["cover"])
        self.store.db.execute("UPDATE tracks SET title='Replacement',artist='Other' WHERE id=?", (VIDEO,))
        changed = await self.page(first)
        self.assertEqual((changed["title"], changed["performer"]), ("Town Called Malice", "The Jam"))
        self.assertEqual((changed["artist"], changed["cover"]), (None, None))
        async def heard():
            playlist = await (await self.client.get("/playlist?ch=main")).json()
            item = next(row for row in playlist["items"] if row["id"] == first)
            self.assertEqual((item["title"], item["performer"]), ("Town Called Malice", "The Jam"))
            self.assertIsNone(item["track"])
            self.assertNotIn("cover", item)
            context = station_context(self.air, self.store, "main")
            self.assertEqual(context["previous_song"], {"title": item["title"], "artist": item["performer"]})

        await heard()
        self.store.db.execute("DELETE FROM tracks WHERE id=?", (VIDEO,))
        self.assertEqual(await self.page(first), changed)
        await heard()

    async def test_only_the_matching_airing_can_open_the_current_catalogue_entry(self):
        self.keep()
        old = self.aired(SegmentKind.TRACK, self.now - 40)
        self.store.db.execute("UPDATE tracks SET artist='Other' WHERE id=?", (VIDEO,))
        new = self.aired(SegmentKind.TRACK, self.now - 20)
        playlist = await (await self.client.get("/playlist?ch=main")).json()
        fresh, earlier = playlist["items"]
        self.assertEqual((fresh["id"], fresh["track"]["artist"]), (new, "Other"))
        self.assertEqual((earlier["id"], earlier["performer"], earlier["track"]), (old, "The Jam", None))
        self.assertNotIn("cover", earlier)

    async def test_previous_plays_and_the_introduction_follow_starts_when_the_clock_goes_back(self):
        earlier = []
        for index in range(6):
            title = f"Title {index}"
            self.store.db.execute("UPDATE tracks SET title=? WHERE id=?", (title, VIDEO))
            at = self.now - 100 - index * 10
            self.aired(SegmentKind.TRACK, at)
            earlier.append({"title": title, "started_at": at})
        intro = self.aired(SegmentKind.VOICE, self.now - 160, words="Heard in full.")
        song = self.aired(SegmentKind.TRACK, self.now - 170)
        self.store.attach_intro(song, intro)
        self.aired(SegmentKind.TRACK, self.now - 180)
        self.now -= 200
        page = await self.page(song)
        self.assertEqual(page["story"], {"speaker": "Host Alpha", "text": "Heard in full."})
        self.assertEqual(page["plays"], {"count": len(earlier), "recent": earlier[::-1][:5]})

    async def test_an_introduction_must_have_finished_before_the_song_on_the_same_channel(self):
        intro = self.aired(SegmentKind.VOICE, self.now - 30, words="First line.")
        song = self.aired(SegmentKind.TRACK, self.now - 20)
        later = self.aired(SegmentKind.VOICE, self.now - 10, words="Later line.")
        self.store.attach_intro(song, later)
        self.assertIsNone((await self.page(song))["story"])
        self.store.db.execute("UPDATE track_intros SET intro_segment_id=? WHERE track_segment_id=?", (intro, song))
        self.assertEqual((await self.page(song))["story"]["text"], "First line.")
        self.store.db.execute("UPDATE segments SET channel='other' WHERE id=?", (intro,))
        self.assertIsNone((await self.page(song))["story"])
        self.store.db.execute("UPDATE segments SET channel='main',ends_at=ends_at-1 WHERE id=?", (intro,))
        self.assertIsNone((await self.page(song))["story"])
        replay = await (await self.client.get(f"/replays/{'a' * 64}?ch=main")).json()
        self.assertNotIn(intro, [line["id"] for line in replay["items"]])
        self.assertIn(later, [line["id"] for line in replay["items"]])

    async def test_replay_keeps_the_first_airtime_and_never_substitutes_a_new_recording(self):
        self.keep()
        opened = self.now - 80
        first = self.aired(SegmentKind.VOICE, opened, words="First")
        song = self.aired(SegmentKind.TRACK, self.now - 120)
        self.aired(SegmentKind.TRACK, self.now - 70, status=SegmentStatus.SKIPPED)
        last = self.aired(SegmentKind.VOICE, self.now - 100, words="Last")
        listed = await (await self.client.get("/replays?ch=main")).json()
        self.assertEqual(listed["programmes"][0]["started_at"], opened)
        address = f"/replays/{'a' * 64}?ch=main"
        replay = await (await self.client.get(address)).json()
        self.assertEqual([item["id"] for item in replay["items"]], [first, song, last])
        self.assertEqual(replay["items"][1]["track"]["id"], VIDEO)
        self.assertIsNotNone(replay["items"][1]["cover"])
        self.store.db.execute("UPDATE tracks SET title='Replacement' WHERE id=?", (VIDEO,))
        replay = await (await self.client.get(address)).json()
        marker = replay["items"][1]
        self.assertEqual((marker["id"], marker["track"]), (song, None))
        self.assertEqual((marker["title"], marker["performer"]), ("Town Called Malice", "The Jam"))
        self.assertNotIn("cover", marker)
        self.store.db.execute("DELETE FROM tracks WHERE id=?", (VIDEO,))
        removed = await (await self.client.get(address)).json()
        self.assertEqual(removed["items"][1], marker)

    def during_artwork(self, change):
        artwork = self.shelf.artwork

        def switched(*args):
            result = artwork(*args)
            # The receiver reads on a worker thread. Commit the change through
            # a second station connection before the shelf returns.
            with closing(sqlite3.connect(self.store.db_path)) as db, db:
                change(db)
            return result

        return mock.patch.object(self.shelf, "artwork", switched)

    async def test_a_retraction_while_loading_the_cover_removes_only_that_speech(self):
        self.keep()
        first = self.aired(SegmentKind.VOICE, self.now - 30, words="Taken back")
        song = self.aired(SegmentKind.TRACK, self.now - 20)
        last = self.aired(SegmentKind.VOICE, self.now - 10, words="Still public")
        address = f"/replays/{'a' * 64}?ch=main"
        with self.during_artwork(lambda db: db.execute("UPDATE segments SET text=NULL WHERE id=?", (first,))):
            response = await self.client.get(address)
        self.assertEqual(response.status, 200)
        items = (await response.json())["items"]
        self.assertEqual([item["id"] for item in items], [song, last])
        self.assertEqual(items[0]["cover"], (await self.page(song))["cover"])
        self.assertEqual((items[1]["text"], items[1]["audio_url"]), ("Still public", f"/replays/voice/{last}.mp3"))
        with self.during_artwork(lambda db: db.execute("UPDATE segments SET text=NULL WHERE id=?", (last,))):
            self.assertEqual((await self.client.get(address)).status, 404)

    async def test_a_song_does_not_repeat_an_introduction_retracted_during_artwork(self):
        self.keep()
        first = self.aired(SegmentKind.VOICE, self.now - 20, words="Withdrawn")
        song = self.aired(SegmentKind.TRACK, self.now - 10)
        self.store.attach_intro(song, first)
        with self.during_artwork(lambda db: db.execute("UPDATE segments SET text=NULL WHERE id=?", (first,))):
            page = await self.page(song)
        self.assertIsNone(page["story"])
        self.assertIsNotNone(page["cover"])
        self.assertEqual(page["artist"]["name"], "The Jam")

    async def test_the_shelf_cannot_extend_or_rewind_the_recording_window(self):
        first = self.aired(SegmentKind.VOICE, self.now - 20, words="Expires first")
        song = self.aired(SegmentKind.TRACK, self.now - 10)
        self.store.attach_intro(song, first)
        address = f"/replays/{'a' * 64}?ch=main"
        start = self.now

        def expire_intro(_db):
            self.now = start + self.store.AUDIO_RETENTION_SECONDS - 15

        def rewind(_db):
            self.now = start

        with self.during_artwork(expire_intro):
            self.assertIsNone((await self.page(song))["story"])
        with self.during_artwork(rewind):
            self.assertIsNone((await self.page(song))["story"])
        with self.during_artwork(expire_intro):
            self.assertEqual((await self.client.get(address)).status, 404)
        with self.during_artwork(rewind):
            self.assertEqual((await self.client.get(address)).status, 404)

    async def test_changed_catalogue_credits_cannot_inherit_an_old_cover_or_artist(self):
        self.keep()
        self.aired(SegmentKind.VOICE, self.now - 20, words="Still public")
        song = self.aired(SegmentKind.TRACK, self.now - 10)

        def replace(db):
            db.execute("UPDATE tracks SET title='Replacement' WHERE id=?", (VIDEO,))

        with self.during_artwork(replace):
            page = await self.page(song)
        self.assertEqual((page["title"], page["cover"], page["artist"]), ("Town Called Malice", None, None))
        self.store.db.execute("UPDATE tracks SET title='Town Called Malice' WHERE id=?", (VIDEO,))
        with self.during_artwork(replace):
            response = await self.client.get(f"/replays/{'a' * 64}?ch=main")
        marker = (await response.json())["items"][1]
        self.assertEqual((marker["id"], marker["track"]), (song, None))
        self.assertNotIn("cover", marker)

    async def test_a_listener_reads_only_what_is_kept(self):
        song = self.aired(SegmentKind.TRACK, self.now - 10)
        with mock.patch.object(song_sources._NO_REDIRECT_OPENER, "open") as opened:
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
        skipped = self.aired(SegmentKind.TRACK, self.now - 10, status=SegmentStatus.SKIPPED)
        for refused in (waiting, talk, old, skipped, "f" * 64):
            self.assertEqual(await self.page(refused), 404)

    async def test_only_a_linked_recording_can_supply_another_services_cover(self) -> None:
        self.keep()
        apple = self.store.upsert_track(track_id="apple:1440857781", source=TrackSource.APPLE_MUSIC, artist="The Jam",
                                        title="Town Called Malice", seconds=170, isrc=ISRC)
        song = self.aired(SegmentKind.TRACK, self.now - 10, track=apple, status=SegmentStatus.PLAYING)
        # Matching title, artist and ISRC alone do not establish a recording link.
        self.assertEqual(song_cards.SongCards(self.store.db, self.shelf).ahead(self.now), [Song(None, ISRC)])
        self.assertIsNone((await self.page(song))["cover"])

        self.store.link_recordings(f"isrc:{ISRC}", [VIDEO, apple["id"]], isrc=ISRC)
        self.assertEqual(song_cards.SongCards(self.store.db, self.shelf).ahead(self.now), [Song(VIDEO, ISRC)])
        self.assertEqual((await self.page(song))["cover"], song_notes.picture_path(self.shelf.answers(
            [f"cover:{VIDEO}"], 0.0)[f"cover:{VIDEO}"]))

    async def test_listings_survive_an_unreadable_notes_database(self) -> None:
        intro = self.aired(SegmentKind.VOICE, self.now - 20, words="The next song.")
        song = self.aired(SegmentKind.TRACK, self.now - 10)
        self.store.attach_intro(song, intro)
        self.shelf.path.write_bytes(b"invalid database")
        with self.assertLogs("radio.song_notes", "WARNING"):
            page = await self.page(song)
        self.assertEqual((page["title"], page["story"]["text"]), ("Town Called Malice", "The next song."))
        self.assertEqual((page["artist"], page["cover"]), (None, None))
        for path, expected in (("/playlist", [song]), (f"/replays/{'a' * 64}", [intro, song])):
            with self.subTest(path=path), self.assertLogs("radio.song_notes", "WARNING"):
                reply = await self.client.get(f"{path}?ch=main")
                self.assertEqual(reply.status, 200)
                listed = await reply.json()
                self.assertEqual([item["id"] for item in listed["items"]], expected)
                self.assertNotIn("cover", listed["items"][-1])

    async def test_missing_picture_bytes_leave_credits_but_no_broken_links(self) -> None:
        self.keep()
        song = self.aired(SegmentKind.TRACK, self.now - 10)
        original = await self.page(song)
        self.assertIsNotNone(original["cover"])
        self.assertIsNotNone(original["artist"]["about"]["photo"]["url"])
        with closing(sqlite3.connect(self.shelf.path)) as db, db:
            db.execute("DELETE FROM pictures")
        current = await self.page(song)
        self.assertEqual((current["cover"], current["artist"]["about"]["photo"]), (None, None))
        self.assertEqual(current["artist"]["about"]["text"], original["artist"]["about"]["text"])
        playlist = await (await self.client.get("/playlist?ch=main")).json()
        self.assertNotIn("cover", next(item for item in playlist["items"] if item["id"] == song))


if __name__ == "__main__":
    unittest.main()
