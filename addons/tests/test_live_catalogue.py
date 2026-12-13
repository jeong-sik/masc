"""Listener discovery, programme requests and producer review are different actions."""

import asyncio
from contextlib import closing
import json
from pathlib import Path
import unittest
from unittest.mock import AsyncMock, patch
from urllib.parse import parse_qs, urlsplit

from addons.tests.test_live_selection import Harness, START, LIVE
from journal import Journal
from radio_plan import identity, DAY, SLOT
from selection import Library

try:
    from aiohttp.test_utils import TestClient, TestServer
    from catalogue import Busy, Catalogue
    from listener import Radio, application
except ModuleNotFoundError as error:
    if error.name != "aiohttp":
        raise
    TestClient = None


def apple(key, name, artist):
    return {"trackId": key, "trackName": name, "artistName": artist, "kind": "song",
            "trackViewUrl": "https://music.apple.com/us/album/album/90?i=" + str(key),
            "previewUrl": "https://example.invalid/file.mp3"}


class StationSearchTests(Harness, unittest.TestCase):
    def test_typing_artist_and_title_or_link(self):
        for word, title in [("뉴진스 디토", "Ditto"), ("아이유블루밍", "Blueming"), ("IU through the night", "밤편지"),
                            ("방탄소년단 다이너마이트", "Dynamite"), ("https://youtu.be/BzYnNdJhZQw?t=50", "밤편지")]:
            self.assertEqual(self.library.find(word)[0]["title"], title)
        self.assertIsNone(self.library.exact_match("Cover artist", "Through the Night"))

    def test_artist_diversity_preserves_requests_and_never_repeats_a_song(self):
        recent = self.library.find("아이유 밤편지")[0]["video"]
        other = self.library.find("아이유블루밍")[0]["video"]
        args = dict(previous=[recent], blocked=set(), remaining=SLOT)
        self.assertNotIn("아이유", [s["artist"] for s in self.library.choices(**args, requests={})])
        songs = self.library.choices(**args, requests={recent: 3, other: 1})
        self.assertEqual(songs[0]["id"], other)
        self.assertNotIn(recent, [r["id"] for r in songs])


    def test_artist_and_title_aliases_share_one_recording_identity(self):
        rows = json.loads((LIVE / "library.json").read_bytes())
        path = self.root / "songs.json"
        duplicate = dict(rows[1], artist="IU", title="Through the Night")
        for songs in ([rows[0], duplicate], [duplicate, rows[0]]):
            path.write_text(json.dumps(songs))
            with self.assertRaises(ValueError):
                Library(path)
        other = dict(rows[1], artist="IU", title="Good Day")
        path.write_text(json.dumps([rows[0], other, rows[2]]))
        library = Library(path)
        self.assertEqual(library.exact_match("아이유", "좋은 날").video, other["video"])
        args = dict(previous=[rows[0]["video"]], blocked=set(), remaining=SLOT)
        self.assertEqual([s["id"] for s in library.choices(**args, requests={})], [rows[2]["video"]])
        self.assertEqual(library.choices(**args, requests={other["video"]: 1})[0]["id"], other["video"])

    def test_genre_aliases_are_search_terms_only(self):
        rows = json.loads((LIVE / "library.json").read_bytes())
        path = self.root / "songs.json"
        songs = [dict(row, artist=artist, title=title) for row, (artist, title) in zip(rows, (
            ("Artist", "Jazz"), ("Artist", "재즈"), ("Jazz", "Track"), ("재즈", "Track"),
            ("Artist", "금요일에 만나요"), ("Artist", "Friday")))]
        path.write_text(json.dumps(songs))
        library = Library(path)
        for song in songs:
            self.assertEqual(library.exact_match(song["artist"], song["title"]).video, song["video"])
        self.assertIn(songs[0]["video"], [row["video"] for row in library.find("재즈")])


@unittest.skipIf(TestClient is None, "Run in the station's aiohttp environment")
class DiscoveryTests(Harness, unittest.IsolatedAsyncioTestCase):
    async def test_youtube_credits_cannot_authorize_a_different_video(self):
        fetch = AsyncMock(return_value={"provider_name": "YouTube", "type": "video",
                                        "author_name": "IU", "title": "Through the Night"})
        catalogue = Catalogue(self.library, fetch=fetch)
        video = "UnknownSong"
        row, = await catalogue.discover("https://youtu.be/" + video + "?t=17")
        self.assertNotIn("video", row)
        self.assertEqual(row["provider"], "YouTube")
        self.assertEqual(row["store"], "https://www.youtube.com/watch?v=" + video)
        request = urlsplit(fetch.await_args.args[0])
        self.assertEqual(request.hostname, "www.youtube.com")
        self.assertEqual(parse_qs(request.query)["url"], [row["store"]])
        ref = row["ref"]
        self.journal.propose(self.now, identity("request"), START, ref, catalogue.proposal(ref))
        self.assertTrue(self.journal.resolve(self.now, self.library))
        self.assertFalse(self.journal.requests(self.now))
        pending, = self.journal.archive(START)["catalogue_requests"]
        self.assertEqual((pending["provider"], pending["link"]), ("YouTube", row["store"]))
        song = json.loads((LIVE / "library.json").read_bytes())[0]
        path = self.root / "verified.json"
        path.write_text(json.dumps([dict(song, video=video)]))
        self.assertFalse(self.journal.resolve(self.now, Library(path)))
        self.assertEqual(self.journal.requests(self.now), {video: 1})

    async def test_eleven_character_words_use_apple_and_registered_ids_stay_local(self):
        fetch = AsyncMock(return_value={"results": [apple(1, "Through the Night", "IU")]})
        catalogue = Catalogue(self.library, fetch=fetch)
        for word in ("Radioactive", "TaylorSwift"):
            row, = await catalogue.discover(word)
            url = urlsplit(fetch.await_args.args[0])
            self.assertEqual((url.hostname, parse_qs(url.query)["term"]), ("itunes.apple.com", [word]))
            self.assertEqual(row["provider"], "Apple Music")
            self.assertEqual(row["channel"], self.track.channel)
            self.assertEqual(row["video"], self.track.video)
        for word in (self.track.video, self.track.public()["url"]):
            row, = await catalogue.discover(word)
            self.assertEqual((row["provider"], row["store"]), ("YouTube", self.track.public()["url"]))
        self.assertEqual(fetch.await_count, 2)

    async def test_unsupported_addresses_never_become_search_terms(self):
        fetch = AsyncMock()
        catalogue = Catalogue(self.library, fetch=fetch)
        for word in ("https://other.invalid/song", "other.invalid/song", "//youtube.com/watch?v=UnknownSong",
                     "youtu.be/UnknownSong", "http://youtu.be/UnknownSong", "https://youtu.be/short",
                     "https://www.youtube.com/watch?v=UnknownSong&v="):
            with self.subTest(word=word), self.assertRaises(ValueError):
                await catalogue.discover(word)
        fetch.assert_not_awaited()


@unittest.skipIf(TestClient is None, "Run in the station's aiohttp environment")
class CatalogueTests(Harness, unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.fetch = AsyncMock(return_value={"results":[
            apple(1, "Through the Night", "IU"), apple(2, "Ditto", "NewJeans"),
            apple(3, "A new song", "An artist"), apple(4, "A new song", "An artist"),
            dict(apple(5, "Incorrect link", "Source"), trackViewUrl="https://other.invalid/"),
            apple(6, "https://example.org", "Invalid"), {}]})
        self.catalogue = Catalogue(self.library, fetch=self.fetch, clock=lambda: self.now)
        self.public = self.enterContext(closing(Journal(self.root, "live")))
        radio = Radio(self.office.plan, self.share, self.library, self.public, clock=lambda: self.now)
        origin = "https://radio.example.org"
        with patch("listener.Catalogue", return_value=self.catalogue):
            self.client = TestClient(TestServer(application(radio, origin)))
        self.addAsyncCleanup(self.client.close)
        self.headers = {"Host":"radio.example.org", "Origin":origin}
        await self.client.start_server()

    async def request(self, endpoint, data, expected=200):
        response = await self.client.post(endpoint, headers=self.headers, json=data)
        self.assertEqual(response.status, expected)
        return await response.json() if expected == 200 else None

    async def test_discovery_is_explicit_and_no_song_is_auto_enqueued(self):
        result = await self.client.get("/songs?q=NewJeans", headers=self.headers)
        self.assertEqual(result.status, 200)
        self.fetch.assert_not_called()
        for _ in range(2):
            rows = (await self.request("/discover", {"query": "뉴진스 디토"}))["songs"]
            self.assertEqual(len(rows), 3)
            self.assertIn("video", rows[0])
            self.assertEqual(rows[1]["title"], "Ditto")
            self.assertNotIn("video", rows[2])
            self.assertNotIn("preview", str(rows))
        self.assertEqual(self.fetch.await_count, 1)
        target = urlsplit(self.fetch.await_args.args[0])
        self.assertEqual(target.hostname, "itunes.apple.com")
        self.assertEqual(parse_qs(target.query)["term"], ["뉴진스 디토"])
        self.assertFalse(self.public.requests(self.now))

    async def test_pending_request_stays_off_air_until_verified_and_replays_deduplicate(self):
        row = (await self.request("/discover", {"query": "An artist"}))["songs"][2]
        form = {"id":identity("listener"), "start":START, "ref":row["ref"]}
        await self.request("/request", dict(form, ref=identity("forged")), 400)
        await self.request("/request", dict(form, artist="Not issued"), 400)
        await self.request("/request", dict(form, start=START+DAY), 400)
        self.assertEqual((await self.request("/request", form))["status"], "verification_pending")
        self.catalogue.cache.clear()
        await self.request("/request", form)
        await self.request("/request", {**form, "start":START+SLOT}, 400)
        self.assertEqual(self.public.resolve(self.now, self.library), [
            {"artist":"An artist", "title":"A new song", "requests":1}])
        self.assertFalse(self.public.requests(self.now))
        self.assertFalse(self.public.playlist()["tracks"])
        source = json.loads((LIVE / "library.json").read_bytes())[0]
        candidate = dict(source, artist=row["artist"], title=row["title"], video="0123456789x")
        path = self.root / "verified.json"
        path.write_text(json.dumps([candidate]))
        library = Library(path)
        self.assertEqual(self.public.resolve(self.now, library), [])
        self.assertEqual(self.public.resolve(self.now, library), [])
        self.assertEqual(self.public.requests(self.now), {"0123456789x":1})
        self.assertEqual(len(self.public.archive(START)["catalogue_requests"]), 1)

    async def test_video_links_never_fetch_the_listener_supplied_address(self):
        self.fetch.return_value = {"provider_name":"YouTube", "type":"video", "author_name":"An artist",
                                   "title":"Song", "html":"<script>not used</script>"}
        rows = (await self.request("/discover", {"query":"https://youtu.be/0123456789x?t=7"}))["songs"]
        self.assertEqual(len(rows), 1)
        self.assertEqual(urlsplit(self.fetch.await_args.args[0]).hostname, "www.youtube.com")
        self.assertEqual(rows[0]["store"], "https://www.youtube.com/watch?v=0123456789x")
        self.assertNotIn("html", rows[0])
        self.assertNotIn("video", rows[0])
        await self.request("/discover", {"query":"https://other.invalid/path"}, 400)
        self.assertEqual(self.fetch.await_count, 1)

    async def test_provider_error_and_limits_do_not_affect_local_search(self):
        self.fetch.side_effect = Busy
        await self.request("/discover", {"query":"song"}, 429)
        rows = (await self.request("/discover", {"query":"https://youtu.be/BzYnNdJhZQw"}))["songs"]
        self.assertEqual(rows[0]["title"], "밤편지")
        self.assertEqual(self.fetch.await_count, 1)
