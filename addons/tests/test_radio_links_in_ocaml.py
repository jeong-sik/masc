"""The OCaml station links the recordings of a song as the Python station does.

Each folder has a small music world, in which every service sells some recordings
of a few songs, under other names, lengths and codes, and does not always answer.
radio-store-driver and addons/radio/search.py look for the same songs in it. They
must ask the same questions, find the same songs and leave the same rows.
"""

from __future__ import annotations

import asyncio
from collections import Counter
from dataclasses import dataclass, field, replace
import json
from pathlib import Path
import random
import shutil
import sys
import tempfile
import unittest
from unittest import mock
from urllib.parse import parse_qs, urlsplit

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "radio"))

import search  # noqa: E402
import test_radio_catalog_in_ocaml as catalog  # noqa: E402
import test_radio_finds_in_ocaml as finds  # noqa: E402
import test_radio_store_in_ocaml as records  # noqa: E402
from store import RadioStore  # noqa: E402

FOLDERS = 24
STEPS = 16
COUNTRIES = ("KR", "KR", "JP", "US")
SONGS = (("아이유", "밤편지", 253), ("IU", "Palette", 217), ("Adele", "Hello", 295), ("검정치마", "Love Shine", 230),
         ("The Marvelettes", "Please Mr. Postman", 149))
CODES = ("KRA381700001", "KRA381700002", "GBBKS1500214", "KRB461100007", "USMO16100408")
# The same artist in another script, as a store or a channel writes it.
ALIASES = {"아이유": "IU", "IU": "아이유", "검정치마": "The Black Skirts"}
EDITIONS = ("{}",) * 6 + ("{} (Live)", "{} - Remastered 2011", "{} (feat. Zico)", "{} (Inst.)", "Other {}")
LENGTHS = (0, 0, 0, 0, 1, 2, 4, 7, 9, 12, 20)
QUIET = 0.12
ALL = ["apple", "spotify", "youtube"]

type Question = tuple[str, str, str, str]
type Json = dict[str, object]


@dataclass(frozen=True, slots=True)
class Row:
    """One recording that a service sells."""

    song: int
    id: str
    artist: str
    title: str
    seconds: int
    code: str | None


def rows(rng: random.Random, service: str) -> list[Row]:
    found: list[Row] = []
    for song, (artist, title, seconds) in enumerate(SONGS):
        for _ in range(rng.choice((0, 1, 3, 6))):
            name = {"apple": f"apple:{finds.digits(rng, 10)}", "spotify": f"spotify:track:{finds.letters(rng, 22)}",
                    "youtube": finds.video_id(rng)}[service]
            code = rng.choice((CODES[song],) * 3 + (rng.choice(CODES), None, f"USAAA26{song:05}"))
            artist_there = ALIASES.get(artist, artist) if rng.random() < 0.25 else artist
            length = seconds + rng.choice((-1, 1)) * rng.choice(LENGTHS)
            found.append(Row(song, name, artist_there, rng.choice(EDITIONS).format(title), length, code))
    return found


@dataclass
class World:
    """What every service sells, and what it answered."""

    seed: str
    sold: dict[str, list[Row]]
    answers: dict[Question, object] = field(default_factory=dict)
    asked: list[Question] = field(default_factory=list)

    def ask(self, service: str, kind: str, country: str, what: str) -> object:
        """The same question always has the same answer. None is no answer."""
        question = service, kind, country, what
        self.asked.append(question)
        if question not in self.answers:
            rng = random.Random(f"{self.seed} {question}")
            self.answers[question] = None if rng.random() < QUIET else self.said(rng, question)
        return self.answers[question]

    def said(self, rng: random.Random, question: Question) -> object:
        return written(question, self.found(rng, question))

    def found(self, rng: random.Random, question: Question) -> list[Row]:
        service, kind, country, what = question
        here = [row for row in self.sold[service] if country in ("", "US") or hash_of(row, country) % 3]
        match kind:
            case "song":
                # Apple Music's list may have another song too.
                return [row for row in here if row.id == what or service == "apple" and rng.random() < 0.05]
            case "coded":
                # A service may add a song that has another code.
                return [row for row in here if row.code == what or rng.random() < 0.05]
            case _:
                near = [row for row in here if SONGS[row.song][1].casefold() in what.casefold() or rng.random() < 0.15]
                return rng.sample(near, min(len(near), 5))


class Told(World):
    """A world whose services find what is written here, and nothing else."""

    def __init__(self, told: dict[Question, list[Row]]) -> None:
        super().__init__("told", {})
        self.told = told

    def ask(self, service: str, kind: str, country: str, what: str) -> object:
        question = service, kind, country, what
        self.asked.append(question)
        self.answers[question] = written(question, self.told.get(question, []))
        return self.answers[question]


def written(question: Question, rows: list[Row]) -> object:
    """The rows as the service writes them."""
    match question:
        case "apple", kind, _, _:
            songs = {"data": [apple(row) for row in rows]}
            return {"results": {"songs": songs}} if kind == "named" else songs
        case "spotify", "song", _, _:
            return spotify(rows[0]) if rows else {}
        case "spotify", _, _, _:
            return {"tracks": {"items": [spotify(row) for row in rows]}}
        case _:
            return "".join(json.dumps(video(row)) + "\n" for row in rows)


def hash_of(row: Row, country: str) -> int:
    return sum(map(ord, row.id + country))


def apple(row: Row) -> Json:
    return {"id": row.id.removeprefix("apple:"), "attributes": {
        "artistName": row.artist, "name": row.title, "durationInMillis": row.seconds * 1000, "isrc": row.code}}


def spotify(row: Row) -> Json:
    # Now and then it does not say how long a song is.
    length = None if hash_of(row, "") % 11 == 0 else row.seconds * 1000
    return {"uri": row.id, "name": row.title, "artists": [{"name": row.artist}], "duration_ms": length,
            "external_ids": {"isrc": row.code}}


def video(row: Row) -> Json:
    channel = (f"{row.artist} - Topic", row.artist, "1theK")[hash_of(row, "") % 3]
    described: Json = {"id": row.id, "title": f"{row.artist} - {row.title}", "channel": channel,
                       "duration": row.seconds}
    if hash_of(row, "") % 2:
        # The song's own name does not say which edition the video has.
        described.update(artist=row.artist, track=SONGS[row.song][1])
    return described


def video_song(rng: random.Random, row: Row) -> tuple[str, str, str]:
    """The artist, the title and the channel that the catalog has of a video."""
    channel = rng.choice((str(video(row)["channel"]), ALIASES.get(row.artist, row.artist)))
    if rng.random() < 0.2:
        # The title said the song first.
        return row.title, row.artist, channel
    return row.artist, row.title, channel


class Services(finds.Services):
    """The Python station's search in such a world."""

    def __init__(self, folder: Path, store: RadioStore, world: World, logins: list[str]) -> None:
        super().__init__(folder)
        self.store, self.world, self.logins = store, world, logins
        self.allow_live_network = self.allow_youtube = True
        self._unmeasured_ids: set[str] = set()
        self.kept: list[list[object]] = []
        self.unheard = False
        self.may_raise = True
        if "youtube" not in logins:
            self.yt_dlp = ""

    def has_apple_credentials(self) -> bool:
        return "apple" in self.logins

    def has_spotify_credentials(self) -> bool:
        return "spotify" in self.logins

    def _apple_get_json_sync(self, url: str) -> dict | None:
        parts = urlsplit(url)
        _, _, _, country, *kind = parts.path.split("/")
        asked = parse_qs(parts.query)
        match kind:
            case ["search"]:
                question = "named", asked["term"][0]
            case ["songs"]:
                question = "coded", asked["filter[isrc]"][0]
            case ["songs", str() as song]:
                question = "song", f"apple:{song}"
            case _:
                raise AssertionError(url)
        said = self.world.ask("apple", question[0], country.upper(), question[1])
        return said if isinstance(said, dict) else None

    def _lookup_apple_song_sync(self, aid: str, country: str = "KR") -> dict | None:
        """Python does not tell a song that no shop has from shops that do not answer."""
        before = len(self.world.asked)
        found = super()._lookup_apple_song_sync(aid, country)
        if all(self.world.answers[question] is None for question in self.world.asked[before:]):
            self.unheard = True
            if self.may_raise:
                raise OSError("no shop answered")
        return found

    def _spotify_get_json_sync(self, url: str) -> dict | None:
        parts = urlsplit(url)
        if parts.path.startswith("/v1/tracks/"):
            question = "song", "spotify:track:" + parts.path.rsplit("/", 1)[1]
        else:
            what = parse_qs(parts.query)["q"][0]
            question = ("coded", what.removeprefix("isrc:")) if what.startswith("isrc:") else ("named", what)
        said = self.world.ask("spotify", question[0], "", question[1])
        if not isinstance(said, dict):
            # The Python station takes this for a song that Spotify does not have.
            raise OSError("no answer")
        return said

    async def _fetch_youtube_candidates(self, query: str, count: int, *, mixed: bool = False) -> search.Videos:
        said = self.world.ask("youtube", "named", "", query)
        if not isinstance(said, str):
            raise OSError("no answer")
        self.output.write_text(said)
        return await super()._fetch_youtube_candidates(query, count, mixed=mixed)

    def noted(self, saved: list[dict]) -> list[dict]:
        self.kept += [[song["id"], song["id"] not in self._unmeasured_ids] for song in saved]
        return saved

    def _commit_apple_candidates(self, candidates: list[dict], actor: str | None, *, country: str = "US") -> list[dict]:
        return self.noted(super()._commit_apple_candidates(candidates, actor, country=country))

    def _commit_spotify_candidates(self, candidates: list[dict], actor: str | None) -> list[dict]:
        return self.noted(super()._commit_spotify_candidates(candidates, actor))

    def _commit_youtube_candidates(self, candidates: list[dict], actor: str | None) -> list[dict]:
        return self.noted(super()._commit_youtube_candidates(candidates, actor))

    def questions(self) -> list[list[str]]:
        asked, self.world.asked = self.world.asked, []
        return [list(question) for question in asked]


async def link(services: Services, country: str, unavailable: list[str], by: str, at: float, song: str) -> object:
    services.kept, services.may_raise = [], True
    with mock.patch("store_tracks.time.time", return_value=at):
        await services._resolve_track_bundle_impl(
            song, country=country, actor=by, force=True, unavailable_youtube=frozenset(unavailable))
    row = services.store.db.execute("SELECT status FROM recording_resolutions WHERE track_id = ?", (song,)).fetchone()
    return [services.kept, row is not None and row["status"] == "error", services.questions()]


async def on_apple(services: Services, country: str, without: str | None, song: str) -> object:
    track = services.store.get_track(song)
    if track is None:
        raise ValueError("not in the catalog")
    services.may_raise = services.unheard = False
    found, certain = await services._resolve_apple_storefront_impl(
        track, safe_cc=country, safe_cc_lower=country.lower(), isrc_hint=None, excl=without)
    shown = None if found is None else [f"apple:{found['apple_song']}", True]
    # A search that found the song may have gone wrong before. Only Python forgets it.
    return [shown, None if found else services.unheard or not certain, services.questions()]


def add_song(row: Row, channel: str | None = None) -> records.Request:
    source = {"apple": "apple_music", "spotify": "spotify"}.get(row.id.split(":")[0], "youtube")
    return ["add song", {
        "track": row.id, "source": source, "artist": row.artist, "title": row.title, "seconds": row.seconds,
        "channel": channel, "tags": [], "isrc": row.code, "album": None, "release_year": None, "local_path": None},
        None, 1.0]


def first_songs(rng: random.Random, world: World) -> list[records.Request]:
    """Songs that the catalog has already, some without a code."""
    found: list[records.Request] = []
    for service, sold in world.sold.items():
        for row in sold[:4]:
            artist, title, channel = video_song(rng, row) if service == "youtube" else (row.artist, row.title, None)
            code = rng.choice((row.code, None))
            found.append(add_song(replace(row, artist=artist, title=title, code=code), channel))
    return found


@dataclass(frozen=True, slots=True)
class Link:
    """Look for a song of the catalog in the other services."""

    song: str
    country: str = "KR"
    unavailable: tuple[str, ...] = ()


@dataclass(frozen=True, slots=True)
class OnApple:
    """Look for a song in a listener's own Apple Music, but not for the song [without]."""

    song: str
    country: str = "KR"
    without: str | None = None


type Search = Link | OnApple


def comparable(said: dict[str, object]) -> dict[str, object]:
    """The answers without the order of the questions, which Python asks at the same time."""
    match said:
        case {"ok": [found, trouble, list() as questions]}:
            # What went wrong before a listener's song was found is not compared.
            found_one = isinstance(found, list) and found and isinstance(found[0], str)
            return {"ok": [found, None if found_one else trouble, sorted(questions)]}
        case _:
            return {"refused": True} if "refused" in said else said


async def answered(folder: Path, world: World, logins: list[str], songs: list[records.Request], unmeasured: list[str],
                   searches: list[Search]) -> tuple[list[records.Request], list[dict[str, object]]]:
    """The requests for OCaml, with all that the world said, and what the Python station makes of them."""
    store = RadioStore(folder)
    services = Services(folder.parent, store, world, logins)
    services._unmeasured_ids.update(unmeasured)
    requests = list(songs)
    answers = [catalog.answer(store, request) for request in songs]
    try:
        for step, wanted in enumerate(searches):
            measured = wanted.song not in services._unmeasured_ids
            match wanted:
                case Link(song, country, unavailable):
                    at = float(1000 + step)
                    said = await link(services, country, list(unavailable), "keeper-a", at, song)
                    requests.append(
                        ["link songs", world, logins, country, list(unavailable), "keeper-a", measured, at, song])
                case OnApple(song, country, without):
                    if not measured or "apple" not in logins:
                        continue
                    said = await on_apple(services, country, without and without.removeprefix("apple:"), song)
                    requests.append(["on apple", world, country, [without] if without else [], song])
            answers.append({"ok": said})
    finally:
        await services._recording_decider.close()
        store.close()
    told = [[list(question), said] for question, said in world.answers.items()]
    return [[told if part is world else part for part in request] for request in requests], answers


def work(rng: random.Random, folder: Path, number: int) -> tuple[list[records.Request], list[dict[str, object]]]:
    """Random searches in a random world."""
    world = World(f"{number}", {service: rows(rng, service) for service in ("apple", "spotify", "youtube")})
    logins = rng.choice((ALL,) * 4 + (["apple", "youtube"], ["spotify"]))
    songs = first_songs(rng, world)
    ids = [request[1]["track"] for request in songs] or ["dQw4w9WgXcQ"]
    videos = [song for song in ids if ":" not in song]
    sold = [row.id for row in world.sold["apple"]]
    searches: list[Search] = []
    for _ in range(STEPS):
        song, country = rng.choice(ids), rng.choice(COUNTRIES)
        if rng.random() < 0.6:
            searches.append(OnApple(song, country, rng.choice(sold) if sold and rng.random() < 0.5 else None))
        else:
            searches.append(Link(song, country, tuple(rng.sample(videos, len(videos) // 3))))
    return asyncio.run(answered(folder / f"python-{number}", world, logins, songs, rng.sample(ids, len(ids) // 6),
                                searches))


@dataclass(frozen=True, slots=True)
class Scene:
    """One search in a world that is written out, for what random worlds seldom have."""

    name: str
    song: records.Request
    told: dict[Question, list[Row]]
    search: Search
    found: list[str]


VIDEO, ON_APPLE, ON_SPOTIFY = "paletteIU_1", "apple:1220001001", "spotify:track:" + "p" * 22
OTHER_APPLE, OTHER_SPOTIFY = "apple:1220001002", "spotify:track:" + "q" * 22
NO_LENGTH = "spotify:track:" + "s" * 21 + "0"  # [spotify] leaves its length out.
CODE, OTHER_CODE = "KRA381700002", "KRA381799999"
FEATURING, KARAOKE = "Palette (feat. G-DRAGON)", "Palette (Karaoke)"


def palette(id: str, seconds: int, code: str | None = None, *, artist: str = "IU", title: str = "Palette") -> Row:
    return Row(1, id, artist, title, seconds, code)


def a_video(code: str | None = None, title: str = "Palette") -> records.Request:
    return add_song(palette(VIDEO, 217, code, title=title), "IU - Topic")


def by_name(service: str, *found: Row, name: str = "IU Palette", country: str = "KR") -> dict[Question, list[Row]]:
    return {(service, "named", country if service == "apple" else "", name): list(found)}


def by_code(service: str, *found: Row, code: str = CODE) -> dict[Question, list[Row]]:
    return {(service, "coded", "KR" if service == "apple" else "", code): list(found)}


SCENES = (
    Scene("two that differ, and the first is closer", a_video(),
          by_name("apple", palette(ON_APPLE, 219, CODE)) | by_name("spotify", palette(ON_SPOTIFY, 209, OTHER_CODE)),
          Link(VIDEO), [ON_APPLE]),
    Scene("two that differ, and the second is closer", a_video(),
          by_name("apple", palette(ON_APPLE, 227, CODE)) | by_name("spotify", palette(ON_SPOTIFY, 218, OTHER_CODE)),
          Link(VIDEO), [ON_SPOTIFY]),
    Scene("a song without a length", a_video(), by_name("spotify", palette(NO_LENGTH, 217)), Link(VIDEO), []),
    Scene("two on Spotify, one of them with the code of Apple Music", a_video(),
          by_name("apple", palette(ON_APPLE, 217, CODE))
          | by_name("spotify", palette(OTHER_SPOTIFY, 217, OTHER_CODE), palette(ON_SPOTIFY, 214, CODE)),
          Link(VIDEO), [ON_APPLE, ON_SPOTIFY]),
    Scene("a Korean shop that has another name for the American code", a_video(),
          by_name("apple", palette(OTHER_APPLE, 217, CODE), country="US")
          | by_code("apple", palette(ON_APPLE, 217, CODE, artist="아이유", title="팔레트")),
          Link(VIDEO), [ON_APPLE]),
    Scene("the other service has another name for the code", a_video(),
          by_name("apple", palette(ON_APPLE, 217, CODE))
          | by_code("spotify", palette(ON_SPOTIFY, 217, CODE, artist="아이유", title="팔레트")),
          Link(VIDEO), [ON_APPLE, ON_SPOTIFY]),
    Scene("the name in one shop finds it in the other", a_video(),
          by_name("apple", palette(ON_APPLE, 221, CODE, title=FEATURING))
          | by_name("spotify", palette(ON_SPOTIFY, 212, OTHER_CODE, title=FEATURING), name=f"IU {FEATURING}"),
          Link(VIDEO), [ON_APPLE]),
    Scene("and has another code there", a_video(),
          by_name("apple", palette(ON_APPLE, 217, CODE, title=FEATURING))
          | by_name("spotify", palette(ON_SPOTIFY, 213, OTHER_CODE, title=FEATURING), name=f"IU {FEATURING}"),
          Link(VIDEO), [ON_APPLE, ON_SPOTIFY]),
    Scene("the same, where Spotify had it first", a_video(),
          by_name("spotify", palette(ON_SPOTIFY, 217, CODE, title=FEATURING))
          | by_name("apple", palette(ON_APPLE, 213, OTHER_CODE, title=FEATURING), name=f"IU {FEATURING}"),
          Link(VIDEO), [ON_APPLE, ON_SPOTIFY]),
    Scene("lengths are compared with the video, not with what was found", a_video(),
          by_name("apple", palette(ON_APPLE, 257, CODE, title=FEATURING))
          | by_name("spotify", palette(ON_SPOTIFY, 207, title=FEATURING), name=f"IU {FEATURING}"),
          Link(VIDEO), [ON_APPLE, ON_SPOTIFY]),
    Scene("a shop that calls the song with this code a karaoke one", a_video(CODE),
          by_name("apple", palette(ON_APPLE, 217, CODE, title=KARAOKE))
          | by_name("spotify", palette(ON_SPOTIFY, 217, OTHER_CODE, title=KARAOKE), name=f"IU {KARAOKE}"),
          Link(VIDEO), [ON_APPLE, ON_SPOTIFY]),
    Scene("a name that finds two, one of them with the code", a_video(),
          by_name("apple", palette(ON_APPLE, 217, CODE, title=FEATURING))
          | by_name("spotify", palette(OTHER_SPOTIFY, 217, OTHER_CODE, title=FEATURING),
                    palette(ON_SPOTIFY, 214, CODE, title=FEATURING), name=f"IU {FEATURING}"),
          Link(VIDEO), [ON_APPLE, ON_SPOTIFY]),
    Scene("a song that got another name since", add_song(palette(ON_SPOTIFY, 217, title="Palet")),
          {("spotify", "song", "", ON_SPOTIFY): [palette(ON_SPOTIFY, 217, CODE)]}
          | by_code("apple", palette(ON_APPLE, 217, CODE))
          | by_name("youtube", palette(VIDEO, 217), name="IU Palette Topic"),
          Link(ON_SPOTIFY), [ON_SPOTIFY, ON_APPLE, VIDEO]),
    Scene("a karaoke video with a code", a_video(CODE, KARAOKE),
          by_code("apple", palette(ON_APPLE, 217, CODE, title=KARAOKE)), OnApple(VIDEO), [ON_APPLE]),
    Scene("two in the listener's shop, one of them with the code", a_video(CODE),
          by_name("apple", palette(OTHER_APPLE, 217, OTHER_CODE), palette(ON_APPLE, 214, CODE)),
          OnApple(VIDEO), [ON_APPLE]),
    Scene("two long ones in the listener's shop, one of them with the code", a_video(CODE),
          by_name("apple", palette(OTHER_APPLE, 237, OTHER_CODE), palette(ON_APPLE, 242, CODE)),
          OnApple(VIDEO), [ON_APPLE]),
    Scene("two in America, and the code of the nearer one is not the song's", a_video(CODE),
          by_name("apple", palette(OTHER_APPLE, 217, OTHER_CODE), palette("apple:1220001003", 214, CODE), country="US")
          | by_code("apple", palette(ON_APPLE, 217, OTHER_CODE), code=OTHER_CODE),
          OnApple(VIDEO), []),
)


def ids_of(found: object) -> list[object]:
    """The songs of an answer: those that were kept, or the one in the listener's shop."""
    match found:
        case [str() as song, bool()]:
            return [song]
        case list():
            return [song for song, _ in found]
        case _:
            return []


@unittest.skipUnless(shutil.which(records.PROGRAM) and shutil.which(finds.RECORDING), "a program is not on PATH")
class LinksInOcaml(unittest.TestCase):
    def test_the_same_searches_link_the_same_recordings(self) -> None:
        rng = random.Random(65_300)
        done: Counter[str] = Counter()
        with tempfile.TemporaryDirectory() as home:
            folder = Path(home).resolve()
            for number in range(FOLDERS):
                requests, expected = work(rng, folder, number)
                said = records.ask(folder / f"ocaml-{number}", requests)
                for request, wanted, theirs in zip(requests, expected, said, strict=True):
                    if request[0] == "add song":
                        continue
                    with self.subTest(folder=number, request=[part for part in request if part is not request[1]]):
                        self.assertEqual(comparable(theirs), comparable(wanted))
                    found, trouble, _ = wanted["ok"]
                    done[f"{request[0]}: {'found' if found else 'nothing'}"] += 1
                    done[f"{request[0]}: {'trouble' if trouble else 'no trouble'}"] += 1
                self.assertEqual(records.rows(folder / f"ocaml-{number}" / "radio.sqlite3"),
                                 records.rows(folder / f"python-{number}" / "radio.sqlite3"), number)
        self.assertGreater(min(done.values()), 15, done)
        self.assertEqual(len(done), 8, done)

    def test_what_random_worlds_seldom_have(self) -> None:
        with tempfile.TemporaryDirectory() as home:
            folder = Path(home).resolve()
            for number, scene in enumerate(SCENES):
                with self.subTest(scene.name):
                    requests, expected = asyncio.run(answered(
                        folder / f"python-{number}", Told(scene.told), ALL, [scene.song], [], [scene.search]))
                    self.assertEqual(ids_of(expected[1]["ok"][0]), scene.found)
                    said = records.ask(folder / f"ocaml-{number}", requests)
                    self.assertEqual(comparable(said[1]), comparable(expected[1]))
                    self.assertEqual(records.rows(folder / f"ocaml-{number}" / "radio.sqlite3"),
                                     records.rows(folder / f"python-{number}" / "radio.sqlite3"))


if __name__ == "__main__":
    unittest.main()
