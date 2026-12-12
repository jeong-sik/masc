"""Operator track catalog shared by personal listening and station playout."""

from dataclasses import dataclass
from datetime import date
from pathlib import Path
import tomllib

from inputs import Refusal, fields, text
from media import Provider, ProviderTrack, provider_track
from protocol import InvalidInput


MEDIA_SUFFIXES = {".aif", ".aiff", ".caf", ".flac", ".m4a", ".mp3", ".wav"}
PAGE_SIZE = 10


@dataclass(frozen=True)
class Track:
    id: str
    title: str
    artist: str
    genre: str
    released_on: date | None
    source: str | ProviderTrack

    def cue(self):
        return {"kind": "music", "title": self.title, "artist": self.artist,
                "provider": self.source.provider if isinstance(self.source, ProviderTrack) else "file"}

    def metadata(self):
        return {"track_id": self.id, "title": self.title, "artist": self.artist,
                "genre": self.genre, "released_on": self.released_on.isoformat() if self.released_on else None,
                "source": self.source.provider if isinstance(self.source, ProviderTrack) else "file"}


class Catalog:
    def __init__(self, path: Path):
        self.path = path
        self.root = path.parent

    def read(self):
        try:
            with self.path.open("rb") as source:
                catalog = fields(tomllib.load(source), ("tracks",))
        except (OSError, ValueError) as error:
            raise Refusal("catalog_unavailable", "Read or repair the operator's track catalog") from error
        if not isinstance(catalog["tracks"], list):
            raise InvalidInput("Catalog tracks must be TOML tables")
        tracks = {}
        for item in catalog["tracks"]:
            item = fields(item, ("id", "title", "artist", "genre"), ("released_on", "file", "url"))
            track_id = text(item["id"], "id", 128)
            if track_id in tracks:
                raise InvalidInput("Catalog track IDs must be unique")
            released = item.get("released_on")
            if released is not None and type(released) is not date:
                raise InvalidInput("released_on must be a TOML local date such as 2026-12-11")
            if ("file" in item) == ("url" in item):
                raise InvalidInput("Each catalog track needs exactly one of file or url")
            if "file" in item:
                relative = Path(text(item["file"], "file"))
                if relative.is_absolute() or relative.suffix.lower() not in MEDIA_SUFFIXES:
                    raise InvalidInput("Catalog file must be a relative audio file")
                source = str(relative)
            else:
                source = playable_url(item["url"])
            tracks[track_id] = Track(track_id, text(item["title"], "title", 180),
                                     text(item["artist"], "artist", 180), text(item["genre"], "genre", 100),
                                     released, source)
        return tracks

    def audio_path(self, track: Track):
        try:
            path = (self.root / track.source).resolve(strict=True)
            if path.is_relative_to(self.root) and path.is_file():
                return path
        except (OSError, RuntimeError):
            pass
        raise Refusal("track_unavailable", f"Track {track.id!r} has no playable file in the catalog directory")

    def page(self, args):
        fields(args, (), ("query", "genre", "offset"))
        query = text(args["query"], "query").casefold() if "query" in args else ""
        genre = text(args["genre"], "genre").casefold() if "genre" in args else None
        offset = args.get("offset", 0)
        if type(offset) is not int or offset < 0:
            raise InvalidInput("offset must be a nonnegative integer")
        tracks = sorted(self.read().values(), key=lambda track: track.released_on or date.min, reverse=True)
        matches = [
            track for track in tracks
            if (genre is None or genre == track.genre.casefold())
            and (query in track.title.casefold() or query in track.artist.casefold())
        ]
        end = offset + PAGE_SIZE
        return {"tracks": [track.metadata() for track in matches[offset:end]],
                "next_offset": end if end < len(matches) else None}


def playable_url(value):
    source = provider_track(value)
    if source.provider is Provider.SPOTIFY and source.spotify_track_uri is None:
        raise InvalidInput("Supply an individual Spotify track link or use radio_link")
    return source
