"""Station-day song identity for scheduling. Never grants access to a recording."""

from __future__ import annotations

from dataclasses import dataclass
from typing import TYPE_CHECKING

if TYPE_CHECKING:
    from models import StationConfig
    from station_breaks import StationBreaks
    from store import RadioStore


@dataclass(frozen=True)
class SongUse:
    catalog: frozenset[str]
    originals: frozenset[str]


def expand(store: RadioStore, station: StationConfig, tracks: set[str], originals: set[str]) -> SongUse:
    """Follow station equivalences and shared credits in both directions."""
    seen: set[str] = set()
    sources = set(originals)
    pending = set(tracks)
    # Vault IDs address the source bytes. A local path ID needs its station pin.
    for source in sources:
        pending.add(f"vault:{source}")
    groups = [set(group.tracks).union(f"vault:{pin}" for pin in group.local_sha256.values())
              for group in station.recordings]
    while pending:
        seen.update(pending)
        more = store.same_song_ids(pending)
        for group in groups:
            if not pending.isdisjoint(group):
                more.update(group)
        pending = more - seen
    sources.update(track.removeprefix("vault:") for track in seen if track.startswith("vault:"))
    return SongUse(frozenset(seen), frozenset(sources))


def used_today(store: RadioStore, station: StationConfig, reel: StationBreaks | None,
               channel: str, now: float, *, reserved: set[str] | None = None) -> SongUse:
    start, end = station.broadcast_day(now)
    tracks = store.aired_tracks(channel, start, end)
    music = store.station_music_since(channel, start, end, now)
    if reserved is not None:
        tracks.update(reserved)
        tracks.update(store.scheduled_tracks(channel))
        if intro := store.announced_original(channel, now):
            music.append(intro)
    originals, files = set(), set()
    for filename, source in music:
        files.add(filename)
        # Resolve a pre-upgrade play by its exact approved audio digest.
        clip = reel.by_filename.get(filename) if reel else None
        source = source or (clip.original_sha256 if clip else None)
        if source:
            originals.add(source)
    songs = expand(store, station, tracks, originals)
    return SongUse(songs.catalog, songs.originals.union(files))
