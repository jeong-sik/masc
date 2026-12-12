"""Parse operator-supplied track links without fetching or discovering URLs."""

from dataclasses import dataclass
from enum import StrEnum
import re
from urllib.parse import parse_qs, urlsplit

from protocol import InvalidInput


class Provider(StrEnum):
    YOUTUBE = "youtube"
    APPLE_MUSIC = "apple_music"
    SPOTIFY = "spotify"


@dataclass(frozen=True)
class ProviderTrack:
    provider: Provider
    id: str
    url: str
    spotify_track_uri: str | None = None


YOUTUBE_ID = re.compile(r"[A-Za-z0-9_-]{11}")
APPLE_ID = re.compile(r"[0-9]{1,20}")
SPOTIFY_ITEM = re.compile(r"(?:/intl-[a-z]{2,3}(?:-[A-Za-z0-9]{2,8})*)?/(track|album|playlist|artist)/([A-Za-z0-9]{22})")


def provider_track(raw: str) -> ProviderTrack:
    if not isinstance(raw, str) or len(raw) > 2048 or any(ord(char) <= 32 for char in raw):
        raise InvalidInput("Supply an HTTPS music link from YouTube, Apple Music or Spotify")
    try:
        url = urlsplit(raw)
    except ValueError as error:
        raise InvalidInput("Invalid music link") from error
    if url.scheme != "https" or url.username is not None or url.password is not None:
        raise InvalidInput("Music links must use HTTPS without credentials")
    query = parse_qs(url.query)
    path = url.path.strip("/").split("/")
    if url.netloc in ("youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com", "youtu.be"):
        if url.netloc == "youtu.be" and len(path) == 1:
            video = path[0]
        elif path == ["watch"] and len(query.get("v", [])) == 1:
            video = query["v"][0]
        elif len(path) == 2 and path[0] in ("shorts", "live", "embed"):
            video = path[1]
        else:
            raise InvalidInput("Supply a YouTube video link")
        if YOUTUBE_ID.fullmatch(video):
            return ProviderTrack(Provider.YOUTUBE, video, f"https://www.youtube.com/watch?v={video}")
        raise InvalidInput("Invalid YouTube video ID")
    if url.netloc == "music.apple.com" and len(path) in (3, 4) and re.fullmatch(r"[a-z]{2}", path[0]):
        if path[1] == "song" and "i" not in query:
            song = path[-1]
        elif path[1] == "album" and len(query.get("i", [])) == 1:
            song = query["i"][0]
        else:
            raise InvalidInput("Supply an Apple Music song link")
        if APPLE_ID.fullmatch(song) and APPLE_ID.fullmatch(path[-1]):
            suffix = f"?i={song}" if path[1] == "album" else ""
            return ProviderTrack(Provider.APPLE_MUSIC, song, f"https://music.apple.com{url.path}{suffix}")
        raise InvalidInput("Invalid Apple Music song ID")
    if url.netloc == "open.spotify.com" and (item := SPOTIFY_ITEM.fullmatch(url.path)):
        kind, identifier = item.groups()
        track_uri = f"spotify:track:{identifier}" if kind == "track" else None
        return ProviderTrack(Provider.SPOTIFY, identifier, f"https://open.spotify.com/{kind}/{identifier}", track_uri)
    raise InvalidInput("Supply an HTTPS music link from YouTube, Apple Music or Spotify")
