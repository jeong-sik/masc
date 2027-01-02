"""Multi-channel broadcast clock, panel dialogue orchestrator, and local playback engine.

Each enabled channel runs its own independent air timeline, queue, pre-break
wake clock, idle spot fallback, and panel threads. Local Mac audio output (when
enabled) monitors one selected channel (`local_channel`) without interfering
with concurrent web streams.
"""

from __future__ import annotations

import asyncio
import logging
import secrets
import subprocess as subprocess
import time
from collections.abc import Callable
from contextvars import ContextVar
from typing import TYPE_CHECKING

from air_breaks import AirBreaksMixin
from air_live_actions import AirLiveActionsMixin
from air_playback import (
    THREAD_HISTORY_TURNS,
    LocalPlayback,
)
from air_playback import (
    HeadCut as HeadCut,
)
from air_playback import (
    _Booth as _Booth,
)
from air_playback import (
    _PanelWindow as _PanelWindow,
)
from air_playback import (
    _safe_unlink as _safe_unlink,
)
from air_playout import AirPlayoutMixin, IdleCallReason, _IdleCall
from air_shifts import AirShiftsMixin
from air_signals import AirSignalsMixin
from chapter_break import PreparedStep
from editorial import Preview
from media_vault import MediaVault
from models import (
    AIR_TICK_SECONDS,
    HANDOVER_SECONDS,
    STANDALONE_ROSTER,
    ChannelConfig,
    LiveConfig,
    PlaybackMode,
    PresenterReview,
    SegmentKind,
    StationConfig,
)
from news_wire import PublisherPreviews
from panel_mix import PanelMix
from patchbay_signal import Audience
from programme_briefs import ProgrammeBriefs
from programme_music import ProgrammeMusic
from quiet_air import QuietAir
from reading_clock import PreparedReading, SongPlan
from readings import Readings
from reserve_music import MusicReserve
from script_desk import ScriptDesk
from show_songs import ShowSongs
from standby import Standby
from station_breaks import StationBreaks
from store import RadioStore
from traffic import TrafficDesk
from voice import DialogueChime, DialogueVoices, HandoverTone, VoiceSynthesizer
from weather_desk import WeatherDesk

if TYPE_CHECKING:
    from clock_decider import Decider
    from clock_model import SongEnding
    from song_cards import SongCards

LOG = logging.getLogger("radio.air")

__all__ = [
    "AIR_TICK_SECONDS",
    "AirEngine",
    "HANDOVER_SECONDS",
    "LOG",
    "LocalPlayback",
    "THREAD_HISTORY_TURNS",
]


class AirEngine(
    AirSignalsMixin,
    AirShiftsMixin,
    AirPlayoutMixin,
    AirBreaksMixin,
    AirLiveActionsMixin,
):
    def __init__(
        self,
        store: RadioStore,
        config: LiveConfig,
        voice: VoiceSynthesizer,
        *,
        dialogue_voice: DialogueVoices | VoiceSynthesizer | None = None,
        dialogue_chime: DialogueChime | None = None,
        prepare_panel: bool = False,
        local_playback: LocalPlayback | None = None,
        local_channel: str | None = None,
        wired_outputs: set[str] | None = None,
        presenter_review: PresenterReview = PresenterReview.INVITATION,
        installation: str = "radio",
        companion: str = "masc-addon-worker",
        stage_active_fn=None,
        vault: MediaVault | None = None,
        clock=None,
        on_track_queued: Callable[[str], None] | None = None,
    ):
        self.store = store
        self.config = config
        self.voice = voice
        self.dialogue_voice = dialogue_voice
        self.dialogue_chime = dialogue_chime
        self.handover_tone: HandoverTone | None = None
        self.prepare_panel = prepare_panel
        self.local = local_playback or LocalPlayback(enabled=False)
        self.panel_mix = PanelMix(self, LocalPlayback(enabled=self.local.enabled))
        self._local_channel_override = local_channel
        self.wired_outputs: set[str] = set(wired_outputs or set())
        self.store.configure_returns(self.config.station, self.wired_outputs)
        self.stage_active_fn = stage_active_fn
        self.vault = vault
        self._on_track_queued = on_track_queued
        self._incarnation = ContextVar("radio_controller", default=secrets.token_hex())
        self.clock = time.time if clock is None else clock
        # In production the writer reads the time after acquiring its database lock.
        self.audience = Audience(companion, store.state_dir, config.station_path or STANDALONE_ROSTER,
                                 None if clock is None else lambda: self.clock())
        self.installation = installation
        self.briefs = ProgrammeBriefs(self)
        self.show_songs = ShowSongs(self)
        self.scripts = ScriptDesk(self, installation, presenter_review=presenter_review)
        self._tick_lock = asyncio.Lock()
        self._next_tick_done: asyncio.Event | None = None
        self._host_turns: dict[str, _Booth] = {}
        self._shutting_down = False

        # Per-channel runtime clocks & spot guards
        self.music = ProgrammeMusic(config, store)
        self.breaks: StationBreaks | None = None
        # The approved reading list. Without one a reading programme airs station clips.
        self._readings: Readings | None = None
        # The last load failed or could not measure a recording; the worker
        # reads the list again every 30 seconds.
        self.readings_error = False
        # A listed recording has no playback copy; the worker checks the list again,
        # which installs the copy from its master or refuses the book.
        self.readings_stale = False
        self._reading_upcoming: dict[str, PreparedReading] = {}
        # The song that closes each channel's chapter (RFC #60115 §3). Kept in memory: a restart
        # reads from the playout history how far the break has come and chooses the song again.
        self._reading_songs: dict[str, SongPlan] = {}
        # Set by --decide to time a presenter's song around booked clips (RFC #60381 §3.6).
        self.decider: Decider | None = None
        # Clip selection and the song start share one answer per queue item and instant.
        self._song_endings: dict[str, tuple[str, float, SongEnding | None]] = {}
        # Set by the worker when the station has a data directory to keep the answers in.
        self.song_cards: SongCards | None = None
        self._song_tasks: dict[str, asyncio.Task[None]] = {}
        # The break's next recording, for the receivers to buffer.
        self._break_upcoming: dict[str, PreparedStep] = {}
        self.weather = WeatherDesk(program=companion)
        self.traffic = TrafficDesk(program=companion)
        self.news_program = companion
        self.reserve = MusicReserve(config.data_dir)
        self._updated_reports: set[str] = set()
        self._spot_streak: dict[str, int] = {}
        # Remember an opted-in reel across restarts. A missing file is not
        # authorization to resume the generic catalogue or old commercials.
        self.breaks_error = store.station_reel_required()
        self.calendar_preview: Preview | None = None
        self.calendar_mode: PlaybackMode | None = None
        self.publisher_previews = PublisherPreviews(companion)
        self.news_updates: dict[str, dict] = {}
        self.news_refresh_generation = 0
        self.news_feeds: dict[str, tuple[str, ...]] | None = None
        self.news_config_error = False
        self._programme_keys: dict[str, str] = {}
        self._observed_shifts: dict[str, tuple[str, str]] = {}
        self._idle_since: dict[str, float] = {}
        self.quiet = QuietAir()
        self._notice_miss: dict[str, float] = {}
        self._standby: dict[str, Standby] = {}
        self._next_boundary: float | None = None
        self._station_intros: dict[str, tuple[str, str | None]] = {}
        self._heard_songs: dict[str, str] = {}
        self._last_break_key: dict[str, str] = {}
        self._last_idle_call: dict[str, _IdleCall] = {}
        self._last_shift_start_key: dict[str, str] = {}
        self._last_shift_closing_key: dict[str, str] = {}
        self._roster: StationConfig | None = None
        self._last_retire: float = 0.0
        self._last_news_check = 0.0

        # Real-time telemetry, adaptive host-latency lookahead, mid-window reminders, and SSE hooks
        self._started_at: float = float(self.clock())
        self._last_tick_at: float | None = None
        self._programme_tick_at: dict[str, float] = {}
        self._earlier_boundary = asyncio.Event()
        self._last_tick_ms: float = 0.0
        self._host_latency_ema: dict[str, float] = {}
        self._last_host_latency: dict[str, float] = {}
        self._pending_wake_at: dict[tuple[str, str], tuple[int, float]] = {}
        self._pre_break_sent: dict[str, tuple[str, float]] = {}
        self._reminder_sent_key: dict[str, str] = {}
        self._host_silent_since: dict[str, tuple[str, str | None, float]] = {}
        self._saved_mic_waits: set[str] = set()
        self._active_slot_state: dict[str, tuple[str | None, str | None]] = {}
        self._change_listeners: list = []

    def add_change_listener(self, callback) -> None:
        if callback not in self._change_listeners:
            self._change_listeners.append(callback)

    def remove_change_listener(self, callback) -> None:
        try:
            self._change_listeners.remove(callback)
        except ValueError:
            pass

    def notify_change(
        self,
        channel_id: str | None,
        reason: str,
        *,
        category: str = "playback",
        data: dict | None = None,
    ) -> None:
        for cb in list(self._change_listeners):
            try:
                cb(channel_id, reason, category, data)
            except Exception:
                pass

    def _clear_channel_wakes(self, channel_id: str | None = None) -> None:
        if channel_id is None:
            self._pending_wake_at.clear()
            return
        for key in [k for k in self._pending_wake_at if k[0] == channel_id]:
            self._pending_wake_at.pop(key, None)

    def _reset_host_wait(self, channel_id: str) -> None:
        """Forget deadlines and reminders from the previous turn at the microphone."""
        self._idle_since.pop(channel_id, None)
        self._notice_miss.pop(channel_id, None)
        self._clear_host_deadlines(channel_id)

    def _clear_host_deadlines(self, channel_id: str) -> None:
        # Station fill uses _idle_since even when no host response is due.
        self._last_idle_call.pop(channel_id, None)
        self._last_break_key.pop(channel_id, None)
        self._pre_break_sent.pop(channel_id, None)
        self._reminder_sent_key.pop(channel_id, None)
        self._forget_mic_wait(channel_id)
        self._clear_channel_wakes(channel_id)

    def _forget_mic_wait(self, channel: str):
        self._host_silent_since.pop(channel, None)
        if channel in self._saved_mic_waits:
            self.store.clear_mic_wait(channel)
            self._saved_mic_waits.discard(channel)

    def _remember_mic_wait(self, channel: str, segment: str):
        host, programme, since = self._host_silent_since[channel]
        if programme:
            scope = self.scripts.host_call_key(channel, host, f"{host}:{programme}")
            self.store.save_mic_wait(channel, scope, segment, since)
            self._saved_mic_waits.add(channel)

    def _recover_mic_wait(self, ch: ChannelConfig, now: float):
        host, _, start, _ = self.effective_host(ch, now, self.config.station.tz())
        programme = self._programme_key(ch, now)
        # The presenter may still withdraw a scheduled bulletin. Only an
        # actual reading returns the microphone, handled in _queued_start.
        if host and programme and self.store.only_queued_bulletins(ch.id):
            scope = self.scripts.host_call_key(ch.id, host, f"{host}:{programme}")
            since = self.store.mic_wait(ch.id, scope, programme, now)
            if since is not None:
                self._host_silent_since[ch.id] = (host, programme, since)
                self._pending_wake_at[(ch.id, host)] = (start, since)
                self._saved_mic_waits.add(ch.id)
                return
        self.store.clear_mic_wait(ch.id)

    def awaiting_after_song(self, channel: str, current: dict) -> bool:
        return channel in self._saved_mic_waits and current["kind"] == SegmentKind.SPOT

    def host_copy_submitted(self, channel_id: str, host: str, now: float) -> None:
        station = self.config.station
        active, _, start, _ = self.effective_host(station.channel(channel_id), now, station.tz())
        if active == host:
            self.record_host_response(channel_id, host, now, slot_start=start)
            self._clear_host_deadlines(channel_id)

    def stage_started(self, channel_id: str, now: float) -> None:
        self._reset_host_wait(channel_id)
        self.store.cancel_open_standby_offers(channel_id, reason="stage_active", now=now)

    def record_host_response(
        self,
        channel_id: str,
        host: str | None,
        now: float,
        *,
        slot_start: int | None = None,
    ) -> float | None:
        if not host:
            return None
        key = (channel_id, host)
        rec = self._pending_wake_at.pop(key, None)
        if rec is None:
            return None
        wake_slot, sent_at = rec
        if slot_start is not None and wake_slot != slot_start:
            return None
        st = self.config.station
        raw_elapsed = float(now) - float(sent_at)
        max_sample_age = float(max(st.max_pre_break_seconds, st.pre_break_seconds)) + 300.0
        if raw_elapsed < 0.0 or raw_elapsed > max_sample_age:
            return None
        elapsed = max(1.0, min(300.0, raw_elapsed))
        prev = self._host_latency_ema.get(host)
        ema = elapsed if prev is None else (0.35 * elapsed + 0.65 * prev)
        self._host_latency_ema[host] = round(ema, 2)
        self._last_host_latency[host] = round(elapsed, 2)
        return self._host_latency_ema[host]

    def adaptive_pre_break_seconds(self, host: str | None, st: StationConfig) -> float:
        base = float(st.pre_break_seconds)
        ceiling = float(max(st.pre_break_seconds, st.max_pre_break_seconds))
        if host and host in self._host_latency_ema:
            return round(min(ceiling, max(base, self._host_latency_ema[host] + 45.0)), 2)
        return base

    def heartbeat_summary(self, now: float | None = None) -> dict:
        ts = float(self.clock()) if now is None else now
        hb_age = round(max(0.0, ts - self._last_tick_at), 2) if self._last_tick_at is not None else None
        started_age = round(max(0.0, ts - self._started_at), 2)
        return {
            "heartbeat_at": self._last_tick_at,
            "heartbeat_age_s": hb_age,
            "started_age_s": started_age,
            "last_tick_ms": round(self._last_tick_ms, 2),
        }

    def realtime_status(self, now: float | None = None, *, station: StationConfig | None = None) -> dict:
        ts = float(self.clock()) if now is None else now
        st = station if station is not None else self.config.station
        tz = st.tz()
        hb = self.heartbeat_summary(ts)
        ch_metrics: dict[str, dict] = {}
        for ch in st.channels:
            if not ch.enabled:
                continue
            active_host, _, _, _ = self.effective_host(ch, ts, tz)
            idle_at = self._idle_since.get(ch.id)
            pre_sent = self._pre_break_sent.get(ch.id)
            ch_metrics[ch.id] = {
                "adaptive_pre_break_seconds": self.adaptive_pre_break_seconds(active_host, st),
                "idle_seconds": round(max(0.0, ts - idle_at), 2) if idle_at is not None else 0.0,
                "reminder_sent": bool(pre_sent and self._reminder_sent_key.get(ch.id) == f"reminder:{ch.id}:{pre_sent[0]}"),
                "standby_offer_open": bool(self.standby_offers(ts, channel=ch.id, limit=1)),
            }
        return {
            "heartbeat_at": hb["heartbeat_at"],
            "heartbeat_age_s": hb["heartbeat_age_s"],
            "last_tick_ms": hb["last_tick_ms"],
            "host_latency_ema": dict(self._host_latency_ema),
            "last_host_latency": dict(self._last_host_latency),
            "channels": ch_metrics,
        }

    @property
    def local_channel(self) -> str:
        st = self.config.station
        if self._local_channel_override:
            return self._local_channel_override
        for ch in st.channels:
            if ch.enabled:
                return ch.id
        return st.channels[0].id if st.channels else "main"

    @staticmethod
    def _air_tick_seconds() -> float:
        return AIR_TICK_SECONDS
