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
