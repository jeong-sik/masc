"""What a channel actually started, for the presenter and the independent editor."""
from __future__ import annotations

import calendar
from datetime import datetime, timedelta
from email.utils import parsedate_to_datetime
import json

from models import plain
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
STARTS = """s.channel=:channel AND s.kind='track' AND s.started_at BETWEEN :since AND :now
            AND s.ends_at>s.started_at"""


def _params(station, channel, now):
    since, until = window(station, now)
    return {"channel": channel, "since": since, "now": until}


def overview(store, station, channel, now, offset, limit):
    """A page of the titles as logged on air, including their individual catalogue IDs."""
    params = _params(station, channel, now)
    coverage = store.db.execute(
        """SELECT min(started_at) FROM segments WHERE channel=:channel AND kind='track'
             AND started_at<=:now AND ends_at>started_at""", params,
    ).fetchone()[0]
    rows = store.db.execute(
        f"""SELECT s.title AS aired_title, json_group_array(DISTINCT s.track_id) AS ids,
                   count(*) AS starts, min(s.started_at) AS first_at, max(s.started_at) AS last_at
            FROM segments s WHERE {STARTS}
            GROUP BY s.title, CASE WHEN s.title IS NULL OR s.title='' THEN s.track_id END
            ORDER BY starts DESC, last_at DESC, s.title, min(s.rowid)
            LIMIT :take OFFSET :skip""", {**params, "take": limit + 1, "skip": offset},
    ).fetchall()
    songs = []
    for row in rows[:limit]:
        item = dict(row)
        item["track_ids"] = json.loads(item.pop("ids"))
        songs.append(item)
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
    linked = {t["id"]: sorted(expand(store, station, {t["id"]}, set()).catalog) for t in tracks}
    selected = {tid: {"since": params["since"], "starts": 0, "last_at": None} for tid in linked}
    rows = store.db.execute(
        f"""WITH wanted AS (
              SELECT t.key AS candidate, i.value AS track_id
                FROM json_each(:ids) t, json_each(t.value) i
            ), matched AS (
              SELECT w.candidate,s.rowid AS seq FROM wanted w
               JOIN segments s ON s.track_id=w.track_id WHERE {STARTS}
              UNION
              SELECT w.candidate,s.rowid AS seq FROM wanted w
               JOIN tracks t ON t.id=w.track_id
               JOIN track_air_credits c ON c.artist=t.artist COLLATE NOCASE AND c.title=t.title COLLATE NOCASE
               JOIN segments s ON s.id=c.segment_id WHERE {STARTS} AND t.artist<>'' AND t.title<>''
            )
            SELECT candidate,count(*) AS starts,max(s.started_at) AS last_at
              FROM matched JOIN segments s ON s.rowid=seq GROUP BY candidate""",
        {**params, "ids": json.dumps(linked)},
    )
    for row in rows:
        selected[row["candidate"]].update(starts=row["starts"], last_at=row["last_at"])
    if review:
        for tid, summary in selected.items():
            summary.update(_review_context(store, station, params, linked[tid]))
    return selected


def _review_context(store, station, params, ids):
    """Only aired copy. No private notes, requests, pending scripts or draft alternatives."""
    now = params["now"]
    channel = params["channel"]
    show, start, _ = station.channel(channel).current_show(now, station.tz())
    rows = store.db.execute(
        f"""SELECT s.track_id,s.title AS aired_title,s.started_at,s.status,
                   CASE WHEN a.kind='voice' AND a.status='finished' AND a.channel=s.channel
                         AND a.speaker=s.speaker AND a.started_at IS NOT NULL
                         AND a.ends_at>=a.started_at+a.duration AND a.ends_at<=s.started_at
                        THEN a.text END AS spoken_intro
              FROM segments s LEFT JOIN track_intros i ON i.track_segment_id=s.id
              LEFT JOIN segments a ON a.id=i.intro_segment_id
              LEFT JOIN track_air_credits c ON c.segment_id=s.id
              WHERE {STARTS} AND (s.track_id IN (SELECT value FROM json_each(:ids)) OR EXISTS (
                 SELECT 1 FROM json_each(:ids) k JOIN tracks t ON t.id=k.value
                 WHERE c.artist=t.artist COLLATE NOCASE AND c.title=t.title COLLATE NOCASE
                   AND t.artist<>'' AND t.title<>''))
              ORDER BY s.started_at DESC,s.rowid DESC""",
        {**params, "ids": json.dumps(ids)},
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
    except (KeyError, AttributeError, IndexError, ValueError, TypeError, OverflowError, RecursionError):
        return {**result, "available": False}
