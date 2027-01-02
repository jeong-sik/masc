"""Read retained artwork for listeners without requesting outside services."""

from __future__ import annotations

from collections.abc import Iterator
from contextlib import closing, contextmanager
from dataclasses import dataclass
import hashlib
import json
import logging
from pathlib import Path
import re
import sqlite3

LOG = logging.getLogger("radio.song_notes")

VIDEO_ID = re.compile(r"[A-Za-z0-9_-]{11}")
KEEP_SECONDS = 30 * 86400
MAX_PICTURE_BYTES = 400 * 1024
PICTURE_KINDS = ((b"\xff\xd8\xff", "image/jpeg"), (b"\x89PNG\r\n\x1a\n", "image/png"),
                 (b"GIF87a", "image/gif"), (b"GIF89a", "image/gif"))


@dataclass(frozen=True, slots=True)
class Song:
    video: str | None
    isrc: str | None


@dataclass(frozen=True, slots=True)
class Picture:
    kind: str
    body: bytes


def picture_from_bytes(body: bytes) -> Picture | None:
    kind = next((name for start, name in PICTURE_KINDS if body.startswith(start)), None)
    if body[:4] == b"RIFF" and body[8:12] == b"WEBP":
        kind = "image/webp"
    return Picture(kind, body) if kind and len(body) <= MAX_PICTURE_BYTES else None


def cover_url(video: str) -> str:
    return f"https://i.ytimg.com/vi/{video}/mqdefault.jpg"


def picture_key(url: str) -> str:
    return hashlib.sha256(url.encode()).hexdigest()


def picture_path(key: str) -> str:
    return f"/notes/pictures/{key}"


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
        # The researcher owns creation, expiration and publication.
        uri = self.path.absolute().as_uri() + "?mode=ro"
        with closing(sqlite3.connect(uri, uri=True, timeout=10.0)) as db, db:
            yield db

    def artwork(self, videos: set[str], isrc: str | None, now: float) -> tuple[dict[str, str], dict | None]:
        if (not videos and not isrc) or not self.path.exists():
            return {}, None
        try:
            with self._open() as db:
                db.execute("BEGIN")
                return _artwork(db, videos, isrc, now - KEEP_SECONDS)
        except (sqlite3.DatabaseError, json.JSONDecodeError, KeyError, TypeError) as error:
            # The station's own credit and introduction are in its air log.
            LOG.warning("Cannot read song artwork from the notes shelf: %s", error)
            return {}, None

    def picture(self, key: str, now: float) -> tuple[Picture, float] | None:
        if not self.path.exists():
            return None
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
