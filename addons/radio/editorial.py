"""Off-air planning for named Patchbay desks. No speech or audio generation."""

from __future__ import annotations

import asyncio
from collections import Counter, defaultdict, deque
from dataclasses import dataclass
from datetime import date, datetime, time, timedelta

from models import PlaybackMode, SignalKind, identity, programme_window


def _first_slot(clip, channel, begin, end, tz, window, scheduled, *, continuous):
    """Could one full play fit this programme, before other live obligations?"""
    rule = clip.rotation
    at = max(begin, rule.start) if rule.start is not None else begin
    if at >= end:
        return False
    if rule.minute is not None and rule.due_at(at, tz, window) is None:
        # A programme may open inside the grace period. Otherwise try the
        # next real wall-clock slot, even when the offset changes by 30 minutes.
        at = next((slot for slot in scheduled[rule.minute] if slot >= at), end)
        if at >= end or rule.due_at(at, tz, window) is None:
            return False
    # A continuous channel can finish a play past midnight on the next day.
    # Rotation.eligible still checks the full duration against campaign dates and months.
    return (continuous or at + clip.duration <= end) and rule.eligible(channel, at, tz, clip.duration)


def _month(day, delta):
    year, month = divmod(day.month - 1 + delta, 12)
    return date(day.year + year, month + 1, 1)


def _material(clip, tz, dates, prior):
    rule = clip.rotation

    def local(ts, label):
        if ts is None:
            return None
        try:
            return datetime.fromtimestamp(ts, tz).isoformat()
        except (OverflowError, ValueError, OSError):
            # An offset can move a valid campaign end into year 10000.
            # Even UTC can be out of range. Preserve the approved instant.
            approved = datetime.fromisoformat(label) if label is not None else None
            if approved is None or approved.timestamp() != ts:
                raise
            return approved.isoformat()

    return {
        "recording_id": identity("station-clip", clip.filename),
        "title": clip.title, "kind": rule.kind, "notice": clip.notice,
        "seconds": clip.duration, "music_after": clip.music_after,
        "minute": rule.minute,
        "starts_at": local(rule.start, rule.start_label), "ends_at": local(rule.end, rule.end_label),
        "first_playable_on": dates[0] if dates else None,
        "last_playable_on": dates[1] if dates else None,
        "new": bool(dates and clip.filename not in prior),
    }


def _scheduled_times(day, minute, tz):
    # Folded hours can have two starts. Nonexistent local times have none.
    instants = set()
    for hour in range(24):
        wall = datetime.combine(day, time(hour, minute), tz)
        for at in {wall.timestamp(), wall.replace(fold=1).timestamp()}:
            if datetime.fromtimestamp(at, tz) == wall:
                instants.add(at)
    return sorted(instants)


def _timed_shortages(ch, tz, window, rest, scheduled, slots, timed, recent, shortages):
    """Find groups of scheduled minutes that cannot all be filled, even if every break is free."""
    for minute, clips in timed.items():
        history = recent[minute]
        for at in scheduled[minute]:
            end = next((b for a, b in slots if a <= at < b), None)
            if end is None:
                continue
            pool = {c.filename: c for c in clips if c.rotation.due_at(at, tz, window) == at
                    and c.rotation.eligible(ch.id, at, tz, c.duration)}
            if not pool or (ch.shows and all(at + c.duration > end for c in pool.values())):
                continue
            # Use the full grace period and overestimate the available
            # pool at handover. Even the most favourable timing cannot
            # reuse a recording inside this interval.
            while history and at + window - history[0][0] > rest:
                history.popleft()
            history.append((at, pool))
            choices = {}
            for count, (first, options) in enumerate(reversed(history), start=1):
                choices.update(options)
                missing = count - len(choices)
                if missing <= shortages.get(minute, {}).get("missing", 0):
                    continue
                shortages[minute] = {
                    "minute": minute, "kinds": sorted({c.rotation.kind for c in choices.values()}),
                    "first_slot": datetime.fromtimestamp(first, tz).isoformat(),
                    "last_slot": datetime.fromtimestamp(at, tz).isoformat(),
                    "slots": count, "recordings": len(choices), "missing": missing,
                }


def _preview(ch, tz, window, rest, today, library, available):
    clips = [c for c in library if not c.rotation.channels or ch.id in c.rotation.channels]
    expected = {"bumper", "original"} | {c.rotation.kind for c in clips}
    periods = [(s.start_hour, s.end_hour) for s in ch.shows] or [(0, 24)]
    prior = set()
    months = []
    recent = defaultdict(deque)
    for offset in range(-1, 3):
        start, end = _month(today, offset), _month(today, offset + 1)
        begin = datetime.combine(start, time(), tz).timestamp()
        until = datetime.combine(end, time(), tz).timestamp()
        candidates = [c for c in clips if c.filename in available
                      and (not c.rotation.months or start.month in c.rotation.months)
                      and (c.rotation.end is None or c.rotation.end > begin)
                      and (c.rotation.start is None or c.rotation.start < until)]
        used, gaps, dates = {}, {}, {}
        timed = defaultdict(list)
        for c in candidates:
            if c.rotation.minute is not None:
                timed[c.rotation.minute].append(c)
        shortages = {}
        day = start
        while day < end:
            midnight = datetime.combine(day, time(), tz)
            slots = [programme_window(midnight, a, b) for a, b in periods]
            scheduled = {minute: _scheduled_times(day, minute, tz) for minute in timed}
            kinds = set()
            for clip in candidates:
                if any(_first_slot(clip, ch.id, a, b, tz, window, scheduled, continuous=not ch.shows)
                       for a, b in slots):
                    used[clip.filename] = clip.rotation.kind
                    kinds.add(clip.rotation.kind)
                    if offset >= 0:
                        if clip.filename not in dates:
                            dates[clip.filename] = [day.isoformat(), day.isoformat()]
                        else:
                            dates[clip.filename][1] = day.isoformat()
            if day >= today:
                _timed_shortages(ch, tz, window, rest, scheduled, slots, timed, recent, shortages)
                for kind in sorted(expected - kinds):
                    gaps.setdefault(kind, day.isoformat())
            day += timedelta(days=1)
        if offset >= 0:
            months.append({
                "month": start.strftime("%Y-%m"),
                "inventory": dict(Counter(used.values())),
                "new": dict(Counter(kind for name, kind in used.items() if name not in prior)),
                "first_day_without_material": gaps,
                "timed_shortages": [shortages[k] for k in sorted(shortages)],
                # A dated spot can have no playable hour. Keep it visible to the
                # desk, but out of the available inventory and new counts.
                "materials": [_material(c, tz, dates.get(c.filename), prior)
                              for c in sorted(candidates, key=lambda c: (c.rotation.kind, c.filename))],
            })
        prior = set(used)
    return months


@dataclass(frozen=True)
class Preview:
    day: date
    revision: str
    reel: object
    error: bool
    checked_at: float
    channels: dict

    def current(self, air, st, now):
        return (not air.config.last_error and self.reel is air.breaks and self.error == air.breaks_error
                and self.revision == st.revision and self.day == datetime.fromtimestamp(now, st.tz()).date())

    def month_edition(self, channel: str, month: str) -> str:
        # A desk alert covers three months. A page belongs to exactly one.
        return identity(self.channels[channel]["edition"], month)


def _shortage_key(hit, today):
    # An unresolved shortage on the same local schedule should not page
    # the desk again as the first affected day rolls over.
    def when(label):
        if hit["first_slot"][:10] == today.isoformat():
            return ((date.fromisoformat(label[:10]) - today).days, label[11:])
        return label

    return (hit["minute"], hit["kinds"], hit["slots"], hit["recordings"],
            when(hit["first_slot"]), when(hit["last_slot"]))


def _build(st, now, reel, error):
    tz = st.tz()
    day = datetime.fromtimestamp(now, tz).date()
    clips = tuple(reel.by_filename.values()) if reel else ()
    available = {c.filename for c in clips if (not error or c.rotation.evergreen_notice)
                 and reel.can_supply(c.filename)}
    channels = {}
    for ch in st.channels:
        if not ch.enabled or not (ch.shows or ch.default_host):
            continue
        forecast = _preview(ch, tz, st.timed_window_seconds, st.timed_rest_seconds, day, clips, available)
        materials = {row["month"]: row["materials"] for row in forecast}
        months = [{k: v for k, v in row.items() if k != "materials"} for row in forecast]
        # An ongoing gap stays one alert as today advances. Counts are a stock
        # forecast. The air clock still considers requests, scripts and actual starts.
        edition = identity(ch.id, error, materials, [
            (m["month"], m["inventory"], m["new"],
             {kind: ("ongoing" if first == day.isoformat() else first)
              for kind, first in m["first_day_without_material"].items()},
             [_shortage_key(hit, day) for hit in m["timed_shortages"]])
            for m in months
        ])
        channels[ch.id] = {"months": months, "edition": edition, "materials": materials}
    return Preview(day, st.revision, reel, error, now, channels)


def desk_binding(air, member):
    if member:
        binding = air._newsroom_binding(member)
        if binding != "cue" and binding in air.wired_outputs:
            return binding
    return None


def brief(air, channel, member, reason, edition, now, *, items=None):
    binding = desk_binding(air, member)
    if not binding or air.store.mode() != PlaybackMode.LIVE:
        return
    dedup_key = f"{reason}:{channel}:{edition}"
    if reason == "calendar_review":
        previous = air.store.last_calendar_delivery(binding, channel)
        if previous:
            # Each delivered change begins a new comparison, including recovery
            # to earlier stock. Daily checks keep the same comparison.
            signal_id, last_edition = previous
            if edition == last_edition:
                return
            dedup_key = f"{dedup_key}:{signal_id}"
    air.store.enqueue_signal(
        binding=binding, kind=SignalKind.NEWSROOM_BRIEF,
        payload={"source": "editorial", "channel": channel, "recipient": member,
                 "reason": reason, "edition": edition, "items": items,
                 "tools": ["radio_status", "radio_newsroom"]},
        dedup_key=dedup_key,
        coalesce_key=None if items else f"{reason}:{channel}",
        restore_superseded=True,
        now=now,
    )


async def refresh_calendar(air):
    st = air.config.station
    if air.config.last_error or not air.uses_station_breaks:
        air.calendar_preview = None
        return
    now = float(air.clock())
    previous = air.calendar_preview
    if (previous and previous.current(air, st, now) and 0 <= now - previous.checked_at < 900
            and air.calendar_mode == air.store.mode()):
        return
    preview = await asyncio.to_thread(_build, st, now, air.breaks, air.breaks_error)
    now = float(air.clock())
    if not preview.current(air, air.config.station, now):
        return
    for channel, report in preview.channels.items():
        brief(air, channel, st.calendar_editor, "calendar_review", report["edition"], now)
    air.calendar_preview = preview
    air.calendar_mode = air.store.mode()


def awaiting_refresh(air, binding, payload, now):
    """Retain a durable alert across startup until its desk has a fresh view."""
    st = air.config.station
    # Continue the programme on the previous schedule, but hold editorial
    # deliveries until the current roster can be read again.
    if air.config.last_error:
        return True
    channel = payload.get("channel")
    if not any(c.id == channel and c.enabled for c in st.channels):
        return False
    if payload.get("reason") == "calendar_review":
        return (binding == desk_binding(air, st.calendar_editor) and air.uses_station_breaks
                and not (air.calendar_preview and air.calendar_preview.current(air, st, now)))
    if binding != desk_binding(air, st.news_editor):
        return False
    if payload.get("reason") == "news_review":
        return air.news_config_error and air.store.edition_pending(channel, payload.get("items"), now)
    return (payload.get("reason") == "news_unavailable"
            and datetime.fromtimestamp(now, st.tz()).date().isoformat() == payload.get("edition")
            and (air.news_config_error or
                 (channel in (air.news_feeds or {}) and channel not in air.news_updates)))


def editorial_current(air, st, ch, binding, payload, now):
    if air.config.last_error:
        return False
    reason = payload.get("reason")
    if reason == "day_plan":
        return air.briefs.day_plan_current(st, ch, binding, payload, now)
    if reason == "music_research":
        return air.briefs.music_current(st, ch, binding, payload, now)
    editor = st.calendar_editor if reason == "calendar_review" else st.news_editor
    if not editor or editor != payload.get("recipient") or binding != desk_binding(air, editor):
        return False
    if reason == "calendar_review":
        preview = air.calendar_preview
        return bool(preview and preview.current(air, st, now) and ch.id in preview.channels
                    and preview.channels[ch.id]["edition"] == payload.get("edition"))
    if air.news_config_error or ch.id not in (air.news_feeds or {}):
        return False
    if reason == "news_review":
        return bool(payload.get("items") and air.store.edition_pending(ch.id, payload["items"], now))
    if reason == "news_unavailable":
        update = air.news_updates.get(ch.id)
        return bool(update and update["unavailable"]
                    and datetime.fromtimestamp(now, st.tz()).date().isoformat() == payload.get("edition"))
    return False
