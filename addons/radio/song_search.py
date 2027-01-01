"""Answer radio_search and mirror vault assets into the shared track catalogue."""
from __future__ import annotations

import asyncio
from itertools import zip_longest
import logging
import math
import re
from typing import assert_never

from air import AirEngine
from hub import BroadcastHub
from inputs import Refusal, require_enum, require_int, require_str
from models import TrackSource, apple_song_id, keeper_track, plain, slug, spotify_track_uri, token, video_id
from panel_inbox import first_reply_window
from request_search import SearchPage, WrittenRequest
import reserve_desk
from search import AutomaticFiles, ComparisonPool, Gaps, TrackSearcher, Unregistered, _probe_duration_sync
from song_choices import presented_songs, unified_song_choices
from station_status import PresenterClock, status_payload

LOG = logging.getLogger("radio.search")

# The vault kinds that point at a music service, and the tag their catalogue row gets by default.
_SERVICES = {
    "youtube": (TrackSource.YOUTUBE, "youtube"),
    "apple_music": (TrackSource.APPLE_MUSIC, "apple-music"),
    "spotify": (TrackSource.SPOTIFY, "spotify"),
}


def _catalog_id(source: TrackSource, ref: str) -> str | None:
    """The catalogue row of the recording that a service's link names."""
    match source:
        case TrackSource.YOUTUBE:
            return video_id(ref)
        case TrackSource.APPLE_MUSIC:
            song = apple_song_id(ref)
            return f"apple:{song}" if song else None
        case TrackSource.SPOTIFY:
            return spotify_track_uri(ref)
        case _:
            return None


def _look_up_songs(air: AirEngine, *pages: list[dict]) -> None:
    """Collects what is written about the songs a host is most likely to choose: the first of each list."""
    if air.song_cards:
        air.song_cards.look_for([one["id"] for row in zip_longest(*pages) for one in row if one])


async def _mirror_asset_to_catalog(
    air: AirEngine, search: TrackSearcher, hub: BroadcastHub, asset: dict, actor: str | None, given: float | None,
) -> dict | Unregistered | None:
    """Mirror playable vault audio or external track assets into the shared tracks catalog.

    `given` is the length that this registration names. The vault keeps that of the first one, which can be none.
    """
    def _clean_ws(val: object, fallback: str) -> str:
        if not isinstance(val, str):
            return fallback
        s = re.sub(r"[\r\n\t ]+", " ", val).strip()
        return s or fallback

    kind = asset.get("kind")
    explicit_artist = asset.get("artist") if isinstance(asset.get("artist"), str) and asset["artist"].strip() else None
    raw_dur = asset["duration"] if asset.get("duration") is not None else given
    explicit_dur: int | None = None
    if type(raw_dur) in (int, float) and math.isfinite(raw_dur) and raw_dur > 0:
        explicit_dur = max(1, min(int(round(float(raw_dur))), 14400))
    title = _clean_ws(asset.get("title"), "Untitled")
    raw_tags = asset.get("tags") if isinstance(asset.get("tags"), list) else []
    tags = [_clean_ws(t, "") for t in raw_tags if isinstance(t, str) and _clean_ws(t, "")]
    try:
        if kind == "audio" and asset.get("media_path"):
            artist = _clean_ws(explicit_artist or asset.get("creator"), "Station")
            sec = explicit_dur
            if sec is None:
                vault_path = await hub.vault.file_path_async(asset["asset_id"])
                if vault_path is not None:
                    sec = await asyncio.to_thread(_probe_duration_sync, search.ffprobe, vault_path)
            if sec is None and (existing := air.store.get_track(f"vault:{asset['asset_id']}")):
                sec = int(existing["seconds"])
            if sec is None:
                return Unregistered(TrackSource.VAULT, artist, title, asset["media_path"], None)
            return air.store.upsert_track(
                track_id=f"vault:{asset['asset_id']}",
                source=TrackSource.VAULT,
                artist=artist,
                title=title,
                seconds=sec,
                tags=tags or ["vault"],
                added_by=actor,
            )
        ext_ref = asset.get("external_ref") or ""
        if kind in _SERVICES and ext_ref:
            source, tag = _SERVICES[kind]
            known = _catalog_id(source, ext_ref)
            existing = air.store.get_track(known) if known else None
            artist = _clean_ws(
                explicit_artist or (existing["artist"] if existing else None) or asset.get("creator"),
                "Station",
            )
            sec = explicit_dur if explicit_dur is not None else (int(existing["seconds"]) if existing else None)
            if sec is None:
                return Unregistered(source, artist, title, ext_ref, None)
            return air.store.upsert_track(
                track_id=ext_ref,
                source=source,
                artist=artist,
                title=title,
                seconds=sec,
                tags=tags or [tag],
                added_by=actor,
            )
    except (ValueError, TypeError, OverflowError) as exc:
        LOG.warning("Could not mirror asset %s (%s) to tracks catalog: %s", asset.get("asset_id"), kind, exc)
        return None
    return None


async def asset_reply(
    air: AirEngine, search: TrackSearcher, hub: BroadcastHub, asset: dict, actor: str | None,
    given: float | None = None,
) -> dict:
    mirrored = await _mirror_asset_to_catalog(air, search, hub, asset, actor or "operator", given)
    match mirrored:
        case None:
            return {"asset": asset}
        case Unregistered():
            return {"asset": asset, **Gaps(unregistered=[mirrored]).reply()}
        case dict():
            return {"asset": asset, "track": keeper_track(mirrored)}
        case _ as unreachable:
            assert_never(unreachable)


async def _find_tracks(
    air: AirEngine, search: TrackSearcher, hub: BroadcastHub, actor: str | None, ch_id: str, country: str, q: str,
    src: str, lim: int, files: AutomaticFiles, gaps: Gaps, pool: ComparisonPool | None = None,
) -> list[dict]:
    def rotation(previews: dict[str, dict]) -> set[str] | None:
        if not air.config.station.limits_song_repeats:
            return None
        return air.scripts.reserved_tracks(ch_id, float(air.clock()), previews=previews)

    def prefer_auto(rows: list[dict]) -> set[str] | None:
        station = air.config.station
        if not station.prefer_auto_sources:
            return None
        sources = air.store.auto_sources(rows, air.config.recording_access,
                                         file_ready=files.ready, ranking=True)
        return {tid for tid, options in sources.items() if options}

    async def check_files(matches: list[dict], shortlist: list[dict]) -> set[str]:
        files.reset()
        access = air.config.recording_access
        # Alternatives may promote a candidate below the cutoff. Limit
        # direct checks to the page and collect both before the wait.
        if access.alternatives or access.local_pins:
            air.store.auto_sources(matches, access, file_ready=files.ready, ranking=True)
        if shortlist:
            air.store.auto_sources(shortlist, access, file_ready=files.ready)
        return await files.verify()

    return await search.search(
        q, source=src, limit=lim, actor=actor or "operator", channel=ch_id, country=country,
        vault=hub.vault if src == "all" else None,
        rotation=rotation, prefer_auto=prefer_auto, check_files=check_files, comparison=pool, gaps=gaps,
    )


def _can_cross_link(search: TrackSearcher) -> bool:
    return bool(
        search.allow_live_network
        and (search.has_apple_credentials() or search.has_spotify_credentials() or search.yt_dlp)
    )


async def _cross_link_top(
    air: AirEngine, search: TrackSearcher, tracks: list[dict], country: str, *, timeout: float = 4.0,
) -> None:
    todo = [
        t["id"]
        for t in tracks
        if t.get("source") in (TrackSource.APPLE_MUSIC, TrackSource.SPOTIFY, TrackSource.YOUTUBE)
        and not air.store.is_resolution_fresh(t["id"])
    ]
    if not todo:
        return
    unavailable = air.config.recording_access.unavailable_youtube_embeds
    try:
        await asyncio.wait_for(
            asyncio.gather(
                *(
                    search.resolve_track_bundle_async(
                        tid, country=country, unavailable_youtube=unavailable
                    )
                    for tid in dict.fromkeys(todo)
                ),
                return_exceptions=True,
            ),
            timeout=timeout,
        )
    except TimeoutError:
        LOG.debug("Cross-linking top search candidates timed out after %.1fs", timeout)


def _check_result(air: AirEngine, actor: str | None, channel: str, revision: str | None, now: float):
    # A lookup or a final check with another provider can cross a change of shift.
    station = air.config.station
    if actor is not None and not station.is_participant(actor):
        raise Refusal("unauthorized_participant", "The caller is no longer on the station roster")
    if not station.channel(channel).enabled:
        raise Refusal("channel_disabled", "The channel is disabled")
    air.check_queue(actor, channel, now, revision)
    return station


def _presenter_result(air: AirEngine, hub: BroadcastHub, actor: str | None, revision: str | None,
                      files: AutomaticFiles, result: dict) -> dict:
    now = float(air.clock())
    channel_id = result["channel"]
    station = _check_result(air, actor, channel_id, revision, now)
    if not actor:
        return result
    # A private invitation can arrive during a catalogue lookup. Check at
    # return, and put the clock before a potentially long page of tracks.
    if window := first_reply_window(air, actor, channel_id, now):
        result = {"first_reply_window": window, **result}
    ch = station.channel(channel_id)
    context = air.scripts.music_context(ch, actor, now) if "comparison" in result else None
    if context:
        result["music_context"] = context
    rows = result["tracks"] + result.get("comparison", {}).get("tracks", [])
    timing = {}
    if context and reserve_desk.has_proposal(air, ch, actor, now):
        # Returning from a guest can make an existing offer readable
        # before the desk may cue the mic. Use the same authorized view.
        channel = status_payload(air, hub, actor, channel_id, station, 0, files=files, now=now)["channel"]
        if choice := channel.get("music_reserve", {}).get("curation", {}).get("offer"):
            context["music_offer"] = choice
        timing = channel["next_break"]
    elif rows and ch.shows and air.effective_host(ch, now, station.tz())[0] == actor:
        timing = PresenterClock(air, station, ch, now, actor).track_timing()
    for field, margin in (("timed_notice", "notice_margin_seconds"), ("programme_end", "handover_margin_seconds")):
        if rows and (window := timing.get(field)):
            result[field] = window
            for row in rows:
                row[margin] = window["seconds_after_track"] - row["seconds"]
    return result


async def search_songs(
    air: AirEngine, search: TrackSearcher, hub: BroadcastHub, actor: str | None, args: dict, revision: str | None,
    files: AutomaticFiles, mark_effect,
) -> dict | SearchPage:
    st = air.config.station
    if ("query" in args) == ("request_id" in args) or ("request_id" in args and "compare_with" in args):
        raise Refusal("invalid_input", "Supply query with optional compare_with, or only request_id")
    compare = (plain(require_str(args["compare_with"], "compare_with", max_len=1024), 1024)
               if "compare_with" in args else None)
    src = require_enum(
        args.get("source", "all"), "source",
        {"all", "catalog", "youtube", "spotify", "apple_music", "soundcloud", "local", "vault"},
    )
    lim = require_int(args.get("limit", 8), "limit", minimum=1, maximum=20)
    ch_id = (
        slug(require_str(args["channel"], "channel", max_len=64), "channel")
        if "channel" in args else air.default_channel(actor, float(air.clock())).id
    )
    if not st.channel(ch_id).enabled:
        raise Refusal("channel_disabled", "The channel is disabled")
    started = float(air.clock())
    air.check_queue(actor, ch_id, started, revision)
    request = None
    if "request_id" in args:
        request = WrittenRequest.read(air, actor, ch_id, token(args["request_id"]), started)
        q = request.query
    else:
        q = plain(require_str(args["query"], "query", max_len=1024), 1024)
    mark_effect()

    gaps, compared_gaps = Gaps(), Gaps()
    if compare is None:
        tracks = await _find_tracks(air, search, hub, actor, ch_id, st.country, q, src, lim, files, gaps)
    else:
        # A search can reset its file probes during ranking. Join
        # both catalog writers even when one lookup fails.
        pools = (ComparisonPool(), ComparisonPool())
        queries = (q, compare)
        pages = await asyncio.gather(*(
            _find_tracks(air, search, hub, actor, ch_id, st.country, query, src, lim,
                         AutomaticFiles(search.music_dir, lambda: hub.vault), missed, pool)
            for query, missed, pool in zip(queries, (gaps, compared_gaps), pools)
        ), return_exceptions=True)
        for result in pages:
            if isinstance(result, BaseException):
                raise result
        candidates = {tid: t for pool in pools for tid, t in (pool.candidates or {}).items()}
        candidates.update((t["id"], t) for page in pages for t in page)
        tracks = list(candidates.values())
    # Explicit searches and direct IDs can skip the mixed shortlist.
    air.store.auto_sources(tracks, air.config.recording_access, file_ready=files.ready)
    missing = await files.verify()
    if compare is not None:
        lost = missing
        while lost:
            more = {row["id"]: row for pool in pools for row in pool.refill(lost)}
            if not more:
                break
            candidates.update(more)
            air.store.auto_sources(list(more.values()), air.config.recording_access, file_ready=files.ready)
            # A replacement may already have been checked as an alternate.
            lost = (more.keys() & missing) | await files.verify()
            missing.update(lost)
    now = float(air.clock())
    station = _check_result(air, actor, ch_id, revision, now)
    if compare is None:
        if _can_cross_link(search):
            await _cross_link_top(air, search, tracks[:5], st.country)
        shown = presented_songs(air, tracks, files, ch_id)
        unified = [song.fields for song in shown]
        _look_up_songs(air, unified)
        result = {"query": q, "channel": ch_id, "count": len(unified), "tracks": unified, **gaps.reply()}
        reply = _presenter_result(air, hub, actor, revision, files, result)
        if request is not None:
            return air.request_searches.prepare(air, request, reply, shown)
        return reply
    # The faster search may now have an obsolete label, play count
    # or reservation. Project both pages from the same final read.
    used = (air.scripts.reserved_tracks(ch_id, now) if station.limits_song_repeats
            else air.store.recently_played_track_ids(ch_id, now=now))
    catalog = air.store.tracks_by_id(list(candidates))

    def unchanged(row):
        current = catalog.get(row["id"])
        fields = ("artist", "title", "seconds", "source", "local_path")
        return current and all(current[key] == row[key] for key in fields)

    if any(not unchanged(row) for page in pages for row in page):
        raise Refusal("recording_changed", "A recording changed during comparison. Search again.")
    fresh = {tid: {**catalog[tid], "recently_played": tid in used}
             for tid, row in candidates.items() if unchanged(row)}
    preferred = None
    if station.prefer_auto_sources:
        options = air.store.auto_sources(list(fresh.values()), air.config.recording_access,
                                         file_ready=files.ready)
        preferred = {tid for tid, sources in options.items() if sources}
    first, second = [pool.select(query, page, fresh, preferred, missing, lim)
                     for query, page, pool in zip(queries, pages, pools)]
    if _can_cross_link(search):
        await _cross_link_top(air, search, (first + second)[:6], st.country)
    first_choices = unified_song_choices(air, first, files, ch_id)
    second_choices = unified_song_choices(air, second, files, ch_id)
    _look_up_songs(air, first_choices, second_choices)

    def response(query, rows, missed):
        return {"query": query, "count": len(rows), "tracks": rows, **missed.reply()}

    result = {"channel": ch_id, **response(q, first_choices, gaps),
              "comparison": response(compare, second_choices, compared_gaps)}
    return _presenter_result(air, hub, actor, revision, files, result)
