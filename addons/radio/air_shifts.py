"""Channel resolution, queue snapshots, roster/shift conflict checks, and listener priority methods for AirEngine."""

from __future__ import annotations

import asyncio
from collections.abc import Iterator
import math
import secrets
import time

from air_playback import THREAD_HISTORY_TURNS
from inputs import Refusal
from models import (
    LIVE_QUEUE,
    AskState,
    ChannelConfig,
    PanelQueue,
    PlaybackMode,
    RequestStatus,
    SegmentKind,
    SegmentStatus,
    ShiftStatus,
    SlotFormat,
    StandbyState,
    StationConfig,
    binding_id,
    identity,
)


class AirShiftsMixin:
    def default_channel(self, actor: str | None, now: float) -> ChannelConfig:
        st = self.config.station
        if actor:
            tz = st.tz()
            for ch in st.channels:
                if self.effective_host(ch, now, tz)[0] == actor:
                    return ch
        return st.channels[0]

    def _resolve_channel(self, channel_id: str | None, actor: str | None, now: float) -> ChannelConfig:
        if channel_id is not None:
            return self.config.station.channel(channel_id)
        return self.default_channel(actor, now)

    def controller_attached(self):
        """Scope new observations to this controller without invalidating an in-flight call."""
        self._incarnation.set(secrets.token_hex())
        self.store.controller_attached()

    def queue_snapshot(self, actor: str | None, channel: str, now: float, st: StationConfig) -> tuple[str, int]:
        host, _, start, end = self.effective_host(st.channel(channel), now, st.tz())
        # With timed notices a station song covers a presenter at work, so it
        # leaves their decision about the queue valid, as a notice would.
        entries = self.store.playout_identity(channel, station_songs=not st.timed_minutes)
        ch = st.channel(channel)
        key = self._programme_key(ch, now)
        eligible = sorted(s["id"] for s in self.store.queued_ownership(channel)
                          if self._matches_programme(s, ch, key, now))
        cover = self.store.station_songs(eligible) if st.timed_minutes else set()
        current = self.current_air(ch, now)
        # Automatic fill leaves the next opening unchanged unless it runs
        # all the way to signoff. Unscheduled channels have no signoff.
        current_id = None
        if current and ((ch.shows and current["ends_at"] >= end)
                        or any(row[0] == current["id"] for row in entries)):
            current_id = current["id"]
        revision = identity(
            "radio-queue-v3", self._incarnation.get(), st.revision, self.store.mode().value,
            actor, channel, host, start, end, self.store.stopped_at(channel), entries,
            key, current_id, [sid for sid in eligible if sid not in cover],
        )
        return revision, len(eligible)

    def queue_revision(self, actor: str | None, channel: str, now: float) -> str:
        return self.queue_snapshot(actor, channel, now, self.config.station)[0]

    def check_queue(self, actor: str | None, channel: str, now: float, expected: str | None):
        if expected is not None and self.queue_revision(actor, channel, now) != expected:
            raise Refusal("queue_changed", "Read radio_status again and review the queue before resubmitting.")

    @staticmethod
    def _shift_matches_roster(ch: ChannelConfig | None, row: dict, tz) -> bool:
        if ch is None or not ch.enabled:
            return False
        show, start, end = ch.current_show(row["slot_start"], tz)
        if not show and ch.shows:
            return False
        if show and show.format is SlotFormat.READING:
            # A booking made before the hour became a reading has no programme left to host.
            return False
        if row["roster_managed"] and ch.active_host(start, tz) != row["host"]:
            return False
        return (start, end, show.title if show else ch.name) == (
            row["slot_start"], row["slot_end"], row["show_title"],
        )

    def effective_host(self, ch: ChannelConfig, now: float, tz) -> tuple[str | None, dict | None, int, int]:
        """Use the accepted replacement for this exact occurrence, then the recurring roster."""
        show, start, end = ch.current_show(now, tz)
        if not ch.enabled or (ch.shows and show is None):
            return None, None, start, end
        if show is not None and show.format is SlotFormat.READING:
            # No booking applies, even one made for the same title and hours before the change.
            return None, None, start, end
        row = self.store.get_shift(ch.id, start)
        scheduled = ch.active_host(now, tz)
        if row and (row["slot_end"] != end or row["show_title"] != (show.title if show else ch.name)
                    or row["status"] == ShiftStatus.SUPERSEDED
                    or (row["roster_managed"] and row["status"] == ShiftStatus.ON_AIR
                        and row["host"] != scheduled)):
            row = None
        if (row and row["status"] in (ShiftStatus.INVITED, ShiftStatus.COMMITTED, ShiftStatus.ON_AIR)
                and not self.config.station.can_host_shift(row["host"])):
            # Match the next reconciliation without changing the database on read.
            # Only the cover has gone. Earlier releases still belong to this slot.
            row = {**row, "status": ShiftStatus.RELEASED.value, "note": "presenter_removed"}
        if row:
            state = ShiftStatus(row["status"])
            if state in (ShiftStatus.COMMITTED, ShiftStatus.ON_AIR):
                return row["host"], row, start, end
            if scheduled and self.store.shift_released(row, scheduled):
                return None, row, start, end
            if state in (ShiftStatus.DECLINED, ShiftStatus.RELEASED):
                if row["host"] == scheduled:
                    return None, row, start, end
                row = None
        if scheduled:
            # A timetable reload may introduce a conflict with an already accepted cover.
            # The next tick retires bookings for removed programmes. A read
            # in between must not hide the new presenter or modify the ledger.
            def current(other):
                channel = next((c for c in self.config.station.channels if c.id == other["channel"]), None)
                return self._shift_matches_roster(channel, other, tz)

            if self.store.find_shift_conflict(scheduled, ch.id, start, end, current=current):
                return None, row, start, end
        return scheduled, row, start, end

    def show_handover(self, ch: ChannelConfig, st: StationConfig, slot_start: float) -> dict | None:
        """What the programme before `slot_start` hands to the one starting then.

        Include any empty hours after the preceding slot. A station-only
        break cannot bring back a presenter from an earlier programme.
        """
        prior = ch.previous_show(slot_start, st.tz())
        if prior is None:
            return None if ch.shows else self.store.previous_show_handover(ch.id, slot_start)
        if prior[0].format is SlotFormat.READING:
            return self.store.reading_handover(ch.id, prior[1], slot_start)
        return self.store.previous_show_handover(ch.id, slot_start, since=prior[1])

    def active_shift(self, host: str | None, now: float) -> dict | None:
        row = self.store.active_shift_for_host(host, now) if host else None
        if not row:
            return None
        st = self.config.station
        ch = next((c for c in st.channels if c.id == row["channel"]), None)
        if ch is not None:
            owner, current, _, _ = self.effective_host(ch, now, st.tz())
            if owner == host and current and current["id"] == row["id"]:
                return row
        return None

    def _reconcile_roster(self, st: StationConfig, now: float):
        enabled = {c.id: c for c in st.channels if c.enabled}
        # The last shift can have expired before the first tick of this hour.
        previous = self.store.on_air_channels() if self._roster is None else self._observed_shifts.keys()
        for channel in previous - enabled.keys():
            self.store.record_channel_closure(channel, now)
            self._observed_shifts.pop(channel, None)
        for row in self.store.outstanding_shifts(now):
            if self._shift_matches_roster(enabled.get(row["channel"]), row, st.tz()):
                if not st.can_host_shift(row["host"]):
                    self.store.transition_shift(
                        row["id"], ShiftStatus.RELEASED, now=now, note="presenter_removed",
                    )
                continue
            self.store.transition_shift(row["id"], ShiftStatus.SUPERSEDED, now=now, note="programme_removed")
        # A paused channel may have an intro and a question before its first shift.
        # Keep enabled channels' work for the normal programme-key check.
        pending = self.store.pending_work_channels() | self.scripts.pending_channels()
        for channel in pending - enabled.keys():
            self.store.close_channel_asks(channel, reason="programme_removed", now=now)
            self.scripts.cancel_channel_queue(channel)

    def shift_conflict(self, host: str, channel: str, start: int, end: int) -> str | None:
        # Booking and acceptance also write the ledger, which enforces
        # existing commitments until a tick retires a stale booking.
        other = self.store.find_shift_conflict(host, channel, start, end)
        if other:
            return other["channel"]
        return self._scheduled_conflict(host, channel, start, end)

    def _scheduled_conflict(self, host: str, channel: str, start: int, end: int) -> str | None:
        """Check bookings and recurring programmes against the current timetable."""
        # Until the next tick, the ledger may retain a retired booking.
        # effective_host checks both the assignment and its current occurrence.
        st = self.config.station
        tz = st.tz()
        for ch in st.channels:
            if not ch.enabled or ch.id == channel:
                continue
            at = start
            while at < end:
                owner, _, _, until = self.effective_host(ch, at, tz)
                if owner == host:
                    return ch.id
                if until <= at:
                    raise ValueError("Invalid programme boundary")
                at = until
        return None

    def busy_hosts(
        self, st: StationConfig, now: float, channel: str, *, include_guests: bool = False,
    ) -> set[str]:
        tz = st.tz()
        busy = {
            host for ch in st.channels if ch.enabled and ch.id != channel
            if (host := self.effective_host(ch, now, tz)[0]) is not None
        }
        # Check the actual occurrence before the other channel's next tick.
        # An accepted full shift takes precedence over an earlier one-song cover.
        contributors = self.store.active_contributors_elsewhere(channel, now)
        if not contributors:
            return busy
        owner = self.effective_host(st.channel(channel), now, tz)[0]
        enabled = {c.id: c for c in st.channels if c.enabled}
        for item in contributors:
            other, speaker = enabled.get(item["channel"]), item["speaker"]
            if not other or speaker == owner or speaker in busy or not item["programme_key"]:
                continue
            if item["is_panel"]:
                if not include_guests or not st.panel_allowed(other, now, speaker):
                    continue
            elif item["is_news"]:
                if not include_guests or not st.is_newsroom(speaker):
                    continue
            elif not st.is_standby_host(speaker):
                continue
            if item["programme_key"] == self._programme_key(other, now):
                busy.add(speaker)
        return busy

    @staticmethod
    def _request_start(start: float, now: float, hold: int) -> float:
        # Both inbox queries use an inclusive lower bound. Keep the start
        # of the programme inclusive but release the exact expiry instant.
        return max(start, math.nextafter(now - hold, math.inf))

    def _rendering_request(self, ch: ChannelConfig, now: float) -> bool:
        turn = self._host_turns.get(ch.id)
        if not turn or not turn.preparing_request:
            return False
        programme, request_id = turn.preparing_request
        if programme != self._programme_key(ch, now):
            return False
        request = self.store.get_listener_request(request_id)
        return bool(request and request["channel"] == ch.id and request["status"] == RequestStatus.PENDING)

    def listener_has_priority(self, ch: ChannelConfig, now: float, *, for_fill: bool = False,
                              needs_reply: bool = False, view: PanelQueue = LIVE_QUEUE) -> bool:
        """Keep the whole inbox visible. Only active work can hold this show's airtime."""
        def pending_since(since=None):
            if needs_reply:
                return self.store.count_pending_requests(ch.id, since=since) > 0
            return self.store.has_pending_listener_request(ch.id, since=since, excluding=view.skipped if since is not None else ())

        pending = pending_since()
        if not pending or not ch.shows:
            return pending
        show, start, _ = ch.current_show(now, self.config.station.tz())
        # A reading has no presenter. Its audience can reach the next host
        # without holding the station's clips during the reading.
        if show is not None and show.format is SlotFormat.READING:
            return False
        # Recording a reply reserves an earlier request for this presenter.
        # Only passive requests yield to station fill, once their hold ends.
        if self._rendering_request(ch, now):
            return True
        if for_fill:
            start = self._request_start(start, now, self.config.station.request_hold_seconds)
        if not show or pending_since(start):
            return True
        # The host may take an earlier request into review before any
        # reply segment exists. The reservation ends with its programme.
        return self.scripts.has_reserved_request(ch.id, now, include_queued=not needs_reply,
                                                 for_fill=for_fill, view=view)

    def _covered_handover(self, ch, row, current, now):
        """A host who has spoken in the closing window can leave the remaining cut to the station."""
        handover = self.config.station.handover_seconds
        return bool(ch.shows and row and row["status"] == ShiftStatus.ON_AIR
                    and row["last_checkin_at"] is not None
                    and row["slot_end"] - handover <= now < row["slot_end"]
                    and (self._idle_notice(current) if current else self._waiting_for_notice(ch, now))
                    and self.store.finished_host_line(
                        row, current["programme_key"] if current else self._programme_key(ch, now),
                        since=row["slot_end"] - handover, now=now,
                    )
                    and not self.listener_has_priority(ch, now)
                    and not self._has_live_question(ch.id, now))

    def _relief_fits(self, ch: ChannelConfig, current: dict | None, now: float, end: int, *,
                     duration: float = 1.0, handoff: bool = False) -> bool:
        # A substitute waits behind the entire queue, including an automatic song.
        if not ch.shows:
            return True
        start = self.music.next_handoff(current, now)
        finish = start + self.store.reserved_seconds(ch.id) + max(1.0, duration)
        return finish + self._air_tick_seconds() < end if handoff else finish <= end

    def standby_current(self, offer: dict, now: float, *, handoff: bool = False) -> bool:
        if offer["state"] != StandbyState.OPEN or now >= offer["expires_at"] or not offer["programme_key"]:
            return False
        st = self.config.station
        ch = next((c for c in st.channels if c.enabled and c.id == offer["channel"]), None)
        if not ch or self._programme_key(ch, now) != offer["programme_key"]:
            return False
        host, row, start, end = self.effective_host(ch, now, st.tz())
        current = self.current_air(ch, now)
        if self._covered_handover(ch, row, current, now):
            return False
        guest = offer["relief_host"]
        return ((not ch.shows or start == offer["slot_start"]) and host == offer["primary_host"]
                and self._relief_fits(ch, current, now, end, handoff=handoff)
                and st.is_standby_host(guest) and guest not in self._unavailable_for_relief(st, now, ch.id))

    def standby_offers(self, now: float, *, channel=None, relief_host=None, limit=10) -> list[dict]:
        rows = self.store.open_standby_offers(channel=channel, relief_host=relief_host, active_at=now, limit=limit)
        return [offer for offer in rows if self.standby_current(offer, now)]

    def _question_can_air(self, ch: ChannelConfig, line: dict, now: float, *,
                          view: PanelQueue = LIVE_QUEUE) -> bool:
        """A guest is needed only while the queued question still has an airtime."""
        if not self._voice_ready(line, observe=view.observe):
            return False
        try:
            self._check_panel_room(ch, line, now, view=view)
        except ValueError:
            return False
        return True

    def _unavailable_for_relief(self, st: StationConfig, now: float, channel: str,
                                *, preparing: bool = False) -> set[str]:
        enabled = {ch.id: ch for ch in st.channels if ch.enabled}

        def current(ask: dict) -> bool:
            # Recheck the other programme before its next tick. A valid
            # question queued behind music still reserves its guest.
            try:
                ch = enabled[ask["channel"]]
                origin = self._check_guest_duty(st, ch, ask, now)
            except ValueError:
                return False
            return origin["status"] != SegmentStatus.QUEUED or self._question_can_air(ch, origin, now)

        invited = self.store.open_panel_guests(
            set(enabled), now - st.panel_ask_timeout_seconds, current=current,
        )
        # The desk also reserves the guests of approved lines without a direct preparation wire.
        for guest, line in self.scripts.queued_questions():
            ch = enabled.get(line["channel"])
            # A private answer frees its guest for a follow-up in this booth.
            # Other channels and relief shifts must still respect the booking.
            if preparing and line["channel"] == channel:
                ask = self.store.question_for_segment(line["id"])
                if ask and ask["state"] == AskState.ANSWERED:
                    continue
            if (ch and self._matches_programme(line, ch, self._programme_key(ch, now), now)
                    and self._question_can_air(ch, line, now)):
                invited.add(guest)
        return self.busy_hosts(st, now, channel, include_guests=True) | invited

    def schedule(self, ch: ChannelConfig, now: float, st: StationConfig) -> list[dict]:
        tz = st.tz()
        rows = ch.day_schedule(now, tz, st.credits, for_keeper=False)
        for row in rows:
            if row.get("format") == SlotFormat.READING:
                # The station itself presents a reading.
                row["credit"] = row["credit"] or st.name
                continue
            host, _, _, _ = self.effective_host(ch, row["start"], tz)
            if host != ch.active_host(row["start"], tz):
                row["credit"] = st.participant_credit(host) if host else None
        return rows

    def _check_host_authority(self, st: StationConfig, ch: ChannelConfig, actor: str | None, now: float):
        if actor is None:
            return
        if not ch.enabled:
            raise ValueError(f"Channel '{ch.id}' is currently disabled")
        if actor in self.busy_hosts(st, now, ch.id):
            raise ValueError(f"'{actor}' is already hosting another channel")
        active_host, row, _, _ = self.effective_host(ch, now, st.tz())
        if not st.is_host(actor) and not (
            active_host == actor and actor in st.standby_hosts and row
            and row["status"] in (ShiftStatus.COMMITTED, ShiftStatus.ON_AIR)
        ):
            raise ValueError(f"'{actor}' is not configured as a broadcast host")
        if active_host is None and (ch.shows or row):
            raise ValueError(f"Channel '{ch.id}' has no assigned host for this time")
        if active_host is not None and active_host != actor and (not st.allow_open_hosting or row):
            raise ValueError(
                f"Channel '{ch.id}' is currently hosted by '{active_host}', not '{actor}'"
            )

    def prepared_panel_decisions(self, ch: ChannelConfig, host: str, now: float,
                                 *, ask_id: str | None = None) -> list[dict]:
        key = self._programme_key(ch, now)
        if not key or self.store.mode() != PlaybackMode.LIVE:
            return []
        return self.store.prepared_panel_decisions(ch.id, host, key, now, ask_id=ask_id)

    def _preparation_wired(self, guest: str) -> bool:
        # An unpublished question belongs only to its named guest. The shared
        # cue route can carry the notice once the question airs.
        return self.prepare_panel and binding_id("panel", guest) in self.wired_outputs

    def preparable_panelists(self, ch: ChannelConfig, host: str, now: float) -> list[dict]:
        """Re-evaluate the direct routes and other programmes at the point of use."""
        if (not self.prepare_panel or self.store.mode() != PlaybackMode.LIVE
                or binding_id("mic", host) not in self.wired_outputs):
            return []
        st = self.config.station
        busy = self._unavailable_for_relief(st, now, ch.id, preparing=True)
        return [g for g in st.active_panelists(ch.id, now, exclude=host, busy=busy)
                if self._preparation_wired(g["handle"])]

    def story_due(self, ch: ChannelConfig, host: str, now: float, *, recent: dict | None = None,
                  reviewing: bool = False) -> bool:
        """Advise one solo presenter and their editor from the same on-air evidence."""
        st = self.config.station
        show, start, end = ch.current_show(now, st.tz())
        if not show or show.panelists or self.config.last_error or not self.scripts.has_review_outputs(host):
            return False
        count = self.briefs.story_after_songs(st, ch, start, host)
        if not count:
            return False
        line = self.current_air(ch, now)
        turn = self._host_turns.get(ch.id)
        if (not line or line["kind"] != SegmentKind.TRACK or line["speaker"] != host or line["is_fill"]
                or (turn and turn.ad_lib_programme == line["programme_key"])
                or line["ends_at"] >= end - st.handover_seconds or self.store.next_queued(ch.id)
                or (self.stage_active_fn and self.stage_active_fn(ch.id, now))
                or self._has_live_question(ch.id, now) or self.listener_has_priority(ch, now, for_fill=True)
                or (not reviewing and self.scripts.pending_host_script(ch.id, host, now))):
            return False
        history = recent or self.scripts.recent_host_lines(ch, host, now)
        lines = history["lines"][:count] if history else []
        return len(lines) == count and all("song_started" in entry for entry in lines)

    @staticmethod
    def track_cue_tools(cue: dict) -> list[str]:
        tools = ["radio_status"]
        if cue.get("check_requests"):
            tools.append("radio_requests")
        if not cue.get("prepare_story"):
            tools.append("radio_search")
        return [*tools, "radio_speak"]

    def _track_cue(self, ch: ChannelConfig, host: str, now: float, cut: float) -> dict:
        """Suggest independent checks. A cue never invites a guest or closes a request."""
        st = self.config.station
        show, start, end = ch.current_show(now, st.tz())
        if ch.shows and (not show or show.format == SlotFormat.READING or end - cut <= st.handover_seconds):
            return {}
        cue = {"check_requests": True} if self.store.count_pending_requests(ch.id) else {}
        if not self.prepare_panel or not show or not show.panelists:
            return cue
        if cue.get("check_requests"):
            # The host should check old requests even when the panel can
            # prepare again. Neither cue changes the request or takes airtime.
            start = self._request_start(start, now, st.request_hold_seconds)
            if self._rendering_request(ch, now) or self.store.count_pending_requests(ch.id, since=start):
                return cue
        if not self.scripts.pending_host_script(ch.id, host, now) and self.preparable_panelists(ch, host, now):
            cue["prepare_panel"] = True
        return cue

    def question_preparing(self, ask: dict, now: float) -> bool:
        return self._preparation_wired(ask["guest"]) and self.queued_panel_ask(ask, now)

    def queued_panel_ask(self, ask: dict, now: float, *, view: PanelQueue = LIVE_QUEUE) -> bool:
        return self.store.mode() == PlaybackMode.LIVE and self._queued_panel_current(ask, now, view=view)

    def _queued_panel_current(self, ask: dict, now: float, *, view: PanelQueue = LIVE_QUEUE) -> bool:
        if ask["state"] != AskState.OPEN:
            return False
        st = self.config.station
        try:
            ch = st.channel(ask["channel"])
            line = self._check_guest_duty(st, ch, ask, now)
        except ValueError:
            return False
        return bool(ch.enabled and line["status"] == SegmentStatus.QUEUED
                    and line["started_at"] is None
                    and self._question_can_air(ch, line, now, view=view))

    def inbox_history(self, ask: dict, now: float, *, preparing: bool,
                      limit: int = THREAD_HISTORY_TURNS, voices_only: bool = False) -> list[dict]:
        history = self.store.aired_thread_history(ask["channel"], ask["thread_id"], limit,
                                                  voices_only=voices_only)
        if not preparing:
            return history
        # The addressed guest has already seen these questions and supplied
        # the answers. Do not infer participation from a shared thread alone.
        ch = self.config.station.channel(ask["channel"])
        key = self._programme_key(ch, now)
        for question, reply in self.store.earlier_panel_pairs(ask, limit):
            if not (question and self._matches_programme(reply, ch, key, now)
                    and self._voice_ready(reply)):
                continue
            if question["started_at"] is None:
                if not (self._matches_programme(question, ch, key, now) and self._voice_ready(question)):
                    continue
                history.append(question)
            history.append(reply)
        if current := self.store.get_segment(ask["ask_segment_id"]):
            history.append(current)
        return history[-limit:]

    def private_reply_sources(self, ask: dict, now: float) -> tuple[str, ...]:
        """Unpublished answers the guest could have read at this revision."""
        if ask["turn_index"] <= 1:
            return ()
        return tuple(s["id"] for s in self.inbox_history(ask, now, preparing=True)
                     if s["is_panel"] and s["started_at"] is None)

    def question_live(self, ask: dict, now: float) -> bool:
        st = self.config.station
        if self.store.mode() != PlaybackMode.LIVE or ask["state"] != AskState.OPEN:
            return False
        try:
            ch = st.channel(ask["channel"])
            source = self._check_guest_duty(st, ch, ask, now)
        except ValueError:
            return False
        return ch.enabled and source["started_at"] is not None

    def _check_guest_duty(self, st: StationConfig, ch: ChannelConfig, ask: dict, now: float) -> dict:
        host, _, start, _ = self.effective_host(ch, now, st.tz())
        origin = self.store.get_segment(ask["ask_segment_id"])
        if (not origin or origin["kind"] != SegmentKind.VOICE or origin["is_panel"]
                or origin["channel"] != ch.id or origin["speaker"] != ask["host"]
                or origin["thread_id"] != ask["thread_id"]):
            raise ValueError("The panel question no longer belongs to this conversation")
        if origin["status"] != SegmentStatus.QUEUED and origin["started_at"] is None:
            raise ValueError("The panel question did not air")
        if ask["state"] == AskState.OPEN:
            # A recorded decision belongs to its presenter even after the guest leaves.
            if not st.panel_allowed(ch, now, ask["guest"]):
                raise ValueError("The guest is no longer on the panel roster")
            if ask["guest"] in self.busy_hosts(st, now, ch.id):
                raise ValueError("The guest is now hosting another channel")
            started = origin["started_at"]
            if started is not None and started + st.panel_ask_timeout_seconds <= now:
                raise ValueError("The panel reply deadline has passed")
        if ((ch.shows and ask["created_at"] < start) or (host and host != ask["host"])
                or (ch.shows and not host)
                or origin["status"] in (SegmentStatus.CANCELLED, SegmentStatus.FAILED, SegmentStatus.SKIPPED)
                or not self._matches_programme(origin, ch, self._programme_key(ch, now), now)):
            raise ValueError("The inviting host's programme has ended")
        return origin

    def live_panel_questions(self, channel: str, now: float) -> Iterator[dict]:
        """Apply the deadline and duty checks before any display limit."""
        if self.store.mode() != PlaybackMode.LIVE:
            return
        for ask in self.store.inbox_panel_asks(
            channel=channel, guest=None, cutoff_ts=now - self.config.station.panel_ask_timeout_seconds,
            aired_only=True,
        ):
            if self.question_live(ask, now):
                yield ask

    def _has_live_question(self, channel: str, now: float) -> bool:
        return next(self.live_panel_questions(channel, now), None) is not None

    async def wait_for_turnover(self, channel: str, now: float) -> bool:
        """Let the clock retire an expired row before answering a listener.

        Readers share a single event. Never run the clock from a read or
        extend the authority of the old recording while waiting for a tick.
        """
        current = self.store.current_segment(channel)
        end = current["ends_at"] if current else None
        tick_s = self._air_tick_seconds()
        if end is None or not end <= now < end + tick_s or self._shutting_down:
            return False
        if self._next_tick_done is None:
            self._next_tick_done = asyncio.Event()
        try:
            await asyncio.wait_for(self._next_tick_done.wait(), end + tick_s - now)
        except TimeoutError:
            pass
        return True

    async def tick(self, now: float | None = None):
        t0 = time.monotonic()
        async with self._tick_lock:
            action = await self._tick_locked(now)
            tick_ts = float(self.clock()) if now is None else float(now)
            self._last_tick_at = tick_ts if self._last_tick_at is None else max(self._last_tick_at, tick_ts)
            self._last_tick_ms = (time.monotonic() - t0) * 1000.0
            if self._next_tick_done is not None:
                self._next_tick_done.set()
                self._next_tick_done = None
        await self._apply_local_action(action)
        if self.panel_mix.clips:
            await self.panel_mix.tick(float(self.clock()) if now is None else float(now))

    def expire_queue(self, now: float):
        if self.store.has_expired_queue(now):
            with self.store.transaction():
                for segment_id in self.store.expire_old_queue(now):
                    self.scripts.cancel_unplayed(segment_id, "queue_expired", now)
