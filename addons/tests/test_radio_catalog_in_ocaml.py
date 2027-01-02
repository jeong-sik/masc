"""The OCaml station keeps and finds songs as the Python station does.

The driver and store.py do the same random work in separate folders. For a
library import the generator also supplies the intended catalog identities.
Only the driver sees the operator's export.
"""

from __future__ import annotations

from collections.abc import Sequence
from pathlib import Path
import random
import shutil
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "radio"))

import test_radio_station_in_ocaml as stations  # noqa: E402
import test_radio_store_in_ocaml as records  # noqa: E402
from models import RecordingAccess, TrackSource, identity  # noqa: E402
from radio_station_reference import read as read_station  # noqa: E402
from store import RadioStore  # noqa: E402

FOLDERS = 30
SONGS = 16
STEPS = 60
PAGE = "https://soundcloud.com/user-a/track_"
VIDEOS = ("dQw4w9WgXcQ", "-_a1B2c3D4e", "12345678901", "zzzzzzzzzzz")
SPOTIFY = tuple("4uLU6hMCjMI75M1A2tKUQ" + end for end in "aB3")
APPLE = ("1440833098", "9", "12345678901")
# The same name as three services write it, and the page of each SoundCloud song.
SOUNDCLOUD = {f"sc:{identity('radio-sc-v1', PAGE + end)[:32]}": PAGE + end for end in "12"}
VAULT = ("vault:" + "0a" * 32,)
LOCAL = ("local:" + "7c" * 32, "local:" + "5e" * 32)
CATALOG = (*VIDEOS, *(f"spotify:track:{song}" for song in SPOTIFY), *(f"apple:{song}" for song in APPLE),
           *SOUNDCLOUD, *VAULT, *LOCAL)
ARTISTS = ("아이유", "IU", "Daft Punk", "BTS", "Sigur Rós", "Beyoncé", "N.E.R.D", "10cm", " 이날치 ")
TITLES = ("Good Day 좋은 날", "One More Time (Live Version)", "Love wins all", "Straße", "Spring Day", "Hoppípolla",
          "The Official Video of a Very Long Night in May", "밤편지 Through the Night", "777", "I")
CHANNELS = (None, None, "1theK", "아이유 - Topic")
TAGS = ("kpop", "밤", "live", "  ", "2024")
QUERIES = ("아이유", "iu", "the", "love", "good day", "좋은 날 iu", "official video", "very long night in may xyz",
           "long night may spring one time more", "a very long official video of love in may 777", "!!!", "", "STRASSE",
           "777", "i", "빛", "daft punk one more time live", "beyonce", "BEYONCÉ love", "sigur rós hoppípolla", "n.e.r.d")
CODES = (None, None, "KRA381001057", "kr-a38-10-01057", "USQX91300108", "not a code")
YEARS = (None, 1995, 2024, 1899, 2101)
NOT_SONGS = ("not a link", "https://youtu.be/", "http://youtu.be/dQw4w9WgXcQ", "https://youtu.be.example.org/dQw4w9WgXcQ",
             "https://www.youtube.com/watch?v=dQw4w9WgXcQ&v=zzzzzzzzzzz", "https://www.youtube.com/watch/?v=dQw4w9WgXcQ",
             "https://open.spotify.com/album/4uLU6hMCjMI75M1A2tKUQa", "https://open.spotify.com/intl-KO/track/" + SPOTIFY[0],
             "https://soundcloud.com/you/track_1", "https://soundcloud.com/user-a/sets", "https://soundcloud.com/user-a",
             "https://music.apple.com/kr/album/x/123", "https://music.apple.com/kr/song/x/012",
             "https://music.apple.com/kr/song/9?i=1&i=2", "https://user@soundcloud.com/user-a/track_1")
STATES = ("queued", "playing", "aired")
WORDS = ("alpha", "bravo", "charlie", "delta", "echo", "foxtrot")

type Request = records.Request


def source_of(track: str) -> TrackSource:
    for prefix, source in (("spotify:", TrackSource.SPOTIFY), ("apple:", TrackSource.APPLE_MUSIC),
                           ("sc:", TrackSource.SOUNDCLOUD), ("vault:", TrackSource.VAULT), ("local:", TrackSource.LOCAL)):
        if track.startswith(prefix):
            return source
    return TrackSource.YOUTUBE


def ways(track: str) -> tuple[str, ...]:
    """What a person or a service writes for a song of the catalog."""
    name = track.split(":")[-1]
    match source_of(track):
        case TrackSource.YOUTUBE:
            return (track, f" https://youtu.be/{track}?t=3", f"https://www.youtube.com/watch?v={track}&list=x#t",
                    f"HTTPS://M.YouTube.com/watch?app=desktop&v={track}", f"https://youtu.be//{track}/x",
                    f"https://music.youtube.com/watch?v=%{ord(track[0]):02x}{track[1:]}&w")
        case TrackSource.SPOTIFY:
            return (track, f"https://open.spotify.com/track/{name}?si=1", f"https://open.spotify.com/intl-ko/track/{name}",
                    f"https://open.spotify.com/intl-pt-BR/track/{name}")
        case TrackSource.APPLE_MUSIC:
            return (track, f"https://music.apple.com/kr/album/x/77?i={name}", f"https://music.apple.com/us/song/{name}",
                    f"https://Music.Apple.com/us/song/%EB%B0%A4/{name}?l=ko", f"https://music.apple.com/kr/song/{name}?i=x")
        case TrackSource.SOUNDCLOUD:
            page = SOUNDCLOUD[track]
            return page, page.replace("user-a", "User-A") + "/", page.replace("//", "//m.") + "?si=1"
        case TrackSource.VAULT | TrackSource.LOCAL:
            return (track,)


def sample_details(rng: random.Random) -> tuple[dict[str, object], str | None]:
    """Return the description and the field, if any, deliberately spoiled."""
    said: dict[str, object] = {
        "artist": rng.choice(ARTISTS), "title": rng.choice(TITLES), "seconds": rng.choice((180, 181, 200, 14400)),
        "channel": rng.choice(CHANNELS), "tags": rng.choices(TAGS, k=rng.choice((0, 0, 2, 20))), "isrc": rng.choice(CODES),
        "album": rng.choice((None, None, "Palette", " ")), "release_year": rng.choice(YEARS), "local_path": None}
    if rng.random() < 0.08:
        key, invalid = rng.choice((("artist", " "), ("title", "x" * 181), ("seconds", 0), ("seconds", 14401),
                                   ("tags", ["a\nb"]), ("album", "x" * 181), ("channel", "x" * 121), ("title", "a\u200bb")))
        said[key] = invalid
        return said, key
    return said, None


def song(rng: random.Random, track: str) -> dict[str, object]:
    said, _ = sample_details(rng)
    said.update(track=rng.choice(ways(track)), source=source_of(track).value)
    if source_of(track) == TrackSource.LOCAL and rng.random() < 0.95:
        said["local_path"] = rng.choice(("새 노래.mp3", "folder/b.flac"))
    if rng.random() < 0.05:
        said["track"] = rng.choice(NOT_SONGS)
    elif rng.random() < 0.03 and not track.isdigit():
        said["source"] = rng.choice([source.value for source in TrackSource])
    return said


def library(rng: random.Random) -> tuple[list[object], list[dict]]:
    """Draw canonical songs alongside their spelling in different generations of exports."""
    entries: list[object] = [["no song"], {"artist": "IU", "title": "no id", "seconds": 60}]
    expected = []
    for track in rng.sample(CATALOG, 8):
        said, spoiled = sample_details(rng)
        metadata = {key: said[key] for key in ("artist", "title", "seconds", "channel", "tags")}
        entry = metadata.copy()
        source, way = source_of(track), rng.choice(ways(track))
        declared = None
        if rng.random() < 0.7:
            declared = source.value if rng.random() < 0.95 else "tape"
            entry["source"] = declared
        own = {TrackSource.SPOTIFY: "spotify_uri", TrackSource.APPLE_MUSIC: "apple_song",
               TrackSource.SOUNDCLOUD: "soundcloud_url", TrackSource.YOUTUBE: "video"}.get(source, "id")
        number = source is TrackSource.APPLE_MUSIC and rng.random() < 0.5
        field = own if rng.random() < 0.7 else rng.choice(("id", "url"))
        target: str | None = track
        if number:
            way = track.removeprefix("apple:")
            # One of our three Apple numbers is also a video. Without a
            # provider label only that number identifies a song.
            if field != own and declared != source.value:
                target = way if way in VIDEOS else None
        entry[field] = way
        if source is TrackSource.SPOTIFY and field == own and rng.random() < 0.5:
            entry["video"] = VIDEOS[0]
        entries.append(entry)
        # Local files enter through a folder scan, never an operator's export.
        if (target is not None and source is not TrackSource.LOCAL and spoiled not in metadata
                and declared in (None, source.value)):
            expected.append({**metadata, "channel": metadata["channel"] or "", "track_id": target,
                             "source": source_of(target), "url": SOUNDCLOUD.get(target, "")})
    return entries, expected


def settings(rng: random.Random) -> dict[str, object]:
    """What a station declares to be the same recording, and which videos cannot be shown."""
    mixed = rng.sample(CATALOG, len(CATALOG))
    groups: list[object] = []
    while len(mixed) > 4 and len(groups) < 3:
        tracks = [mixed.pop() for _ in range(rng.randint(2, 4))]
        pins = {track: "1d" * 32 for track in tracks if track in LOCAL}
        groups.append({"tracks": tracks, **({"local_sha256": pins} if pins else {})})
    return {"station": {"unavailable_youtube_embeds": rng.sample(VIDEOS, rng.randint(0, 2))}, "recordings": groups}


def access(file: str, current: bool) -> RecordingAccess:
    """As the running station reads its settings; not `current` after a failed reload."""
    config = read_station(Path(file))
    pins = {track: pin for group in config.recordings for track, pin in group.local_sha256.items()}
    return RecordingAccess(config.recordings if current else (), pins, frozenset(config.unavailable_youtube_embeds),
                           config.same_recording_seconds if current else None)


def shown(track: dict | None) -> dict[str, object] | None:
    return None if track is None else {key: value for key, value in track.items() if key != "video"}


def names(tracks: Sequence[dict]) -> list[str]:
    return [track["id"] for track in tracks]


def add(store: RadioStore, said: dict, by: str | None, at: float) -> dict[str, object] | None:
    return shown(store.upsert_track(
        track_id=said["track"], source=TrackSource(said["source"]), artist=said["artist"], title=said["title"],
        seconds=said["seconds"], channel=said["channel"] or "", local_path=said["local_path"], tags=said["tags"],
        added_by=by, isrc=said["isrc"], album=said["album"] or "", release_year=said["release_year"], now=at))


def automatic(store: RadioStore, allowed: RecordingAccess, ordering: bool, songs: list, files: list) -> list[list[str]]:
    asked = []
    for track_id, seconds in songs:
        track = store.get_track(track_id)
        if track is None:
            raise ValueError("it is not in the catalog")
        asked.append(track if seconds is None else {**track, "seconds": seconds})
    found = store.auto_sources(asked, allowed, ranking=ordering,
                               file_ready=lambda track, pin: [track["id"], track["local_path"], pin] in files)
    return [[str(source) for source in found[track["id"]]] for track in asked]


def meaning(store: RadioStore, request: Request) -> object:
    match request:
        case ["run", str() as sql]:
            with store.transaction():
                return store.db.execute(sql).rowcount
        case ["add song", dict() as said, by, float() as at]:
            return add(store, said, by if isinstance(by, str) else None, at)
        case ["song", str() as track]:
            return shown(store.get_track(track))
        case ["preview", list() as uploads]:
            kept = store.preview_uploads({said["track"]: {**said, "id": said["track"], "channel": said["channel"] or ""}
                                          for said in uploads})
            return [{key: kept[said["track"]][key] for key in ("artist", "title", "seconds", "channel")}
                    for said in uploads]
        case ["link", [str() as kind, str() as name], list() as tracks, float() as at]:
            return store.link_recordings(f"{kind}:{name}", tracks, isrc=name if kind == "isrc" else None, now=at)
        case ["siblings", str() as track]:
            return names(store.linked_recordings(track))
        case ["same recording", str() as one, str() as other]:
            keys = store.recording_keys_by_track([one, other])
            return one in keys and keys[one] == keys.get(other)
        case ["asked", str() as track, str() as status, float() as at]:
            return store.record_resolution(track, status, now=at)
        case ["due", str() as track, float() as now]:
            return not store.is_resolution_fresh(track, now=now)
        case ["others", str() as file, bool() as current, str() as track, int() as seconds]:
            wanted = {"id": track, "source": source_of(track), "seconds": seconds}
            return [[other["id"], pin] for other, pin in store.other_recordings(wanted, access(file, current))]
        case ["automatic", str() as file, bool() as current, bool() as ordering, list() as songs, list() as files]:
            return automatic(store, access(file, current), ordering, songs, files)
        case ["recent", source, int() as most, list() as without]:
            return names(store.list_tracks(source=source if isinstance(source, str) else None, limit=most,
                                           exclude=set(without)))
        case ["search", source, str() as query]:
            rows = store.catalogue_rows(source=source if isinstance(source, str) else None)
            return names(store.rank_tracks(query, rows))
        case ["count"]:
            return store.count_tracks()
        case _:
            raise AssertionError(f"not a request: {request}")


def answer(store: RadioStore, request: Request) -> dict[str, object]:
    try:
        return {"ok": meaning(store, request)}
    except ValueError as error:
        return {"refused": str(error)}


def comparable(request: Request, said: dict[str, object]) -> dict[str, object]:
    if "refused" in said:
        return {"refused": True}
    if request[0] == "preview" and isinstance(said["ok"], list):
        # Python looks at no more than this of an upload before it is kept.
        return {"ok": [{key: one[key] for key in ("artist", "title", "seconds", "channel")} for one in said["ok"]]}
    return said


@unittest.skipUnless(shutil.which(records.PROGRAM), f"{records.PROGRAM} is not built")
class CatalogInOcaml(unittest.TestCase):
    def setUp(self) -> None:
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name).resolve()

    def file(self, rng: random.Random, name: str) -> str:
        path = self.folder / name
        path.write_text(stations.document(settings(rng)), encoding="utf-8")
        path.chmod(0o600)
        return str(path)

    def step(self, rng: random.Random, number: int, at: float, file: str) -> Request:
        track, source = rng.choice(CATALOG), rng.choice((None, None, *(source.value for source in TrackSource)))
        files = [[one, path, pin] for one in (*LOCAL, *VAULT) for path in (None, "새 노래.mp3", "folder/b.flac")
                 for pin in (None, "1d" * 32) if rng.random() < 0.7]
        description, _ = sample_details(random.Random(number))
        clean = [{**description, "channel": rng.choice(CHANNELS), "artist": rng.choice(ARTISTS).strip(),
                  "title": rng.choice(TITLES), "seconds": rng.choice((180, 200)), "tags": [], "album": None,
                  "track": video, "source": "youtube"} for video in rng.sample(VIDEOS, 2)]
        kinds: tuple[tuple[int, Request], ...] = (
            (8, ["add song", song(rng, track), rng.choice((None, "keeper-a", "seed")), at]),
            (4, ["run", "INSERT INTO segments(id, channel, kind, status, duration, created_at, track_id) "
                        f"SELECT 'segment-{number}', 'channel-{number}', 'song', '{rng.choice(STATES)}', 1.0, 1.0, id "
                        f"FROM tracks WHERE id = '{track}'"]),
            (1, ["run", "UPDATE segments SET status = 'aired'"]),
            (2, ["song", track]),
            (3, ["preview", clean]),
            (6, ["link", rng.choice((["isrc", rng.choice(("KRA381001057", "USQX91300108"))], ["track", track])),
                 rng.sample(CATALOG, rng.randint(1, 5)), at]),
            (3, ["siblings", track]),
            (2, ["same recording", track, rng.choice(CATALOG)]),
            (4, ["asked", track, rng.choice(("resolved", "single_source", "error")), at]),
            (5, ["due", track, at + rng.choice((-5.0, 0.0, 899.0, 900.0, 3599.0, 3600.0, 86399.0, 86400.0))]),
            (8, ["others", file, rng.random() < 0.8, track, rng.choice((180, 181, 200))]),
            (8, ["automatic", file, rng.random() < 0.8, rng.random() < 0.5,
                 [[one, rng.choice((None, None, 180, 200))] for one in rng.sample(CATALOG, rng.randint(1, 3))], files]),
            (3, ["recent", source, rng.randint(1, 8), rng.sample(CATALOG, rng.randint(0, 3))]),
            (8, ["search", source, rng.choice(QUERIES)]),
        )
        return rng.choices([request for _, request in kinds], [weight for weight, _ in kinds])[0]

    def scenario(self, rng: random.Random, folder: int) -> list[Request]:
        file = self.file(rng, f"{folder}.toml")
        # No two songs are added at one time, so their order is the same on both sides.
        first: list[Request] = [["add song", song(rng, track), None, float(at)]
                                for at, track in enumerate(rng.sample(CATALOG, min(SONGS, len(CATALOG))), 1)]
        then = [self.step(rng, number, float(1000 + number), file) for number in range(STEPS)]
        return [*first, *then]

    def test_the_same_work_leaves_the_same_songs(self) -> None:
        rng = random.Random(62_700)
        done: dict[str, int] = {}
        refused = found = 0
        for folder in range(FOLDERS):
            requests = self.scenario(rng, folder)
            ours, theirs = self.folder / f"ocaml-{folder}", self.folder / f"python-{folder}"
            store = RadioStore(theirs)
            expected = [answer(store, request) for request in requests]
            entries, accepted = library(rng)
            at = 9000.0
            for recording in accepted:
                store.upsert_track(**recording, added_by="seed", now=at)
            requests.append(["seed", entries, at])
            expected.append({"ok": len(accepted)})
            # Check the songs themselves, including earlier metadata pinned
            # by active segments and rows an invalid entry cannot change.
            after: list[Request] = [["count"], *[["song", track] for track in CATALOG]]
            requests.extend(after)
            expected.extend(answer(store, request) for request in after)
            store.close()
            for request, wanted, said in zip(requests, expected, records.ask(ours, requests), strict=True):
                with self.subTest(folder=folder, request=request, python=wanted.get("refused"),
                                  ocaml=said.get("refused")):
                    self.assertEqual(comparable(request, said), comparable(request, wanted))
                kind = str(request[0])
                refused += "refused" in wanted
                done[kind] = done.get(kind, 0) + ("ok" in wanted)
                found += kind in ("search", "others", "automatic", "siblings") and bool(wanted.get("ok"))
            self.assertEqual(records.rows(ours / "radio.sqlite3"), records.rows(theirs / "radio.sqlite3"), folder)
        # The comparison means something only while most of the work is done.
        self.assertGreater(min(done.values()), 20, done)
        self.assertGreater(refused, FOLDERS)
        self.assertGreater(found, FOLDERS * 8)

    def test_a_video_and_an_apple_song_can_share_a_number(self) -> None:
        number = "12345678901"
        apple = "apple:" + number
        credits = {"artist": "IU", "seconds": 180}
        entries = [
            {**credits, "id": number, "title": "Live", "source": None, "spotify_uri": None,
             "apple_song": None, "soundcloud_url": None, "video": None},
            {**credits, "id": number, "source": "apple_music", "title": "Studio"},
        ]
        conflicts = [
            {**credits, "source": "spotify", "apple_song": number, "title": "Wrong service"},
            {**credits, "spotify_uri": apple, "id": number, "title": "Wrong provider field"},
            *({**credits, "source": bad, "id": number, "title": "Unknown service"}
              for bad in ("tape", "", 3)),
            *({**credits, "apple_song": bad, "video": number, "title": "Invalid song"}
              for bad in ("", 3)),
        ]
        added, skipped, count, video, song = records.ask(self.folder / "numbers", [
            ["seed", entries, 10.0], ["seed", conflicts, 20.0], ["count"], ["song", number], ["song", apple],
        ])
        self.assertEqual((added, skipped, count), ({"ok": 2}, {"ok": 0}, {"ok": 2}))
        for reply, wanted in ((video, (number, "youtube", "Live")), (song, (apple, "apple_music", "Studio"))):
            row = reply.get("ok")
            assert isinstance(row, dict), reply
            self.assertEqual((row["id"], row["source"], row["title"]), wanted)

    def test_a_song_that_lacks_a_word_comes_last(self) -> None:
        for count in (5, 6):
            whole, other_order, lacks_one = (WORDS[:count], tuple(reversed(WORDS[:count])), WORDS[:count - 1])
            songs = tuple(zip(VIDEOS[:3], (whole, other_order, lacks_one), strict=True))
            # Among songs that fit alike the newest comes first, and the one that lacks a word is the newest.
            requests: list[Request] = [
                ["add song", {"track": video, "source": "youtube", "artist": "A", "title": " ".join(title),
                              "seconds": 180, "channel": None, "tags": [], "isrc": None, "album": None,
                              "release_year": None, "local_path": None}, None, float(at)]
                for at, (video, title) in enumerate(songs, 1)]
            requests.append(["search", None, " ".join(whole)])
            store = RadioStore(self.folder / f"python-words-{count}")
            expected = [answer(store, request) for request in requests]
            store.close()
            with self.subTest(words=count):
                self.assertEqual(expected[-1], {"ok": list(VIDEOS[:3])})
                self.assertEqual(records.ask(self.folder / f"ocaml-words-{count}", requests)[-1], expected[-1])


if __name__ == "__main__":
    unittest.main()
