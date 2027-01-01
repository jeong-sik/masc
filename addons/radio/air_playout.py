"""Broadcast tick loop, channel timeline advancement, breaks, and panel window scheduling for AirEngine."""

from __future__ import annotations

import logging
import math
from collections.abc import Iterator
from contextlib import contextmanager, nullcontext
from dataclasses import dataclass, replace
from enum import StrEnum
from itertools import pairwise

from air_playback import HeadCut, _PanelWindow, _safe_unlink
from inputs import NoAirtime, Refusal
from models import (
    LIVE_QUEUE,
    AskState,
    BreakState,
    ChannelConfig,
    Delivery,
    FillSource,
    NewsroomStatus,
    PanelQueue,
    PlayPurpose,
    PlaybackMode,
    QueueRemoval,
    ReportUse,
    SegmentKind,
    SegmentStatus,
    ShiftStatus,
    ShowSlot,
    SignalKind,
    SlotFormat,
    StandbyState,
    StationConfig,
    binding_id,
    playing_at,
    programme_identity,
)
from news_wire import retire_news, selected_article
from programme_music import MusicKind
from reading_clock import ReadingCue, ReadingEnd, next_cue
from readings import Book, Readings
from song_rotation import expand, used_in_rotation
from station_breaks import PreparedBreak, StationClip, StationService, StationTiming
from voice import HandoverTone, voice_stamp

LOG = logging.getLogger("radio.air")

_STATION_REEL_CATEGORIES = frozenset(("bumper", "promo", "original", "ad", "campaign"))


class IdleCallReason(StrEnum):
    IDLE = "idle"
    STATION_FILL = "station_fill"


@dataclass(frozen=True, slots=True)
class _IdleCall:
    reason: IdleCallReason
    key: str
    signal_id: str


class AirPlayoutMixin(StationTiming):
    async def _tick_locked(self, now: float | None = None) -> tuple[str, dict | None] | None:
        self._next_boundary = None
        self._earlier_boundary.clear()
        if self._shutting_down:
            return ("stop", None)
        # Cancelling in-flight audio for a removed channel can cross a
        # playout deadline. Sample the live clock after that wait.
        st = self.config.station
        enabled_ids = {c.id for c in st.channels if c.enabled}
        await self._discard_standby(self._standby.keys() - enabled_ids)
        ts = float(self.clock()) if now is None else now
        try:
            self.briefs.observe_production_day(st, ts)
        except Exception as exc:
            LOG.warning("Could not record the production day (%s)", type(exc).__name__)
        if ts - self._last_news_check >= 10.0:
            self._last_news_check = ts
            self.publisher_previews.retire(ts)
            retire_news(self, ts)
        self.expire_queue(ts)
        if ts - self._last_retire >= 300.0:
            self._last_retire = ts
            if self.store.mode() != PlaybackMode.LIVE:
                self.store.reconcile_orphaned_playing(ts)
            protected = {buf.spot.audio_file for buf in self._standby.values() if buf.spot}
            library = (self.breaks.library if self.breaks else set()) | (self.readings.library if self.readings else set())
            self.store.retire_expired_audio(now=ts, protected=protected, library=library.union(self.music.library))
        if st != self._roster:
            self._reconcile_roster(st, ts)
            self._roster = st
        pending_action: tuple[str, dict | None] | None = None
        for retired in self._active_slot_state.keys() - enabled_ids:
            self._reset_host_wait(retired)
            self._active_slot_state.pop(retired)
        self.quiet.keep(enabled_ids)
        # Sweep expired standby offers across ALL channels (including disabled/removed ones)
        self.store.expire_all_stale_standby_offers(ts)
        # Cancel lingering open standby offers / panel asks on disabled or removed channels
        for offer in self.store.open_standby_offers(limit=50):
            if offer["channel"] not in enabled_ids:
                self.store.cancel_open_standby_offers(offer["channel"], reason="channel_disabled", now=ts)
                self._clear_channel_wakes(offer["channel"])
            elif not self.standby_current(offer, ts):
                self.store.resolve_standby_offer(offer["id"], StandbyState.CANCELLED,
                                                 decline_reason="assignment_changed", now=ts)
        # Close out any lingering PLAYING rows for channels disabled or removed via hot-reload
        for lingering in self.store.playing_segments():
            if lingering["channel"] not in enabled_ids:
                self.store.finish_segment(lingering["id"], SegmentStatus.SKIPPED, ts)
                if lingering["channel"] == self.local.playing_channel:
                    pending_action = ("stop", None)
        if self.local.playing_channel is not None and self.local.playing_channel not in enabled_ids:
            pending_action = ("stop", None)
        if self.store.mode() != PlaybackMode.LIVE:
            self.quiet.clear()
            self._programme_tick_at.clear()
            await self._discard_standby(list(self._standby))
            return ("stop", None)
        for ch in st.channels:
            if not ch.enabled:
                self._clear_channel_wakes(ch.id)
                continue
            with self.shadow.observing(self, ch.id, ts) if self.shadow is not None else nullcontext():
                ch_action = await self._tick_channel(ch, st, ts)
            self._observe_quiet(ch, ts)
            # Retiring the old channel must not override a new local start.
            if ch_action is not None and (pending_action is None or ch_action[0] == "play"):
                pending_action = ch_action
        # The heartbeat records completion. Opening eligibility follows the
        # time actually evaluated, even when a tick straddles the hour.
        self._programme_tick_at = dict.fromkeys(enabled_ids, ts)
        return pending_action

    def _observe_quiet(self, ch: ChannelConfig, now: float) -> None:
        if ch.id not in self._programme_keys:
            self.quiet.forget(ch.id)
            return
        staged = self.stage_active_fn is not None and self.stage_active_fn(ch.id, now)
        self.quiet.observe(ch.id, now, on_air=staged or playing_at(self.store.current_segment(ch.id), now))

    def _panel_blocks_programming(self, channel: str) -> bool:
        cue = self.dialogue_chime
        if cue is None:
            return self.store.count_open_panel_asks(channel) > 0
        # After its ID a late guest can wait over a spoken station notice.
        # The invitation stays open and still excludes automatic music.
        for question_id in self.store.pending_question_ids(channel):
            segment = self.store.get_segment(cue.segment_id(question_id)) if question_id else None
            if (not segment or segment["channel"] != channel or segment["kind"] != SegmentKind.SPOT
                    or segment["status"] != SegmentStatus.FINISHED or segment["started_at"] is None):
                return True
        return False

    def _start_reply_chime(
        self, ch: ChannelConfig, st: StationConfig, ended: dict, host: str,
        slot_start: int, slot_end: int, now: float,
    ) -> dict | None:
        cue = self.dialogue_chime
        if (cue is None or ended["kind"] != SegmentKind.VOICE or ended["is_panel"]
                or not ended["thread_id"] or ended["speaker"] != host
                or ended["started_at"] is None
                or (ch.shows and (ended["started_at"] < slot_start or now + cue.duration > slot_end))):
            return None
        # Only the actual question ending in this tick can trigger the ID.
        # A waiting invitation in another turn cannot extend it or repeat it.
        if not self.store.pending_reply_for(ch.id, ended["id"], host):
            return None
        try:
            path = cue.publish(self.store.audio_dir, ended["id"])
        except OSError as exc:
            LOG.warning("Skipping unavailable dialogue chime (%s)", type(exc).__name__)
            return None
        try:
            with self.store.transaction():
                segment = self.store.enqueue_segment(
                    channel=ch.id, kind=SegmentKind.SPOT, speaker="station", speaker_name=st.name,
                    seg_id=cue.segment_id(ended["id"]), title=st.name, audio_file=path.name,
                    duration=cue.duration, now=now, programme_key=ended["programme_key"],
                )
                started = self.store.start_segment(segment["id"], now)
                if started is None:
                    self.store.finish_segment(segment["id"], SegmentStatus.CANCELLED, now)
        except BaseException:
            _safe_unlink(path)
            raise
        if started is None:
            _safe_unlink(path)
        return started

    def _programme_key(self, ch: ChannelConfig, now: float) -> str | None:
        """Identify a real occurrence, including a confirmed substitution.

        A continuous channel has synthetic hourly clock ticks. Its unchanged
        presenter and current track can continue across those ticks.
        """
        tz = self.config.station.tz()
        show, start, end = ch.current_show(now, tz)
        if not ch.enabled or (ch.shows and show is None):
            return None
        host, row, _, _ = self.effective_host(ch, now, tz)
        booking = (row["programme_booking_id"] if row and row["status"] in (
            ShiftStatus.ON_AIR, ShiftStatus.COMMITTED,
        ) else None)
        return programme_identity(ch.id, show.title if show else None, start, end, host, booking)

    def _permitted_interlude(self, ch: ChannelConfig, seg: dict, now: float, *, observe: bool) -> bool:
        st = self.config.station
        cue = self.music.library.get(seg["audio_file"])
        if cue and cue.kind is MusicKind.GAP:
            if not self.breaks or self.breaks.suspended or self.config.last_error or not st.auto_dj_enabled:
                return False
        elif not self.breaks or not self.breaks.permits_playing(seg, st.tz()):
            return False
        intro = self._station_intros.get(ch.id)
        if not intro or intro[0] != seg["id"] or intro[1] == st.revision:
            return True
        # The approved edition can change while an older introduction airs.
        # Recheck only the original first note and master recorded on admission.
        if st.limits_song_repeats and (issued := self.store.issued_music(seg["id"])):
            onset, master = issued
            if now < onset and self.store.heard_song(seg["id"]) is None:
                history = used_in_rotation(self.store, st, self.breaks, ch.id, onset, heard_through=now)
                if seg["audio_file"] in history.originals or master in history.originals:
                    if not observe:
                        self.store.cut_before_music(seg["id"], now)
                    return False
        # A monitor must also leave a successful check for playout to make.
        if not observe:
            self._station_intros[ch.id] = seg["id"], st.revision
        return True

    def _belongs_to_programme(self, seg: dict, ch: ChannelConfig, key: str | None, now: float,
                              *, observe: bool = False) -> bool:
        if key is None:
            return False
        if seg["kind"] == SegmentKind.SPOT and seg["status"] == SegmentStatus.PLAYING:
            cue = self.music.library.get(seg.get("audio_file"))
            play = self.store.station_play(seg["id"])
            is_reel_clip = (
                play is not None
                and play[0] in _STATION_REEL_CATEGORIES
                and play[2] is not PlayPurpose.FALLBACK
            )
            if ((is_reel_clip or (cue and cue.kind is MusicKind.GAP))
                    and not self._permitted_interlude(ch, seg, now, observe=observe)):
                return False
        if seg["programme_key"] is not None:
            return seg["programme_key"] == key
        # Before the migration, no guest segment can prove whose
        # invitation authorized it. A current host track can continue.
        host, _, start, _ = self.effective_host(ch, now, self.config.station.tz())
        return not ((ch.shows and seg["created_at"] < start) or seg["is_panel"]
                    or ((ch.shows or ch.default_host or host) and seg["speaker"] not in (host, "station", None)))

    def _matches_programme(self, seg: dict, ch: ChannelConfig, key: str | None, now: float,
                           *, observe: bool = False) -> bool:
        if not self._belongs_to_programme(seg, ch, key, now, observe=observe):
            return False
        if seg["status"] == SegmentStatus.QUEUED:
            if seg["created_at"] < self.store.queue_cutoff(now) or not self.scripts.can_queue(seg["id"], now):
                return False
            if seg["thread_id"]:
                if not self.store.panel_context_current(seg["id"], now):
                    return False
                show = ch.current_show(now, self.config.station.tz())[0]
                if (show and show.review_panel_sources
                        and self.scripts.uncited_opening_waits(ch.id, seg["thread_id"])):
                    return False
        if not seg["is_panel"] and not seg["thread_id"]:
            if seg["speaker"] not in (None, "station") and self.store.is_relief_segment(seg["id"]):
                st = self.config.station
                # An upcoming panel question on this channel waits behind an
                # accepted cover. It must not revoke a song already on air.
                return (st.is_standby_host(seg["speaker"])
                        and seg["speaker"] not in self.busy_hosts(st, now, ch.id))
        if seg["kind"] in (SegmentKind.VOICE, SegmentKind.SPOT):
            news = self.store.segment_news(seg["id"])
            if news and not self._news_presenter_allowed(news, seg, ch, now):
                return False
        if not seg["is_panel"] and not seg["thread_id"]:
            return True
        st = self.config.station
        if seg["is_panel"]:
            return (self.store.reply_origin_current(seg["id"], now)
                    and st.panel_allowed(ch, now, seg["speaker"])
                    and seg["speaker"] not in self.busy_hosts(st, now, ch.id))
        if seg["thread_id"] and seg["status"] == SegmentStatus.QUEUED:
            ask = self.store.question_for_segment(seg["id"])
            if ask and (ask["state"] not in (AskState.OPEN, AskState.ANSWERED)
                        or not st.panel_allowed(ch, now, ask["guest"])
                        or ask["guest"] in self.busy_hosts(st, now, ch.id)):
                return False
        return True

    def thread_current(self, thread: str, ch: ChannelConfig, now: float) -> bool:
        meta = self.store.thread_meta(thread)
        if (not meta or not meta["ask_segment_id"] or meta["channel"] != ch.id
                or meta["state"] == AskState.WITHDRAWN
                or not self.store.panel_thread_since_close(ch.id, thread, now)):
            return False
        key = self._programme_key(ch, now)
        for ref in ("ask_segment_id", "reply_segment_id"):
            if not meta[ref]:
                continue
            item = self.store.get_segment(meta[ref])
            if (not item or item["status"] in (SegmentStatus.CANCELLED, SegmentStatus.FAILED, SegmentStatus.SKIPPED)
                    or not self._matches_programme(item, ch, key, now)):
                return False
        return True

    def _idle_notice(self, seg: dict) -> bool:
        return (seg["kind"] == SegmentKind.SPOT and seg["speaker"] == "station"
                and self.store.segment_role(seg["id"]) != "newsroom")

    def _audio_ready(self, segment: dict, *, observe: bool = False) -> bool:
        if segment["kind"] not in (SegmentKind.VOICE, SegmentKind.SPOT):
            return True
        if segment["kind"] == SegmentKind.VOICE and not (segment.get("text") or "").strip():
            return False
        name = segment.get("audio_file")
        if name and name.startswith("theme-"):
            return self.music.available(name)
        if name and name.startswith(HandoverTone.PREFIX):
            return HandoverTone.available(self.store.audio_dir, name)
        if name and self.breaks and name in self.breaks.by_filename:
            return self.breaks.can_supply(name) if observe else self.breaks.available(name)
        return bool(name and voice_stamp(self.store.audio_dir, name) is not None)

    def current_air(self, ch: ChannelConfig, now: float, *, observe: bool = False) -> dict | None:
        if self.store.mode() != PlaybackMode.LIVE:
            return None
        return self._scheduled_segment(ch, now, observe=observe)

    def _scheduled_segment(self, ch: ChannelConfig, now: float, *, observe: bool = False) -> dict | None:
        cur = self.store.current_segment(ch.id)
        if (playing_at(cur, now) and self._audio_ready(cur, observe=observe)
                and self._matches_programme(cur, ch, self._programme_key(ch, now), now, observe=observe)):
            return cur
        return None

    def playing_now(self):
        """Apply the same clock and ownership checks to every public media route."""
        now = float(self.clock())
        for ch in self.config.station.channels:
            if ch.enabled and (cur := self.current_air(ch, now)):
                yield cur

    def queued_air_count(self, ch: ChannelConfig, now: float) -> int:
        key = self._programme_key(ch, now)
        if key is None:
            return 0
        return sum(self._matches_programme(seg, ch, key, now) for seg in self.store.queued_ownership(ch.id))

    @contextmanager
    def _programme_queue(self, ch: ChannelConfig, now: float) -> Iterator[Iterator[dict]]:
        key = self._programme_key(ch, now)
        if key is None:
            yield iter(())
            return
        with self.store.playout_queue(ch.id) as queue:
            yield (seg for seg in queue if self._matches_programme(seg, ch, key, now))

    def queued_air(self, ch: ChannelConfig, now: float, limit: int, *, offset: int = 0) -> list[dict]:
        if limit <= 0:
            return []
        # A handoff can invalidate a whole page. Only playable items count towards the offset.
        result = []
        with self._programme_queue(ch, now) as queue:
            for seg in queue:
                if offset:
                    offset -= 1
                    continue
                result.append(seg)
                if len(result) == limit:
                    break
        return self.store.with_tracks(result)

    def _closed_reviewed_question(self, seg: dict, key: str | None) -> bool:
        if not key or seg["programme_key"] != key or not seg["thread_id"] or seg["is_panel"]:
            return False
        ask = self.store.question_for_segment(seg["id"])
        return bool(ask and ask["reply_review_id"] and ask["state"] in (AskState.DECLINED, AskState.WITHDRAWN))

    @staticmethod
    def _opening_wait(st: StationConfig, queue: list[dict], now: float) -> float:
        """A later recording cannot bridge an expired gap or a clock reversal."""
        first = last = queue[0]["created_at"]
        for line in queue:
            at = line["created_at"]
            if at > now or at < last or at - last >= st.panel_idle_seconds:
                return 0
            last = at
        return min(first + st.panel_buffer_seconds, last + st.panel_idle_seconds) - now

    def _discussion_opening(self, st: StationConfig, ask: dict) -> bool:
        return ask["turn_index"] == 1 or (
            st.buffer_panel_after_song and st.panel_buffer_seconds > 0
            and self.store.panel_return_active(ask["id"])
        )

    def _observe_opening_wait(self, channel: str, queue: list[dict], now: float) -> None:
        # A song can keep playing beyond the deadline. Remember the first
        # observed expiry even if a later clock correction puts the answer
        # back inside the window. Status reads never advance this marker.
        st = self.config.station
        if not (queue and self.prepare_panel and st.panel_buffer_seconds and st.panel_idle_seconds):
            return
        threads: dict[tuple[str, str], list[dict]] = {}
        for line in queue:
            if line["kind"] == SegmentKind.VOICE and line["thread_id"]:
                threads.setdefault((line["programme_key"], line["thread_id"]), []).append(line)
        if not threads:
            return
        marker = f"panel_idle_expired:{channel}"
        expired = set((self.store.get_meta(marker) or "").split())
        current = set()
        for lines in threads.values():
            head = lines[0]
            if head["id"] in expired:
                current.add(head["id"])
            # A temporary rollback can put this thread's most recent admission
            # ahead of now. Only a missed deadline or reversed admission order
            # inside this thread survives a subsequent clock correction.
            elif not head["is_panel"] and self._opening_wait(st, lines, max(now, lines[-1]["created_at"])) <= 0:
                opening = self.store.question_for_segment(head["id"])
                if opening and self._discussion_opening(st, opening):
                    current.add(head["id"])
        # One bounded entry per channel. Only a new expiry needs a write.
        if current - expired:
            self.store.set_meta(marker, " ".join(sorted(current)))

    def _cancel_queued_line(self, channel: str, seg: dict, now: float) -> None:
        self.store.finish_segment(seg["id"], SegmentStatus.CANCELLED, now)
        self.scripts.cancel_unplayed(seg["id"], "programme_changed", now)
        # An ad-lib introduction has no script receipt to cancel its song.
        if seg["kind"] == SegmentKind.VOICE and (song := self.store.queued_song_after(channel, seg["id"])):
            self.store.finish_segment(song, SegmentStatus.CANCELLED, now)

    def _retire_unheard_question(self, ask: dict, now: float) -> None:
        """Release the exact invitation and its request in the caller's transaction."""
        line = self.store.get_segment(ask["ask_segment_id"])
        if not line or line["status"] != SegmentStatus.QUEUED or line["started_at"] is not None:
            return
        channel = ask["channel"]
        if ask["reply_review_id"]:
            # Pause or restart can finish the previous segment before the next tick.
            previous = self.store.current_segment(channel) or self.store.last_aired(channel, now)
            if (previous and previous["programme_key"] == line["programme_key"]
                    and previous["status"] in (SegmentStatus.PLAYING, SegmentStatus.FINISHED)):
                self.store.set_meta(f"missed_answer:{channel}", previous["id"])
        self._cancel_queued_line(channel, line, now)

    def _reconcile_queue(self, ch: ChannelConfig, key: str | None, now: float) -> tuple[bool, bool]:
        """Return whether work remains and whether a reviewed question lost its answer."""
        queued = self.store.queued_ownership(ch.id)
        stale = [s for s in queued if not self._matches_programme(s, ch, key, now)]
        missed = any(self._closed_reviewed_question(s, key) for s in stale)
        if stale:
            with self.store.transaction():
                # Retire a declined question immediately. Only the clip currently
                # playing may hand off to its fallback, even across a restart.
                if missed and (current := self.store.current_segment(ch.id)):
                    self.store.set_meta(f"missed_answer:{ch.id}", current["id"])
                for seg in stale:
                    self._cancel_queued_line(ch.id, seg, now)
                # Withdrawing a question can also retire related answers.
                queued = self.store.queued_ownership(ch.id)
        self._observe_opening_wait(ch.id, queued, now)
        return bool(queued), missed

    def _voice_ready(self, segment: dict, *, observe: bool = False) -> bool:
        return segment["kind"] == SegmentKind.VOICE and self._audio_ready(segment, observe=observe)

    @property
    def uses_station_breaks(self) -> bool:
        return self.breaks is not None or self.breaks_error

    @staticmethod
    def _presenter_on_air(ch: ChannelConfig, host: str, shift: dict | None) -> bool:
        # A continuous programme outlives its hourly bookkeeping row. The
        # dispatcher can run before the first playout tick of the new hour.
        if shift is None:
            return not ch.shows
        return shift["host"] == host and shift["status"] == ShiftStatus.ON_AIR

    def _solo_followup_due(self, ch: ChannelConfig, host: str, shift: dict | None,
                           line: dict, now: float, end: int) -> bool:
        """The presenter can prepare another live line while this one is still audible."""
        if (not self._presenter_on_air(ch, host, shift)
                or line["kind"] != SegmentKind.VOICE or line["speaker"] != host
                or line["is_panel"] or line["is_fill"] or line["thread_id"] or not playing_at(line, now)
                or (ch.shows and line["ends_at"] >= end - self.config.station.handover_seconds)):
            return False
        if (self.store.next_queued(ch.id) or self.scripts.pending_host_script(ch.id, host, now)
                or (self.stage_active_fn and self.stage_active_fn(ch.id, now))
                or self._has_live_question(ch.id, now) or self.listener_has_priority(ch, now, for_fill=True)):
            return False
        return self.store.standalone_voice(line["id"])

    def next_break(self, ch: ChannelConfig, now: float, *, include_paused: bool = False) -> dict:
        """The next host line belongs to this occurrence and must already be playable.

        No future playlist is required. Speech in progress, panel answers,
        station fill and text-only drafts do not cover the next host break.
        """
        st = self.config.station
        host, row, _, end = self.effective_host(ch, now, st.tz())
        active = bool(host and (include_paused or self.store.mode() == PlaybackMode.LIVE)
                      and self._presenter_on_air(ch, host, row))
        cur = self._scheduled_segment(ch, now) if active else None
        earliest = self.music.next_handoff(cur, now)
        first = None
        with self._programme_queue(ch, now) if active else nullcontext(()) as queue:
            for segment in queue:
                if not segment["is_panel"] or segment["kind"] != SegmentKind.VOICE:
                    first = segment
                    break
                if not self._voice_ready(segment):
                    break
                earliest += segment["duration"]
        ready = bool(first and first["kind"] == SegmentKind.VOICE
                     and not first["is_panel"] and first["speaker"] == host
                     and (not ch.shows or earliest + first["duration"] <= end)
                     and self._voice_ready(first)
                     and self.scripts.can_queue(first["id"], now, start_at=earliest))
        awaiting_review = bool(ready and not self._answer_ready(
            first, ch, self._programme_key(ch, now), now, earliest, end,
        ))
        if awaiting_review:
            ready = False
        if ready and (news := self.store.segment_news(first["id"])):
            ready = self._news_fits(news, earliest, first["duration"], end if ch.shows else None)
        # An older inbox item can still be answered. It must not tell an
        # editor that this break is waiting for a listener. A queued reply
        # protects its place but no longer needs the presenter's attention.
        holds_fill = self.listener_has_priority(ch, now, for_fill=True)
        next_cue_at = None
        if not active:
            state = BreakState.OFF_DUTY
        elif awaiting_review or self._has_live_question(ch.id, now):
            state = BreakState.AWAITING_PANEL
        elif holds_fill and self.listener_has_priority(ch, now, for_fill=True, needs_reply=True):
            state = BreakState.LISTENER_REQUEST
        elif ch.shows and (end - now <= st.handover_seconds or earliest >= end):
            state = BreakState.HANDOVER
        elif not cur or cur["kind"] != SegmentKind.TRACK:
            state = BreakState.AT_MIC
        elif not ready:
            state = BreakState.UNCOVERED
        else:
            state = BreakState.READY
            next_cue_at = min(cur["ends_at"], end - st.handover_seconds) if ch.shows else cur["ends_at"]
        return {
            "state": state,
            "request_holds_fill": holds_fill,
            "script_ready": ready,
            "voice_segment_id": first["id"] if ready else None,
            "next_cue_at": next_cue_at,
        }

    def _news_presenter_allowed(self, item: dict, seg: dict, ch: ChannelConfig, now: float) -> bool:
        actor = item["handled_by"]
        st = self.config.station
        if actor == "operator":
            return seg["speaker"] == "station"
        if not actor or seg["speaker"] != actor or actor in self.busy_hosts(st, now, ch.id):
            return False
        if st.is_newsroom(actor):
            return True
        try:
            self._check_host_authority(st, ch, actor, now)
        except ValueError:
            return False
        return True

    def _news_fits(self, item: dict, start: float, duration: float, until: float | None) -> bool:
        item = selected_article(self, item, start, allow_stored=True)
        if not item or item["status"] != NewsroomStatus.QUEUED:
            return False
        if (source := item.get("source")) and (source["verified_at"] is None or start < source["published_at"]):
            return False
        deadline = self.store.news_deadline(item)
        return ((deadline is None or start + duration <= deadline)
                and (until is None or start + duration <= until))

    def _check_panel_room(self, ch: ChannelConfig, line: dict, now: float, *,
                          view: PanelQueue = LIVE_QUEUE):
        """Use playout order, including a timely answer moving ahead of a paired song."""
        st = self.config.station
        # A live queue can still move forward by the time a guest goes on
        # duty elsewhere. Reject a projected conflict at admission only when
        # the station has opted into holding questions for a reply.
        reserve_guest = line["is_panel"] and (st.panel_buffer_seconds or st.panel_followup_seconds)
        if not ch.shows and not reserve_guest:
            return
        _, start, end = ch.current_show(now, st.tz()) if ch.shows else (None, now, math.inf)
        current = self.current_air(ch, now, observe=view.observe)
        cut = self.music.next_handoff(current, now)
        # Only walk the actual queue when the total could reach a handover.
        # A timely answer can still fit ahead of a reserved song.
        horizon = cut + self.store.reserved_seconds(ch.id, excluding=view.skipped)
        if horizon + self._air_tick_seconds() < end and not (
            reserve_guest and self._scheduled_conflict(line["speaker"], ch.id, int(cut), math.ceil(horizon))
        ):
            return
        inserted = None
        skipped = frozenset(view.skipped)
        # Review reconciliation runs before the clock discards missing
        # media. At an idle cut, an unplayable prefix cannot displace a
        # queued question. Never speculate beyond the first playable item
        # or shorten a reservation when admitting a new panel reply.
        before_head = not view.observe and current is None and not line["is_panel"]
        key = self._programme_key(ch, now) if before_head else None
        with self.store.playout_queue(ch.id) as queue:
            for seg in queue:
                if seg["id"] in skipped:
                    continue
                if before_head:
                    # At a cut where the prefix plus this question cannot
                    # fit, the whole exchange cannot have a private window.
                    if seg["id"] != line["id"] and self.removal_at_cut(seg, ch, key, now, end, start):
                        continue
                    before_head = False
                cut += seg["duration"]
                if inserted is not None:
                    # Only protect requests which would have finished on time
                    # without this reply. Earlier tracks keep their position.
                    if cut - inserted > end:
                        return
                    if (cut > end and seg["kind"] == SegmentKind.TRACK
                            and self.scripts.has_pending_song_request(ch.id, seg["id"])):
                        raise NoAirtime("The panel reply would cut short a listener request")
                if seg["id"] == line["id"]:
                    if cut + self._air_tick_seconds() >= end:
                        raise NoAirtime("Not enough airtime for the panel turn before handover",
                                        too_long=now + line["duration"] + self._air_tick_seconds() >= end)
                    if not seg["is_panel"]:
                        return
                    if reserve_guest and self._scheduled_conflict(
                        seg["speaker"], ch.id, int(cut - seg["duration"]), math.ceil(cut)
                    ):
                        raise NoAirtime("The reply overlaps the guest's shift on another channel")
                    inserted = seg["duration"]
        if inserted is None:
            raise ValueError("Panel turn is no longer queued")

    def _late_song_request(self, ch: ChannelConfig, seg: dict, now: float, end: int) -> bool:
        # At this point even an immediate start would cut the requested recording.
        return bool(ch.shows and seg["kind"] == SegmentKind.TRACK and now + seg["duration"] > end
                    and self.scripts.has_pending_song_request(ch.id, seg["id"]))

    def panel_preparation(self, ch: ChannelConfig, host: str, now: float, end: int) -> dict | None:
        """The private preparation ceiling. Actual playout still needs material at every cut."""
        if self.store.mode() != PlaybackMode.LIVE or not (head := self.store.next_queued(ch.id)):
            return None
        key = self._programme_key(ch, now)
        if key and (wait := self._panel_window(ch, self.config.station, head, host, key, now, end).wait) > 0:
            return {"thread_id": head["thread_id"], "hold_limit_at": now + wait}
        return None

    def _panel_window(self, ch: ChannelConfig, st: StationConfig, first: dict, host: str,
                      key: str, now: float, end: int, *, view: PanelQueue = LIVE_QUEUE) -> _PanelWindow:
        """Bound the time available before the exchange has to start."""
        if (not (st.panel_buffer_seconds or st.panel_followup_seconds)
                or not self.prepare_panel or not self.breaks
                or first["created_at"] > now or not first["thread_id"]
                or first["is_panel"] or first["speaker"] != host
                or binding_id("mic", host) not in self.wired_outputs
                or self.scripts.needs_previous_song(first["id"])
                or (self.stage_active_fn and self.stage_active_fn(ch.id, now))):
            return _PanelWindow()
        opening = self.store.question_for_segment(first["id"])
        if not opening:
            return _PanelWindow()
        followup = not self._discussion_opening(st, opening)
        # Time already spent behind a song counts. Never renew the original
        # deadline for a turn recorded before the preceding reply aired.
        budget = st.panel_followup_seconds if followup else st.panel_buffer_seconds
        elapsed = now - first["created_at"]
        if (not budget or elapsed >= max(budget, st.panel_review_seconds)
                or (ch.shows and end - now <= st.handover_seconds)):
            return _PanelWindow()
        queue = self.store.queued_ownership(ch.id, excluding=view.skipped)
        ordinary = budget - elapsed
        if not followup and st.panel_idle_seconds:
            expired = (self.store.get_meta(f"panel_idle_expired:{ch.id}") or "").split()
            if not queue or queue[0]["id"] != first["id"] or first["id"] in expired:
                ordinary = 0
            else:
                ordinary = self._opening_wait(st, queue, now)
        if followup:
            if opening["state"] != AskState.OPEN or len(queue) != 1:
                return _PanelWindow()
            previous_end = self.store.preceding_reply_end(opening, key, now)
            if previous_end is None:
                return _PanelWindow()
            if previous_end > first["created_at"]:
                # A question prepared with the preceding pair gets no new
                # invitation window. Only its pending review can still qualify.
                ordinary = 0
        # Only a single pending reply at the cut can use the review ceiling.
        # Keep the normal deadline in case the extension would conflict with a shift.
        left = ordinary
        needs_reply = len(queue) == 1 and opening["state"] == AskState.OPEN and bool(opening["reply_review_id"])
        if needs_reply:
            left = max(left, st.panel_review_seconds - elapsed)
        if left <= 0:
            return _PanelWindow()
        voice_seconds = self.store.reserved_seconds(ch.id, excluding=view.skipped)
        reserved = voice_seconds + (len(queue) + 1) * self._air_tick_seconds()
        if ch.shows:
            left = min(left, end - now - reserved, end - now - st.handover_seconds)
        if left <= 0:
            return _PanelWindow()
        replies = set()
        guests = set()
        pending = []
        latest = opening
        for line in queue:
            if (line["thread_id"] != first["thread_id"] or line["kind"] != SegmentKind.VOICE
                    or line["programme_key"] != key or not self._matches_programme(line, ch, key, now)):
                return _PanelWindow()
            # A spoken reply to a listener can itself be the question.
            # Forcing that question to air before its required answer is
            # ready would cancel both. Keep requested recordings ahead.
            own_comment = needs_reply and line["id"] == first["id"]
            if self.store.has_pending_request(ch.id, line["id"], songs_only=own_comment):
                return _PanelWindow()
            source = self.store.get_segment(line["id"])
            if not source or not self._voice_ready(source, observe=view.observe):
                return _PanelWindow()
            if line["is_panel"]:
                continue
            ask = self.store.question_for_segment(line["id"])
            # A presenter returning without another invitation is the close.
            if (not ask or not self._preparation_wired(ask["guest"])
                    or ask["state"] not in (AskState.OPEN, AskState.ANSWERED)):
                return _PanelWindow()
            guests.add(ask["guest"])
            if ask["turn_index"] > latest["turn_index"]:
                latest = ask
            if ask["state"] == AskState.OPEN:
                if not self.queued_panel_ask(ask, now, view=view):
                    return _PanelWindow()
                pending.append(ask)
            else:
                replies.add(ask["reply_segment_id"])
        unanswered = {a["guest"] for a in pending}
        # An unanswered invitation has no recorded length to reserve yet.
        # Leave the handover window after the queued lines for that answer,
        # including when the guest moves to a different channel.
        if unanswered and ch.shows:
            left = min(left, end - now - reserved - st.handover_seconds)
            if left <= 0:
                return _PanelWindow()
        if latest["state"] == AskState.ANSWERED:
            pending.append(latest)
        if replies != {s["id"] for s in queue if s["is_panel"]}:
            return _PanelWindow()
        # At each cut, a complete exchange can cover another turn if its
        # playable audio spans even the slowest gap between admissions.
        # A new question before the cut puts the answer back in the budget.
        ready = (st.panel_start_seconds > 0 and not followup and not unanswered
                 and latest["state"] == AskState.ANSWERED and voice_seconds >= st.panel_start_seconds
                 and queue[-1]["id"] in replies and queue[-1]["created_at"] <= now
                 and all(0 <= b["created_at"] - a["created_at"] <= voice_seconds for a, b in pairwise(queue)))

        def fits(wait: float) -> bool:
            if any(not self.store.preparation_cued(ask, self.wired_outputs, now + wait) for ask in pending):
                return False
            for guest in guests:
                until = now + wait + reserved + (st.handover_seconds if guest in unanswered else 0)
                if self._scheduled_conflict(guest, ch.id, int(now), math.ceil(until)):
                    return False
            return True

        if (left > ordinary and self.scripts.awaiting_reply_review(opening, now, until=now + left, view=view)
                and fits(left)):
            return _PanelWindow(left)
        normal_wait = min(left, ordinary)
        if normal_wait > 0 and fits(normal_wait):
            return _PanelWindow(normal_wait, ready=ready)
        return _PanelWindow()

    def followup_route(self, guest: str) -> bool:
        # Only a dedicated wire can carry a private answer for review.
        if self.config.station.review_prepared_replies:
            return self._preparation_wired(guest)
        return binding_id("panel", guest) in self.wired_outputs or "cue" in self.wired_outputs

    def check_panel_choice(self, ch: ChannelConfig, host: str, thread: str, guest: str | None,
                           reply_id: str, now: float, *, delivery: Delivery, comment: bool = False):
        """Recheck a versioned choice after retry matching and before accepting new work."""
        if self.scripts.pending_host_script(ch.id, host, now):
            raise Refusal("pending_script", "Check your current draft before continuing this discussion")
        latest = self.store.thread_meta(thread)
        ask = latest and self.store.question_for_segment(latest["ask_segment_id"])
        if (not ask or ask["reply_segment_id"] != reply_id or ask["host"] != host or ask["channel"] != ch.id
                or (guest and (ask["guest"] != guest or ask["callout_guest"]))):
            raise Refusal("queue_changed", "Read the current panel exchange before replying.")
        reply = self.store.get_segment(reply_id)
        if reply and reply["status"] == SegmentStatus.QUEUED:
            if delivery != Delivery.SCRIPTED:
                raise Refusal("review_required", "Send a prepared follow-up with delivery=scripted.")
            if comment and not guest and self.prepared_comment_ready(ch, ask, now):
                return
            if (guest and self.scripts.has_review_outputs(host)
                    and any(p["handle"] == guest for p in self.preparable_panelists(ch, host, now))
                    and self.prepared_followup_ready(ch, ask, now)):
                return
        elif ((not guest or self.followup_route(guest))
              and (not comment or self.scripts.heard_pair(ch.id, reply_id, now))
              and self.store.completed_panel_return(ch.id, ask["id"], thread, now)):
            return
        raise Refusal("queue_changed", "Check the answer and available guests in radio_status again.")

    def prepared_followup_ready(self, ch: ChannelConfig, ask: dict, now: float) -> bool:
        """Leave at least the playout minimum for a new question and a tick to hand off."""
        _, _, end = ch.current_show(now, self.config.station.tz())
        cut = self.prepared_answer_end(ch, ask, now, end)
        return cut is not None and cut + 1.0 + self._air_tick_seconds() < end

    def prepared_comment_ready(self, ch: ChannelConfig, ask: dict, now: float) -> bool:
        """Allow a reviewed closing thought behind this recorded answer, including during its question."""
        st = self.config.station
        host, shift, _, end = self.effective_host(ch, now, st.tz())
        if (not ch.shows or self.config.last_error or self.store.mode() != PlaybackMode.LIVE
                or not host or host != ask["host"] or not self._presenter_on_air(ch, host, shift)
                or end - now <= st.handover_seconds or (self.stage_active_fn and self.stage_active_fn(ch.id, now))
                or not ask["reply_review_id"] or ask["callout_guest"] or self.store.count_open_panel_asks(ch.id)
                or not self.scripts.has_review_outputs(host) or self.scripts.next_song_reserved(ch.id)):
            return False
        cut = self.prepared_answer_end(ch, ask, now, end, comment=True)
        return cut is not None and cut + 1.0 + self._air_tick_seconds() < end

    def prepared_answer_end(self, ch: ChannelConfig, ask: dict, now: float, end: int, *,
                            comment: bool = False) -> float | None:
        """Check the recorded path to this answer without advancing the station clock."""
        key = self._programme_key(ch, now)
        current = self._scheduled_segment(ch, now)
        cut = self.music.next_handoff(current, now)
        question_seen = bool(comment and current and current["id"] == ask["ask_segment_id"])
        if comment and not question_seen and not self.prepared_panel_decisions(ch, ask["host"], now, ask_id=ask["id"]):
            return None
        with self.store.playout_queue(ch.id) as queue:
            for line in queue:
                if not self._matches_programme(line, ch, key, now):
                    continue
                if (line["thread_id"] != ask["thread_id"] or not self._voice_ready(line)
                        or not self.scripts.can_queue(line["id"], now, start_at=cut)
                        or not self._answer_ready(line, ch, key, now, cut, end)):
                    return None
                tick_s = self._air_tick_seconds()
                done = cut + line["duration"] + tick_s
                if done >= end:
                    return None
                if line["is_panel"] and self._scheduled_conflict(line["speaker"], ch.id, int(cut), math.ceil(done)):
                    return None
                if line["id"] == ask["reply_segment_id"]:
                    if comment and (next(queue, None) is not None or not self.scripts.approved_reply(ask, line)):
                        return None
                    return done if question_seen else None
                question_seen = line["id"] == ask["ask_segment_id"]
                cut = done
        return None

    def _answer_ready(self, question: dict, ch: ChannelConfig, key: str | None, now: float,
                      at: float, end: int, *, observe: bool = False) -> bool:
        if not question["thread_id"] or question["is_panel"]:
            return True
        ask = self.store.question_for_segment(question["id"])
        if not ask or not ask["reply_review_id"]:
            return True
        if ask["state"] != AskState.ANSWERED or not ask["reply_segment_id"]:
            return False
        reply = self.store.get_segment(ask["reply_segment_id"])
        if (not reply or reply["status"] != SegmentStatus.QUEUED or not self._voice_ready(reply, observe=observe)
                or not self._matches_programme(reply, ch, key, now) or not self.scripts.approved_reply(ask, reply)):
            return False
        # The store places an approved answer immediately after its question.
        # Both turns need their actual airtime even if this tick arrived late.
        tick_s = self._air_tick_seconds()
        start = at + question["duration"]
        finish = start + tick_s + reply["duration"]
        return ((not ch.shows or finish + tick_s < end)
                and not self._scheduled_conflict(ask["guest"], ch.id, int(start), math.ceil(finish)))

    def _next_air(self, ch: ChannelConfig, key: str | None, now: float, end: int,
                  host: str | None, start: int, *, hold_panel: bool = False) -> tuple[dict | None, bool]:
        missed_answer = False
        with self.store.transaction():
            # A host can reclaim a station break directly between clock ticks.
            self.expire_queue(now)
            while (seg := self.store.next_queued(ch.id)) is not None:
                # A skipped introduction or an expired song can expose a
                # private question at this same cut. Check the surviving head.
                if hold_panel and key and host and seg["thread_id"] and not seg["is_panel"]:
                    st = self.config.station
                    window = self._panel_window(ch, st, seg, host, key, now, end)
                    if window.seconds > 0:
                        if fill := self._start_station_break(
                            ch, st, now, key, end, panel_lead=window.seconds, timed_only=window.ready,
                        ):
                            return fill, False
                        if not window.ready and self._review_waits_for_notice(ch, st, seg, now, window.wait):
                            return None, missed_answer
                reason = self.head_cut(seg, ch, key, now, end, start)
                match reason:
                    case HeadCut.PROGRAMME:
                        missed_answer = missed_answer or self._closed_reviewed_question(seg, key)
                        self.store.finish_segment(seg["id"], reason.status, now)
                        self.scripts.cancel_unplayed(seg["id"], "programme_changed", now)
                        continue
                    case HeadCut.NEWS:
                        self.store.expire_bulletin(seg["id"], now)
                        continue
                    case HeadCut.RECORDING:
                        self.store.finish_segment(seg["id"], reason.status, now)
                        self.scripts.cancel_unplayed(seg["id"], "recording_unavailable", now)
                        continue
                    case HeadCut.TRACK:
                        self.store.finish_segment(seg["id"], reason.status, now)
                        continue
                    case HeadCut.REPLY:
                        self.store.finish_segment(seg["id"], reason.status, now)
                        self.scripts.cancel_unplayed(seg["id"], "reply_not_ready", now)
                        missed_answer = True
                        continue
                    case None:
                        if news := self.store.segment_news(seg["id"]):
                            # Record the edition this bulletin airs with.
                            selected_article(self, news, now, allow_stored=True, commit=True)
                until: float | None = end if ch.shows else None
                if key:
                    st = self.config.station
                    booked = self.clip_before_song(ch, st, seg, key, now, end)
                    if booked is not None and (fill := self._start_station_break(ch, st, now, key, end, timed_only=True,
                                                                                 booked=booked)):
                        return fill, False
                    ending = self.song_ending(ch, st, seg, key, now, end) if seg["kind"] == SegmentKind.TRACK else None
                    if ending:
                        until = ending.ends_at / 1000
                started = self.scripts.start_item(seg, now, until=until)
                if not started and self.store.get_segment(seg["id"])["status"] == SegmentStatus.CANCELLED:
                    continue
                if (started and host and started["speaker"] == host and not started["is_panel"]
                        and started["kind"] == SegmentKind.VOICE and started.get("audio_file")):
                    self.store.record_shift_break(ch.id, start, now, segment_id=started['id'])
                if started and started["thread_id"] and not started["is_panel"]:
                    ask = self.store.question_for_segment(started["id"])
                    if ask and self.question_live(ask, now):
                        self._invite_panel(ask, now)
                return started, False
        return None, missed_answer

    def removal_at_cut(self, seg: dict, ch: ChannelConfig, key: str | None, now: float,
                       end: float, start: float) -> QueueRemoval | None:
        """Both admission steps of _next_air after any private panel hold, without side effects."""
        if reason := self.head_cut(seg, ch, key, now, end, start, observe=True):
            return (QueueRemoval.WITHDRAW_INVITATION if reason.status == SegmentStatus.CANCELLED
                    else QueueRemoval.KEEP_INVITATION)
        return self.scripts.start_refusal(seg, now, until=end if ch.shows else None)

    def head_cut(self, seg: dict, ch: ChannelConfig, key: str | None, now: float, end: float,
                 start: float, *, observe: bool = False) -> HeadCut | None:
        """Why `_next_air` would take this queued item off at `now`. Reads only."""
        stale_notice = self._idle_notice(seg) and (
            (self.stage_active_fn and self.stage_active_fn(ch.id, now))
            or (ch.shows and (seg["created_at"] < start or now + seg["duration"] > end))
        )
        # Recheck the actual cut. Earlier audio can finish after its planned handoff.
        finish = now + seg["duration"]
        tick_s = self._air_tick_seconds()
        late_relief = (ch.shows and seg["kind"] == SegmentKind.VOICE
                       and finish + tick_s >= end and self.store.is_relief_segment(seg["id"])
                       and (finish > end or self.store.queued_song_after(ch.id, seg["id"]) is not None))
        late_panel = (ch.shows and seg["thread_id"] and finish + tick_s >= end
                      and (seg["is_panel"] or self.store.question_for_segment(seg["id"])))
        if seg["is_panel"] and self._scheduled_conflict(seg["speaker"], ch.id, int(now), math.ceil(finish)):
            late_panel = True
        # A delayed tick can consume the margin left at admission.
        # Starting even one second would mark this request played.
        late_request = self._late_song_request(ch, seg, now, end)
        if (stale_notice or late_relief or late_panel or late_request or not self._matches_programme(seg, ch, key, now)
                or (seg["is_panel"] and not self.store.reply_origin_current(seg["id"], now, starting=True))):
            return HeadCut.PROGRAMME
        news = self.store.segment_news(seg["id"])
        if news and not self._news_fits(news, now, seg["duration"], end if ch.shows else None):
            return HeadCut.NEWS
        if not self._audio_ready(seg, observe=observe):
            return HeadCut.RECORDING
        if seg["kind"] == SegmentKind.TRACK and (
                self.store.missing_intro(seg["id"])
                or (seg["speaker"] == "station" and self.reserve.expired(self, ch, seg, now, observe=observe))):
            return HeadCut.TRACK
        # The normal panel lead has elapsed. Never air an unanswered
        # prepared question or turn it into a live invitation by accident.
        if not self._answer_ready(seg, ch, key, now, now, end, observe=observe):
            return HeadCut.REPLY
        return None

    @staticmethod
    def _stop_grace(stopped: float | None, st: StationConfig, now: float) -> bool:
        return stopped is not None and now < stopped + st.idle_spot_delay_seconds

    def _music_deadline(self, ch, st, now, end, cue, panel_lead=0):
        limit = min(end if ch.shows else now + cue.seconds,
                    self.breaks.next_timed_at(ch.id, now, st.tz(), st.timed_window_seconds) or now + cue.seconds)
        if panel_lead:
            limit = min(limit, now + panel_lead)
        # A late campaign can come off its repeat limit inside the current
        # booked window. The next hourly minute alone would miss that cut.
        service = StationService(self.store, ch.id, st, now)
        if service.recent:
            missed = self.breaks.missed_opening(
                StationClip("", "", cue.filename, min(cue.seconds, limit - now), None),
                channel=ch.id, now=now, tz=st.tz(), window=st.timed_window_seconds, rest=st.timed_rest_seconds,
                remaining=end - now if ch.shows else None,
                last_slot=service.served, recent_timed=service.recent,
            )
            if missed and now < missed.earliest < limit:
                limit = missed.earliest
        return limit

    def _opening(self, ch, st, show, start, end, now, key, host):
        if (not self.music.library or not show or show.format != SlotFormat.HOSTED or not host
                or self.config.last_error or self.breaks_error or not self.breaks or self.breaks.suspended
                or self._stop_grace(self.store.stopped_at(ch.id), st, now)):
            return None
        cue = self.music.opening(ch, show, start, end, now, self._programme_tick_at.get(ch.id))
        if not cue:
            return None
        # Retire the previous occurrence before weighing the new host's
        # queue. Do not start any of the new programme's lines early.
        with self.store.transaction():
            # Booking selection also consults the channel's open invitations.
            # An aired question from a previous slot can still be open at :00.
            self.store.withdraw_previous_questions(ch.id, start, now)
            while (head := self.store.next_queued(ch.id)) is not None:
                if self._belongs_to_programme(head, ch, key, now):
                    break
                self.store.finish_segment(head["id"], SegmentStatus.CANCELLED, now)
                self.scripts.cancel_unplayed(head["id"], "programme_changed", now)
        if self.store.count_open_panel_asks(ch.id) or self.listener_has_priority(ch, now):
            return None
        if head and (head["speaker"] != host or head["is_panel"] or not self._voice_ready(head)
                     or self.scripts.needs_previous_song(head["id"])
                     or not self._matches_programme(head, ch, key, now)):
            return None
        if self._timed_spot_due(ch, st, now, end, key):
            # A booked spot wins even with a ready presenter. A request may
            # prevent inserting it; leave the caller's queue untouched then.
            return self._start_station_break(ch, st, now, key, end, timed_only=True) if head else None
        limit = self._music_deadline(ch, st, now, end, cue)
        if now + cue.seconds > limit or now + cue.timing.talk_at + self.store.reserved_seconds(ch.id) > end:
            return None
        if head:
            limit = now + cue.timing.talk_at
        return self.music.start(cue, now=now, until=limit, programme=key,
                                station=st.name, opening_at=start)

    def _booked_music_exit(self, ch, st, key, cut, end, panel_lead):
        # A reel can change while a signal is playing. A booked spot can
        # claim the beat even when the song would overrun that same spot.
        reel = self.breaks
        if not reel or reel.suspended:
            return False
        tz = st.tz()
        if not any(c.rotation.due_at(cut, tz, st.timed_window_seconds) is not None for c in reel.short):
            return False
        if panel_lead is not None:
            if panel_lead <= 0:
                return False
            room = self._booking_room(ch, cut, end, queued=True, panel_lead=panel_lead)
            return self.reserve.panel_booking(self, ch, cut, room) is not None
        return (not self.listener_has_priority(ch, cut, for_fill=True)
                and self._timed_spot_due(ch, st, cut, end, key))

    def _music_exit(self, cur, ch, st, key, now, end, host):
        cue = self.music.library.get(cur["audio_file"])
        if not cue or not playing_at(cur, now) or cur["programme_key"] != key:
            return
        head = self.store.next_queued(ch.id)
        if head and not self._matches_programme(head, ch, key, now):
            return
        lead = self._panel_window(ch, st, head, host, key, now, end).wait if head and host else 0
        cut = self.music.next_handoff(cur, now)
        if cut >= cur["ends_at"]:
            return
        if not head or lead > 0:
            if cue.kind is MusicKind.OPENING:
                return
            remaining = lead - (cut - now) if head else None
            if (not self._booked_music_exit(ch, st, key, cut, end, remaining)
                    and (ch.id not in self.reserve.prepared or not self.reserve.ready_at_cut(self, ch, key, now, cut))):
                return
        if self.store.end_music_at(cur["id"], cut):
            cur["ends_at"] = cut
            if self._next_boundary is None or cut < self._next_boundary:
                self._next_boundary = cut
            self.notify_change(ch.id, "music_exit", data={"music_id": cur["id"], "ends_at": cut})

    def _queue_needs_tick(self, ch: ChannelConfig, at: float) -> bool:
        """Commit the first eligible beat at admission, before the next poll."""
        current = self.current_air(ch, at)
        if not current:
            return True
        if (current["audio_file"] in self.music.library
                and not (self.stage_active_fn and self.stage_active_fn(ch.id, at))):
            st = self.config.station
            host, _, _, end = self.effective_host(ch, at, st.tz())
            previous = current["ends_at"]
            self._music_exit(current, ch, st, current["programme_key"], at, end, host)
            if current["ends_at"] < previous:
                self._earlier_boundary.set()
                return current["ends_at"] <= at
        return False

    def _available_signal(self, ch, st, now, programme, *, preparing=False):
        cue = self.music.lookup(ch.id)
        if not cue:
            return None
        if st.limits_song_repeats:
            used = used_in_rotation(self.store, st, self.breaks, ch.id, now,
                                    reserved=self.pending_music(ch.id, now)).originals
        else:
            used = self.store.listener_originals_since(ch.id, *st.broadcast_day(now))
        # A dedicated bed can yield on the next beat. Relabelling one of
        # the station's songs as a signal cannot put it inside a discussion.
        if self.breaks and (preparing or self.store.count_open_panel_asks(ch.id)
                            or self.store.panel_pickup_pending(ch.id, programme)):
            # During speech, hold the declared recording, including its
            # pinned files. Shared credits alone do not identify a recording.
            masters = {clip.original_sha256 for clip in self.breaks.music if clip.original_sha256}
            masters.update(self.music.gap_masters())
            used = used.union(expand(self.store, st, set(), masters, match_credits=False).originals)
        if cue.sha256 in used or cue.filename in used:
            return self.music.lookup(ch.id, excluded=used)
        return cue

    def _signal_plan(self, ch, st, now, end, key, panel_lead):
        if self.config.last_error or self.breaks_error or self.breaks.suspended:
            return None
        cue = self._available_signal(ch, st, now, key, preparing=panel_lead > 0)
        if cue is None:
            return None
        limit = self._music_deadline(ch, st, now, end, cue, panel_lead)
        return (cue, limit) if limit > now else None

    def _signal(self, ch, st, now, end, key, panel_lead):
        plan = self._signal_plan(ch, st, now, end, key, panel_lead)
        if not plan:
            return None
        cue, limit = plan
        return self.music.start(cue, now=now, until=limit, programme=key, station=st.name)

    def _gap_song(self, ch, st, now, end, key):
        # A listener's fallback grant cannot put a recording on the broadcast.
        # Count only actual station announcements in the current programme.
        if (not st.auto_dj_enabled or self.config.last_error or self.breaks_error or self.breaks.suspended
                or not self.music.has_gap_songs(ch.id)):
            return None
        elapsed = self.store.announcement_seconds(ch.id, key, now)
        if (not elapsed or self.listener_has_priority(ch, now, for_fill=True)
                or self.store.count_open_panel_asks(ch.id) or self.pickup_holds_floor(ch.id, key, now)
                or (st.one_song_ahead and self.scripts.next_song_reserved(ch.id, for_fill=True))
                or (self.stage_active_fn and self.stage_active_fn(ch.id, now))):
            return None
        turn = self._host_turns.get(ch.id)
        if turn and turn.lock.locked():
            return None
        used = None
        for cue in self.music.gap_songs(ch.id, elapsed):
            # Leave the full recording room, even though a newly admitted
            # conversation or request can bring the next handoff forward.
            limit = min(self._music_deadline(ch, st, now, end, cue), st.broadcast_day(now)[1])
            if now + cue.seconds > limit:
                continue
            if used is None:
                reserved = self.pending_music(ch.id, now)
                reserved.update(self.store.pending_request_tracks(ch.id))
                used = used_in_rotation(self.store, st, self.breaks, ch.id, now, include_today=True,
                                        reserved=reserved).originals
            if cue.timing.original_sha256 in used or cue.sha256 in used:
                continue
            started = self.music.start(cue, now=now, until=limit, programme=key, station=st.name)
            if started:
                self._station_intros[ch.id] = started["id"], st.revision
            return started
        return None

    async def _tick_channel(self, ch: ChannelConfig, st: StationConfig, now: float) -> tuple[str, dict | None] | None:
        local_action: tuple[str, dict | None] | None = None
        buffer = self._buffer(ch.id)
        ended = None
        reviewing_host = self.scripts.reconcile(ch.id, now)
        self.scripts.record_approved(ch.id, now)
        tz = st.tz()
        show, slot_start, slot_end = ch.current_show(now, tz)
        stage_active = self.stage_active_fn is not None and self.stage_active_fn(ch.id, now)
        with self.store.transaction():
            if self.store.complete_expired_shifts(ch.id, now):
                self._tell_programme_ended(ch, tz, now)
        if ch.shows and 0 < slot_end - now <= st.handover_seconds:
            self._prepare_incoming(ch, now)
        active_host, shift_row, _, _ = self.effective_host(ch, now, tz)
        shift_remaining_sec = max(0, int(slot_end - now))
        shift_remaining_min = max(1, (shift_remaining_sec + 59) // 60) if shift_remaining_sec > 0 else 0

        if active_host:
            # Materialize the current scheduled assignment.
            if shift_row is None or shift_row["status"] in (
                ShiftStatus.INVITED, ShiftStatus.DECLINED, ShiftStatus.RELEASED
            ):
                try:
                    shift_row = self.store.upsert_shift(
                        channel=ch.id,
                        slot_start=slot_start,
                        slot_end=slot_end,
                        show_title=show.title if show else ch.name,
                        host=active_host,
                        status=ShiftStatus.ON_AIR,
                        roster_managed=True,
                        note="scheduled",
                        now=now,
                    )
                except ValueError as exc:
                    LOG.warning("Could not materialize shift on %s for %s: %s", ch.id, active_host, exc)
                    active_host = None
            elif shift_row["status"] == ShiftStatus.COMMITTED.value:
                try:
                    shift_row = self.store.transition_shift(shift_row["id"], ShiftStatus.ON_AIR, now=now)
                except ValueError as exc:
                    LOG.warning("Could not promote shift %s to on_air: %s", shift_row["id"], exc)
                    active_host = None

        key = self._programme_key(ch, now)
        if key and shift_row and shift_row["status"] == ShiftStatus.ON_AIR:
            pair = (shift_row["id"], key)
            if self._observed_shifts.get(ch.id) != pair:
                self.store.record_shift_programme(shift_row["id"], key, now)
                self._observed_shifts[ch.id] = pair
        if key != self._programme_keys.get(ch.id) or key is None:
            for state in (self._idle_since, self._last_idle_call, self._last_break_key, self._spot_streak):
                state.pop(ch.id, None)
            self._programme_keys.pop(ch.id, None)
            if key is not None:
                self._programme_keys[ch.id] = key

        cur = self.store.current_segment(ch.id)
        ended_song = False
        if cur is not None:
            if key and not stage_active and self.music.library:
                self._music_exit(cur, ch, st, key, now, slot_end, active_host)
            elapsed = cur["ends_at"] is not None and now >= cur["ends_at"]
            ended_song = elapsed and cur["kind"] == SegmentKind.TRACK and cur["programme_key"] == key
            missing = cur["started_at"] is None or cur["ends_at"] is None or not self._audio_ready(cur)
            if elapsed or missing or not self._matches_programme(cur, ch, key, now):
                cut = (elapsed and cur["kind"] == SegmentKind.SPOT
                       and self.store.interlude_cut_before_music(cur["id"]))
                ended = cur if elapsed and not missing and not cut else None
                buffer.at_boundary = True
                status = (SegmentStatus.FAILED if missing else
                          SegmentStatus.FINISHED if elapsed and not cut else SegmentStatus.SKIPPED)
                self.store.finish_segment(cur["id"], status, now)
                self._pre_break_sent.pop(ch.id, None)
                self.notify_change(ch.id, "segment_end")
                if ch.id == self.local.playing_channel:
                    local_action = ("stop", None)
                cur = None

        # Only a live clock sample beyond the first note proves that the song
        # aired. A later clock rollback must not erase that evidence on skip.
        intro = self._station_intros.get(ch.id)
        cue = self.music.library.get(cur["audio_file"]) if cur else None
        if (cur and self._heard_songs.get(ch.id) != cur["id"] and playing_at(cur, now)
                and (cur["kind"] == SegmentKind.TRACK or (intro and intro[0] == cur["id"])
                     or (cue and cue.kind is MusicKind.SIGNAL))
                and self.store.observe_song(cur, now)):
            self._heard_songs[ch.id] = cur["id"]

        if cur is not None and not self._reading_still_approved(cur):
            buffer.at_boundary = True
            self.store.finish_segment(cur["id"], SegmentStatus.SKIPPED, now, reading_end=ReadingEnd.WITHDRAWN)
            self.notify_change(ch.id, "segment_end")
            if ch.id == self.local.playing_channel:
                local_action = ("stop", None)
            cur = None

        # A reply script may be withdrawn after the last tick. Check the
        # surviving thread before choosing its hold, even on the first cut
        # after restart when there is no playing segment to pin a fallback to.
        missed_answer = False
        if not cur and key and self.prepare_panel:
            _, missed_answer = self._reconcile_queue(ch, key, now)
        if self.shadow is not None:
            # The same surviving queue determines the panel window and the model input.
            # Nothing new has started yet (RFC #60381 §3.5).
            self.shadow.before(self, ch, st, now, ended)
        if not cur and key and not stage_active and self.music.library:
            cur = self._opening(ch, st, show, slot_start, slot_end, now, key, active_host)
            if cur:
                buffer.clear()
                self._idle_since.pop(ch.id, None)
                self.notify_change(ch.id, "segment_start", data={"programme_music": True}
                                   if cur["audio_file"] in self.music.library else None)
                if ch.id == self.local_channel:
                    local_action = ("play", cur)
        if (not cur and ended_song and key and self.breaks and self.store.next_queued(ch.id)
                and not (self.stage_active_fn and self.stage_active_fn(ch.id, now))):
            # A timed notice may precede a host returning from music. Never
            # insert it between a host introduction and its song or panel reply.
            cur = self._start_station_break(ch, st, now, key, slot_end, timed_only=True)
            if cur and ch.id == self.local_channel:
                local_action = ("play", cur)
        if cur is None and self.store.next_queued(ch.id):
            cur, missed = self._next_air(ch, key, now, slot_end, active_host, slot_start, hold_panel=True)
            missed_answer = missed_answer or missed
            if cur is not None:
                self.notify_change(ch.id, "segment_start")
                self._queued_start(cur, active_host, slot_start, now)
                buffer.on_start(cur, idle_notice=self._idle_notice(cur))
                if ch.id == self.local_channel:
                    local_action = ("play", cur)

        if active_host and shift_row and ch.shows:
            # The opening cue carries the preceding programme's handover.
            skey = self._shift_cue("start", shift_row)
            if self._last_shift_start_key.get(ch.id) != skey:
                self._last_shift_start_key[ch.id] = skey
                handover = self.show_handover(ch, st, slot_start)
                self.store.enqueue_signal(
                    binding=self._host_binding(active_host),
                    kind=SignalKind.SHIFT_START,
                    payload={
                        "channel": ch.id,
                        "host": active_host,
                        "slot_start": slot_start,
                        "slot_end": slot_end,
                        "shift_id": shift_row["id"],
                        "show_title": show.title if show else ch.name,
                        "duration_minutes": max(1, int((slot_end - slot_start) // 60)),
                        "remaining_minutes": shift_remaining_min,
                        "previous_show_handover": handover,
                        "tools": ["radio_status", "radio_search", "radio_speak", "radio_shifts"],
                    },
                    dedup_key=skey,
                    coalesce_key=f"shift:{ch.id}:{active_host}",
                    now=now,
                )

            # The closing cue belongs to this occurrence.
            if 0 < slot_end - now <= st.handover_seconds:
                ckey = self._shift_cue("close", shift_row)
                if self._last_shift_closing_key.get(ch.id) != ckey:
                    self._last_shift_closing_key[ch.id] = ckey
                    self.store.enqueue_signal(
                        binding=self._host_binding(active_host),
                        kind=SignalKind.SHIFT_CLOSING,
                        payload={
                            "channel": ch.id,
                            "host": active_host,
                            "slot_start": slot_start,
                            "slot_end": slot_end,
                            "shift_id": shift_row["id"],
                            "show_title": show.title if show else ch.name,
                            "remaining_seconds": shift_remaining_sec,
                            "tools": ["radio_status", "radio_speak", "radio_shifts"],
                        },
                        dedup_key=ckey,
                        coalesce_key=f"shift:{ch.id}:{active_host}",
                        now=now,
                    )

        # Continuous shows keep the same programme across synthetic hourly rows.
        break_context = {"channel": ch.id, "host": active_host, "programme_key": key}
        if ch.shows and shift_row:
            break_context.update(
                slot_start=slot_start, slot_end=slot_end, shift_id=shift_row["id"],
                shift_remaining_minutes=shift_remaining_min,
            )

        def belongs_to_presenter(ask: dict) -> bool:
            if ask["host"] != active_host or (ch.shows and ask["created_at"] < slot_start):
                return False
            source = self.store.get_segment(ask["ask_segment_id"])
            return source is not None and self._belongs_to_programme(source, ch, key, now)

        expired_asks = self.store.expire_stale_panel_asks(
            ch.id, now - st.panel_ask_timeout_seconds, now=now,
        )
        expired_asks = [ask for ask in expired_asks if belongs_to_presenter(ask)]
        last_withdrawn = None
        for ask in self.store.panel_asks_for_review(ch.id):
            try:
                self._check_guest_duty(st, ch, ask, now)
            except ValueError:
                if self.store.resolve_panel_ask(
                    ask["id"], AskState.WITHDRAWN, decline_reason="programme_changed", now=now,
                ) and belongs_to_presenter(ask):
                    last_withdrawn = ask
        self.store.expire_stale_standby_offers(ch.id, now)
        # Hourly ledger rows on a continuous channel do not change the programme.
        slot_state = (active_host, key)
        prev_slot_state = self._active_slot_state.get(ch.id)
        if prev_slot_state != slot_state:
            self.store.retire_stale_panel_pickup(ch.id, key)
        if prev_slot_state is not None and prev_slot_state != slot_state:
            self.store.cancel_open_standby_offers(ch.id, reason="slot_changed", now=now)
            self._reset_host_wait(ch.id)
            buffer.spot_streak = 0
            if ch.shows:
                # An announcement rendered for the last show expires with it.
                # A continuous channel has hourly clock slots, but no show change.
                buffer.clear()
                buffer.at_boundary = True
        self._active_slot_state[ch.id] = slot_state
        on_schedule = not ch.shows or show is not None
        if cur and cur["ends_at"] is not None:
            if self._next_boundary is None or cur["ends_at"] < self._next_boundary:
                self._next_boundary = cur["ends_at"]
        if not on_schedule:
            self._reset_host_wait(ch.id)
            buffer.clear()
            buffer.at_boundary = True
            return local_action
        last_exp = expired_asks[-1] if expired_asks else last_withdrawn
        panel_just_closed = last_exp is not None
        if last_exp is not None and active_host:
            self._reset_host_wait(ch.id)
            self._host_silent_since[ch.id] = (active_host, key, now)
            self._pending_wake_at[(ch.id, active_host)] = (slot_start, now)
            self.store.enqueue_signal(
                binding=self._host_binding(active_host),
                kind=SignalKind.BREAK_DUE,
                payload={
                    **break_context,
                    "reason": "panel_timeout" if expired_asks else "panel_unavailable",
                    "panel_missed": {
                        "ask_id": last_exp["id"],
                        "guest": last_exp["guest"],
                        "guest_name": st.participant_credit(last_exp["guest"]),
                        "thread_id": last_exp["thread_id"],
                    },
                    "tools": ["radio_status", "radio_search", "radio_speak"],
                },
                dedup_key=f"panel-timeout:{ch.id}:{last_exp['id']}",
                coalesce_key=f"break:{ch.id}:{active_host}",
                now=now,
            )

        if key is None:
            return local_action

        has_queued, _ = self._reconcile_queue(ch, key, now)
        if stage_active:
            # Also cover cues restored from the station database after restart.
            self._reset_host_wait(ch.id)
            if self.store.open_standby_offers(channel=ch.id, limit=1):
                self.store.cancel_open_standby_offers(ch.id, reason="stage_active", now=now)
            buffer.clear()
            buffer.at_boundary = True
            return local_action
        # Report the timeout above, but don't count another guest's turn as host silence.
        has_open_panel = self._has_live_question(ch.id, now)
        if has_open_panel and self._panel_blocks_programming(ch.id):
            self._reset_host_wait(ch.id)
            buffer.clear()
            buffer.at_boundary = True
            if cur is None and not has_queued and ended and active_host and self.dialogue_chime:
                started = self._start_reply_chime(ch, st, ended, active_host, slot_start, slot_end, now)
                if started is not None:
                    if self._next_boundary is None or started["ends_at"] < self._next_boundary:
                        self._next_boundary = started["ends_at"]
                    self.notify_change(ch.id, "segment_start")
                    return ("play", started) if ch.id == self.local_channel else local_action
            if not self.uses_station_breaks:
                return local_action

        waiting_for_review = active_host is not None and active_host == reviewing_host
        if waiting_for_review:
            self._clear_host_deadlines(ch.id)
        stopped = self.store.stopped_at(ch.id) if cur is None else None
        stop_grace = self._stop_grace(stopped, st, now)
        started_fill = False
        notice_wait = False
        books = self._reading_books(ch, st, show, slot_start, key, now)
        # Reading in a presenter's silence breaks only for a song. A reading programme has the whole break.
        full_break = show is not None and show.format is SlotFormat.READING
        if (books and not has_queued and cur is None and not stop_grace and not has_open_panel
                and not self._timed_spot_due(ch, st, now, slot_end, key)):
            cur = (self._start_break(ch, st, now, key, slot_end, books, ended, full=full_break)
                   or self._start_reading(ch, st, now, key, slot_end, books, ended))
            turn = self._host_turns.get(ch.id)
            if (cur and cur["kind"] == SegmentKind.TRACK and turn is not None and turn.lock.locked()
                    and show is not None and show.format is not SlotFormat.READING):
                # A presenter already preparing takes the song's place when ready.
                turn.fill_id = cur["id"]
            if cur:
                buffer.clear()
                self._idle_since.pop(ch.id, None)
                started_fill = True
                self.notify_change(ch.id, "segment_start")
                if ch.id == self.local_channel:
                    local_action = ("play", cur)
        if self.uses_station_breaks and not has_queued and cur is None and not stop_grace:
            # Boot can finish the last clip before the first tick. Only the
            # actual last start can carry a declined question across that gap.
            if not missed_answer and (after := self.store.get_meta(f"missed_answer:{ch.id}")):
                last = self.store.last_aired(ch.id, now)
                missed_answer = bool(last and last["id"] == after and last["programme_key"] == key
                                     and last["status"] == SegmentStatus.FINISHED)
            cur = self._start_station_break(
                ch, st, now, key, slot_end, ended=ended, reading=bool(books) and not has_open_panel,
                missed_answer=missed_answer and not books and not has_open_panel,
            )
            if cur:
                buffer.clear()
            elif not has_open_panel:
                idle_start = self._idle_since.setdefault(ch.id, now)
                notice_wait = self._notice_on_hold(ch, st, now, slot_end)
                if not notice_wait and now - idle_start >= st.idle_spot_delay_seconds:
                    cur = buffer.station_id(st, now, until=slot_end if ch.shows else None,
                                            programme_key=key, panel_blocks=self._panel_blocks_programming)
            if cur:
                self._idle_since.pop(ch.id, None)
                started_fill = True
                self.notify_change(ch.id, "segment_start")
                if ch.id == self.local_channel:
                    local_action = ("play", cur)
        if not has_queued and not self.uses_station_breaks:
            automatic = (st.auto_dj_enabled and active_host is not None and not has_open_panel
                         and not self.pickup_holds_floor(ch.id, key, now))
            buffer.prepare(cur, st, now, automatic=automatic)
            if cur is None:
                # Only this presenter's wait contributes to missed breaks.
                # A prior STOP controls playout independently across handoffs.
                idle_start = self._idle_since.setdefault(ch.id, now)
                fill_due = (not stop_grace if stopped is not None else
                            buffer.at_boundary or now - idle_start >= st.idle_spot_delay_seconds)
                if fill_due:
                    cur = buffer.take(
                        st, now, automatic=automatic, until=slot_end if ch.shows else None,
                        panel_blocks=self._panel_blocks_programming, programme_key=key,
                    )
                    if cur:
                        started_fill = True
                        self._idle_since.pop(ch.id, None)
                        if cur["kind"] == SegmentKind.TRACK:
                            turn = self._host_turns.get(ch.id)
                            if turn is not None and turn.lock.locked():
                                turn.fill_id = cur["id"]
                        self.notify_change(ch.id, "segment_start")
                        buffer.prepare(cur, st, now, automatic=automatic)
                        if ch.id == self.local_channel:
                            local_action = ("play", cur)

        if started_fill and (self._next_boundary is None or cur["ends_at"] < self._next_boundary):
            self._next_boundary = cur["ends_at"]
        if not books and ch.id in self._reading_songs:
            self._drop_song(ch.id)
        reading_before = self._reading_upcoming.get(ch.id)
        break_before = self._break_upcoming.get(ch.id)
        # The boundary after this segment belongs to the chapter break: no piece or clip is hinted for it.
        break_next = bool(books and not has_queued and not has_open_panel and cur is not None
                          and playing_at(cur, now)
                          and self._prepare_break(ch, st, cur, now, key, slot_end, books, full=full_break))
        if not break_next:
            self._break_upcoming.pop(ch.id, None)
        planned_reading = bool(books and not break_next and not has_queued and not has_open_panel and cur is not None
                               and playing_at(cur, now) and self._prepare_reading(ch, st, cur, now, key, slot_end, books))
        if not planned_reading:
            self._reading_upcoming.pop(ch.id, None)
        reading_after = self._reading_upcoming.get(ch.id)
        break_after = self._break_upcoming.get(ch.id)
        if ((reading_before and reading_before.segment_id) != (reading_after and reading_after.segment_id)
                or (break_before and break_before.segment_id) != (break_after and break_after.segment_id)):
            self.notify_change(ch.id, "station_buffer")
        if self.breaks:
            before = self.breaks.upcoming.get(ch.id)
            if (not has_queued and not has_open_panel and playing_at(cur, now) and not planned_reading
                    and not break_next):
                self._prepare_station_break(ch, st, cur, now, key, slot_end, reading=bool(books))
            else:
                self.breaks.upcoming.pop(ch.id, None)
            after = self.breaks.upcoming.get(ch.id)
            if (before and before.segment_id) != (after and after.segment_id):
                self.notify_change(ch.id, "station_buffer")
        if stop_grace or waiting_for_review:
            return local_action
        if self._covered_handover(ch, shift_row, cur, now):
            if started_fill or ch.id in self._host_silent_since:
                self._reset_host_wait(ch.id)
                self.store.cancel_open_standby_offers(ch.id, reason="closing_covered", now=now)
            return local_action
        # The presenter is already speaking. A preparation cue must not
        # start a missed-break timer, count as a reply or summon relief.
        if (cur and cur["kind"] == SegmentKind.VOICE and active_host
                and not (has_queued or has_open_panel or panel_just_closed)):
            bkey = f"prepare-voice:{ch.id}:{key}:{cur['id']}"
            if (self._last_break_key.get(ch.id) != bkey
                    and self._solo_followup_due(ch, active_host, shift_row, cur, now, slot_end)):
                self.store.prepare_during_voice(
                    binding=self._host_binding(active_host), key=bkey, now=now,
                    payload={**break_context, "reason": "prepare_script", "voice_segment_id": cur["id"],
                             "tools": ["radio_status", "radio_speak"]},
                )
                self._last_break_key[ch.id] = bkey

        # Keep the same delivery ID from the first tick through the song.
        lead = self.adaptive_pre_break_seconds(active_host, st)

        # The reading song covers the presenter's absence like a station clip: no song cue.
        if (cur is not None and cur["kind"] == SegmentKind.TRACK and cur["ends_at"] is not None
                and (not ch.shows or cur["ends_at"] < slot_end)
                and not has_open_panel and not panel_just_closed and active_host and shift_row
                and not self._is_reading_song(cur)):
            remaining = cur["ends_at"] - now
            covered = self.next_break(ch, now) if has_queued and remaining > 0 else None
            if covered and covered["script_ready"]:
                self._cue_recorded_answer(ch, break_context, cur, covered, now)
            elif remaining > 0:
                # Start writing while the song plays. The existing pre-break
                # boundary is a single reminder only when the script is still missing.
                reason = "pre_break" if remaining <= lead else "prepare_script"
                bkey = f"{reason}:{ch.id}:{key}:{cur['id']}"
                if self._last_break_key.get(ch.id) != bkey:
                    self._last_break_key[ch.id] = bkey
                    if reason == "pre_break":
                        self._pre_break_sent[ch.id] = (cur["id"], now)
                    if reason == "pre_break" or cur["is_fill"]:
                        self._pending_wake_at.setdefault((ch.id, active_host), (slot_start, now))
                        self._host_silent_since.setdefault(ch.id, (active_host, key, now))
                        if not cur["is_fill"] and ch.id not in self._saved_mic_waits:
                            self._remember_mic_wait(ch.id, cur["id"])
                            if show and st.standby_failover_seconds:
                                since = self._host_silent_since[ch.id][2]
                                self.store.set_meta(f"fill_roster:{ch.id}", self._fill_roster(ch.id, since))
                    cue = self._track_cue(ch, active_host, now, cur["ends_at"]) if not has_queued else {}
                    if not has_queued and self.story_due(ch, active_host, now):
                        cue["prepare_story"] = True
                    self.store.enqueue_signal(
                        binding=self._host_binding(active_host),
                        kind=SignalKind.BREAK_DUE,
                        payload={
                            **break_context,
                            "reason": reason,
                            "track_segment_id": cur["id"],
                            "remaining_seconds": int(remaining),
                            "adaptive_lead_seconds": int(round(lead)),
                            **cue,
                            "tools": self.track_cue_tools(cue),
                        },
                        dedup_key=self.scripts.host_call_key(ch.id, active_host, bkey),
                        coalesce_key=f"break:{ch.id}:{active_host}",
                        now=now,
                    )
                elif st.break_reminder_seconds > 0 and remaining > 5.0:
                    sent_info = self._pre_break_sent.get(ch.id)
                    rkey = f"reminder:{ch.id}:{cur['id']}"
                    if (sent_info is not None and sent_info[0] == cur["id"]
                            and (now - sent_info[1]) >= st.break_reminder_seconds
                            and self._reminder_sent_key.get(ch.id) != rkey):
                        self._reminder_sent_key[ch.id] = rkey
                        self.store.enqueue_signal(
                            binding=self._host_binding(active_host),
                            kind=SignalKind.BREAK_REMINDER,
                            payload={
                                **break_context,
                                "track_segment_id": cur["id"],
                                "reason": "pre_break_reminder",
                                "remaining_seconds": int(remaining),
                                "elapsed_since_wake_seconds": int(now - sent_info[1]),
                                "tools": ["radio_status", "radio_search", "radio_speak"],
                            },
                            dedup_key=self.scripts.host_call_key(ch.id, active_host, rkey),
                            coalesce_key=f"break:{ch.id}:{active_host}",
                            now=now,
                        )

        # A request can arrive midway through a long closing song. Its
        # listener wake starts a fresh wait without a second idle reminder.
        if (ch.shows and active_host and slot_end - now <= st.handover_seconds
                and not (started_fill or has_queued or has_open_panel)
                and ch.id not in self._host_silent_since and cur and self._idle_notice(cur)
                and self.listener_has_priority(ch, now)):
            self._host_silent_since[ch.id] = (active_host, key, now)
        # A review receipt can arrive while the station clip is still playing,
        # including across a worker restart. Keep its on-air identity.
        # An ongoing Auto DJ track with a shift uses its normal track cue above.
        in_fill = (cur is not None and cur["is_fill"]
                   and (cur["kind"] == SegmentKind.SPOT or not shift_row or self._is_reading_song(cur)))
        previous_call = self._last_idle_call.get(ch.id)
        restored = False
        can_resume = ch.id not in self._host_silent_since or ch.id in self._saved_mic_waits
        if ((in_fill or notice_wait) and active_host and not previous_call and can_resume
                and not has_queued and not has_open_panel and not panel_just_closed):
            saved = self._current_fill_call(ch.id, active_host, key)
            if saved:
                clip, original, sent = saved
                previous_call = _IdleCall(
                    IdleCallReason.STATION_FILL,
                    f"{IdleCallReason.STATION_FILL}:{ch.id}:{active_host}:{key}:{clip}",
                    original,
                )
                self._last_idle_call[ch.id] = previous_call
                self._host_silent_since[ch.id] = (active_host, key, sent)
                self._pending_wake_at[(ch.id, active_host)] = (slot_start, sent)
                restored = True
        # Revisit delivery on a clip boundary, without resetting standby or
        # treating a Patchbay receipt as the presenter's return to the mic.
        call = None
        # A pause in the same station break keeps the presenter's original
        # receipt, reminder budget and standby clock, including across restarts.
        previous_fill = (self.store.uncovered_fill_call(previous_call.signal_id, ch.id, active_host, key)
                         if notice_wait and previous_call and active_host else None)
        # A song's advance cue expires at the cut. Its first uncovered
        # break may come after a booked spot or a newsroom colleague.
        # An existing station call keeps its original receipt through both.
        new_break = in_fill and not previous_call and ch.id in self._saved_mic_waits
        # An idle cue cannot carry a station-fill reminder. Once it has
        # settled, give the reading a call of its own, preserving the wait.
        if (in_fill and started_fill and previous_call and previous_call.reason is IdleCallReason.IDLE
                and self.store.reading_play(cur["id"]) and not self.store.signal_pending(previous_call.signal_id)):
            new_break = True
        if active_host and previous_fill and previous_fill["terminal_error"] != "superseded":
            idle_start = self._idle_since[ch.id]
            if now - idle_start >= st.idle_spot_delay_seconds and self._notice_miss.get(ch.id) != idle_start:
                self.store.record_shift_miss(ch.id, slot_start, now, after_notice=True)
                self._notice_miss[ch.id] = idle_start
            reminder_key = f"fill-reminder:{previous_call.signal_id}"
            if self._reminder_sent_key.get(ch.id) != reminder_key:
                call = self.store.reconcile_fill_call(
                    previous_call.signal_id, ch.id, active_host, key, now=now, reminder_seconds=st.break_reminder_seconds,
                )
        elif active_host and (cur is None or new_break or (in_fill and ch.id not in self._host_silent_since)):
            call = SignalKind.BREAK_DUE, self._host_binding(active_host)
        elif in_fill and (started_fill or restored) and previous_call and active_host:
            call = self.store.reconcile_fill_call(
                previous_call.signal_id, ch.id, active_host, key, now=cur["started_at"],
                reminder_seconds=st.break_reminder_seconds,
            )
        if call and not has_queued:
            call_kind, binding = call
            idle_start = self._idle_since.get(ch.id, now)
            if active_host and not has_open_panel and not panel_just_closed:
                reminder = call_kind == SignalKind.BREAK_REMINDER
                clip = cur["id"] if in_fill else None
                if notice_wait and reminder:
                    clip = previous_fill["segment_id"]
                reason = IdleCallReason.STATION_FILL if clip else IdleCallReason.IDLE
                episode = clip or int(now // 60)
                ikey = f"{reason}:{ch.id}:{active_host}:{key}:{episode}"
                if reminder or restored or not previous_call or previous_call.key != ikey:
                    self._pending_wake_at.setdefault((ch.id, active_host), (slot_start, now))
                    _, _, called_at = self._host_silent_since.setdefault(ch.id, (active_host, key, now))
                    if not clip and now - max(idle_start, called_at) >= st.idle_spot_delay_seconds:
                        self.store.record_shift_miss(ch.id, slot_start, now)
                    payload = {
                        **break_context,
                        "reason": reason.value,
                        **({"segment_id": clip, "waiting_since": called_at} if clip else {}),
                        **({"fill_call_id": previous_call.signal_id} if reminder else {}),
                        "tools": ["radio_status", "radio_search", "radio_speak"],
                    }
                    signal_id = self.store.enqueue_signal(
                        binding=binding, kind=call_kind, payload=payload,
                        dedup_key=(f"fill-reminder:{previous_call.signal_id}" if reminder
                                   else self.scripts.host_call_key(ch.id, active_host, ikey)),
                        coalesce_key=None if clip else f"idle:{ch.id}:{active_host}",
                        now=now,
                    )
                    if not reminder:
                        self._last_idle_call[ch.id] = _IdleCall(reason, ikey, signal_id)
                        if clip and show and st.standby_failover_seconds and called_at == now:
                            # A roster slot can be recorded by a late tick or
                            # after restart. Remember which timetable preceded it.
                            self.store.set_meta(f"fill_roster:{ch.id}", self._fill_roster(ch.id, called_at))
                    elif notice_wait:
                        self._reminder_sent_key[ch.id] = reminder_key
                    elif cur is not None and self._standby_result_ready(
                            ch.id, active_host, key, signal_id, called_at, cur["started_at"]):
                        self.store.enqueue_signal(
                            binding=binding, kind=call_kind,
                            payload={**payload, "standby_unfilled": True, "reminder_id": signal_id},
                            dedup_key=f"standby-unfilled:{previous_call.signal_id}", now=now,
                        )

        # Standby 1-song relief failover when primary host stays silent past standby_failover_seconds
        silent_info = self._host_silent_since.get(ch.id)
        if (active_host and not has_queued and not has_open_panel and st.standby_failover_seconds > 0
                and silent_info is not None and silent_info[:2] == slot_state
                and now - silent_info[2] >= st.standby_failover_seconds):
            dead_air_due = cur is None or cur["kind"] == SegmentKind.SPOT
            auto_dj_due = (
                cur is not None
                and cur["kind"] == SegmentKind.TRACK
                and cur["is_fill"]
                and cur["ends_at"] is not None
                and 0 < (cur["ends_at"] - now) <= lead
            )
            if ((dead_air_due or auto_dj_due) and self._relief_fits(ch, cur, now, slot_end)
                    and not self.store.open_standby_offers(channel=ch.id, active_at=now, limit=1)):
                cooldown_since = max(silent_info[2], now - 600.0)
                excluded = (
                    {active_host}
                    | self.store.open_standby_relief_hosts(now=now)
                    | self.store.recent_standby_relief_hosts(ch.id, cooldown_since)
                )
                candidates = st.standby_candidates(
                    ch.id, now, exclude=excluded, busy=self._unavailable_for_relief(st, now, ch.id),
                )
                if candidates:
                    relief = candidates[0]
                    offer = self.store.create_standby_offer(
                        channel=ch.id,
                        slot_start=slot_start,
                        primary_host=active_host,
                        relief_host=relief,
                        programme_key=key,
                        expires_at=min(slot_end, now + st.standby_offer_timeout_seconds)
                        if ch.shows else now + st.standby_offer_timeout_seconds,
                        now=now,
                    )
                    self.store.enqueue_signal(
                        binding=self._relief_binding(relief, st),
                        kind=SignalKind.STANDBY_OFFER,
                        payload={
                            "offer_id": offer["id"],
                            "channel": ch.id,
                            "primary_host": active_host,
                            "primary_host_name": st.participant_credit(active_host),
                            "relief_host": relief,
                            "show_title": show.title if show else ch.name,
                            "scope": "one_break_relief_only",
                            "expires_at": offer["expires_at"],
                            "tools": ["radio_inbox", "radio_standby_reply", "radio_search"],
                        },
                        dedup_key=f"standby:{offer['id']}",
                        coalesce_key=f"standby:{ch.id}:{relief}",
                        now=now,
                    )
        return local_action

    def report_ready(self, channel: str, reason: str) -> None:
        # Reconsider the hint on the next tick. Keep the old plan so an
        # unchanged ad or other winner retains its encrypted buffer and ID.
        self._updated_reports.add(channel)
        self.notify_change(channel, reason)

    def _report_current(self, channel: str, plan: PreparedBreak) -> bool:
        # Desk editions are not part of the static reel. Reading the hint
        # must not request more reporting or synthesize another edition.
        if plan.clip.rotation.kind == "weather":
            return self.weather.fill(self.store, channel, plan.boundary, None, use=ReportUse.HINT) == plan.clip
        if plan.clip.rotation.kind == "reserve":
            return self.reserve.hint(self, channel, plan.boundary) == plan.clip
        return self.traffic.fill(self.store, channel, plan.boundary, None, use=ReportUse.HINT) == plan.clip

    # ---- Readings (RFC #59600) ----

    @property
    def readings(self) -> Readings | None:
        return self._readings

    @readings.setter
    def readings(self, value: Readings | None) -> None:
        # Chapter starts can change without changing a book's body or the
        # segment on air. The next tick hints again from the new chapters.
        if value != self._readings:
            self._break_upcoming.clear()
            self._reading_upcoming.clear()
        self._readings = value

    def _reading_books(self, ch: ChannelConfig, st: StationConfig, show: ShowSlot | None, slot_start: int,
                       key: str, now: float) -> tuple[Book, ...]:
        """The books the station reads now. None leaves the slot to station clips.

        A reading programme reads throughout. A presenter's programme reads once
        nobody but the station has aired anything for `reading_after_silence_seconds`,
        counted from the slot's start, and not while a listener's request waits.
        """
        if show is None or self.readings is None:
            return ()
        if show.format is SlotFormat.READING:
            return self.readings.books
        last = self.store.last_presenter_output(ch.id, slot_start)
        quiet_since = slot_start if last is None else last
        if (now - quiet_since < st.reading_after_silence_seconds or self.listener_has_priority(ch, now)
                or self.pickup_holds_floor(ch.id, key, now)):
            return ()
        return self.readings.books

    def _is_reading_song(self, segment: dict) -> bool:
        """A chapter's song: station music standing in for the programme."""
        return (segment["kind"] == SegmentKind.TRACK
                and segment["id"] == self.store.get_meta(f"reading_song_segment:{segment['channel']}"))

    def _reading_song_on_air(self, channel: str) -> str | None:
        """A reading song playing in a presenter's slot. The presenter coming back cuts it."""
        current = self.store.current_segment(channel)
        if current is None or not self._is_reading_song(current):
            return None
        st = self.config.station
        show, _, _ = st.channel(channel).current_show(float(self.clock()), st.tz())
        if show is None or show.format is SlotFormat.READING:
            return None
        return current["id"]

    def _reading_still_approved(self, segment: dict) -> bool:
        """A book taken off the approved list, or a list that is gone, stops mid-piece."""
        play = self.store.reading_play(segment["id"])
        if play is None:
            return True
        if self.readings is None:
            return False
        return any(b.id == play.book_id and any(r.sha256 == play.sha256 for r in b.recordings())
                   for b in self.readings.books)

    def _timed_spot_due(self, ch: ChannelConfig, st: StationConfig, at: float, slot_end: int, key: str) -> bool:
        """Hourly ads and campaigns air before a reading at their minute."""
        reel = self.breaks
        return bool(reel and not reel.suspended and self._select_station_break(
            reel, ch, st, at, slot_end, None, programme=key, pending_request=False, timed_only=True))

    def _unit_fits(self, ch: ChannelConfig, st: StationConfig, start: float, seconds: float,
                   slot_end: int, key: str) -> bool:
        """A reading unit ends before the slot and before any hourly spot that would air on its way.

        Each candidate minute is asked the same question the boundary asks then,
        so a clip still resting from its last airing does not hold the reading back.
        """
        end = start + seconds
        return end <= slot_end and self._next_timed_spot(ch, st, start, end, slot_end, key) is None

    def _next_timed_spot(self, ch: ChannelConfig, st: StationConfig, start: float, end: float,
                         slot_end: int, key: str) -> float | None:
        """The first minute between `start` and `end` at which an hourly spot would air."""
        reel = self.breaks
        at: float | None = start
        while (reel is not None and (at := reel.next_timed_at(ch.id, at, st.tz(), st.timed_window_seconds)) is not None
               and at < end):
            if self._timed_spot_due(ch, st, at, slot_end, key):
                return at
        return None

    def _reading_ready(self, cue: ReadingCue) -> bool:
        """Every recording of the unit has a playback copy: its prefaces and the body they open."""
        if all(voice_stamp(self.store.audio_dir, piece.filename) is not None for piece in cue.unit):
            return True
        if not self.readings_stale:
            LOG.warning("Reading %s has no playback copy. Checking the list again.", cue.book.id)
            self.readings_stale = True
        return False

    def _reading_cue(self, ch: ChannelConfig, books: tuple[Book, ...], key: str, now: float, *,
                     playing: dict | None = None) -> ReadingCue | None:
        """The next recording. With `playing`, as if that segment finishes in full."""
        bodies = self.store.recent_reading_bodies(ch.id)
        last = playing or self.store.last_aired(ch.id, now)
        previous = self.store.reading_play(last["id"]) if last and last["programme_key"] == key else None
        if playing is not None:
            bodies = tuple(replace(b, end=ReadingEnd.FINISHED) if b.segment_id == playing["id"] else b
                           for b in bodies)
        return next_cue(books, bodies, previous)

    def _start_reading(self, ch: ChannelConfig, st: StationConfig, now: float, key: str, slot_end: int,
                       books: tuple[Book, ...], ended: dict | None) -> dict | None:
        plan = self._reading_upcoming.pop(ch.id, None)
        cue = self._reading_cue(ch, books, key, now)
        # A unit that cannot finish before the cut or the next ad does not start.
        if (cue is None or not self._unit_fits(ch, st, now, cue.unit_seconds, slot_end, key)
                or not self._reading_ready(cue)):
            return None
        # Keep the hinted ID only for the same cue at the same boundary.
        reuse = (plan.segment_id if plan is not None and ended is not None and plan.after == ended["id"]
                 and plan.boundary == ended["ends_at"] and plan.programme == key and plan.cue == cue else None)
        with self.store.transaction():
            if self.store.current_segment(ch.id) or self.store.next_queued(ch.id):
                return None
            seg = self.store.enqueue_segment(
                channel=ch.id, kind=SegmentKind.SPOT, programme_key=key,
                seg_id=reuse,
                duration=cue.piece.seconds, speaker="station", speaker_name=st.name,
                text=cue.piece.text, title=f"{cue.book.title} — {cue.book.author}",
                audio_file=cue.piece.filename, now=now,
            )
            started = self.store.start_segment(seg["id"], now, until=slot_end if ch.shows else None,
                                               fill=FillSource.STATION)
            if started is None:
                self.store.finish_segment(seg["id"], SegmentStatus.CANCELLED, now)
                return None
            self.store.record_reading_play(started, cue)
        return started
