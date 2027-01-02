"""What a listener can read about a song, from the services' answers to the page."""

from __future__ import annotations

import asyncio
import base64
from contextlib import closing, contextmanager
from dataclasses import dataclass
from datetime import datetime
import hashlib
import json
import os
from pathlib import Path
import select
import sqlite3
import subprocess
import sys
import tempfile
import unittest
from unittest import mock
from urllib.parse import parse_qs, urlsplit
from zoneinfo import ZoneInfo

TESTS_DIR = Path(__file__).resolve().parent
sys.path[:0] = [str(TESTS_DIR), str(TESTS_DIR.parent / "radio"), str(TESTS_DIR.parent)]

from aiohttp.test_utils import TestClient, TestServer, unused_port  # noqa: E402

from air import AirEngine, LocalPlayback  # noqa: E402
from live_voice import station_context  # noqa: E402
from models import LiveConfig, SegmentKind, SegmentStatus, TrackSource  # noqa: E402
from search import TrackSearcher  # noqa: E402
from store import RadioStore  # noqa: E402
from test_radio_store_in_ocaml import ANSWER_SECONDS, PROGRAM  # noqa: E402
from test_radio_web import SAMPLE_STATION_TOML, FakeVoice, radio_web  # noqa: E402


@dataclass(frozen=True)
class NotesShelf:
    path: Path


@dataclass(frozen=True)
class Picture:
    kind: str
    body: bytes


ISRC = "GBAKW8201004"
ARTIST = "23228f18-01d5-493e-94ce-cfcde82a8db2"
VIDEO = "YfpRm-p7qlY"
ENTITY = "Q507327"
WORK = "a4e1f0a5-0c0a-3d0d-8a5e-5a4d1d1b7c11"
SONG_ENTITY = "Q7829909"
JPEG = Picture("image/jpeg", b"\xff\xd8\xff picture")
PHOTO_URL = "https://upload.wikimedia.org/photo.jpg"
COVER = "https://i.ytimg.com/vi/{video}/mqdefault.jpg"
COVER_URL = COVER.format(video=VIDEO)
PHOTO_KEY = hashlib.sha256(PHOTO_URL.encode()).hexdigest()
COVER_KEY = hashlib.sha256(COVER_URL.encode()).hexdigest()
PHOTO_PATH = f"/notes/pictures/{PHOTO_KEY}"
KEEP_SECONDS = 30 * 86400
MAX_PICTURE_BYTES = 400 * 1024
# Public excerpt limits count Unicode characters, including an ellipsis.
ABOUT_LETTERS = 420
SECTION_LETTERS = 1200
ARTICLE_LETTERS = 7000


class Services:
    """MusicBrainz, Wikidata and Wikipedia, each answer in the shape the real one has."""

    def __init__(self):
        self.asked: list[str] = []
        self.starts: list[tuple[str, float]] = []
        self.silent: tuple[str, ...] = ()
        self.busy = 0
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
        self.thumbnail = PHOTO_URL
        self.intro = "A band from Woking. They made six albums.\nA second paragraph."
        self.releases = [
            ("Second", "Album", [], "1978-11-03"), ("First", "Album", [], "1977"),
            ("On Stage", "Album", ["Live"], "1982-12-10"), ("Undated", "Album", [], ""),
        ]

    def __call__(self, url: str):
        self.asked.append(url)
        where = urlsplit(url)
        query = {key: values[0] for key, values in parse_qs(where.query).items()}
        wiki = {"www.wikidata.org", "ko.wikipedia.org", "en.wikipedia.org"}
        if where.scheme != "https" or not (
            (where.netloc == "musicbrainz.org" and where.path.split("/")[:3] == ["", "ws", "2"])
            or (where.netloc in wiki and where.path == "/w/api.php")
        ):
            raise AssertionError(f"Unexpected metadata source {url}")
        if where.netloc in self.silent:
            return None
        if where.netloc == "musicbrainz.org" and self.busy:
            self.busy -= 1
            return None
        if where.path.split("/")[:-1] == ["", "ws", "2", "isrc"]:
            played = [{"type": "instrument", "attributes": ["bass guitar"], "artist": {"name": "Bruce Foxton"}},
                      {"type": "vocal", "attributes": [], "artist": {"name": "Paul Weller"}}]
            return {"recordings": [{
                "artist-credit": [{"artist": {"id": one}} for one in credit],
                "relations": [*played, *({"type": "performance", "work": {"id": one}} for one in self.works)],
            } for credit in self.credits]}
        if where.path == f"/ws/2/work/{WORK}":
            return {"relations": [
                {"type": "writer", "attributes": [], "ended": False, "artist": {"name": "Paul Weller"}},
                {"type": "wikidata", "ended": False, "url": {"resource": f"https://www.wikidata.org/wiki/{SONG_ENTITY}"}},
            ]}
        if where.path == f"/ws/2/artist/{ARTIST}":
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
                "thumburl": self.thumbnail, "descriptionurl": "https://commons.wikimedia.org/wiki/File:Jam.jpg",
                "extmetadata": self.licence}]}]}}
        if "exintro" not in query:
            title = query["titles"]
            return {"query": {"pages": [{"title": title, "extract": self.articles[title],
                                         "fullurl": f"https://{where.hostname}/wiki/{title.replace(' ', '_')}"}]}}
        return {"query": {"pages": [{
            "extract": self.intro,
            "fullurl": f"https://{where.hostname}/wiki/The_Jam", "pageimage": "Jam.jpg"}]}}


def collect(shelf, now, *, video=VIDEO, isrc=ISRC, language="ko-KR", services=None, pictures=None):
    """Run one native collection. Only the HTTP responses come from this fixture."""
    if shelf.path.name != "song-notes.sqlite3":
        raise ValueError("The collector opens the station's song-notes.sqlite3")
    if services is None:
        services = Services()
    images = {PHOTO_URL}
    if video is not None:
        images.add(COVER.format(video=video))

    def reply(url):
        try:
            if url in images:
                value = JPEG if pictures is None else pictures(url)
                if value is None:
                    return [404, ""]
                if isinstance(value, Picture):
                    return [200, value.body.hex()]
            else:
                value = services(url)
        except TimeoutError:
            return None
        if value is None:
            return None
        if isinstance(value, tuple):
            status, body = value
            return [status, body.hex()]
        return [200, json.dumps(value, ensure_ascii=False).encode().hex()]

    command = [PROGRAM, "--research", str(shelf.path.parent)]
    with subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, encoding="utf-8") as worker:
        assert worker.stdin and worker.stdout
        frame = [now, language, video, isrc]
        try:
            while True:
                worker.stdin.write(json.dumps(frame) + "\n")
                worker.stdin.flush()
                if not select.select([worker.stdout], [], [], ANSWER_SECONDS)[0]:
                    raise subprocess.TimeoutExpired(command, ANSWER_SECONDS)
                event = json.loads(worker.stdout.readline())
                match event:
                    case {"get": str() as url, "at": at} if len(event) == 2 and type(at) in (float, int):
                        if isinstance(services, Services):
                            services.starts.append((url, at))
                        frame = reply(url)
                    case {"valid_until": until} if len(event) == 1 and type(until) in (float, int):
                        break
                    case {"unanswered": str()} | {"malformed": str()} if len(event) == 1:
                        break
                    case _:
                        raise AssertionError(f"Unexpected research reply {event}")
            worker.stdin.close()
            if worker.wait(timeout=ANSWER_SECONDS) or worker.stdout.read():
                raise AssertionError("The researcher did not finish after its outcome")
            return event
        finally:
            if worker.poll() is None:
                worker.kill()


def read_notes(shelf: NotesShelf):
    return closing(sqlite3.connect(shelf.path.resolve().as_uri() + "?mode=ro", uri=True))


def kept(shelf: NotesShelf, key: str):
    """Read the actual stored answer. A completed null is different from no row."""
    with read_notes(shelf) as db:
        found = db.execute("SELECT body FROM answers WHERE key=?", (key,)).fetchone()
        return json.loads(found[0]) if found else "nothing kept"


def stored_picture(shelf: NotesShelf, key: str):
    with read_notes(shelf) as db:
        return db.execute("SELECT kind, body, kept_at FROM pictures WHERE key=?", (key,)).fetchone()


class SongNotesLookupTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.shelf = NotesShelf(self.root / "song-notes.sqlite3")
        self.services = Services()
        self.pictures: list[str] = []

    def fresh_shelf(self):
        self.shelf = NotesShelf(Path(tempfile.mkdtemp(dir=self.root)) / "song-notes.sqlite3")

    def look_up(self, *, now=1000.0, picture=JPEG, outcome="valid_until", services=None, **song):
        def fetch_picture(url):
            self.pictures.append(url)
            if isinstance(picture, TimeoutError):
                raise picture
            return picture

        result = collect(self.shelf, now, services=self.services if services is None else services,
                         pictures=fetch_picture, **song)
        self.assertEqual(set(result), {outcome}, result)
        return result[outcome]

    def kept(self, key):
        return kept(self.shelf, key)

    def archive(self, station, frames):
        """One greeting and one answer per line from a single published reader."""
        command = ["masc-addon-worker", "radio-archive", "--state", str(station.state_dir),
                   "--notes", str(self.shelf.path.parent)]
        done = subprocess.run(command, input="".join(json.dumps(frame) + "\n" for frame in frames),
                              text=True, encoding="utf-8", capture_output=True, timeout=ANSWER_SECONDS, check=True)
        greeting, *replies = [json.loads(line) for line in done.stdout.splitlines()]
        self.assertEqual(greeting, {"radio_archive": 3})
        self.assertIs(type(greeting["radio_archive"]), int)
        self.assertEqual(len(replies), len(frames))
        return replies

    def check_picture_until(self, key, picture, expiry):
        frames = [["picture", now, key] for now in (expiry - 0.5, expiry)]
        with closing(RadioStore(self.root / "station")) as station:
            replies = self.archive(station, frames)
        self.assertEqual(replies, [
            {"ok": {"mime": picture.kind, "body": base64.b64encode(picture.body).decode(), "expires_at": expiry}},
            {"ok": None},
        ])

    def test_history_reader_keeps_serving_public_pages_after_rejecting_requests(self):
        def playlist(**query):
            return ["playlist", 40.0, "main", query]

        def scripts(**query):
            return ["scripts", "main", query, "라디오", {"host": "방송 이름", "unused": "Private credit"}]

        invalid = [
            ["playlist", "40", "main", {}], playlist(limit=1), playlist(before_id="a"), [*playlist(), "extra"],
            scripts(kind=True), scripts(channel="other"), scripts()[:-1], [*scripts(), "extra"],
            [*scripts()[:-1], {"host": 42}],
        ]
        bad_queries = [
            playlist(limit="1.5"), playlist(before="nan"), scripts(kind="track"),
            scripts(before_id="a"), scripts(before="20", before_id=""), scripts(limit="many"),
        ]
        valid = [
            playlist(limit="1", before="30"), scripts(limit="1"),
            scripts(kind="all", before="20", before_id="b", limit="1"), playlist(),
        ]
        track_id = "local:" + "d" * 64
        with closing(RadioStore(self.root / "station")) as station:
            station.upsert_track(track_id=track_id, source=TrackSource.LOCAL, artist="Band", title="Opening",
                                 seconds=5, local_path=str(self.root / "private.flac"),
                                 tags=["private tag"], added_by="operator")
            # Two lines share a timestamp. The second page must use the ID as well.
            for segment, at, kind, fields in (
                ("first", 10, SegmentKind.TRACK, {"track_id": track_id}),
                ("a", 20, SegmentKind.VOICE, {"speaker": "host", "text": "Welcome"}),
                ("b", 20, SegmentKind.SPOT, {"text": "On air"}),
                ("last", 30, SegmentKind.TRACK, {"track_id": track_id}),
            ):
                station.enqueue_segment(seg_id=segment, kind=kind, duration=5, now=at,
                                        audio_file="private.mp3", programme_key="private-show", **fields)
                station.start_segment(segment, at)
                station.finish_segment(segment, now=at + 5)
            station.enqueue_segment(kind=SegmentKind.VOICE, duration=5, now=40, text="Unpublished draft")
            replies = iter(self.archive(station, invalid + bad_queries + valid))

        for frame in invalid:
            self.assertEqual(next(replies), {"invalid": True}, frame)
        for frame in bad_queries:
            reply = next(replies)
            self.assertEqual(set(reply), {"bad_query"}, frame)
            self.assertIsInstance(reply["bad_query"], str)
            self.assertTrue(reply["bad_query"].strip())
            self.assertNotIn("Private credit", reply["bad_query"])

        # Only the public playback address may leave the archive. The file, tags,
        # operator, programme key and unused credits stay at the station.
        track = {"id": track_id, "video": None, "source": "local", "artist": "Band", "title": "Opening",
                 "seconds": 5, "channel": "", "url": "", "audio_url": f"/track/{track_id}"}
        first = {"id": "first", "channel": "main", "title": "Opening", "performer": "Band", "speaker": None,
                 "listen_for": None, "station_original": False, "started_at": 10, "duration": 5, "track": track}
        self.assertEqual(next(replies), {"ok": {"channel": "main", "items": [first], "next_before": 10}})
        script = {"channel": "main", "is_panel": False, "is_newsroom": False, "is_standby": False,
                  "started_at": 20, "duration": 5, "title": None, "thread_id": None, "source": None}
        spot = {**script, "id": "b", "kind": "spot", "speaker": "라디오", "text": "On air"}
        voice = {**script, "id": "a", "kind": "voice", "speaker": "방송 이름", "text": "Welcome"}
        self.assertEqual(next(replies), {"ok": {"channel": "main", "kind": "all", "items": [spot],
                                               "next_before": 20, "next_before_id": "b"}})
        self.assertEqual(next(replies), {"ok": {"channel": "main", "kind": "all", "items": [voice],
                                               "next_before": None, "next_before_id": None}})
        last = {**first, "id": "last", "started_at": 30}
        self.assertEqual(next(replies), {"ok": {"channel": "main", "items": [last, first], "next_before": 10}})

    def test_bad_identifiers_cannot_start_a_partial_collection(self):
        for invalid in ({"video": "../thumbnail"}, {"isrc": "wrong"}):
            with self.subTest(invalid=invalid):
                self.look_up(outcome="malformed", **invalid)
                self.assertEqual(self.services.starts, [])
                self.assertFalse(self.shelf.path.exists())

    def test_an_artist_page_carries_its_source_and_the_photo_its_credit(self):
        self.look_up()
        self.assertEqual(self.kept(f"performer:{ARTIST}"), {
            "name": "The Jam",
            "about": {
                "text": "A band from Woking. They made six albums.", "licence": "CC BY-SA 4.0",
                "source": "https://ko.wikipedia.org/wiki/The_Jam",
                "photo": {"source": "https://commons.wikimedia.org/wiki/File:Jam.jpg", "credit": "Some&one · CC BY 2.0",
                          "key": PHOTO_KEY},
            },
            "article": {
                "title": "The Jam", "language": "en", "source": "https://en.wikipedia.org/wiki/The_Jam",
                "licence": "CC BY-SA 4.0", "left_out": [], "sections": [
                    {"heading": "", "text": "A band from Woking.", "whole": True},
                    {"heading": "Split", "text": "Weller left in 1982.", "whole": True}],
            },
            "albums": [{"title": "First", "year": 1977}, {"title": "Second", "year": 1978}],
        })
        self.assertEqual(self.kept(f"cover:{VIDEO}"), COVER_KEY)
        self.assertEqual(stored_picture(self.shelf, COVER_KEY), (JPEG.kind, JPEG.body, 1000.0))

    def test_what_is_kept_is_not_asked_again_until_it_is_old(self):
        expires = 1000.0 + KEEP_SECONDS
        self.assertEqual(self.look_up(), expires)
        first = self.services.starts.copy()
        self.assertEqual(self.pictures, [PHOTO_URL, COVER_URL])
        self.assertEqual(self.look_up(now=expires - 0.5), expires)
        self.assertEqual(self.services.starts, first)
        self.check_picture_until(PHOTO_KEY, JPEG, expires)
        renewed = expires + KEEP_SECONDS
        self.assertEqual(self.look_up(now=expires), renewed)
        self.assertEqual(self.services.starts, first * 2)
        self.assertEqual(stored_picture(self.shelf, PHOTO_KEY), (JPEG.kind, JPEG.body, expires))
        self.check_picture_until(PHOTO_KEY, JPEG, renewed)

    def test_an_answer_rejected_by_sqlite_does_not_replace_its_picture(self):
        self.look_up(isrc=None)
        cover = self.kept(f"cover:{VIDEO}")
        with closing(sqlite3.connect(self.shelf.path)) as db, db:
            db.execute("""CREATE TRIGGER reject_answer BEFORE INSERT ON answers
                          BEGIN SELECT RAISE(ABORT, 'cannot publish answer'); END""")
        expired = 1000.0 + KEEP_SECONDS
        replacement = Picture("image/gif", b"GIF89a new")
        self.look_up(isrc=None, now=expired, picture=replacement, outcome="unanswered")
        self.assertEqual(self.pictures, [COVER_URL] * 2)
        self.assertEqual(stored_picture(self.shelf, cover), (JPEG.kind, JPEG.body, 1000.0))
        self.check_picture_until(cover, JPEG, expired)
        with closing(sqlite3.connect(self.shelf.path)) as db, db:
            self.assertEqual(db.execute("SELECT key,kept_at FROM answers").fetchall(), [(f"cover:{VIDEO}", 1000.0)])
            db.execute("DROP TRIGGER reject_answer")
        self.look_up(isrc=None, now=expired, picture=replacement)
        self.assertEqual(stored_picture(self.shelf, cover), (replacement.kind, replacement.body, expired))

    def test_a_missing_cover_is_an_answer_until_it_expires(self):
        self.look_up(isrc=None, picture=None)
        self.look_up(isrc=None, now=1001.0)
        self.assertIsNone(self.kept(f"cover:{VIDEO}"))
        self.assertEqual(self.pictures, [COVER_URL])
        self.look_up(isrc=None, now=1000.0 + KEEP_SECONDS)
        self.assertEqual(self.kept(f"cover:{VIDEO}"), COVER_KEY)

    def test_a_silent_service_leaves_its_own_answer_open_and_keeps_the_rest(self):
        self.services.silent = ("ko.wikipedia.org", "en.wikipedia.org")
        self.look_up(outcome="unanswered")
        self.assertEqual(self.kept(f"recording:{ISRC}")["artist"], ARTIST)
        self.assertEqual((self.kept(f"work:{WORK}"), self.kept(f"performer:{ARTIST}")), ("nothing kept",) * 2)
        self.assertEqual(self.pictures, [COVER_URL])
        self.services.silent = ()
        self.services.asked.clear()
        self.assertEqual(self.look_up(now=2000.0), 1000.0 + KEEP_SECONDS)
        self.assertNotIn(f"/ws/2/isrc/{ISRC}", [urlsplit(url).path for url in self.services.asked])
        self.assertEqual(self.pictures, [COVER_URL, PHOTO_URL])
        self.assertEqual(self.kept(f"performer:{ARTIST}")["name"], "The Jam")

    def test_an_unrecognised_recording_is_not_cached_or_retried_as_silence(self):
        invalid = mock.Mock(return_value={"recordings": [{"artist-credit": ["The Jam"]}]})
        self.look_up(services=invalid, outcome="malformed")
        invalid.assert_called_once()
        self.assertEqual(urlsplit(invalid.call_args.args[0]).path, f"/ws/2/isrc/{ISRC}")
        self.assertEqual(self.kept(f"recording:{ISRC}"), "nothing kept")
        self.assertEqual(self.kept(f"cover:{VIDEO}"), COVER_KEY)
        self.look_up()
        self.assertEqual(self.kept(f"recording:{ISRC}")["artist"], ARTIST)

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
        paths = [urlsplit(url).path for url in self.services.asked]
        self.assertNotIn(["", "ws", "2", "work"], [path.split("/")[:-1] for path in paths])

    def test_a_long_article_says_what_it_leaves_out(self):
        sentence = "Eleven words are in this sentence, so it can be cut. "
        long = f"{sentence * 40}\n\n== Making ==\n{sentence}\n=== Mixing ===\n" + "".join(
            f"{sentence * 40}\n\n== Cover {n} ==\n" for n in range(9)) + sentence
        self.services.articles["Town Called Malice"] = long
        self.look_up()
        found = self.kept(f"work:{WORK}")["article"]
        lead, making, mixing, *_ = found["sections"]
        self.assertEqual((making["heading"], making["whole"]), ("Making", True))
        self.assertEqual((mixing["heading"], mixing["whole"], lead["whole"]), ("Making / Mixing", False, False))
        self.assertTrue(lead["text"].endswith("can be cut."))
        self.assertLessEqual(len(lead["text"]), SECTION_LETTERS)
        self.assertLessEqual(sum(len(one["text"]) for one in found["sections"]), ARTICLE_LETTERS)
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
                self.fresh_shelf()
                self.services.licence = licence
                self.look_up(video=None, language="en")
                found = self.kept(f"performer:{ARTIST}")
                self.assertIsNone(found["about"]["photo"])
                self.assertTrue(found["about"]["text"])
                self.assertEqual(self.pictures, [])

    def test_albums_come_from_every_page_or_not_at_all(self):
        # Five pages of 100 groups fit. A partial catalogue must never be published.
        for count, offsets in ((105, [0, 100]), (501, [0, 100, 200, 300, 400])):
            with self.subTest(count=count):
                self.fresh_shelf()
                self.services.asked.clear()
                self.services.releases = [(f"Album {n}", "Album", [], f"{1900 + n // 10}") for n in range(count)]
                self.look_up(video=None)
                asked = [parse_qs(where.query) for where in map(urlsplit, self.services.asked)
                         if where.path == "/ws/2/release-group"]
                self.assertEqual([(query["limit"], query["offset"]) for query in asked],
                                 [(["100"], [str(at)]) for at in offsets])
                expected = [{"title": f"Album {n}", "year": 1900 + n // 10} for n in range(105)] if count == 105 else []
                self.assertEqual(self.kept(f"performer:{ARTIST}")["albums"], expected)

    def test_only_distinct_release_groups_count_toward_a_complete_catalogue(self) -> None:
        first = {"id": ARTIST, "title": "Same", "primary-type": "Album", "first-release-date": "2010"}
        second = {**first, "id": WORK, "first-release-date": "2009"}
        self.services.works = []
        self.services.languages = {}

        def albums(last: dict[str, object], *, outcome="valid_until"):
            def fetch(url: str) -> dict[str, object]:
                where = urlsplit(url)
                if where.path != "/ws/2/release-group":
                    return self.services(url)
                offset = parse_qs(where.query)["offset"]
                if offset == ["0"]:
                    return {"release-group-count": 2, "release-group-offset": 0, "release-groups": [first]}
                self.assertEqual(offset, ["1"])
                return last

            self.fresh_shelf()
            self.look_up(video=None, services=fetch, outcome=outcome)
            found = self.kept(f"performer:{ARTIST}")
            if outcome == "malformed":
                self.assertEqual(found, "nothing kept")
            else:
                return found["albums"]

        complete: dict[str, object] = {"release-group-count": 2, "release-group-offset": 1, "release-groups": [second]}
        expected = [{"title": "Same", "year": 2009}, {"title": "Same", "year": 2010}]
        self.assertEqual(albums(complete), expected)
        self.assertEqual(albums({**complete, "release-group-offset": None}), expected)
        self.assertEqual(albums({k: v for k, v in complete.items() if k != "release-group-offset"}), expected)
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
                self.assertEqual(albums({**complete, **change}), [])
        for malformed in ({"release-group-count": "2"}, {"release-group-offset": False},
                          {"release-groups": [None]}, {"release-groups": [{**second, "title": None}]}):
            with self.subTest(malformed=malformed):
                albums({**complete, **malformed}, outcome="malformed")

    def test_the_opening_ends_with_a_whole_sentence_or_a_marked_cut(self):
        self.services.works = []
        for text, expected in (
            ("One.  Two.\nThree.", "One. Two."),
            ("One is short. Two is " + "much " * ABOUT_LETTERS + "longer.", "One is short."),
            ("No full stop " + "x" * ABOUT_LETTERS, "No full stop…"),
            ("한" * ABOUT_LETTERS, "한" * ABOUT_LETTERS),
            ("한" * (ABOUT_LETTERS + 1), "한" * (ABOUT_LETTERS - 1) + "…"),
        ):
            with self.subTest(length=len(text)):
                self.fresh_shelf()
                self.services.intro = text
                self.look_up(video=None)
                self.assertEqual(self.kept(f"performer:{ARTIST}")["about"]["text"], expected)

    def test_an_unbroken_word_leaves_room_for_the_ellipsis(self) -> None:
        body = "가" * (SECTION_LETTERS + 1)
        chapters, rest = divmod(ARTICLE_LETTERS, SECTION_LETTERS)
        text = "".join(f"== Part {n} ==\n{body}\n" for n in range(chapters))
        self.services.articles["Town Called Malice"] = text + "== Last ==\n" + "나" * rest + "\n== More ==\n다"
        self.look_up()
        found = self.kept(f"work:{WORK}")["article"]
        self.assertEqual(found["left_out"], ["More"])
        self.assertEqual(found["sections"][0]["text"], "가" * (SECTION_LETTERS - 1) + "…")
        self.assertFalse(found["sections"][0]["whole"])
        self.assertEqual(found["sections"][-1], {"heading": "Last", "text": "나" * rest, "whole": True})

    def test_a_busy_catalogue_is_asked_again_a_gap_apart(self):
        self.services.busy = 2
        self.look_up(video=None)
        starts = [(urlsplit(url), at) for url, at in self.services.starts]
        catalogue = [(where.path, at) for where, at in starts if where.netloc == "musicbrainz.org"]
        self.assertEqual([path for path, _ in catalogue],
                         [f"/ws/2/isrc/{ISRC}"] * 3 + [f"/ws/2/work/{WORK}", f"/ws/2/artist/{ARTIST}",
                                                      "/ws/2/release-group"])
        for n, (_, at) in enumerate(catalogue):
            self.assertAlmostEqual(at, n * 1.1)
        # The gap after the first work lookup does not apply to Wikidata.
        wikidata = next(at for where, at in starts if where.netloc == "www.wikidata.org")
        self.assertEqual(wikidata, next(at for path, at in catalogue if path == f"/ws/2/work/{WORK}"))
        self.assertEqual(self.kept(f"recording:{ISRC}")["artist"], ARTIST)

        self.fresh_shelf()
        self.services.starts.clear()
        self.services.busy = 5
        self.look_up(video=None, outcome="unanswered")
        self.assertEqual([urlsplit(url).path for url, _ in self.services.starts], [f"/ws/2/isrc/{ISRC}"] * 4)
        self.assertEqual(self.kept(f"recording:{ISRC}"), "nothing kept")

    def test_a_thumbnail_outside_the_publisher_is_never_fetched(self):
        for url in ("http://i.ytimg.com/a.jpg", "https://i.ytimg.com.example.com/a.jpg", "https://example.com/a.jpg",
                    "http://upload.wikimedia.org/a.jpg", "https://upload.wikimedia.org.example.com/a.jpg",
                    "https://i.ytimg.com/a.jpg"):
            with self.subTest(url=url):
                self.fresh_shelf()
                self.services.thumbnail = url
                self.look_up(video=None)
                self.assertNotIn(url, [address for address, _ in self.services.starts])
                self.assertIsNone(self.kept(f"performer:{ARTIST}")["about"]["photo"])
                self.assertEqual(self.pictures, [])

    def test_the_cover_needs_an_image_within_the_byte_limit(self):
        exact = JPEG.body.ljust(MAX_PICTURE_BYTES, b"x")
        for data, kind in (
            (JPEG.body, "image/jpeg"), (b"GIF8", None), (b"GIF87a picture", "image/gif"),
            (b"<svg onload=...>", None), (exact, "image/jpeg"), (exact + b"x", None),
        ):
            with self.subTest(kind=kind, size=len(data)):
                self.fresh_shelf()
                self.look_up(isrc=None, picture=(200, data))
                self.assertEqual(self.kept(f"cover:{VIDEO}"), COVER_KEY if kind else None)
                with read_notes(self.shelf) as db:
                    rows = db.execute("SELECT key,kind,body,kept_at FROM pictures").fetchall()
                self.assertEqual(rows, [(COVER_KEY, kind, data, 1000.0)] if kind else [])

    def test_a_busy_picture_service_does_not_publish_a_missing_cover(self):
        for refusal in ((503, b""), TimeoutError()):
            with self.subTest(refusal=refusal):
                self.fresh_shelf()
                self.look_up(isrc=None, picture=refusal, outcome="unanswered")
                self.assertEqual(self.kept(f"cover:{VIDEO}"), "nothing kept")
                self.look_up(isrc=None)
                self.assertEqual(self.kept(f"cover:{VIDEO}"), COVER_KEY)

    def test_the_stations_language_comes_first(self):
        self.services.works = []
        for language, sites, host in (
            ("ko-KR", "kowiki|enwiki", "ko.wikipedia.org"),
            ("en", "enwiki", "en.wikipedia.org"),
            ("../x", "enwiki", "en.wikipedia.org"),
        ):
            with self.subTest(language=language):
                self.fresh_shelf()
                self.services.asked.clear()
                self.look_up(language=language, video=None)
                queries = [parse_qs(where.query) for where in map(urlsplit, self.services.asked)
                           if where.netloc == "www.wikidata.org"]
                self.assertEqual([one["sitefilter"] for one in queries], [[sites]])
                about = self.kept(f"performer:{ARTIST}")["about"]
                self.assertEqual(about["source"], f"https://{host}/wiki/The_Jam")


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
            self.store, config, TrackSearcher(self.store, allow_youtube=False, allow_live_network=False), self.air,
            allowed_origin=f"http://127.0.0.1:{port}", local_only=True, notes=self.shelf.path.parent)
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

    async def keep(self, **responses):
        outcome = await asyncio.to_thread(collect, self.shelf, self.now, **responses)
        self.assertEqual(outcome, {"valid_until": self.now + KEEP_SECONDS})

    async def page(self, segment):
        reply = await self.client.get(f"/notes/{segment}")
        return await reply.json() if reply.status == 200 else reply.status

    async def test_the_station_keeps_the_artist_page_and_cover_without_fetching_an_uncredited_photo(self):
        services = Services()
        del services.licence["Artist"]
        pictures = mock.Mock(return_value=JPEG)
        await self.keep(services=services, pictures=pictures)
        pictures.assert_called_once_with(COVER_URL)
        self.assertIsNone(stored_picture(self.shelf, PHOTO_KEY))

        song = self.aired(SegmentKind.TRACK, self.now - 10)
        page = await self.page(song)
        self.assertTrue(page["artist"]["about"]["text"])
        self.assertIsNone(page["artist"]["about"]["photo"])
        cover = await self.client.get(page["cover"])
        self.assertEqual((cover.status, await cover.read()), (200, JPEG.body))

    async def test_picture_cache_ends_at_expiry_even_without_a_sweep(self):
        self.shelf.path.parent.chmod(0o755)
        await self.keep()
        address = PHOTO_PATH
        fresh = await self.client.head(address)
        self.assertEqual((fresh.status, fresh.headers["Cache-Control"]), (200, "public, max-age=86400"))
        self.now += KEEP_SECONDS - 1.5
        last = await self.client.get(address)
        self.assertEqual((last.status, await last.read(), last.headers["Cache-Control"]),
                         (200, JPEG.body, "public, max-age=1"))
        self.now += 1.5
        self.assertEqual((await self.client.head(address)).status, 404)
        self.assertEqual((await self.client.get(address)).status, 404)

    async def test_shared_write_access_denies_both_reading_and_refreshing_artwork(self):
        await self.keep()
        for directory, database in ((0o775, 0o600), (0o755, 0o664)):
            self.shelf.path.parent.chmod(directory)
            self.shelf.path.chmod(database)
            self.assertEqual((await self.client.get(PHOTO_PATH)).status, 500)
            result = await asyncio.to_thread(collect, self.shelf, self.now + KEEP_SECONDS)
            self.assertIn("unanswered", result)
        self.shelf.path.parent.chmod(0o750)
        self.shelf.path.chmod(0o644)
        response = await self.client.get(PHOTO_PATH)
        self.assertEqual((response.status, await response.read()), (200, JPEG.body))

    async def test_picture_reads_refuse_wrong_media_and_oversize_data(self):
        await self.keep()
        with closing(sqlite3.connect(self.shelf.path)) as db, db:
            db.execute("UPDATE pictures SET kind='image/png' WHERE key=?", (PHOTO_KEY,))
        with self.assertLogs("radio.web", "ERROR") as messages:
            wrong = await self.client.get(PHOTO_PATH)
        self.assertEqual(wrong.status, 500)
        body = await wrong.read()
        self.assertNotIn(JPEG.body, body)
        self.assertNotIn(base64.b64encode(JPEG.body), body)
        self.assertNotIn(base64.b64encode(JPEG.body).decode(), "\n".join(messages.output))

        # The transport must carry the entire upper bound after a failed read.
        exact = JPEG.body.ljust(MAX_PICTURE_BYTES, b"x")
        with closing(sqlite3.connect(self.shelf.path)) as db, db:
            db.execute("UPDATE pictures SET kind=?,body=? WHERE key=?", (JPEG.kind, exact, PHOTO_KEY))
        recovered = await self.client.get(PHOTO_PATH)
        self.assertEqual((recovered.status, recovered.content_type), (200, JPEG.kind))
        self.assertEqual(await recovered.read(), exact)
        with closing(sqlite3.connect(self.shelf.path)) as db, db:
            db.execute("UPDATE pictures SET body=? WHERE key=?", (exact + b"x", PHOTO_KEY))
        self.assertEqual((await self.client.get(PHOTO_PATH)).status, 404)

    @contextmanager
    def during_picture(self, advance):
        read = radio_web.Artwork.picture
        seen = []

        async def delayed(reader, key, now):
            result = await read(reader, key, now)
            seen.append(result)
            self.now += advance
            return result

        with mock.patch.object(radio_web.Artwork, "picture", delayed):
            yield seen

    async def test_an_image_expiring_during_the_read_is_not_sent(self):
        await self.keep()
        expiry = self.now + KEEP_SECONDS
        with self.during_picture(KEEP_SECONDS) as seen:
            response = await self.client.get(PHOTO_PATH)
        self.assertEqual(seen, [(JPEG.kind, JPEG.body, expiry)])
        self.assertEqual(response.status, 404)
        self.assertNotIn(JPEG.body, await response.read())

    async def test_a_backwards_clock_does_not_extend_the_last_fractional_second(self):
        await self.keep()
        expiry = self.now + KEEP_SECONDS
        self.now = expiry - 0.5
        with self.during_picture(-20) as seen:
            response = await self.client.head(PHOTO_PATH)
        self.assertEqual(seen, [(JPEG.kind, JPEG.body, expiry)])
        self.assertEqual((response.status, response.headers["Cache-Control"]), (200, "public, max-age=0"))

    async def test_a_song_opens_its_story_its_artist_and_its_earlier_plays(self):
        await self.keep()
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
        await self.keep()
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
        await self.keep()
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
        await self.keep()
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

    @contextmanager
    def during_artwork(self, change=None):
        artwork = radio_web.Artwork.artwork
        reads = []

        async def switched(reader, videos, isrc, now):
            result = await artwork(reader, videos, isrc, now)
            reads.append((videos, isrc, now))
            # Commit after the archive replied but before the receiver
            # can publish any of the credits it first saw.
            if change is not None:
                with closing(sqlite3.connect(self.store.db_path)) as db, db:
                    change(db)
            return result

        with mock.patch.object(radio_web.Artwork, "artwork", switched):
            yield reads

    async def test_a_retraction_while_loading_the_cover_removes_only_that_speech(self):
        await self.keep()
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
        await self.keep()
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
        await self.keep()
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
        self.assertFalse(self.shelf.path.exists())
        with mock.patch.object(self.air, "song_cards") as desk, self.during_artwork() as reads:
            page = await self.page(song)
            self.assertEqual(reads, [({VIDEO}, ISRC, self.now)])
            self.assertEqual(desk.mock_calls, [])
        self.assertEqual((page["cover"], page["artist"]), (None, None))
        self.assertEqual((await self.client.get(f"/notes/pictures/{'0' * 64}")).status, 404)
        self.assertFalse(self.shelf.path.exists())
        # The already running reader must see the collector's first publication.
        await self.keep()
        self.assertEqual((await self.page(song))["cover"], f"/notes/pictures/{COVER_KEY}")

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
        await self.keep()
        apple = self.store.upsert_track(track_id="apple:1440857781", source=TrackSource.APPLE_MUSIC, artist="The Jam",
                                        title="Town Called Malice", seconds=170, isrc=ISRC)
        song = self.aired(SegmentKind.TRACK, self.now - 10, track=apple, status=SegmentStatus.PLAYING)
        # Matching title, artist and ISRC alone do not establish a recording link.
        with self.during_artwork() as reads:
            self.assertIsNone((await self.page(song))["cover"])
            self.assertEqual(reads, [(set(), ISRC, self.now)])

        self.store.link_recordings(f"isrc:{ISRC}", [VIDEO, apple["id"]], isrc=ISRC)
        with self.during_artwork() as reads:
            linked = await self.page(song)
            self.assertEqual(reads, [({VIDEO}, ISRC, self.now)])
        self.assertEqual(linked["cover"], f"/notes/pictures/{COVER_KEY}")
        self.assertEqual(await (await self.client.get(linked["cover"])).read(), JPEG.body)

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
        await self.keep()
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
