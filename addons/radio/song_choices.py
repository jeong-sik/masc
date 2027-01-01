"""How one recording is shown to the Keeper choosing it."""
from __future__ import annotations

from dataclasses import dataclass

from air import AirEngine
import airplay
from models import keeper_track
from search import AutomaticFiles


def song_choices(air: AirEngine, tracks: list[dict], files: AutomaticFiles, channel: str) -> dict[str, dict]:
    sources = air.store.auto_sources(tracks, air.config.recording_access, file_ready=files.ready)
    plays = airplay.selections(air.store, air.config.station, channel, float(air.clock()), tracks)
    return {t["id"]: {**keeper_track(t), "auto_sources": sources[t["id"]], "airplay": plays[t["id"]]}
            for t in tracks}


@dataclass(frozen=True, slots=True)
class PresentedSong:
    """Keep the selected catalogue row beside the public fields derived from it."""
    primary: dict
    fields: dict


def unified_song_choices(air: AirEngine, tracks: list[dict], files: AutomaticFiles, channel: str) -> list[dict]:
    return [entry.fields for entry in presented_songs(air, tracks, files, channel)]


def presented_songs(air: AirEngine, tracks: list[dict], files: AutomaticFiles, channel: str) -> list[PresentedSong]:
    if not tracks:
        return []
    ids = [t["id"] for t in tracks]
    keys = air.store.recording_keys_by_track(ids)
    linked = air.store.linked_recordings_by_track(ids)
    groups: list[list[dict]] = []
    group_index: dict[str, int] = {}
    for tr in tracks:
        rkey = keys.get(tr["id"])
        if rkey is not None and rkey in group_index:
            groups[group_index[rkey]].append(tr)
        else:
            if rkey is not None:
                group_index[rkey] = len(groups)
            groups.append([tr])
    all_rows: dict[str, dict] = {t["id"]: t for t in tracks}
    for sibs in linked.values():
        for sib in sibs:
            all_rows.setdefault(sib["id"], sib)
    sources = air.store.auto_sources(list(all_rows.values()), air.config.recording_access, file_ready=files.ready)
    plays = airplay.selections(air.store, air.config.station, channel, float(air.clock()), tracks)
    unified: list[PresentedSong] = []
    for group in groups:
        primary = group[0]
        sibs = linked.get(primary["id"], [])
        members = list(group) + [s for s in sibs if s["id"] not in {g["id"] for g in group}]
        recordings: dict[str, str] = {}
        isrc: str | None = primary.get("isrc")
        album: str = primary.get("album") or ""
        release_year = primary.get("release_year")
        merged_auto: list[str] = []
        for m in members:
            if m["source"] not in recordings:
                recordings[m["source"]] = m["id"]
            if not isrc and m.get("isrc"):
                isrc = m["isrc"]
            if not album and m.get("album"):
                album = m["album"]
            if release_year is None and m.get("release_year") is not None:
                release_year = m["release_year"]
            for src in sources.get(m["id"], ()):
                if src not in merged_auto:
                    merged_auto.append(src)
        entry = {
            **keeper_track(primary),
            "album": album,
            "isrc": isrc,
            "providers": sorted(recordings.keys()),
            "recordings": dict(sorted(recordings.items())),
            "auto_sources": merged_auto,
            "airplay": plays[primary["id"]],
        }
        if release_year is not None:
            entry["release_year"] = release_year
        unified.append(PresentedSong(primary, entry))
    return unified
