"""Song identity for scheduling. Never grants access to a recording."""

from __future__ import annotations

from bisect import bisect_left
from collections.abc import Callable
from dataclasses import dataclass
import re
from typing import TYPE_CHECKING

if TYPE_CHECKING:
    from models import StationConfig
    from station_breaks import StationBreaks
    from store import RadioStore


# Treat only complete packaging labels as metadata. Parenthesized words
# often identify a performance or are part of the song's actual title.
_LANGUAGE = r"(?:english|spanish|español|korean|japanese|한국어|한글|영어|일본어)"
_LABEL = (
    r"(?:official\s+video|(?:official\s+)?(?:audio|music\s+video|m/?v|visuali[sz]er)|"
    r"(?:official\s+)?lyrics?(?:\s+video)?(?:\s+" + _LANGUAGE + r"(?:\s*/\s*" + _LANGUAGE + r")*)?|"
    r"(?:한글\s*|한국어\s*)?(?:가사|자막))"
)
_TAG = rf"(?:\[\s*{_LABEL}\s*\]|\(\s*{_LABEL}\s*\))"
_LEADING = re.compile(rf"^{_TAG}\s*", re.IGNORECASE)
_TRAILING = re.compile(rf"{_TAG}(?:\s+subtitulado\s+{_LANGUAGE})?\s*$", re.IGNORECASE)


def rotation_title(title: str | None) -> str | None:
    """Only for song rotation and the presenter's airplay count. Keep the catalog label intact."""
    if not title or ("(" not in title and "[" not in title):
        return title
    value = title
    while True:
        base = _LEADING.sub("", _TRAILING.sub("", value)).strip()
        if not base or base == value:
            return value
        value = base


@dataclass(frozen=True)
class SongUse:
    catalog: frozenset[str]
    originals: frozenset[str]


def expand(store: RadioStore, station: StationConfig, tracks: set[str], originals: set[str],
           *, replacing: str | None = None, match_credits: bool = True) -> SongUse:
    """Follow declared equivalences, optionally including shared song credits."""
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
        more = store.same_song_ids(pending) if match_credits else set()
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
                     previews: dict[str, dict] | None = None, include_today: bool = False,
                     heard_through: float | None = None, excerpt_since: float | None = None) -> SongUse:
    start, end = station.song_history_window(now, include_today=include_today)
    heard = now if heard_through is None else heard_through
    booked = reserved.union(store.scheduled_tracks(channel)) if reserved is not None else set()
    music = store.station_music_since(channel, start, end, heard, excerpt_since=excerpt_since)
    if reserved is not None:
        music.extend(store.announced_originals(channel, heard))
    # A shorter rolling cooldown must not return a listener original on
    # the same station day. Preserve longer windows for this source too.
    originals = store.listener_originals_since(channel, *station.song_history_window(now, include_today=True))
    files: set[str] = set()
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


def original_history(store: RadioStore, station: StationConfig, reel: StationBreaks,
                     channel: str, now: float, *, reserved: set[str] | None = None,
                     include_today: bool = False) -> Callable[[float], frozenset[str]]:
    """Share the same history across introductions until a past start actually expires."""
    histories: dict[tuple[int, int], frozenset[str]] = {}
    boundaries: list[float] = []
    if station.song_cooldown_hours:
        latest = now + max(c.music_after for c in reel.music if c.music_after is not None)
        first = station.song_history_window(now, include_today=include_today)[0]
        last = station.song_history_window(latest, include_today=include_today)[0]
        if last > first:
            boundaries = store.song_start_times(channel, first, last)

    def played_at(onset: float) -> frozenset[str]:
        # Listener originals always rest for the station day. Two introductions
        # can straddle midnight even when no rolling cooldown expires.
        day = station.broadcast_day(onset)
        since = station.song_history_window(onset, include_today=include_today)[0]
        expired = bisect_left(boundaries, since) if boundaries else 0
        key = expired, day[0]
        if key not in histories:
            if station.limits_song_repeats or include_today:
                histories[key] = used_in_rotation(store, station, reel, channel, onset, heard_through=now,
                                                  reserved=reserved, include_today=include_today).originals
            else:
                histories[key] = frozenset(store.listener_originals_since(channel, *day))
        return histories[key]

    return played_at
