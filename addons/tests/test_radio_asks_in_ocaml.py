"""The OCaml station asks the music services as the Python station does.

Each folder is one afternoon of a station: people search, open links and listen in
their own Apple Music, while the services answer, refuse a login or say nothing.
radio-store-driver and addons/radio/search.py must send the same requests with the
same logins, remember the same answers equally long, and find the same songs.
"""

from __future__ import annotations

import asyncio
from collections import Counter
from dataclasses import dataclass, field
from itertools import zip_longest
import json
import os
from pathlib import Path
import random
import shutil
import sys
import tempfile
from types import SimpleNamespace
from typing import Self
import unittest
from unittest import mock
from urllib.error import HTTPError, URLError
from urllib.parse import parse_qs, parse_qsl, urlsplit
from urllib.request import Request

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "radio"))

import search  # noqa: E402
import test_radio_catalog_in_ocaml as catalog  # noqa: E402
import test_radio_finds_in_ocaml as finds  # noqa: E402
import test_radio_links_in_ocaml as links  # noqa: E402
import test_radio_store_in_ocaml as records  # noqa: E402
from store import RadioStore  # noqa: E402

FOLDERS = 16
STEPS = 60
ORIGIN = "https://radio.example"
START = 1_700_000_000.0
WAITS = (0.0, 0.0, 0.0, 1.0, 5.0, 29.0, 59.0, 60.0, 61.0, 300.0, 601.0, 900.0, 2_700.0, 3_470.0, 3_500.0, 3_600.0)
LASTING = (3600, 3600, 3600, 5_000, 100, 90.5, 30, 0, -4, True, "3600", None, 1e300)
SIGNED = "eyJhbGciOi.eyJpc3MiOi.c2lnbmF0dXJl"
TOKENS = {"first": SIGNED, "second": SIGNED.replace("c2ln", "ZDJs")}
SPOTIFY = '[spotify]\nclient_id = "{}"\nclient_secret = "s3cret-{}"\n'
MOST_BYTES = 8_192
TOKEN_FILES = (
    SIGNED, f"  {SIGNED}\n\n", "", "\n", SIGNED.rsplit(".", 1)[0], SIGNED + ".c2lnbmF0", SIGNED[:-10],
    f"{SIGNED} {SIGNED}", SIGNED + "\u200b", SIGNED + "=", f"Bearer {SIGNED}",
    SIGNED + "a" * (MOST_BYTES - len(SIGNED)), SIGNED + "a" * (MOST_BYTES - len(SIGNED) + 1))
LOGIN_FILES = (
    SPOTIFY.format("one", "one"), 'spotify = { client_secret = "s3cret", client_id = "one" }', "", "[spotify]\n",
    '[spotify]\nclient_id = "one"\n', '[spotify]\nclient_id = "one"\nclient_secret = 3\n', "spotify = 3\n",
    '[[spotify]]\nclient_id = "one"\nclient_secret = "s3cret"\n', SPOTIFY.format("one:two", "one"),
    SPOTIFY.format("", "one"), SPOTIFY.format("one two", "one"), SPOTIFY.format("one", "one:two"),
    SPOTIFY.format("one", "a\tb"), SPOTIFY.format("a" * 256, "one"), SPOTIFY.format("a" * 257, "one"),
    SPOTIFY.format("one", "one") + 'market = "KR"\n', SPOTIFY.format("one", "one") + "[apple]\n",
    '[spotify]\nclient_id = "one"\ns3cret = "client_secret"\n', '[s3cret]\n',
    '[spotify]\nclient_id = "one"\nclient_secret = "s3cret\n', SPOTIFY.format("one", "one") + "#" * MOST_BYTES)

type Reply = tuple[int, str] | None


@dataclass
class Clock:
    now: float = START

    def time(self) -> float:
        return self.now

    monotonic = time


@dataclass(frozen=True, slots=True)
class Said:
    """What urllib gives for a reply."""

    status: int
    body: str

    def __enter__(self) -> Self:
        return self

    def __exit__(self, *_: object) -> None:
        return None

    def read(self, most: int) -> bytes:
        return self.body.encode()[:most]


@dataclass
class Services:
    """The services of one folder: what they sell, and what they were asked in one step."""

    rng: random.Random
    world: links.World
    given: int = 0
    asked: list[object] = field(default_factory=list)
    replies: list[Reply] = field(default_factory=list)

    def open(self, request: Request, timeout: float) -> Said:
        headers = {name.lower(): value for name, value in [*request.headers.items(), *request.unredirected_hdrs.items()]
                   if name.lower() != "user-agent"}
        body = request.data.decode() if isinstance(request.data, bytes) else None
        self.asked.append(asked(request.full_url, headers, body))
        reply = self.reply(request.full_url)
        self.replies.append(reply)
        match reply:
            case None:
                raise URLError("no reply")
            case status, body if status < 300:
                return Said(status, body)
            case status, _:
                raise HTTPError(request.full_url, status, "refused", mock.Mock(), None)

    def reply(self, url: str) -> Reply:
        kind = self.rng.random()
        if kind < 0.05:
            return None
        if kind < 0.17:
            return self.rng.choice(((204, ""), (302, ""), (401, "{}"), (401, "{}"), (404, "{}"), (429, "{}"),
                                    (500, "sorry"), (206, self.whole(url))))
        if kind < 0.20:
            # Only the OCaml station asks yt-dlp of a video that YouTube describes without a title.
            return 200, self.rng.choice(("<html>", "") if "youtube" in url else ("<html>", "", "[]", "null", "{}"))
        return 200, self.whole(url)

    def whole(self, url: str) -> str:
        parts = urlsplit(url)
        return json.dumps(self.answer(parts.hostname, parts.path, parse_qs(parts.query)))

    def answer(self, host: str | None, path: str, query: dict[str, list[str]]) -> object:
        match host, path.split("/")[1:]:
            case "accounts.spotify.com", _:
                self.given += 1
                token = self.rng.choice((f"token-{self.given}",) * 9 + ("", None))
                return {"access_token": token, "expires_in": self.rng.choice(LASTING)}
            case "api.music.apple.com", [_, _, country, "songs", song]:
                # Now and then Apple Music tells of another song first.
                other = [links.palette("apple:1220001002", 217)] if self.rng.random() < 0.3 else []
                return links.written(("apple", "song", country, song), other + self.linked(f"apple:{song}"))
            case "api.music.apple.com", [_, _, country, "songs"]:
                return self.said("apple", "coded", country.upper(), query["filter[isrc]"][0])
            case "api.music.apple.com", [_, _, country, "search"]:
                return self.said("apple", "named", country.upper(), query["term"][0])
            case "api.spotify.com", [_, "tracks", song]:
                return links.written(("spotify", "song", "", song), self.linked(f"spotify:track:{song}"))
            case "api.spotify.com", _:
                return self.said("spotify", "named", "", query["q"][0])
            case "itunes.apple.com", ["lookup"]:
                return {"results": [itunes(row) for row in self.linked(f"apple:{query['id'][0]}")]}
            case "itunes.apple.com", _:
                found = self.world.found(self.rng, ("apple", "named", query["country"][0], query["term"][0]))
                return {"results": [itunes(row) for row in found]}
            case service, _:
                title = "Palette by IU" if service == "www.youtube.com" or self.rng.random() < 0.5 else ""
                return {"title": title, "author_name": "IU", "html": "api.soundcloud.com/tracks/1"}

    def said(self, *question: str) -> object:
        service, kind, country, what = question
        return self.world.said(self.rng, (service, kind, country, what))

    def linked(self, song: str) -> list[links.Row]:
        """The song of a link, as long as the service still has it."""
        return [links.palette(song, 217, links.CODE)] if self.rng.random() < 0.4 else []


def itunes(row: links.Row) -> links.Json:
    return {"wrapperType": "track", "trackId": int(row.id.removeprefix("apple:")), "artistName": row.artist,
            "trackName": row.title, "trackTimeMillis": row.seconds * 1000}


def asked(url: str, headers: dict[str, str], body: str | None) -> object:
    """A request without the order of its fields and the way it writes them."""
    parts = urlsplit(url)
    return [f"{parts.scheme}://{parts.netloc}{parts.path}", sorted(map(list, parse_qsl(parts.query))),
            {name.lower(): value for name, value in headers.items()}, body]


class Station(search.TrackSearcher):
    """The Python station's search."""

    def __init__(self, folder: Path, store: RadioStore, clock: Clock) -> None:
        program = folder / "yt-dlp"
        program.write_text('#!/bin/sh\nfor part; do printf "%s\\n" "$part"; done > "$0.asked"\ncat "$0.answer"\n')
        program.chmod(0o700)
        self.program, self.clock = program, clock
        decider = search.RecordingDecider(
            finds.RECORDING, greeting_timeout=finds.ANSWER_SECONDS, call_timeout=finds.ANSWER_SECONDS)
        super().__init__(store, yt_dlp=str(program), allow_live_network=True, apple_origin=ORIGIN,
                         recording_decider=decider)

    def answers(self, videos: str | None) -> None:
        """Without the file yt-dlp fails."""
        self.program.with_suffix(".answer").unlink(missing_ok=True)
        self.program.with_suffix(".asked").unlink(missing_ok=True)
        if videos is not None:
            self.program.with_suffix(".answer").write_text(videos)

    def asked(self) -> list[object]:
        file = self.program.with_suffix(".asked")
        return [["yt-dlp", *file.read_text().splitlines()]] if file.exists() else []

    def _spotify_access_token_sync(self) -> str | None:
        """The Python station does not wait after a refusal while it still has a token that is over."""
        if self._spotify_token is not None and self.clock.now >= self._spotify_token[1]:
            self._spotify_token = None
        return super()._spotify_access_token_sync()


@dataclass(frozen=True, slots=True)
class Step:
    """One question at an instant, with the files that the logins are in then."""

    at: float
    apple: Path
    spotify: Path
    question: list[object]
    videos: str | None


async def for_catalog(station: Station, service: str, kind: str, country: str, what: str) -> list[dict] | None:
    """The songs of a service. None if it did not answer."""
    match service, kind:
        case "apple_music", "named":
            return station._search_apple_catalog_sync(what, 5, country)
        case "apple_music", _:
            return station._lookup_apple_by_isrc_checked_sync(what, country, exact_storefront=True)
        case "spotify", "named":
            return station._search_spotify_api_sync(what, 5, country)
        case "spotify", "coded":
            return station._lookup_spotify_by_isrc_sync(what, country)
        case "spotify", _:
            song = station._verify_spotify_api_sync(what)
            return None if song is None else [song] if song else []
        case _:
            videos = await station._fetch_youtube_candidates(what, 5, mixed=True)
            return None if videos is None else videos.rows


@dataclass(frozen=True, slots=True)
class Found:
    """What the Python station finds: the song IDs, and whether the service answered."""

    songs: list[str]
    # Whether the service answered. None where the two stations do not mean the same by that.
    answered: bool | None = None


async def said_by_python(station: Station, songs: dict[str, dict], step: Step) -> Found:
    match step.question:
        case ["named", str() as service, str() as country, int() as most, str() as name]:
            gaps = search.Gaps()
            found = await station.search(name, source=service, limit=most, country=country, gaps=gaps)
            return Found([song["id"] for song in found], not gaps.unanswered)
        case ["for the catalog", *question]:
            found = await for_catalog(station, *map(str, question))
            return Found([song["id"] for song in found or []], found is not None)
        case ["linked", str() as country, str() as link]:
            gaps = search.Gaps()
            found = await station.search(link, country=country, gaps=gaps)
            return Found([song["id"] for song in found], not gaps.unanswered)
        case ["on apple", str() as country, list() as without, str() as song]:
            left_out = str(without[0]).removeprefix("apple:") if without else None
            found = await station.resolve_apple_song_for_storefront_async(
                songs[song], country=country, exclude_song_id=left_out)
            return Found([f"apple:{found['apple_song']}"] if found else [])
        case question:
            raise AssertionError(question)


async def afternoon(folder: Path, services: Services, songs: list[records.Request],
                    steps: list[Step]) -> list[tuple[Found, list[object], list[Reply]]]:
    """What the Python station finds, asks and hears in each step."""
    store, clock = RadioStore(folder / "python"), Clock()
    for request in songs:
        catalog.answer(store, request)
    station = Station(folder, store, clock)
    # A search may write another name into the catalog. The OCaml station here keeps the first one.
    known = {song["id"]: song for song in store.list_tracks(limit=1000)}
    done: list[tuple[Found, list[object], list[Reply]]] = []
    try:
        with (mock.patch.object(search, "time", clock),
              # Songs that the catalog has already would keep a search from asking a service.
              mock.patch.object(store, "catalogue_rows", autospec=True, return_value=[]),
              mock.patch.object(search, "_NO_REDIRECT_OPENER", SimpleNamespace(open=services.open)),
              # At ten minutes sharp only the Python station remembers an answer.
              mock.patch.object(search, "YOUTUBE_CACHE_TTL", 599.999)):
            for step in steps:
                clock.now, station.apple_token_file, station.spotify_toml = step.at, step.apple, step.spotify
                station.answers(step.videos)
                services.asked, services.replies = [], []
                found = await said_by_python(station, known, step)
                done.append((found, services.asked + station.asked(), services.replies))
    finally:
        decider = station._recording_decider
        if decider is not None:
            await decider.close()
        store.close()
    return done


def said_by_ocaml(folder: Path, songs: list[records.Request], steps: list[Step],
                  replies: list[list[Reply]]) -> list[tuple[list[str], str | None, list[object]]]:
    """What the OCaml station finds, why a service did not answer, and what it asks."""
    written = [[step.at, str(step.apple), str(step.spotify), step.question,
                [None if reply is None else list(reply) for reply in heard], step.videos]
               for step, heard in zip(steps, replies, strict=True)]
    *_, said = records.ask(folder / "ocaml", [*songs, ["ask services", written]])
    answers = said["ok"]
    assert isinstance(answers, list)
    return [(found, silent, [request if request[0] == "yt-dlp" else asked(*request) for request in requests])
            for found, silent, requests in answers]


def comparable(step: Step, found: list[str]) -> list[str]:
    match step.question:
        case ["named", _, _, int() as most, _]:
            # A search shows no more songs than were wanted.
            return found[:most]
        case _:
            return found


def private(folder: Path, name: str, text: str, mode: int = 0o600) -> Path:
    file = folder / name
    file.write_text(text)
    file.chmod(mode)
    return file


class Told(Services):
    """Services that reply what is written, one after another."""

    def __init__(self, rng: random.Random, world: links.World, *, told: list[Reply]) -> None:
        super().__init__(rng, world)
        self.told = told

    def reply(self, url: str) -> Reply:
        return self.told.pop(0)


@dataclass(frozen=True, slots=True)
class Moment:
    """A question so many seconds after the one before, and the replies to what is asked for it."""

    after: float
    question: list[object]
    replies: tuple[Reply, ...]
    login: int = 0
    # Whether there are songs, and whether everybody who was asked answered, where that is what matters.
    known: tuple[bool, bool] | None = None


def token(seconds: object, name: str = "token") -> Reply:
    return 200, json.dumps({"access_token": name, "expires_in": seconds})


def on_spotify(name: str) -> list[object]:
    return ["named", "spotify", "KR", 5, name]


def on_apple(country: str, most: int) -> list[object]:
    return ["named", "apple_music", country, most, "a"]


HERE: list[object] = ["on apple", "KR", [], links.VIDEO]
NOTHING, REFUSED = (200, "{}"), (401, "{}")
# Apple Music leaves out its songs when it finds none. "{}" is no answer from it.
NOT_SOLD = 200, '{"results": {}}'
PALETTE = links.palette(links.ON_APPLE, 217, links.CODE)
SOLD = 200, json.dumps(links.written(("apple", "named", "KR", ""), [PALETTE]))
ITUNES_SOLD, ITUNES_NOTHING = (200, json.dumps({"results": [itunes(PALETTE)]})), (200, '{"results": []}')
FOUND = 200, json.dumps(links.written(("spotify", "named", "", ""), [links.palette(links.ON_SPOTIFY, 217)]))
# How long something is remembered, to the second.
SCENES = {
    "a login that was turned away waits a minute": (
        Moment(0, on_spotify("a"), (REFUSED,)), Moment(59, on_spotify("b"), ()),
        Moment(1, on_spotify("c"), (token(3600), NOTHING))),
    "another login does not wait": (
        Moment(0, on_spotify("a"), (REFUSED,)), Moment(1, on_spotify("b"), (token(3600), NOTHING), login=1),
        Moment(1, on_spotify("c"), (token(3600), NOTHING))),
    "a token is given up half a minute before its end": (
        Moment(0, on_spotify("a"), (token(100), NOTHING)), Moment(69, on_spotify("b"), (NOTHING,)),
        Moment(1, on_spotify("c"), (token(100), NOTHING))),
    "a token is used for a minute, however short it lasts": (
        Moment(0, on_spotify("a"), (token(10), NOTHING)), Moment(59, on_spotify("b"), (NOTHING,)),
        Moment(1, on_spotify("c"), (token(10), NOTHING))),
    "a token is never used for a whole hour": (
        Moment(0, on_spotify("a"), (token(9_000), NOTHING)), Moment(3_499, on_spotify("b"), (NOTHING,)),
        Moment(1, on_spotify("c"), (token(9_000), NOTHING))),
    "a token that was refused is not used again": (
        Moment(0, on_spotify("a"), (token(3600), REFUSED)), Moment(0, on_spotify("b"), (token(3600, "new"), NOTHING))),
    "songs that were found are remembered for ten minutes": (
        Moment(0, on_spotify("a"), (token(3600), FOUND)), Moment(599, on_spotify(" A "), ()),
        Moment(1, on_spotify("a"), (FOUND,))),
    "each service, country and number of songs is remembered by itself": (
        Moment(0, on_apple("KR", 5), (SOLD,)), Moment(0, on_apple("US", 5), (SOLD,)),
        Moment(0, on_apple("KR", 3), (SOLD,)), Moment(0, on_spotify("a"), (token(3600), FOUND)),
        Moment(0, on_apple("KR", 5), ())),
    "a shop that is silent may have the song that was meant": (
        Moment(0, on_apple("KR", 5), (None, SOLD), known=(True, False)),
        Moment(0, on_apple("KR", 5), (SOLD,), known=(True, True)), Moment(0, on_apple("KR", 5), (), known=(True, True)),
        Moment(0, on_apple("KR", 4), (None, NOT_SOLD, ITUNES_NOTHING), known=(False, False)),
        Moment(0, on_apple("KR", 3), (None, None, ITUNES_SOLD), known=(True, False)),
        Moment(0, on_apple("KR", 2), (NOT_SOLD, NOT_SOLD), known=(False, True))),
    "a song that a shop does not have is looked for again after 15 minutes": (
        Moment(0, HERE, (NOT_SOLD, NOT_SOLD)), Moment(899, HERE, ()),
        Moment(1, HERE, (NOT_SOLD, NOT_SOLD))),
    "a song that a shop has is looked for again after an hour": (
        Moment(0, HERE, (SOLD,)), Moment(3_599, HERE, ()), Moment(1, HERE, (SOLD,))),
}


def step(rng: random.Random, world: links.World, names: list[str], songs: list[str]) -> list[object]:
    country = rng.choice(links.COUNTRIES)
    match rng.randint(0, 11):
        case 10 | 11:
            service, kind = rng.choice((("apple_music", "named"), ("apple_music", "coded"), ("spotify", "named"),
                                        ("spotify", "coded"), ("spotify", "song"), ("youtube", "named")))
            what = {"named": rng.choice(names), "coded": rng.choice(links.CODES),
                    "song": f"spotify:track:{finds.letters(rng, 22)}"}[kind]
            return ["for the catalog", service, kind, country, what]
        case 0 | 1 | 2 | 3:
            service = rng.choice(("apple_music", "spotify", "spotify", "youtube"))
            return ["named", service, country, rng.choice((1, 5, 5, 5, 5, 12)), rng.choice(names)]
        case 4 | 5 | 6:
            link = rng.choice((
                f"https://music.apple.com/kr/song/{finds.digits(rng, 10)}",
                f"https://open.spotify.com/track/{finds.letters(rng, 22)}",
                f"https://soundcloud.com/{finds.letters(rng, 5).lower()}/{finds.letters(rng, 7).lower()}",
                f"https://www.youtube.com/watch?v={finds.video_id(rng)}"))
            return ["linked", country, link]
        case _:
            sold = [row.id for row in world.sold["apple"]]
            without = [rng.choice(sold)] if sold and rng.random() < 0.3 else []
            return ["on apple", country, without, rng.choice(songs)]


@unittest.skipUnless(shutil.which(records.PROGRAM) and shutil.which(finds.RECORDING), "a program is not on PATH")
class AsksInOcaml(unittest.TestCase):
    def setUp(self) -> None:
        home = tempfile.TemporaryDirectory()
        self.addCleanup(home.cleanup)
        self.home = Path(home.name).resolve()

    def folder(self, name: str) -> Path:
        folder = self.home / name
        folder.mkdir()
        return folder

    def test_the_same_afternoon_asks_the_same(self) -> None:
        done: Counter[str] = Counter()
        for number in range(FOLDERS):
            rng = random.Random(65_400 + number)
            folder = self.folder(f"{number}")
            sold = {service: links.rows(rng, service) for service in ("apple", "spotify", "youtube")}
            world = links.World(f"{number}", sold)
            songs = [request for request in links.first_songs(rng, world) if request[1]["source"] != "spotify"]
            songs = songs or [links.a_video()]
            ids = [request[1]["track"] for request in rng.sample(songs, min(len(songs), 3))]
            apple = [private(folder, name, token + "\n") for name, token in TOKENS.items()]
            apple = rng.choice((apple, apple, [apple[0], folder / "none"], [folder / "none"]))
            spotify = [private(folder, f"{name}.toml", SPOTIFY.format(name, name)) for name in TOKENS]
            spotify = rng.choice((spotify, spotify[:1], spotify[:1], [folder / "none"]))
            names = [f"{artist} {title} {word}" for artist, title, _ in rng.sample(links.SONGS, 2)
                     for word in ("one", "two & 셋")]
            at, steps = START, []
            for _ in range(STEPS):
                at += rng.choice(WAITS)
                lately = [one.question for one in steps[-4:] if one.question[0] != "linked"]
                again = lately and rng.random() < 0.3
                question = rng.choice(lately) if again else step(rng, world, names, ids)
                videos = rng.sample(sold["youtube"], min(3, len(sold["youtube"])))
                watched = links.written(("youtube", "named", "", ""), videos)
                assert isinstance(watched, str)
                steps.append(Step(at, rng.choice(apple), rng.choice(spotify), question,
                                  watched if rng.random() < 0.85 else None))
            expected = asyncio.run(afternoon(folder, Services(rng, world), songs, steps))
            said = said_by_ocaml(folder, songs, steps, [replies for _, _, replies in expected])
            for place, (one, wanted, theirs) in enumerate(zip(steps, expected, said, strict=True)):
                (found, requests, _), (answer, silent, sent) = wanted, theirs
                with self.subTest(folder=number, step=place, question=one.question):
                    self.assertEqual(sent, requests)
                    self.assertEqual(comparable(one, answer), found.songs)
                    # Only the OCaml station says of a service that it has no login for it.
                    if found.answered is not None and not str(silent).startswith("the station has no login"):
                        self.assertEqual(silent is None, found.answered)
                kind, known = str(one.question[0]), silent is None
                done[f"{kind}: {'found' if found.songs else 'nothing' if known else 'no answer'}"] += 1
                done[f"{kind}: {'asked' if requests else 'remembered' if known else 'not asked'}"] += 1
        self.assertGreater(min(done.values()), 8, done)
        self.assertEqual(len(done), 21, done)

    def test_what_an_afternoon_seldom_has(self) -> None:
        for number, (name, moments) in enumerate(SCENES.items()):
            folder = self.folder(f"scene-{number}")
            apple = private(folder, "apple", SIGNED)
            spotify = [private(folder, f"{name}.toml", SPOTIFY.format(name, name)) for name in TOKENS]
            at, steps = START, []
            for moment in moments:
                at += moment.after
                steps.append(Step(at, apple, spotify[moment.login], moment.question, None))
            told = [reply for moment in moments for reply in moment.replies]
            expected = asyncio.run(afternoon(folder, Told(random.Random(0), links.Told({}), told=told),
                                             [links.a_video()], steps))
            said = said_by_ocaml(folder, [links.a_video()], steps, [replies for _, _, replies in expected])
            for moment, (found, requests, replies), (songs, silent, sent) in zip(moments, expected, said, strict=True):
                with self.subTest(name, moment=moment):
                    self.assertEqual(replies, list(moment.replies))
                    self.assertEqual(sent, requests)
                    if moment.known is not None:
                        self.assertEqual((bool(found.songs), found.answered), moment.known)
                        self.assertEqual((bool(songs), silent is None), moment.known)

    def test_only_a_private_file_with_one_login_counts(self) -> None:
        folder = self.folder("logins")
        apple = [private(folder, f"apple-{number}", text) for number, text in enumerate(TOKEN_FILES)]
        spotify = [private(folder, f"spotify-{number}", text) for number, text in enumerate(LOGIN_FILES)]
        for name, text, files in (("apple", SIGNED, apple), ("spotify", LOGIN_FILES[0], spotify)):
            files += [private(folder, f"{name}-{mode:o}", text, mode) for mode in (0o640, 0o604, 0o400)]
            os.link(private(folder, f"{name}-one", text), folder / f"{name}-two")
            (folder / f"{name}-link").symlink_to(files[0])
            files += [folder / f"{name}-{kind}" for kind in ("two", "link", "missing")] + [folder]
        store = RadioStore(folder / "python")
        self.addCleanup(store.close)
        station = search.TrackSearcher(store, apple_origin=ORIGIN, recording_decider=mock.Mock())
        pairs = list(zip_longest(apple, spotify, fillvalue=folder / "missing"))
        said = records.ask(folder / "ocaml", [["logins", str(one), str(other)] for one, other in pairs])
        usable: Counter[str] = Counter()
        with self.assertLogs(search.LOG):
            for (station.apple_token_file, station.spotify_toml), theirs in zip(pairs, said, strict=True):
                files = station.apple_token_file.name, station.spotify_toml.name
                answers = theirs["ok"]
                assert isinstance(answers, list)
                token, login = station._apple_access_token_sync(), station._load_spotify_credentials()
                for file, wanted, answer in zip(files, (token and [token, ORIGIN], login and list(login)), answers):
                    with self.subTest(file=file):
                        refused = isinstance(answer, dict)
                        self.assertEqual(None if refused else answer, wanted)
                        self.assertNotRegex(str(answer.get("refused")) if refused else "", "s3cret|eyJ")
                    usable[f"{file.split('-')[0]}: {'login' if wanted else 'refused' if refused else 'no file'}"] += 1
        self.assertGreater(usable["apple: login"], 2, usable)
        self.assertGreater(usable["spotify: login"], 2, usable)


if __name__ == "__main__":
    unittest.main()
