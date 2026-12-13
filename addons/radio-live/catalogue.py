"""Opt-in discovery of external artists. No preview, stream or server media download."""

import asyncio
from collections import OrderedDict, deque
import json
import re
import time
from urllib.parse import urlencode, urlsplit

import aiohttp

from microphone import spoken
from radio_plan import identity, plain
from selection import normalize, song_key, video_id


# Unsupported links must never become third-party search terms.
ADDRESS = re.compile(r"(?:\b[a-z][a-z0-9+.-]*:\S|//|(?:[\w-]+\.)+[\w-]{2,}(?:[/?#:\s]|$))", re.I)


class Busy(Exception):
    pass


class SearchUnavailable(Exception):
    pass


async def lookup(endpoint):
    # The endpoints are assembled here from search words or a validated video
    # id. Never download a listener-provided URL or follow a redirect.
    try:
        async with aiohttp.ClientSession(timeout=aiohttp.ClientTimeout(total=6)) as session:
            async with session.get(endpoint, allow_redirects=False) as response:
                if response.status == 429:
                    raise Busy()
                if response.status != 200:
                    raise SearchUnavailable()
                body = bytearray()
                async for chunk in response.content.iter_chunked(16384):
                    body.extend(chunk)
                    if len(body) > 512 * 1024:
                        raise SearchUnavailable()
                return json.loads(body)
    except (aiohttp.ClientError, TimeoutError, ValueError, OSError, RecursionError) as exc:
        raise SearchUnavailable() from exc


def result(source, item, artist, title, url, library):
    artist, title = spoken(artist, 86), spoken(title, 96)
    if not normalize(artist) or not normalize(title) or any(c in artist + title for c in "{}"):
        raise ValueError("Missing song information")
    # A video request names a specific recording. Its oEmbed credits are not proof of identity.
    match = library.songs.get(item) if source == "YouTube" else library.exact_match(artist, title)
    if match:
        return {**match.public(), "provider": source, "store": url}
    return {"ref": identity("song-request", source, item, artist, title), "artist": artist, "title": title,
            "channel": source, "provider": source, "store": url}


def apple_songs(data, library):
    if not isinstance(data, dict) or not isinstance(data.get("results"), list):
        raise SearchUnavailable()
    seen = set()
    for song in data["results"]:
        try:
            key = song["trackId"]
            url = urlsplit(song["trackViewUrl"])
            if (type(key) is not int or key <= 0 or song["kind"] != "song"
                    or url.scheme != "https" or url.netloc != "music.apple.com"):
                continue
            row = result("Apple Music", key, song["artistName"], song["trackName"],
                         "https://music.apple.com/us/song/" + str(key), library)
            label = song_key(row["artist"], row["title"])
            if label not in seen:
                yield row
                seen.add(label)
        except (ValueError, KeyError, TypeError, AttributeError, UnicodeError):
            continue


class Catalogue:
    """A bounded private cache of search results and opaque request references."""

    def __init__(self, library, *, fetch=lookup, clock=time.monotonic):
        self.library = library
        self.fetch = fetch
        self.clock = clock
        self.cache = OrderedDict()
        self.calls = deque()
        self.lock = asyncio.Lock()

    def fresh(self, now):
        for key, (at, _) in list(self.cache.items()):
            if now - at >= 900:
                del self.cache[key]
        while self.calls and self.calls[0] <= now - 60:
            self.calls.popleft()

    def proposal(self, ref):
        self.fresh(self.clock())
        return next((row for _, rows in self.cache.values() for row in rows if row.get("ref") == ref), None)

    async def discover(self, query):
        text = plain(query, 160)
        video = video_id(text)
        if video in self.library.songs:
            song = self.library.songs[video].public()
            return [{**song, "provider": "YouTube", "store": song["url"]}]
        if video == text:
            video = None  # An unknown eleven-character string is an ordinary search.
        if video:
            link = "https://www.youtube.com/watch?v=" + video
            url = "https://www.youtube.com/oembed?" + urlencode({"url": link, "format": "json"})
        else:
            if ADDRESS.search(text):
                raise ValueError("Use a YouTube video link or a song search")
            text = spoken(text, 100)
            if not normalize(text):
                return []
            url = "https://itunes.apple.com/search?" + urlencode(
                {"country": "US", "term": text, "media": "music", "entity": "song", "limit": 35})
        key = identity(url)
        self.fresh(self.clock())
        if key in self.cache:
            return self.cache[key][1]
        if self.lock.locked() or len(self.calls) >= 20:
            raise Busy()
        async with self.lock:
            self.calls.append(self.clock())
            data = await self.fetch(url)
            if video:
                if (not isinstance(data, dict) or data.get("provider_name") != "YouTube"
                        or data.get("type") != "video"):
                    raise SearchUnavailable()
                try:
                    rows = [result("YouTube", video, data["author_name"], data["title"], link, self.library)]
                except (KeyError, ValueError, TypeError) as exc:
                    raise SearchUnavailable() from exc
            else:
                rows = list(apple_songs(data, self.library))[:12]
            self.cache[key] = (self.clock(), rows)
            if len(self.cache) > 160:
                self.cache.popitem(last=False)
            return rows
