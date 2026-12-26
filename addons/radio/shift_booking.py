"""Answer radio_shifts: read the grid, report on a shift, book, accept, decline and release."""
from __future__ import annotations

from datetime import datetime

from air import AirEngine
from inputs import Refusal, fields, require_enum, require_int, require_str
from models import ShiftStatus, SignalKind, SlotFormat, handle, programme_window, slug, token
from radio_tools import SHIFT_ACTIONS
from shift_log import host_aircheck, reflect, report as shift_report


def handle_shifts(air: AirEngine, actor: str | None, args: dict, mark_effect, self_review: dict | None = None) -> dict:
    action = require_enum(args["action"], "action", SHIFT_ACTIONS)
    if action == "reflect":
        fields(args, ("action", "shift_id", "reflection_revision", "self_review"), ("channel",))
    elif self_review is not None or "reflection_revision" in args:
        raise Refusal("invalid_fields", "Only reflect accepts self_review and reflection_revision")
    now = float(air.clock())
    st = air.config.station
    tz = st.tz()

    def _parse_day(raw_date: str | None) -> datetime:
        base = datetime.fromtimestamp(now, tz=tz).replace(hour=0, minute=0, second=0, microsecond=0)
        if not raw_date:
            return base
        try:
            y, m, d = (int(p) for p in raw_date.strip().split("-"))
            return datetime(y, m, d, tzinfo=tz)
        except (TypeError, ValueError) as exc:
            raise Refusal("invalid_input", "date must be YYYY-MM-DD") from exc

    if action == "list":
        ch_id = slug(require_str(args["channel"], "channel", max_len=64), "channel") if "channel" in args else None
        host_filter = handle(require_str(args["host"], "host", max_len=63)) if "host" in args else None
        day = _parse_day(require_str(args["date"], "date", max_len=16) if "date" in args else None)
        channels = [st.channel(ch_id)] if ch_id else [c for c in st.channels if c.enabled]
        grid = []
        for c in channels:
            for show in c.shows:
                s_ts, e_ts = programme_window(day, show.start_hour, show.end_hour)
                if s_ts >= e_ts:
                    continue
                eff_host, row, _, _ = air.effective_host(c, s_ts, tz)
                if row and row["status"] == ShiftStatus.COMPLETED and e_ts <= now:
                    eff_host = row["host"]
                if host_filter and eff_host != host_filter and (not row or row["host"] != host_filter):
                    continue
                grid.append({
                    "shift_id": row["id"] if row else None,
                    "channel": c.id,
                    "slot_index": show.index,
                    "start_hour": show.start_hour,
                    "end_hour": show.end_hour,
                    "slot_start": s_ts,
                    "slot_end": e_ts,
                    "show_title": show.title,
                    "host": eff_host,
                    "scheduled_host": show.host,
                    "invited_host": row["host"] if row and row["status"] == ShiftStatus.INVITED else None,
                    "format": show.format.value,
                    "status": (
                        "reading" if show.format is SlotFormat.READING
                        else row["status"] if row else ("scheduled" if eff_host else "open")
                    ),
                    "breaks_delivered": int(row["breaks_delivered"]) if row else 0,
                    "missed_breaks": int(row["missed_breaks"]) if row else 0,
                })
        return {
            "date": day.strftime("%Y-%m-%d"),
            "timezone": st.timezone,
            "my_active_shift": air.active_shift(actor, now),
            "shifts": grid,
        }

    if action == "book":
        if actor is not None and not st.is_host(actor):
            raise Refusal("unauthorized_host", f"'{actor}' is not configured as a broadcast host")
        ch_id = (
            slug(require_str(args["channel"], "channel", max_len=64), "channel")
            if "channel" in args else air.default_channel(actor, now).id
        )
        ch = st.channel(ch_id)
        if not ch.enabled:
            raise Refusal("invalid_slot", "Cannot book a disabled channel")
        target_host = handle(require_str(args["host"], "host", max_len=63)) if "host" in args else actor
        if not target_host:
            raise Refusal("invalid_input", "book requires host")
        if not st.can_host_shift(target_host):
            raise Refusal("invalid_host", f"'{target_host}' is not configured as a broadcast host")
        slot_index = require_int(args["slot_index"], "slot_index", minimum=0, maximum=99) if "slot_index" in args else None
        if slot_index is None:
            raise Refusal("invalid_input", "book requires slot_index")
        show = next((s for s in ch.shows if s.index == slot_index), None)
        if show is None:
            raise Refusal("invalid_slot", f"No show with slot_index={slot_index} on channel '{ch.id}'")
        if show.format is SlotFormat.READING:
            raise Refusal("reading_programme", "The station reads a book in this programme; it has no host shift")
        day = _parse_day(require_str(args["date"], "date", max_len=16) if "date" in args else None)
        s_ts, e_ts = programme_window(day, show.start_hour, show.end_hour)
        if s_ts >= e_ts:
            raise Refusal("invalid_slot", "The station clock skips this programme on the selected date")
        if e_ts <= now:
            raise Refusal("past_slot", "Cannot book a shift that has already ended")
        note = require_str(args["note"], "note", max_len=200) if "note" in args else ""
        # An existing commitment belongs to the booked host.
        present_host, existing_slot, _, _ = air.effective_host(ch, s_ts, tz)
        if (actor is not None and actor == target_host and existing_slot
                and air.store.shift_released(existing_slot, actor)):
            raise Refusal("shift_occupied", "A released presenter requires a new assignment")
        if (
            actor is not None
            and existing_slot is not None
            and existing_slot["status"] in (ShiftStatus.COMMITTED.value, ShiftStatus.ON_AIR.value)
            and existing_slot["host"] != target_host
        ):
            raise Refusal(
                "shift_occupied",
                f"Slot is already committed to '{existing_slot['host']}' on channel '{ch.id}'",
            )
        if actor is not None and existing_slot and existing_slot["status"] in (
            ShiftStatus.COMMITTED, ShiftStatus.ON_AIR,
        ):
            if actor != target_host:
                raise Refusal("shift_occupied", "A new invitation cannot replace a commitment")
            return {"shift": existing_slot}
        if actor is not None and s_ts <= now:
            owner, _, _, _ = air.effective_host(ch, now, tz)
            if actor != target_host or owner != actor:
                raise Refusal("shift_occupied", "Only the operator can replace an active presenter")
        # Self-booking or operator booking commits immediately; booking another host sends an invitation
        initial_status = (
            ShiftStatus.COMMITTED
            if (actor is None or actor == target_host)
            else ShiftStatus.INVITED
        )
        if s_ts <= now < e_ts and initial_status == ShiftStatus.COMMITTED:
            initial_status = ShiftStatus.ON_AIR
        if initial_status in (ShiftStatus.COMMITTED, ShiftStatus.ON_AIR):
            conflict = air.shift_conflict(target_host, ch.id, s_ts, e_ts)
            if conflict is not None:
                raise Refusal(
                    "shift_conflict",
                    f"Host '{target_host}' already has an overlapping shift commitment on channel '{conflict}'",
                )
            if actor is not None and present_host is not None and present_host != actor:
                raise Refusal("shift_occupied", f"Slot is scheduled for '{present_host}' on channel '{ch.id}'")
        mark_effect()
        saved = air.store.upsert_shift(
            channel=ch.id,
            slot_start=s_ts,
            slot_end=e_ts,
            show_title=show.title,
            host=target_host,
            status=initial_status,
            # A paused station can already have this host's queued intro
            # before the first live tick materializes the roster shift.
            continue_roster=(initial_status == ShiftStatus.ON_AIR and existing_slot is None
                             and present_host == target_host),
            note=note,
            now=now,
        )
        if initial_status == ShiftStatus.INVITED:
            air.store.enqueue_signal(
                binding=air._host_binding(target_host),
                kind=SignalKind.SHIFT_INVITE,
                payload={
                    "shift_id": saved["id"],
                    "channel": ch.id,
                    "host": target_host,
                    "show_title": show.title,
                    "slot_start": s_ts,
                    "slot_end": e_ts,
                    "invited_by": actor or "operator",
                },
                dedup_key=f"shift-inv:{saved['id']}:{target_host}",
                now=now,
            )
        return {"shift": saved}

    shift_id = token(require_str(args["shift_id"], "shift_id", max_len=64)) if "shift_id" in args else None
    if not shift_id:
        raise Refusal("invalid_input", f"{action} requires shift_id")
    existing_shift = air.store.get_shift_by_id(shift_id)
    if existing_shift is None:
        raise Refusal("not_found", "Shift not found")
    if action in ("report", "reflect"):
        owner = False
        if "channel" in args and args["channel"] != existing_shift["channel"]:
            raise Refusal("not_found", "Shift not found on this channel")
        if actor is not None:
            owner = (actor == existing_shift["host"] and st.can_host_shift(actor)
                     and existing_shift["status"] == ShiftStatus.COMPLETED)
            if (air.config.last_error or not (owner or st.is_newsroom(actor))
                    or not st.channel(existing_shift["channel"]).enabled):
                raise Refusal("forbidden", "Ask the newsroom or completed shift host for the report")
        if existing_shift["slot_end"] > now:
            raise Refusal("shift_not_over", "Use radio_status until this programme ends")
        if existing_shift["status"] != ShiftStatus.COMPLETED:
            raise Refusal("shift_not_completed", "Only a completed assignment has a programme report")
        if action == "reflect":
            if not owner:
                raise Refusal("forbidden", "Only the completed shift host can reflect")
            revision = require_int(args["reflection_revision"], "reflection_revision", minimum=0)
            return reflect(air.store, existing_shift, revision, self_review, mark_effect)
        result = shift_report(
            air.store, existing_shift,
            offset=require_int(args.get("offset", 0), "offset", minimum=0),
            limit=require_int(args.get("limit", 5), "limit", minimum=1, maximum=10),
        )
        if owner and (view := host_aircheck(air.store, existing_shift)):
            if view["reflection_revision"] == 0:
                view["suggested_call"] = {
                    "tool": "radio_shifts", "action": "reflect", "shift_id": shift_id,
                    "reflection_revision": view["reflection_revision"],
                }
                view["required"] = ["self_review"]
            result["my_aircheck"] = view
        return result
    if actor is not None and existing_shift["host"] != actor:
        raise Refusal("forbidden", f"Shift is assigned to '{existing_shift['host']}', not '{actor}'")
    note = require_str(args["note"], "note", max_len=200) if "note" in args else None

    if existing_shift["status"] == ShiftStatus.SUPERSEDED:
        raise Refusal("invalid_slot", "The original programme was removed")
    if action == "accept":
        if existing_shift["slot_end"] <= now:
            raise Refusal("past_slot", "Cannot accept a shift that has already ended")
        if actor is not None and existing_shift["status"] not in (ShiftStatus.INVITED.value, ShiftStatus.COMMITTED.value):
            raise Refusal("invalid_state", f"Cannot accept a shift in '{existing_shift['status']}' state")
        booked = st.channel(existing_shift["channel"])
        show, begin, end = booked.current_show(existing_shift["slot_start"], tz)
        if (show is None or show.title != existing_shift["show_title"]
                or show.format is SlotFormat.READING
                or not booked.enabled or not st.can_host_shift(existing_shift["host"])
                or (begin, end) != (existing_shift["slot_start"], existing_shift["slot_end"])):
            raise Refusal("invalid_slot", "The invited programme has changed")
        conflict = air.shift_conflict(existing_shift["host"], booked.id, begin, end)
        if conflict is not None:
            raise Refusal(
                "shift_conflict",
                f"Host '{existing_shift['host']}' already has an overlapping shift commitment on channel '{conflict}'",
            )
        target_status = (
            ShiftStatus.ON_AIR
            if existing_shift["slot_start"] <= now < existing_shift["slot_end"]
            else ShiftStatus.COMMITTED
        )
        mark_effect()
        saved = air.store.transition_shift(
            shift_id, target_status, expected_host=actor, note=note, now=now,
        )
        return {"shift": saved}

    if action == "decline":
        if existing_shift["status"] != ShiftStatus.INVITED.value and actor is not None:
            raise Refusal("invalid_state", "Only pending invitations may be declined; use release for upcoming shifts")
        mark_effect()
        saved = air.store.transition_shift(
            shift_id, ShiftStatus.DECLINED, expected_host=actor, note=note, now=now,
        )
        return {"shift": saved}

    if action == "release":
        if existing_shift["status"] in (
            ShiftStatus.COMPLETED.value, ShiftStatus.DECLINED.value, ShiftStatus.RELEASED.value,
        ):
            raise Refusal("invalid_state", f"Shift is already '{existing_shift['status']}'")
        if actor is not None and (
            existing_shift["status"] == ShiftStatus.ON_AIR.value
            or existing_shift["slot_start"] <= now < existing_shift["slot_end"]
        ):
            raise Refusal(
                "commitment_active",
                "Only the operator can release an active shift before slot_end",
            )
        mark_effect()
        saved = air.store.transition_shift(
            shift_id, ShiftStatus.RELEASED, expected_host=actor, note=note, now=now,
        )
        return {"shift": saved}

    raise Refusal("invalid_input", f"Unsupported shifts action: {action}")
