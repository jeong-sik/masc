"""Answer radio_newsroom: the desk's leads, headlines, calendar and briefs."""
from __future__ import annotations

from air import AirEngine
from inputs import Refusal, fields, require_bool, require_enum, require_int, require_str
from models import (
    Delivery, NewsroomKind, NewsroomStatus, PlaybackMode, SignalKind, identity, plain, slug, spoken,
    token,
)
from news_wire import FEEDS, active_sources, article_for_sources, publication_check, retire_news
from programme_briefs import ACTIONS as BRIEF_ACTIONS
from radio_tools import NEWSROOM_ACTIONS
import reserve_desk
from reserve_desk import offer_music
import show_songs


def _readable_lead(air: AirEngine, actor: str | None, item_id: str, channel: str | None) -> dict:
    return _readable_lead_at(air, actor, item_id, channel, float(air.clock()),
                             active_sources(air.config.data_dir))


def _readable_lead_at(air: AirEngine, actor: str | None, item_id: str, channel: str | None,
                      now: float, feeds) -> dict:
    st = air.config.station
    item = air.store.get_newsroom_item(item_id)
    if (not item or not item.get("source") or (channel is not None and item["channel"] != channel)
            or item["status"] not in (NewsroomStatus.PENDING, NewsroomStatus.APPROVED)):
        raise Refusal("not_found", "Choose an active wire lead from radio_status")
    ch = st.channel(item["channel"])
    if actor is not None and not st.is_newsroom(actor):
        if actor != air.effective_host(ch, now, st.tz())[0]:
            raise Refusal("unauthorized_host", "Only the current presenter and newsroom can read the source")
    item = article_for_sources(air.store, item, now, feeds)
    if (air.config.last_error or not ch.enabled or not item
            or not item["source"]["published_at"] <= now < item["source"]["expires_at"]):
        raise Refusal("source_unavailable", "This feed or edition is no longer available")
    return item


def editor_pick(air: AirEngine, actor: str | None, channel: str, editor: str | None, now: float, feeds) -> dict | None:
    if not feeds or not feeds.get(channel):
        return None
    for row in air.store.editor_picks(channel, editor, now):
        pick = dict(row)
        if air.scripts.newsroom_reserved(pick["item_id"]):
            continue
        try:
            item = _readable_lead_at(air, actor, pick["item_id"], channel, now, feeds)
        except Refusal:
            continue
        if pick.pop("edition") == air.store.wire_edition(item):
            pick["recommend_until"] = min(pick["recommend_until"], item["source"]["expires_at"])
            return {**pick, "title": item["title"], "source": item["source"], "untrusted_content": True}
    return None


def _recommend(air: AirEngine, actor: str | None, item_id: str, args: dict):
    """Pass a dated citation across shifts. The editor's private copy never enters the booth."""
    channel = slug(args["channel"], "channel") if "channel" in args else None
    item = _readable_lead(air, actor, item_id, channel)
    air.scripts.check_newsroom_available(item_id)
    source = item["source"]
    if actor is not None and actor != air.config.station.news_editor:
        raise Refusal("editor_only", "Only the assigned news editor or operator can recommend a story")
    now = float(air.clock())
    start = require_int(args["recommend_from"], "recommend_from") if "recommend_from" in args else now
    end = (require_int(args["recommend_until"], "recommend_until")
           if "recommend_until" in args else source["expires_at"])
    if not source["published_at"] <= start < end <= source["expires_at"] or end <= now:
        raise Refusal("invalid_window", "Choose a live or upcoming window inside the publication period")
    air.store.record_editor_pick(item, actor, now, start, end)
    return item


def _calendar_materials(air: AirEngine, actor: str | None, args: dict) -> dict:
    fields(args, ("action", "channel", "month"), ("offset", "limit", "edition"))
    st = air.config.station
    if actor is not None and not st.is_newsroom(actor):
        raise Refusal("newsroom_only", "Only the newsroom and operator may inspect station material")
    channel = slug(args["channel"], "channel")
    st.channel(channel)
    month = require_str(args["month"], "month", max_len=7)
    offset = require_int(args.get("offset", 0), "offset", minimum=0)
    limit = require_int(args.get("limit", 10), "limit", minimum=1, maximum=100)
    preview = air.calendar_preview
    if (not preview or not preview.current(air, st, air.clock())
            or channel not in preview.channels):
        raise Refusal("calendar_unavailable", "No current schedule forecast. Check radio_status later.")
    report = preview.channels[channel]
    if month not in report["materials"]:
        raise Refusal("invalid_month", "Choose a month listed by station_calendar.months.")
    edition = preview.month_edition(channel, month)
    if (offset or "edition" in args) and args.get("edition") != edition:
        raise Refusal("calendar_changed", "Read the current month edition and restart from the first page.")
    rows = report["materials"][month]
    page = rows[offset:offset + limit]
    after = offset + len(page)
    return {
        "channel": channel, "month": month, "edition": edition,
        "checked_at": preview.checked_at, "timezone": st.tz().key,
        "items": page, "total": len(rows), "next_offset": after if after < len(rows) else None,
    }


def _press_selection(air: AirEngine, actor: str | None, args: dict):
    st = air.config.station
    ch = st.channel(slug(args["channel"], "channel"))
    now = float(air.clock())
    if actor is not None and not st.is_newsroom(actor) and actor != air.effective_host(ch, now, st.tz())[0]:
        raise Refusal("unauthorized_host", "Only the current presenter and newsroom can read leads")
    feeds = active_sources(air.config.data_dir)
    if air.config.last_error or not ch.enabled or feeds is None:
        raise Refusal("source_unavailable", "Check the active channel and news feeds")
    return ch, now, feeds.get(ch.id, ())


def _headlines(air: AirEngine, actor: str | None, args: dict) -> dict:
    fields(args, ("action", "channel"), ("limit",))
    ch, now, selected = _press_selection(air, actor, args)
    limit = require_int(args["limit"], "limit", minimum=1, maximum=100) if "limit" in args else None
    leads = air.store.latest_by_feed(ch.id, now, selected)
    if limit is not None:
        leads = leads[:limit]
    sections = {}
    for lead in leads:
        section = FEEDS[lead["source"]["source_id"]].section
        sections.setdefault(section, []).append(lead)
    return {
        "channel": ch.id, "checked_at": now, "timezone": air.config.station.tz().key,
        "edition": identity("radio-headlines", ch.id, sections), "sections": sections,
    }


def _lookup(air: AirEngine, actor: str | None, args: dict) -> dict:
    """Identify the article the presenter read, without fetching a caller-supplied URL."""
    fields(args, ("action", "channel", "source_url"))
    ch, now, selected = _press_selection(air, actor, args)
    item_id = air.store.wire_item_id(ch.id, require_str(args["source_url"], "source_url"))
    if item_id is None:
        raise Refusal("not_found", "Use the exact URL of an active wire lead on this channel")
    item = _readable_lead_at(air, actor, item_id, ch.id, now, {ch.id: selected})
    return {
        "channel": ch.id, "item_id": item_id, "edition": air.store.wire_edition(item),
        "title": item["title"], "source": item["source"], "untrusted_content": True,
    }


def _lead_deadlines(air: AirEngine, actor: str | None, args: dict) -> dict:
    fields(args, ("action", "channel"), ("status", "offset", "limit", "edition"))
    ch, now, selected = _press_selection(air, actor, args)
    status = require_enum(args.get("status", "pending"), "status", {"pending", "approved"})
    offset = require_int(args.get("offset", 0), "offset", minimum=0)
    limit = require_int(args.get("limit", 10), "limit", minimum=1, maximum=100)
    rows = air.store.lead_deadlines(ch.id, status, now, selected)
    edition = identity("radio-news-leads", ch.id, status, rows)
    if (offset or "edition" in args) and args.get("edition") != edition:
        raise Refusal("leads_changed", "Refresh the first page of news leads")
    page = rows[offset:offset + limit]
    after = offset + len(page)
    return {
        "channel": ch.id, "status": status, "edition": edition, "checked_at": now,
        "leads": page, "total": len(rows), "next_offset": after if after < len(rows) else None,
    }


async def handle_newsroom(air: AirEngine, actor: str | None, args: dict, mark_effect) -> dict:
    action = require_enum(args["action"], "action", NEWSROOM_ACTIONS)
    if action == "lookup":
        return _lookup(air, actor, args)
    if "source_url" in args:
        raise Refusal("invalid_fields", "Use source_url only with lookup, then resolve its item_id and edition")
    if action == "offer_music":
        return offer_music(air, actor, args, mark_effect)
    if action == show_songs.ACTION:
        return air.show_songs.choose(actor, args, mark_effect)
    if "track_id" in args:
        raise Refusal("invalid_fields", "Only offer_music accepts track_id")
    if "songs" in args:
        raise Refusal("invalid_fields", f"Only {show_songs.ACTION} accepts songs")
    if action in BRIEF_ACTIONS:
        report = await air.briefs.handle(actor, args, mark_effect)
        if action == "brief":
            request = reserve_desk.newsroom_request(
                air, actor, report["channel"], float(air.clock()), slot_start=report["slot_start"],
            )
            return {**request, **report}
        return report
    if {"slot_start", "brief_revision", "story_after_songs", "years_ago",
            "music_sources", "music_check", "excerpt"}.intersection(args):
        raise Refusal("invalid_fields", "Only programme preparation accepts a slot or brief revision")
    if action == "headlines":
        return _headlines(air, actor, args)
    if action == "leads":
        return _lead_deadlines(air, actor, args)
    if action == "resolve" and "spoken_text" in args and args.get("air_now") is not True:
        raise Refusal("invalid_fields", "For a bulletin use resolve with air_now=true, consent=true and "
                      "delivery=scripted. Do not submit spoken_text as an editor recommendation.")
    recommend = (action == "resolve" and not args.get("air_now", False)
                 and args.get("status") == "approved"
                 and require_bool(args.get("verified_source", False), "verified_source"))
    if recommend:
        fields(args, ("action", "item_id", "status", "verified_source"),
               ("channel", "air_now", "recommend_from", "recommend_until", "edition"))
    elif {"recommend_from", "recommend_until"}.intersection(args):
        raise Refusal("invalid_fields", "Only a checked wire approval can specify a recommendation window")
    if action == "calendar":
        return _calendar_materials(air, actor, args)
    if {"month", "offset"}.intersection(args) or ("edition" in args and action != "resolve"):
        raise Refusal("invalid_fields", "Only calendar and leads accept pages. Use a lookup edition with resolve.")
    delivery = None
    if "delivery" in args:
        if action in ("list", "read_source") or args.get("air_now") is not True:
            raise ValueError("delivery requires air_now=true on a bulletin or spot")
        delivery = Delivery(require_enum(args["delivery"], "delivery", set(Delivery)))
    st = air.config.station
    now = float(air.clock())

    if action == "read_source":
        fields(args, ("action", "item_id"), ("channel",))
        item_id = token(require_str(args["item_id"], "item_id", max_len=64))
        channel = slug(args["channel"], "channel") if "channel" in args else None
        item = _readable_lead(air, actor, item_id, channel)
        ready, preview = air.publisher_previews.lookup(item, now)
        if not ready:
            return {"item_id": item_id, "state": "checking"}
        if not preview:
            raise Refusal("source_unavailable", "Cannot confirm the publisher summary. Skip this lead.")
        return {"item_id": item_id, "state": "ready", "title": item["title"], "source": item["source"],
                "edition": air.store.wire_edition(item), "publication": publication_check(item, st.tz(), preview),
                "publisher_summary": preview.summary, "untrusted_content": True}

    if action == "list":
        ch_id = slug(require_str(args["channel"], "channel", max_len=64), "channel") if "channel" in args else None
        if ch_id is not None:
            st.channel(ch_id)
        status_raw = require_enum(
            args.get("status", "pending"), "status",
            {s.value for s in NewsroomStatus} | {"all"},
        )
        kind = NewsroomKind(require_enum(args["kind"], "kind", {k.value for k in NewsroomKind})) if "kind" in args else None
        lim = require_int(args.get("limit", 30), "limit", minimum=1, maximum=100)
        status_filter = None if status_raw == "all" else NewsroomStatus(status_raw)
        items = air.store.list_newsroom_items(
            channel=ch_id, status=status_filter, kind=kind, limit=lim, now=now,
            sources=active_sources(air.config.data_dir),
        )
        request = reserve_desk.newsroom_request(air, actor, ch_id, now)
        return {**request, "count": len(items), "items": items}

    if action == "submit":
        ch = (st.channel(slug(require_str(args["channel"], "channel", max_len=64), "channel"))
              if "channel" in args else air.default_channel(actor, now))
        if actor is not None and not (st.is_newsroom(actor) or st.is_host(actor)):
            air._check_host_authority(st, ch, actor, now)
        kind = NewsroomKind(require_enum(args.get("kind"), "kind", {k.value for k in NewsroomKind}))
        title = plain(require_str(args.get("title"), "title", max_len=140), 140)
        body = plain(require_str(args.get("body"), "body", max_len=1200), 1200)
        spoken_text = require_str(args["spoken_text"], "spoken_text", max_len=480) if "spoken_text" in args else None
        if spoken_text is not None:
            spoken_text = spoken(spoken_text, 480)
        priority = require_int(args.get("priority", 2), "priority", minimum=1, maximum=5)
        air_now = require_bool(args.get("air_now", False), "air_now")
        consent = require_bool(args["consent"], "consent") if "consent" in args else False

        if air_now:
            if kind not in (NewsroomKind.BULLETIN, NewsroomKind.SPOT):
                raise Refusal("invalid_kind", f"Only bulletin or spot items can be aired live (got '{kind.value}')")
            if consent is not True:
                raise Refusal("consent_required", "air_now=true requires explicit consent=true")
            if actor is not None and not st.is_newsroom(actor):
                air._check_host_authority(st, ch, actor, now)
            if not ch.enabled or air.store.mode() != PlaybackMode.LIVE:
                raise Refusal("channel_unavailable", f"Channel '{ch.id}' is not live")
            spoken(spoken_text or body, 480)
            return await air.air_newsroom_item(
                create_spec={
                    "channel": ch.id,
                    "kind": kind.value,
                    "author": actor or "operator",
                    "title": title,
                    "body": body,
                    "spoken_text": spoken_text,
                    "priority": priority,
                },
                actor=actor,
                consent=consent,
                spoken_text=spoken_text, delivery=delivery,
                mark_effect=mark_effect,
            )

        mark_effect()
        item = air.store.create_newsroom_item(
            channel=ch.id,
            kind=kind,
            author=actor or "operator",
            title=title,
            body=body,
            spoken_text=spoken_text,
            priority=priority,
            now=now,
        )

        active_host, _, _, _ = air.effective_host(ch, now, st.tz())
        notified: list[str] = []
        if active_host and active_host != actor:
            air.store.enqueue_signal(
                binding=air._host_binding(active_host),
                kind=SignalKind.NEWSROOM_BRIEF,
                payload={
                    "recipient": active_host,
                    "item_id": item["id"],
                    "channel": ch.id,
                    "kind": item["kind"],
                    "author": item["author"],
                    "title": item["title"],
                    "priority": item["priority"],
                    "tools": ["radio_newsroom", "radio_speak"],
                },
                dedup_key=f"news:{item['id']}:{active_host}",
                now=now,
            )
            notified.append(active_host)
        for member in st.all_newsroom():
            if member == actor or member in notified:
                continue
            air.store.enqueue_signal(
                binding=air._newsroom_binding(member),
                kind=SignalKind.NEWSROOM_BRIEF,
                payload={
                    "recipient": member,
                    "desk": True,
                    "item_id": item["id"],
                    "channel": ch.id,
                    "kind": item["kind"],
                    "author": item["author"],
                    "title": item["title"],
                    "priority": item["priority"],
                    "tools": ["radio_newsroom"],
                },
                dedup_key=f"news:{item['id']}:{member}",
                now=now,
            )
            notified.append(member)
        return {"item": item, "notified": notified}

    if action == "resolve":
        item_id = token(require_str(args.get("item_id"), "item_id", max_len=64))
        air_now = require_bool(args.get("air_now", False), "air_now")
        checked = require_bool(args.get("verified_source", False), "verified_source")
        channel = slug(args["channel"], "channel") if "channel" in args else None
        if "edition" in args:
            if channel is None or not checked or not (air_now or recommend):
                raise Refusal("invalid_fields", "Resolve a checked edition on its channel for broadcast or recommendation")
            edition = token(require_str(args["edition"], "edition", max_len=64))
            lead = _readable_lead(air, actor, item_id, channel)
            if edition != air.store.wire_edition(lead):
                raise Refusal("edition_changed", "Look up the article again and recheck its source before resolving")
        retire_news(air, now)
        existing = air.store.get_newsroom_item(item_id)
        if existing is None or (channel is not None and channel != existing["channel"]):
            raise Refusal("not_found", "Newsroom item not found")
        if checked and not existing.get("source"):
            raise Refusal("not_found", "Use lookup with channel and source_url to select an active wire article")
        if existing["status"] not in (NewsroomStatus.PENDING.value, NewsroomStatus.APPROVED.value):
            raise Refusal("invalid_state", f"Newsroom item is already '{existing['status']}'")
        ch = st.channel(existing["channel"])
        if actor is not None and not st.is_newsroom(actor):
            air._check_host_authority(st, ch, actor, now)
        consent = require_bool(args["consent"], "consent") if "consent" in args else False
        spoken_text = require_str(args["spoken_text"], "spoken_text", max_len=480) if "spoken_text" in args else None
        if air_now:
            if NewsroomKind(existing["kind"]) not in (NewsroomKind.BULLETIN, NewsroomKind.SPOT):
                raise Refusal("invalid_kind", f"Only bulletin or spot items can be aired live (got '{existing['kind']}')")
            return await air.air_newsroom_item(
                item=existing,
                verified_source=checked,
                actor=actor,
                consent=consent,
                spoken_text=spoken_text, delivery=delivery,
                mark_effect=mark_effect,
            )
        new_status = NewsroomStatus(
            require_enum(args.get("status"), "status", {"approved", "dismissed"})
        )
        with air.store.transaction():
            updated = air.store.update_newsroom_item(
                item_id, status=new_status, handled_by=actor or "operator", now=now,
            )
            if updated is None:
                raise Refusal("invalid_state", "Newsroom item was already aired or dismissed")
            if recommend:
                updated = _recommend(air, actor, item_id, args)
            elif new_status == NewsroomStatus.APPROVED and updated.get("source"):
                updated = _readable_lead(air, actor, item_id, ch.id)
            if new_status == NewsroomStatus.DISMISSED:
                air.scripts.dismiss_newsroom(item_id, now)
        mark_effect()
        return {"item": updated}

    raise Refusal("invalid_action", f"Unsupported newsroom action: {action}")
