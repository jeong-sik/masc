"""Live presenter speech, track play, panel replies, standby failover, newsroom airing, and station controls for AirEngine."""

from __future__ import annotations

import json
import logging
import math
import os
from collections.abc import Callable
from contextlib import asynccontextmanager, nullcontext
from datetime import datetime
from typing import assert_never

import reserve_desk
from air_playback import _Booth, _safe_unlink
from chapter_break import ChapterAd, ChapterSignal
from inputs import (
    GuestQuestionFields,
    NoAirtime,
    PermanentRefusal,
    PermanentRefusalCode,
    Refusal,
    RetryableRefusal,
    SpeechUnavailable,
)
from models import (
    PRIVATE_NOTE_MAX,
    AskState,
    ChannelConfig,
    ControlCommand,
    Delivery,
    NewsroomKind,
    NewsroomStatus,
    PlaybackMode,
    ReplyDecision,
    SegmentKind,
    SegmentStatus,
    ShiftStatus,
    SignalKind,
    SlotFormat,
    StandbyState,
    StationConfig,
    binding_id,
    handle,
    identity,
    keeper_segment,
    keeper_track,
    plain,
    playing_at,
    public_track,
    spoken,
    token,
)
from news_wire import selected_article
from panel_mix import Backchannel
from programme_music import Opening
from reading_clock import ReadingEnd, SongReady
from script_desk import Approval, checked_reference
from voice import DialogueVoices, SpeechTiming, VoiceSynthesizer

LOG = logging.getLogger("radio.air")


class AirLiveActionsMixin:
    def _check_intro(self, channel: str, track: dict | None, previous_id: str | None, *, now: float) -> None:
        """Recheck inside the enqueue transaction after asynchronous synthesis."""
        if previous_id is not None and self._preceding_track(channel, now)["id"] != previous_id:
            raise RetryableRefusal(
                "previous_song_changed",
                "{previous_song} changed during synthesis; refresh the introduction",
            )
        if track is not None:
            latest = self.store.get_track(track["id"])
            fields = ("source", "artist", "title", "seconds", "url", "local_path")
            if latest is None or any(track[k] != latest[k] for k in fields):
                raise RetryableRefusal(
                    "recording_changed",
                    "Selected recording changed during synthesis; review the introduction",
                )

    @asynccontextmanager
    async def _host_turn(self, channel: str, track_id: str | None):
        # Serialize preparation per booth, never across stations or under the air clock lock.
        # STOP/close detach the lock so queued producers cannot resurrect cancelled work.
        turn = self._host_turns.setdefault(channel, _Booth())
        async with turn.lock:
            self._check_turn(channel, turn)
            turn.preparing_track = track_id
            try:
                # A presenter coming back during a reading song takes its place when ready.
                turn.fill_id = self._reading_song_on_air(channel)
                yield turn
            finally:
                turn.preparing_track = None
                turn.preparing_request = None
                turn.ad_lib_programme = None
                turn.fill_id = None

    def _side_turn(self, channel: str) -> _Booth:
        """Prepare beside the presenter, who keeps the booth. STOP still ends both."""
        return _Booth(session=self._host_turns.setdefault(channel, _Booth()).session)

    def _check_turn(self, channel: str, turn: _Booth):
        booth = self._host_turns.get(channel)
        if self._shutting_down or booth is None or booth.session is not turn.session:
            raise RetryableRefusal("channel_stopped", "Channel stopped while preparing the broadcast")

    def _check_presenter_opening(self, ch: ChannelConfig, now: float, *, duration: float | None = 0.0,
                                 handoff: bool = False, requested_seconds: float = 0.0,
                                 approved: bool = False, reclaim: str | None = None):
        if not ch.shows or self.store.mode() != PlaybackMode.LIVE:
            return
        # The public deck hides an ended recording before the next tick.
        # A voice finishing synthesis in that gap still has to fit.
        current = self.store.current_segment(ch.id)
        if current and (current["id"] == reclaim or current["started_at"] is None
                        or current["ends_at"] is None or not self._audio_ready(current)
                        or not self._matches_programme(current, ch, self._programme_key(ch, now), now)):
            current = None
        if not (current and self._idle_notice(current)):
            # The script desk checks its own reservations. Other live turns
            # can still take the microphone, even without room for a song.
            if not requested_seconds or approved:
                return
            if not playing_at(current, now):
                current = None
        _, _, end = ch.current_show(now, self.config.station.tz())
        start = self.music.next_handoff(current, now)
        reserved = self.store.reserved_seconds(ch.id)
        # Before synthesis the length is unknown. Keep the one-second
        # minimum for queued speech, but allow a possible immediate sign-off.
        may_sign_off = not current and handoff and (duration is None or now + duration >= end)
        recorded = bool(duration)  # Neither a first look (0) nor a pending recording (None) has a length.
        if duration is None:
            duration = 1.0
        latest = end - duration - requested_seconds
        if may_sign_off:
            latest = max(now, latest)

        def fits(at: float) -> bool:
            finish = at + duration
            return (at < end and finish + requested_seconds <= end
                    and (not handoff or finish + self._air_tick_seconds() < end))

        if reserved and start <= latest and not fits(start + reserved):
            # Retired rows can survive until the next clock tick. Only
            # inspect the queue when it could change the answer.
            key = self._programme_key(ch, now)
            skipped = set()
            with self.store.playout_queue(ch.id) as queue:
                for item in queue:
                    if start > latest:
                        break
                    if item["id"] in skipped:
                        continue
                    # At its projected start an introduction can lose both parts.
                    # Leave the queue intact in case the current song ends early.
                    if item["kind"] == SegmentKind.VOICE:
                        if song := self.scripts.late_request_after(item, start, end):
                            skipped.add(song)
                            continue
                    if (self._matches_programme(item, ch, key, now) and self._audio_ready(item)
                            and not self._late_song_request(ch, item, start, end)
                            and self.scripts.can_queue(item["id"], now, start_at=start)):
                        start += item["duration"]
                    elif item["kind"] == SegmentKind.VOICE:
                        # Playout cancels a song whose introduction never aired.
                        if song := self.store.queued_song_after(ch.id, item["id"]):
                            skipped.add(song)
        else:
            start += reserved
        # A goodbye can end on the hour. An introduction or question needs
        # another clock tick for the song or the guest, as in ScriptDesk.
        if may_sign_off and start == now:
            # An immediate sign-off can fill the final seconds. Its paired
            # song never starts, so the request stays pending.
            return
        if not fits(start):
            raise NoAirtime("There is no room for this turn before handover.", too_long=recorded and not fits(now))

    async def speak(
        self,
        *,
        actor: str | None,
        text: str,
        consent: bool,
        delivery: Delivery | None = None,
        approval: Approval | None = None,
        channel: str | None = None,
        track_id: str | None = None,
        listen_for: str | None = None,
        break_note: str | None = None,
        self_review: dict | None = None,
        excerpt_id: str | None = None,
        report: dict | None = None,
        script_source: dict | None = None,
        allow_station_music: bool | None = None,
        ask_guest: str | None = None,
        no_reply: bool = False,
        question: str | None = None,
        thread_id: str | None = None,
        panel_reply_id: str | None = None,
        request_id: str | None = None,
        queue_revision: str | None = None,
        now: float | None = None,
        mark_effect=None,
        turn: _Booth | None = None,
        take: tuple[str, float] | None = None,
    ) -> dict:
        ts = float(self.clock()) if now is None else now
        cid = self._resolve_channel(channel, actor, ts).id
        async with nullcontext(turn) if turn else self._host_turn(cid, track_id) as turn:
            return await self._speak_in_turn(
                turn=turn, actor=actor, text=text, consent=consent, channel=cid,
                delivery=delivery, approval=approval, excerpt_id=excerpt_id,
                self_review=self_review, script_source=script_source,
                break_note=break_note, report=report, allow_station_music=allow_station_music,
                track_id=track_id, listen_for=listen_for, ask_guest=ask_guest, no_reply=no_reply,
                question=question, thread_id=thread_id, panel_reply_id=panel_reply_id, request_id=request_id,
                queue_revision=queue_revision, now=now, mark_effect=mark_effect, take=take,
            )

    def submit_opening(self, *, actor: str | None, text: str, consent: bool, channel: str | None,
                       track_id: str | None = None, listen_for: str | None = None, break_note: str | None = None,
                       allow_station_music: bool | None = None, script_source: dict | None = None) -> dict:
        """Send the first words of the next programme to the desk while the current one is on air."""
        if consent is not True:
            raise ValueError("Explicit consent=true is required to broadcast spoken audio")
        if actor is None or channel is None:
            raise ValueError("Only the presenter of the next programme can open it. Name its channel.")
        now = float(self.clock())
        st = self.config.station
        ch = st.channel(channel)
        upcoming = ch.next_show(now, st.tz(), st.credits, for_keeper=True)
        if upcoming is None:
            raise ValueError("This channel has no scheduled programme to open")
        if "{previous_song}" in text:
            raise ValueError("An opening cannot name the song before it. Another programme plays that one.")
        words, track, cue, _ = self._prepare_intro(ch.id, text, track_id, listen_for, now=now)
        if track is None and (break_note is not None or allow_station_music is not None):
            raise ValueError("break_note and allow_station_music belong to an opening with a track_id")
        if track and upcoming.get("review_music_breaks") and break_note is None:
            raise ValueError("The next show reviews music breaks. "
                             "Explain in a private break_note why it opens with music.")
        if script_source is not None:
            today = datetime.fromtimestamp(now, st.tz()).date()
            script_source = checked_reference(script_source, today, "checked_on")
        copy = {
            "text": words, "track_id": track_id, "listen_for": cue,
            "ask_guest": None, "question": None, "thread_id": None, "request_id": None,
            **({"script_source": script_source} if script_source else {}),
            **({"allow_station_music": allow_station_music} if allow_station_music is not None else {}),
            **({"break_note": plain(break_note, PRIVATE_NOTE_MAX)} if break_note is not None else {}),
        }
        if self.store.mode() == PlaybackMode.REHEARSAL:
            return {"rehearsal": True, "channel": ch.id, "speaker": actor, "text": words, "track": keeper_track(track)}
        return self.scripts.submit_opening(actor, ch.id, copy, track, upcoming["start"], now)

    async def record_opening(self, speaker: str, words: str, eligible: Callable[[], bool]) -> tuple[str, float]:
        """The audio of an approved opening, before its programme can queue it."""
        audio_file, seconds = await self.render_speech(
            self.speaker_voice(speaker) or self.voice, speaker, words,
            key=f"opening:{speaker}:{os.urandom(12).hex()}", station=self.config.station, eligible=eligible,
        )
        if not audio_file:
            raise SpeechUnavailable("Speech synthesis unavailable. The opening has no recording yet.")
        return audio_file, seconds

    def _notify_track_queued(self, track_id: str) -> None:
        if self._shutting_down or self._on_track_queued is None:
            return
        try:
            self._on_track_queued(track_id)
        except Exception:
            LOG.debug("on_track_queued callback failed for %s", track_id, exc_info=True)

    def speaker_voice(self, speaker: str, *, dialogue: bool = False):
        """Honor named routes for introductions, relief, bulletins and conversations alike."""
        profile = self.config.station.speech.get(speaker)
        renderer = self.dialogue_voice
        if profile and profile.models:
            if renderer is None:
                raise PermanentRefusal(
                    PermanentRefusalCode.SPEECH_RENDERER_UNAVAILABLE,
                    "No renderer available for the configured speaker models",
                )
            return renderer
        if dialogue and (not isinstance(renderer, DialogueVoices) or renderer.default is not None):
            return renderer
        return None

    def station_voice(self):
        """Whoever reads the station's own lines: the models its handle names, or the default voice."""
        return self.speaker_voice("station") or self.voice

    async def render_speech(
        self, renderer: DialogueVoices | VoiceSynthesizer, speaker: str, words: str, *,
        station: StationConfig, key: str, eligible: Callable[[], bool], timing: SpeechTiming | None = None,
    ) -> tuple[str | None, float]:
        """Check the speaker's plan even if it was absent when the default provider started."""
        original = station.speech.get(speaker)

        def selected_voices():
            if isinstance(renderer, DialogueVoices):
                return renderer.mapped_voices(speaker, original, timing or SpeechTiming.NORMAL)
            return ()

        # A voice alias can be remapped without touching the speaker's TOML table.
        selected = selected_voices()

        def same_plan():
            current = self.config.station
            return (not self._shutting_down and not self.config.last_error
                    and current.language == station.language and current.speech.get(speaker) == original
                    and selected_voices() == selected)

        def current():
            return same_plan() and eligible()

        if (isinstance(renderer, DialogueVoices)
                or getattr(type(renderer), "synthesize", None) is VoiceSynthesizer.synthesize):
            result = await renderer.synthesize(speaker, words, key=key, language=station.language,
                                               timing=timing or SpeechTiming.NORMAL, eligible=current)
        else:
            # Older single-renderer adapters only accept timing on the dialogue path.
            if not current():
                return None, 0.0
            options = {} if timing is None else {"timing": timing}
            result = await renderer.synthesize(speaker, words, key=key, language=station.language, **options)
        # A successful (possibly slow) render can span an operator edit. Caller-specific
        # consent, rehearsal and schedule checks still run at the queue transaction.
        if result[0]:
            try:
                if not same_plan():
                    raise RetryableRefusal(
                        "speech_config_changed",
                        "Speaker configuration changed during speech synthesis",
                    )
            except Exception:
                _safe_unlink(self.store.audio_dir / result[0])
                raise
        return result

    def _host_timing(self, ch: ChannelConfig, thread_id: str, guest: str | None, now: float) -> SpeechTiming:
        if self.prepare_panel:
            count = self.store.count_segments(SegmentStatus.QUEUED, ch.id)
            previous = self.store.queued_segments(ch.id, limit=1, offset=count - 1) if count else []
            last = previous[0] if previous else self.current_air(ch, now)
            if last and last["is_panel"] and last["thread_id"] == thread_id:
                return SpeechTiming.PICKUP if guest else SpeechTiming.CLOSING
        return SpeechTiming.QUESTION if guest else SpeechTiming.NORMAL

    async def _speak_in_turn(
        self,
        *,
        turn: _Booth,
        actor: str | None,
        text: str,
        consent: bool,
        delivery: Delivery | None = None,
        approval: Approval | None = None,
        channel: str,
        track_id: str | None = None,
        listen_for: str | None = None,
        break_note: str | None = None,
        self_review: dict | None = None,
        excerpt_id: str | None = None,
        report: dict | None = None,
        script_source: dict | None = None,
        allow_station_music: bool | None = None,
        ask_guest: str | None = None,
        no_reply: bool = False,
        question: str | None = None,
        thread_id: str | None = None,
        panel_reply_id: str | None = None,
        request_id: str | None = None,
        now: float | None = None,
        mark_effect=None,
        queue_revision: str | None = None,
        take: tuple[str, float] | None = None,
    ) -> dict:
        if consent is not True:
            raise ValueError("Explicit consent=true is required to broadcast spoken audio")
        ts = float(self.clock()) if now is None else now
        st = self.config.station
        ch = self._resolve_channel(channel, actor, ts)
        self._check_host_authority(st, ch, actor, ts)
        self.check_queue(actor, ch.id, ts, queue_revision)
        self._check_presenter_opening(ch, ts)

        eff_host, _, _, _ = self.effective_host(ch, ts, st.tz())
        issued = self._programme_key(ch, ts)
        if issued is None:
            raise ValueError(f"Channel '{ch.id}' has no active programme")
        speaker = actor or eff_host or st.default_host or "station"
        speaker_name = st.participant_credit(speaker)

        words, track, clean_listen_for, previous_id = self._prepare_intro(
            ch.id, text, track_id, listen_for, now=ts, expand=approval is None,
        )

        clean_guest: str | None = None
        clean_prompt: str | None = None
        if type(no_reply) is not bool or (no_reply and (not thread_id or ask_guest is not None)):
            raise ValueError("Use no_reply=true only for a solo line with thread_id and no ask_guest")
        if question is not None and ask_guest is None:
            raise ValueError("question requires ask_guest")
        if ask_guest is not None:
            clean_guest = handle(ask_guest)
            if clean_guest == speaker:
                raise ValueError("Cannot invite yourself as a panel guest")
            if not st.panel_allowed(ch, ts, clean_guest):
                raise ValueError(f"'{clean_guest}' is not configured as a panelist for this programme")
            if clean_guest in self.busy_hosts(st, ts, ch.id):
                raise ValueError(f"'{clean_guest}' is currently hosting another channel")
            clean_prompt = spoken(question, 240) if question else words

        if panel_reply_id is not None and not (
            actor and thread_id and queue_revision and approval is None
            and ((clean_guest and not track) or (no_reply and (track or delivery == Delivery.SCRIPTED)))
        ):
            raise ValueError("Use panel_reply_id only with the suggested thread, queue revision and one choice")

        if thread_id is not None:
            effective_thread_id = token(thread_id)
            meta = self.store.thread_meta(effective_thread_id)
            if meta is None:
                raise ValueError("Unknown panel thread_id")
            if meta["channel"] != ch.id:
                raise ValueError("thread_id belongs to a different channel")
            if actor is not None and meta["host"] != actor:
                raise ValueError("Only the host who opened this thread may continue it")
            if panel_reply_id is not None and (
                meta["reply_segment_id"] != panel_reply_id or meta["state"] != AskState.ANSWERED
                or (clean_guest and clean_guest != meta["guest"])
            ):
                raise Refusal("queue_changed", "Check the latest panel reply in radio_status again.")
            if not self.thread_current(effective_thread_id, ch, ts):
                raise ValueError("The panel exchange no longer belongs to this programme")
        elif clean_guest is not None:
            effective_thread_id = identity("radio-thread-v2", ch.id, speaker, clean_guest, ts, os.urandom(8).hex())
        else:
            effective_thread_id = None

        def check_panel_turn(station: StationConfig, current: ChannelConfig, at: float):
            show = current.current_show(at, station.tz())[0]
            opener = clean_guest and not thread_id and show and show.review_panel_sources
            missing_report = approval is None and opener and report is None
            extra_report = report is not None and not opener
            # Show both rules together. A question may need a source even
            # when a music editor also reviews this programme's songs.
            if (actor and approval is None and clean_guest and not track
                    and (break_note is not None or missing_report or extra_report)):
                raise GuestQuestionFields(report_required=bool(opener))
            if missing_report:
                raise ValueError("This programme opens a panel with a checked report. Check radio_newsroom leads. "
                                 "Supply panel_report with publisher, published_on (YYYY-MM-DD), url and fact.")
            if extra_report:
                raise ValueError("Use panel_report only on a new question in a show with review_panel_sources")
            # An approved copy already has an immutable invitation decision.
            # A question mark cannot tell us who should be asked to answer.
            if (approval is None and station.explicit_panel_turns and thread_id
                    and not clean_guest and not no_reply):
                raise ValueError(
                    "thread_id alone will not invite a panelist. Send the same thread_id with ask_guest "
                    "for every follow-up, or no_reply=true for a solo comment or closing line."
                )

        check_panel_turn(st, ch, ts)
        if report is not None:
            report = checked_reference(report, datetime.fromtimestamp(ts, st.tz()).date(), "published_on")
        if script_source is not None:
            if not actor or clean_guest or (delivery or st.script_delivery) != Delivery.SCRIPTED:
                raise ValueError("Use script_source only on a scripted presenter line without a guest invitation")
            script_source = checked_reference(script_source, datetime.fromtimestamp(ts, st.tz()).date(), "checked_on")
        req_row = None
        if request_id is not None:
            req_id = token(request_id)
            req_row = self.store.check_listener_request(req_id, ch.id, track_id)

        if excerpt_id is not None:
            if not actor or (delivery or st.script_delivery) != Delivery.SCRIPTED:
                raise ValueError("An excerpt requires a scripted presenter introduction")
            if not self.briefs.current_excerpt(ch.id, actor, excerpt_id, ts):
                raise ValueError("Read the current programme excerpt before attaching it")

        if self.store.mode() == PlaybackMode.REHEARSAL:
            return {
                "rehearsal": True,
                "channel": ch.id,
                "speaker": speaker,
                "text": words,
                "track": keeper_track(track),
                "ask_guest": clean_guest,
            }

        if delivery is None:
            delivery = st.script_delivery if actor else Delivery.AD_LIB

        if allow_station_music and (not track or request_id or (approval is None and delivery != Delivery.SCRIPTED)):
            raise ValueError("Station alternatives require a scripted song without a listener request")

        def submit_if_needed(station: StationConfig, current: ChannelConfig, at: float) -> dict | None:
            if approval is not None:
                return None
            show = current.current_show(at, station.tz())[0]
            if track and actor and show and show.review_music_breaks:
                if clean_guest:
                    raise ValueError("Ask the guest without track_id. Hear the answer before choosing a music break.")
                if delivery != Delivery.SCRIPTED or break_note is None:
                    raise ValueError(
                        "This show reviews music breaks. Follow up with radio_speak and ask_guest without track_id, "
                        "or submit delivery=scripted with a private break_note explaining why music belongs here."
                    )
            if break_note is not None and (not track or delivery != Delivery.SCRIPTED):
                raise ValueError("A private break_note belongs to a scripted song introduction")
            if self_review is not None and delivery != Delivery.SCRIPTED:
                raise ValueError("A private self_review belongs to a scripted presenter draft")
            copy = {
                "text": words, "track_id": track_id, "listen_for": clean_listen_for,
                "ask_guest": clean_guest, "question": clean_prompt if question is not None else None,
                "thread_id": thread_id, "request_id": request_id,
                **({"panel_report": report} if report else {}),
                **({"script_source": script_source} if script_source else {}),
                **({"allow_station_music": allow_station_music}
                   if track and not request_id and allow_station_music is not None else {}),
                **({"break_note": plain(break_note, PRIVATE_NOTE_MAX)} if break_note is not None else {}),
                **({"self_review": self_review} if self_review is not None else {}),
                **({"excerpt_id": excerpt_id} if excerpt_id is not None else {}),
                **({"previous_segment_id": previous_id} if previous_id is not None else {}),
            }
            if actor and track:
                if proposal := reserve_desk.origin(self, current, actor, track, at):
                    if delivery != Delivery.SCRIPTED:
                        raise ValueError("An offered recording requires a scripted introduction and independent review")
                    copy["music_offer"] = proposal
            if previous := self.scripts.previous_exchange(actor, current.id, copy, at):
                copy["repeat_of_ask_id"] = previous["ask_id"]
            elif delivery != Delivery.SCRIPTED and not report:
                return None
            result = self.scripts.submit(actor, current.id, copy, track, at, delivery=delivery,
                                         panel_reply_id=panel_reply_id)
            if mark_effect is not None:
                mark_effect()
            return result

        if draft := submit_if_needed(st, ch, ts):
            return draft

        def reclaimable() -> str | None:
            # The clock marks a song only on the presenter's booth. Beside it, look at the deck.
            return turn.fill_id or self._reading_song_on_air(ch.id)

        def check_inputs(current: ChannelConfig, at: float, *, duration: float | None = None):
            self.check_queue(actor, ch.id, at, queue_revision)
            if panel_reply_id is not None:
                self.check_panel_choice(current, actor, thread_id, clean_guest, panel_reply_id, at, delivery=delivery)
            if track:
                if approval is not None and self._guest_turn_pending(current, issued, at):
                    raise RetryableRefusal(
                        "guest_turn_pending",
                        "A guest has the next turn. Wait for their decision before introducing music.",
                    )
                self._check_music_turn(current, issued, at)
            self._check_intro(ch.id, track, previous_id, now=at)
            if req_row:
                self.store.check_listener_request(req_row["id"], ch.id, track_id)
            if approval is not None:
                self.scripts.check_approval(approval, at)
                if clean_guest and self.config.station.review_prepared_replies and not self._preparation_wired(clean_guest):
                    raise PermanentRefusal(
                        PermanentRefusalCode.PREPARED_REPLY_UNWIRED,
                        "A prepared answer requires the guest's direct panel output and --prepare-panel",
                    )
            else:
                if actor and track and reserve_desk.origin(self, current, actor, track, at):
                    raise ValueError("An offered recording requires a scripted introduction and independent review")
                if track_id:
                    self.scripts.check_unreserved(ch.id, track_id, at)
                if req_row:
                    self.scripts.check_request_available(ch.id, req_row["id"], at)
            # Every provider needs room for at least the playout minimum.
            # The commit checks the measured recording against the same opening.
            self._check_presenter_opening(
                current, at, duration=duration, handoff=track is not None or clean_guest is not None,
                requested_seconds=track["seconds"] if track and req_row else 0.0,
                approved=approval is not None, reclaim=reclaimable(),
            )

        check_inputs(ch, ts)
        if req_row:
            turn.preparing_request = (issued, req_row["id"])
        # Only the broadcast clock schedules lookups for committed segments.
        audio_key = f"speak:{ch.id}:{speaker}:{ts}:{os.urandom(6).hex()}"
        renderer = self.speaker_voice(speaker, dialogue=effective_thread_id is not None)
        timing = (self._host_timing(ch, effective_thread_id, clean_guest, ts)
                  if renderer and effective_thread_id else None)

        def check_presenter(at: float):
            self._check_turn(ch.id, turn)
            station = self.config.station
            channel = station.channel(ch.id)
            self._check_host_authority(station, channel, actor, at)
            if self._programme_key(channel, at) != issued:
                raise RetryableRefusal("programme_changed", "Programme changed during speech synthesis")
            if thread_id is not None and not self.thread_current(effective_thread_id, channel, at):
                raise RetryableRefusal("panel_exchange_changed", "Panel exchange changed during speech synthesis")
            check_panel_turn(station, channel, at)
            if clean_guest and not station.panel_allowed(channel, at, clean_guest):
                raise RetryableRefusal("guest_unavailable", "The guest is no longer on the panel roster")
            if clean_guest is not None and clean_guest in self.busy_hosts(station, at, channel.id):
                raise RetryableRefusal("guest_unavailable", f"'{clean_guest}' is now hosting another channel")
            return station, channel

        def eligible():
            at = float(self.clock()) if now is None else now
            _, current = check_presenter(at)
            check_inputs(current, at)
            # The host may prepare an introduction while the channel is paused.
            return self.store.mode() != PlaybackMode.REHEARSAL

        if approval is None and delivery == Delivery.AD_LIB:
            turn.ad_lib_programme = issued
        audio_file, dur = take or await self.render_speech(
            renderer or self.voice, speaker, words, key=audio_key, station=st, timing=timing, eligible=eligible,
        )
        post_ts = float(self.clock()) if now is None else now

        created_ask = None
        track_seg = None
        try:
            # Re-verify invariants after async TTS synthesis before committing DB side effects
            st_post, ch_post = check_presenter(post_ts)
            if not audio_file:
                raise SpeechUnavailable("Speech synthesis unavailable. The introduction and track were not queued.")
            if self.store.mode() == PlaybackMode.REHEARSAL:
                if audio_file:
                    _safe_unlink(self.store.audio_dir / audio_file)
                return {
                    "rehearsal": True,
                    "channel": ch_post.id,
                    "speaker": speaker,
                    "text": words,
                    "track": keeper_track(track),
                    "ask_guest": clean_guest,
                }

            # The earlier reply can finish while this follow-up is rendering.
            if clean_guest and thread_id and approval is None and st_post.review_repeated_questions:
                self.check_queue(actor, ch.id, post_ts, queue_revision)
                self._check_intro(ch.id, track, previous_id, now=post_ts)
                if draft := submit_if_needed(st_post, ch_post, post_ts):
                    _safe_unlink(self.store.audio_dir / audio_file)
                    return draft
            with self.store.transaction():
                check_inputs(ch_post, post_ts, duration=max(1.0, dur))
                voice_seg = self.store.enqueue_segment(
                    channel=ch_post.id,
                    programme_key=issued,
                    kind=SegmentKind.VOICE,
                    duration=dur,
                    speaker=speaker,
                    speaker_name=speaker_name,
                    is_panel=False,
                    text=words,
                    title=ch_post.name,
                    audio_file=audio_file,
                    thread_id=effective_thread_id,
                    now=post_ts,
                )
                if track is not None:
                    track_seg = self.store.enqueue_segment(
                        channel=ch_post.id,
                        programme_key=issued,
                        kind=SegmentKind.TRACK,
                        duration=float(track["seconds"]),
                        speaker=speaker,
                        speaker_name=speaker_name,
                        text=clean_listen_for,
                        title=f"{track['artist']} - {track['title']}",
                        track_id=track["id"],
                        thread_id=effective_thread_id,
                        now=post_ts,
                    )
                    self.store.attach_intro(track_seg["id"], voice_seg["id"])
                if (clean_guest and ch_post.shows and
                        post_ts + dur + self._air_tick_seconds() >= ch_post.current_show(post_ts, st_post.tz())[2]):
                    raise NoAirtime("Not enough airtime to ask a question before handover", too_long=True)
                if approval is not None:
                    self.scripts.commit(approval, voice_seg, track_seg, post_ts)
                review_reply = bool(approval and clean_guest and st_post.review_prepared_replies)
                if approval is None or (clean_guest and self._preparation_wired(clean_guest)):
                    created_ask = self._announce(voice_seg, clean_guest, clean_prompt, post_ts,
                                                 review_before_air=review_reply)
                if req_row:
                    self.store.attach_listener_request(req_row["id"], track_seg or voice_seg)
                takeover = None if review_reply else self._reclaim_fill(ch_post, reclaimable(), post_ts)
        except BaseException:
            if audio_file:
                _safe_unlink(self.store.audio_dir / audio_file)
            raise

        # The committed reply now holds its place in the queue. Clear the
        # synthesis marker before any observer reads the next microphone cue.
        turn.preparing_request = None
        if mark_effect is not None:
            mark_effect()
        self.record_host_response(ch_post.id, speaker, post_ts, slot_start=ch_post.current_show(post_ts, st_post.tz())[1])
        self._pre_break_sent.pop(ch_post.id, None)
        self._forget_mic_wait(ch_post.id)
        self.store.cancel_open_standby_offers(ch_post.id, reason="primary_returned", now=post_ts)
        if track_seg is not None and track is not None:
            self._notify_track_queued(track["id"])
        self.notify_change(ch_post.id, "speak")
        if takeover:
            await self._play_takeover(takeover)
        if self.store.mode() == PlaybackMode.LIVE and self._queue_needs_tick(ch_post, post_ts):
            await self.tick(now)

        return {
            "channel": ch_post.id,
            "next_break": self.next_break(ch_post, post_ts),
            "voice_segment": keeper_segment(self.store.get_segment(voice_seg["id"])),
            "track_segment": keeper_segment(track_seg) if track_seg else None,
            "panel_ask": {
                "ask_id": created_ask["id"],
                "thread_id": created_ask["thread_id"],
                "guest": created_ask["guest"],
                "turn_index": created_ask["turn_index"],
            } if created_ask else None,
        }

    def _reclaim_fill(self, ch: ChannelConfig, fill_id: str | None, now: float) -> dict | None:
        # Commit the cut, new item and presenter credit together. A failed
        # admission must leave the original fill playing with its old deadline.
        if not fill_id or self.store.mode() != PlaybackMode.LIVE:
            return None
        current = self.store.current_segment(ch.id)
        if not current or current["id"] != fill_id:
            return None
        status = SegmentStatus.FINISHED if current["ends_at"] <= now else SegmentStatus.SKIPPED
        self.store.finish_segment(fill_id, status, now)
        host, _, start, end = self.effective_host(ch, now, self.config.station.tz())
        started, _ = self._next_air(ch, self._programme_key(ch, now), now, end, host, start)
        if not started:
            raise NoAirtime("The new item cannot take over the live channel", too_long=True)
        return started

    def _queued_start(self, started: dict, host: str | None, start: int, now: float):
        channel = started["channel"]
        if started.get("kind") == SegmentKind.TRACK and started.get("track_id"):
            self._notify_track_queued(started["track_id"])
        self._idle_since.pop(channel, None)
        if host and self.store.segment_role(started["id"]) == "newsroom":
            if started["speaker"] == host:
                self.record_host_response(channel, host, now, slot_start=start)
                self._reset_host_wait(channel)
                self.store.retire_host_calls(channel, host, now)
            # A newsroom colleague covers the gap without answering the host's call.
            return
        self._last_idle_call.pop(channel, None)

    async def _play_takeover(self, started: dict):
        channel = started["channel"]
        st = self.config.station
        now = started["started_at"]
        host, _, start, _ = self.effective_host(st.channel(channel), now, st.tz())
        self._queued_start(started, host, start, now)
        self._buffer(channel).on_start(started, idle_notice=self._idle_notice(started))
        self.notify_change(channel, "segment_start")
        if channel == self.local_channel:
            await self._apply_local_action(("play", started))
        await self.tick()

    def _invite_panel(self, ask: dict, now: float, *, prepare: bool = False):
        dedup_key = f"ask:{ask['id']}"
        if not prepare and self.store.activate_prepared_invitation(
            ask["guest"], dedup_key, now, outputs=self.wired_outputs,
        ):
            return
        # With neither output installed, keep the invitation reserved locally.
        # The first available panel output or shared cue can then carry it.
        panel = binding_id("panel", ask["guest"])
        binding = "cue" if "cue" in self.wired_outputs and panel not in self.wired_outputs else panel
        self.store.enqueue_signal(
            binding=binding,
            kind=SignalKind.PANEL_ASK,
            payload={
                "channel": ask["channel"], "ask_id": ask["id"], "thread_id": ask["thread_id"],
                "host": ask["host"], "guest": ask["guest"],
                "tools": ["radio_inbox", "radio_panel_reply"],
                **({"prepare": True} if prepare else {}),
            },
            dedup_key=dedup_key, now=now,
        )

    def _announce(self, voice_seg: dict, clean_guest: str | None,
                  clean_prompt: str | None, post_ts: float, *, review_before_air: bool = False) -> dict | None:
        created_ask = None
        if clean_guest is not None:
            created_ask = self.store.create_panel_ask(
                guest=clean_guest,
                prompt=clean_prompt or voice_seg["text"],
                ask_segment_id=voice_seg["id"],
                review_before_air=review_before_air,
                now=post_ts,
            )
            if self.question_preparing(created_ask, post_ts):
                st = self.config.station
                if st.buffer_panel_after_song and st.panel_buffer_seconds and created_ask["turn_index"] > 1:
                    self.store.record_panel_return(created_ask, voice_seg["programme_key"])
                self._invite_panel(created_ask, post_ts, prepare=True)
        return created_ask

    async def play_track(
        self,
        *,
        actor: str | None,
        track_id: str,
        channel: str | None = None,
        intro: str | None = None,
        break_note: str | None = None,
        allow_station_music: bool | None = None,
        delivery: Delivery | None = None,
        consent: bool = False,
        request_id: str | None = None,
        queue_revision: str | None = None,
        now: float | None = None,
        mark_effect=None,
    ) -> dict:
        if intro is not None:
            return await self.speak(
                actor=actor, text=intro, consent=consent, channel=channel, track_id=track_id, delivery=delivery,
                break_note=break_note, allow_station_music=allow_station_music,
                request_id=request_id, now=now, mark_effect=mark_effect, queue_revision=queue_revision,
            )
        if allow_station_music:
            raise ValueError("Station alternatives require a scripted song introduction")
        if break_note is not None:
            raise ValueError("A private break_note requires an introduction")
        if delivery is not None:
            raise ValueError("delivery requires an introduction")
        ts = float(self.clock()) if now is None else now
        cid = self._resolve_channel(channel, actor, ts).id
        async with self._host_turn(cid, track_id):
            return await self._play_in_turn(
                actor=actor, track_id=track_id, channel=cid, request_id=request_id,
                queue_revision=queue_revision, now=now, mark_effect=mark_effect,
            )

    async def _play_in_turn(
        self, *, actor: str | None, track_id: str, channel: str,
        request_id: str | None, now: float | None, mark_effect,
        queue_revision: str | None = None,
    ) -> dict:
        ts = float(self.clock()) if now is None else now
        st = self.config.station
        ch = self._resolve_channel(channel, actor, ts)
        self._check_host_authority(st, ch, actor, ts)
        show = ch.current_show(ts, st.tz())[0]
        if actor is not None and show and show.review_music_breaks:
            raise ValueError("Use a scripted introduction with a private break_note on this show")
        if self.uses_station_breaks and actor is not None:
            raise ValueError("This station requires a live introduction. Use radio_speak with track_id.")

        track = self.store.get_track(track_id)
        if track is None:
            raise ValueError("Track not found in verified catalog; call radio_search first")

        req_row = None
        if request_id is not None:
            req_id = token(request_id)
            req_row = self.store.check_listener_request(req_id, ch.id, track_id)

        mode = self.store.mode()
        if mode == PlaybackMode.REHEARSAL:
            return {"rehearsal": True, "channel": ch.id, "track": keeper_track(track)}

        issued = self._programme_key(ch, ts)
        if issued is None:
            raise ValueError(f"Channel '{ch.id}' has no active programme")
        self._check_music_turn(ch, issued, ts)
        eff_host, _, _, _ = self.effective_host(ch, ts, st.tz())
        speaker = actor or eff_host or st.default_host or "station"
        with self.store.transaction():
            self.check_queue(actor, ch.id, ts, queue_revision)
            self.scripts.check_unreserved(ch.id, track_id, ts)
            self._check_presenter_opening(ch, ts, requested_seconds=track["seconds"] if req_row else 0.0)
            if req_row:
                self.scripts.check_request_available(ch.id, req_row["id"], ts)
            seg = self.store.enqueue_segment(
                channel=ch.id,
                programme_key=issued,
                kind=SegmentKind.TRACK,
                duration=float(track["seconds"]),
                speaker=speaker,
                speaker_name=st.participant_credit(speaker),
                title=f"{track['artist']} - {track['title']}",
                track_id=track["id"],
                now=ts,
            )
            if req_row is not None:
                self.store.attach_listener_request(req_row["id"], seg)
        if mark_effect is not None:
            mark_effect()
        self.record_host_response(ch.id, speaker, ts, slot_start=ch.current_show(ts, st.tz())[1])
        self._pre_break_sent.pop(ch.id, None)
        self._forget_mic_wait(ch.id)
        self.store.cancel_open_standby_offers(ch.id, reason="primary_returned", now=ts)
        self._notify_track_queued(track["id"])
        self.notify_change(ch.id, "play_track")
        if mode == PlaybackMode.LIVE and self._queue_needs_tick(ch, ts):
            await self.tick(now)
        return {"channel": ch.id, "track_segment": keeper_segment(seg)}

    async def panel_reply(
        self,
        *,
        actor: str | None,
        ask_id: str,
        decision: ReplyDecision,
        consent: bool | None = None,
        text: str | None = None,
        reason: str | None = None,
        callout_guest: str | None = None,
        backchannel: dict | None = None,
        share_for_review: bool = False,
        submit_for_review: bool = False,
        self_review: dict | None = None,
        approval: Approval | None = None,
        revalidate_invitation: Callable[[], None] | None = None,
        now: float | None = None,
        mark_effect=None,
    ) -> dict:
        ts = float(self.clock()) if now is None else now
        aid = token(ask_id)
        ask = self.store.get_panel_ask(aid)
        if ask is None:
            raise ValueError("Panel ask not found")
        if ask["state"] != AskState.OPEN:
            raise ValueError(f"Panel ask is already {ask['state']}")
        if actor is not None and actor != ask["guest"]:
            raise ValueError(f"Panel ask belongs to '{ask['guest']}', not '{actor}'")

        st = self.config.station
        ch_id = ask["channel"]
        ch = st.channel(ch_id)
        if not ch.enabled:
            raise ValueError(f"Channel '{ch_id}' is disabled")

        if self.store.mode() == PlaybackMode.REHEARSAL:
            raise ValueError("Live panel replies cannot be recorded in rehearsal")
        if not self.store.panel_reply_allowed(aid, ask["ask_segment_id"], ts - st.panel_ask_timeout_seconds):
            raise ValueError("Panel ask expired")
        preparing = actor == ask["guest"] and self.question_preparing(ask, ts)
        if not preparing and not self.question_live(ask, ts):
            raise ValueError("The question is not on air or its reply window has closed")
        if submit_for_review and (decision != ReplyDecision.ACCEPT or not ask["reply_review_id"]):
            raise ValueError("Submit for review only when accepting a prepared question that requires it")
        if self_review is not None and (not submit_for_review or actor != ask["guest"] or approval is not None):
            raise ValueError("Only the guest submitting an answer for review can add a self_review")
        if share_for_review and (decision != ReplyDecision.ACCEPT or actor != ask["guest"]):
            raise ValueError("Only the invited guest may share an accepted reply for review")
        if decision == ReplyDecision.DECLINE:
            if consent is True or text is not None or callout_guest is not None or backchannel is not None:
                raise ValueError("Declining a panel ask must not include consent=true, spoken text, or callout_guest")
            clean_reason = plain(reason, 160) if reason else "passed"
            with self.store.transaction():
                if revalidate_invitation is not None:
                    revalidate_invitation()
                ok = self.store.resolve_panel_ask(
                    aid, AskState.DECLINED, decline_reason=clean_reason, now=ts
                )
                if not ok:
                    raise ValueError("Panel ask is no longer open")
                if preparing:
                    self._retire_unheard_question(ask, ts)
                self.store.enqueue_signal(
                    binding=self._host_binding(ask["host"]),
                    kind=SignalKind.PANEL_REPLY,
                    payload={
                        "channel": ch_id,
                        "ask_id": aid,
                        "thread_id": ask["thread_id"],
                        "guest": ask["guest"],
                        "decision": "decline",
                        "reason": clean_reason,
                        **({"prepared": True} if preparing else {}),
                    },
                    dedup_key=f"reply:{aid}:decline",
                    now=ts,
                )
            if mark_effect is not None:
                mark_effect()
            return {
                "channel": ch_id,
                "ask_id": aid,
                "thread_id": ask["thread_id"],
                "state": AskState.DECLINED.value,
            }

        if consent is not True:
            raise ValueError("Accepting a panel ask requires explicit consent=true")
        if not text:
            raise ValueError("Accepted panel reply requires spoken text")
        words = spoken(text, 480)
        question = self._check_guest_duty(st, ch, ask, ts)
        cue = None
        if backchannel is not None:
            if actor != ask["guest"] or not self.panel_mix.available(ask):
                raise ValueError("Only a directly invited guest with dialogue audio enabled can add a backchannel")
            cue = Backchannel.parse(backchannel, words)
        speaker = ask["guest"]
        speaker_name = st.participant_credit(speaker)

        def check_callout(station: StationConfig, at: float):
            if clean_callout is None:
                return
            busy = self.busy_hosts(station, at, ch_id)
            available = station.active_panelists(ch_id, at, exclude=speaker, busy=busy)
            if not any(p["handle"] == clean_callout for p in available):
                raise ValueError(f"'{clean_callout}' is not an available co-panelist on channel '{ch_id}'")

        clean_callout: str | None = None
        if callout_guest is not None:
            clean_callout = handle(callout_guest)
            if clean_callout == speaker:
                raise ValueError("Cannot call out yourself as the next panel guest")
            if clean_callout == ask["host"]:
                raise ValueError("Host already holds the next turn; omit callout_guest to return to the host")
            check_callout(st, ts)

        issued = self._programme_key(ch, ts)
        audio_key = f"panel-reply:{aid}:{os.urandom(8).hex()}"
        # Freeze only the private answers this guest could see at submission.
        # A late answer or a retry can have a different playout order.
        sources = self.private_reply_sources(ask, ts) if preparing and approval is None else ()
        # The invitation, not a later change of station settings or clock phase,
        # decides whether a guest may go directly to recording.
        if review_id := ask["reply_review_id"]:
            if not preparing:
                raise ValueError("The review window for this prepared question has closed")
            if approval is None:
                if not submit_for_review:
                    raise ValueError("Send submit_for_review=true to share this draft with the editor, or decline")
                with self.store.transaction():
                    if revalidate_invitation is not None:
                        revalidate_invitation()
                    draft = self.scripts.submit_reply(
                        ask, words, ts, callout_guest=clean_callout, backchannel=backchannel,
                        share_for_review=share_for_review, sources=sources, self_review=self_review,
                    )
                if mark_effect is not None:
                    mark_effect()
                return draft
            if approval.script_id != review_id:
                raise ValueError("The review is for a different invitation")
            reviewed = self.scripts.check_approval(approval, ts)
            sources = tuple(json.loads(reviewed["copy_json"])["panel_reply"]["sources"])
        elif approval is not None:
            raise ValueError("This question has no pending review")
        timing = None
        if renderer := self.speaker_voice(speaker, dialogue=True):
            adjacent = (
                question["status"] == SegmentStatus.QUEUED
                or (question["status"] == SegmentStatus.PLAYING and (question["ends_at"] or 0) > ts)
            )
            if not adjacent and self.dialogue_chime:
                playing = self.store.current_segment(ch_id)
                adjacent = bool(playing and playing["kind"] == SegmentKind.SPOT
                                and playing["audio_file"] == self.dialogue_chime.filename(question["id"])
                                and (playing["ends_at"] or 0) > ts)
            timing = SpeechTiming.REPLY if adjacent else SpeechTiming.NORMAL
            if preparing:
                timing = SpeechTiming.PICKUP

        def eligible():
            check = float(self.clock()) if now is None else now
            if approval is not None:
                self.scripts.check_approval(approval, check)
            self.store.check_prepared_sources(sources, check)
            check_callout(self.config.station, check)
            current = self.store.get_panel_ask(aid)
            return bool(current and current["guest"] == speaker and current["ask_segment_id"] == question["id"] and
                        (self.question_live(current, check) or
                         (preparing and self.question_preparing(current, check))))

        audio_file, dur = await self.render_speech(
            renderer or self.voice, speaker, words, eligible=eligible, key=audio_key,
            station=st, timing=timing,
        )
        post_ts = float(self.clock()) if now is None else now

        try:
            if not audio_file:
                if not eligible():
                    raise ValueError("Panel ask changed, expired or closed while synthesizing")
                raise SpeechUnavailable("Speech synthesis failed. The panel reply was not queued.")
            # Verify channel still exists and is enabled after async TTS
            st_post = self.config.station
            ch_post = st_post.channel(ch_id)
            origin = self._check_guest_duty(st_post, ch_post, ask, post_ts)
            if origin["status"] == SegmentStatus.QUEUED and (
                    not preparing or not self.question_preparing(ask, post_ts)):
                raise ValueError("The queued panel question is no longer available")
            if issued is None or self._programme_key(ch_post, post_ts) != issued:
                raise RetryableRefusal("programme_changed", "Programme changed during panel speech synthesis")
            if not ch_post.enabled:
                raise ValueError(f"Channel '{ch_id}' was disabled while synthesizing")
            check_callout(st_post, post_ts)
            with self.store.transaction():
                if self.store.mode() != PlaybackMode.LIVE:
                    raise ValueError("The station left live mode while rendering the panel reply")
                self.store.check_prepared_sources(sources, post_ts)
                if revalidate_invitation is not None:
                    revalidate_invitation()
                if not self.store.panel_reply_allowed(aid, question["id"], post_ts - st_post.panel_ask_timeout_seconds):
                    raise ValueError("Panel ask changed, expired or closed while synthesizing")
                seg = self.store.enqueue_segment(
                    channel=ch_id,
                    programme_key=issued,
                    kind=SegmentKind.VOICE,
                    duration=dur,
                    speaker=speaker,
                    speaker_name=speaker_name,
                    is_panel=True,
                    text=words,
                    title=speaker_name,
                    audio_file=audio_file,
                    thread_id=ask["thread_id"],
                    now=post_ts,
                )
                if approval is not None:
                    self.scripts.commit(approval, seg, None, post_ts)
                ok = self.store.resolve_panel_ask(
                    aid, AskState.ANSWERED, reply_segment_id=seg["id"], callout_guest=clean_callout,
                    share_for_review=share_for_review and preparing, now=post_ts,
                )
                if not ok:
                    raise ValueError("Panel ask was withdrawn or closed while synthesizing")
                self.store.attach_prepared_sources(seg["id"], sources)
                self._check_panel_room(ch_post, seg, post_ts)
                reply_payload: dict = {
                    "channel": ch_id,
                    "ask_id": aid,
                    "thread_id": ask["thread_id"],
                    "guest": speaker,
                    "decision": "accept",
                    "reply_segment_id": seg["id"],
                    "tools": ["radio_status", "radio_speak"],
                }
                if origin["status"] == SegmentStatus.QUEUED:
                    reply_payload["prepared"] = True
                if clean_callout is not None:
                    reply_payload.update({
                        "called_by": speaker,
                        "callout_guest": clean_callout,
                        "callout_credit": st_post.participant_credit(clean_callout),
                    })
                self.store.enqueue_signal(
                    binding=self._host_binding(ask["host"]),
                    kind=SignalKind.PANEL_REPLY,
                    payload=reply_payload,
                    dedup_key=f"reply:{aid}:accept",
                    now=post_ts,
                )
        except BaseException:
            if audio_file:
                _safe_unlink(self.store.audio_dir / audio_file)
            raise

        if mark_effect is not None:
            mark_effect()
        self.notify_change(ch_id, "panel_reply")
        rendering = cue is not None and self.panel_mix.offer(ask, seg, cue, post_ts)
        if self.store.mode() == PlaybackMode.LIVE and self._queue_needs_tick(ch_post, post_ts):
            await self.tick(now)

        out = {
            "channel": ch_id,
            "ask_id": aid,
            "thread_id": ask["thread_id"],
            "state": AskState.ANSWERED.value,
            "segment": keeper_segment(seg),
        }
        if cue is not None:
            out["backchannel"] = "rendering" if rendering else "skipped"
        if clean_callout is not None:
            out["callout_guest"] = clean_callout
            out["callout_credit"] = st_post.participant_credit(clean_callout)
        return out

    async def panel_withdraw(
        self,
        *,
        actor: str | None,
        ask_id: str,
        reason: str | None = None,
        now: float | None = None,
        mark_effect=None,
    ) -> dict:
        aid = token(ask_id)
        async with self._tick_lock:
            ts = float(self.clock()) if now is None else now
            ask = self.store.get_panel_ask(aid)
            if ask is None:
                raise ValueError("Panel ask not found")
            if actor is not None and actor not in (ask["host"], ask["guest"]):
                raise ValueError("Only the ask host or invited guest may withdraw")
            clean_reason = plain(reason, 160) if reason else "withdrawn"

            if ask["state"] == AskState.OPEN:
                with self.store.transaction():
                    ok = self.store.resolve_panel_ask(aid, AskState.WITHDRAWN, decline_reason=clean_reason, now=ts)
                    if not ok:
                        raise ValueError("Panel ask is no longer open")
                    self._retire_unheard_question(ask, ts)
                if mark_effect is not None:
                    mark_effect()
                return {
                    "channel": ask["channel"],
                    "ask_id": aid,
                    "thread_id": ask["thread_id"],
                    "state": AskState.WITHDRAWN.value,
                }

            if ask["state"] == AskState.ANSWERED and (actor is None or actor == ask["guest"]):
                seg_id = ask.get("reply_segment_id")
                audio_to_remove = None
                stopped_local = False
                with self.store.transaction():
                    cur = self.store.db.execute(
                        "UPDATE panel_asks SET state = ?, decline_reason = ?, updated_at = ? "
                        "WHERE id = ? AND state = ?",
                        (AskState.WITHDRAWN.value, clean_reason, ts, aid, AskState.ANSWERED.value),
                    )
                    if cur.rowcount != 1:
                        raise ValueError("Panel ask state changed concurrently")
                    self._retire_unheard_question(ask, ts)
                    seg = self.store.get_segment(seg_id) if seg_id else None
                    if seg is not None:
                        if seg["status"] == SegmentStatus.QUEUED:
                            self.store.finish_segment(seg["id"], SegmentStatus.CANCELLED, ts)
                        elif seg["status"] == SegmentStatus.PLAYING:
                            self.store.finish_segment(seg["id"], SegmentStatus.SKIPPED, ts)
                            stopped_local = (ask["channel"] == self.local.playing_channel)
                        if seg.get("audio_file"):
                            audio_to_remove = seg["audio_file"]
                        self.store.db.execute(
                            "UPDATE segments SET text = NULL, audio_file = NULL WHERE id = ?",
                            (seg["id"],),
                        )
                if mark_effect is not None:
                    mark_effect()
                if audio_to_remove:
                    _safe_unlink(self.store.audio_dir / audio_to_remove)
                result = {
                    "channel": ask["channel"],
                    "ask_id": aid,
                    "thread_id": ask["thread_id"],
                    "state": AskState.WITHDRAWN.value,
                    "retracted_segment": seg_id,
                }
            else:
                raise ValueError(f"Panel ask is already {ask['state']}")
        # Invalidate the studio frame as soon as the withdrawal is durable.
        # Local playback cleanup can suspend or be cancelled while the
        # encoder already has decoded audio for that frame.
        self.notify_change(ask["channel"], "panel_withdraw")
        await self.panel_mix.retire(ask["ask_segment_id"])
        if stopped_local:
            await self._apply_local_action(("stop", None))
        return result

    async def close_channel_runtime(self, channel_id: str) -> dict:
        stop_local = False
        async with self._tick_lock:
            ts = float(self.clock())
            self._host_turns.pop(channel_id, None)
            self._reset_host_wait(channel_id)
            self._active_slot_state.pop(channel_id, None)
            for row in self.store.outstanding_shifts(ts):
                if row["channel"] == channel_id:
                    self.store.transition_shift(row["id"], ShiftStatus.SUPERSEDED, now=ts, note="channel_closed")
            self.store.record_channel_closure(channel_id, ts)
            self._observed_shifts.pop(channel_id, None)
            self.store.stop_handoff(channel_id)
            cancelled = self.scripts.cancel_channel_queue(channel_id)
            closed_asks = self.store.close_channel_asks(channel_id, now=ts)
            self.store.cancel_open_standby_offers(channel_id, reason="channel_closed", now=ts)
            cur = self.store.current_segment(channel_id)
            if cur is not None:
                self.store.finish_segment(cur["id"], SegmentStatus.SKIPPED, ts)
                if channel_id == self.local.playing_channel:
                    stop_local = True
            result = {"cancelled_queued": cancelled, "withdrawn_asks": closed_asks}
            drained = self._discard_standby([channel_id])
        if stop_local:
            await self._apply_local_action(("stop", None))
        self.notify_change(None, "channel_config", category="config")
        await drained
        return result

    async def standby_reply(
        self,
        *,
        actor: str | None,
        offer_id: str,
        decision: ReplyDecision,
        consent: bool | None = None,
        text: str | None = None,
        track_id: str | None = None,
        listen_for: str | None = None,
        reason: str | None = None,
        now: float | None = None,
        mark_effect=None,
    ) -> dict:
        ts = float(self.clock()) if now is None else now
        oid = token(offer_id)
        offer = self.store.get_standby_offer(oid)
        if offer is None:
            raise ValueError("Standby offer not found")
        if offer["state"] != StandbyState.OPEN.value:
            raise ValueError(f"Standby offer is already {offer['state']}")
        # Authorize BEFORE any DB state mutation (never let unauthorized callers mutate offer state)
        if actor is not None and actor != offer["relief_host"]:
            raise ValueError(f"Standby offer belongs to '{offer['relief_host']}', not '{actor}'")
        if ts >= float(offer["expires_at"]):
            raise ValueError("Standby offer has expired")

        st = self.config.station
        ch_id = offer["channel"]
        ch = st.channel(ch_id)
        if not ch.enabled:
            raise ValueError(f"Channel '{ch_id}' is disabled")

        if decision == ReplyDecision.DECLINE:
            if consent is True or text is not None or track_id is not None or listen_for is not None:
                raise ValueError("Declining a standby offer must not include consent=true, spoken text, or track_id")
            clean_reason = plain(reason, 160) if reason else "passed"
            ok = self.store.resolve_standby_offer(oid, StandbyState.DECLINED, decline_reason=clean_reason, now=ts)
            if not ok:
                raise ValueError("Standby offer is no longer open")
            if mark_effect is not None:
                mark_effect()
            return {"channel": ch_id, "offer_id": oid, "state": StandbyState.DECLINED.value}

        if consent is not True:
            raise ValueError("Accepting a standby relief offer requires explicit consent=true")
        if not text:
            raise ValueError("Accepted standby relief requires spoken text")
        if self.store.mode() != PlaybackMode.LIVE:
            raise ValueError("Station is not live")

        speaker = offer["relief_host"]
        if not self.standby_current(offer, ts):
            raise ValueError("Standby offer is no longer valid for the current show slot or host")

        def check_music(current: ChannelConfig, at: float) -> None:
            if track_id is None:
                return
            if self.standby_speech_only(current, offer["programme_key"], at):
                raise ValueError("A panel discussion is in progress. Offer a spoken line without a song or decline.")
            self.scripts.check_unreserved(ch_id, track_id, at)

        check_music(ch, ts)
        words, track, clean_listen_for, previous_id = self._prepare_intro(
            ch_id, text, track_id, listen_for, now=ts,
        )
        speaker_name = st.participant_credit(speaker)

        issued = self._programme_key(ch, ts)
        audio_key = f"standby:{oid}:{os.urandom(6).hex()}"

        def eligible():
            at = float(self.clock()) if now is None else now
            latest = self.store.get_standby_offer(oid)
            if not (self.store.mode() == PlaybackMode.LIVE and latest and latest["relief_host"] == speaker
                    and self.standby_current(latest, at, handoff=track is not None)):
                return False
            check_music(self.config.station.channel(ch_id), at)
            self._check_intro(ch_id, track, previous_id, now=at)
            return True

        renderer = self.speaker_voice(speaker) or self.voice
        audio_file, dur = await self.render_speech(
            renderer, speaker, words, key=audio_key, station=st, eligible=eligible,
        )
        post_ts = float(self.clock()) if now is None else now

        track_seg = None
        try:
            st_post = self.config.station
            ch_post = st_post.channel(ch_id)
            if not ch_post.enabled or self.store.mode() != PlaybackMode.LIVE:
                raise ValueError(f"Channel '{ch_id}' is no longer live")
            latest = self.store.get_standby_offer(oid)
            if not latest or not self.standby_current(latest, post_ts):
                raise ValueError("Standby offer is no longer open for this programme or host")
            with self.store.transaction():
                if not audio_file:
                    raise SpeechUnavailable("Standby speech synthesis failed. The offer remains open.")
                check_music(ch_post, post_ts)
                self._check_intro(ch_id, track, previous_id, now=post_ts)
                _, _, end = ch_post.current_show(post_ts, st_post.tz())
                if not self._relief_fits(ch_post, self.current_air(ch_post, post_ts), post_ts, end,
                                         duration=dur, handoff=track is not None):
                    raise NoAirtime("There is no room for this relief break before the handover.")
                voice_seg = self.store.enqueue_segment(
                    channel=ch_id,
                    kind=SegmentKind.VOICE,
                    duration=dur,
                    speaker=speaker,
                    speaker_name=f"{speaker_name} (Standby)",
                    programme_key=issued,
                    is_panel=False,
                    text=words,
                    title=f"{ch_post.name} · Standby Relief",
                    audio_file=audio_file,
                    now=post_ts,
                )
                ok = self.store.resolve_standby_offer(
                    oid, StandbyState.ACCEPTED, accepted_segment_id=voice_seg["id"], now=post_ts
                )
                if not ok:
                    raise ValueError("Standby offer state changed concurrently")
                if track is not None:
                    track_seg = self.store.enqueue_segment(
                        channel=ch_id,
                        kind=SegmentKind.TRACK,
                        duration=float(track["seconds"]),
                        speaker=speaker,
                        speaker_name=f"{speaker_name} (Standby)",
                        programme_key=issued,
                        text=clean_listen_for,
                        title=f"{track['artist']} - {track['title']}",
                        track_id=track["id"],
                        now=post_ts,
                    )
                    self.store.attach_intro(track_seg["id"], voice_seg["id"])
        except BaseException:
            if audio_file:
                _safe_unlink(self.store.audio_dir / audio_file)
            raise

        if mark_effect is not None:
            mark_effect()
        self._forget_mic_wait(ch_id)
        self._idle_since.pop(ch_id, None)
        self._pending_wake_at.pop((ch_id, offer["primary_host"]), None)
        if track_seg is not None and track is not None:
            self._notify_track_queued(track["id"])
        self.notify_change(ch_id, "standby_reply")
        if self.store.mode() == PlaybackMode.LIVE and self._queue_needs_tick(ch_post, post_ts):
            await self.tick(now)

        return {
            "channel": ch_id,
            "offer_id": oid,
            "primary_host": offer["primary_host"],
            "relief_host": speaker,
            "state": StandbyState.ACCEPTED.value,
            "voice_segment": keeper_segment(voice_seg),
            "track_segment": keeper_segment(track_seg) if track_seg else None,
        }

    async def air_newsroom_item(
        self,
        *,
        item: dict | None = None,
        create_spec: dict | None = None,
        verified_source: bool = False,
        actor: str | None,
        consent: bool,
        spoken_text: str | None = None,
        delivery: Delivery | None = None,
        approval: Approval | None = None,
        turn: _Booth | None = None,
        now: float | None = None,
        mark_effect=None,
    ) -> dict:
        if consent is not True:
            raise ValueError("Airing a newsroom bulletin or spot requires explicit consent=true")
        if (item is None) == (create_spec is None):
            raise ValueError("Provide either item or create_spec")
        src = item if item is not None else create_spec
        assert src is not None
        kind = NewsroomKind(src["kind"])
        if kind not in (NewsroomKind.BULLETIN, NewsroomKind.SPOT):
            raise ValueError(f"Only newsroom bulletin or spot items may be aired live (got '{kind.value}')")
        if item is not None and item["status"] not in (NewsroomStatus.PENDING.value, NewsroomStatus.APPROVED.value):
            raise ValueError(f"Newsroom item is already '{item['status']}'")

        ts = float(self.clock()) if now is None else now
        st = self.config.station
        ch = st.channel(src["channel"])
        if not ch.enabled:
            raise ValueError(f"Channel '{ch.id}' is disabled")
        if self.store.mode() != PlaybackMode.LIVE:
            raise ValueError("Station is not live")
        if actor is not None and not st.is_newsroom(actor):
            self._check_host_authority(st, ch, actor, ts)

        issued = self._programme_key(ch, ts)
        if issued is None:
            raise ValueError("Channel is off schedule")
        src = selected_article(self, src, ts, allow_stored=approval is not None)
        if src is None:
            raise ValueError("The original feed is no longer available")
        source = src.get("source")
        expires = self.store.news_deadline({**src, "created_at": src.get("created_at", ts)})
        words = spoken(spoken_text or src.get("spoken_text") or src["body"], 480)
        if source:
            if not verified_source or not spoken_text or words in (src["body"], src["title"]):
                raise ValueError("Read the linked source, confirm verified_source and supply original spoken_text")
            if source["published_at"] > ts:
                raise RetryableRefusal("publication_in_future", "Publication is in the future")
        if expires is not None and ts >= expires:
            raise ValueError("This bulletin has expired")
        speaker = actor or "station"
        speaker_name = st.participant_credit(speaker) if actor else st.name

        if approval is None:
            if delivery is None:
                delivery = st.script_delivery if actor else Delivery.AD_LIB
            if delivery == Delivery.SCRIPTED:
                draft = self.scripts.submit_newsroom(actor, src, words, ts, verified_source=verified_source)
                if mark_effect:
                    mark_effect()
                return draft
            if item:
                self.scripts.check_newsroom_available(item["id"])
            # Direct news can render alongside the host.
            turn = self._side_turn(ch.id)
        elif turn is None:
            raise ValueError("The reviewed newsroom recording is unavailable")

        def check_bulletin(at: float, *, duration: float | None = None):
            # Provider changes are read-only. Select and record the final source only
            # when the finished recording is admitted inside the playout transaction.
            self._check_turn(ch.id, turn)
            station = self.config.station
            channel = station.channel(ch.id)
            if not channel.enabled or self.store.mode() != PlaybackMode.LIVE:
                raise ValueError(f"Channel '{ch.id}' is no longer live")
            if self._programme_key(channel, at) != issued:
                raise RetryableRefusal(
                    "programme_changed",
                    "Missing newsroom audio or programme changed during synthesis",
                )
            if actor and actor in self.busy_hosts(station, at, ch.id):
                raise ValueError("Newsroom presenter is busy on another channel")
            if actor is not None and not station.is_newsroom(actor):
                if st.is_newsroom(actor):
                    raise ValueError("Newsroom assignment was withdrawn")
                self._check_host_authority(station, channel, actor, at)

            credit, deadline = src.get("source"), expires
            if item is not None:
                latest = self.store.get_newsroom_item(item["id"])
                if (not latest or latest["status"] not in (NewsroomStatus.PENDING, NewsroomStatus.APPROVED)
                        or self.store.wire_edition(latest) != self.store.wire_edition(item)):
                    raise RetryableRefusal(
                        "newsroom_changed",
                        "The newsroom item or its edition changed during synthesis",
                    )
                latest = selected_article(self, latest, at, allow_stored=True, commit=duration is not None)
                if latest is None:
                    raise RetryableRefusal(
                        "newsroom_changed",
                        "The original feed was removed during synthesis",
                    )
                credit, deadline = latest.get("source"), self.store.news_deadline(latest)
                if credit and credit["published_at"] > at:
                    raise RetryableRefusal("publication_in_future", "Publication is in the future")
                if approval is None:
                    self.scripts.check_newsroom_available(item["id"])
            reclaim = turn.fill_id if approval is not None else None
            if deadline is not None or channel.shows:
                active = self.current_air(channel, at)
                # Bulletins can render beside the host. Recheck the actual song
                # at admission without changing the host's turn.
                if (actor and kind == NewsroomKind.BULLETIN and active and self._is_reading_song(active)
                        and (slot := channel.current_show(at, station.tz())[0]) and slot.format is SlotFormat.HOSTED
                        and not self.store.next_queued(channel.id)):
                    reclaim = active["id"]
                    active = None
                earliest = self.music.next_handoff(active, at)
                length = max(1.0, duration or 0)
                limit = min(math.inf if deadline is None else deadline,
                            channel.current_show(at, station.tz())[2] if channel.shows else math.inf)
                if earliest + self.store.reserved_seconds(ch.id) + length > limit:
                    raise NoAirtime("Bulletin cannot finish before its deadline",
                                    too_long=duration is not None and at + length > limit)
            return channel, credit, reclaim

        def eligible():
            at = float(self.clock()) if now is None else now
            check_bulletin(at)
            if approval is not None:
                self.scripts.check_approval(approval, at)
            return True

        audio_key = f"newsroom:{src.get('id', 'new')}:{os.urandom(6).hex()}"
        seg_kind = SegmentKind.SPOT if kind == NewsroomKind.SPOT else SegmentKind.VOICE
        if kind == NewsroomKind.SPOT and callable(getattr(type(self.voice), "synthesize_spot", None)):
            # Single-provider adapters predate the between-provider check.
            options = {}
            if type(self.voice).synthesize_spot is VoiceSynthesizer.synthesize_spot:
                options["eligible"] = eligible
            else:
                eligible()
            audio_file, dur = await self.voice.synthesize_spot(
                speaker, words, key=audio_key, language=st.language, kind="promo", mood="bright", **options,
            )
        else:
            personal = self.speaker_voice(speaker) if kind == NewsroomKind.BULLETIN else None
            audio_file, dur = await self.render_speech(
                personal or self.voice, speaker, words, key=audio_key, station=st, eligible=eligible,
            )
        post_ts = float(self.clock()) if now is None else now

        try:
            if not audio_file:
                raise SpeechUnavailable("Speech synthesis unavailable. The bulletin was not queued.")
            with self.store.transaction():
                ch_post, source, reclaim = check_bulletin(post_ts, duration=dur)
                seg = self.store.enqueue_segment(
                    channel=ch.id,
                    kind=seg_kind,
                    programme_key=issued,
                    duration=dur,
                    speaker=speaker,
                    speaker_name=speaker_name,
                    text=words,
                    title=source["publisher"] if source else src["title"],
                    audio_file=audio_file,
                    now=post_ts,
                )
                if approval is not None:
                    self.scripts.commit(approval, seg, None, post_ts)
                    updated = item
                elif create_spec is not None:
                    updated = self.store.create_newsroom_item(
                        channel=ch.id,
                        kind=kind,
                        author=create_spec["author"],
                        title=create_spec["title"],
                        body=create_spec["body"],
                        spoken_text=words,
                        priority=int(create_spec.get("priority", 2)),
                        status=NewsroomStatus.QUEUED,
                        handled_by=actor or "operator",
                        aired_segment_id=seg["id"],
                        now=ts,
                    )
                else:
                    assert item is not None
                    updated = self.store.update_newsroom_item(
                        item["id"],
                        status=NewsroomStatus.QUEUED,
                        handled_by=actor or "operator",
                        aired_segment_id=seg["id"],
                        now=post_ts,
                    )
                    if updated is None:
                        raise ValueError("Newsroom item was already queued, aired or dismissed")
                    self.store.record_news_script(item["id"], words, post_ts)
                takeover = self._reclaim_fill(ch_post, reclaim, post_ts)
        except BaseException:
            if audio_file:
                _safe_unlink(self.store.audio_dir / audio_file)
            raise

        if mark_effect is not None:
            mark_effect()
        self.notify_change(ch.id, "newsroom_air")
        if takeover:
            await self._play_takeover(takeover)
        if self.store.mode() == PlaybackMode.LIVE and self._queue_needs_tick(ch_post, post_ts):
            await self.tick(now)
        return {"item": self.store.get_newsroom_item(updated["id"]) if updated else None,
                "segment": keeper_segment(self.store.get_segment(seg["id"]))}

    def notify_listener_request(self, channel_id: str, req: dict, now: float | None = None):
        ts = float(self.clock()) if now is None else now
        st = self.config.station
        ch = st.channel(channel_id)
        host, _, _, _ = self.effective_host(ch, ts, st.tz())
        self.store.enqueue_signal(
            binding=self._requests_binding(host),
            kind=SignalKind.LISTENER_REQUEST,
            payload={"channel": ch.id, "request_id": req["id"], "host": host},
            dedup_key=f"req:{ch.id}:{req['id']}",
            coalesce_key=f"requests:{ch.id}",
            now=ts,
        )

    def public_channel_schedule(self, ch: ChannelConfig, now: float | None = None) -> list[dict]:
        """Single SSOT public schedule projection reflecting active/committed shift overrides."""
        ts = float(self.clock()) if now is None else now
        st = self.config.station
        return self.schedule(ch, ts, st)

    def next_station_voice(
        self, ch: ChannelConfig, st: StationConfig, now: float, current: dict,
    ) -> tuple[str, str] | None:
        """An opaque buffering hint. This never reserves a place in the queue."""
        boundary = current["ends_at"]
        if (hint := self._break_upcoming.get(ch.id)) is not None:
            if ((hint.after, hint.boundary, hint.programme) != (current["id"], boundary, self._programme_key(ch, now))
                    or (self.stage_active_fn and self.stage_active_fn(ch.id, now))):
                return None
            match hint.step:
                case ChapterAd(clip):
                    return hint.segment_id, clip.filename
                case ChapterSignal(cue):
                    return hint.segment_id, cue.filename
                case SongReady(pick, audio_file):
                    return None if pick.track_id in st.unavailable_youtube_embeds else (hint.segment_id, audio_file)
                case _:
                    assert_never(hint.step)
        if (reading := self._reading_upcoming.get(ch.id)) is not None:
            if (reading.after != current["id"] or reading.boundary != boundary
                    or reading.programme != self._programme_key(ch, now)
                    or self.readings is None or reading.cue.book not in self.readings.books
                    or (self.stage_active_fn and self.stage_active_fn(ch.id, now))):
                return None
            return reading.segment_id, reading.cue.piece.filename
        if self.uses_station_breaks:
            plan = self.breaks.upcoming.get(ch.id) if self.breaks else None
            if (not plan or plan.after != current["id"] or plan.boundary != boundary
                    or self.breaks.suspended or plan.programme != self._programme_key(ch, now)
                    or plan.station_revision != st.revision or plan.notice_repeat_seconds != st.notice_repeat_seconds
                    or self.store.count_open_panel_asks(ch.id)
                    or (self.stage_active_fn and self.stage_active_fn(ch.id, now))):
                return None
            rotation = plan.clip.rotation
            if rotation.kind == "handover" and not self.breaks.available(plan.clip.filename):
                return None
            if ((rotation.minute is not None or rotation.kind in {"weather", "traffic", "reserve"})
                    and self.listener_has_priority(ch, now, for_fill=True)):
                return None
            if rotation.kind in {"weather", "traffic", "reserve"} and not self._report_current(ch.id, plan):
                return None
            return plan.segment_id, plan.clip.filename
        buffer = self._standby.get(ch.id)
        if not buffer or not buffer.spot or buffer.spot_streak >= st.max_consecutive_spots:
            return None
        ready = buffer.spot
        if (ready.spot not in self.config.spots or ready.language != st.language
                or (buffer.spot_streak and (buffer.track or buffer.alternate))
                or self.store.count_open_panel_asks(ch.id)
                or (self.stage_active_fn and self.stage_active_fn(ch.id, now))):
            return None
        show, _, end = ch.current_show(now, st.tz())
        if ch.shows and (not show or boundary + ready.duration > end):
            return None
        return ready.segment_id, ready.audio_file

    def _ending_voice(self, ch: ChannelConfig, now: float, *, observe: bool) -> str | None:
        # The public interval can end before the playout tick closes the
        # row. Never label it finished, publish a URL, or advance the clock.
        line = self.store.current_segment(ch.id)
        if (line and line["kind"] == SegmentKind.VOICE
                and line["started_at"] is not None and line["ends_at"] is not None
                and line["started_at"] < line["ends_at"] <= now
                and self._audio_ready(line, observe=observe)
                and self._matches_programme(line, ch, self._programme_key(ch, now), now, observe=observe)):
            return line["id"]
        return None

    def public_on_air(self, channel_id: str, now: float | None = None, *, observe: bool = False) -> dict:
        """Video observes eligibility without repairing audio or committing a cut."""
        ts = float(self.clock()) if now is None else now
        st = self.config.station
        ch = st.channel(channel_id)
        tz = st.tz()
        show, slot_start, slot_end = ch.current_show(ts, tz)
        eff_host, _, _, _ = self.effective_host(ch, ts, tz)
        mode = self.store.mode()
        cur = self.current_air(ch, ts, observe=observe)
        queued = self.queued_air(ch, ts, limit=5)

        has_schedule = bool(ch.shows)
        on_schedule = (show is not None) if has_schedule else True
        next_show = next(iter(self.schedule(ch, ts, st)), None) if show is None else None

        if mode != PlaybackMode.LIVE or not ch.enabled:
            state = "off"
            playing = None
        elif cur is None:
            state = "off_schedule" if (has_schedule and not on_schedule) else "waiting"
            playing = None
        else:
            state = "live"
            started = float(cur["started_at"] or ts)
            ends = float(cur["ends_at"] or (started + float(cur["duration"])))
            elapsed = max(0.0, ts - started)
            remaining = max(0.0, ends - ts)
            seg_role = self.store.segment_role(cur["id"])
            playing = {
                "id": cur["id"],
                "channel": ch.id,
                "kind": cur["kind"],
                "speaker": cur["speaker_name"] or st.participant_credit(cur["speaker"]),
                "is_panel": bool(cur["is_panel"]),
                "is_standby": seg_role == "standby",
                "is_newsroom": seg_role == "newsroom",
                "source": self.store.bulletin_source(cur["id"]) if seg_role == "newsroom" else None,
                "title": cur["title"],
                "text": cur["text"],
                "started_at": started,
                "ends_at": ends,
                "duration": max(0.0, ends - started),
                "elapsed": elapsed,
                "remaining": remaining,
                "audio_url": f"/voice/{cur['audio_file']}" if cur.get("audio_file") else None,
                "track": public_track(cur.get("track")),
                "music_after": self.store.music_offset(cur) if cur["kind"] == SegmentKind.SPOT else None,
            }
            if cue := self.music.library.get(cur.get("audio_file")):
                playing["programme_music"] = {"kind": cue.kind.value, **(
                    {"talk_at": cue.timing.talk_at} if isinstance(cue.timing, Opening)
                    else {"beat_seconds": cue.timing.beat})}
            if bulletin := self.weather.playing(cur, ts):
                playing["weather"] = bulletin.on_air()
            if clip := self.panel_mix.scheduled(cur, ts):
                cue = {"at_ms": clip.cue.at_ms, "duration": clip.seconds}
                opens = started + clip.cue.at_ms / 1000
                if ts >= opens + clip.seconds:
                    # A slow receiver may still be finishing authorized audio.
                    # Only withdrawal removes the cue while the host continues.
                    cue["window_closed"] = True
                elif ts >= opens:
                    cue.update(speaker=clip.credit, text=clip.cue.text, audio_url=f"/voice/{clip.filename}")
                playing["backchannel"] = cue

        if show is not None and show.format is SlotFormat.READING:
            # The station itself presents a reading.
            public_show = show.to_public(slot_start, slot_end, st.credits)
            show_payload = {**public_show, "credit": public_show["credit"] or st.name}
        elif show is not None:
            show_payload = {
                **show.to_public(slot_start, slot_end, st.credits),
                **(
                    {"credit": st.participant_credit(eff_host) if eff_host else None}
                    if eff_host != show.host else {}
                ),
            }
        elif has_schedule:
            show_payload = None
        elif eff_host or ch.default_host:
            show_payload = {
                "start": slot_start, "end": slot_end, "title": ch.name,
                "credit": st.participant_credit(eff_host) if eff_host else None,
            }
        else:
            show_payload = None

        report = self.briefs.on_air(ch, slot_start, eff_host, ts, cur) if show and state != "off" else None
        ending = self._ending_voice(ch, ts, observe=observe) if state == "waiting" else None
        return {
            "channel": {
                "id": ch.id,
                "name": ch.name,
                "frequency": ch.frequency,
                "description": ch.description,
                "enabled": ch.enabled,
                "dynamic": ch.dynamic,
                "schedule_mode": ch.schedule_mode(),
                "on_schedule": on_schedule,
            },
            "state": state,
            "mode": mode.value,
            "now": ts,
            "show": show_payload,
            "next_show": next_show,
            "playing": playing,
            **({"report_excerpt": report} if report else {}),
            **({"ending_voice_id": ending} if ending else {}),
            "finished_voice_ids": self.store.finished_voice_ids(ch.id) if state != "off" else [],
            "up_next": [
                {
                    "id": s["id"],
                    "kind": s["kind"],
                    "speaker": s["speaker_name"] or st.participant_credit(s["speaker"]),
                    "title": s["title"],
                    "duration": float(s["duration"]),
                }
                for s in queued
                if not s["is_panel"] or self.store.reply_origin_current(s["id"], ts, starting=True)
            ],
            "reactions": self.store.reaction_counts(ch.id, slot_start),
        }

    async def control(
        self,
        *,
        actor: str | None,
        command: ControlCommand,
        channel: str | None = None,
        now: float | None = None,
        mark_effect=None,
    ) -> dict:
        # Station-wide PAUSE/RESUME impacts all channels and rehearsal mode -> operator-only
        if command in (ControlCommand.PAUSE, ControlCommand.RESUME) and actor is not None:
            raise ValueError("Station-wide pause and resume require operator authority")

        local_action: tuple[str, dict | None] | None = None
        result: dict | None = None
        drained = None
        async with self._tick_lock:
            ts = float(self.clock()) if now is None else now
            st = self.config.station
            ch = self._resolve_channel(channel, actor, ts)
            self._check_host_authority(st, ch, actor, ts)
            if mark_effect is not None:
                mark_effect()
            if command == ControlCommand.PAUSE:
                self.store.set_mode(PlaybackMode.OFF, now=ts)
                self._spot_streak.clear()
                self._programme_tick_at.clear()
                self._clear_channel_wakes(None)
                for station_ch in st.channels:
                    self._reset_host_wait(station_ch.id)
                    self.store.cancel_open_standby_offers(station_ch.id, reason="paused", now=ts)
                drained = self._discard_standby(list(self._standby))
                local_action = ("stop", None)
                result = {"channel": ch.id, "mode": PlaybackMode.OFF.value}
            elif command == ControlCommand.RESUME:
                self.store.set_mode(PlaybackMode.LIVE)
                local_action = await self._tick_locked(now)
                result = {"channel": ch.id, "mode": PlaybackMode.LIVE.value}
            elif command == ControlCommand.SKIP:
                cur = self.store.current_segment(ch.id)
                if cur is not None:
                    # An explicit skip passes a reading; a pause or stop reads it again.
                    self.store.finish_segment(cur["id"], SegmentStatus.SKIPPED, ts, reading_end=ReadingEnd.SKIPPED)
                    if ch.id == self.local.playing_channel:
                        local_action = ("stop", None)
                tick_action = await self._tick_locked(now)
                if tick_action is not None:
                    local_action = tick_action
                result = {"channel": ch.id, "skipped": cur["id"] if cur else None}
            elif command == ControlCommand.STOP:
                self._host_turns.pop(ch.id, None)
                ts = float(self.clock()) if now is None else now
                with self.store.transaction():
                    self.store.set_meta(f"stopped_at:{ch.id}", str(ts))
                    self.store.stop_handoff(ch.id)
                    cancelled = self.scripts.cancel_channel_queue(ch.id)
                    self.store.close_channel_asks(ch.id, reason="stopped", now=ts)
                    self.store.cancel_open_standby_offers(ch.id, reason="stopped", now=ts)
                    cur = self.store.current_segment(ch.id)
                    if cur is not None:
                        self.store.finish_segment(cur["id"], SegmentStatus.SKIPPED, ts)
                        if ch.id == self.local.playing_channel:
                            local_action = ("stop", None)
                self._reset_host_wait(ch.id)
                result = {"channel": ch.id, "stopped": cur["id"] if cur else None, "cancelled_queued": cancelled}
                # A panel or relief renderer may resume while standby drains.
                # Close its invitation before yielding to another producer.
                drained = self._discard_standby([ch.id])
        if result is None:
            raise ValueError(f"Unknown control command: {command}")
        await self._apply_local_action(local_action)
        self.notify_change(
            None if command in (ControlCommand.PAUSE, ControlCommand.RESUME) else ch.id,
            f"control:{command.value}",
            category="config",
        )
        if drained is not None:
            await drained
        return result
