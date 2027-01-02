"""The OCaml station finds songs as the Python station does.

Each folder is a catalog in the small music world of test_radio_links_in_ocaml.py,
where songs rest, files are missing and the services do not always answer. People
search it for a while. radio-store-driver and addons/radio must ask the services
the same, show the same songs in the same order, and leave the same rows.
"""

from __future__ import annotations

import asyncio
from collections import Counter
from collections.abc import AsyncIterator, Iterator
from contextlib import asynccontextmanager, contextmanager
from dataclasses import dataclass, field, replace
import json
from pathlib import Path
import random
import shutil
import sys
import tempfile
import threading
from types import SimpleNamespace
from typing import cast
import unittest
from unittest import mock
from urllib.request import Request

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "radio"))

from air import AirEngine  # noqa: E402
from hub import BroadcastHub  # noqa: E402
import search  # noqa: E402
import song_choices  # noqa: E402
import song_search  # noqa: E402
import test_radio_asks_in_ocaml as asks  # noqa: E402
import test_radio_catalog_in_ocaml as catalog  # noqa: E402
import test_radio_finds_in_ocaml as finds  # noqa: E402
import test_radio_links_in_ocaml as links  # noqa: E402
import test_radio_station_in_ocaml as stations  # noqa: E402
import test_radio_store_in_ocaml as records  # noqa: E402
from models import (  # noqa: E402
    APPLE_SONG_RE, TrackSource, apple_song_id, identity, normalize_text, soundcloud_track_url, spotify_track_uri, video_id,
)
from store import RadioStore  # noqa: E402

FOLDERS = 24
STEPS = 14
# Longer than a login or an answer is remembered, which test_radio_asks_in_ocaml.py compares.
START, PAUSE = 4_000.0, 4_000.0
BY = "keeper-a"
# No listener is shown more songs.
MOST_OFFERS = 12
PIN = "1d" * 32
SOURCES = ("all",) * 8 + ("catalog", "spotify", "apple_music", "youtube", "youtube", "soundcloud", "local")
SOUNDCLOUD = "https://soundcloud.com/user-a/{}"
NOBODY = "https://soundcloud.com/user-a/nobody"


class Services(asks.Services):
    """Services that are asked at the same time. The same request has the same reply."""

    def __init__(self, seed: str, world: links.World) -> None:
        super().__init__(random.Random(seed), world)
        self.seed, self.lock = seed, threading.Lock()
        self.told: dict[str, tuple[object, asks.Reply]] = {}

    def open(self, request: Request, timeout: float) -> asks.Said:
        with self.lock:
            return super().open(request, timeout)

    def reply(self, url: str) -> asks.Reply:
        address = where(url)
        name = json.dumps(address)
        if name not in self.told:
            self.rng = random.Random(f"{self.seed} {name}")
            self.told[name] = address, super().reply(url)
        return self.told[name][1]

    def replies_told(self) -> list[object]:
        return [[address, None if reply is None else list(reply)] for address, reply in self.told.values()]


def where(url: str) -> object:
    place, fields, _, _ = json.loads(json.dumps(asks.asked(url, {}, None)))
    return [place, fields]


@dataclass(frozen=True, slots=True)
class State:
    """The station at an instant."""

    settings: Path
    automatic_first: bool
    # Songs that may not be played again yet.
    resting: list[str]
    files: list[list[str | None]]

    def ready(self, track: dict, pin: str | None) -> bool:
        return [track["id"], track["local_path"], pin] in self.files

    def written(self) -> list[object]:
        return [str(self.settings), self.automatic_first, self.resting, self.files]


@dataclass(frozen=True, slots=True)
class Step:
    """A search at an instant."""

    at: float
    text: str
    source: str
    most: int
    country: str
    logins: tuple[Path, Path]
    state: State
    videos: str | None
    seed: str


@dataclass(frozen=True, slots=True)
class Page:
    songs: list[str]
    unanswered: list[str]
    unregistered: list[list[object]]
    asked: list[object]


def at_the_same_time(requests: list[object]) -> list[object]:
    """Requests in an order of their own, without the logins that test_radio_asks_in_ocaml.py compares."""
    places = [one if one[0] == "yt-dlp" else one[:2] for one in cast(list[list[object]], requests)]
    return sorted(json.loads(json.dumps(places)), key=json.dumps)


class Host:
    """What a search and its choices need of the air engine."""

    def __init__(self, searcher: asks.Station, state: State) -> None:
        self.store, self.state = searcher.store, state
        self.clock, self.scripts = lambda: START, self
        self.config = SimpleNamespace(
            recording_access=catalog.access(str(state.settings), True),
            station=SimpleNamespace(limits_song_repeats=True, prefer_auto_sources=state.automatic_first))

    def reserved_tracks(self, _channel: str, _now: float, *, previews: object) -> set[str]:
        return set(self.state.resting)

    async def is_there(self, name: str, path: str | None, pin: str | None, *_: object) -> bool:
        return [name, path, pin] in self.state.files


async def found_by_python(station: asks.Station, step: Step, services: Services) -> Page:
    host, gaps = Host(station, step.state), search.Gaps()
    with mock.patch.object(search, "_audio_available", host.is_there):
        found = await song_search._find_tracks(
            cast(AirEngine, host), station, cast(BroadcastHub, SimpleNamespace(vault=None)),
            BY, "main", step.country, step.text, step.source, step.most,
            search.AutomaticFiles(None, lambda: None), gaps)
    return Page([song["id"] for song in found], sorted(map(str, gaps.unanswered)),
                [[str(song.source), song.artist, song.title, song.url, song.seconds] for song in gaps.unregistered],
                at_the_same_time(services.asked + station.asked()))


def for_a_listener(said: dict[str, object]) -> list[object]:
    match said:
        case {"ok": [list() as offers, list() as unanswered, list() as asked]}:
            return [offers, sorted(set(unanswered)), at_the_same_time(asked)]
        case _:
            raise AssertionError(said)


def said_by_ocaml(said: dict[str, object]) -> Page:
    match said:
        case {"ok": [[[list() as songs, list() as unanswered, list() as unregistered]], list() as asked]}:
            return Page(songs, sorted(set(unanswered)), unregistered, at_the_same_time(asked))
        case _:
            raise AssertionError(said)


# -- A catalog, and what people look for in it. --


def add(track: str, source: str, artist: str, title: str, seconds: int, path: str | None = None) -> records.Request:
    return ["add song", {"track": track, "source": source, "artist": artist, "title": title, "seconds": seconds,
                         "channel": None, "tags": [], "isrc": None, "album": None, "release_year": None,
                         "local_path": path}, None, 1.0]


def first_songs(rng: random.Random, world: links.World) -> list[records.Request]:
    """Songs of every service and of the station itself, the newest last."""
    found = links.first_songs(rng, world)
    for name in catalog.LOCAL:
        artist, title, seconds = rng.choice(links.SONGS)
        found.append(add(name, "local", artist, title, seconds, f"{title}.mp3"))
    artist, title, seconds = rng.choice(links.SONGS)
    found.append(add(SOUNDCLOUD.format(finds.letters(rng, 5).lower()), "soundcloud", artist, title, seconds))
    rng.shuffle(found)
    return [[kind, song, by, float(at)] for at, (kind, song, by, _) in enumerate(found, 1)]


def name_of(track: str) -> str:
    """The id of a song in the catalog. A song on SoundCloud is added by its page."""
    return f"sc:{identity('radio-sc-v1', track)[:32]}" if track.startswith("https://") else track


def linked(rng: random.Random, names: list[str]) -> list[records.Request]:
    """Songs that the station took for the same recording, and one that is queued."""
    one, other, queued = rng.sample(names, 3), rng.sample(names, 3), rng.choice(names)
    return [["link", ["track", one[0]], one, 100.0], ["link", ["isrc", links.CODE], other, 100.0],
            ["run", "INSERT INTO segments(id, channel, kind, status, duration, created_at, track_id) "
                    f"VALUES ('queued', 'main', 'song', 'queued', 1.0, 1.0, '{queued}')"]]


def settings(rng: random.Random, file: Path, names: list[str]) -> Path:
    """What the station declares to be the same recording, and which videos no page can show."""
    mixed, videos = rng.sample(names, len(names)), [name for name in names if ":" not in name]
    groups: list[object] = []
    for _ in range(rng.randint(0, 2)):
        tracks = [mixed.pop() for _ in range(min(len(mixed), 3))]
        pins = {name: PIN for name in tracks if name in catalog.LOCAL}
        if len(tracks) > 1:
            groups.append({"tracks": tracks, **({"local_sha256": pins} if pins else {})})
    return asks.private(file.parent, file.name, stations.document(
        {"station": {"unavailable_youtube_embeds": rng.sample(videos, len(videos) // 3)}, "recordings": groups}))


def state(rng: random.Random, files: list[Path], songs: list[dict], sold: list[str]) -> State:
    there: list[list[str | None]] = []
    for song in songs:
        # A file is gone, or it is another one than the settings mean.
        kind = rng.choice(("gone", "another", "there", "there"))
        if song["local_path"] and kind != "gone":
            there.append([song["track"], song["local_path"], None])
        if song["local_path"] and kind == "there":
            there.append([song["track"], song["local_path"], PIN])
    known = [song["track"] for song in songs]
    resting = [name for name in dict.fromkeys(known + sold) if rng.random() < 0.3] if rng.random() < 0.7 else []
    return State(rng.choice(files), rng.random() < 0.6, resting, there)


def text(rng: random.Random, world: links.World, names: list[str]) -> str:
    artist, title, _ = rng.choice(links.SONGS)
    kind = rng.random()
    if kind < 0.35:
        return rng.choice(("{} - {}", "{} {}", "{} — {}", " {}  {} ")).format(artist, title)
    if kind < 0.7:
        return rng.choice((title, artist, f"{title} {artist}", links.ALIASES.get(artist, title), f"{title} live"))
    if kind < 0.85:
        known = [name for name in names if not name.startswith("sc:")]
        return rng.choice((*names, *(way for name in known for way in catalog.ways(name))))
    sold = [row.id for rows in world.sold.values() for row in rows]
    return rng.choice((NOBODY, finds.video_id(rng), "!!!", "", *(rng.choice(catalog.ways(name)) for name in sold)))


def searches(rng: random.Random, folder: Path, seed: str, world: links.World, songs: list[records.Request],
             names: list[str]) -> list[Step]:
    files = [settings(rng, folder / f"{number}.toml", names) for number in range(3)]
    apple = asks.private(folder, "apple", asks.SIGNED)
    spotify = asks.private(folder, "spotify.toml", asks.SPOTIFY.format("one", "one"))
    details = [cast(dict, song[1]) | {"track": name} for song, name in zip(songs, names, strict=True)]
    sold = [row.id for rows in world.sold.values() for row in rows]
    steps: list[Step] = []
    for number in range(STEPS):
        logins = rng.choice((apple, apple, folder / "none")), rng.choice((spotify, spotify, folder / "none"))
        most, uploads = rng.choice((1, 2, 3, 5, 8, 20)), world.sold["youtube"]
        # No more videos than yt-dlp is asked for.
        shown = rng.sample(uploads, min(len(uploads), max(4, min(2 * most, 12))))
        videos = links.written(("youtube", "named", "", ""), shown)
        steps.append(Step(START + PAUSE * number, text(rng, world, names), rng.choice(SOURCES),
                          most, rng.choice(links.COUNTRIES), logins,
                          state(rng, files, details, sold), cast(str, videos) if rng.random() < 0.85 else None,
                          f"{seed} {number}"))
    return steps


def linked_choices(host: Host, songs: list[str]) -> list[object]:
    """What the station makes of these songs, without how often they were played."""
    rows = host.store.tracks_by_id(songs)
    tracks = [{**rows[name], "recently_played": name in host.state.resting} for name in songs if name in rows]
    files = cast(search.AutomaticFiles, SimpleNamespace(ready=host.state.ready))
    with mock.patch.object(song_choices.airplay, "selections", lambda *_: dict.fromkeys(rows)):
        choices = song_choices.unified_song_choices(cast(AirEngine, host), tracks, files, "main")
    return [{"id": one["id"], "rests": one["recently_played"], "recordings": one["recordings"], "isrc": one["isrc"],
             "album": one["album"] or None, "year": one.get("release_year"), "automatic": one["auto_sources"]}
            for one in choices]


async def offered_by_python(station: asks.Station, step: Step, services: Services) -> list[object]:
    """Each step has a fresh set of replies. Use only the catalog and individual service readers."""
    text, most = step.text.strip(), min(step.most, MOST_OFFERS)
    missed: set[TrackSource] = set()
    video, spotify, cloud = video_id(text), spotify_track_uri(text), soundcloud_track_url(text)
    prefix, _, number = text.partition(":")
    apple = number if prefix == "apple" and APPLE_SONG_RE.fullmatch(number) else apple_song_id(text)
    direct = video or spotify or (f"apple:{apple}" if apple else None) or (name_of(cloud) if cloud else None)
    found = []
    if direct:
        row = station.store.get_track(direct)
        if row is None:
            if video:
                result = await station._look_up_youtube(video, measure=False)
                if result is not None and not result.unread:
                    row = next(iter(result.rows), {})
                    if row:
                        row = {**row, "url": f"https://www.youtube.com/watch?v={video}"}
            elif spotify:
                row = station._verify_spotify_oembed_sync(spotify)
            elif apple:
                row = station._verify_apple_lookup_sync(apple, step.country)
            elif cloud:
                row = station._verify_soundcloud_oembed_sync(cloud, measure=False)
            if row is None:
                missed.add(catalog.source_of(direct))
        if row:
            found.append({"id": direct, **row})

    # A bare video ID can also be ordinary words. A URL only names its own song.
    if text and (not direct or (text == video and not found)):
        names: dict[str, dict] = {}

        def add_names(rows: list[dict]) -> None:
            for song in rows:
                names.setdefault(normalize_text(song["artist"] + " " + song["title"]), song)

        rows = station.store.catalogue_rows()
        add_names((await asyncio.to_thread(station.store.rank_tracks, text, rows))[:most])
        if len(names) < most:
            add_names(station._discover_itunes_sync(text, most, step.country, missed))
        found = list(names.values())[:most]

    offers = []
    for song in found:
        aid = song.get("apple_song")
        address = f"https://music.apple.com/us/song/{aid}" if aid else song["url"]
        offers.append([song["id"] or f"apple:{aid}", song["artist"], song["title"], song["seconds"],
                       song.get("channel") or "", address])
    return [offers, sorted(map(str, missed)), at_the_same_time(services.asked + station.asked())]


@dataclass
class Work:
    """What the Python station did in a folder, and the same requests for the OCaml station."""

    requests: list[records.Request]
    pages: list[Page] = field(default_factory=list)
    choices: list[object] = field(default_factory=list)
    offers: list[object] = field(default_factory=list)


async def by_python(folder: Path, world: links.World, songs: list[records.Request], names: list[str],
                    steps: list[Step], rng: random.Random) -> Work:
    done = Work(list(songs))
    async with open_station(folder, songs) as (station, clock):
        for step in steps:
            clock.now, station.spotify_toml = step.at, step.logins[1]
            services, logins = station_services(station, step, world), list(map(str, step.logins))
            with asking(services, clock):
                done.pages.append(await found_by_python(station, step, services))
            shown = rng.sample(names, min(len(names), 8)) + done.pages[-1].songs
            done.choices.append(linked_choices(Host(station, step.state), list(dict.fromkeys(shown))))
            done.requests += [
                ["find songs", logins, step.country, [step.state.written()] * 2, step.at, step.source, step.most,
                 [step.text], services.replies_told(), step.videos],
                ["choices", step.state.written(), list(dict.fromkeys(shown))]]
            # Both listeners use Spotify's public page.
            station.spotify_toml, services = None, station_services(station, step, world)
            with asking(services, clock):
                done.offers.append(await offered_by_python(station, step, services))
            done.requests.append(["for a listener", [logins[0], str(folder / "none")], step.country, step.at,
                                  min(step.most, MOST_OFFERS), step.text, services.replies_told()])
    return done


def station_services(station: asks.Station, step: Step, world: links.World) -> Services:
    station.apple_token_file = step.logins[0]
    station.answers(step.videos)
    return Services(step.seed, world)


@contextmanager
def asking(services: Services, clock: asks.Clock) -> Iterator[None]:
    with (mock.patch.object(search, "time", clock), mock.patch("store_tracks.time.time", clock.time),
          mock.patch.object(search, "_NO_REDIRECT_OPENER", SimpleNamespace(open=services.open))):
        yield


@asynccontextmanager
async def open_station(folder: Path, songs: list[records.Request]) -> AsyncIterator[tuple[asks.Station, asks.Clock]]:
    store, clock = RadioStore(folder / "python"), asks.Clock(START)
    station = asks.Station(folder, store, clock)
    try:
        for request in songs:
            if "refused" in catalog.answer(store, request):
                raise AssertionError(request)
        yield station, clock
    finally:
        if station._recording_decider is not None:
            await station._recording_decider.close()
        store.close()


async def linked_by_python(folder: Path, world: links.World, songs: list[records.Request], step: Step) -> Services:
    """What the services were asked when two people looked for the other recordings of one song at once."""
    async with open_station(folder, songs) as (station, clock):
        station.spotify_toml, services = step.logins[1], station_services(station, step, world)
        with asking(services, clock):
            await asyncio.gather(*(station.resolve_track_bundle_async(links.VIDEO, country=step.country)
                                   for _ in range(2)))
        return services


# -- What happens while a service is asked. --


@dataclass(frozen=True, slots=True)
class At:
    """A station with one file, at an instant."""

    resting: tuple[str, ...] = ()
    automatic_first: bool = False
    has_file: bool = True

    def written(self, settings: Path) -> list[object]:
        return State(settings, self.automatic_first, list(self.resting), [A_FILE] if self.has_file else []).written()


@dataclass(frozen=True, slots=True)
class Scene:
    """A search for one song. iTunes finds nothing, and YouTube these videos."""

    songs: tuple[records.Request, ...]
    found: str
    before: At = At()
    later: At = At()
    text: str = "Palette"
    videos: tuple[links.Row, ...] = ()
    recordings: tuple[str, ...] = ()


A_FILE: list[str | None] = [catalog.LOCAL[0], "Palette.mp3", None]
IN_A_FILE = add(catalog.LOCAL[0], "local", "IU", "Palette", 217, "Palette.mp3")
ON_SPOTIFY = links.add_song(links.palette(links.ON_SPOTIFY, 217))
A_COVER = links.add_song(links.palette(links.OTHER_SPOTIFY, 217, title="Palette (Cover)"))
SOLD = links.palette(links.ON_APPLE, 217)
SCENES = {
    "a song was played": Scene(
        (ON_SPOTIFY, links.a_video()), links.VIDEO, later=At(resting=(links.ON_SPOTIFY,))),
    "a song may be played again": Scene(
        (ON_SPOTIFY, links.a_video()), links.ON_SPOTIFY, before=At(resting=(links.ON_SPOTIFY,))),
    "a file is gone": Scene(
        (IN_A_FILE, links.a_video()), links.VIDEO, later=At(has_file=False), text="IU Palette"),
    "songs for everybody come first": Scene(
        (ON_SPOTIFY, links.a_video()), links.VIDEO, later=At(automatic_first=True)),
    "a video has another name than the catalog knows": Scene(
        (A_COVER, links.a_video(title="IU")), links.VIDEO, text="IU Palette", before=At(resting=(links.VIDEO,)),
        videos=(links.palette(links.VIDEO, 217),)),
    "a new video lets everybody hear a song that comes before it": Scene(
        (ON_SPOTIFY,), links.VIDEO, before=At(automatic_first=True), later=At(automatic_first=True),
        videos=(links.palette(links.VIDEO, 217),), recordings=(links.VIDEO, links.ON_SPOTIFY)),
}


def on_itunes(text: str, most: int = 1) -> list[object]:
    fields = {"term": text, "media": "music", "entity": "song", "limit": str(most), "country": "US"}
    return ["https://itunes.apple.com/search", sorted(map(list, fields.items()))]


def find(states: list[list[object]], sold: dict[str, list[links.Row]], most: int = 1,
         videos: tuple[links.Row, ...] = ()) -> records.Request:
    """Searches of a station without logins, with the songs that iTunes sells for each."""
    shown = links.written(("youtube", "named", "", ""), list(videos))
    replies = [[on_itunes(text, most), [200, json.dumps({"results": list(map(asks.itunes, songs))})]]
               for text, songs in sold.items()]
    return ["find songs", ["none", "none"], "KR", states, START, "all", most, list(sold), replies, shown]


@unittest.skipUnless(shutil.which(records.PROGRAM) and shutil.which(finds.RECORDING), "a program is not on PATH")
class SearchesInOcaml(unittest.TestCase):
    def setUp(self) -> None:
        home = tempfile.TemporaryDirectory()
        self.addCleanup(home.cleanup)
        self.home = Path(home.name).resolve()

    def folder(self, name: str) -> Path:
        folder = self.home / name
        folder.mkdir()
        return folder

    def test_the_same_searches_find_the_same_songs(self) -> None:
        done: Counter[str] = Counter()
        for number in range(FOLDERS):
            rng, folder = random.Random(65_500 + number), self.folder(f"{number}")
            world = links.World(f"{number}", {kind: links.rows(rng, kind) for kind in ("apple", "spotify", "youtube")})
            songs = first_songs(rng, world)
            names = [name_of(cast(dict, song[1])["track"]) for song in songs]
            steps = searches(rng, folder, f"{number}", world, songs, names)
            work = asyncio.run(by_python(folder, world, [*songs, *linked(rng, names)], names, steps, rng))
            said = records.ask(folder / "ocaml", work.requests)[-3 * len(steps):]
            answers = zip(steps, work.pages, work.choices, work.offers, said[::3], said[1::3], said[2::3], strict=True)
            for place, (step, page, choices, offers, found, chosen, offered) in enumerate(answers):
                with self.subTest(folder=number, step=place, text=step.text, source=step.source, most=step.most):
                    self.assertEqual(said_by_ocaml(found), page)
                    self.assertEqual(chosen, {"ok": choices})
                    self.assertEqual(for_a_listener(offered), offers)
                done["found" if page.songs else "nothing"] += 1
            self.assertEqual(records.rows(folder / "ocaml" / "radio.sqlite3"),
                             records.rows(folder / "python" / "radio.sqlite3"), number)

    def test_songs_are_chosen_after_the_last_service_answered(self) -> None:
        for name, scene in SCENES.items():
            folder = self.folder(name)
            recordings = [{"tracks": list(scene.recordings)}] if scene.recordings else []
            settings = asks.private(folder, "station.toml", stations.document({"recordings": recordings}))
            states = [one.written(settings) for one in (scene.before, scene.later)]
            request = find(states, {scene.text: []}, videos=scene.videos)
            *_, said = records.ask(folder / "ocaml", [*scene.songs, request])
            with self.subTest(name):
                self.assertEqual(cast(list, said["ok"])[0], [[[scene.found], [], []]])

    def test_a_station_that_cannot_read_its_settings_shows_no_songs(self) -> None:
        folder = self.folder("settings")
        here = At().written(asks.private(folder, "station.toml", ""))
        gone = At().written(folder / "gone.toml")
        *_, said = records.ask(folder / "ocaml", [links.a_video(), find([here, gone], {"Palette": []})])
        self.assertEqual(list(said), ["refused"])

    def test_two_searches_show_the_catalog_of_one_moment(self) -> None:
        folder = self.folder("two")
        here = At().written(asks.private(folder, "station.toml", ""))
        # The second search tells another name of the song that the first one found.
        sold = {"IU Palette": [SOLD], "IU": [replace(SOLD, title="Palette (Live)")]}
        *_, said = records.ask(folder / "ocaml", [A_COVER, find([here, here], sold, most=2)])
        match said:
            case {"ok": [list() as pages, _]}:
                self.assertEqual(pages, [[[links.OTHER_SPOTIFY, SOLD.id], [], []]] * 2)
            case _:
                self.fail(said)

    def test_a_song_is_looked_for_once_while_the_station_goes_on(self) -> None:
        rng, folder = random.Random(7), self.folder("links")
        world = links.World("links", {kind: links.rows(rng, kind) for kind in ("apple", "spotify", "youtube")})
        songs, other = [links.a_video(), A_COVER], links.OTHER_SPOTIFY
        logins = asks.private(folder, "apple", asks.SIGNED), asks.private(folder, "spotify.toml", asks.LOGIN_FILES[0])
        step = Step(START, "", "all", 5, "KR", logins, State(folder, False, [], []), None, "links")
        services = asyncio.run(linked_by_python(folder, world, songs, step))
        request = ["while it plays", list(map(str, logins)), "KR", START, links.VIDEO, other,
                   services.replies_told(), None]
        *_, said = records.ask(folder / "ocaml", [*songs, request])
        match said:
            case {"ok": [is_one_search, unanswered, [list() as found], is_due_again, is_other_due, list() as asked]}:
                self.assertEqual((is_one_search, unanswered, is_due_again, is_other_due), (True, 1, False, True))
                self.assertEqual(at_the_same_time(asked), at_the_same_time(services.asked))
                self.assertTrue(found)
            case _:
                self.fail(said)
        self.assertEqual(records.rows(folder / "ocaml" / "radio.sqlite3"),
                         records.rows(folder / "python" / "radio.sqlite3"))


if __name__ == "__main__":
    unittest.main()
