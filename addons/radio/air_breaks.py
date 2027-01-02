"""Reading preparation and station-break selection/start methods for AirEngine."""

from __future__ import annotations

import asyncio
import logging
import math
import re
import secrets
import sqlite3
import subprocess
from dataclasses import replace
from typing import assert_never

import panel_fill
from clock_decider import SongEnding, SongQuestion
from chapter_break import (
    BreakPart,
    BreakStep,
    ChapterAd,
    ChapterBreak,
    ChapterSignal,
    PreparedStep,
    open_break,
    signal_seconds,
)
from models import (
    SONG_LEAST_SECONDS,
    AskState,
    ChannelConfig,
    FillSource,
    PlayPurpose,
    ReportUse,
    SegmentKind,
    SegmentStatus,
    StationConfig,
    speech_label,
    spoken,
)
from programme_music import Signal
from reading_clock import (
    READING_SONG_LOOKBACK_SECONDS,
    PreparedReading,
    ReadingEnd,
    SongAnnounced,
    SongMissing,
    SongPick,
    SongPlan,
    SongReady,
    body_read,
    chapter_end,
    plan_origin,
    song_credits,
)
from readings import Book
from song_rotation import expand, original_history
from station_breaks import (
    Booking,
    PreparedBreak,
    StationBreaks,
    StationClip,
    StationRoom,
    StationService,
    StationTiming,
    TimedOpening,
)
from voice import voice_stamp

LOG = logging.getLogger("radio.air")


class AirBreaksMixin(StationTiming):
    def _prepare_reading(self, ch: ChannelConfig, st: StationConfig, current: dict, now: float, key: str,
                         slot_end: int, books: tuple[Book, ...]) -> bool:
        """Choose the next recording off-queue for receivers to buffer. True when one is planned."""
        boundary = current["ends_at"]
        if (boundary - now > st.voice_lookahead_seconds or boundary >= slot_end or self.store.next_queued(ch.id)
                or self._timed_spot_due(ch, st, boundary, slot_end, key)):
            return False
        cue = self._reading_cue(ch, books, key, now, playing=current)
        if (cue is None or not self._unit_fits(ch, st, boundary, cue.unit_seconds, slot_end, key)
                or not self._reading_ready(cue)):
            return False
        plan = self._reading_upcoming.get(ch.id)
        if not (plan and (plan.after, plan.boundary, plan.programme, plan.cue) == (current["id"], boundary, key, cue)):
            self._reading_upcoming[ch.id] = PreparedReading(current["id"], boundary, key, cue)
        return True

    # ---- Between chapters (RFC #60115 §3) ----

    def _drop_song(self, channel: str) -> None:
        self._reading_songs.pop(channel, None)
        self._break_upcoming.pop(channel, None)
        task = self._song_tasks.pop(channel, None)
        if task is not None and not task.done():
            task.cancel()

    def _announced_song(self, channel: str) -> tuple[str, str, str] | None:
        """The last song introduction that started here: (its segment, the chapter's last piece, the song)."""
        parts = (self.store.get_meta(f"reading_song:{channel}") or "").split(":", 2)
        return (parts[0], parts[1], parts[2]) if len(parts) == 3 else None

    def _chapter_break(self, ch: ChannelConfig, key: str, books: tuple[Book, ...],
                       playing: dict | None = None) -> ChapterBreak | None:
        """The break now open on this channel. With `playing`, as if that segment finishes in full."""
        bodies = self.store.recent_reading_bodies(ch.id)
        if playing is not None:
            bodies = tuple(replace(b, end=ReadingEnd.FINISHED) if b.segment_id == playing["id"] else b
                           for b in bodies)
        last = chapter_end(books, bodies, self.store.latest_reading_play(ch.id))
        piece = self.store.get_segment(last.segment_id) if last else None
        if last is None or piece is None or piece["programme_key"] != key or piece["ends_at"] is None:
            return None
        announced = self._announced_song(ch.id)
        if announced is not None and announced[1] == last.segment_id:
            return None
        return open_break(last.segment_id, piece["ends_at"], self.store.aired_after(ch.id, last.segment_id))

    def _break_step(self, ch: ChannelConfig, st: StationConfig, at: float, key: str, slot_end: int,
                    books: tuple[Book, ...], *, full: bool, playing: dict | None = None) -> BreakStep | None:
        """What the break airs at `at`. None returns to the book, or to the station's notices if it does not fit.

        The boundary and the receivers' hint ask here alike.
        """
        current = self._chapter_break(ch, key, books, playing)
        if current is None:
            return None
        plan = self._reading_songs.get(ch.id)
        song = (plan if isinstance(plan, SongReady) and plan_origin(plan) == (key, current.after)
                and plan.ready_at <= current.song_deadline else None)
        if full and current.part is BreakPart.AD:
            ad = self._chapter_ad(ch, st, at, key, slot_end, books, song, playing)
            if ad is not None:
                return ad
        return self._song_step(ch, st, at, key, slot_end, song, signal=full and current.part is not BreakPart.SONG)

    def _song_step(self, ch: ChannelConfig, st: StationConfig, at: float, key: str, slot_end: int,
                   song: SongReady | None, *, signal: bool) -> ChapterSignal | SongReady | None:
        """The signal opens a song that fits after it. Without room for the signal the song may still fit alone."""
        if song is None:
            return None
        cue = self.music.lookup(ch.id) if signal else None
        if cue is not None and isinstance(cue.timing, Signal):
            seconds = signal_seconds(cue, cue.timing.beat)
            if (self._unit_fits(ch, st, at, seconds + song.seconds, slot_end, key)
                    and self._song_intro_fits(ch, st, at + seconds, slot_end, song)):
                return ChapterSignal(cue, seconds)
        return song if self._song_intro_fits(ch, st, at, slot_end, song) else None

    def _chapter_ad(self, ch: ChannelConfig, st: StationConfig, at: float, key: str, slot_end: int,
                    books: tuple[Book, ...], song: SongReady | None, playing: dict | None) -> ChapterAd | None:
        """An ad, unless nothing would follow it before an hourly ad: that one is then this break's ad."""
        reel = self.breaks
        clip = reel.chapter_ad(
            ch.id, at, st.tz(), order=self.store.ad_order,
            fits=lambda c: self._unit_fits(ch, st, at, c.duration, slot_end, key),
        ) if reel else None
        if clip is None:
            return None
        end = at + clip.duration
        if self._timed_spot_due(ch, st, end, slot_end, key):
            return None
        cue = self._reading_cue(ch, books, key, at, playing=playing)
        follows = (self._song_step(ch, st, end, key, slot_end, song, signal=True) is not None
                   or (cue is not None and self._unit_fits(ch, st, end, cue.unit_seconds, slot_end, key)))
        # With no hourly spot ahead either, the ad may be the programme's last word.
        if follows or self._next_timed_spot(ch, st, end, slot_end, slot_end, key) is None:
            return ChapterAd(clip)
        return None

    def _song_intro_fits(self, ch: ChannelConfig, st: StationConfig, at: float, slot_end: int,
                         plan: SongReady) -> bool:
        """Use the same admission for a buffer hint and for the actual start after a delay or ad."""
        pick = plan.pick
        track = self.store.get_track(pick.track_id)
        if (track is None or track["seconds"] <= 0 or pick.track_id in st.unavailable_youtube_embeds
                or song_credits(track) != (pick.title, pick.words)
                or voice_stamp(self.store.audio_dir, plan.audio_file) is None
                or not self._unit_fits(ch, st, at, plan.seconds + float(track["seconds"]), slot_end, pick.programme)
                or pick.track_id in self.scripts.reserved_tracks(ch.id, at)):
            return False
        # Selection already checked the original boundary. Read the week again only for a later start.
        return at <= pick.boundary or any(
            song["id"] == pick.track_id
            for song in self.store.hosted_tracks(ch.id, at - READING_SONG_LOOKBACK_SECONDS, at)
        )

    def _start_break(self, ch: ChannelConfig, st: StationConfig, now: float, key: str, slot_end: int,
                     books: tuple[Book, ...], ended: dict | None, *, full: bool) -> dict | None:
        """The break's next recording; after a finished introduction, its song."""
        hint = self._break_upcoming.pop(ch.id, None)
        plan = self._reading_songs.get(ch.id)
        if plan is not None and plan_origin(plan)[0] != key:
            self._drop_song(ch.id)
            plan = None
        if isinstance(plan, SongAnnounced):
            self._drop_song(ch.id)
            return self._start_announced_song(ch, st, now, key, slot_end, plan)
        step = self._break_step(ch, st, now, key, slot_end, books, full=full)
        # Keep the hinted ID only for the same step at the same boundary.
        reuse = (hint.segment_id if hint is not None and ended is not None and hint.step == step
                 and (hint.after, hint.boundary, hint.programme) == (ended["id"], ended["ends_at"], key) else None)
        match step:
            case None:
                return None
            case ChapterAd(clip):
                return self._start_chapter_ad(ch, st, now, key, slot_end, clip, reuse)
            case ChapterSignal(cue, seconds):
                return self.music.start(cue, now=now, until=now + seconds, programme=key, station=st.name,
                                        segment_id=reuse, purpose=PlayPurpose.READING_BREAK)
            case SongReady():
                started = self._start_song_intro(ch, st, now, key, slot_end, step)
                if started is not None:
                    self._drop_song(ch.id)
                    self._reading_songs[ch.id] = SongAnnounced(step.pick, started["id"])
                return started
            case _:
                assert_never(step)

    def _start_announced_song(self, ch: ChannelConfig, st: StationConfig, now: float, key: str, slot_end: int,
                              plan: SongAnnounced) -> dict | None:
        """The song its finished introduction named, or None. Nothing else stands in for it."""
        # A new exclusion withdraws an automatic choice, including after an
        # announcement. Do not substitute a recording the audience did not hear named.
        if plan.pick.track_id in st.unavailable_youtube_embeds:
            return None
        last = self.store.last_aired(ch.id, now)
        # Later reservations cannot take back an announced song. A changed
        # repeat rule can still exclude a recording that actually aired.
        track = self.store.get_track(plan.pick.track_id)
        if (track is None or track["seconds"] <= 0
                or self.scripts.played_recently(ch.id, plan.pick.track_id, now)
                or song_credits(track) != (plan.pick.title, plan.pick.words)):
            return None
        # Catalogue times are whole seconds. Keep the promised song through a
        # fractional tick at the hard cut, but never move a scheduled ad.
        remaining = slot_end - now
        if (last is None or last["id"] != plan.segment_id or last["status"] != SegmentStatus.FINISHED
                or track["seconds"] > math.ceil(remaining)
                or not self._unit_fits(ch, st, now, min(float(track["seconds"]), remaining), slot_end, key)):
            return None
        return self._start_song(ch, st, now, key, slot_end, track, plan.segment_id)

    def _start_chapter_ad(self, ch: ChannelConfig, st: StationConfig, now: float, key: str, slot_end: int,
                          clip: StationClip, segment_id: str | None) -> dict | None:
        with self.store.transaction():
            if self.store.current_segment(ch.id) or self.store.next_queued(ch.id):
                return None
            seg = self.store.enqueue_segment(
                channel=ch.id, kind=SegmentKind.SPOT, programme_key=key, seg_id=segment_id,
                duration=clip.duration, speaker="station", speaker_name=st.name,
                text=clip.notice, title=clip.title, audio_file=clip.filename, now=now,
            )
            started = self.store.start_segment(seg["id"], now, until=slot_end if ch.shows else None,
                                               fill=FillSource.STATION)
            if started is None:
                self.store.finish_segment(seg["id"], SegmentStatus.CANCELLED, now)
                return None
            # No slot: it neither takes an hourly minute nor starts an hourly ad's rest.
            self.store.record_station_play(started, clip.rotation.kind, None, clip.rotation.end)
            self.store.set_meta("station_reel_required", "yes")
        return started

    def _resume_reading_song(self, intro: dict) -> None:
        """Only a still-playing introduction may carry a song through a restart."""
        channel = intro["channel"]
        announced = self._announced_song(channel)
        if announced is None or announced[0] != intro["id"]:
            return
        _, after, track_id = announced
        body = self.store.get_segment(after)
        bodies = self.store.recent_reading_bodies(channel)
        track = self.store.get_track(track_id)
        if (not body or body["channel"] != channel or body["programme_key"] != intro["programme_key"]
                or body["ends_at"] is None or not bodies or bodies[0].segment_id != after
                or not body_read(bodies[0], bodies[1] if len(bodies) > 1 else None)
                or not track or song_credits(track) != (intro["title"], intro["text"])):
            return
        pick = SongPick(intro["programme_key"], after, body["ends_at"], track_id, intro["title"],
                        float(track["seconds"]), intro["text"])
        self._reading_songs[channel] = SongAnnounced(pick, intro["id"])

    def _start_song_intro(self, ch: ChannelConfig, st: StationConfig, now: float, key: str, slot_end: int,
                          plan: SongReady) -> dict | None:
        with self.store.transaction():
            if self.store.current_segment(ch.id) or self.store.next_queued(ch.id):
                return None
            seg = self.store.enqueue_segment(
                channel=ch.id, kind=SegmentKind.SPOT, programme_key=key, seg_id=plan.segment_id,
                duration=plan.seconds, speaker="station", speaker_name=st.name,
                text=plan.pick.words, title=plan.pick.title, audio_file=plan.audio_file, now=now,
            )
            started = self.store.start_segment(seg["id"], now, until=slot_end if ch.shows else None,
                                               fill=FillSource.STATION)
            if started is None:
                self.store.finish_segment(seg["id"], SegmentStatus.CANCELLED, now)
            else:
                # Both segment IDs are hex. Preserve the whole recording ID, including URI colons.
                self.store.set_meta(f"reading_song:{ch.id}", f"{started['id']}:{plan.pick.after}:{plan.pick.track_id}")
        return started

    def _start_song(self, ch: ChannelConfig, st: StationConfig, now: float, key: str, slot_end: int,
                    track: dict, intro_id: str) -> dict | None:
        with self.store.transaction():
            if self.store.current_segment(ch.id) or self.store.next_queued(ch.id):
                return None
            seg = self.store.enqueue_segment(
                channel=ch.id, kind=SegmentKind.TRACK, programme_key=key, duration=float(track["seconds"]),
                speaker="station", speaker_name=st.name, title=f"{track['artist']} - {track['title']}",
                track_id=track["id"], now=now,
            )
            started = self.store.start_segment(seg["id"], now, until=slot_end if ch.shows else None,
                                               fill=FillSource.STANDBY)
            if started is None:
                self.store.finish_segment(seg["id"], SegmentStatus.CANCELLED, now)
            else:
                self.store.attach_intro(started["id"], intro_id)
                self.store.set_meta(f"reading_song_segment:{ch.id}", started["id"])
        return started

    def _prepare_break(self, ch: ChannelConfig, st: StationConfig, current: dict, now: float, key: str,
                       slot_end: int, books: tuple[Book, ...], *, full: bool) -> bool:
        """Choose the break's song while the chapter's last piece airs, and the next recording for receivers.

        True when the boundary after `current` belongs to the break.
        """
        plan = self._reading_songs.get(ch.id)
        if isinstance(plan, SongAnnounced) and plan_origin(plan)[0] == key:
            return plan.segment_id == current["id"]
        open_now = self._chapter_break(ch, key, books, playing=current)
        if open_now is None:
            self._drop_song(ch.id)
            return False
        boundary = current["ends_at"]
        # Also after a restart during the ad. Past the deadline a recording would come too late to air.
        if now <= open_now.song_deadline and (plan is None or plan_origin(plan) != (key, open_now.after)):
            self._drop_song(ch.id)
            self._pick_song(ch, st, key, open_now.after, boundary, slot_end, now)
        # Hint only what will air at this boundary. The station's clips may have changed since the song
        # was chosen, and an hourly ad due at the boundary goes first.
        step = (self._break_step(ch, st, boundary, key, slot_end, books, full=full, playing=current)
                if boundary - now <= st.voice_lookahead_seconds and boundary < slot_end
                and not self._timed_spot_due(ch, st, boundary, slot_end, key) else None)
        if step is None:
            self._break_upcoming.pop(ch.id, None)
            return False
        hint = self._break_upcoming.get(ch.id)
        if hint is None or (hint.after, hint.boundary, hint.programme, hint.step) != (current["id"], boundary, key, step):
            self._break_upcoming[ch.id] = PreparedStep(
                current["id"], boundary, key, step,
                step.segment_id if isinstance(step, SongReady) else secrets.token_hex(32),
            )
        return True

    def _pick_song(self, ch: ChannelConfig, st: StationConfig, key: str, after: str, boundary: float,
                   slot_end: int, now: float, passed: frozenset[str] = frozenset()) -> SongPlan:
        """The least recently aired song a presenter played here this week that fits after the chapter.

        The introduction is not recorded yet, so only the song is measured here.
        Once recorded, a song the introduction leaves no room for gives way to the next.
        If none fits before an hourly spot, that spot is the break's ad and the song may follow it.
        """
        reserved = self.scripts.reserved_tracks(ch.id, now)
        reserved.update(st.unavailable_youtube_embeds)
        plan: SongPlan = SongMissing(key, after)
        at: float | None = boundary
        while at is not None and isinstance(plan, SongMissing):
            for track in self.store.hosted_tracks(ch.id, at - READING_SONG_LOOKBACK_SECONDS, now):
                if track["id"] in reserved or track["id"] in passed:
                    continue
                credits = song_credits(track)
                if credits is None:
                    continue
                title, words = credits
                seconds = float(track["seconds"])
                if self._unit_fits(ch, st, at, seconds, slot_end, key):
                    plan = SongPick(key, after, at, track["id"], title, seconds, words, passed)
                    self._song_tasks[ch.id] = asyncio.create_task(self._record_song(ch, st, plan, slot_end))
                    break
            else:
                # A song passed for its introduction before the spot may fit after it.
                at, passed = self._next_timed_spot(ch, st, at, slot_end, slot_end, key), frozenset()
        self._reading_songs[ch.id] = plan
        return plan

    async def _record_song(self, ch: ChannelConfig, st: StationConfig, pick: SongPick, slot_end: int) -> None:
        channel = ch.id

        def wanted() -> bool:
            return self._reading_songs.get(channel) is pick

        try:
            name, seconds = await self.station_voice().synthesize(
                "station", pick.words, key=f"reading-song:{pick.track_id}", language="ko", eligible=wanted,
            )
        except (ValueError, OSError, RuntimeError, subprocess.SubprocessError) as exc:
            LOG.warning("Reading song introduction unavailable on %s (%s)", channel, type(exc).__name__)
            name, seconds = None, 0.0
        if not wanted():
            return
        if self._song_tasks.get(channel) is asyncio.current_task():
            self._song_tasks.pop(channel)
        # An ad may cover the rest of the recording, so the break compares the time it was finished.
        ready_at = float(self.clock())
        if not name or not math.isfinite(seconds) or seconds <= 0 or voice_stamp(self.store.audio_dir, name) is None:
            self._reading_songs[channel] = SongMissing(pick.programme, pick.after)
        elif self._unit_fits(ch, st, pick.boundary, float(seconds) + pick.seconds, slot_end, pick.programme):
            self._reading_songs[channel] = SongReady(pick, name, float(seconds), ready_at)
        else:
            try:
                self._pick_song(ch, st, pick.programme, pick.after, pick.boundary, slot_end, float(self.clock()),
                                pick.passed | {pick.track_id})
            except (sqlite3.Error, ValueError, OSError) as exc:
                # Outside the tick nothing else would log this; the book goes on without a song.
                LOG.warning("Reading song choice failed on %s (%s)", channel, type(exc).__name__)
                self._reading_songs[channel] = SongMissing(pick.programme, pick.after)

    def _prepare_station_break(self, ch: ChannelConfig, st: StationConfig, current: dict,
                               now: float, key: str, slot_end: int, *, reading: bool = False) -> None:
        """Choose off-queue, without consuming rotation history or reserving airtime."""
        reel = self.breaks
        if not reel:
            return
        boundary = current["ends_at"]
        if (reel.suspended or boundary - now > st.voice_lookahead_seconds
                or (ch.shows and boundary >= slot_end)
                or self.store.next_queued(ch.id)
                or self.store.count_open_panel_asks(ch.id)):
            reel.upcoming.pop(ch.id, None)
            return
        plan = reel.upcoming.get(ch.id)
        same_slot = bool(plan and plan.reading == reading
                         and (plan.after, plan.boundary, plan.programme) == (current["id"], boundary, key))
        pending = self.listener_has_priority(ch, now, for_fill=True)
        # This reel owns its hints. The projected airtime, programme and
        # rotation history cannot advance while the same recording plays.
        # Recheck the chosen file without scanning the entire library per tick.
        if (same_slot and ch.id not in self._updated_reports
                and plan.pending_request == pending and plan.timezone == st.timezone
                and plan.station_revision == st.revision and plan.repeat_break_music == st.repeat_break_music
                and plan.notice_repeat_seconds == st.notice_repeat_seconds
                and (self._report_current(ch.id, plan) if plan.clip.rotation.kind in {"weather", "traffic", "reserve"}
                     else reel.available(plan.clip.filename))):
            return
        clip = self._select_station_break(
            reel, ch, st, boundary, slot_end, queued=None, programme=key, playing_id=current["id"],
            pending_request=pending, preferred=plan.clip if same_slot else None, reading=reading,
        )
        if (not reading and self.music.library and (clip is None or clip.rotation.kind in {"bumper", "promo"})
                and self._available_signal(ch, st, boundary, key)):
            # Do not invite receivers to prefetch a spoken notice that the
            # instrumental will replace. The clock owns the final decision.
            reel.upcoming.pop(ch.id, None)
            return
        if ch.shows and self.handover_tone:
            clip = reel.fit_handover(clip, self.handover_tone, ch.id, st.name, boundary, slot_end, st.tz())
        self._updated_reports.discard(ch.id)
        if clip is None:
            reel.upcoming.pop(ch.id, None)
            return
        if same_slot and clip == plan.clip:
            reel.upcoming[ch.id] = replace(plan, pending_request=pending, timezone=st.timezone,
                                           repeat_break_music=st.repeat_break_music,
                                           notice_repeat_seconds=st.notice_repeat_seconds, station_revision=st.revision)
            return
        reel.upcoming[ch.id] = PreparedBreak(current["id"], boundary, key, clip, st.timezone, pending,
                                             st.repeat_break_music, st.notice_repeat_seconds, reading=reading,
                                             station_revision=st.revision)

    def _recent_notices(self, ch: ChannelConfig, st: StationConfig, now: float, *,
                        observe: bool = False, service: StationService | None = None,
                        room: StationRoom | None = None) -> set[str] | None:
        """The notices that must not start now."""
        if st.timed_minutes:
            if not self.breaks:
                return None
            service = service or StationService(self.store, ch.id, st, now)
            if service.open:
                if room is None:
                    end = ch.current_show(now, st.tz())[2]
                    room = self._booking_room(ch, now, end, queued=False)
                if not self.reserve.has_due_spot(self, ch, now, room.material, observe=observe, service=service):
                    return None
            return {clip.filename for clip in self.breaks.short}
        if st.notice_repeat_seconds:
            return self.store.recent_notices(ch.id, now - st.notice_repeat_seconds)
        return None

    def _review_waits_for_notice(self, ch: ChannelConfig, st: StationConfig, question: dict,
                                 now: float, lead: float, *, observe: bool = False) -> bool:
        # Resting notices leave the mic quiet, but do not end a private invitation.
        # The caller rechecks the original preparation deadline on every cut.
        reel = self.breaks
        if not st.rests_notices or not reel or reel.suspended:
            return False
        ask = self.store.question_for_segment(question["id"])
        if not ask or ask["state"] != AskState.OPEN or not ask["reply_review_id"]:
            return False
        # A notice can become eligible again too late to fit before the cut.
        resting = self._recent_notices(ch, st, now, observe=observe) or set()
        found = False
        for clip in reel.notices(ch.id, now, st.tz(), observe=observe):
            found = True
            if clip.filename not in resting and clip.duration <= lead:
                return False
        return found

    def _notice_on_hold(self, ch: ChannelConfig, st: StationConfig, now: float, end: int, *,
                        opening: TimedOpening | None = None) -> bool:
        # A working reel taking a deliberate pause is not an emergency.
        # An unavailable reel must still be able to use the standby ID.
        reel = self.breaks
        return bool(st.rests_notices and reel and not reel.suspended and any(reel.notices(
            ch.id, now, st.tz(), remaining=end - now if ch.shows else None, opening=opening, allow_cut=True,
        )))

    def _waiting_for_notice(self, ch: ChannelConfig, now: float) -> bool | None:
        """True during a notice rest, None once a clip is ready but the clock hasn't advanced."""
        st = self.config.station
        if not st.rests_notices or ch.id not in self._idle_since or not self.breaks:
            return False
        if self._stop_grace(self.store.stopped_at(ch.id), st, now):
            return False
        _, _, end = ch.current_show(now, st.tz())
        if not self._notice_on_hold(ch, st, now, end):
            return False
        if any(self.breaks.notices(ch.id, now, st.tz(), remaining=end - now if ch.shows else None,
                                   recent=self._recent_notices(ch, st, now), allow_cut=True)):
            return None
        return True

    def _late_panel_report(self, ch: ChannelConfig, key: str, now: float, *, preparing=None) -> bool:
        # A report is never the presenter's response. Measure the wait from
        # the actual guest sign-off or an unplayed question's original budget.
        delay = self.config.station.break_reminder_seconds
        if not delay:
            return False
        if preparing:
            return (now - preparing["created_at"] >= delay
                    and bool(self.store.count_open_panel_asks(ch.id)))
        pickup = self.store.panel_pickup(ch.id, key)
        return bool(pickup and pickup["status"] == SegmentStatus.FINISHED
                    and pickup["ends_at"] is not None and now - pickup["ends_at"] >= delay)

    def pickup_holds_floor(self, channel: str, programme: str, now: float) -> bool:
        """A guest's reply keeps songs and station originals off the air while the presenter is away.

        The wait ends at `panel_pickup_hold_seconds` after the guest signs off.
        """
        pickup = self.store.panel_pickup(channel, programme)
        if pickup is None:
            return False
        limit = self.config.station.panel_pickup_hold_seconds
        # A reply still on air holds the floor. The count starts at its sign-off.
        return (pickup["status"] != SegmentStatus.FINISHED or pickup["ends_at"] is None
                or now - pickup["ends_at"] < limit)

    def report_gap(self, ch: ChannelConfig, now: float) -> bool:
        """Recheck eligibility before fetching or voicing a requested traffic report."""
        key = self._programme_key(ch, now)
        if (not key or self.listener_has_priority(ch, now, for_fill=True)
                or (self.stage_active_fn and self.stage_active_fn(ch.id, now))):
            return False
        queued = self.store.next_queued(ch.id)
        if queued:
            if not self._late_panel_report(ch, key, now, preparing=queued):
                return False
            st = self.config.station
            host, _, _, end = self.effective_host(ch, now, st.tz())
            return bool(host and self._panel_window(ch, st, queued, host, key, now, end).wait > 0)
        return (not self.store.count_open_panel_asks(ch.id)
                and (not self.pickup_holds_floor(ch.id, key, now)
                     or self._late_panel_report(ch, key, now)))

    def _report(self, ch: ChannelConfig, now: float, remaining: float | None, *,
                use: ReportUse = ReportUse.PLAYOUT) -> StationClip | None:
        # Try weather first, then a shorter traffic cut.
        return self.weather.fill(self.store, ch.id, now, remaining, use=use) or self.traffic.fill(
            self.store, ch.id, now, remaining, use=use)

    def _booking_waits(self, ch: ChannelConfig, st: StationConfig, programme: str, at: float, queued: dict | None, *,
                       listener: bool) -> bool:
        """A booked clip gives way to a conversation, a listener's turn and queued news.

        The station also starts nothing of its own over a stage that sounds, or right after STOP.
        """
        if ((self.stage_active_fn and self.stage_active_fn(ch.id, at))
                or self._stop_grace(self.store.stopped_at(ch.id), st, at)):
            return True
        # At a song boundary a standalone introduction may be ahead of an
        # unheard invitation. Its guest does not have the live floor yet.
        if queued and not queued["thread_id"] and self.prepare_panel:
            asking = self.store.panel_blocks_booking(ch.id, programme)
        else:
            asking = self.store.count_open_panel_asks(ch.id) > 0
        return (asking or listener or self.pickup_holds_floor(ch.id, programme, at)
                or (queued is not None and self.store.has_queued_news(ch.id)))

    def _select_station_break(self, reel: StationBreaks, ch: ChannelConfig, st: StationConfig,
                              now: float, slot_end: int, queued: dict | None, *,
                              programme: str, pending_request: bool, timed_only: bool = False,
                              playing_id: str | None = None,
                              preferred: StationClip | None = None, reading: bool = False,
                              missed_answer: bool = False, for_start: bool = False) -> StationClip | None:
        capacity = self._booking_room(ch, now, slot_end, queued=bool(queued))
        room, left = capacity.material, capacity.notice
        tz = st.tz()
        if timed_only:
            if self._booking_waits(ch, st, programme, now, queued, listener=pending_request):
                return None
            return reel.choose_spot(ch.id, StationService(self.store, ch.id, st, now).playable(reel, room), preferred)
        # A late follow-up may use one announced song while the host still
        # owes a response. A different open invitation always keeps priority.
        # Preserve the queue's full airtime and the usual listener checks.
        asking = self.store.count_open_panel_asks(ch.id)
        pickup = self.pickup_holds_floor(ch.id, programme, now)
        if asking or (not missed_answer and pickup):
            if missed_answer:
                return None
            if (not asking and not queued and not pending_request and not reel.suspended and not reading
                    and self._late_panel_report(ch, programme, now)):
                if report := self._report(ch, now, room):
                    return report
            return reel.select(ch.id, music=False, remaining=left, now=now, tz=tz, preferred=preferred,
                               recent_notices=self._recent_notices(ch, st, now, room=capacity), for_start=for_start)
        opening = None
        # The window's notice goes first only if this channel has one that fits now.
        service = StationService(self.store, ch.id, st, now)
        can_book = not (pending_request or (queued and self.store.has_queued_news(ch.id)))
        if can_book:
            timed = reel.choose_spot(ch.id, service.playable(reel, room), preferred)
            if timed:
                return timed
        recent = self._recent_notices(ch, st, now, service=service, room=capacity)
        notice_due = (not pickup and bool(st.timed_minutes) and recent is None
                      and any(reel.notices(ch.id, now, tz, remaining=left, allow_cut=True)))
        # Here `pickup` means a follow-up lost its answer while the last reply still waits for the presenter.
        # Only a booked clip, chosen above, goes ahead of the station's music then. The proved clock gives no report there.
        if can_book and not pickup:
            if not notice_due and not reading and queued is None and not reel.suspended:
                report = self._report(ch, now, room)
                if report:
                    opening = reel.missed_opening(
                        report, channel=ch.id, now=now, tz=tz, window=st.timed_window_seconds, rest=st.timed_rest_seconds,
                        remaining=room, last_slot=service.served, recent_timed=service.recent,
                    )
                    if opening is None:
                        return report
                else:
                    reserve = self.reserve.hint(self, ch.id, now)
                    if reserve:
                        return reserve
        if reading:
            # Between readings the station airs only short notices: no music and no reports.
            return reel.select(ch.id, music=False, remaining=left, now=now, tz=tz, preferred=preferred,
                               recent_notices=recent, for_start=for_start)
        # Check actual starts, including after restart or an interrupted
        # announcement. Keep music as a last resort if no notice can air.
        try:
            if not missed_answer and st.repeat_break_music and ch.id in self._spot_streak:
                music_first = self._spot_streak[ch.id] > 0
            else:
                music_first = self.store.break_music_due(
                    ch.id, programme, repeat=st.repeat_break_music, playing_id=playing_id,
                    missed_answer=missed_answer,
                )
        except sqlite3.Error:
            LOG.warning("No station history available on %s", ch.id)
            music_first = False
        music_first = music_first and not notice_due
        # If no lawful short route exists, preserve the station's normal
        # rotation (including deliberate rests) rather than add dead air.
        played_at = None
        windows = (opening, None) if opening else (None,)
        for window in windows:
            for music in (music_first, not music_first):
                held = None
                if music and played_at is None:
                    played_at = original_history(self.store, st, reel, ch.id, now)
                if music and st.limits_song_repeats:
                    held = expand(self.store, st, self.pending_music(ch.id, now), set()).originals
                clip = reel.select(ch.id, music=music, remaining=room if music else left, now=now, tz=tz,
                                   preferred=preferred,
                                   recent_notices=None if music else recent,
                                   played_at=played_at, held=held, opening=window, for_start=for_start)
                if clip:
                    return clip
                if not music and not st.timed_minutes and self._notice_on_hold(ch, st, now, slot_end, opening=window):
                    # The interval alone cannot authorize a fallback song.
                    break
        return None

    def _presenters_song(self, ch: ChannelConfig, seg: dict) -> tuple[float, dict] | None:
        """The song that `seg` starts or introduces, and the seconds before its first note.

        Only the presenter's own pick counts. A listener's song answers its request and airs whole.
        """
        if seg["speaker"] == "station" or seg["is_panel"]:
            return None
        intro, song = 0.0, seg
        if seg["kind"] == SegmentKind.VOICE:
            follows = self.store.queued_song_after(ch.id, seg["id"])
            if follows is None or (song := self.store.get_segment(follows)) is None:
                return None
            intro = seg["duration"]
        elif seg["kind"] != SegmentKind.TRACK:
            return None
        return None if self.store.answers_request(song["id"]) else (intro, song)

    def _booked_minutes(self, reel: StationBreaks, ch: ChannelConfig, st: StationConfig, programme: str,
                        now: float, until: float, slot_end: int, *, pair: tuple[str, ...]) -> list[int]:
        """Minutes before `until` at which a campaign or an ad can air, if nothing else changes by then.

        `pair` is the song, and its introduction, that would play over them.
        """
        following = next(iter(self.store.queued_ownership(ch.id, excluding=pair)), None)
        if following is not None and following["is_panel"]:
            return []
        found: list[int] = []
        at = now
        while (minute := reel.next_timed_at(ch.id, at, st.tz(), st.timed_window_seconds)) is not None and minute < until:
            at = minute
            if self._booking_waits(ch, st, programme, minute, following,
                                   listener=self.listener_has_priority(ch, minute, for_fill=True)):
                continue
            room = self._booking_room(ch, minute, slot_end, queued=following is not None, skipped=pair).material
            if any(StationService(self.store, ch.id, st, minute).playable(reel, room, observe=True)):
                found.append(minute)
        return found

    def song_ending(self, ch: ChannelConfig, st: StationConfig, seg: dict, programme: str, now: float,
                    slot_end: int) -> SongEnding | None:
        """Where the presenter's song that `seg` starts or introduces ends (RFC #60381 §3.6).

        None keeps its usual end: no booked clip can air on its way, or
        masc-radio-decide gave no answer, which it has logged. The clip then
        waits for the song. Holding the song for an answer would be silence.
        """
        if self.decider is None or self.breaks is None:
            return None
        asked = self._song_endings.get(ch.id)
        if asked and asked[:2] == (seg["id"], now):
            return asked[2]
        picked = self._presenters_song(ch, seg)
        if picked is None:
            return None
        intro, song = picked
        booked = self._booked_minutes(self.breaks, ch, st, programme, now, now + intro + song["duration"], slot_end,
                                      pair=(seg["id"], song["id"]))
        ending = None
        if booked:
            served = StationService(self.store, ch.id, st, now).served
            answer = self.decider.ask_song(SongQuestion(
                now=math.floor(now * 1000), served=math.floor((served or 0) * 1000),
                # A song that fits keeps its last millisecond.
                intro=math.ceil(intro * 1000), length=math.ceil(song["duration"] * 1000),
                least=SONG_LEAST_SECONDS * 1000, day=st.broadcast_day(now)[1] * 1000,
                closing=slot_end * 1000 if ch.shows else None, booked=tuple(minute * 1000 for minute in booked),
            ), st.decide_timeout_seconds)
            if isinstance(answer, SongEnding):
                ending = answer
            else:
                LOG.warning("No answer for the end of a song on %s (%s). It plays whole.", ch.id, answer)
        self._song_endings[ch.id] = seg["id"], now, ending
        return ending

    def clip_before_song(self, ch: ChannelConfig, st: StationConfig, seg: dict, programme: str, now: float,
                         slot_end: int) -> Booking | None:
        """The booked clip that airs before the presenter's song that `seg` starts or introduces.

        Its minute has come, or would cut the song too short.
        """
        reel = self.breaks
        if self.decider is None or reel is None or self._presenters_song(ch, seg) is None:
            return None
        # Nothing airs between a song and its introduction, nor before a line about the song that just ended.
        if (self.store.introduced(seg["id"]) if seg["kind"] == SegmentKind.TRACK
                else self.scripts.needs_previous_song(seg["id"])):
            return None
        if self._booking_waits(ch, st, programme, now, seg,
                               listener=self.listener_has_priority(ch, now, for_fill=True)):
            return None
        room = self._booking_room(ch, now, slot_end, queued=True).material

        def booked_at(instant: float) -> Booking | None:
            bookings = tuple(StationService(self.store, ch.id, st, instant).playable(reel, room))
            clip = reel.choose_spot(ch.id, bookings)
            return next((booking for booking in bookings if booking.clip is clip), None)

        if due := booked_at(now):
            return due
        ending = self.song_ending(ch, st, seg, programme, now, slot_end)
        ahead = booked_at(ending.clip // 1000) if ending and ending.clip is not None else None
        # A campaign that opens at that minute has not begun yet.
        return ahead if ahead and ahead.clip.rotation.eligible(ch.id, now, st.tz(), ahead.clip.duration) else None

    def _take_reserve(self, ch: ChannelConfig, key: str, now: float, clip: StationClip,
                      segment_id: str | None = None) -> dict | None:
        try:
            return self.reserve.take(self, ch, key, now, clip, segment_id)
        except (OSError, RuntimeError, ValueError, sqlite3.Error) as exc:
            LOG.warning("Cannot take reserve music on %s (%s)", ch.id, type(exc).__name__)
            self.reserve.prepared.pop(ch.id, None)
            return None

    def _start_station_break(self, ch: ChannelConfig, st: StationConfig, now: float,
                             key: str, slot_end: int, *, timed_only: bool = False,
                             ended: dict | None = None, panel_lead: float = 0,
                             reading: bool = False, missed_answer: bool = False,
                             booked: Booking | None = None) -> dict | None:
        """Start a station clip. `booked` is the one that `clip_before_song` chose."""
        reel = self.breaks
        if reel is None:
            return None
        # The instant whose booking this start serves.
        due = now if booked is None else booked.slot
        plan = reel.upcoming.pop(ch.id, None)
        if not (plan and plan.reading == reading and ended and plan.after == ended["id"]
                and plan.boundary == ended["ends_at"] and plan.programme == key):
            plan = None
        # A restart can pick up an introduction before its first note. Check
        # the actual cut once, after playback, including pause and skip.
        intro = self._station_intros.pop(ch.id, None)
        if intro is not None:
            try:
                if self.store.interlude_cut_before_music(intro[0]):
                    reel.recent[ch.id, True] = self.store.recent_station_starts(ch.id, music=True)
            except sqlite3.Error:
                LOG.warning("Could not refresh interrupted rotation on %s", ch.id)
        tz = st.tz()
        queued = self.store.next_queued(ch.id)
        if timed_only and booked is None and (
                not queued or queued["kind"] != SegmentKind.VOICE or queued["is_panel"]
                or self.scripts.needs_previous_song(queued["id"])
                or not self._voice_ready(queued) or not self._matches_programme(queued, ch, key, now)):
            return None
        # Recheck the actual time, programme and rotation rules at the boundary.
        if panel_lead:
            for clip in panel_fill.offers(self, ch, st, now, key, queued, panel_lead, slot_end=slot_end,
                                          timed_only=timed_only, reading=reading):
                if clip.rotation.kind != "reserve":
                    break
                if started := self._take_reserve(ch, key, now, clip):
                    return started
            else:
                clip = None
        elif booked is not None:
            clip = booked.clip
        else:
            clip = self._select_station_break(reel, ch, st, now, slot_end, queued, programme=key, timed_only=timed_only,
                                              pending_request=self.listener_has_priority(ch, now, for_fill=True),
                                              preferred=plan.clip if plan else None, reading=reading,
                                              missed_answer=missed_answer, for_start=True)
            if clip and clip.rotation.kind == "reserve":
                sid = plan.segment_id if plan and plan.clip == clip else None
                if started := self._take_reserve(ch, key, now, clip, sid):
                    return started
                clip = self._select_station_break(reel, ch, st, now, slot_end, queued, programme=key, for_start=True,
                                                  pending_request=self.listener_has_priority(ch, now, for_fill=True),
                                                  missed_answer=missed_answer)
        if (not timed_only and not reading and self.music.library
                and (clip is None or clip.rotation.kind in {"bumper", "promo"})):
            if not panel_lead and not queued:
                if song := self._gap_song(ch, st, now, slot_end, key):
                    return song
            if signal := self._signal(ch, st, now, slot_end, key, panel_lead):
                self._spot_streak[ch.id] = 1
                return signal
        if ch.shows and self.handover_tone and not (panel_lead or timed_only or queued):
            clip = reel.fit_handover(clip, self.handover_tone, ch.id, st.name, now, slot_end, tz)
        if clip is None:
            return None
        with self.store.transaction():
            if (self.store.current_segment(ch.id)
                    or (not timed_only and not panel_lead and self.store.next_queued(ch.id))):
                return None
            title = clip.title
            if (missed_answer and clip.music_after is None and clip.rotation.minute is None
                    and clip.rotation.kind not in {"weather", "traffic"}):
                # Retain the approved notice and its credit. Listeners need the
                # station's status, never the reason a private draft was held.
                label = "방송 준비 중" if st.language.lower().startswith("ko") else "Preparing the next segment"
                title = f"{label} · {title}"
            seg = self.store.enqueue_segment(
                channel=ch.id, kind=SegmentKind.SPOT, programme_key=key,
                seg_id=plan.segment_id if plan and plan.clip == clip else None,
                duration=clip.duration, speaker="station", speaker_name=st.name,
                text=clip.notice, title=title, audio_file=clip.filename, now=now,
            )
            started = self.store.start_segment(seg["id"], now, until=slot_end if ch.shows else None,
                                               fill=FillSource.STATION if clip.rotation.minute is None else None)
            if started is None:
                self.store.finish_segment(seg["id"], SegmentStatus.CANCELLED, now)
                return None
            self.store.record_station_play(started, clip.rotation.kind, clip.rotation.due_at(due, tz, st.timed_window_seconds),
                                           clip.rotation.end, original_sha256=clip.original_sha256)
            self.store.set_meta("station_reel_required", "yes")
            if clip.music_after is not None:
                self.store.record_interlude(seg["id"], now + clip.music_after)
        if clip.music_after is not None:
            self._station_intros[ch.id] = started["id"], st.revision
        if clip.rotation.kind != "handover":
            reel.started(ch.id, clip)
            self._spot_streak[ch.id] = 1 if clip.music_after is None else 0
        return started

    # ---- Broadcast Mutations ----

    def _guest_turn_pending(self, ch: ChannelConfig, programme: str, now: float) -> bool:
        cutoff = now - self.config.station.panel_ask_timeout_seconds

        def can_queue(line: dict) -> bool:
            return self._matches_programme(line, ch, programme, now) and self._question_can_air(ch, line, now)

        # A reviewed question without a private preparation wire only creates
        # its invitation when the recorded voice actually starts.
        return self.store.awaiting_panel_answer(ch.id, programme, cutoff, can_queue=can_queue) or any(
            line["channel"] == ch.id and not self.store.question_for_segment(line["id"])
            and self.store.queued_song_after(ch.id, line["id"]) is None and can_queue(line)
            for _, line in self.scripts.queued_questions()
        )

    def _check_music_turn(self, ch: ChannelConfig, programme: str, now: float) -> None:
        if self._guest_turn_pending(ch, programme, now):
            raise ValueError("A guest has the next turn. Wait for their decision before introducing music.")

    def standby_speech_only(self, ch: ChannelConfig, programme: str, now: float) -> bool:
        # A substitute cannot close the presenter's conversation. An accepted
        # answer reserves the mic before its first sample sets the pickup marker.
        return (self._guest_turn_pending(ch, programme, now)
                or self.pickup_holds_floor(ch.id, programme, now)
                or any(line["is_panel"] and self._matches_programme(line, ch, programme, now)
                       for line in self.store.queued_ownership(ch.id)))

    def _preceding_track(self, channel: str, now: float) -> dict:
        # Only a track already on air with nothing queued can immediately
        # precede this announcement. A presenter's last pick may be older.
        current = self.store.current_segment(channel)
        if (not current or current["kind"] != SegmentKind.TRACK or not current["title"]
                or current["started_at"] is None or current["ends_at"] is None
                or not current["started_at"] <= now < current["ends_at"] or self.store.next_queued(channel)):
            raise ValueError("{previous_song} needs a playing track and an empty queue")
        return current

    def _prepare_intro(
        self, channel: str, text: str, track_id: str | None, listen_for: str | None, *, now: float,
        expand: bool = True,
    ) -> tuple[str, dict | None, str | None, str | None]:
        track = self.store.get_track(track_id) if track_id is not None else None
        if track_id is not None and track is None:
            raise ValueError("Track not found in verified catalog; call radio_search first")
        point = spoken(listen_for, 180) if listen_for is not None else None
        if point is not None and track is None:
            raise ValueError("listen_for requires track_id")

        # A reviewed script has already been expanded. Braces in a catalog
        # title belong to the approved copy, not a new host instruction.
        if not expand:
            return spoken(text, 600), track, point, None

        labels = {}
        previous_id = None
        if "{song}" in text:
            if track is None:
                raise ValueError("{song} placeholder requires track_id")
            labels["{song}"] = speech_label(f"{track['artist']} - {track['title']}", maximum=600)
        if "{previous_song}" in text:
            previous = self._preceding_track(channel, now)
            previous_id = previous["id"]
            labels["{previous_song}"] = speech_label(previous["title"], maximum=600)
        # Expand only the host's placeholders, never braces inside a title.
        words = re.sub(r"\{(?:previous_)?song\}", lambda m: labels[m[0]], text)
        return spoken(words, 600), track, point, previous_id
