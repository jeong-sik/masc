"""What a listener does on the station's page, in OCaml (lib/radio_web, RFC #60381).

Both stations serve the same catalog and settings, and the music services reply
the same to both. A listener looks for songs, asks for some, presses buttons and
lets the page say that it plays. The answers have to be the same, and so must
the rows be that the stations then have.
"""

from __future__ import annotations

import asyncio
from contextlib import closing
import json
from pathlib import Path
import shutil
import sqlite3
import sys
import unittest
from urllib.parse import urlencode

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "radio"))
sys.path.insert(0, str(Path(__file__).resolve().parent))

from models import REQUEST_RECEIVED, RequestStatus, SegmentKind, SegmentStatus, SignalKind, TrackSource  # noqa: E402
from models import public_track  # noqa: E402
from radio_fixture import discovery_replies, seed_request  # noqa: E402
from store import RadioStore  # noqa: E402
import test_radio_searches_in_ocaml as searches  # noqa: E402
import test_radio_store_in_ocaml as records  # noqa: E402
import test_radio_web_in_ocaml as pages  # noqa: E402

SETTINGS = """
[station]
name = "Test Network FM"
timezone = "Asia/Seoul"
country = "KR"
trust_cf_headers = {trusts}
listener_report_seconds = 60
listener_tab_limit = 3

[participants]
hosts = ["ann", "ben"]

[[channels]]
id = "main"
name = "One"
default_host = "ann"

[[channels]]
id = "night"
name = "Two"

[[channels.shows]]
index = 0
start_hour = 14
end_hour = 18
title = "Songs"
host = "ben"

[[channels]]
id = "nobody"
name = "Three"

[[channels]]
id = "books"
name = "Four"

[[channels.shows]]
index = 0
start_hour = 12
end_hour = 24
title = "Read aloud"
format = "reading"

[[channels]]
id = "shut"
name = "Five"
enabled = false
"""
VIDEO, OTHER_VIDEO, NEW_VIDEO = "paletteIU_1", "sameTitle_1", "newVideo__1"
SPOTIFY, NEW_SPOTIFY = f"spotify:track:{'5' * 22}", f"spotify:track:{'6' * 22}"
APPLE, NEW_APPLE = "1220001001", "1220001002"
SOUNDCLOUD, NEW_SOUNDCLOUD = "https://soundcloud.com/user-a/kept", "https://soundcloud.com/user-a/new"


def catalog(store: RadioStore) -> None:
    def add(id: str, source: TrackSource, artist: str, title: str, **more: object) -> None:
        store.upsert_track(track_id=id, source=source, artist=artist, title=title, seconds=217, **more)
    add(VIDEO, TrackSource.YOUTUBE, "IU", "Palette", channel="IU - Topic", isrc="KRA381700241", album="Palette",
        release_year=2017)
    # The same names, so a listener is offered one of them.
    add(OTHER_VIDEO, TrackSource.YOUTUBE, "IU", "Palette")
    add(SPOTIFY, TrackSource.SPOTIFY, "아이유", "밤편지", album="Palette")
    add(f"apple:{APPLE}", TrackSource.APPLE_MUSIC, "IU", "Through the Night", release_year=2017)
    add(f"sc:{SOUNDCLOUD}", TrackSource.SOUNDCLOUD, "User A", "Night Tape", url=SOUNDCLOUD)
    add("dQw4w9WgXcQ", TrackSource.YOUTUBE, "a" * 100, "b" * 100)


def itunes(id: int, artist: str, title: str, **more: object) -> dict[str, object]:
    return {"wrapperType": "track", "trackId": id, "artistName": artist, "trackName": title,
            "trackTimeMillis": 200_000, **more}


def asked_of(place: str, **fields: str) -> str:
    return f"https://{place}?{urlencode(fields)}"


def by_name(name: str, *songs: dict[str, object]) -> list[tuple[str, object]]:
    """A station in Korea uses the US iTunes store for each page size."""
    return [(asked_of("itunes.apple.com/search", term=name, media="music", entity="song", country="US",
                      limit=str(most)), {"results": songs}) for most in range(1, 13)]


def page_on(service: str, **said: str) -> tuple[str, object]:
    link = said.pop("link")
    more = {} if service == "open.spotify.com" else {"format": "json"}
    return asked_of(f"{service}/oembed", url=link, **more), said


LONG = "long" * 50
APPLE_LOOKUP = asked_of("itunes.apple.com/lookup", id=NEW_APPLE, entity="song", country="US")
REPLIES = dict([
    *by_name("night", itunes(1, "IU", "Through the Night"),
             itunes(2, "Elliott", "Night Walk", collectionName="Walks", releaseDate="2003-05-01T07:00:00Z")),
    *by_name("nothing at all"), *by_name("iu", itunes(3, "IU", "Blueming")),
    *by_name(LONG[:160], itunes(4, "A", "Long")), *by_name("한글 노래", itunes(5, "가수", "한글 노래")),
    (APPLE_LOOKUP, {"results": [itunes(int(NEW_APPLE), "IU", "Dear Name", collectionName="Palette")]}),
    page_on("open.spotify.com", link=f"https://open.spotify.com/track/{'6' * 22}", title="Jam Jam"),
    page_on("soundcloud.com", link=NEW_SOUNDCLOUD, title="New Tape by User A", author_name="User A",
            html="api.soundcloud.com/tracks/1"),
    page_on("www.youtube.com", link=f"https://www.youtube.com/watch?v={NEW_VIDEO}", title="IU - Blueming",
            author_name="IU - Topic"),
])
# In the way that the stand-in for the services finds them.
TOLD = [[searches.where(url), [200, json.dumps(said)]] for url, said in REPLIES.items()]


REQUESTS = ("SELECT id, channel, listener_name, query_text, note, track_id, status, handled_by, reply_segment_id, "
            "created_at, updated_at FROM listener_requests ORDER BY rowid")
SIGNALS = ("SELECT id, binding, kind, priority, coalesce_key, payload_json, created_at, attempts, next_attempt_at, "
           "delivered_at, receipt_id, terminal_error, return_binding, live_retry_base, reserved "
           "FROM signals WHERE kind = 'radio_listener_request' ORDER BY rowid")
OTHERS = ("SELECT * FROM reactions ORDER BY 1, 2, 3", "SELECT * FROM listener_hours ORDER BY 1, 2, 3, 4, 5")


def rows(db: sqlite3.Connection) -> list[list[object]]:
    """What a station has. The ids are random, so a request is told by its place."""
    requests = [list(row) for row in db.execute(REQUESTS)]
    places = {row[0]: f"request {place}" for place, row in enumerate(requests)}
    signals = []
    for row in db.execute(SIGNALS):
        payload = json.loads(row["payload_json"])
        request = payload["request_id"]
        key = f"req:{payload['channel']}:{request}"
        signals.append([row["id"] == RadioStore._signal_id(row["binding"], SignalKind(row["kind"]), key),
                        {**payload, "request_id": places[request]}, *(row[name] for name in row.keys()
                                                                      if name not in ("id", "payload_json"))])
    return [[[places[row[0]], *row[1:]] for row in requests], signals,
            *([list(row) for row in db.execute(question)] for question in OTHERS)]


@unittest.skipUnless(shutil.which(records.PROGRAM), f"{records.PROGRAM} is not built")
@unittest.skipIf(pages.web is None, "aiohttp is not installed")
class ListenerPagesInOcaml(unittest.IsolatedAsyncioTestCase):
    def setUp(self) -> None:
        self.discovery_requests = self.enterContext(discovery_replies(TOLD))

    def stations(self, **scene: object):
        return pages.stations(self, **{"template": SETTINGS, "prepare": catalog, "replies": TOLD,
                                       "origin": "https://radio.example.org", "local": False, "trusts": True, **scene})

    def same_rows(self, both: pages.Stations) -> list[list[object]]:
        with closing(sqlite3.connect(f"file:{both.records}?mode=ro", uri=True)) as db:
            db.row_factory = sqlite3.Row
            ours = rows(db)
        self.assertEqual(ours, rows(both.store.db))
        return ours

    async def look(self, both: pages.Stations, client: int, path: str = "/discover", **query: object) -> pages.Page:
        """The offers of both are compared, and whatever else they answer."""
        raw = pages.written("GET", f"{path}?{urlencode(query, errors='surrogateescape')}",
                            [("Host", both.host), ("CF-Connecting-IP", f"10.4.0.{client}")])
        theirs, ours = [await pages.ask(port, raw) for port in (both.python, both.ocaml)]
        self.assertEqual(ours.status, theirs.status, (query, ours.body, theirs.body))
        self.assertEqual(json.loads(ours.body), json.loads(theirs.body), query)
        return theirs

    async def sends(self, both: pages.Stations, page: str, body: object, client: int = 1) -> tuple[int, object]:
        text = body if isinstance(body, bytes) else json.dumps(body, ensure_ascii=client % 2 == 0).encode()
        raw = pages.written("POST", page, [("Host", both.host), pages.JSON, ("Origin", f"https://{both.host}"),
                                           ("CF-Connecting-IP", f"10.5.0.{client}"),
                                           ("Content-Length", str(len(text)))], text)
        theirs, ours = [await pages.ask(port, raw) for port in (both.python, both.ocaml)]
        answers = [None if not answer.body else json.loads(answer.body) for answer in (ours, theirs)]
        self.assertEqual(ours.status, theirs.status, (page, body, answers))
        if ours.status == 201:
            # An accepted request identifies the new row and its actual notification.
            with closing(sqlite3.connect(f"file:{both.records}?mode=ro", uri=True)) as db:
                for answer, store in zip(answers, (db, both.store.db), strict=True):
                    self.assertIs(answer["accepted"], True)
                    request_id = answer.pop("request_id")
                    self.assertTrue(request_id)
                    last = store.execute("SELECT id, channel, query_text FROM listener_requests "
                                         "ORDER BY rowid DESC LIMIT 1").fetchone()
                    self.assertEqual(tuple(last), (request_id, answer["channel"], answer["query"]))
                    payload, = store.execute("SELECT payload_json FROM signals WHERE kind = 'radio_listener_request' "
                                             "ORDER BY rowid DESC LIMIT 1").fetchone()
                    signal = json.loads(payload)
                    self.assertEqual((signal["request_id"], signal["channel"]), (request_id, answer["channel"]))
        elif ours.status >= 400:
            for answer in answers:
                self.assertTrue(answer.pop("error"))
        self.assertEqual(answers[0], answers[1], (page, body))
        return ours.status, answers[0]

    async def test_song_notes_follow_the_broadcast_when_the_clock_and_catalogue_change(self) -> None:
        first, intro, target, waiting = (letter * 64 for letter in "bcde")
        earlier = pages.NOW + 30

        def prepare(store: RadioStore) -> None:
            def play(segment: str, at: float, *, words: str | None = None) -> None:
                store.enqueue_segment(
                    channel="night", kind=SegmentKind.TRACK if words is None else SegmentKind.VOICE,
                    seg_id=segment, track_id=pages.LOCAL if words is None else None, duration=5,
                    speaker="ben", speaker_name="Ben", text=words, programme_key="f" * 64,
                    audio_file=None if words is None else "intro.mp3", now=at)
                store.start_segment(segment, at)
                store.finish_segment(segment, now=at + 5)

            # Each start is later in the playout but earlier on the wall clock.
            play(first, earlier)
            play(intro, pages.NOW + 20, words="The second title.")
            store.db.execute("UPDATE tracks SET title=? WHERE id=?", ("Second", pages.LOCAL))
            play(target, pages.NOW + 10)
            store.attach_intro(target, intro)
            store.db.execute("UPDATE tracks SET artist=? WHERE id=?", ("Another", pages.LOCAL))
            store.enqueue_segment(channel="night", seg_id=waiting, kind=SegmentKind.TRACK,
                                  track_id=pages.LOCAL, duration=5, now=pages.NOW)

        async with self.stations(prepare=prepare, replies=()) as both:
            playlist = await both.both("GET", "/playlist?ch=night")
            self.assertEqual(playlist.status, 200)
            items = {item["id"]: item for item in json.loads(playlist.body)["items"]}
            self.assertEqual(set(items), {first, target})
            self.assertIsNone(items[target]["track"])
            reply = await both.both("GET", f"/notes/{target}")
            self.assertEqual(reply.status, 200)
            body = json.loads(reply.body)
            self.assertEqual((body["segment"], body["performer"], body["title"]), (target, "한 사람", "Second"))
            for key in ("performer", "title"):
                self.assertEqual(body[key], items[target][key])
            self.assertEqual(body["story"], {"speaker": "Ben", "text": "The second title."})
            self.assertEqual(body["plays"], {"count": 1, "recent": [{"title": "첫차", "started_at": earlier}]})
            self.assertIsNone(body["artist"])
            self.assertIsNone(body["cover"])
            for unavailable in (intro, waiting):
                self.assertEqual((await both.both("GET", f"/notes/{unavailable}")).status, 404)

    async def test_a_listener_looks_for_a_song(self) -> None:
        async with self.stations() as both:
            tracks = "SELECT * FROM tracks ORDER BY id"
            before = list(both.store.db.execute(tracks))
            apple_link = f"https://music.apple.com/kr/song/{NEW_APPLE}"
            asked: list[dict[str, object]] = [
                {"q": "night", "limit": 8}, {"q": "  night  "}, {"q": "nothing at all"}, {"q": ""}, {"q": " \t"}, {},
                {"q": "iu", "limit": 12}, {"q": "iu", "limit": 99}, {"q": "iu"}, {"q": "iu", "limit": 1},
                {"q": "iu", "limit": -4}, {"q": "iu", "limit": 0}, {"q": "iu", "limit": "many"},
                {"q": "iu", "limit": ""}, {"q": "nobody knows"}, {"q": LONG},
                {"q": "한글 노래", "limit": 1}, {"q": "첫차"},
                {"q": VIDEO}, {"q": f"https://youtu.be/{VIDEO}"}, {"q": SPOTIFY},
                {"q": f"https://music.apple.com/kr/song/{APPLE}"}, {"q": SOUNDCLOUD},
                {"q": f"https://www.youtube.com/watch?v={NEW_VIDEO}"},
                {"q": f"  https://www.youtube.com/watch?{'a=1&' * 60}v={NEW_VIDEO}\n"},
                {"q": NEW_SPOTIFY}, {"q": apple_link}, {"q": NEW_SOUNDCLOUD},
                {"q": f"https://soundcloud.com/user-a/{'x' * 1100}"}, {"q": "https://soundcloud.com/user-a/unknown"},
            ]
            kinds = set()
            statuses = set()
            answers: dict[str, pages.Page] = {}
            for number, query in enumerate(asked):
                reply = await self.look(both, number // 15, **query)
                statuses.add(reply.status)
                if "limit" not in query and isinstance(text := query.get("q"), str):
                    answers[text] = reply
                if reply.status == 200:
                    kinds.update((item["provider"], item["source"]) for item in json.loads(reply.body)["items"])
            self.assertEqual(kinds, {
                ("catalog", "youtube"), ("catalog", "spotify"), ("catalog", "apple_music"), ("catalog", "soundcloud"),
                ("catalog", "local"), ("itunes", "apple_music"), ("youtube", "youtube"), ("spotify", "spotify"),
                ("soundcloud", "soundcloud")})
            self.assertEqual(statuses, {200, 400, 503})
            self.assertEqual(list(both.store.db.execute(tracks)), before)

            def items(text: str) -> list[dict]:
                self.assertEqual(answers[text].status, 200, text)
                return json.loads(answers[text].body)["items"]

            self.assertEqual(items("nothing at all"), [])
            self.assertEqual(answers["nobody knows"].status, 503)
            self.assertEqual(answers["https://soundcloud.com/user-a/unknown"].status, 503)
            # A silent music service does not hide local matches or expose their file names.
            self.assertEqual(items("첫차"), [{
                "id": pages.LOCAL, "video": None, "source": "local", "artist": "한 사람", "title": "첫차",
                "seconds": 190, "channel": "", "url": "", "audio_url": f"/track/{pages.LOCAL}",
                "provider": "catalog", "store": "Catalog", "ref": pages.LOCAL,
            }])
            self.assertEqual(items(VIDEO), [{
                "id": VIDEO, "video": VIDEO, "source": "youtube", "artist": "IU", "title": "Palette",
                "seconds": 217, "channel": "IU - Topic", "url": f"https://www.youtube.com/watch?v={VIDEO}",
                "isrc": "KRA381700241", "album": "Palette", "release_year": 2017,
                "provider": "catalog", "store": "Catalog", "ref": VIDEO,
            }])
            self.assertEqual(items(f"https://youtu.be/{VIDEO}"), items(VIDEO))
            for link, track, title, store, ref in (
                (NEW_SPOTIFY, NEW_SPOTIFY, "Jam Jam", "Spotify", NEW_SPOTIFY),
                (NEW_SOUNDCLOUD, searches.name_of(NEW_SOUNDCLOUD), "New Tape", "SoundCloud", NEW_SOUNDCLOUD),
            ):
                song, = items(link)
                self.assertEqual((song["id"], song["title"], song["seconds"], song["store"], song["ref"]),
                                 (track, title, None, store, ref))
            self.assertIn(searches.where(APPLE_LOOKUP), self.discovery_requests)
            address = f"https://music.apple.com/us/song/{NEW_APPLE}"
            self.assertEqual(items(apple_link), [{
                "id": f"apple:{NEW_APPLE}", "video": None, "source": "apple_music", "apple_song": NEW_APPLE,
                "artist": "IU", "title": "Dear Name", "seconds": 200, "channel": "", "url": address,
                "album": "Palette", "provider": "itunes", "store": "Apple Music", "ref": address,
            }])
            # The catalog keeps its own copy of Through the Night when iTunes also offers it.
            night = items("  night  ")
            self.assertIn(searches.on_itunes("night", 8), self.discovery_requests)
            self.assertCountEqual([item["id"] for item in night],
                                  [searches.name_of(SOUNDCLOUD), f"apple:{APPLE}", "apple:2"])
            walk = next(item for item in night if item["id"] == "apple:2")
            self.assertEqual((walk["title"], walk["album"], walk["release_year"]), ("Night Walk", "Walks", 2003))
            # Python reads bytes that are no text as question marks and searches for them.
            raw = pages.written("GET", "/discover?q=%ff%fe", [("Host", both.host), ("CF-Connecting-IP", "10.4.9.9")])
            self.assertEqual((await pages.ask(both.ocaml, raw)).status, 400)

    async def test_catalogue_browses_recordings_without_contacting_music_services(self) -> None:
        def prepare(store: RadioStore) -> None:
            catalog(store)
            for number in range(64):
                store.upsert_track(track_id=f"record{number:05d}", source=TrackSource.YOUTUBE, artist="Genius",
                                   title=f"Set {number}", seconds=199, added_by="staff", now=pages.NOW + number)
            store.db.execute("UPDATE tracks SET tags_json = ? WHERE id = ?", (json.dumps(["숨은노래"]), VIDEO))

        async with self.stations(prepare=prepare) as both:
            async def tracks(*, page_size=None, **query):
                reply = await self.look(both, 70, "/songs", **query)
                self.assertEqual(reply.status, 200, query)
                songs = json.loads(reply.body)["tracks"]
                rows = both.store.catalogue_rows()
                ranked = await asyncio.to_thread(both.store.rank_tracks, query.get("q", "").strip(), rows)
                self.assertEqual(songs, [public_track(row) for row in ranked[:page_size]])
                return [song["id"] for song in songs]

            # Expected sizes are part of these cases. Do not repeat the page's limit calculation.
            for size, params in ((30, {}), (60, {"q": "!!!", "limit": "１００"}), (1, {"limit": "-1"})):
                with self.subTest(size=size):
                    self.assertEqual(len(await tracks(page_size=size, **params)), size)
            self.assertEqual(set(await tracks(q="Palette")), {VIDEO, OTHER_VIDEO})
            # The channel's "IU" can match an individual short word. "Genius" cannot.
            self.assertEqual(set(await tracks(q="IU")), {VIDEO, OTHER_VIDEO, f"apple:{APPLE}"})
            self.assertEqual(set(await tracks(q="IU missing")), {VIDEO, OTHER_VIDEO, f"apple:{APPLE}"})
            self.assertEqual(set(await tracks(q="live Palette missing")), {VIDEO, OTHER_VIDEO})
            self.assertEqual(await tracks(q="숨은노래"), [VIDEO])
            self.assertEqual(await tracks(q="첫차"), [pages.LOCAL])
            self.assertEqual(await tracks(q=" " * 170 + "밤편지"), [SPOTIFY])
            bad = await self.look(both, 70, "/songs", limit="1__0")
            self.assertEqual((bad.status, json.loads(bad.body)), (400, {"error": "Invalid limit"}))
            self.assertEqual(self.discovery_requests, [])

    async def test_short_artist_names_match_across_punctuation_and_scripts(self) -> None:
        artists = ("IU(아이유)", "방탄소년단(BTS)", "EXO-K", "SG워너비", "S.E.S.", "Mon", "Genius", "IU9", "XSG",
                   "Pokémon", "Poke\u0301mon")

        def prepare(store: RadioStore) -> None:
            for number, artist in enumerate(artists):
                store.upsert_track(track_id=f"record{number:05d}", source=TrackSource.YOUTUBE, artist=artist,
                                   title="Concert", seconds=199, added_by="staff", now=pages.NOW + number)

        async with self.stations(prepare=prepare) as both:
            for number, term in enumerate(("iu", "BTS", "EXO", "sg", "SES", "mon")):
                with self.subTest(term=term):
                    expected = [artists[number]]
                    for query in (term, f"{term} missing"):
                        rows = await asyncio.to_thread(both.store.rank_tracks, query, both.store.catalogue_rows())
                        self.assertEqual([row["artist"] for row in rows], expected)
                        result = await self.look(both, 80 + number, "/songs", q=query)
                        self.assertEqual(result.status, 200)
                        self.assertEqual([row["artist"] for row in json.loads(result.body)["tracks"]], expected)
                    found = await self.look(both, 80 + number, q=term, limit=1)
                    self.assertEqual(found.status, 200)
                    self.assertEqual([row["artist"] for row in json.loads(found.body)["items"]], expected)
            self.assertEqual(self.discovery_requests, [])

    async def test_discovery_strips_before_clipping_and_reads_decimal_limits(self) -> None:
        async with self.stations() as both:
            blank = await self.look(both, 42, q="  ", limit="wrong")
            self.assertEqual((blank.status, json.loads(blank.body)), (200, {"items": []}))
            for words in (" " * 1024 + LONG, " " * 160 + "night"):
                answer = await self.look(both, 42, q=words)
                self.assertEqual(answer.status, 200)
                self.assertTrue(json.loads(answer.body)["items"])
            for count in ("0x10", "0b10", "1_", "1__0", "_1", "+", "12a"):
                self.assertEqual((await self.look(both, 42, q="night", limit=count)).status, 400, count)
            for count in (" +1 ", "-0", "1_0", "１２", "9" * 100):
                self.assertEqual((await self.look(both, 42, q="night", limit=count)).status, 200, count)

    async def test_a_listener_asks_for_a_song(self) -> None:
        video = f"https://youtu.be/{NEW_VIDEO}"
        asked: list[dict[str, object]] = [
            {"query": "아이유 밤편지", "listener": "하나", "note": "비 오는 날에\n  잘 듣고 있어요"},
            {"query": "IU - Palette", "track_id": VIDEO, "channel": "night"},
            {"query": "IU - Palette", "track_id": VIDEO, "video": VIDEO}, {"query": "x", "track_id": f"apple:{APPLE}"},
            {"query": "a song that is long", "track_id": "dQw4w9WgXcQ"},
            {"query": "x", "track_id": SPOTIFY}, {"query": "gone", "track_id": "goneVideo_1"},
            {"query": "gone", "track_id": "no id"}, {"query": "", "track_id": ""}, {"query": "", "track_id": None},
            {"query": video}, {"query": f"  {video}  "}, {"video": NEW_VIDEO},
            {"video": f"https://www.youtube.com/watch?v={NEW_VIDEO}", "query": ""}, {"video": "no video"},
            {"query": "첫차", "video": NEW_VIDEO}, {"query": VIDEO, "video": NEW_VIDEO},
            {"query": "가" * 160, "video": NEW_VIDEO}, {"query": "가" * 161, "video": NEW_VIDEO},
            {"query": "a" * 1025, "video": NEW_VIDEO}, {"query": "audio", "note": "a\u3000\u3000b"},
            {"query": "words", "video": "no video"}, {"query": "words", "video": NEW_SPOTIFY}, {"video": NEW_SPOTIFY},
            {"query": NEW_SPOTIFY}, {"query": NEW_SPOTIFY, "video": NEW_VIDEO},
            {"query": f"https://open.spotify.com/track/{'6' * 22}?si=1"},
            {"query": f"https://music.apple.com/us/song/{NEW_APPLE}"}, {"query": NEW_SOUNDCLOUD},
            {"query": "a" * 160}, {"query": "a" * 161}, {"query": "가" * 160}, {"query": "a" * 1025},
            {"query": "a\nb"}, {"query": "a", "listener": "가" * 40}, {"query": "a", "listener": "a" * 41},
            {"query": "a", "listener": " "},
            {"query": "a", "listener": 7}, {"query": "a", "listener": None}, {"query": "a", "listener": "a\nb"},
            {"query": "a", "listener": "  a  "}, {"query": "a", "note": "a" * 240}, {"query": "a", "note": "a" * 241},
            {"query": "a", "note": f" {'a ' * 120}\r\n"}, {"query": "a", "note": "\t\n "}, {"query": "a", "note": 7},
            {"query": "a", "note": "\u200b"}, {"query": 7}, {"query": "a", "video": 7}, {"query": "a", "track_id": 7},
            {"query": "\u1100\u1161"}, {"query": " \u3000"}, {},
            {"query": "a", "channel": ""}, {"query": "a", "channel": None}, {"query": "a", "channel": "nobody"},
            {"query": "a", "channel": "shut"}, {"query": "a", "channel": "nowhere"}, {"query": "a", "channel": 7},
            {"query": "a", "channel": "books"}, {"query": 7, "channel": "books"},
        ]
        mics = ("mic-ann", "mic-ben")
        for outputs in ((), ("cue", *mics, "return-ann", "return-ben"), ("requests", "mic-ben"), ("cue", "mic-ann"),
                        (*mics, "requests", REQUEST_RECEIVED)):
            async with self.stations(outputs=outputs) as both:
                statuses = set()
                for client, body in enumerate(asked if not outputs else asked[:2] + asked[-6:-4]):
                    status, _ = await self.sends(both, "/request", body, client)
                    statuses.add(status)
                requests, signals, *_ = self.same_rows(both)
                self.assertEqual(await self.woken(both), len(requests))
                received = [row for row in signals if row[2] == REQUEST_RECEIVED]
                self.assertEqual(len(received), len(requests) if REQUEST_RECEIVED in outputs else 0)
                self.assertEqual(len(signals) - len(received), len(requests))
                if not outputs:
                    self.assertEqual({row[2] for row in signals}, {*mics, "requests"})
                    self.assertEqual(statuses, {201, 400, 409})

    async def test_only_a_link_to_the_selected_video_replaces_the_caption(self) -> None:
        caption = f"Live version of {NEW_VIDEO} from Seoul"
        another = f"https://www.youtube.com/watch?v={OTHER_VIDEO}&list={NEW_VIDEO}"
        async with self.stations() as both:
            for query, expected in (
                (NEW_VIDEO, NEW_VIDEO),
                (f"https://youtu.be/{NEW_VIDEO}", NEW_VIDEO),
                (caption, f"{caption} ({NEW_VIDEO})"),
                (another, f"{another} ({NEW_VIDEO})"),
                ("가" * 160, "가" * 144 + f" ({NEW_VIDEO})"),
                ("가" * 161, NEW_VIDEO),
            ):
                with self.subTest(query=query):
                    outcome = await self.sends(both, "/request", {"query": query, "video": NEW_VIDEO})
                    self.assertEqual(outcome, (201, {"accepted": True, "channel": "main", "query": expected}))

    async def woken(self, both: pages.Stations) -> object:
        """How often the OCaml station was told that a signal waits."""
        raw = pages.written("GET", "/test/woken", [("Host", both.host)])
        return json.loads((await pages.ask(both.ocaml, raw)).body)

    async def test_missing_text_and_explicit_null_are_different(self) -> None:
        async with self.stations() as both:
            for body in ({"query": None, "track_id": VIDEO}, {"query": "music", "note": None}):
                status, _ = await self.sends(both, "/request", body)
                self.assertEqual(status, 400)
            self.assertEqual(self.same_rows(both)[:2], [[], []])
            self.assertEqual(await self.woken(both), 0)
            status, answer = await self.sends(both, "/request", {"track_id": VIDEO})
            self.assertEqual(status, 201)
            self.assertTrue(answer["query"])
            self.assertEqual(await self.woken(both), 1)

    async def test_other_tabs_recover_one_receipt_without_another_notification(self) -> None:
        async with self.stations() as both:
            entry = {"channel": "main", "query": "a request", "listener": "Ana", "note": "here\nwe go"}
            submission = {**entry, "submission_id": "b" * 32}

            headers = [pages.JSON, ("Origin", f"https://{both.host}")]
            data = json.dumps(submission).encode()
            request = pages.written("POST", "/request",
                                    [("Host", both.host), *headers, ("Content-Length", str(len(data)))], data)
            # Either socket can get there first, independently at each station.
            recovered = []
            for port in (both.python, both.ocaml):
                replies = await asyncio.gather(pages.ask(port, request), pages.ask(port, request))
                self.assertEqual([answer.status for answer in replies], [201, 201])
                new, known = sorted((json.loads(answer.body) for answer in replies), key=lambda r: r["repeated"])
                self.assertIs(new["accepted"], True)
                self.assertIs(new["repeated"], False)
                self.assertTrue(new["request_id"])
                self.assertEqual(known, {**new, "repeated": True})
                recovered.append(known)
            receipt, other = recovered
            self.assertEqual(receipt, other)
            requests, signals, *_ = self.same_rows(both)
            self.assertEqual((len(requests), len(signals), await self.woken(both)), (1, 1, 1))

            for change in ({"query": "different"}, {"channel": "night"}, {"listener": "Ben"}, {"note": "new"}):
                status, reason = await self.sends(both, "/request", {**submission, **change})
                self.assertEqual((status, reason), (409, {"reason": "submission_mismatch"}))
            self.assertEqual((await self.sends(both, "/request", {**entry, "submission_id": "c" * 32}))[0], 201)
            check = {**submission, "note": "here we go", "receipt_only": True}
            retry = await both.both("POST", "/request", headers, json.dumps(check).encode())
            self.assertEqual((retry.status, json.loads(retry.body)), (201, receipt))
            self.assertEqual(len(self.same_rows(both)[0]), 2)
            self.assertEqual(await self.woken(both), 2)
            ids = [row[0] for row in both.store.db.execute(REQUESTS)]
            self.assertEqual(ids[0], receipt["request_id"])
            self.assertNotEqual(ids[0], ids[1])

    async def test_receipt_lookup_does_not_admit_an_unseen_request(self) -> None:
        async with self.stations() as both:
            submission = {"query": "night", "submission_id": "a" * 32}
            for channel in ("main", "books"):
                check = {**submission, "channel": channel, "receipt_only": True}
                self.assertEqual(await self.sends(both, "/request", check), (404, {"reason": "receipt_not_found"}))
            for invalid in ({"query": "night", "receipt_only": True}, {**submission, "receipt_only": 1},
                            {**submission, "receipt_only": None}):
                self.assertEqual((await self.sends(both, "/request", invalid))[0], 400)
            self.assertEqual(self.same_rows(both)[:2], [[], []])
            self.assertEqual(await self.woken(both), 0)
            status, original = await self.sends(both, "/request", submission)
            self.assertEqual(status, 201)
            assert isinstance(original, dict)
            self.assertIs(original["repeated"], False)
            status, recovered = await self.sends(both, "/request", {**submission, "receipt_only": True})
            self.assertEqual((status, recovered), (201, {**original, "repeated": True}))
            self.assertEqual(await self.woken(both), 1)

    async def test_invalid_submission_never_becomes_a_new_request(self) -> None:
        async with self.stations() as both:
            for value in (None, 1, "", "a" * 31, "0" * 33, "Z" * 32, "b" * 32 + "\n"):
                status, _ = await self.sends(both, "/request", {"query": "night", "submission_id": value})
                self.assertEqual(status, 400)
            self.assertEqual(self.same_rows(both)[:2], [[], []])
            self.assertEqual(await self.woken(both), 0)

    async def test_only_a_proof_for_this_channel_returns_a_receipt(self) -> None:
        path = "/request/status"
        proof = "d" * 32
        body = {"channel": "main", "submission_ids": [proof]}
        async with self.stations() as both:
            self.assertEqual(await self.sends(both, path, body), (200, {"channel": "main", "items": [None]}))
            sent = {"query": "news", "submission_id": proof, "listener": "Sam", "note": "Private"}
            self.assertEqual((await self.sends(both, "/request", sent))[0], 201)
            before = self.same_rows(both)
            receipt = {"query": "news", "created_at": pages.NOW, "state": "received", "kind": None,
                       "started_at": None, "ended_at": None, "replay": None}
            self.assertEqual(await self.sends(both, path, body), (200, {"channel": "main", "items": [receipt]}))
            for channel in ("night", "books"):
                self.assertEqual(await self.sends(both, path, {**body, "channel": channel}),
                                 (200, {"channel": channel, "items": [None]}))
            for channel in ("", None, "shut", "absent"):
                self.assertEqual((await self.sends(both, path, {**body, "channel": channel}))[0], 400)
            for proofs in ([], None, proof, [None], ["X" * 32], [proof, proof * 2], [proof] * 101):
                self.assertEqual((await self.sends(both, path, {**body, "submission_ids": proofs}))[0], 400)
            for invalid in ({"submission_ids": [proof]}, {**body, "listener": "Sam"}):
                self.assertEqual((await self.sends(both, path, invalid))[0], 400)
            other = [pages.JSON, ("Origin", "https://somewhere.else")]
            self.assertEqual((await both.both("POST", path, other, json.dumps(body).encode())).status, 403)
            self.assertEqual(self.same_rows(both), before)
            self.assertEqual(await self.woken(both), 1)

    async def test_receipts_follow_linked_pieces_only_and_distinguish_an_early_cut(self) -> None:
        created = pages.NOW - 100

        def prepare(store: RadioStore) -> None:
            def submit(char: str) -> str:
                return seed_request(store, channel="night", listener_name="Lee", query_text="Song",
                                    note="Private", submission_id=char * 32, now=created)["id"]

            def queue(char: str, kind: SegmentKind) -> str:
                request = submit(char)
                segment = store.enqueue_segment(channel="night", kind=kind, duration=5, speaker="ben",
                                                text="words", track_id=pages.LOCAL if kind == SegmentKind.TRACK else None,
                                                now=created)
                store.attach_listener_request(request, segment)
                return segment["id"]

            store.update_listener_request(submit("0"), status=RequestStatus.REPLIED, now=created)
            store.update_listener_request(submit("1"), status=RequestStatus.DISMISSED, now=created)
            store.finish_segment(queue("2", SegmentKind.TRACK), status=SegmentStatus.CANCELLED, now=created)
            song = queue("3", SegmentKind.TRACK)
            store.start_segment(song, now=created + 1)
            store.finish_segment(song, now=created + 6)
            cut = queue("4", SegmentKind.VOICE)
            store.start_segment(cut, now=created + 9, until=created + 10)
            store.finish_segment(cut, now=created + 10)
            store.start_segment(queue("5", SegmentKind.TRACK), now=pages.NOW - 1)
            queue("6", SegmentKind.VOICE)
            unrelated = store.enqueue_segment(channel="main", kind=SegmentKind.VOICE, duration=5, now=created)
            store.update_listener_request(submit("7"), status=RequestStatus.PENDING,
                                          reply_segment_id=unrelated["id"], now=created)

        async with self.stations(prepare=prepare) as both:
            before = self.same_rows(both)
            data = {"submission_ids": [char * 32 for char in "62073415f"], "channel": "night"}
            outcome = await self.sends(both, "/request/status", data)
            entry = {"query": "Song", "created_at": created, "kind": None,
                     "started_at": None, "ended_at": None, "replay": None}
            self.assertEqual(outcome, (200, {"channel": "night", "items": [
                {**entry, "state": "queued", "kind": "voice"},
                {**entry, "state": "received"},
                {**entry, "state": "replied"},
                {**entry, "state": "unknown"},
                {**entry, "state": "finished", "kind": "track", "started_at": created + 1, "ended_at": created + 6},
                {**entry, "state": "interrupted", "kind": "voice", "started_at": created + 9, "ended_at": created + 10},
                {**entry, "state": "dismissed"},
                {**entry, "state": "playing", "kind": "track", "started_at": pages.NOW - 1},
                None,
            ]}))
            self.assertEqual(self.same_rows(both), before)
            self.assertEqual(await self.woken(both), 0)

    async def test_a_failed_notification_rolls_back_the_request(self) -> None:
        async with self.stations(expected_warnings=1) as both:
            with closing(sqlite3.connect(both.records)) as db:
                for store in (db, both.store.db):
                    store.execute("CREATE TRIGGER refuse_alert BEFORE INSERT ON signals "
                                  "WHEN NEW.kind = 'radio_listener_request' BEGIN SELECT RAISE(ABORT, 'offline'); END")
                data = json.dumps({"query": "night", "submission_id": "e" * 32}).encode()
                request = pages.written("POST", "/request",
                                        [("Host", both.host), pages.JSON, ("Origin", f"https://{both.host}"),
                                         ("Content-Length", str(len(data)))], data)
                for port in (both.python, both.ocaml):
                    page = await pages.ask(port, request)
                    self.assertEqual(page.status, 500)
                    self.assertNotIn("offline", json.loads(page.body)["error"])
                self.assertEqual(self.same_rows(both)[:2], [[], []])
                self.assertEqual(await self.woken(both), 0)
                for store in (db, both.store.db):
                    store.execute("DROP TRIGGER refuse_alert")
            status, _ = await self.sends(both, "/request", data)
            self.assertEqual(status, 201)
            self.assertEqual(await self.woken(both), 1)

    async def test_so_many_requests_and_no_more(self) -> None:
        def almost_full(store: RadioStore) -> None:
            catalog(store)
            for number in range(199):
                seed_request(store, listener_name="A", query_text=f"song {number}", now=1.0)
        async with self.stations(prepare=almost_full) as both:
            request = {"query": "a", "channel": "main", "submission_id": "a" * 32}
            attempts = (request, request, {**request, "submission_id": "c" * 32},
                        {"query": "a", "channel": "night"})
            statuses = [(await self.sends(both, "/request", body, client))[0]
                        for client, body in enumerate(attempts)]
            self.assertEqual(statuses, [201, 201, 429, 201])
            self.assertEqual(await self.woken(both), 2)
            self.assertEqual(len(self.same_rows(both)[0]), 201)

    async def test_a_listener_presses_a_button(self) -> None:
        now = int(pages.NOW) // 3600 * 3600
        async with self.stations() as both:
            heard = await pages.listens(both, "main", [("CF-Connecting-IP", "10.6.0.1")])
            await heard.next()
            bodies: list[object] = [
                {"kind": "enjoy"}, {"kind": "enjoy", "start": now}, {"kind": "music", "start": None},
                {"kind": "talk", "start": now - 3600}, {"kind": "talk", "start": 0}, {"kind": "talk", "start": now},
                {"kind": "enjoy", "channel": "night"}, {"kind": "enjoy", "channel": "books"},
                {"kind": "heart"}, {"kind": None}, {}, {"kind": 1}, {"kind": "enjoy", "start": "now"},
                {"kind": "enjoy", "start": True}, {"kind": "enjoy", "start": float(now)},
                {"kind": "enjoy", "channel": "shut"}, {"kind": "enjoy", "channel": 1}, [],
            ]
            statuses = [(await self.sends(both, "/react", body, client))[0]
                        for client, body in enumerate(bodies)]
            self.assertEqual(statuses, [200] * 8 + [400] * (len(bodies) - 8))
            # Only what was counted is news, and only on its channel.
            news = [(await heard.next())[1] for _ in range(4)]
            self.assertEqual(news[-1]["reactions"], {"enjoy": 2, "music": 1, "talk": 1})
            await both.say("main", "playback", "track_started")
            self.assertEqual((await heard.next())[1]["reason"], "track_started")
            heard.leaves()
            self.assertEqual(len(self.same_rows(both)[2]), 5)

    async def test_a_page_says_that_it_plays(self) -> None:
        def says(receiver: int, **more: object) -> dict[str, object]:
            return {"receiver": f"{receiver:022}", "listening": True, "channel": "main", "hidden": False,
                    "apple": False, "source": "youtube", **more}
        bodies = [says(1), says(2, channel="night"), says(3, hidden=True), says(4), says(4, listening=False),
                  says(2, listening=False, channel="shut"), says(4), says(5), says(1), says(1, channel="shut"),
                  says(1, channel=""), says(1, source="none"), says(1, apple=1), {}, {**says(1), "more": 1}]
        async with self.stations() as both:
            statuses = [(await self.sends(both, "/listening", body, client))[0] for client, body in enumerate(bodies)]
            self.assertEqual(statuses[:9], [204, 204, 204, 503, 204, 204, 204, 503, 204])
            self.assertEqual({*statuses[9:]}, {400})
        nobody_counts = SETTINGS.replace("listener_report_seconds = 60\nlistener_tab_limit = 3\n", "")
        async with self.stations(template=nobody_counts) as both:
            reply = await both.both("POST", "/listening", [pages.JSON, ("Origin", f"https://{both.host}")],
                                    json.dumps(says(1)).encode())
            self.assertEqual(reply.status, 404)

    async def test_nobody_asks_too_often(self) -> None:
        async with self.stations() as both:
            looked = [(await self.look(both, 1, q=VIDEO)).status for _ in range(22)]
            self.assertEqual(looked, [200] * 20 + [429] * 2)
            self.assertEqual(self.discovery_requests, [])
            for page, most in (("/request", 10), ("/react", 30), ("/listening", 6)):
                statuses = [(await self.sends(both, page, {}, 1))[0] for _ in range(most + 2)]
                self.assertEqual(statuses, [400] * most + [429] * 2, page)
                self.assertEqual((await self.sends(both, page, {}, 2))[0], 400)


if __name__ == "__main__":
    unittest.main()
