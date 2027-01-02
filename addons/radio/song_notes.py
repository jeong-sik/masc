"""What a listener can read about a song: its host's words, its artist and its cover.

The host's words and past plays come from the station's own records. The rest comes
from the services in song_sources, which the station asks itself (see song_cards). A
listener's page only reads what is already kept here, so no listener reaches those
services.
"""

from __future__ import annotations

from collections.abc import Callable, Iterator
from contextlib import closing, contextmanager
from dataclasses import dataclass
import hashlib
import json
import logging
from pathlib import Path
import re
import sqlite3

from models import normalize_isrc
from song_sources import (MAX_PICTURE_BYTES, Fetch, FetchPicture, Picture, artist_notes, cover_url,
                          picture_from_bytes, recording, song_story)

LOG = logging.getLogger("radio.song_notes")

VIDEO_ID = re.compile(r"[A-Za-z0-9_-]{11}")
KEEP_SECONDS = 30 * 86400
# A song's number and its video. A song picked on another service borrows the video that
# the station keeps for the same recording.
LINKS = "LEFT JOIN recording_links l ON l.track_id=t.id"
LINKED_VIDEO = """CASE WHEN t.source='youtube' THEN t.id ELSE
        (SELECT MIN(o.track_id) FROM recording_links o JOIN tracks y ON y.id=o.track_id
         WHERE o.recording_key=l.recording_key AND y.source='youtube')
    END"""
SONG = f"COALESCE(l.isrc, t.isrc) AS isrc, {LINKED_VIDEO} AS video"
SONG_TABLES = f"segments s JOIN tracks t ON t.id=s.track_id {LINKS}"


@dataclass(frozen=True, slots=True)
class Song:
    """A queued song and what identifies it outside the station."""
    video: str | None
    isrc: str | None

    @classmethod
    def of(cls, row: sqlite3.Row) -> Song:
        video = row["video"]
        return cls(video if video and VIDEO_ID.fullmatch(video) else None, normalize_isrc(row["isrc"]))


def picture_key(url: str) -> str:
    return hashlib.sha256(url.encode()).hexdigest()


def picture_path(key: str) -> str:
    return f"/notes/pictures/{key}"


@dataclass(frozen=True, slots=True)
class _Answer[T]:
    value: T
    picture: tuple[str, Picture] | None = None


def _retained(db: sqlite3.Connection, keys: list[str], since: float) -> dict[str, tuple[str, float]]:
    return {key: (body, at + KEEP_SECONDS) for key, body, at in db.execute(
        "SELECT key, body, kept_at FROM answers WHERE key IN (SELECT value FROM json_each(?)) AND kept_at > ?",
        (json.dumps(keys), since))}


def _artwork(db: sqlite3.Connection, videos: set[str], isrc: str | None, since: float) -> tuple[dict[str, str], dict | None]:
    """One snapshot for the references, their answers and the pictures still on the shelf."""
    keys = [f"cover:{video}" for video in videos]
    if isrc:
        keys.append(f"recording:{isrc}")
    answers = {key: json.loads(body) for key, (body, _) in _retained(db, keys, since).items()}
    covers = {video: key for video in videos if (key := answers.get(f"cover:{video}")) is not None}
    if any(key != picture_key(cover_url(video)) for video, key in covers.items()):
        raise sqlite3.DataError("The cover does not belong to this recording")
    recording = answers.get(f"recording:{isrc}") if isrc else None
    artist = None
    if recording is not None and (who := recording["artist"]):
        name = f"performer:{who}"
        if saved := _retained(db, [name], since).get(name):
            artist = json.loads(saved[0])

    wanted = list(covers.values())
    about = artist["about"] if artist else None
    photo = about["photo"] if about else None
    if photo:
        wanted.append(photo["key"])
    present = {key for (key,) in db.execute(
        """SELECT key FROM pictures WHERE key IN (SELECT value FROM json_each(?))
           AND kept_at>? AND length(body) BETWEEN 1 AND ?""", (json.dumps(wanted), since, MAX_PICTURE_BYTES))}
    shown = None
    if photo and photo["key"] in present and isinstance(photo["credit"], str) and photo["credit"].strip():
        shown = {"source": photo["source"], "credit": photo["credit"], "url": picture_path(photo["key"])}
    if about is not None:
        about = {"text": about["text"], "source": about["source"], "licence": about["licence"], "photo": shown}
    profile = None
    if artist is not None:
        albums = [{"title": album["title"], "year": album["year"]} for album in artist["albums"]]
        profile = {"name": artist["name"], "about": about, "albums": albums}
    return {video: picture_path(key) for video, key in covers.items() if key in present}, profile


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

    def retained(self, keys: list[str], since: float) -> dict[str, tuple[str, float]]:
        """Each saved reply, including a JSON null, expires from its own write time."""
        with self._open() as db:
            return _retained(db, keys, since)

    def artwork(self, videos: set[str], isrc: str | None, now: float) -> tuple[dict[str, str], dict | None]:
        if not videos and not isrc:
            return {}, None
        try:
            with self._open() as db:
                db.execute("BEGIN")
                return _artwork(db, videos, isrc, now - KEEP_SECONDS)
        except (sqlite3.DatabaseError, json.JSONDecodeError, KeyError, TypeError) as error:
            # The station's own credit and introduction are in its air log.
            LOG.warning("Cannot read song artwork from the notes shelf: %s", error)
            return {}, None

    def answers(self, keys: list[str], since: float) -> dict:
        """The kept answers by key. A service that had nothing left a None."""
        return {key: json.loads(body) for key, (body, _) in self.retained(keys, since).items()}

    def keep(self, key: str, answer: _Answer[object], at: float) -> None:
        """Publish an answer and its picture in one transaction, after both service calls."""
        body = json.dumps(answer.value, ensure_ascii=False, allow_nan=False)
        with self._open() as db:
            if answer.picture:
                address, picture = answer.picture
                db.execute("INSERT OR REPLACE INTO pictures VALUES (?,?,?,?)", (address, picture.kind, picture.body, at))
            db.execute("INSERT OR REPLACE INTO answers VALUES (?,?,?)", (key, body, at))

    def picture(self, key: str, now: float) -> tuple[Picture, float] | None:
        with self._open() as db:
            row = db.execute("SELECT kind, body, kept_at FROM pictures WHERE key=? AND kept_at>? AND length(body)<=?",
                             (key, now - KEEP_SECONDS, MAX_PICTURE_BYTES)).fetchone()
        if row is None:
            return None
        kind, body, at = row
        image = picture_from_bytes(body) if isinstance(body, bytes) else None
        if image is None or image.kind != kind:
            raise sqlite3.DataError("The stored song picture does not match its media type")
        return image, at + KEEP_SECONDS

    def forget(self, before: float) -> None:
        with self._open() as db:
            for table in ("answers", "pictures"):
                db.execute(f"DELETE FROM {table} WHERE kept_at <= ?", (before,))


def look_up(shelf: NotesShelf, song: Song, languages: tuple[str, ...], now: float, *,
            fetch: Fetch, pictures: FetchPicture) -> float | None:
    """Ask for missing answers and return the first expiry, or None for a song without a lookup key."""
    since = now - KEEP_SECONDS
    expiries: list[float] = []

    def known[T](key: str, find: Callable[[], _Answer[T]]) -> T:
        if saved := shelf.retained([key], since).get(key):
            body, expires = saved
            expiries.append(expires)
            return json.loads(body)
        answer = find()
        shelf.keep(key, answer, now)
        expiries.append(now + KEEP_SECONDS)
        return answer.value

    def illustrated[T](url: str, value: Callable[[str | None], T]) -> _Answer[T]:
        found = pictures(url)
        if found is None:
            return _Answer(value(None))
        key = picture_key(url)
        return _Answer(value(key), (key, found))

    def notes(artist: str) -> _Answer[dict]:
        found = artist_notes(fetch, artist, languages)
        story = found["about"]
        if not story or not story["photo"]:
            return _Answer(found)
        photo = story["photo"]

        def credited(key: str | None) -> dict:
            shown = {"source": photo["source"], "credit": photo["credit"], "key": key} if key else None
            return {**found, "about": {**story, "photo": shown}}

        return illustrated(photo["url"], credited)

    if video := song.video:
        known(f"cover:{video}", lambda: illustrated(cover_url(video), lambda key: key))
    if isrc := song.isrc:
        made = known(f"recording:{isrc}", lambda: _Answer(recording(fetch, isrc)))
        if work := made["work"]:
            known(f"work:{work}", lambda: _Answer(song_story(fetch, work, languages)))
        if artist := made["artist"]:
            known(f"performer:{artist}", lambda: notes(artist))
    return min(expiries, default=None)
