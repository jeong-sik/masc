"""The OCaml station finds and orders songs as the Python station does.

The answers of the music services and the lists of songs are made from a seed, in
the shapes that the services use, and many answers are spoiled in some place.
radio-store-driver and addons/radio/search.py must find the same songs in them and
show the same page.
"""

from __future__ import annotations

import asyncio
from collections import Counter
from collections.abc import Callable, Collection
import json
from pathlib import Path
import random
import shutil
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "radio"))

import search  # noqa: E402
import test_radio_store_in_ocaml as records  # noqa: E402
from models import spotify_track_uri  # noqa: E402
from recording_decider import RecordingDecider  # noqa: E402

RECORDING = "masc-radio-recording"
ANSWERS = 120
PAGES = 900
SHORTLISTS = 500
ANSWER_SECONDS = 60.0
ARTISTS = ("아이유", "IU", "Straße", "The Black Skirts", "  BIBI ", "Cafe\u0301")
TITLES = ("Palette", "밤편지", "Love - Hate", "좋은 날", "GROSS", " Blue  Moon ")
ODD_NAMES: tuple[object, ...] = ("", "  ", "a\u200bb", "두\n줄", "가" * 121, "긴" * 181, None, 7, ["IU"])
SOURCES = ("spotify", "apple_music", "youtube", "soundcloud", "vault", "local")
SEPARATORS = (" - ", " – ", " — ", " | ", " ", ": ")

type Json = dict[str, object]


def digits(rng: random.Random, count: int) -> str:
    return str(rng.randint(10 ** (count - 1), 10 ** count - 1))


def letters(rng: random.Random, count: int) -> str:
    return "".join(rng.choices("ABCDEFGHJKabcdefghjk0123456789", k=count))


def spoiled(rng: random.Random, item: Json, odd: dict[str, tuple[object, ...]]) -> Json:
    """The same item. In two of five one field is something else, or missing."""
    if rng.random() < 0.6:
        return item
    key = rng.choice(list(odd))
    if rng.random() < 0.2:
        return {name: value for name, value in item.items() if name != key}
    return {**item, key: rng.choice(odd[key])}


def released(rng: random.Random) -> object:
    return rng.choice(("2017-04-21", "2017-04-21T12:00:00Z", " 2018-12-31", "1899-12-31", "1900", "2100-01-01",
                       "2101-01-01", "199", "", "soon", None, 2017, 1899, 2100, 2101, 2017.5))


def isrc(rng: random.Random) -> object:
    return rng.choice(("KRA381700001", " kr-a38-17-00001 ", "KRA38170000", "KRA3817000011", "", None, 12))


LENGTHS: tuple[object, ...] = (217_000, 217_499, 217_500, 218_500, 217_500.5, 29_400, 30_500, 1_199_500, 1_200_500,
                               9_000_000, 1, 0, -5, True, None, "217000", 1e300)


def apple_song(rng: random.Random) -> Json:
    about = spoiled(rng, {
        "artistName": rng.choice(ARTISTS), "name": rng.choice(TITLES), "durationInMillis": rng.choice(LENGTHS[:5]),
        "albumName": rng.choice(("Palette", " ", "", None, "앨범" * 91, 3)), "releaseDate": released(rng),
        "isrc": isrc(rng),
    }, {"artistName": ODD_NAMES, "name": ODD_NAMES, "durationInMillis": LENGTHS})
    return spoiled(rng, {"id": digits(rng, 10), "type": "songs", "attributes": about},
                   {"id": ("0123", "12a", "", digits(rng, 20), digits(rng, 21), None),
                    "attributes": (None, [], "about")})


def itunes_song(rng: random.Random) -> Json:
    return spoiled(rng, {
        "wrapperType": "track", "trackId": int(digits(rng, 10)), "artistName": rng.choice(ARTISTS),
        "trackName": rng.choice(TITLES), "trackTimeMillis": rng.choice(LENGTHS[:5]),
        "collectionName": rng.choice(("Palette", "", None)), "releaseDate": released(rng),
    }, {"trackId": (0, -4, "1234", None, True), "artistName": ODD_NAMES, "trackName": ODD_NAMES,
        "trackTimeMillis": LENGTHS})


def spotify_song(rng: random.Random) -> Json:
    song = letters(rng, 22)
    artists = [{"name": name} for name in rng.sample(ARTISTS, rng.randint(1, 3))]
    return spoiled(rng, {
        "uri": f"spotify:track:{song}", "name": rng.choice(TITLES), "artists": artists,
        "duration_ms": rng.choice(LENGTHS), "external_ids": {"isrc": isrc(rng)},
        "album": {"name": rng.choice(("Palette", " ", None)), "release_date": released(rng)},
    }, {"uri": (f"https://open.spotify.com/intl-ko/track/{song}?si=1", f"spotify:album:{song}", song, "", None),
        "name": ODD_NAMES, "artists": ([], None, [{"name": " "}], [{"name": 3}, "IU", {"name": "IU"}], [{}]),
        "external_ids": (None, []), "album": (None, "Palette")})


def video_id(rng: random.Random) -> str:
    return letters(rng, 11)


def video(rng: random.Random) -> Json:
    """A video as yt-dlp describes it."""
    artist, title = rng.choice(ARTISTS), rng.choice(TITLES)
    item: Json = {"id": video_id(rng),
                  "title": rng.choice((f"{artist} - {title} [Official Video]", title, f"「{title}」 {artist}")),
                  "channel": rng.choice((f"{artist} - Topic", artist, "1theK")),
                  "duration": rng.choice((44.4, 44.5, 45, 45.5, 217, 899.6, 900.5)),
                  "release_year": rng.choice((None, 2017, 0)), "release_date": rng.choice((None, "20170421", "x"))}
    if rng.random() < 0.4:
        item.update(track=rng.choice((title, " ", None, "a\u200bb")), artist=rng.choice((artist, "", None)),
                    artists=rng.choice(([artist, "Other"], [" "], None)), album=rng.choice(("Palette", None)))
    return spoiled(rng, item, {
        "id": ("short", "", None), "title": ("", None, "가" * 181), "channel": (None, "", "가" * 121),
        "duration": (44, 901, 900.6, 0, -3, None, 1e300)})


def described(rng: random.Random, song: dict[str, object]) -> Json:
    """What YouTube, Spotify and SoundCloud tell everybody of the page of a song (oEmbed)."""
    return spoiled(rng, song, {"title": ("", " ", None, 3, "두\n줄"), "author_name": ("", None, "a\u200bb")})


class Services(search.TrackSearcher):
    """The Python station's search, with an answer in the place of every service."""

    def __init__(self, folder: Path) -> None:
        self.answer: object = None
        self.output = folder / "yt-dlp.answer"
        program = folder / "yt-dlp"
        program.write_text('#!/bin/sh\ncat "$0.answer"\n')
        program.chmod(0o700)
        self.yt_dlp = str(program)
        self._recording_decider = RecordingDecider(RECORDING, greeting_timeout=ANSWER_SECONDS,
                                                   call_timeout=ANSWER_SECONDS)

    def has_apple_credentials(self) -> bool:
        return True

    def _apple_get_json_sync(self, url: str) -> dict | None:
        return self.answer if isinstance(self.answer, dict) else None

    _spotify_get_json_sync = _apple_get_json_sync

    def _spotify_stamp(self) -> tuple[int, ...]:
        return (0,)

    def public(self, _url: str, *, timeout: float = 6.0, no_page: Collection[int] = ()) -> object:
        return self.answer

    async def videos(self, output: str) -> list[dict]:
        self.output.write_text(output)
        found = await self._fetch_youtube_candidates("a song", 20, mixed=True)
        assert found is not None and not found.unread
        return found.rows

    async def video(self, link: str, page: Json, item: Json | None) -> list[dict]:
        self.output.write_text("" if item is None else json.dumps(item) + "\n")
        self.answer = page
        found = await self._look_up_youtube(link, measure=True)
        assert found is not None
        return found.rows

    def soundcloud(self, link: str, page: Json, item: Json | None) -> list[dict]:
        self.output.write_text("" if item is None else json.dumps(item) + "\n")
        self.answer = page
        row = self._verify_soundcloud_oembed_sync(link, measure=True)
        sc_id = f"sc:{search.identity('radio-sc-v1', link)[:32]}"
        return [{"id": sc_id, **row}] if row else []


def shown(row: dict) -> list[object]:
    return [row["id"], row["artist"], row["title"], row["seconds"],
            row.get("channel") or None, row.get("album") or None, row.get("release_year"), row.get("isrc"),
            row.get("raw_title") or None]


async def finds(rng: random.Random, services: Services) -> list[tuple[records.Request, object]]:
    """Answers of the services, and the songs that the Python station finds in them."""
    asked: list[tuple[records.Request, object]] = []

    def some(song: Callable[[random.Random], Json]) -> list[Json]:
        return [song(rng) for _ in range(rng.choice((0, 1, 3, 6)))]

    def ask(request: records.Request, rows: list[dict]) -> None:
        asked.append((request, [shown(row) for row in rows]))

    for _ in range(ANSWERS):
        songs = some(apple_song)
        services.answer = rng.choice(({"results": {"songs": {"data": songs}}},) * 9 + ({"results": {}},))
        ask(["apple search", services.answer],
            services._search_apple_catalog_sync("a song", 6, "KR", exact_storefront=True) or [])
        songs = some(apple_song)
        ask(["apple songs", {"data": songs}],
            [row for item in songs if (row := services._parse_apple_song_item(item, "kr")) is not None])
        services.answer = {"results": some(itunes_song)}
        ask(["itunes", services.answer], [
            {**row, "id": f"apple:{row['apple_song']}"}
            for row in services._discover_itunes_sync("a song", 6, "US") or [] if row["apple_song"]])
        services.answer = {"tracks": {"items": some(spotify_song)}}
        ask(["spotify search", services.answer], services._search_spotify_api_sync("a song", 6, "KR") or [])
        services.answer = spotify_song(rng)
        row = services._verify_spotify_api_sync("spotify:track:any")
        ask(["spotify song", services.answer], [row] if row else [])

        link = f"https://open.spotify.com/track/{letters(rng, 22)}"
        services.answer = described(rng, {"title": rng.choice(TITLES), "html": "<iframe>"})
        row = services._verify_spotify_oembed_sync(spotify_track_uri(link) or "")
        ask(["page", link, services.answer], [row] if row else [])
        account = rng.choice(ARTISTS)
        link = f"https://soundcloud.com/{letters(rng, 5).lower()}/{letters(rng, 7).lower()}"
        sc_page = described(rng, {
            "title": rng.choice((f"Night by {account.strip()}", "Night", f"Night by {account.strip()} ", "by day")),
            "author_name": account,
            "html": rng.choice(("api.soundcloud.com/tracks/1", "url=x%2Ftracks%2F1", "x%2ftracks%2f1", "/playlists/1",
                                None))})
        sc_item = rng.choice((None, video(rng), video(rng)))
        ask(["page", link, sc_page, sc_item], services.soundcloud(link, sc_page, sc_item))

        items = some(video)
        lines = [json.dumps(item) for item in items + rng.sample(items, len(items) // 3)]
        if rng.random() < 0.2:
            lines.insert(rng.randint(0, len(lines)), rng.choice(("", "[]", "ERROR: no video", "{")))
        ask(["videos", "\n".join(lines) + "\n"], await services.videos("\n".join(lines) + "\n"))
        vid = video_id(rng)
        page = described(rng, {"title": rng.choice(TITLES), "author_name": rng.choice(("1theK", "IU - Topic"))})
        item = rng.choice((None, video(rng), video(rng)))
        ask(["video", vid, page, item], await services.video(vid, page, item))
    return asked


def track_id(rng: random.Random, source: str) -> str:
    match source:
        case "youtube":
            return video_id(rng)
        case "spotify":
            return "spotify:track:" + letters(rng, 22)
        case "apple_music":
            return "apple:" + digits(rng, 10)
        case "soundcloud":
            return "sc:" + "".join(rng.choices("0123456789abcdef", k=32))
        case _:
            return f"{source}:" + "".join(rng.choices("0123456789abcdef", k=64))


def catalog(rng: random.Random, most: int) -> tuple[str, list[Json]]:
    """Something that was typed, and songs of which some are just that."""
    artist, title = rng.choice(ARTISTS).strip(), rng.choice(TITLES)
    typed = artist + rng.choice(SEPARATORS) + title
    typed = rng.choice((typed, typed.upper(), typed.casefold(), title, "  " + typed.replace(" ", "  ")))
    sources = rng.sample(SOURCES, rng.randint(1, len(SOURCES)))
    near = rng.random()
    songs: list[Json] = []
    for _ in range(rng.randint(0, most)):
        source = rng.choice(sources)
        named = rng.random() < near
        accounts = ("", f"{artist} - Topic", f"{artist}  - topic", artist.upper(), "1theK", "1theK - Topic")
        channel = rng.choice(accounts) if source == "youtube" else ""
        songs.append({"id": track_id(rng, source), "source": source, "channel": channel,
                      "artist": artist if named else rng.choice(ARTISTS),
                      "title": title if named else rng.choice(TITLES), "recently_played": rng.random() < 0.3})
    return typed, songs


def asked_songs(songs: list[Json], automatic: set[object]) -> list[object]:
    keys = ("id", "artist", "title", "channel", "recently_played")
    return [[*(song[key] for key in keys), song["id"] in automatic] for song in songs]


def orders(rng: random.Random) -> list[tuple[records.Request, object]]:
    """Songs that were found, and the page that the Python station shows of them."""
    asked: list[tuple[records.Request, object]] = []
    for _ in range(PAGES):
        typed, songs = catalog(rng, 30)
        ids = [song["id"] for song in songs]
        automatic = set(rng.sample(ids, len(ids) // 2)) if rng.random() < 0.7 else None
        most = rng.randint(1, 20)
        saved = set(rng.sample(ids, min(len(ids), rng.randint(0, most)))) if rng.random() < 0.5 else set()
        ordered = search._ranked(search._query_label(typed), songs, automatic)
        request: records.Request = ["page of songs", typed, most, sorted(saved), asked_songs(songs, automatic or set())]
        asked.append((request, [song["id"] for song in search._page(ordered, most, saved)]))
    return asked


async def shortlists(rng: random.Random) -> list[tuple[records.Request, object]]:
    """Songs of the catalog, and those of them that the Python station looks at."""
    asked: list[tuple[records.Request, object]] = []
    for _ in range(SHORTLISTS):
        typed, songs = catalog(rng, 70)
        ids = [song["id"] for song in songs]
        automatic = set(rng.sample(ids, len(ids) // 2)) if rng.random() < 0.7 else None
        most = rng.choice((1, 3, 8, 20))
        files = [song["id"] for song in songs if song["source"] in ("vault", "local")]
        there = set(rng.sample(files, rng.randint(0, len(files))))
        looked_at: list[str] = []

        async def available(tid: str, *_: object) -> bool:
            looked_at.append(tid)
            return tid in there

        with mock.patch.object(search, "_audio_available", available):
            kept = await search.TrackSearcher._mixed_catalog(
                SimpleNamespace(music_dir=None), list(songs), search._query_label(typed), min(most * 2, 40), None,
                {song["id"] for song in songs if song["recently_played"]}, automatic)
        request: records.Request = ["shortlist", typed, most, sorted(there), asked_songs(songs, automatic or set())]
        asked.append((request, [[song["id"] for song in kept], looked_at]))
    return asked


async def work(rng: random.Random, folder: Path) -> list[tuple[records.Request, object]]:
    services = Services(folder)
    try:
        with mock.patch.object(search, "_http_get_json_sync", services.public):
            found = await finds(rng, services)
    finally:
        await services._recording_decider.close()
    return [*found, *orders(rng), *await shortlists(rng)]


def rich(request: records.Request, answer: object) -> str:
    """What a pair shows: whether the request found, chose or left out something."""
    return f"{request[0]}: {'some' if answer and answer != [[], []] else 'none'}"


@unittest.skipUnless(shutil.which(records.PROGRAM) and shutil.which(RECORDING), "the OCaml programs are not on PATH")
class FindsInOcaml(unittest.TestCase):
    def test_the_same_answers_give_the_same_songs(self) -> None:
        rng = random.Random(65_200)
        with tempfile.TemporaryDirectory() as folder:
            home = Path(folder)
            asked = asyncio.run(work(rng, home))
            said = records.ask(home / "records", [request for request, _ in asked])
        wrong = [(request, answer, theirs) for (request, answer), theirs in zip(asked, said, strict=True)
                 if theirs != {"ok": answer}]
        self.assertEqual(wrong[:3], [], f"{len(wrong)} answers differ")
        seen = Counter(rich(request, answer) for request, answer in asked)
        kinds = {request[0] for request, _ in asked}
        few = {name: seen[name] for kind in kinds for name in (f"{kind}: some", f"{kind}: none") if seen[name] < 5}
        self.assertEqual(few, {})

    def test_an_answer_without_its_list_does_not_say_that_there_is_nothing(self) -> None:
        """The Python station takes it for an answer without songs, and remembers that."""
        kinds = ("apple search", "apple songs", "itunes", "spotify search")
        asked: list[records.Request] = [[kind, {}] for kind in kinds]
        for part in (None, 3, "songs", {}):
            asked += [["apple search", {"results": {"songs": {"data": part}}}],
                      ["apple search", {"results": {"songs": part}}],
                      ["apple songs", {"data": part}], ["itunes", {"results": part}],
                      ["spotify search", {"tracks": {"items": part}}], ["spotify search", {"tracks": part}]]
        with tempfile.TemporaryDirectory() as folder:
            said = records.ask(Path(folder) / "records", asked)
        self.assertEqual([request for request, answer in zip(asked, said, strict=True) if "refused" not in answer], [])


if __name__ == "__main__":
    unittest.main()
