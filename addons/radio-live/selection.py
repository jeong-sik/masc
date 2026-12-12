"""A shelf of official, individually selectable videos. It never runs a playlist."""

from dataclasses import asdict, dataclass
import json
from pathlib import Path
import re
import secrets
from urllib.parse import parse_qs, urlsplit

from microphone import spoken
from radio_plan import exact, plain

VIDEO = re.compile(r"[A-Za-z0-9_-]{11}")


def video_id(value):
    """Return only an ID. Never make a server request to a listener URL."""
    if not isinstance(value, str) or len(value) > 2048:
        return None
    if VIDEO.fullmatch(value):
        return value
    try:
        url = urlsplit(value)
    except ValueError:
        return None
    if url.scheme != "https":
        return None
    if url.netloc == "youtu.be":
        video = url.path[1:]
    elif url.netloc in ("www.youtube.com", "music.youtube.com", "youtube.com", "m.youtube.com") and url.path == "/watch":
        values = parse_qs(url.query).get("v", [])
        if len(values) != 1:
            return None
        video = values[0]
    else:
        return None
    return video if VIDEO.fullmatch(video) else None


def normalize(text):
    return "".join(c for c in text.casefold() if c.isalnum())


@dataclass(frozen=True)
class Song:
    video: str
    artist: str
    title: str
    seconds: int
    tags: tuple[str, ...]
    source: str
    channel: str

    @classmethod
    def read(cls, row):
        exact(row, cls.__annotations__)
        if (not isinstance(row["video"], str) or not VIDEO.fullmatch(row["video"])
                or type(row["seconds"]) is not int or not 0 < row["seconds"] < 7200
                or not isinstance(row["tags"], list) or not 0 < len(row["tags"]) <= 8):
            raise ValueError("Invalid or unmeasured music video")
        artist, title = spoken(row["artist"], 86), spoken(row["title"], 96)
        if not normalize(artist) or not normalize(title) or any(c in artist + title for c in "{}"):
            raise ValueError("Use a public artist and song title")
        channel = plain(row["channel"], 100)
        if row["source"] != "external-youtube" or not normalize(channel):
            raise ValueError("Only curated external music is enabled")
        return cls(row["video"], artist, title, row["seconds"], tuple(spoken(t, 24) for t in row["tags"]),
                   row["source"], channel)

    def public(self):
        return {**asdict(self), "url": "https://www.youtube.com/watch?v=" + self.video}

    def candidate(self, requests):
        return {"id": self.video, "artist": self.artist, "title": self.title, "tags": list(self.tags),
                "seconds": self.seconds, "requests": requests}


class Library:
    def __init__(self, source=None):
        path = source or Path(__file__).with_name("library.json")
        rows = json.loads(path.read_bytes())
        if not isinstance(rows, list) or not rows:
            raise ValueError("Add at least one verified official music video")
        self.songs = {}
        seen = set()
        for row in rows:
            track = Song.read(row)
            key = (normalize(track.artist), normalize(track.title))
            if track.video in self.songs or key in seen:
                raise ValueError("Duplicate title or video")
            self.songs[track.video] = track
            seen.add(key)

    def find(self, query, limit=12):
        query = plain(query, 160)
        if (key := video_id(query)) in self.songs:
            return [self.songs[key].public()]
        terms = [normalize(q) for q in query.split() if normalize(q)]
        if not terms:
            return []
        matches = []
        for song in self.songs.values():
            text = normalize(" ".join((song.artist, song.title, *song.tags)))
            if all(q in text for q in terms):
                matches.append(song.public())
        return matches[:limit]

    def choices(self, *, previous, requests, blocked, remaining, randomizer=None):
        """Offer current requests and a fresh sample. Only the booked DJ selects a record."""
        played = set(previous)
        available = [track for track in self.songs.values()
                     if track.video not in played and track.video not in blocked
                     and track.seconds <= remaining]
        rng = randomizer or secrets.SystemRandom()
        rng.shuffle(available)
        # Include requests first. The order of equally popular choices is independent of airtime.
        available.sort(key=lambda t: requests.get(t.video, 0), reverse=True)
        pool = available[:24]
        return [song.candidate(requests.get(song.video, 0)) for song in pool]
