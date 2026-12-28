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
from replay import LINKED_VIDEO, LINKS, MATCHING_TRACK, PLAYED_TRACK, SPOKEN, archive
from song_sources import (MAX_PICTURE_BYTES, Fetch, FetchPicture, Picture, artist_notes, cover_url,
                          picture_from_bytes, recording, song_story)

LOG = logging.getLogger("radio.song_notes")

VIDEO_ID = re.compile(r"[A-Za-z0-9_-]{11}")
KEEP_SECONDS = 30 * 86400
RECENT_PLAYS = 5
# A song's number and its video. A song picked on another service borrows the video that
# the station keeps for the same recording.
SONG = f"COALESCE(l.isrc, t.isrc) AS isrc, {LINKED_VIDEO} AS video"
SONG_TABLES = f"segments s JOIN tracks t ON t.id=s.track_id {LINKS}"
AIRED_SONGS = f"segments s JOIN track_air_credits c ON c.segment_id=s.id {MATCHING_TRACK} {LINKS}"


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


def covers(path: Path, shelf: NotesShelf, segments: list[str], now: float) -> dict[str, str]:
    """The address of each song's cover, for the segments that have one."""
    with archive(path) as db:
        rows = db.execute(
            f"SELECT s.id, {SONG} FROM {AIRED_SONGS} WHERE {PLAYED_TRACK} AND s.id IN (SELECT value FROM json_each(?))",
            (json.dumps(segments),)).fetchall()
    asked = {row["id"]: video for row in rows if (video := Song.of(row).video)}
    images, _ = shelf.artwork(set(asked.values()), None, now)
    return {segment: images[video] for segment, video in asked.items() if video in images}


def replay_covers(path: Path, shelf: NotesShelf, channel: str, programme: str, *,
                  since: float, now: float) -> dict[str, str]:
    """Only collect pictures here. The archive supplies speech after this I/O."""
    with archive(path) as db:
        rows = db.execute(
            f"""SELECT {LINKED_VIDEO} AS video FROM {AIRED_SONGS}
                WHERE s.channel=? AND s.programme_key=? AND s.started_at>=? AND {PLAYED_TRACK}""",
            (channel, programme, since))
        videos = {video for (video,) in rows if video and VIDEO_ID.fullmatch(video)}
    if not videos:
        return {}
    images, _ = shelf.artwork(videos, None, now)
    return images


@dataclass(frozen=True, slots=True)
class Artwork:
    song: Song
    cover: str | None
    artist: dict | None


def _airing(db: sqlite3.Connection, segment: str, since: float) -> sqlite3.Row | None:
    return db.execute(
        f"""SELECT s.channel, s.start_seq, c.artist, c.title, {SONG} FROM {AIRED_SONGS}
            WHERE s.id=? AND {PLAYED_TRACK} AND s.started_at >= ?""", (segment, since)).fetchone()


def artwork(path: Path, shelf: NotesShelf, segment: str, *, since: float, now: float) -> Artwork | None:
    with archive(path) as db:
        row = _airing(db, segment, since)
    if row is None:
        return None
    song = Song.of(row)
    images, artist = shelf.artwork({song.video} if song.video else set(), song.isrc, now)
    return Artwork(song, images.get(song.video) if song.video else None, artist)


def read(path: Path, segment: str, *, since: float, material: Artwork | None) -> tuple[str, dict] | None:
    """The channel a song aired on, and what there is to read about it."""
    with archive(path) as db:
        row = _airing(db, segment, since)
        if row is None:
            return None
        # The sequence orders actual starts even when the station clock went back.
        said = db.execute(
            f"""SELECT s.speaker_name AS speaker, s.text FROM track_intros i JOIN segments s ON s.id=i.intro_segment_id
                 WHERE i.track_segment_id=:segment AND s.channel=:channel AND s.start_seq<:sequence
                   AND s.speaker NOT IN ('', 'station') AND {SPOKEN}""",
            {"segment": segment, "since": since, "channel": row["channel"], "sequence": row["start_seq"]}).fetchone()
        plays = db.execute(
            """SELECT c.title, s.started_at, COUNT(*) OVER () AS total
                 FROM segments s JOIN track_air_credits c ON c.segment_id=s.id
                WHERE s.channel=? AND c.artist=? AND s.kind='track' AND s.status='finished'
                  AND s.start_seq>0 AND s.start_seq<? AND s.started_at IS NOT NULL
                ORDER BY s.start_seq DESC LIMIT ?""",
            (row["channel"], row["artist"], row["start_seq"], RECENT_PLAYS)).fetchall()
    current = material if material and material.song == Song.of(row) else None
    return row["channel"], {
        "segment": segment, "title": row["title"], "performer": row["artist"],
        "cover": current.cover if current else None,
        "story": dict(said) if said else None, "artist": current.artist if current else None,
        "plays": {"count": plays[0]["total"] if plays else 0,
                  "recent": [{"title": one["title"], "started_at": one["started_at"]} for one in plays]},
    }
