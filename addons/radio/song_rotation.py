"""Song identity for scheduling. Never grants access to a recording."""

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


def expand(store: RadioStore, station: StationConfig, tracks: set[str], originals: set[str],
           *, replacing: str | None = None) -> SongUse:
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
        if replacing is not None:
            # Drop only the old credit match. A directly aired ID or a
            # station-declared equivalent remains bound to the recording.
            more.discard(replacing)
        for group in groups:
            if not pending.isdisjoint(group):
                more.update(group)
        pending = more - seen
    sources.update(track.removeprefix("vault:") for track in seen if track.startswith("vault:"))
    return SongUse(frozenset(seen), frozenset(sources))


def used_in_rotation(store: RadioStore, station: StationConfig, reel: StationBreaks | None,
                     channel: str, now: float, *, reserved: set[str] | None = None,
                     previews: dict[str, dict] | None = None, include_today: bool = False) -> SongUse:
    start, end = station.song_history_window(now, include_today=include_today)
    booked = reserved.union(store.scheduled_tracks(channel)) if reserved is not None else set()
    music = store.station_music_since(channel, start, end, now)
    if reserved is not None:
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

    def resolve(replacing: str | None = None) -> SongUse:
        tracks = store.aired_tracks(channel, start, end, replacing=replacing)
        return expand(store, station, tracks | booked, originals, replacing=replacing)

    songs = resolve()
    catalog = songs.catalog
    if previews:
        # A preview may refresh a formerly matching upload. Re-evaluate only
        # changed credits, one at a time, so unselected uploads stay invisible.
        used = set(catalog)
        used.update(store.used_uploads(channel, start, end, used, previews))
        for tid, old in store.tracks_by_id(list(catalog.intersection(previews))).items():
            new = previews[tid]
            if (old["artist"], old["title"]) == (new["artist"], new["title"]):
                continue
            other = resolve(tid).catalog
            if tid not in other and not store.used_uploads(channel, start, end, set(other), {tid: new}):
                used.remove(tid)
        catalog = frozenset(used)
    return SongUse(catalog, songs.originals.union(files))
