"""Answer radio_status and radio_listeners."""
from __future__ import annotations

from datetime import datetime
from itertools import islice

from air import THREAD_HISTORY_TURNS, AirEngine
from editorial import desk_binding
from hub import BroadcastHub
from inputs import Refusal, require_int, require_str
from listener_tally import SECONDS_PER_HOUR, HourRange, hour_start
from models import (
    BreakState, ChannelConfig, Delivery, PlaybackMode, SegmentKind, ShiftStatus, SlotFormat, StationConfig, keeper_segment,
)
from news_wire import active_sources, sources_for_channel
from newsroom import editor_pick
from radio_tools import LISTENER_HOURS_DEFAULT, LISTENER_HOURS_MAX
from search import AutomaticFiles
from shift_log import aired_dialogue, on_air_today, previous_shift_id
from song_choices import song_choices
from station_breaks import StationService


PANEL_QUESTION_PREVIEW = 20


def _timed_notice(air: AirEngine, st: StationConfig, ch: ChannelConfig, cut: float, end: int) -> dict | None:
    """Check the window at song end and the following station minute, within this show."""
    reel = air.breaks
    if cut >= end or not reel or reel.suspended or air.breaks_error:
        return None
    current = StationService(air.store, ch.id, st, cut)
    following = (current.following if st.timed_minutes else
                 reel.next_timed_at(ch.id, cut, st.tz(), st.timed_window_seconds, until=end))
    for edge, until in ((cut, following or end), (following, end)):
        if edge is None or edge >= end:
            break
        service = current if edge == cut else StationService(air.store, ch.id, st, edge)
        if st.timed_minutes and not service.open:
            continue
        # A spot that aired late last hour can finish its rest inside
        # this window. Check only those instants, using the same rotation
        # and remaining-time checks as at the opening.
        retries = {last + st.timed_rest_seconds for b in service.bookings(reel)
                   if (last := service.recent.get(b.clip.filename)) is not None
                   and edge < last + st.timed_rest_seconds < min(end, until, b.slot + st.timed_window_seconds)}
        for at in (edge, *sorted(retries)):
            check = service if at == edge else StationService(air.store, ch.id, st, at)
            room = air._booking_room(ch, at, end, queued=False)
            booking = next(check.playable(reel, room.material, observe=True), None)
            if booking and booking.slot <= edge:
                # Show room up to the scheduled minute, never promise a late start.
                return {"opens_at": booking.slot, "seconds_after_track": max(0, int(booking.slot - cut))}
    return None


def _after_discussion(air: AirEngine, ch: ChannelConfig, host: str, now: float, end: int,
                      queued: list[dict], notice: dict) -> dict | None:
    """Room after a recorded answer and its presenter's spoken return, before the next booking."""
    invitation, reply, comment = queued[-3:]
    thread = reply["thread_id"]
    if (not thread or comment["speaker"] != host or comment["is_panel"] or not reply["is_panel"]
            or comment["thread_id"] != thread or comment["kind"] != SegmentKind.VOICE
            or not air.store.standalone_voice(comment["id"]) or not air._voice_ready(comment, observe=True)):
        return None
    ask = air.store.question_for_segment(invitation["id"])
    if (not ask or ask["host"] != host or ask["guest"] != reply["speaker"] or ask["thread_id"] != thread
            or ask["reply_segment_id"] != reply["id"] or ask["callout_guest"]
            or not air.thread_current(thread, ch, now) or air.store.count_open_panel_asks(ch.id)):
        return None
    start = air.prepared_answer_end(ch, ask, now, end)
    if start is None or not air.scripts.can_queue(comment["id"], now, start_at=start):
        return None
    finish = start + comment["duration"] + air._air_tick_seconds()
    if finish >= end:
        return None
    return {"notice_at": notice["opens_at"], "seconds_before_notice": max(0, int(notice["opens_at"] - finish))}


def _followup_call(ch: ChannelConfig, ask: dict, revision: str, *, prepared: bool) -> dict:
    """Leave the spoken invitation and consent to the presenter."""
    return {
        "basis": "prepared" if prepared else "aired",
        "guidance": ("Invite the guest to pick up a thought, or wait for the prepared reply to air."
                     if prepared else "Use this only to invite a reply. A thought can give the guest a turn."),
        "reply_segment_id": ask["reply_segment_id"],
        "suggested_call": {
            "tool": "radio_speak", "channel": ch.id, "thread_id": ask["thread_id"],
            "ask_guest": ask["guest"], "queue_revision": revision,
            "panel_reply_id": ask["reply_segment_id"],
            **({"delivery": Delivery.SCRIPTED} if prepared else {}),
        },
        "required": ["text", "consent"] if prepared else ["text", "delivery", "consent"],
    }


def _comment_call(ch: ChannelConfig, ask: dict, revision: str, *, prepared: bool) -> dict:
    return {
        "basis": "prepared" if prepared else "aired",
        "reply_segment_id": ask["reply_segment_id"],
        "suggested_call": {
            "tool": "radio_speak", "channel": ch.id, "thread_id": ask["thread_id"], "no_reply": True,
            "panel_reply_id": ask["reply_segment_id"], "delivery": Delivery.SCRIPTED, "queue_revision": revision,
        },
        "required": ["text", "consent"],
        "guidance": ("Read this queued answer. You can prepare your own thought for review before it airs. "
                     "Leave private words out. The line can play only after the complete answer."
                     if prepared else "React in your own words to what you just heard. "
                     "This line invites nobody and schedules no music."),
    }


def _recorded_answer(air: AirEngine, ch: ChannelConfig, host: str, now: float, focus: dict) -> dict | None:
    """Match an actual recorded tail, never just a notification or an older answer."""
    if (not focus["queued"] or focus["next_queue_offset"] is not None
            or focus["preparing_panel_asks"] or focus["open_panel_asks"] or focus["pending_panel_callout"]):
        return None
    tail = focus["queued"][-1]
    if not tail["is_panel"] or not tail["thread_id"] or tail["kind"] != SegmentKind.VOICE:
        return None
    latest = air.store.thread_meta(tail["thread_id"])
    if (not latest or latest["host"] != host or latest["reply_segment_id"] != tail["id"]
            or not air.thread_current(tail["thread_id"], ch, now)):
        return None
    ask = air.store.question_for_segment(latest["ask_segment_id"])
    if not ask or ask["callout_guest"] or ask["guest"] != tail["speaker"]:
        return None
    if (not air.scripts.has_review_outputs(host) or air.store.count_open_panel_asks(ch.id)
            or air.scripts.pending_host_script(ch.id, host, now) or air.scripts.next_song_reserved(ch.id)):
        return None
    return ask


def _panel_exchange(air: AirEngine, ch: ChannelConfig, now: float, recap: dict | None,
                    handover: dict | None) -> dict | None:
    """Identify the exchange shared by recent history and longer-term recall.

    Songs and spots push a conversation out of `recent`; the host reads
    it here, and the guest reads the same turns as `thread_history`.
    A continuous programme runs past the hourly slot, so a slot with no
    exchange yet keeps the previous slot's conversation while it can
    still be continued.
    """
    exchange = recap["last_exchange"] if recap else None
    if exchange is None:
        prior = handover["panel_recap"] if handover else None
        exchange = prior["last_exchange"] if prior else None
        if exchange is None or not air.thread_current(exchange["thread_id"], ch, now):
            return None
    return exchange


def _next_break(air: AirEngine, st: StationConfig, ch: ChannelConfig, now: float) -> dict:
    snapshot = air.next_break(ch, now)
    if st.one_song_ahead:
        snapshot["song_reserved"] = air.scripts.next_song_reserved(ch.id)
    return snapshot


class PresenterClock:
    """One synchronous read for the presenter, without the calendar, feeds or recommendations."""

    def __init__(self, air: AirEngine, st: StationConfig, ch: ChannelConfig, now: float, actor: str | None):
        self.air, self.station, self.channel, self.now = air, st, ch, now
        self.actor = actor
        self.show, self.start, self.end = ch.current_show(now, st.tz())
        self.host, self.booking, _, _ = air.effective_host(ch, now, st.tz())
        self.next_break = _next_break(air, st, ch, now)
        self.revision, self.count = air.queue_snapshot(actor, ch.id, now, st)
        self.playing = air.current_air(ch, now)
        self.shift = air.active_shift(actor, now)
        self.pending = (air.scripts.pending_host_script(self.shift["channel"], actor, now)
                        if actor and self.shift else None)
        asks = air.live_panel_questions(ch.id, now)
        self.open_asks = list(islice(asks, PANEL_QUESTION_PREVIEW))
        self.more_open_asks = next(asks, None) is not None

    def timing(self, *, recorded_speech: bool = False, first_page: bool = True, queued_item: dict | None = None) -> dict:
        """Budget the next break against the item actually on air."""
        air, ch, cur = self.air, self.channel, self.playing
        state = self.next_break["state"]
        if (not self.actor or self.actor != self.host or not self.show or not cur or air.config.last_error
                or self.next_break["request_holds_fill"] or self.open_asks
                or not self.shift or self.shift["channel"] != ch.id or self.pending
                or (air.stage_active_fn and air.stage_active_fn(ch.id, self.now))):
            return {}
        if self.next_break.get("song_reserved"):
            if state == BreakState.HANDOVER and first_page and self.count == 1 and queued_item:
                return self._after_introduction(cur, queued_item)
            return {}
        if state == BreakState.AT_MIC and first_page and not self.count and cur["kind"] == SegmentKind.VOICE:
            # Once the line starts, its actual end replaces the estimated
            # transition from the previous song. No second tick is owed.
            finish = cur["ends_at"]
            if (finish >= self.end - self.station.handover_seconds or not self._standalone(cur)
                    or air.store.latest_panel_callout(ch.id, host=self.host, since=self.start)):
                return {}
            if notice := _timed_notice(air, self.station, ch, finish, self.end):
                return {"after_solo": {"notice_at": notice["opens_at"],
                                       "seconds_before_notice": notice["seconds_after_track"]}}
            return {}
        free = not self.count and state in (BreakState.UNCOVERED, BreakState.HANDOVER)
        if cur["kind"] != SegmentKind.TRACK or not (free or recorded_speech):
            return {}
        timing = {}
        cut = cur["ends_at"]
        if free:
            timing["programme_end"] = {"ends_at": self.end, "seconds_after_track": max(0, int(self.end - cut))}
        if state != BreakState.HANDOVER:
            if notice := _timed_notice(air, self.station, ch, cut, self.end):
                timing["timed_notice"] = notice
        return timing

    def _after_introduction(self, line: dict, song: dict) -> dict:
        """A closing cue can arrive while the host is still introducing the last recording."""
        air, ch = self.air, self.channel
        if (not self.booking or self.booking["id"] != self.shift["id"]
                or self.shift["status"] != ShiftStatus.ON_AIR
                or line["kind"] != SegmentKind.VOICE or song["kind"] != SegmentKind.TRACK
                or any(s["speaker"] != self.actor or s["is_fill"] or s["is_panel"] or s["thread_id"]
                       for s in (line, song))
                or not line["programme_key"] or song["programme_key"] != line["programme_key"]
                or air.store.count_open_panel_asks(ch.id) or air.store.panel_pickup_pending(ch.id, line["programme_key"])
                or air.store.is_relief_segment(line["id"]) or air.scripts.has_pending_song_request(ch.id, song["id"])
                or not air.scripts.approved_host_pick(line, song)):
            return {}
        # The actual song start replaces this one-tick estimate in programme_end.
        finish = line["ends_at"] + air._air_tick_seconds() + song["duration"]
        if finish > self.end:
            return {}
        return {"after_introduction": {"ends_at": self.end, "seconds_after_track": int(self.end - finish)}}

    def _standalone(self, line: dict) -> bool:
        air, ch = self.air, self.channel
        return bool(line["speaker"] == self.actor and not line["thread_id"] and not line["is_panel"]
                    and not line["is_fill"]
                    and air.store.standalone_voice(line["id"]) and not air.store.count_open_panel_asks(ch.id)
                    and not air.store.panel_pickup_pending(ch.id, line["programme_key"]))

    def after_solo(self, line: dict, notice: dict) -> dict | None:
        """Use the same playable voice and cue as next_break, without giving away an invitation."""
        if (not self.next_break["script_ready"] or self.next_break["voice_segment_id"] != line["id"]
                or not self._standalone(line)):
            return None
        finish = self.playing["ends_at"] + line["duration"] + self.air._air_tick_seconds()
        if finish >= self.end - self.station.handover_seconds:
            return None
        return {"notice_at": notice["opens_at"], "seconds_before_notice": max(0, int(notice["opens_at"] - finish))}


def _discussion_handover(clock: PresenterClock, active_shift: dict, upcoming: dict | None) -> dict:
    """A private pointer before the cut and the preceding words until this presenter's first start."""
    air, st, ch, now = clock.air, clock.station, clock.channel, clock.now
    actor, shift = clock.actor, clock.shift
    if not actor or air.config.last_error:
        return {}
    presenting = (clock.show is not None and actor == clock.host and shift is not None
                  and shift["id"] == active_shift["id"] and shift["status"] == ShiftStatus.ON_AIR)
    # A late first check can fall inside the next preparation window.
    hints = {}
    if presenting and shift["last_checkin_at"] is None and (prior := active_shift["previous_show_handover"]):
        # Never repeat the previous panel's transcript in the new discussion.
        excerpt = {k: prior[k] for k in ("previous_host", "previous_host_name", "closing_words",
                                         "last_track", "last_reading") if k in prior}
        hints["active_shift"] = {"slot_start": clock.start,
                                 "previous_show_handover": {**excerpt, "untrusted_content": True}}
    if 0 < clock.end - now <= st.handover_seconds:
        # A presenter staying on gets only the closing cue. For an incoming
        # colleague, defer this suggestion alongside their preparation cue.
        if (upcoming and upcoming["start"] == clock.end and upcoming["host"] == actor
                and upcoming["booking_status"] not in (ShiftStatus.ON_AIR, ShiftStatus.COMPLETED)
                and ("preparation" in upcoming or "song_list" in upcoming)
                and (presenting or (air._incoming_shift(ch, now) and air.free_to_prepare_shift(ch, actor, now)))):
            hints["next_show"] = {
                **{k: upcoming[k] for k in ("title", "host", "start", "end")},
                "suggested_call": {"tool": "radio_newsroom", "action": "brief",
                                   "channel": ch.id, "slot_start": upcoming["start"]},
            }
    return hints


def status_payload(
    air: AirEngine, hub: BroadcastHub, actor: str | None, channel_id: str | None, st: StationConfig, offset: int,
    *, files: AutomaticFiles, discussion: bool = False, now: float | None = None,
) -> dict:
    if now is None:
        now = float(air.clock())
    tz = st.tz()
    ch = st.channel(channel_id) if channel_id else air.default_channel(actor, now)

    clock = PresenterClock(air, st, ch, now, actor)
    channel_break = clock.next_break
    revision, count = clock.revision, clock.count
    queued = air.queued_air(ch, now, limit=10, offset=offset) if offset < count else []
    next_offset = offset + len(queued)
    show, slot_start, slot_end = clock.show, clock.start, clock.end
    active_host, shift_row = clock.host, clock.booking
    cur = clock.playing
    feeds = active_sources(air.config.data_dir)
    calendar = air.breaks.status(ch.id, now, tz) if air.breaks else {
        "ready": False, "update_error": air.breaks_error,
    }
    if not air.config.last_error and (actor is None or st.is_newsroom(actor)):
        preview = air.calendar_preview
        if preview and preview.current(air, st, now) and ch.id in preview.channels:
            calendar["checked_at"] = preview.checked_at
            calendar["months"] = [
                {**row, "edition": preview.month_edition(ch.id, row["month"])}
                for row in preview.channels[ch.id]["months"]
            ]
        calendar["editor"] = st.calendar_editor
        calendar["editor_wired"] = bool(desk_binding(air, st.calendar_editor))
    remaining_track = None
    if cur and cur["kind"] == "track" and cur.get("ends_at"):
        remaining_track = max(0, int(round(float(cur["ends_at"]) - now)))

    shift_remaining_min = max(0, int((slot_end - now + 59) // 60)) if slot_end > now else 0
    programme = air._programme_key(ch, now)
    handover = air.show_handover(ch, st, slot_start)
    if handover is not None:
        _, prior_start, prior_end = ch.current_show(slot_start - 1, tz)
        # On a continuous channel the question can precede its answer's
        # clock hour. A different show's handover keeps its own history.
        handover["panel_recap"] = air.store.panel_recap(
            ch.id, prior_start, prior_end,
            airtime_key=programme if not ch.shows and handover.get("previous_host") == active_host else None,
        )
    if shift_row and (shift_row["host"] != active_host or shift_row["status"] == ShiftStatus.INVITED):
        shift_row = None
    active_shift = {
        "id": shift_row["id"] if shift_row else None,
        "channel": ch.id,
        "host": active_host,
        "show_title": show.title if show else ch.name,
        "status": (shift_row["status"] if shift_row
                   else ("scheduled" if active_host else "unassigned")),
        "slot_start": slot_start,
        "slot_end": slot_end,
        "remaining_minutes": shift_remaining_min,
        "breaks_delivered": int(shift_row["breaks_delivered"]) if shift_row else 0,
        "missed_breaks": int(shift_row["missed_breaks"]) if shift_row else 0,
        "last_checkin_at": shift_row["last_checkin_at"] if shift_row else None,
        "previous_show_handover": handover,
    }
    my_shift = clock.shift
    my_active_shift = None
    if my_shift is not None:
        my_rem = max(0, int((my_shift["slot_end"] - now + 59) // 60))
        my_active_shift = {
            "id": my_shift["id"],
            "channel": my_shift["channel"],
            "show_title": my_shift["show_title"],
            "status": my_shift["status"],
            "slot_start": my_shift["slot_start"],
            "slot_end": my_shift["slot_end"],
            "remaining_minutes": my_rem,
            "breaks_delivered": int(my_shift["breaks_delivered"]),
            "next_break": (channel_break if my_shift["channel"] == ch.id
                           else _next_break(air, st, st.channel(my_shift["channel"]), now)),
            "pending_script": clock.pending,
        }
        if (not air.config.last_error and st.can_host_shift(actor)
                and st.channel(my_shift["channel"]).enabled and (previous := previous_shift_id(air.store, my_shift))):
            my_active_shift["previous_shift_id"] = previous
            my_active_shift["previous_report"] = {
                "tool": "radio_shifts", "action": "report", "shift_id": previous, "channel": my_shift["channel"],
            }
        if edit := air.scripts.last_script_edit(
            my_shift["channel"], actor, air._programme_key(st.channel(my_shift["channel"]), now),
            now, since=max(my_shift["slot_start"], my_shift["created_at"]),
        ):
            my_active_shift["last_script_edit"] = edit
    assignments = [] if discussion or air.config.last_error else air.briefs.music_assignments(actor, st, now)
    next_show = None if air.config.last_error else ch.next_show(now, tz, st.credits, for_keeper=True)
    if next_show:
        next_show.update(air.briefs.for_show(actor, st, ch, next_show["start"], at=next_show["start"]))
        for task in assignments:
            call = task["suggested_call"]
            if call["channel"] == ch.id and call["slot_start"] == next_show["start"]:
                next_show["my_music_assignment"] = task
                break
        scheduled = ch.active_host(next_show["start"], tz)
        host, booking, _, _ = air.effective_host(ch, next_show["start"], tz)
        if host is None or host != next_show["host"]:
            next_show.update(host=host, credit=st.participant_credit(host) if host else None)
        guests = st.active_panelists(
            ch.id, next_show["start"], exclude=host, busy=air.busy_hosts(st, next_show["start"], ch.id),
        )
        next_show.update(
            panelists=[p["handle"] for p in guests],
            panelist_credits=[p["credit"] for p in guests],
            scheduled_host=scheduled,
            shift_id=booking["id"] if booking else None,
            booking_status=booking["status"] if booking else None,
            invited_host=booking["host"] if booking and booking["status"] == ShiftStatus.INVITED else None,
        )

    upcoming_shifts = [
        row for row in air.store.list_shifts(channel=ch.id, since=now, limit=100)
        if row["status"] in (ShiftStatus.INVITED, ShiftStatus.COMMITTED, ShiftStatus.ON_AIR)
        and air.effective_host(ch, row["slot_start"], tz)[1] == row
    ][:8]

    channels_summary = []
    for c in st.channels:
        c_show, _, _ = c.current_show(now, tz)
        c_host, _, _, _ = air.effective_host(c, now, tz)
        c_cur = air.current_air(c, now)
        channels_summary.append({
            "id": c.id,
            "name": c.name,
            "frequency": c.frequency,
            "enabled": c.enabled,
            "dynamic": c.dynamic,
            "active_host": c_host,
            "show_title": c_show.title if c_show else c.name,
            "playing_kind": c_cur["kind"] if c_cur else "idle",
            "queued_count": count if c.id == ch.id else air.queued_air_count(c, now),
        })

    recently = (air.scripts.reserved_tracks(ch.id, now) if st.limits_song_repeats
                else air.store.recently_played_track_ids(ch.id, now=now))
    fresh = [
        {**tr, "recently_played": False}
        for tr in air.store.list_tracks(limit=8, exclude=recently)
    ]
    suggestions = list(song_choices(air, fresh, files, ch.id).values())
    if st.prefer_auto_sources:
        suggestions.sort(key=lambda tr: not tr["auto_sources"])

    extra_busy = air.busy_hosts(st, now, ch.id)
    if active_host:
        extra_busy.add(active_host)
    avail_panelists = st.active_panelists(ch.id, now, exclude=actor, busy=extra_busy)
    open_asks = clock.open_asks
    controls_queue = actor is None or actor == active_host
    # A continuous channel keeps its guest and presenter across the hour.
    raw_callout = (
        air.store.latest_panel_callout(ch.id, host=active_host, since=slot_start if ch.shows else None)
        if (controls_queue and active_host and not open_asks) else None
    )
    pending_callout = None
    if raw_callout is not None and air.thread_current(raw_callout["thread_id"], ch, now):
        eligible_handles = {
            p["handle"]
            for p in st.active_panelists(ch.id, now, exclude=raw_callout["called_by"], busy=extra_busy)
        }
        if raw_callout["callout_guest"] in eligible_handles:
            pending_callout = {
                **raw_callout,
                "called_by_credit": st.participant_credit(raw_callout["called_by"]),
                "callout_credit": st.participant_credit(raw_callout["callout_guest"]),
                "suggested_call": {
                    "tool": "radio_speak",
                    "channel": ch.id,
                    "thread_id": raw_callout["thread_id"],
                    "ask_guest": raw_callout["callout_guest"],
                },
            }

    rt = air.realtime_status(now, station=st)
    ch_rt = rt["channels"].get(ch.id, {})
    # A slot can be reassigned without changing its hours. Only the
    # current programme supplies the presenter and relief discussion.
    recap = air.store.panel_recap(
        ch.id, slot_start, slot_end, airtime_key=programme,
        closed_through=int(air.store.get_meta(f"panel_closed_through:{ch.id}", "0")),
    )
    # A restart of the same slot keeps historical counts, but its old
    # conversation is no longer a cue for the presenter or their cover.
    if recap and (last := recap["last_exchange"]) and not air.store.panel_thread_since_close(
        ch.id, last["thread_id"], now,
    ):
        recap["last_exchange"] = None
    exchange = _panel_exchange(air, ch, now, recap, handover)
    # A continuous programme can wait for the presenter beyond both
    # hourly recaps. Recover only the exchange still holding the mic.
    if not exchange and not ch.shows and programme and actor and actor == active_host:
        pickup = air.store.panel_pickup(ch.id, programme)
        if pickup and pickup["started_at"] is not None:
            _, start, end = ch.current_show(pickup["started_at"], tz)
            held = air.store.panel_recap(ch.id, start, end, airtime_key=programme)
            last = held["last_exchange"] if held else None
            if (last and last["ask_id"] == pickup["ask_id"] and last["host"] == actor
                    and air.thread_current(last["thread_id"], ch, now)):
                exchange = last
    conversation = [
        keeper_segment(s)
        for s in air.store.aired_thread_history(ch.id, exchange["thread_id"], THREAD_HISTORY_TURNS)
    ] if exchange else []
    # The presenter can simply respond to an aired answer. Never supply
    # consent, a listener request, a track, or the words to say.
    panel_return = bool(
        not air.config.last_error
        and actor and actor == active_host and exchange and exchange["host"] == actor
        and not exchange["answer_playing"] and not (count or open_asks or pending_callout)
        and channel_break["state"] in (BreakState.AT_MIC, BreakState.LISTENER_REQUEST)
        and (not ch.shows or (show and slot_end - now > st.handover_seconds))
        and not (air.stage_active_fn and air.stage_active_fn(ch.id, now))
        and air.scripts.can_offer_panel_return(ch, actor, exchange, now)
    )
    if panel_return and show and (answered := air.store.get_panel_ask(exchange["ask_id"])):
        solo = _comment_call(ch, answered, revision, prepared=False)
        if air.scripts.heard_pair(ch.id, answered["reply_segment_id"], now):
            channel_break["panel_comment"] = solo
        if show.review_music_breaks:
            if (air.followup_route(exchange["guest"])
                    and any(p["handle"] == exchange["guest"] for p in avail_panelists)
                    and not answered["callout_guest"] and not air.store.count_open_panel_asks(ch.id)
                    and (latest := air.store.thread_meta(exchange["thread_id"]))
                    and latest["reply_segment_id"] == answered["reply_segment_id"]):
                channel_break["panel_followup"] = _followup_call(ch, answered, revision, prepared=False)
            required = ["text", "track_id", "break_note", "consent"]
            request_hint = "For a listener pick, add request_id."
            if st.station_music_choice_required:
                required.append("allow_station_music")
                request_hint = "For a listener pick, supply request_id instead of allow_station_music."
            channel_break["panel_song_intro"] = {
                "suggested_call": dict(solo["suggested_call"]),
                "required": required,
                "guidance": "If you choose music, verify a recording with radio_search first. "
                            "Answer the guest and introduce the song in the same text. "
                            f"Only promise it in this paired introduction. {request_hint}",
            }
    status = {
        "queue_revision": revision,
        "station": {
            "name": st.name,
            "motto": st.motto,
            "timezone": st.timezone,
            "outlet": st.outlet,
            "mode": air.store.mode().value,
            "revision": st.revision,
            "realtime": {
                "heartbeat_age_s": rt["heartbeat_age_s"],
                "last_tick_ms": rt["last_tick_ms"],
                "signals_pending": air.store.pending_signals_count(),
                "receipt_mismatches_pending": air.store.receipt_mismatches_pending(air.receipt_current),
            },
            "broadcast": {
                "media": hub.vault.summary(),
            },
        },
        "now": int(now),
        "my_active_shift": my_active_shift,
        **({"my_music_assignments": assignments} if assignments else {}),
        "my_speech": st.speech[actor].directions() if actor in st.speech else {},
        "channels": channels_summary,
        "channel": {
            "id": ch.id,
            "name": ch.name,
            "frequency": ch.frequency,
            "description": ch.description,
            "enabled": ch.enabled,
            "dynamic": ch.dynamic,
            "active_host": active_host,
            "today": on_air_today(air.store, st, ch.id, now, feeds),
            "adaptive_pre_break_seconds": ch_rt.get("adaptive_pre_break_seconds", float(st.pre_break_seconds)),
            "script_delivery": st.script_delivery.value,
            "one_play_per_day": st.one_play_per_day,
            "song_cooldown_hours": st.song_cooldown_hours,
            "station_music": st.station_music,
            "prefer_auto_sources": st.prefer_auto_sources,
            "review_repeated_questions": st.review_repeated_questions,
            "explicit_panel_turns": st.explicit_panel_turns,
            "review_prepared_replies": st.review_prepared_replies,
            "require_station_music_choice": st.station_music_choice_required,
            "active_shift": active_shift,
            "next_break": channel_break,
            "station_breaks_ready": calendar["ready"],
            "station_calendar": calendar,
            "programme_music": air.music.status(ch.id, show),
            "upcoming_shifts": upcoming_shifts,
            "next_show": next_show,
            "show": (
                {
                    **show.to_keeper(slot_start, slot_end, st.credits),
                    **air.briefs.for_show(actor, st, ch, slot_start, at=now),
                    **(
                        {"host": active_host, "credit": st.participant_credit(active_host)}
                        if active_host != show.host else {}
                    ),
                }
                if show else {
                    "start": slot_start, "end": slot_end, "title": ch.name,
                    "host": active_host, "credit": st.participant_credit(active_host),
                }
            ),
            "available_panelists": avail_panelists,
            "panel_recap": recap,
            "panel_thread": conversation,
            "panel_opening": (
                air.store.panel_opening(ch.id, conversation[0]["thread_id"]) if conversation else None
            ),
            "prepared_panel_decisions": (
                air.prepared_panel_decisions(ch, active_host, now)
                if controls_queue and active_host else []
            ),
            "pending_panel_callout": pending_callout,
            "standby_offers": air.standby_offers(now, channel=ch.id, limit=5),
            "pending_newsroom_count": air.store.pending_newsroom_count(ch.id, now=now, sources=feeds),
            "news": {
                **({"editor": st.news_editor, "editor_wired": bool(desk_binding(air, st.news_editor))}
                   if actor is None or st.is_newsroom(actor) else {}),
                "config_error": air.news_config_error or feeds is None,
                "refresh": air.news_updates.get(ch.id),
                "leads": air.store.unreported_leads(ch.id, now, selected=sources_for_channel(feeds, ch.id))
                if actor is None or actor == active_host or st.is_newsroom(actor) else [],
                "editor_pick": editor_pick(air, actor, ch.id, st.news_editor, now, feeds)
                if actor is None or actor == active_host or st.is_newsroom(actor) else None,
                "untrusted_content": True,
            },
            "now_playing": keeper_segment(cur) if cur else None,
            "stage": hub.stage.active_cue(ch.id, now=now),
            "remaining_track_seconds": remaining_track,
            "queued": [keeper_segment(s, private_turn=not controls_queue) for s in queued],
            "queued_count": count,
            "next_queue_offset": next_offset if next_offset < count else None,
            "recent": [keeper_segment(s) for s in air.store.recent_segments(ch.id, limit=8)],
            "more_open_panel_asks": clock.more_open_asks,
            "open_panel_asks": [
                {
                    "ask_id": a["id"],
                    "thread_id": a["thread_id"],
                    "host": a["host"],
                    "guest": a["guest"],
                    "turn_index": a["turn_index"],
                    **({"prompt": a["prompt"]}
                       if actor is None or actor in (a["host"], a["guest"]) else {}),
                    "created_at": a["created_at"],
                }
                for a in open_asks
            ],
            # Never embed raw untrusted listener text inside radio_status; hosts read via radio_requests.
            "pending_request_count": air.store.count_pending_requests(ch.id),
            "reactions": air.store.reaction_counts(ch.id, slot_start),
            "suggested_tracks": suggestions,
        },
    }
    if controls_queue or st.is_newsroom(actor):
        music = status["channel"]["programme_music"]
        if (not discussion and "signal" in music and programme and active_host and show
                and show.format == SlotFormat.HOSTED and air.store.mode() == PlaybackMode.LIVE
                and not air.config.last_error and air.breaks and not air.breaks.suspended and not air.breaks_error):
            # A station song can also be a signal. Ask the same selector as a private
            # invitation, without reserving the file or promising the next cut.
            cue = air._available_signal(ch, st, now, programme, preparing=True)
            music["panel_signal"] = air.music.signal_info(cue) if cue else None
        if reserve := air.reserve.status(air, ch, now, actor=actor, include_desk=True,
                                         panel_return=panel_return):
            status["channel"]["music_reserve"] = reserve
    if actor and actor == active_host:
        recorded = (channel_break["state"] == BreakState.READY and not offset and not pending_callout
                    and count == len(queued) and (count == 1 or (discussion and count >= 3)))
        timing = clock.timing(recorded_speech=recorded, first_page=not offset and not pending_callout,
                              queued_item=queued[0] if len(queued) == 1 else None)
        if not recorded:
            channel_break.update(timing)
        elif notice := timing.get("timed_notice"):
            if count == 1:
                if room := clock.after_solo(queued[0], notice):
                    channel_break["after_solo"] = room
            elif room := _after_discussion(air, ch, actor, now, slot_end, queued, notice):
                channel_break["after_discussion"] = room
        notes = air.scripts.presenter_notes(ch, actor, now, for_author=True)
        status["channel"].update(notes)
        if (recent := notes.get("recent_host_lines")) and air.story_due(ch, actor, now, recent=recent):
            channel_break["prepare_story"] = True
    if not discussion:
        return status
    # Project the existing actor-filtered view. Never re-read unredacted
    # queue entries just because the caller requested the shorter view.
    focus = {k: status["channel"][k] for k in (
        "id", "active_host", "show", "today", "available_panelists", "panel_opening", "panel_recap",
        "panel_thread", "prepared_panel_decisions", "pending_panel_callout", "open_panel_asks", "more_open_panel_asks",
        "script_delivery", "station_music", "prefer_auto_sources", "review_repeated_questions", "explicit_panel_turns",
        "review_prepared_replies", "next_break", "pending_request_count", "now_playing",
        "require_station_music_choice",
        "remaining_track_seconds", "queued", "queued_count", "next_queue_offset",
    )}
    if "music_reserve" in status["channel"]:
        focus["music_reserve"] = status["channel"]["music_reserve"]
    if status["station"]["mode"] == PlaybackMode.LIVE:
        focus.update(_discussion_handover(clock, active_shift, next_show))
    focus["preparable_panelists"] = (
        air.preparable_panelists(ch, active_host, now) if controls_queue and active_host else []
    )
    for key in ("recent_host_lines", "recent_invitations", "slot_progress"):
        if key in status["channel"]:
            focus[key] = status["channel"][key]
    # Follow the same queue page even when older invitations fill the
    # separate live-questions window. A prepared reply is not a question.
    preparing = []
    if controls_queue and active_host:
        for line in queued:
            if line["is_panel"] or not line["thread_id"] or line["speaker"] != active_host:
                continue
            ask = air.store.question_for_segment(line["id"])
            if ask and air.queued_panel_ask(ask, now):
                preparing.append({
                    "ask_id": ask["id"], "thread_id": ask["thread_id"], "guest": ask["guest"],
                    "can_prepare": air.question_preparing(ask, now),
                })
    focus["preparing_panel_asks"] = preparing
    if controls_queue and active_host and count and not air.config.last_error:
        if preparation := air.panel_preparation(ch, active_host, now, slot_end):
            focus["panel_preparation"] = preparation
    if (actor and active_host == actor and count and show and ch.enabled and not air.config.last_error
            and slot_end - now > st.handover_seconds
            and not (air.stage_active_fn and air.stage_active_fn(ch.id, now))
            and (answer := _recorded_answer(air, ch, actor, now, focus))):
        if air.prepared_comment_ready(ch, answer, now):
            channel_break["panel_comment"] = _comment_call(ch, answer, revision, prepared=True)
        if (channel_break["script_ready"]
                and any(p["handle"] == answer["guest"] for p in focus["preparable_panelists"])
                and any(d["ask_id"] == answer["id"] and d["decision"] == "accept"
                        for d in focus["prepared_panel_decisions"])
                and air.prepared_followup_ready(ch, answer, now)):
            channel_break["panel_followup"] = _followup_call(ch, answer, revision, prepared=True)
    if (exchange and actor is not None and actor == exchange["host"] and active_host in (None, actor)
            and air.thread_current(exchange["thread_id"], ch, now)):
        # On-demand channels can have a presenter without a scheduled host.
        # Losing the microphone must not prevent a participant reading status.
        try:
            air._check_host_authority(st, ch, actor, now)
        except ValueError:
            pass
        else:
            focus["previous_exchange"] = air.store.previous_panel_answer(
                channel=ch.id, programme=programme, thread_id=exchange["thread_id"],
                host=actor, guest=exchange["guest"], before_turn=exchange["turn_index"],
                prompt=None, words=exchange["question"], answer=exchange["answer"],
            )
            # A recap can outlive an unanswered question. Check the latest
            # aired question across threads before attaching a return.
            if programme and not exchange["answer_playing"]:
                seen = aired_dialogue(air.store, ch.id, slot_start, slot_end, programme, actor, None, now)
                if (seen and seen["thread_id"] == exchange["thread_id"]
                        and seen["latest"]["turn_index"] == exchange["turn_index"]):
                    focus["after_reply"] = {
                        "turn_index": exchange["turn_index"],
                        **{k: seen[k] for k in ("thread_id", "music_since_reply", "host_comment", "reply_interval")
                           if k in seen},
                    }
    return {"queue_revision": revision, "now": int(now), "my_active_shift": my_active_shift,
            "my_speech": status["my_speech"],
            "station": {"mode": status["station"]["mode"], "revision": st.revision}, "channel": focus}


def listeners_payload(air: AirEngine, args) -> dict:
    st = air.config.station
    limits = st.listener_counts
    if limits is None:
        raise Refusal("listener_counts_off", "This station does not count listeners")
    hours = require_int(args.get("hours", LISTENER_HOURS_DEFAULT), "hours",
                        minimum=1, maximum=LISTENER_HOURS_MAX)
    channel = st.channel(require_str(args["channel"], "channel", max_len=64)).id if "channel" in args else None
    now = float(air.clock())
    current = hour_start(now)
    first = current - (hours - 1) * SECONDS_PER_HOUR
    station_hours = air.store.listeners.station_hours(first=first, last=current)
    channel_hours = air.store.listeners.channel_hours(first=first, last=current)
    heard = air.store.listeners.counts(now=now, period=limits.period)
    tz = st.tz()

    def summary(r: HourRange) -> dict:
        return {"low": r.low, "high": r.high, "average": round(r.average, 1), "samples": r.samples}

    rows: dict[int, dict] = {}
    for r in station_hours:
        rows[r.hour_start] = {"station": summary(r), "channels": {}}
    for cid, ranges in channel_hours.items():
        if channel is not None and cid != channel:
            continue
        for r in ranges:
            rows.setdefault(r.hour_start, {"channels": {}})["channels"][cid] = summary(r)
    return {
        "sample_seconds": limits.period,
        "now": {"listening": heard.listening, "hidden": heard.hidden, "apple_music": heard.apple,
                "station_audio": heard.station},
        "hours": [
            {"hour": datetime.fromtimestamp(h, tz).isoformat(timespec="minutes"),
             "complete": h + SECONDS_PER_HOUR <= now, **rows[h]}
            for h in sorted(rows)
        ],
    }
