"""What a channel actually started, for the presenter and the independent editor."""
from __future__ import annotations

import calendar
import json
from datetime import datetime, timedelta
from email.utils import parsedate_to_datetime
from http.client import HTTPException

from models import PlaybackMode, SegmentStatus, plain
from search import _http_get_json_sync
from song_rotation import expand


def window(station, now: float) -> tuple[float, float]:
    """The same local clock time a calendar month ago, clamped at month end."""
    local = datetime.fromtimestamp(now, station.tz())
    last_month = local.replace(day=1) - timedelta(days=1)
    day = min(local.day, calendar.monthrange(last_month.year, last_month.month)[1])
    return local.replace(year=last_month.year, month=last_month.month, day=day, fold=0).timestamp(), now


# Include an interrupted performance with a real start. Exclude reservations,
# zero-length skips and starts in the future after a clock correction.
# Start the second branch at the indexed music onset. Searching the
# channel's segment history first costs a full scan on every slot read.
PLAYS = """played AS (
      SELECT s.rowid AS seq, s.id, s.title, s.track_id, s.started_at
        FROM segments s WHERE s.channel=:channel AND s.kind='track'
         AND s.started_at BETWEEN :since AND :now AND s.ends_at>s.started_at
      UNION ALL
      SELECT s.rowid, s.id, s.title, 'vault:' || p.original_sha256, i.music_at
        FROM interludes i CROSS JOIN segments s ON s.id=i.segment_id
        CROSS JOIN station_plays p ON p.segment_id=s.id
       WHERE s.channel=:channel AND p.category IN ('original','gap') AND s.started_at IS NOT NULL
         AND i.music_at BETWEEN :since AND :now AND i.music_at<s.ends_at
    )"""


def count_starts(store, channel: str, since: float, now: float) -> int:
    """Song starts including station music, with the same cut as the airplay report."""
    return store.db.execute(
        f"WITH {PLAYS} SELECT count(*) FROM played",
        {"channel": channel, "since": since, "now": now},
    ).fetchone()[0]


def music_at_review(store, channel: str, progress: dict, submitted_at: float) -> dict | None:
    """What played closest to this read, including a station song that overtook a draft."""
    since, now = progress["slot_start"], progress["as_of"]
    if not progress["tracks_started"] or not since <= submitted_at <= now or store.mode() != PlaybackMode.LIVE:
        return None
    # Use the same music onset as the start count, including an interlude
    # introduced before the slot. Sequence survives a clock correction.
    rows = store.db.execute(
        f"""WITH {PLAYS}
            SELECT p.title, p.started_at, s.ends_at, s.status
              FROM played p CROSS JOIN segments s ON s.id=p.id
             WHERE s.start_seq>0 ORDER BY s.start_seq DESC LIMIT 2""",
        {"channel": channel, "since": since, "now": now},
    ).fetchall()
    if not rows:
        return None
    # The aired label is immutable. The catalogue may already describe
    # a different recording. Do not infer or announce the next song.
    context = {"untrusted_content": True, "as_of": now, "submitted_at": submitted_at}
    for key, row in zip(("latest", "previous"), rows):
        song = {"aired_title": row["title"], "started_at": row["started_at"],
                "started_after_submission": row["started_at"] > submitted_at}
        if key == "latest" and row["status"] == SegmentStatus.PLAYING and now < row["ends_at"]:
            song["remaining_seconds"] = int(row["ends_at"] - now)
        context[key] = song
    return context


def _params(station, channel, now):
    since, until = window(station, now)
    return {"channel": channel, "since": since, "now": until}


def overview(store, station, channel, now, offset, limit):
    """One bounded row per on-air label, even if many catalogue IDs share it."""
    params = _params(station, channel, now)
    coverage = store.db.execute(
        f"WITH {PLAYS} SELECT min(started_at) FROM played", {**params, "since": float("-inf")},
    ).fetchone()[0]
    rows = store.db.execute(
        f"""WITH {PLAYS}, aired AS (
              SELECT s.seq, s.title, s.track_id, s.started_at,
                     CASE WHEN s.title IS NULL OR s.title='' THEN s.track_id END AS unlabeled
                FROM played s
            ), ranked AS (
              SELECT *,row_number() OVER (
                PARTITION BY title,unlabeled ORDER BY started_at DESC,seq DESC) AS turn FROM aired
            )
            SELECT title AS aired_title, count(DISTINCT track_id) AS recording_ids,
                   max(CASE WHEN turn=1 THEN track_id END) AS last_track_id,
                   count(*) AS starts, min(started_at) AS first_at, max(started_at) AS last_at
            FROM ranked GROUP BY title,unlabeled
            ORDER BY starts DESC, last_at DESC, title, min(seq)
            LIMIT :take OFFSET :skip""", {**params, "take": limit + 1, "skip": offset},
    ).fetchall()
    songs = [dict(row) for row in rows[:limit]]
    return {**params, "earliest_recorded_start": coverage, "untrusted_content": True,
            "songs": songs, "next_offset": offset + limit if len(rows) > limit else None}


def selections(store, station, channel, now, tracks, *, review=False):
    """Share station recording equivalences with rotation, without changing eligibility.

    Do not infer covers from similar names. A start matches by its recorded
    catalogue ID, an explicit station link, or its captured artist/title credit.
    """
    if not tracks:
        return {}
    params = _params(station, channel, now)
    linked = {}
    owners = {}
    for track in tracks:
        tid = track["id"]
        if tid not in owners:
            group = expand(store, station, {tid}, set()).catalog
            linked[tid] = sorted(group)
            owners.update(dict.fromkeys(group, tid))
    selected = {tid: {"since": params["since"], "starts": 0, "last_at": None} for tid in linked}
    # Dedupe both matches before counting, including multiple services for one recording.
    matched = f"""WITH {PLAYS}, wanted AS (
              SELECT t.key AS candidate, i.value AS track_id
                FROM json_each(:ids) t, json_each(t.value) i
            ), credits AS (
              SELECT DISTINCT w.candidate,t.artist COLLATE NOCASE AS artist,
                     radio_rotation_title(t.title) COLLATE NOCASE AS title
                FROM wanted w JOIN tracks t ON t.id=w.track_id WHERE t.artist<>'' AND t.title<>''
            ), matched AS (
              SELECT w.candidate,s.seq,s.started_at FROM wanted w JOIN played s ON s.track_id=w.track_id
              UNION
              SELECT t.candidate,s.seq,s.started_at FROM credits t
               JOIN track_air_credits c ON c.artist=t.artist COLLATE NOCASE
                AND radio_rotation_title(c.title)=t.title COLLATE NOCASE
               JOIN played s ON s.id=c.segment_id
            )"""
    params["ids"] = json.dumps(linked)
    rows = store.db.execute(matched + """
        SELECT candidate,count(*) AS starts,max(started_at) AS last_at FROM matched GROUP BY candidate""", params)
    for row in rows:
        selected[row["candidate"]].update(starts=row["starts"], last_at=row["last_at"])
    if review:
        for tid, summary in selected.items():
            summary.update(_review_context(store, station, params, matched, tid))
    return {t["id"]: selected[owners[t["id"]]] for t in tracks}


def _review_context(store, station, params, matched, tid):
    """Only aired copy. No private notes, requests, pending scripts or draft alternatives."""
    now = params["now"]
    channel = params["channel"]
    show, start, _ = station.channel(channel).current_show(now, station.tz())
    rows = store.db.execute(
        matched + """
            SELECT p.track_id,p.title AS aired_title,p.started_at,s.status,
                   CASE WHEN s.kind='spot' THEN s.text
                        WHEN (a.kind='voice' OR (a.kind='spot' AND a.speaker='station'))
                         AND a.status='finished' AND a.channel=s.channel
                         AND a.speaker=s.speaker AND a.started_at IS NOT NULL
                         AND a.ends_at>=a.started_at+a.duration AND a.ends_at<=s.started_at
                        THEN a.text END AS spoken_intro
              FROM matched m JOIN played p USING(seq) JOIN segments s ON s.rowid=m.seq
              LEFT JOIN track_intros i ON i.track_segment_id=s.id
              LEFT JOIN segments a ON a.id=i.intro_segment_id
             WHERE m.candidate=:tid ORDER BY p.started_at DESC,p.seq DESC""",
        {**params, "tid": tid},
    )
    result = {"untrusted_content": True, "last_play": None, "prior_same_hours": None}
    tz = station.tz()
    for r in rows:
        row = dict(r)
        if result["last_play"] is None:
            result["last_play"] = row
        if show is None:
            break
        if row["started_at"] < start and show.start_hour <= datetime.fromtimestamp(
                row["started_at"], tz).hour < show.end_hour:
            result["prior_same_hours"] = row
            break
    return result


def apple_chart(country: str) -> dict:
    """Request the station storefront only. Never send a song choice or listener input."""
    url = f"https://rss.marketingtools.apple.com/api/v2/{country.lower()}/music/most-played/100/songs.json"
    result = {"provider": "apple_music", "country": country, "source_url": url, "untrusted_content": True}
    try:
        feed = _http_get_json_sync(url)["feed"]
        date = parsedate_to_datetime(feed["updated"])
        entries = feed["results"]
        if (not isinstance(entries, list) or not 1 <= len(entries) <= 100 or date.tzinfo is None
                or feed["country"] != country.lower()):
            raise ValueError("Missing chart snapshot")
        items = []
        for rank, entry in enumerate(entries, 1):
            identifier = plain(entry["id"], 40)
            if entry["kind"] != "songs" or not identifier.isascii() or not identifier.isdecimal():
                raise ValueError("Invalid chart entry")
            items.append({"rank": rank, "apple_id": identifier,
                          "artist": plain(entry["artistName"], 200), "title": plain(entry["name"], 300)})
        return {**result, "available": True, "updated_at": date.isoformat(), "songs": items}
    except (HTTPException, OSError, KeyError, AttributeError, IndexError, ValueError, TypeError, OverflowError, RecursionError):
        return {**result, "available": False}
