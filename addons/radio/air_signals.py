"""Patchbay signal currency, return-line gating, and boot reconciliation methods for AirEngine."""

from __future__ import annotations

import asyncio
import json
import logging
import subprocess
from zoneinfo import ZoneInfo

import reserve_desk
from editorial import awaiting_refresh, editorial_current
from fed_program import run_fed
from models import (
    HOST_PIPE_TIMEOUT_SECONDS,
    PROGRAMME_ENDED,
    REQUEST_RECEIVED,
    AskState,
    BreakState,
    ChannelConfig,
    NewsroomStatus,
    PlaybackMode,
    SegmentKind,
    SegmentStatus,
    ShiftStatus,
    SignalKind,
    StationConfig,
    binding_id,
    identity,
    playing_at,
)
from patchbay_signal import decode_reply
from standby import Standby

LOG = logging.getLogger("radio.air")


class RecoveryFailure(RuntimeError):
    """One of the stages explicitly reported by the recovery program."""

    def __init__(self, stage: str):
        self.stage = stage
        super().__init__(f"Station queue recovery failed at {stage}")


class RecoveryExit(RuntimeError):
    """The child stopped without a confirmed result. Preserve the signed process status only."""

    def __init__(self, returncode: int):
        self.returncode = returncode
        detail = f"signal {-returncode}" if returncode < 0 else f"exit status {returncode}"
        super().__init__(f"Station queue recovery returned no valid receipt ({detail})")


class AirSignalsMixin:
    @staticmethod
    def _shift_cue(phase: str, row: dict) -> str:
        # Preserve acknowledgements only for an inherited occurrence. A new
        # assignment in the same slot has its own id, even for the same host.
        if row["id"] == identity("radio-shift-v1", row["channel"], row["slot_start"]):
            return f"shift-{phase}:{row['channel']}:{row['slot_start']}:{row['host']}"
        return f"shift-{phase}:{row['id']}"

    def _host_binding(self, host: str) -> str:
        specific = binding_id("mic", host)
        if not self.wired_outputs or specific in self.wired_outputs:
            return specific
        return "cue"

    def _comment_after_song(self, ch: ChannelConfig, host: str, song: dict, covered: dict, now: float) -> str | None:
        """A reserved song hid a reviewed reply when the presenter first heard about it."""
        if (not ch.shows or not ch.enabled or covered["state"] != BreakState.READY
                or song["kind"] != SegmentKind.TRACK or song["speaker"] != host or song["is_fill"]
                or not playing_at(song, now) or song["programme_key"] != self._programme_key(ch, now)
                or binding_id("mic", host) not in self.wired_outputs):
            return None
        ask = self.store.question_for_segment(covered["voice_segment_id"])
        if (not ask or ask["state"] != AskState.ANSWERED or ask["host"] != host or not ask["reply_review_id"]
                or ask["updated_at"] >= song["started_at"]
                or not self.store.preparation_cued(ask, self.wired_outputs, song["started_at"], delivered_only=True)):
            return None
        intro = self.store.intro_of(song["id"])
        _, start, _ = ch.current_show(now, self.config.station.tz())
        if (not intro or self.store.answers_request(intro) or self.store.answers_request(song["id"])
                or self.listener_has_priority(ch, now) or self.scripts.pending_host_script(ch.id, host, now)
                or self.store.latest_panel_callout(ch.id, host=host, since=start)):
            return None
        first = self.store.next_queued(ch.id)
        latest = self.store.thread_meta(ask["thread_id"])
        if (not first or first["id"] != ask["ask_segment_id"] or not latest
                or latest["reply_segment_id"] != ask["reply_segment_id"]
                or not self.thread_current(ask["thread_id"], ch, now)
                or not self.prepared_comment_ready(ch, ask, now)):
            return None
        return ask["reply_segment_id"]

    def _cue_recorded_answer(self, ch: ChannelConfig, context: dict, song: dict, covered: dict, now: float):
        # The introduction and song have cleared the queue. The invitation
        # still covers the next break, so this starts no absence or relief timer.
        key = f"prepare-answer:{ch.id}:{song['id']}:{covered['voice_segment_id']}"
        if self._last_break_key.get(ch.id) == key:
            return
        host = context["host"]
        reply = self._comment_after_song(ch, host, song, covered, now)
        if reply:
            self.store.enqueue_signal(
                binding=binding_id("mic", host), kind=SignalKind.BREAK_DUE,
                payload={**context, "reason": "prepare_script", "track_segment_id": song["id"],
                         "prepared_reply_id": reply, "tools": ["radio_status", "radio_speak"]},
                dedup_key=key, coalesce_key=f"break:{ch.id}:{host}", now=now,
            )
            self._last_break_key[ch.id] = key

    def _current_fill_call(self, channel: str, host: str, programme: str) -> tuple[str, str, float] | None:
        # Resolve the current revision once for all the clips in a long break.
        revision = self.scripts.host_call_key(channel, host, "")
        return self.store.current_fill_call(
            channel, programme, host,
            lambda clip: f"station_fill:{channel}:{host}:{programme}:{clip}{revision}",
        )

    def _incoming_shift(self, ch: ChannelConfig, now: float) -> dict | None:
        """Look ahead without creating a shift, claiming a microphone or selecting a song."""
        if not ch.enabled or not ch.shows or self.config.last_error:
            return None
        st = self.config.station
        tz = st.tz()
        current, _, cut = ch.current_show(now, tz)
        if not 0 < cut - now <= st.handover_seconds:
            return None
        host, booking, start, end = self.effective_host(ch, cut, tz)
        if not host or start != cut or (current and host == self.effective_host(ch, now, tz)[0]):
            return None
        if booking and booking["status"] in (ShiftStatus.ON_AIR, ShiftStatus.COMPLETED):
            return None  # Clock rollback after the successor already took the air.
        # Confirming the scheduled presenter changes the booking identity,
        # but not the person or the time of this private reminder.
        return {"channel": ch.id, "host": host, "slot_start": start, "slot_end": end}

    def _prepare_incoming(self, ch: ChannelConfig, now: float) -> None:
        if self.store.mode() != PlaybackMode.LIVE:
            return
        payload = self._incoming_shift(ch, now)
        if payload is None:
            return
        host = payload["host"]
        if (not self.store.has_host_return(host)
                or binding_id("mic", host) not in self.wired_outputs
                or binding_id("return", host) not in self.wired_outputs):
            return
        self.store.prepare_incoming_shift(payload, now)

    def _incoming_ready(self, sig: dict, payload: dict, now: float) -> bool | None:
        st = self.config.station
        ch = next((c for c in st.channels if c.id == payload.get("channel") and c.enabled), None)
        if not ch or not payload or payload != self._incoming_shift(ch, now):
            return False
        host = payload["host"]
        if (sig["binding"] != binding_id("mic", host)
                or sig.get("return_binding") != binding_id("return", host)):
            return False
        if (not self.store.has_host_return(host) or sig["binding"] not in self.wired_outputs
                or sig["return_binding"] not in self.wired_outputs):
            return None
        return True if self.free_to_prepare_shift(ch, host, now) else None

    def free_to_prepare_shift(self, ch: ChannelConfig, host: str, now: float) -> bool:
        # A preparation cue can wait. Do not steer away from a live contribution.
        playing = self.store.current_segment(ch.id)
        if ((playing and playing["speaker"] == host and playing["ends_at"] and now < playing["ends_at"])
                or host in self._unavailable_for_relief(self.config.station, now, ch.id)):
            return False
        # Acceptance closes the invitation before the recorded reply starts.
        # Other channels are covered above. Keep this guest's own turn, too.
        return not any(line["is_panel"] and line["speaker"] == host
                       and self._matches_programme(line, ch, self._programme_key(ch, now), now)
                       for line in self.store.queued_ownership(ch.id))

    def return_ready(self, sig: dict, payload: dict, now: float) -> bool | None:
        """True for the current recipient, False for stale work, None while waiting."""
        if self.store.mode() != PlaybackMode.LIVE:
            return None
        return self._return_current(sig, payload, now)

    def _return_current(self, sig: dict, payload: dict, now: float) -> bool | None:
        """The recipient and deadline continue to change while delivery is paused."""
        if sig["kind"] == SignalKind.SHIFT_PREPARE:
            return self._incoming_ready(sig, payload, now)
        st = self.config.station
        tz = st.tz()
        ch = next((c for c in st.channels if c.enabled and c.id == payload.get("channel")), None)
        if not ch or (ch.shows and not ch.current_show(now, tz)[0]):
            return False
        host, row, start, end = self.effective_host(ch, now, tz)
        if not host or (ch.shows and (sig["created_at"] < start or not row or row["host"] != host
                                      or row["status"] != ShiftStatus.ON_AIR or row["slot_end"] != end)):
            return False
        kind = sig["kind"]
        if kind in (SignalKind.PANEL_ASK, SignalKind.PANEL_REPLY):
            ask = self.store.get_panel_ask(payload.get("ask_id"))
            if not ask or ask["channel"] != ch.id or ask["host"] != host or (ch.shows and ask["created_at"] < start):
                return False
            if kind == SignalKind.PANEL_ASK:
                guest = ask["guest"]
                if (ask["state"] != AskState.OPEN or payload.get("guest") != guest
                        or not st.panel_allowed(ch, now, guest)
                        or guest in self.busy_hosts(st, now, ch.id)):
                    return False
                source = self.store.get_segment(ask["ask_segment_id"])
                if not source or source["speaker"] != host or source["channel"] != ch.id:
                    return False
                if source["status"] == SegmentStatus.QUEUED:
                    if not payload.get("prepare") or not self._preparation_wired(guest):
                        return None
                    if not self._queued_panel_current(ask, now):
                        return False
                elif (source["status"] not in (SegmentStatus.PLAYING, SegmentStatus.FINISHED)
                        or source["started_at"] is None or now >= source["started_at"] + st.panel_ask_timeout_seconds):
                    return False
            elif ask["state"] not in (AskState.DECLINED, AskState.ANSWERED):
                return False
        else:
            if (payload.get("host") != host or payload.get("slot_start", start) != start
                    or payload.get("slot_end", end) != end):
                return False
            if kind == SignalKind.BREAK_DUE and ("voice_segment_id" in payload or "prepared_reply_id" in payload):
                current = self.signal_current(sig, payload, now, include_paused=True)
                if current is not True:
                    return current
            elif kind == SignalKind.BREAK_REMINDER and payload.get("reason") == "station_fill":
                current = self.signal_current(sig, payload, now)
                if current is not True:
                    return current
            elif kind == SignalKind.BREAK_REMINDER or payload.get("reason") in ("prepare_script", "pre_break"):
                playing = self.store.current_segment(ch.id)
                if (not playing or playing["kind"] != SegmentKind.TRACK or playing["ends_at"] <= now
                        or playing["started_at"] > sig["created_at"] or self.store.next_queued(ch.id)):
                    return False
        participant = ask["guest"] if kind == SignalKind.PANEL_ASK else host
        role = "panel" if kind == SignalKind.PANEL_ASK else "mic"
        if (sig["binding"] != binding_id(role, participant)
                or sig["return_binding"] != binding_id("return", participant)):
            return False
        # Reinstalling without an output cannot authorize a retry on a different one.
        return True if sig["return_binding"] in self.wired_outputs else None

    def _tell_programme_ended(self, ch: ChannelConfig, tz: ZoneInfo, now: float) -> None:
        if PROGRAMME_ENDED not in self.wired_outputs:
            return
        for shift in self.store.ended_programmes(ch.id, now):
            # Without a programme in the lineup a shift is only an hour of the clock.
            if ch.current_show(shift["slot_start"], tz)[0] is None:
                continue
            self.store.enqueue_signal(
                binding=PROGRAMME_ENDED, kind=SignalKind.NEWSROOM_BRIEF,
                payload={"source": "programme", "reason": PROGRAMME_ENDED, "channel": ch.id,
                         "slot_start": shift["slot_start"], "slot_end": shift["slot_end"], "shift_id": shift["id"]},
                dedup_key=f"{PROGRAMME_ENDED}:{shift['id']}", now=now,
            )

    def _requests_binding(self, host: str | None) -> str:
        if host and self._host_binding(host) != "cue":
            return self._host_binding(host)
        return "requests" if not self.wired_outputs or "requests" in self.wired_outputs else "cue"

    def waiting_for_desk(self, sig: dict, payload: dict, now: float) -> bool:
        if sig["kind"] != SignalKind.NEWSROOM_BRIEF:
            return False
        if payload.get("source") == "wire":
            if self.news_config_error:
                return True
            st = self.config.station
            ch = next((c for c in st.channels if c.enabled and c.id == payload.get("channel")), None)
            return bool(ch and not self.effective_host(ch, now, st.tz())[0]
                        and self.store.edition_pending(ch.id, payload.get("items"), now))
        return payload.get("source") == "editorial" and awaiting_refresh(self, sig["binding"], payload, now)

    def receipt_current(self, sig: dict) -> bool:
        """Use the same assignment as the pump, including the original role before steering."""
        try:
            now = self.clock()
            payload = json.loads(sig["payload_json"])
            if sig.get("return_binding"):
                ready = self._return_current(sig, payload, now)
                if ready is not True:
                    # The pump holds a missing output and retires a superseded assignment.
                    return ready is None
            if self.waiting_for_desk(sig, payload, now):
                return True
            return self.signal_current(sig, payload, now, include_paused=True) is not False
        except Exception as exc:
            # A diagnostic cannot reject an authenticated receipt or change its retry budget.
            LOG.debug("Could not check the current assignment for a receipt (%s)", type(exc).__name__)
            return False

    def signal_current(self, sig: dict, payload: dict, now: float, *, include_paused: bool = False) -> bool | None:
        """False retires a stale wake. None waits for its original output."""
        kind = sig["kind"]
        if (not include_paused and kind in (SignalKind.SHIFT_PREPARE, SignalKind.NEWSROOM_BRIEF, SignalKind.PANEL_ASK)
                and self.store.mode() != PlaybackMode.LIVE):
            return False
        if kind == SignalKind.SHIFT_PREPARE:
            return self._incoming_ready(sig, payload, now)
        if kind == SignalKind.NEWSROOM_BRIEF:
            st = self.config.station
            ch = next((c for c in st.channels if c.id == payload.get("channel") and c.enabled), None)
            if not ch:
                return False
            if payload.get("source") == "programme":
                # It ended, whoever is on the air by now.
                return sig["binding"] == PROGRAMME_ENDED and PROGRAMME_ENDED in self.wired_outputs
            if payload.get("source") == "editorial":
                return editorial_current(self, st, ch, sig["binding"], payload, now)
            if payload.get("source") == "music":
                return reserve_desk.current(self, ch, sig["binding"], payload, now)
            host, _, start, end = self.effective_host(ch, now, st.tz())
            if payload.get("source") == "wire":
                return bool(host and host == payload["host"] and sig["binding"] == self._host_binding(host)
                            and (not ch.shows or (start, end) == (payload["slot_start"], payload["slot_end"]))
                            and self.store.edition_pending(ch.id, payload.get("items"), now))
            item = self.store.get_newsroom_item(payload.get("item_id"))
            if (not item or item["channel"] != ch.id
                    or item["status"] not in (NewsroomStatus.PENDING, NewsroomStatus.APPROVED)):
                return False
            deadline = self.store.news_deadline(item)
            if deadline is not None and now >= deadline:
                return False
            recipient = payload.get("recipient")
            if payload.get("desk"):
                return bool(recipient in st.all_newsroom() and sig["binding"] == self._newsroom_binding(recipient))
            if recipient:
                return host == recipient and sig["binding"] == self._host_binding(host)
            # Old signals with a shared fallback binding cannot establish who was paged.
            return sig["binding"] != "cue" and (
                bool(host and sig["binding"] == self._host_binding(host))
                or any(sig["binding"] == self._newsroom_binding(n) for n in st.all_newsroom())
            )
        if kind not in (SignalKind.SHIFT_START, SignalKind.SHIFT_CLOSING, SignalKind.SHIFT_INVITE,
                        SignalKind.BREAK_DUE, SignalKind.BREAK_REMINDER, SignalKind.PANEL_ASK, SignalKind.PANEL_REPLY,
                        SignalKind.STANDBY_OFFER, SignalKind.LISTENER_REQUEST):
            return True
        st = self.config.station
        ch = next((c for c in st.channels if c.id == payload.get("channel") and c.enabled), None)
        if ch is None:
            return False
        if not ch.shows and kind in (SignalKind.SHIFT_START, SignalKind.SHIFT_CLOSING):
            return False
        if kind == SignalKind.SHIFT_INVITE:
            row = self.store.get_shift_by_id(payload["shift_id"])
            if (not row or row["status"] != ShiftStatus.INVITED or row["slot_start"] <= now
                    or not st.can_host_shift(row["host"]) or sig["binding"] != self._host_binding(row["host"])):
                return False
            return self.effective_host(ch, row["slot_start"], st.tz())[1] == row
        host, row, start, end = self.effective_host(ch, now, st.tz())
        if kind == SignalKind.STANDBY_OFFER:
            offer = self.store.get_standby_offer(payload["offer_id"])
            return bool(offer and offer["channel"] == ch.id and self.standby_current(offer, now)
                        and sig["binding"] == self._relief_binding(offer["relief_host"], st))
        if kind in (SignalKind.PANEL_ASK, SignalKind.PANEL_REPLY):
            ask = self.store.get_panel_ask(payload["ask_id"])
            if not ask or ask["channel"] != ch.id:
                return False
            if kind == SignalKind.PANEL_REPLY and ask["state"] == AskState.DECLINED and payload.get("prepared"):
                # The early decline itself retires the question. Its presenter
                # still needs the decision in order to write a replacement.
                key = self._programme_key(ch, now)
                return bool(key and ask["host"] == host and sig["binding"] == self._host_binding(host)
                            and self.store.prepared_panel_decisions(ch.id, host, key, now, ask_id=ask["id"]))
            try:
                source = self._check_guest_duty(st, ch, ask, now)
            except ValueError:
                return False
            if kind == SignalKind.PANEL_ASK:
                guest = ask["guest"]
                if ask["state"] != AskState.OPEN or payload.get("guest") != guest:
                    return False
                if sig["binding"] == "cue":
                    # Keep a live cue on its assigned output even if a private
                    # output appears while the receipt is in flight.
                    if source["started_at"] is None or payload.get("prepare") or sig.get("return_binding"):
                        return False
                    return True if "cue" in self.wired_outputs else None
                if sig["binding"] != binding_id("panel", guest):
                    return False
                if source["started_at"] is None:
                    if payload.get("prepare") is not True:
                        return False
                    if not self._preparation_wired(guest):
                        return None
                    return self._question_can_air(ch, source, now)
                # On air the committed return can still reach this guest even
                # when a reinstall has removed the original panel output.
                target = sig.get("return_binding") or sig["binding"]
                if sig.get("return_binding") and target != binding_id("return", guest):
                    return False
                return True if target in self.wired_outputs else None
            # A cancelled recording cannot announce a guest appearance.
            if ask["state"] == AskState.ANSWERED and ask["reply_segment_id"]:
                reply = self.store.get_segment(ask["reply_segment_id"])
                if payload.get("prepared") and (not reply or (reply["started_at"] is None
                                                             and reply["status"] != SegmentStatus.QUEUED)):
                    return False
                if (reply and reply["started_at"] is None
                        and reply["created_at"] < self.store.queue_cutoff(now)):
                    return False
            return (ask["state"] in (AskState.ANSWERED, AskState.DECLINED)
                    and sig["binding"] == self._host_binding(ask["host"]))
        if kind == SignalKind.LISTENER_REQUEST:
            if sig["binding"] == REQUEST_RECEIVED:
                # It arrived, whatever the presenter has done with it since.
                return REQUEST_RECEIVED in self.wired_outputs
            # Requests coalesce per channel. A newer request may have been
            # dismissed while an older request still needs the presenter.
            return (self.store.count_pending_requests(ch.id) > 0
                    and self._requests_binding(host) == sig["binding"])
        if not host or host != payload.get("host"):
            return False
        if ch.shows:
            if (not row or sig["created_at"] < start or payload.get("slot_start", start) != start
                    or payload.get("slot_end", end) != end or payload.get("shift_id", row["id"]) != row["id"]):
                return False
        elif "programme_key" in payload and payload["programme_key"] != self._programme_key(ch, now):
            return False
        if kind in (SignalKind.BREAK_DUE, SignalKind.BREAK_REMINDER) and payload.get("reason") == "station_fill":
            return self._fill_call_current(ch, host, row, sig, payload, now)
        if kind == SignalKind.BREAK_DUE and "prepared_reply_id" in payload:
            song = self._scheduled_segment(ch, now)
            if (sig["binding"] != binding_id("mic", host) or payload.get("reason") != "prepare_script"
                    or not song or song["id"] != payload.get("track_segment_id")
                    or song["started_at"] > sig["created_at"] or song["programme_key"] != payload.get("programme_key")):
                return False
            target = sig.get("return_binding") or sig["binding"]
            if self.store.mode() != PlaybackMode.LIVE or target not in self.wired_outputs:
                return None
            turn = self._host_turns.get(ch.id)
            if turn and turn.ad_lib_programme == song["programme_key"]:
                return None
            reply = self._comment_after_song(ch, host, song, self.next_break(ch, now), now)
            return bool(reply and reply == payload["prepared_reply_id"])
        if kind == SignalKind.BREAK_DUE and "voice_segment_id" in payload:
            cur = self._scheduled_segment(ch, now) if include_paused else self.current_air(ch, now)
            if not (sig["binding"] in ("cue", binding_id("mic", host)) and payload.get("reason") == "prepare_script"
                    and cur and cur["id"] == payload["voice_segment_id"] and cur["started_at"] <= sig["created_at"]
                    and payload.get("programme_key") == cur["programme_key"]
                    and self._solo_followup_due(ch, host, row, cur, now, end)):
                return False
            # A new mic changes future cues. Keep this line on its original wire.
            target = sig.get("return_binding") or sig["binding"]
            if target not in self.wired_outputs:
                return None
            # An ad lib has no draft while it renders. Recheck the same cue
            # once the booth admits the next line or releases a failed take.
            turn = self._host_turns.get(ch.id)
            return None if turn and turn.ad_lib_programme == cur["programme_key"] else True
        if sig["binding"] != self._host_binding(host):
            return False
        if kind not in (SignalKind.BREAK_DUE, SignalKind.BREAK_REMINDER):
            return True
        if payload.get("reason") in ("prepare_script", "pre_break", "pre_break_reminder", "idle"):
            cur = self._scheduled_segment(ch, now) if include_paused else self.current_air(ch, now)
            if payload.get("track_segment_id") and (not cur or cur["id"] != payload["track_segment_id"]):
                return False
            if ch.shows and cur and cur["kind"] == SegmentKind.TRACK and cur["ends_at"] >= end:
                return False
            if self._covered_handover(ch, row, cur, now):
                return False
            if payload.get("reason") == "idle" and cur and cur["kind"] != SegmentKind.SPOT:
                return False
            return not self.next_break(ch, now, include_paused=include_paused)["script_ready"]
        return True

    def _fill_roster(self, channel: str, since: float) -> str:
        """Only the other channels' regular assignments can affect eligibility."""
        st = self.config.station
        assignments = {
            ch.id: (ch.default_host, [(slot.start_hour, slot.end_hour, slot.host) for slot in ch.shows])
            for ch in st.channels if ch.enabled and ch.id != channel
        }
        return identity("fill-roster-v1", float(since), st.timezone, assignments)

    def _continuous_presenters(self, channel: str, since: float, boundary: float, end: int, tz) -> set[str]:
        """Who is committed elsewhere at every handover from the original call to the end of this show?"""
        others = [c for c in self.config.station.channels if c.enabled and c.id != channel]
        planned = self.store.get_meta(f"fill_roster:{channel}") == self._fill_roster(channel, since)
        continuous = None
        at = since
        while at < end:
            occupied = set()
            next_change = end
            for other in others:
                host, row, _, until = self.effective_host(other, at, tz)
                if until <= at:
                    return set()
                next_change = min(next_change, until)
                if row and row["status"] == ShiftStatus.COMPLETED and until <= boundary:
                    host = row["host"]
                if not host:
                    continue
                # The scheduled presenter retains future unaccepted slots.
                # Do not project a new timetable back over an unobserved gap.
                if row is None or row["status"] == ShiftStatus.INVITED:
                    if at >= boundary:
                        occupied.add(host)
                elif self.store.held_shift_at(row, host, at, planned=planned and row["slot_start"] > since):
                    occupied.add(host)
            continuous = occupied if continuous is None else continuous & occupied
            if not continuous:
                return set()
            at = next_change
        return continuous or set()

    def _standby_result_ready(self, channel: str, host: str, programme: str, reminder_id: str,
                              since: float, boundary: float) -> bool | None:
        st = self.config.station
        if not st.standby_failover_seconds:
            return False
        # A momentarily busy guest is still a candidate. A presenter
        # assigned elsewhere for the whole break through handover cannot
        # cover this show. Recheck the assignment again on delivery.
        unavailable = {host}
        tz = st.tz()
        show, _, end = st.channel(channel).current_show(boundary, tz)
        if show:
            unavailable.update(self._continuous_presenters(channel, since, boundary, end, tz))
        roster = st.standby_candidates(channel, boundary, exclude=unavailable, busy=set())
        return self.store.standby_result_ready(
            channel, host, programme, reminder_id=reminder_id, since=since, boundary=boundary, roster=set(roster),
        )

    def _fill_call_current(self, ch: ChannelConfig, host: str, shift: dict | None,
                           sig: dict, payload: dict, now: float) -> bool | None:
        reminder = sig["kind"] == SignalKind.BREAK_REMINDER
        if reminder and not self.config.station.break_reminder_seconds:
            return False
        key = self._programme_key(ch, now)
        cur = self.store.current_segment(ch.id)
        if (not key or key != payload.get("programme_key")
                or (cur and (not self._audio_ready(cur) or not self._matches_programme(cur, ch, key, now)))
                or self._covered_handover(ch, shift, cur, now)
                or (self.stage_active_fn and self.stage_active_fn(ch.id, now))
                or (self._has_live_question(ch.id, now) and self._panel_blocks_programming(ch.id))):
            return False
        call = self._current_fill_call(ch.id, host, key)
        if not call or call[1] != payload.get("fill_call_id", sig["id"]):
            return False
        notice = self.store.uncovered_fill_call(call[1], ch.id, host, key)
        if not notice or notice["binding"] != sig["binding"]:
            return False
        if self.store.next_queued(ch.id):
            # Keep the original delivery until the desk has finished reading.
            return None if self.store.only_queued_bulletins(ch.id, host) else False
        waiting = self._waiting_for_notice(ch, now) if not cur else False
        if not cur and waiting is False:
            return False
        if payload.get("standby_unfilled"):
            boundary = cur["started_at"] if cur else sig["created_at"]
            ready = self._standby_result_ready(ch.id, host, key, payload["reminder_id"], call[2], boundary)
            if ready is not True:
                return ready
            if sig.get("return_binding") and sig["return_binding"] not in self.wired_outputs:
                return None
        if not cur:
            if waiting is None:
                return None if reminder or sig["attempts"] else False
            return True if sig["binding"] == self._host_binding(host) else None
        # Only station material can intervene in the same call above. A
        # scheduled spot or an automatic song has its own clock and cues. A
        # reading song has none and carries the station call like a clip.
        if not cur["is_fill"] or (shift and cur["kind"] == SegmentKind.TRACK and not self._is_reading_song(cur)):
            return None
        # The outbox may run after the end but before the clock advances.
        # Preserve an outstanding receipt or reminder until the next tick.
        if not playing_at(cur, now):
            return None if reminder or sig["attempts"] else False
        if sig["binding"] != self._host_binding(host):
            return None
        return True

    def _newsroom_binding(self, member: str) -> str:
        specific = binding_id("desk", member)
        if not self.wired_outputs or specific in self.wired_outputs:
            return specific
        return "cue"

    def _relief_binding(self, candidate: str, st: StationConfig) -> str:
        hosts, panels = st.all_participants()
        if candidate in hosts or candidate in st.standby_hosts:
            b = self._host_binding(candidate)
            if b != "cue":
                return b
        if candidate in panels:
            b = binding_id("panel", candidate)
            if b in self.wired_outputs:
                return b
        return "cue"

    def _recover_queue_and_notices(self, at: float) -> None:
        """Run once before serving requests or starting the outbox."""
        if self.store.db.in_transaction:
            raise RuntimeError("Finish the interrupted playout transaction before recovering the queue")
        frame = {"installation": self.installation, "at": at, "station_outputs": sorted(self.wired_outputs)}
        try:
            result = run_fed(
                [self.companion, "radio-patchbay", "--recover", "--state", str(self.store.state_dir)],
                json.dumps(frame, allow_nan=False).encode(), timeout=HOST_PIPE_TIMEOUT_SECONDS,
            )
        except subprocess.TimeoutExpired:
            raise TimeoutError("Station queue recovery timed out") from None
        except (OSError, subprocess.SubprocessError, ValueError, RecursionError) as exc:
            raise RuntimeError("Station queue recovery was not confirmed") from exc
        # Only statuses 0 and 1 belong to the receipt protocol. A child
        # killed after writing its reply did not confirm the operation.
        if result.returncode not in (0, 1):
            raise RecoveryExit(result.returncode)
        try:
            reply = decode_reply(result.stdout)
        except (ValueError, RecursionError):
            raise RecoveryExit(result.returncode) from None
        if (result.returncode == 0 and isinstance(reply, dict)
                and reply.keys() == {"recovered"} and reply["recovered"] is True):
            return
        if (result.returncode == 1 and isinstance(reply, dict) and reply.keys() == {"failed_at"}
                and reply["failed_at"] in ("request", "open_station", "transaction")):
            raise RecoveryFailure(reply["failed_at"])
        raise RecoveryExit(result.returncode)

    def reconcile_on_boot(self, now: float | None = None) -> int:
        ts = float(self.clock()) if now is None else now
        # A reading cut off by the restart reads again, even past its deadline.
        recovered = self.store.interrupt_open_readings(ts)
        # Lost audio must not turn into a completed introduction merely
        # because the worker returned after its original deadline.
        for item in self.store.playing_segments():
            if not self._audio_ready(item):
                self.store.finish_segment(item["id"], SegmentStatus.FAILED, ts)
                recovered += 1
        recovered += self.store.reconcile_orphaned_playing(ts)
        self._recover_queue_and_notices(ts)
        # A restart should cover an already idle scheduled station immediately.
        st = self.config.station
        for ch in st.channels:
            if not ch.enabled or self.store.mode() != PlaybackMode.LIVE:
                self.store.clear_mic_wait(ch.id)
                continue
            self._recover_mic_wait(ch, ts)
            # Older workers could have left calls pending after submission.
            if host := self.scripts.reconcile(ch.id, ts):
                self._clear_host_deadlines(ch.id)
                self.store.retire_host_calls(ch.id, host, ts)
            buffer = self._buffer(ch.id)
            current = self.store.current_segment(ch.id)
            if current:
                if current["kind"] == SegmentKind.SPOT and self.store.music_offset(current) is not None:
                    self._station_intros[ch.id] = current["id"], None
                elif current["kind"] == SegmentKind.SPOT and playing_at(current, ts):
                    self._resume_reading_song(current)
            else:
                buffer.at_boundary = True
        return recovered

    def pending_music(self, channel: str, now: float) -> set[str]:
        tracks = self.scripts.pending_tracks(channel, now)
        turn = self._host_turns.get(channel)
        if turn and turn.preparing_track:
            tracks.add(turn.preparing_track)
        return tracks

    def _standby_reserved(self, channel: str, now: float) -> set[str]:
        reserved = self.scripts.reserved_tracks(channel, now)
        turn = self._host_turns.get(channel)
        if turn is not None and turn.preparing_track is not None:
            expand = self.scripts.song_ids if self.config.station.limits_song_repeats else self.scripts.recording_ids
            reserved.update(expand({turn.preparing_track}))
        # Exclude only the upload. Another edition of this recording can play.
        reserved.update(self.config.station.unavailable_youtube_embeds)
        return reserved

    def _buffer(self, channel: str) -> Standby:
        if channel not in self._standby:
            self._standby[channel] = Standby(
                channel, self.store, self.config, self.voice, music_dir=self.local.music_dir, vault=self.vault,
                reserved_tracks=self._standby_reserved, recording_ids=self.scripts.recording_ids,
            )
        return self._standby[channel]

    def next_tick_delay(self, interval: float) -> float:
        if self._next_boundary is None:
            return interval
        return min(interval, max(0.0, self._next_boundary - float(self.clock())))

    async def wait_for_boundary(self, delay: float) -> None:
        if not self.music.library:
            await asyncio.sleep(delay)
            return
        try:
            await asyncio.wait_for(self._earlier_boundary.wait(), timeout=delay)
        except TimeoutError:
            pass

    def _discard_standby(self, channels) -> asyncio.Future:
        """Detach and cancel this generation now, then wait for only its tasks."""
        tasks = []
        for channel in channels:
            if self.breaks:
                self.breaks.upcoming.pop(channel, None)
            buffer = self._standby.pop(channel, None)
            if buffer:
                buffer.clear()
                tasks.extend(t for t in (buffer.pending, buffer.track_task) if t)
        return asyncio.gather(*tasks, return_exceptions=True)

    async def _apply_local_action(self, action: tuple[str, dict | None] | None):
        if action is None:
            return
        if self.panel_mix.monitored:
            await self.panel_mix.retire(self.panel_mix.monitored)
        if self._shutting_down:
            await self.local.stop_async()
            return
        kind, seg = action
        if kind == "play" and seg is not None:
            await self.local.play_segment_async(seg, self.store.audio_dir)
        elif kind == "stop":
            await self.local.stop_async()

    async def shutdown(self):
        async with self._tick_lock:
            self._shutting_down = True
            drained = self._discard_standby(list(self._standby))
            self._host_turns.clear()
            for channel in list(self._song_tasks):
                self._drop_song(channel)
            recordings = self.scripts.stop_recordings()
        # Close the cue gate before waiting on any subprocess. A slow local
        # monitor or standby render must not hold the playout lock.
        try:
            await self.panel_mix.stop()
            await drained
            await recordings
            await self.publisher_previews.close()
            await self.local.stop_async()
            await self.panel_mix.drain()
        finally:
            try:
                await self.audience.close()
            finally:
                if self.decider is not None:
                    await self.decider.close()
