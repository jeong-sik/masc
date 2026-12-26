"""What a listener can read about a song: its host's words, its artist and its cover.

The host's words and past plays come from the station's own records. The artist,
the albums and the pictures come from MusicBrainz, Wikidata, Wikipedia and YouTube.
The station asks them itself, once for each song in its queue. A listener's page
only reads what is already kept here, so no listener reaches those services.
"""

from __future__ import annotations

import asyncio
from collections.abc import Callable, Iterator
from contextlib import closing, contextmanager
from dataclasses import dataclass
import hashlib
from html import unescape
from http.client import HTTPException
import json
import logging
from pathlib import Path
import re
import sqlite3
import time
import urllib.error
from urllib.parse import urlencode, urlsplit
import urllib.request

from models import normalize_isrc
from replay import SPOKEN, archive
from search import _NO_REDIRECT_OPENER, USER_AGENT, _http_get_json_sync

LOG = logging.getLogger("radio.song_notes")

MUSICBRAINZ = "https://musicbrainz.org/ws/2"
WIKIDATA = "https://www.wikidata.org/w/api.php"
PICTURE_HOSTS = frozenset({"i.ytimg.com", "upload.wikimedia.org", "thumb.wikimedia.org"})
PICTURE_KINDS = ((b"\xff\xd8\xff", "image/jpeg"), (b"\x89PNG\r\n\x1a\n", "image/png"), (b"GIF8", "image/gif"))
MAX_PICTURE_BYTES = 400 * 1024
PHOTO_WIDTH = 330
# MusicBrainz declines every request from an address that sends more than one a second.
MUSICBRAINZ_GAP_SECONDS = 1.1
# It also declines about one request in three when everyone else keeps it busy.
MUSICBRAINZ_TRIES = 4
MUSICBRAINZ_PAGE = 100
MAX_ALBUM_PAGES = 5
ABOUT_LETTERS = 420
KEEP_SECONDS = 30 * 86400
RETRY_SECONDS = 60
LOOK_SECONDS = 10
RECENT_PLAYS = 5
WIKI_LICENCE = "CC BY-SA 4.0"
ARTIST_ID = re.compile(r"[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}")
ENTITY_URL = re.compile(r"https?://www\.wikidata\.org/wiki/(Q[1-9][0-9]*)")
LANGUAGE = re.compile(r"[a-z]{2,3}")
VIDEO_ID = re.compile(r"[A-Za-z0-9_-]{11}")
SENTENCE_END = re.compile(r"[.!?。](?=\s|$)")

# A song's number and its video. A song picked on another service borrows the video that
# the station keeps for the same recording.
SONG = """COALESCE(l.isrc, t.isrc) AS isrc,
    CASE WHEN t.source='youtube' THEN t.id ELSE
        (SELECT MIN(o.track_id) FROM recording_links o JOIN tracks y ON y.id=o.track_id
         WHERE o.recording_key=l.recording_key AND y.source='youtube')
    END AS video"""
SONG_TABLES = "segments s JOIN tracks t ON t.id=s.track_id LEFT JOIN recording_links l ON l.track_id=t.id"

type Fetch = Callable[[str], dict | list | None]
type FetchPicture = Callable[[str], "Picture | None"]


class Unanswered(Exception):
    """An outside service did not answer. Its silence says nothing about the song."""


@dataclass(frozen=True, slots=True)
class Picture:
    kind: str
    body: bytes


@dataclass(frozen=True, slots=True)
class Song:
    """A queued song and what identifies it outside the station."""
    video: str | None
    isrc: str | None

    @classmethod
    def of(cls, row: sqlite3.Row) -> Song:
        video = row["video"]
        return cls(video if video and VIDEO_ID.fullmatch(video) else None, normalize_isrc(row["isrc"]))


def fetch_json(url: str) -> dict | list | None:
    return _http_get_json_sync(url, timeout=8.0, no_page=(404,))


def fetch_picture(url: str) -> Picture | None:
    """None when the service has no such picture."""
    where = urlsplit(url)
    if where.scheme != "https" or where.hostname not in PICTURE_HOSTS:
        return None
    try:
        request = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
        with _NO_REDIRECT_OPENER.open(request, timeout=8.0) as resp:
            body = resp.read(MAX_PICTURE_BYTES + 1)
    except urllib.error.HTTPError as exc:
        if exc.code == 404:
            return None
        raise Unanswered(where.hostname) from exc
    except (OSError, HTTPException) as exc:
        raise Unanswered(where.hostname) from exc
    kind = next((name for start, name in PICTURE_KINDS if body.startswith(start)), None)
    if body[:4] == b"RIFF" and body[8:12] == b"WEBP":
        kind = "image/webp"
    return Picture(kind, body) if kind and len(body) <= MAX_PICTURE_BYTES else None


def _ask(fetch: Fetch, url: str, **query: str | int) -> dict:
    found = fetch(f"{url}?{urlencode(query)}")
    if not isinstance(found, dict):
        raise Unanswered(urlsplit(url).hostname)
    return found


def performer(fetch: Fetch, isrc: str) -> str | None:
    """The artist credited first on this recording number. A number that MusicBrainz
    gives to different artists names nobody."""
    found = _ask(fetch, f"{MUSICBRAINZ}/isrc/{isrc}", inc="artist-credits", fmt="json")
    first = {one["artist-credit"][0]["artist"]["id"] for one in found.get("recordings", ()) if one.get("artist-credit")}
    only = first.pop() if len(first) == 1 else ""
    return only if ARTIST_ID.fullmatch(only) else None


def albums(fetch: Fetch, artist: str) -> list[dict]:
    """Studio albums, oldest first. A list cut short would pass for the whole work, so
    an artist with more than MAX_ALBUM_PAGES pages of releases gets none."""
    groups: list[dict] = []
    for _ in range(MAX_ALBUM_PAGES):
        page = _ask(fetch, f"{MUSICBRAINZ}/release-group", artist=artist, type="album",
                    limit=MUSICBRAINZ_PAGE, offset=len(groups), fmt="json")
        groups += page["release-groups"]
        if len(groups) >= page["release-group-count"]:
            break
        if not page["release-groups"]:
            return []
    else:
        return []
    studio = [one for one in groups if one.get("primary-type") == "Album" and not one.get("secondary-types")
              and re.match(r"\d{4}", one.get("first-release-date") or "")]
    return [{"title": one["title"], "year": int(one["first-release-date"][:4])}
            for one in sorted(studio, key=lambda one: one["first-release-date"])]


def opening(text: str, limit: int = ABOUT_LETTERS) -> str:
    """The first paragraph, cut after a whole sentence."""
    first = " ".join(text.strip().split("\n", 1)[0].split())
    if len(first) <= limit:
        return first
    ends = [found.end() for found in SENTENCE_END.finditer(first) if found.end() <= limit]
    return first[:ends[-1]] if ends else first[:limit].rsplit(" ", 1)[0] + "…"


def _photo(fetch: Fetch, wiki: str, name: str) -> dict | None:
    """Only show a picture when we can credit its maker and name its licence."""
    page = _ask(fetch, wiki, action="query", prop="imageinfo", iiprop="url|extmetadata", iiurlwidth=PHOTO_WIDTH,
                iiextmetadatafilter="Artist|LicenseShortName|NonFree", titles=f"File:{name}",
                format="json", formatversion=2)["query"]["pages"][0]
    if not page.get("imageinfo"):
        return None
    info = page["imageinfo"][0]
    metadata = info.get("extmetadata")
    if not isinstance(metadata, dict):
        return None
    non_free = metadata.get("NonFree", {})
    if not isinstance(non_free, dict) or non_free.get("value"):
        return None
    said = {key: " ".join(unescape(re.sub(r"<[^>]*>", " ", value)).split())
            for key, item in metadata.items()
            if isinstance(item, dict) and isinstance(value := item.get("value"), str)}
    if not said.get("Artist") or not said.get("LicenseShortName"):
        return None
    return {"url": info["thumburl"], "source": info["descriptionurl"],
            "credit": f"{said['Artist'][:120]} · {said['LicenseShortName']}"}


def about(fetch: Fetch, entity: str, languages: tuple[str, ...]) -> dict | None:
    """The opening of the artist's Wikipedia page in the first language that has one."""
    links = _ask(fetch, WIKIDATA, action="wbgetentities", ids=entity, props="sitelinks",
                 sitefilter="|".join(f"{one}wiki" for one in languages),
                 format="json")["entities"][entity].get("sitelinks", {})
    language = next((one for one in languages if f"{one}wiki" in links), None)
    if language is None:
        return None
    wiki = f"https://{language}.wikipedia.org/w/api.php"
    page = _ask(fetch, wiki, action="query", prop="extracts|pageimages|info", exintro=1, explaintext=1,
                piprop="name", pilicense="free", inprop="url", titles=links[f"{language}wiki"]["title"],
                format="json", formatversion=2)["query"]["pages"][0]
    if not (page.get("extract") or "").strip():
        return None
    return {"text": opening(page["extract"]), "source": page["fullurl"], "licence": WIKI_LICENCE,
            "photo": _photo(fetch, wiki, page["pageimage"]) if page.get("pageimage") else None}


def artist_notes(fetch: Fetch, artist: str, languages: tuple[str, ...]) -> dict:
    who = _ask(fetch, f"{MUSICBRAINZ}/artist/{artist}", inc="url-rels", fmt="json")
    found = [ENTITY_URL.fullmatch(one["url"]["resource"]) for one in who.get("relations", ())
             if one.get("type") == "wikidata" and not one.get("ended")]
    entity = found[0][1] if len(found) == 1 and found[0] else None
    return {"name": who["name"], "about": about(fetch, entity, languages) if entity else None,
            "albums": albums(fetch, artist)}


def picture_key(url: str) -> str:
    return hashlib.sha256(url.encode()).hexdigest()


def picture_path(key: str) -> str:
    return f"/notes/pictures/{key}"


def cover_url(video: str) -> str:
    # The one size without black bars that every video has.
    return f"https://i.ytimg.com/vi/{video}/mqdefault.jpg"


def paced(fetch: Fetch, *, sleep: Callable[[float], None] = time.sleep,
          clock: Callable[[], float] = time.monotonic) -> Fetch:
    """Keeps MusicBrainz requests a gap apart, and asks again when it is busy. Only one
    thread calls it at a time."""
    last = float("-inf")

    def ask(url: str) -> dict | list | None:
        nonlocal last
        if not url.startswith(MUSICBRAINZ):
            return fetch(url)
        for _ in range(MUSICBRAINZ_TRIES):
            sleep(max(0.0, last + MUSICBRAINZ_GAP_SECONDS - clock()))
            last = clock()
            if (found := fetch(url)) is not None:
                return found
        return None

    return ask


class NotesShelf:
    """What the outside services answered, kept beside the station's settings. Each
    call opens its own connection, because calls come from several threads."""

    def __init__(self, path: Path):
        self.path = path

    @contextmanager
    def _open(self) -> Iterator[sqlite3.Connection]:
        with closing(sqlite3.connect(self.path, timeout=10.0)) as db, db:
            db.execute("""CREATE TABLE IF NOT EXISTS answers (
                key TEXT PRIMARY KEY, body TEXT NOT NULL, kept_at REAL NOT NULL)""")
            db.execute("""CREATE TABLE IF NOT EXISTS pictures (
                key TEXT PRIMARY KEY, kind TEXT NOT NULL, body BLOB NOT NULL, kept_at REAL NOT NULL)""")
            yield db

    def answers(self, keys: list[str], since: float) -> dict:
        """The kept answers by key. A service that had nothing left a None."""
        with self._open() as db:
            return {key: json.loads(body) for key, body in db.execute(
                "SELECT key, body FROM answers WHERE key IN (SELECT value FROM json_each(?)) AND kept_at > ?",
                (json.dumps(keys), since))}

    def keep(self, key: str, body: object, at: float) -> None:
        with self._open() as db:
            db.execute("INSERT OR REPLACE INTO answers VALUES (?,?,?)", (key, json.dumps(body, ensure_ascii=False), at))

    def keep_picture(self, url: str, picture: Picture, at: float) -> str:
        key = picture_key(url)
        with self._open() as db:
            db.execute("INSERT OR REPLACE INTO pictures VALUES (?,?,?,?)", (key, picture.kind, picture.body, at))
        return key

    def picture(self, key: str) -> Picture | None:
        with self._open() as db:
            row = db.execute("SELECT kind, body FROM pictures WHERE key=?", (key,)).fetchone()
        return Picture(*row) if row else None

    def forget(self, before: float) -> None:
        with self._open() as db:
            for table in ("answers", "pictures"):
                db.execute(f"DELETE FROM {table} WHERE kept_at <= ?", (before,))


def songs_ahead(db: sqlite3.Connection) -> list[Song]:
    """Songs on the air or in a queue, the ones on the air first."""
    rows = db.execute(
        f"""SELECT {SONG} FROM {SONG_TABLES}
            WHERE s.status IN ('queued', 'playing') AND s.kind='track'
            ORDER BY s.status='playing' DESC, s.created_at""").fetchall()
    return list(dict.fromkeys(map(Song.of, rows)))


def look_up(shelf: NotesShelf, song: Song, languages: tuple[str, ...], now: float, *,
            fetch: Fetch, pictures: FetchPicture) -> None:
    """Asks for what the shelf does not have yet. Raises Unanswered where a service was silent."""
    since = now - KEEP_SECONDS

    def known[T](key: str, find: Callable[[], T]) -> T:
        kept = shelf.answers([key], since)
        if key not in kept:
            kept[key] = find()
            shelf.keep(key, kept[key], now)
        return kept[key]

    def picture(url: str) -> str | None:
        found = pictures(url)
        return shelf.keep_picture(url, found, now) if found else None

    def notes(artist: str) -> dict:
        found = artist_notes(fetch, artist, languages)
        if (story := found["about"]) and (photo := story["photo"]):
            key = picture(photo.pop("url"))
            story["photo"] = {**photo, "key": key} if key else None
        return found

    if video := song.video:
        known(f"cover:{video}", lambda: picture(cover_url(video)))
    if (isrc := song.isrc) and (artist := known(f"isrc:{isrc}", lambda: performer(fetch, isrc))):
        known(f"artist:{artist}", lambda: notes(artist))


def covers(path: Path, shelf: NotesShelf, segments: list[str], now: float) -> dict[str, str]:
    """The address of each song's cover, for the segments that have one."""
    with archive(path) as db:
        rows = db.execute(f"SELECT s.id, {SONG} FROM {SONG_TABLES} WHERE s.id IN (SELECT value FROM json_each(?))",
                          (json.dumps(segments),)).fetchall()
    asked = {row["id"]: f"cover:{video}" for row in rows if (video := Song.of(row).video)}
    if not asked:
        return {}
    try:
        kept = shelf.answers(list(set(asked.values())), now - KEEP_SECONDS)
    except (sqlite3.DatabaseError, json.JSONDecodeError) as error:
        # The playlist and replay come from the station archive. Only the
        # optional artwork depends on the separate notes database.
        LOG.warning("Cannot read cover artwork from the notes shelf: %s", error)
        return {}
    return {segment: picture_path(kept[key]) for segment, key in asked.items() if kept.get(key)}


def read(path: Path, shelf: NotesShelf | None, segment: str, *, since: float, now: float) -> tuple[str, dict] | None:
    """The channel a song aired on, and what there is to read about it."""
    with archive(path) as db:
        row = db.execute(
            f"""SELECT s.channel, s.started_at, t.artist, t.title, {SONG} FROM {SONG_TABLES}
                WHERE s.id=? AND s.kind='track' AND s.started_at >= ?""", (segment, since)).fetchone()
        if row is None:
            return None
        said = db.execute(
            f"""SELECT s.speaker_name AS speaker, s.text FROM track_intros i JOIN segments s ON s.id=i.intro_segment_id
                 WHERE i.track_segment_id=:segment AND s.speaker != 'station' AND {SPOKEN}""",
            {"segment": segment, "since": since}).fetchone()
        plays = db.execute(
            """SELECT t.title, s.started_at FROM tracks t JOIN segments s ON s.channel=? AND s.track_id=t.id
                WHERE t.artist=? AND s.kind='track' AND s.status='finished' AND s.started_at < ?
                ORDER BY s.started_at DESC""", (row["channel"], row["artist"], row["started_at"])).fetchall()
    song = Song.of(row)
    cover = who = artist = None
    if shelf:
        kept = shelf.answers([f"cover:{song.video}", f"isrc:{song.isrc}"], now - KEEP_SECONDS)
        cover, who = kept.get(f"cover:{song.video}"), kept.get(f"isrc:{song.isrc}")
    if shelf and who:
        artist = shelf.answers([f"artist:{who}"], now - KEEP_SECONDS).get(f"artist:{who}")
    if artist and artist["about"] and (photo := artist["about"]["photo"]):
        photo["url"] = picture_path(photo.pop("key"))
    return row["channel"], {
        "segment": segment, "title": row["title"], "performer": row["artist"], "cover": picture_path(cover) if cover else None,
        "story": dict(said) if said else None, "artist": artist,
        "plays": {"count": len(plays), "recent": [dict(one) for one in plays[:RECENT_PLAYS]]},
    }


async def notes_loop(db: sqlite3.Connection, shelf: NotesShelf, *, languages: Callable[[], tuple[str, ...]],
                     clock: Callable[[], float], fetch: Fetch = fetch_json,
                     pictures: FetchPicture = fetch_picture) -> None:
    """Reads ahead of the queue, one song at a time."""
    ask = paced(fetch)
    # When each queued song may be asked about again. Leaving the queue forgets it.
    settled: dict[Song, float] = {}
    await asyncio.to_thread(shelf.forget, clock() - KEEP_SECONDS)
    while True:
        songs = songs_ahead(db)
        settled = {song: until for song, until in settled.items() if song in songs}
        for song in songs:
            now = clock()
            if settled.get(song, 0.0) > now:
                continue
            settled[song] = float("inf")
            try:
                await asyncio.to_thread(look_up, shelf, song, languages(), now, fetch=ask, pictures=pictures)
            except Unanswered as exc:
                settled[song] = now + RETRY_SECONDS
                LOG.info("Song notes: %s did not answer. Asking again in %d s.", exc, RETRY_SECONDS)
            except sqlite3.OperationalError as exc:
                settled[song] = now + RETRY_SECONDS
                LOG.warning("Song notes could not be kept (%s). Trying again in %d s.", exc, RETRY_SECONDS)
            except (KeyError, IndexError, TypeError, ValueError) as exc:
                LOG.warning("Song notes: an answer had an unknown shape (%s).", type(exc).__name__)
        await asyncio.sleep(LOOK_SECONDS)


def reading_languages(station_language: str) -> tuple[str, ...]:
    """The station's language first, then English."""
    own = station_language.split("-", 1)[0].lower()
    return tuple(dict.fromkeys((own, "en") if LANGUAGE.fullmatch(own) else ("en",)))
