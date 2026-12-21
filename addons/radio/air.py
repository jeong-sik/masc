"""Multi-channel broadcast clock, panel dialogue orchestrator, and local playback engine.

Each enabled channel runs its own independent air timeline, queue, pre-break
wake clock, idle spot fallback, and panel threads. Local Mac audio output (when
enabled) monitors one selected channel (`local_channel`) without interfering
with concurrent web streams.
"""

from __future__ import annotations

import asyncio
from collections.abc import Callable, Iterator, Sequence
from contextlib import asynccontextmanager, contextmanager, nullcontext
from contextvars import ContextVar
from dataclasses import dataclass, field, replace
from datetime import datetime
from enum import Enum, auto
import inspect
from itertools import pairwise
import json
import logging
import math
import os
from pathlib import Path
import re
import secrets
import shutil
import subprocess
import threading
import sqlite3
import time
from typing import TYPE_CHECKING, assert_never

import reserve_desk
from inputs import Refusal
from media_vault import MediaVault
from editorial import Preview, awaiting_refresh, editorial_current
from models import (
    AIR_TICK_SECONDS,
    HANDOVER_SECONDS,
    LIVE_QUEUE,
    AskState,
    BreakState,
    ChannelConfig,
    ControlCommand,
    Delivery,
    FillSource,
    LiveConfig,
    NewsroomKind,
    NewsroomStatus,
    PanelQueue,
    PlayPurpose,
    PlaybackMode,
    ReplyDecision,
    ReportUse,
    RequestStatus,
    SegmentKind,
    SegmentStatus,
    ShiftStatus,
    SignalKind,
    ShowSlot,
    SlotFormat,
    StandbyState,
    StationConfig,
    TrackSource,
    binding_id,
    handle,
    identity,
    programme_identity,
    keeper_segment,
    keeper_track,
    plain,
    playing_at,
    public_track,
    speech_label,
    spoken,
    token,
)
from script_desk import Approval, ScriptDesk, panel_report
from studio_desk import StudioDesk
from song_rotation import expand, original_history, used_in_rotation
from panel_mix import Backchannel, PanelMix
from chapter_break import (
    BreakPart, BreakStep, ChapterAd, ChapterBreak, ChapterSignal, PreparedStep, open_break, signal_seconds,
)
from reading_clock import (
    PreparedReading, ReadingCue, ReadingEnd, SongAnnounced, SongMissing, SongPick, SongPlan, SongReady,
    READING_SONG_LOOKBACK_SECONDS, body_read, chapter_end, next_cue, plan_origin, song_credits,
)
from readings import Book, Readings
from programme_briefs import ProgrammeBriefs
from programme_music import MusicKind, Opening, ProgrammeMusic, Signal
from reserve_music import MusicReserve
from standby import Standby
from station_breaks import PreparedBreak, StationBreaks, StationClip, TimedOpening, timed_slot
from news_wire import PublisherPreviews, retire_news, selected_article
from store import RadioStore
from voice import DialogueChime, DialogueVoices, HandoverTone, SpeechTiming, VoiceSynthesizer, voice_stamp
from traffic import TrafficDesk
from weather_desk import WeatherDesk

if TYPE_CHECKING:
    from clock_shadow import ClockShadow

LOG = logging.getLogger("radio.air")
# At most this many aired turns of one panel conversation, the newest kept.
# A guest reads them as thread_history and a host as panel_thread.
THREAD_HISTORY_TURNS = 10
# A chapter's song comes from what presenters played on the channel this week (RFC #59600 §2.3).
def _safe_unlink(path: Path):
    try:
        path.unlink(missing_ok=True)
    except OSError:
        pass


class LocalPlayback:
    """Optional synchronized local speaker & host Spotify output for one monitored channel."""

    def __init__(
        self,
        *,
        enabled: bool = False,
        music_dir: Path | None = None,
        vault_root: Path | None = None,
        vault_file_fn=None,
        spotify_sync=None,
    ):
        self.enabled = enabled
        self.music_dir = music_dir.resolve() if music_dir and music_dir.exists() else None
        self.vault_root = vault_root.resolve() if vault_root and vault_root.exists() else None
        self.vault_file_fn = vault_file_fn
        self.spotify_sync = spotify_sync
        self.afplay = shutil.which("afplay", path=os.defpath)
        self._state_lock = threading.Lock()
        self._op_lock = threading.Lock()
        self._gen: int = 0
        self._proc: subprocess.Popen | None = None
        self._playing_channel: str | None = None

    @property
    def playing_channel(self) -> str | None:
        with self._state_lock:
            return self._playing_channel

    def _bump_gen(self, channel: str | None) -> int:
        with self._state_lock:
            self._gen += 1
            self._playing_channel = channel
            return self._gen

    def _current_gen(self) -> int:
        with self._state_lock:
            return self._gen

    def _stop_proc_locked(self):
        proc = self._proc
        self._proc = None
        if proc is None:
            return
        if proc.poll() is None:
            try:
                proc.terminate()
                proc.wait(timeout=3.0)
            except subprocess.TimeoutExpired:
                try:
                    proc.kill()
                    proc.wait(timeout=2.0)
                except (OSError, subprocess.SubprocessError):
                    pass
            except OSError:
                pass

    def _stop_sync(self, gen: int):
        with self._op_lock:
            if gen != self._current_gen():
                return
            self._stop_proc_locked()
            if self.spotify_sync is not None and gen == self._current_gen():
                try:
                    self.spotify_sync.stop()
                except Exception as exc:
                    LOG.warning("Spotify Soloist stop failed: %s", exc)

    async def stop_async(self):
        with self._state_lock:
            had_state = self._playing_channel is not None or self._proc is not None
        if not self.enabled and self.spotify_sync is None and not had_state:
            return
        gen = self._bump_gen(None)
        await asyncio.to_thread(self._stop_sync, gen)

    def _start_file_sync(self, gen: int, target: Path, allowed_root: Path, *, may_start=None):
        with self._op_lock:
            if gen != self._current_gen():
                return
            if self.spotify_sync is not None:
                try:
                    self.spotify_sync.stop()
                except Exception:
                    pass
            self._stop_proc_locked()
            if gen != self._current_gen() or not self.enabled or not self.afplay:
                return
            try:
                resolved = target.resolve(strict=True)
                root = allowed_root.resolve(strict=True)
                if not resolved.is_file() or not resolved.is_relative_to(root):
                    LOG.warning("Refusing to play audio outside allowed root: %s", target.name)
                    return
                path_str = str(resolved)
                if (not path_str.startswith("/") or gen != self._current_gen()
                        or (may_start is not None and not may_start())):
                    return
                self._proc = subprocess.Popen(
                    [self.afplay, path_str],
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                )
            except OSError as exc:
                LOG.warning("Local audio playback failed: %s", exc)
                self._proc = None
                with self._state_lock:
                    if self._gen == gen:
                        self._playing_channel = None

    def _start_spotify_sync(self, gen: int, sync_key: str, uri: str):
        with self._op_lock:
            if gen != self._current_gen():
                return
            self._stop_proc_locked()
            if self.spotify_sync is None or gen != self._current_gen():
                return
            try:
                self.spotify_sync.sync(sync_key, uri)
            except Exception as exc:
                LOG.warning("Spotify Soloist sync failed: %s", exc)
                return
            # If stop_async() or another segment superseded us while soloist ran, stop immediately
            if gen != self._current_gen():
                try:
                    self.spotify_sync.stop()
                except Exception:
                    pass

    async def play_segment_async(self, seg: dict, audio_dir: Path, *, may_start=None):
        if not self.enabled and self.spotify_sync is None:
            return
        ch_id = seg.get("channel")
        if seg.get("audio_file"):
            gen = self._bump_gen(ch_id)
            options = {"may_start": may_start} if may_start is not None else {}
            await asyncio.to_thread(self._start_file_sync, gen, audio_dir / seg["audio_file"], audio_dir, **options)
            return
        tr = seg.get("track")
        if tr and tr.get("source") == TrackSource.SPOTIFY and self.spotify_sync is not None:
            gen = self._bump_gen(ch_id)
            await asyncio.to_thread(self._start_spotify_sync, gen, f"seg:{seg['id']}", tr["id"])
            return
        if tr and tr.get("source") == TrackSource.LOCAL and tr.get("local_path") and self.music_dir:
            gen = self._bump_gen(ch_id)
            await asyncio.to_thread(self._start_file_sync, gen, Path(tr["local_path"]), self.music_dir)
            return
        if tr and tr.get("source") == TrackSource.VAULT and self.vault_root and self.vault_file_fn:
            asset_id = str(tr["id"]).removeprefix("vault:")
            gen = self._bump_gen(ch_id)
            try:
                res = self.vault_file_fn(asset_id)
                vpath = await res if inspect.isawaitable(res) else res
            except BaseException:
                with self._state_lock:
                    if self._gen == gen:
                        self._playing_channel = None
                raise
            if gen != self._current_gen():
                return
            if vpath is not None:
                await asyncio.to_thread(self._start_file_sync, gen, vpath, self.vault_root)
                return
            with self._state_lock:
                if self._gen == gen:
                    self._playing_channel = None
            await asyncio.to_thread(self._stop_sync, gen)
            return
        await self.stop_async()


@dataclass
class _Booth:
    lock: asyncio.Lock = field(default_factory=asyncio.Lock)
    preparing_track: str | None = None
    preparing_request: tuple[str, str] | None = None
    ad_lib_programme: str | None = None
    fill_id: str | None = None


class HeadCut(Enum):
    """Why the clock takes a queued item off the queue instead of starting it."""
    PROGRAMME = auto()  # stale, late or another programme's, or its question never aired
    NEWS = auto()  # the bulletin no longer fits its deadline
    RECORDING = auto()  # no playable recording
    TRACK = auto()  # the song lost its introduction or its reserve place
    REPLY = auto()  # a prepared question whose answer is not ready


@dataclass(frozen=True, slots=True)
class _PanelWindow:
    """A ready exchange yields only to a timed booking that fits the original window."""
    seconds: float = 0
    ready: bool = False

    @property
    def wait(self) -> float:
        return 0 if self.ready else self.seconds


class AirEngine:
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
        installation: str = "radio",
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
        self.clock = clock or time.time
        self.installation = installation
        self.briefs = ProgrammeBriefs(self)
        self.scripts = ScriptDesk(self, installation)
        self.studio = StudioDesk(self, installation, THREAD_HISTORY_TURNS)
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
        # Set by the worker with --decide: records the model's choice beside this clock's (RFC #60381 §6).
        self.shadow: ClockShadow | None = None
        self._song_tasks: dict[str, asyncio.Task[None]] = {}
        # The break's next recording, for the receivers to buffer.
        self._break_upcoming: dict[str, PreparedStep] = {}
        self.weather = WeatherDesk()
        self.traffic = TrafficDesk()
        self.reserve = MusicReserve(config.data_dir)
        self._updated_reports: set[str] = set()
        self._spot_streak: dict[str, int] = {}
        # Remember an opted-in reel across restarts. A missing file is not
        # authorization to resume the generic catalogue or old commercials.
        self.breaks_error = store.station_reel_required()
        self.calendar_preview: Preview | None = None
        self.calendar_mode: PlaybackMode | None = None
        self.publisher_previews = PublisherPreviews()
        self.news_updates: dict[str, dict] = {}
        self.news_refresh_generation = 0
        self.news_feeds: dict[str, tuple[str, ...]] | None = None
        self.news_config_error = False
        self._programme_keys: dict[str, str] = {}
        self._observed_shifts: dict[str, tuple[str, str]] = {}
        self._idle_since: dict[str, float] = {}
        self._notice_miss: dict[str, float] = {}
        self._standby: dict[str, Standby] = {}
        self._next_boundary: float | None = None
        self._station_intros: dict[str, tuple[str, str | None]] = {}
        self._heard_songs: dict[str, str] = {}
        self._last_break_key: dict[str, str] = {}
        self._last_idle_call: dict[str, tuple[str, str]] = {}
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
        # A preparation cue can wait. Do not steer away from a live contribution.
        playing = self.store.current_segment(ch.id)
        if ((playing and playing["speaker"] == host and playing["ends_at"] and now < playing["ends_at"])
                or host in self._unavailable_for_relief(st, now, ch.id)):
            return None
        # Acceptance closes the invitation before the recorded reply starts.
        # Other channels are covered above. Keep this guest's own turn, too.
        if any(line["is_panel"] and line["speaker"] == host
               and self._matches_programme(line, ch, self._programme_key(ch, now), now)
               for line in self.store.queued_ownership(ch.id)):
            return None
        return True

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
            if kind == SignalKind.BREAK_DUE and "voice_segment_id" in payload:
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
            if sig["kind"] == SignalKind.STUDIO_CUE:
                return self.studio.current(sig["id"])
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
        self.expire_queue(ts)
        self.store.recover_expired_panel_asks(ts)
        self.store.recheck_unwired_invitations(ts, self.wired_outputs)
        self.scripts.recover_notices(ts)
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
        # Close the cue gate before waiting on any subprocess. A slow local
        # monitor or standby render must not hold the playout lock.
        await self.panel_mix.stop()
        await drained
        await self.publisher_previews.close()
        await self.local.stop_async()
        await self.panel_mix.drain()
        if self.shadow is not None:
            await self.shadow.close()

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

        After a reading slot, with any empty hours after it, that is the slot's
        last book and song: the presenter before the reading signed off hours earlier.
        """
        prior = ch.previous_show(slot_start, st.tz())
        if prior is not None and prior[0].format is SlotFormat.READING:
            return self.store.reading_handover(ch.id, prior[1], slot_start)
        return self.store.previous_show_handover(ch.id, slot_start)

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
                              needs_reply: bool = False) -> bool:
        """Keep the whole inbox visible. Only active work can hold this show's airtime."""
        def pending_since(since=None):
            if needs_reply:
                return self.store.count_pending_requests(ch.id, since=since) > 0
            return self.store.has_pending_listener_request(ch.id, since=since)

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
        return self.scripts.has_reserved_request(ch.id, now, include_queued=not needs_reply)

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
        return finish + AIR_TICK_SECONDS < end if handoff else finish <= end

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

    def _has_live_question(self, channel: str, now: float) -> bool:
        return any(self.question_live(ask, now) for ask in self.store.open_panel_asks(channel=channel, limit=100))

    async def wait_for_turnover(self, channel: str, now: float) -> bool:
        """Let the clock retire an expired row before answering a listener.

        Readers share a single event. Never run the clock from a read or
        extend the authority of the old recording while waiting for a tick.
        """
        current = self.store.current_segment(channel)
        end = current["ends_at"] if current else None
        if end is None or not end <= now < end + AIR_TICK_SECONDS or self._shutting_down:
            return False
        if self._next_tick_done is None:
            self._next_tick_done = asyncio.Event()
        try:
            await asyncio.wait_for(self._next_tick_done.wait(), end + AIR_TICK_SECONDS - now)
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
            self._programme_tick_at.clear()
            await self._discard_standby(list(self._standby))
            return ("stop", None)
        for ch in st.channels:
            if not ch.enabled:
                self._clear_channel_wakes(ch.id)
                continue
            with self.shadow.observing(self, ch.id, ts) if self.shadow is not None else nullcontext():
                ch_action = await self._tick_channel(ch, st, ts)
            # Retiring the old channel must not override a new local start.
            if ch_action is not None and (pending_action is None or ch_action[0] == "play"):
                pending_action = ch_action
        # The heartbeat records completion. Opening eligibility follows the
        # time actually evaluated, even when a tick straddles the hour.
        self._programme_tick_at = dict.fromkeys(enabled_ids, ts)
        return pending_action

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

    def _permitted_interlude(self, ch: ChannelConfig, seg: dict, now: float) -> bool:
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
                    self.store.cut_before_music(seg["id"], now)
                    return False
        self._station_intros[ch.id] = seg["id"], st.revision
        return True

    def _belongs_to_programme(self, seg: dict, ch: ChannelConfig, key: str | None, now: float) -> bool:
        if key is None:
            return False
        if seg["kind"] == SegmentKind.SPOT and seg["status"] == SegmentStatus.PLAYING:
            cue = self.music.library.get(seg.get("audio_file"))
            if (((seg.get("audio_file") or "").startswith("station-") or (cue and cue.kind is MusicKind.GAP))
                    and not self._permitted_interlude(ch, seg, now)):
                return False
        if seg["programme_key"] is not None:
            return seg["programme_key"] == key
        # Before the migration, no guest segment can prove whose
        # invitation authorized it. A current host track can continue.
        host, _, start, _ = self.effective_host(ch, now, self.config.station.tz())
        return not ((ch.shows and seg["created_at"] < start) or seg["is_panel"]
                    or ((ch.shows or ch.default_host or host) and seg["speaker"] not in (host, "station", None)))

    def _matches_programme(self, seg: dict, ch: ChannelConfig, key: str | None, now: float) -> bool:
        if not self._belongs_to_programme(seg, ch, key, now):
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
                and self._matches_programme(cur, ch, self._programme_key(ch, now), now)):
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
        if horizon + AIR_TICK_SECONDS < end and not (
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
                    if seg["id"] != line["id"] and self.skipped_at_cut(seg, ch, key, now, end, start):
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
                        raise ValueError("The panel reply would cut short a listener request")
                if seg["id"] == line["id"]:
                    if cut + AIR_TICK_SECONDS >= end:
                        raise ValueError("Not enough airtime for the panel turn before handover")
                    if not seg["is_panel"]:
                        return
                    if reserve_guest and self._scheduled_conflict(
                        seg["speaker"], ch.id, int(cut - seg["duration"]), math.ceil(cut)
                    ):
                        raise ValueError("The reply overlaps the guest's shift on another channel")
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
                      key: str, now: float, end: int, *, skipped: Sequence[str] = (),
                      observe: bool = False) -> _PanelWindow:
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
        view = PanelQueue(tuple(skipped), observe) if observe or skipped else LIVE_QUEUE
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
        reserved = voice_seconds + (len(queue) + 1) * AIR_TICK_SECONDS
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
            if not source or not self._voice_ready(source, observe=observe):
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
                           reply_id: str, now: float, *, delivery: Delivery):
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
            if (guest and self.scripts.has_review_outputs(host)
                    and any(p["handle"] == guest for p in self.preparable_panelists(ch, host, now))
                    and self.prepared_followup_ready(ch, ask, now)):
                return
        elif ((not guest or self.followup_route(guest))
              and self.store.completed_panel_return(ch.id, ask["id"], thread, now)):
            return
        raise Refusal("queue_changed", "Check the answer and available guests in radio_status again.")

    def prepared_followup_ready(self, ch: ChannelConfig, ask: dict, now: float) -> bool:
        """Check the recorded path to this answer without advancing the station clock."""
        key = self._programme_key(ch, now)
        _, _, end = ch.current_show(now, self.config.station.tz())
        cut = self.music.next_handoff(self._scheduled_segment(ch, now), now)
        question_seen = False
        with self.store.playout_queue(ch.id) as queue:
            for line in queue:
                if not self._matches_programme(line, ch, key, now):
                    continue
                if (line["thread_id"] != ask["thread_id"] or not self._voice_ready(line)
                        or not self.scripts.can_queue(line["id"], now, start_at=cut)
                        or not self._answer_ready(line, ch, key, now, cut, end)):
                    return False
                done = cut + line["duration"] + AIR_TICK_SECONDS
                if done >= end:
                    return False
                if line["is_panel"] and self._scheduled_conflict(line["speaker"], ch.id, int(cut), math.ceil(done)):
                    return False
                if line["id"] == ask["reply_segment_id"]:
                    # Leave at least the playout minimum for the next question
                    # and an air tick to hand off. Its real duration is checked later.
                    return question_seen and done + 1.0 + AIR_TICK_SECONDS < end
                question_seen = line["id"] == ask["ask_segment_id"]
                cut = done
        return False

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
        start = at + question["duration"]
        finish = start + AIR_TICK_SECONDS + reply["duration"]
        return ((not ch.shows or finish + AIR_TICK_SECONDS < end)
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
                match self.head_cut(seg, ch, key, now, end, start):
                    case HeadCut.PROGRAMME:
                        missed_answer = missed_answer or self._closed_reviewed_question(seg, key)
                        self.store.finish_segment(seg["id"], SegmentStatus.CANCELLED, now)
                        self.scripts.cancel_unplayed(seg["id"], "programme_changed", now)
                        continue
                    case HeadCut.NEWS:
                        self.store.expire_bulletin(seg["id"], now)
                        continue
                    case HeadCut.RECORDING:
                        self.store.finish_segment(seg["id"], SegmentStatus.FAILED, now)
                        self.scripts.cancel_unplayed(seg["id"], "recording_unavailable", now)
                        continue
                    case HeadCut.TRACK:
                        self.store.finish_segment(seg["id"], SegmentStatus.CANCELLED, now)
                        continue
                    case HeadCut.REPLY:
                        self.store.finish_segment(seg["id"], SegmentStatus.CANCELLED, now)
                        self.scripts.cancel_unplayed(seg["id"], "reply_not_ready", now)
                        missed_answer = True
                        continue
                    case None:
                        if news := self.store.segment_news(seg["id"]):
                            # Record the edition this bulletin airs with.
                            selected_article(self, news, now, allow_stored=True, commit=True)
                started = self.scripts.start_item(seg, now, until=end if ch.shows else None)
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

    def skipped_at_cut(self, seg: dict, ch: ChannelConfig, key: str | None, now: float,
                       end: float, start: float) -> bool:
        """Both admission steps of _next_air after any private panel hold, without side effects."""
        return (self.head_cut(seg, ch, key, now, end, start, observe=True) is not None
                or self.scripts.start_refused(seg, now, until=end if ch.shows else None))

    def head_cut(self, seg: dict, ch: ChannelConfig, key: str | None, now: float, end: float,
                 start: float, *, observe: bool = False) -> HeadCut | None:
        """Why `_next_air` would take this queued item off at `now`. Reads only."""
        stale_notice = self._idle_notice(seg) and (
            (self.stage_active_fn and self.stage_active_fn(ch.id, now))
            or (ch.shows and (seg["created_at"] < start or now + seg["duration"] > end))
        )
        # Recheck the actual cut. Earlier audio can finish after its planned handoff.
        finish = now + seg["duration"]
        late_relief = (ch.shows and seg["kind"] == SegmentKind.VOICE
                       and finish + AIR_TICK_SECONDS >= end and self.store.is_relief_segment(seg["id"])
                       and (finish > end or self.store.queued_song_after(ch.id, seg["id"]) is not None))
        late_panel = (ch.shows and seg["thread_id"] and finish + AIR_TICK_SECONDS >= end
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
        recent = self.store.recent_timed_starts(ch.id, now - st.timed_rest_seconds)
        if recent:
            missed = self.breaks.missed_opening(
                StationClip("", "", cue.filename, min(cue.seconds, limit - now), None),
                channel=ch.id, now=now, tz=st.tz(), window=st.timed_window_seconds, rest=st.timed_rest_seconds,
                remaining=end - now if ch.shows else None,
                last_slot=self.store.last_station_slot(ch.id), recent_timed=recent,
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
            return panel_lead > 0 and self.reserve.panel_booking(self, ch, cut, panel_lead) is not None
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

    def _signal(self, ch, st, now, end, key, panel_lead):
        if self.config.last_error or self.breaks_error or self.breaks.suspended:
            return None
        cue = self._available_signal(ch, st, now, key, preparing=panel_lead > 0)
        if cue is None:
            return None
        limit = self._music_deadline(ch, st, now, end, cue, panel_lead)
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
                or (st.one_song_ahead and self.scripts.next_song_reserved(ch.id))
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
        tz = st.tz()
        show, slot_start, slot_end = ch.current_show(now, tz)
        stage_active = self.stage_active_fn is not None and self.stage_active_fn(ch.id, now)
        self.store.complete_expired_shifts(ch.id, now)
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
        withdrawn = []
        for ask in self.store.open_panel_asks(channel=ch.id, limit=100):
            try:
                self._check_guest_duty(st, ch, ask, now)
            except ValueError:
                if self.store.resolve_panel_ask(
                    ask["id"], AskState.WITHDRAWN, decline_reason="programme_changed", now=now,
                ) and belongs_to_presenter(ask):
                    withdrawn.append(ask)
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
        panel_just_closed = bool(expired_asks or withdrawn)
        if panel_just_closed and active_host:
            self._reset_host_wait(ch.id)
            self._host_silent_since[ch.id] = (active_host, key, now)
            self._pending_wake_at[(ch.id, active_host)] = (slot_start, now)
            last_exp = (expired_asks or withdrawn)[-1]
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

        # Resolve coverage first. A track that starts on this tick has the
        # same cue and delivery ID as one already playing on the next tick.
        lead = self.adaptive_pre_break_seconds(active_host, st)

        # The reading song covers the presenter's absence like a station clip: no song cue.
        if (cur is not None and cur["kind"] == SegmentKind.TRACK and cur["ends_at"] is not None
                and (not ch.shows or cur["ends_at"] < slot_end)
                and not has_open_panel and not panel_just_closed and active_host and shift_row
                and not self._is_reading_song(cur)):
            remaining = cur["ends_at"] - now
            if remaining > 0 and (not has_queued or not self.next_break(ch, now)["script_ready"]):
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
                previous_call = (f"station_fill:{ch.id}:{active_host}:{key}:{clip}", original)
                self._last_idle_call[ch.id] = previous_call
                self._host_silent_since[ch.id] = (active_host, key, sent)
                self._pending_wake_at[(ch.id, active_host)] = (slot_start, sent)
                restored = True
        # Revisit delivery on a clip boundary, without resetting standby or
        # treating a Patchbay receipt as the presenter's return to the mic.
        call = None
        # A pause in the same station break keeps the presenter's original
        # receipt, reminder budget and standby clock, including across restarts.
        previous_fill = (self.store.uncovered_fill_call(previous_call[1], ch.id, active_host, key)
                         if notice_wait and previous_call and active_host else None)
        # A song's advance cue expires at the cut. Its first uncovered
        # break may come after a booked spot or a newsroom colleague.
        # An existing station call keeps its original receipt through both.
        new_break = in_fill and not previous_call and ch.id in self._saved_mic_waits
        # An idle cue cannot carry a station-fill reminder. Once it has
        # settled, give the reading a call of its own, preserving the wait.
        if (in_fill and started_fill and previous_call and previous_call[0].startswith("idle:")
                and self.store.reading_play(cur["id"]) and not self.store.signal_pending(previous_call[1])):
            new_break = True
        if previous_fill and previous_fill["terminal_error"] != "superseded":
            idle_start = self._idle_since[ch.id]
            if now - idle_start >= st.idle_spot_delay_seconds and self._notice_miss.get(ch.id) != idle_start:
                self.store.record_shift_miss(ch.id, slot_start, now, after_notice=True)
                self._notice_miss[ch.id] = idle_start
            reminder_key = f"fill-reminder:{previous_call[1]}"
            if self._reminder_sent_key.get(ch.id) != reminder_key:
                call = self.store.reconcile_fill_call(
                    previous_call[1], ch.id, active_host, key, now=now, reminder_seconds=st.break_reminder_seconds,
                )
        elif active_host and (cur is None or new_break or (in_fill and ch.id not in self._host_silent_since)):
            call = SignalKind.BREAK_DUE, self._host_binding(active_host)
        elif in_fill and (started_fill or restored) and previous_call and active_host:
            call = self.store.reconcile_fill_call(
                previous_call[1], ch.id, active_host, key, now=cur["started_at"],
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
                reason = "station_fill" if clip else "idle"
                episode = clip or int(now // 60)
                ikey = f"{reason}:{ch.id}:{active_host}:{key}:{episode}"
                if reminder or restored or not previous_call or previous_call[0] != ikey:
                    self._pending_wake_at.setdefault((ch.id, active_host), (slot_start, now))
                    _, _, called_at = self._host_silent_since.setdefault(ch.id, (active_host, key, now))
                    if not clip and now - max(idle_start, called_at) >= st.idle_spot_delay_seconds:
                        self.store.record_shift_miss(ch.id, slot_start, now)
                    payload = {
                        **break_context,
                        "reason": reason,
                        **({"segment_id": clip, "waiting_since": called_at} if clip else {}),
                        **({"fill_call_id": previous_call[1]} if reminder else {}),
                        "tools": ["radio_status", "radio_search", "radio_speak"],
                    }
                    signal_id = self.store.enqueue_signal(
                        binding=binding, kind=call_kind, payload=payload,
                        dedup_key=(f"fill-reminder:{previous_call[1]}" if reminder
                                   else self.scripts.host_call_key(ch.id, active_host, ikey)),
                        coalesce_key=None if clip else f"idle:{ch.id}:{active_host}",
                        now=now,
                    )
                    if not reminder:
                        self._last_idle_call[ch.id] = (ikey, signal_id)
                        if clip and show and st.standby_failover_seconds and called_at == now:
                            # A roster slot can be recorded by a late tick or
                            # after restart. Remember which timetable preceded it.
                            self.store.set_meta(f"fill_roster:{ch.id}", self._fill_roster(ch.id, called_at))
                    elif notice_wait:
                        self._reminder_sent_key[ch.id] = reminder_key
                    elif self._standby_result_ready(ch.id, active_host, key, signal_id, called_at, cur["started_at"]):
                        self.store.enqueue_signal(
                            binding=binding, kind=call_kind,
                            payload={**payload, "standby_unfilled": True, "reminder_id": signal_id},
                            dedup_key=f"standby-unfilled:{previous_call[1]}", now=now,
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
            name, seconds = await self.voice.synthesize(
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
                        observe: bool = False) -> set[str] | None:
        """The notices that must not start now."""
        if st.timed_minutes:
            if not self.breaks:
                return None
            slot = timed_slot(st.timed_minutes, now, st.tz(), st.timed_window_seconds)
            if slot is not None:
                before = math.nextafter(slot, -math.inf)
                if (not self.store.recent_notices(ch.id, before) and not self.store.recent_timed_starts(ch.id, before)
                        and not self.reserve.has_due_spot(self, ch, now, None, observe=observe)):
                    return None
            return {clip.filename for clip in self.breaks.short}
        if st.notice_repeat_seconds:
            return self.store.recent_notices(ch.id, now - st.notice_repeat_seconds)
        return None

    def _notice_due(self, ch: ChannelConfig, st: StationConfig, now: float) -> bool:
        """An unused window gives its notice the next cut, ahead of a song that would run past it."""
        return bool(st.timed_minutes) and self._recent_notices(ch, st, now) is None

    def _review_waits_for_notice(self, ch: ChannelConfig, st: StationConfig, question: dict,
                                 now: float, lead: float) -> bool:
        # Resting notices leave the mic quiet, but do not end a private invitation.
        # The caller rechecks the original preparation deadline on every cut.
        reel = self.breaks
        if not st.rests_notices or not reel or reel.suspended:
            return False
        ask = self.store.question_for_segment(question["id"])
        if not ask or ask["state"] != AskState.OPEN or not ask["reply_review_id"]:
            return False
        # A notice can become eligible again too late to fit before the cut.
        resting = self._recent_notices(ch, st, now) or set()
        found = False
        for clip in reel.notices(ch.id, now, st.tz()):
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
        # Try weather first, then a shorter traffic cut. Preserve the preferred
        # duration for the model's fit decision even if neither can air now.
        limit = None if use is ReportUse.OBSERVE else remaining
        preferred = None
        for desk in (self.weather, self.traffic):
            clip = desk.fill(self.store, ch.id, now, limit, use=use)
            if clip is None:
                continue
            if remaining is None or clip.duration <= remaining:
                return clip
            if preferred is None and use is ReportUse.OBSERVE:
                preferred = clip
        return preferred

    def _booking_room(self, ch: ChannelConfig, now: float, slot_end: int, *, queued: bool,
                      skipped: Sequence[str] = ()) -> float | None:
        """A timed spot may use only the part of a programme not promised to queued material."""
        if not ch.shows:
            return None
        left = slot_end - now
        return left - self.store.reserved_seconds(ch.id, excluding=skipped) if queued else left

    def _select_station_break(self, reel: StationBreaks, ch: ChannelConfig, st: StationConfig,
                              now: float, slot_end: int, queued: dict | None, *,
                              programme: str, pending_request: bool, timed_only: bool = False,
                              playing_id: str | None = None,
                              preferred: StationClip | None = None, reading: bool = False,
                              missed_answer: bool = False, for_start: bool = False) -> StationClip | None:
        left = slot_end - now if ch.shows else None
        tz = st.tz()
        # A late follow-up may use one announced song while the host still
        # owes a response. A different open invitation always keeps priority.
        asking = self.store.count_open_panel_asks(ch.id)
        pickup = self.pickup_holds_floor(ch.id, programme, now)
        if asking or (not missed_answer and pickup):
            if timed_only or missed_answer:
                return None
            if (not asking and not queued and not pending_request and not reel.suspended and not reading
                    and self._late_panel_report(ch, programme, now)):
                if report := self._report(ch, now, left):
                    return report
            return reel.select(ch.id, music=False, remaining=left, now=now, tz=tz, preferred=preferred,
                               recent_notices=self._recent_notices(ch, st, now), for_start=for_start)
        opening = None
        # The window's notice goes first only if this channel has one that fits now.
        notice_due = (not timed_only and not missed_answer and self._notice_due(ch, st, now)
                      and any(reel.notices(ch.id, now, tz, remaining=left, allow_cut=True)))
        if not pickup and not pending_request and not (queued and self.store.has_queued_news(ch.id)):
            space = self._booking_room(ch, now, slot_end, queued=bool(queued))
            last_slot = self.store.last_station_slot(ch.id)
            recent = self.store.recent_timed_starts(ch.id, now - st.timed_rest_seconds)
            spots = reel.due_spots(ch.id, remaining=space, now=now, tz=tz, window=st.timed_window_seconds,
                                   last_slot=last_slot, recent=recent)
            timed = reel.choose_spot(ch.id, spots, preferred)
            if timed:
                return timed
            # A declined question frees a booked slot. Keep the requested
            # music or notice ahead of optional reports and reserve songs.
            if (not missed_answer and not timed_only and not notice_due and not reading
                    and queued is None and not reel.suspended):
                report = self._report(ch, now, left)
                if report:
                    opening = reel.missed_opening(
                        report, channel=ch.id, now=now, tz=tz, window=st.timed_window_seconds, rest=st.timed_rest_seconds,
                        remaining=left, last_slot=last_slot, recent_timed=recent,
                    )
                    if opening is None:
                        return report
                else:
                    reserve = self.reserve.hint(self, ch.id, now)
                    if reserve:
                        return reserve
        if reading:
            # Between readings the station airs only short notices: no music and no reports.
            if timed_only:
                return None
            return reel.select(ch.id, music=False, remaining=left, now=now, tz=tz, preferred=preferred,
                               recent_notices=self._recent_notices(ch, st, now), for_start=for_start)
        if not timed_only:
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
                    clip = reel.select(ch.id, music=music, remaining=left, now=now, tz=tz, preferred=preferred,
                                       recent_notices=None if music else self._recent_notices(ch, st, now),
                                       played_at=played_at, held=held, opening=window, for_start=for_start)
                    if clip:
                        return clip
                    if not music and not st.timed_minutes and self._notice_on_hold(ch, st, now, slot_end, opening=window):
                        # The interval alone cannot authorize a fallback song.
                        break
        return None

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
                             reading: bool = False, missed_answer: bool = False) -> dict | None:
        reel = self.breaks
        if reel is None:
            return None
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
        if timed_only and (not queued or queued["kind"] != SegmentKind.VOICE or queued["is_panel"]
                           or self.scripts.needs_previous_song(queued["id"])
                           or not self._voice_ready(queued) or not self._matches_programme(queued, ch, key, now)):
            return None
        # Recheck the actual time, programme and rotation rules at the boundary.
        if panel_lead:
            # The remaining preparation time already excludes the reserved
            # exchange and handover. Never renew it to accommodate a report.
            clip = None
            if (queued and not reading and not reel.suspended
                    and not self.listener_has_priority(ch, now, for_fill=True)):
                clip = self.reserve.panel_booking(self, ch, now, panel_lead)
                if not timed_only and not clip and self._late_panel_report(ch, key, now, preparing=queued):
                    clip = self._report(ch, now, panel_lead)
            if timed_only and not clip:
                return None

            def fitting_notice():
                notice = reel.select(ch.id, music=False, remaining=panel_lead, now=now, tz=tz,
                                     recent_notices=self._recent_notices(ch, st, now), for_start=True)
                return notice if notice and notice.duration <= panel_lead else None

            if not clip and self._notice_due(ch, st, now):
                clip = fitting_notice()
            if not clip and not reading and (reserve := self.reserve.hint(self, ch.id, now)):
                if started := self._take_reserve(ch, key, now, reserve):
                    return started
            clip = clip or fitting_notice()
            if clip and clip.duration > panel_lead:
                clip = None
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
                                                  pending_request=self.listener_has_priority(ch, now, for_fill=True))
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
            if missed_answer and clip.music_after is None and clip.rotation.minute is None:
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
            self.store.record_station_play(started, clip.rotation.kind, clip.rotation.due_at(now, tz, st.timed_window_seconds),
                                           clip.rotation.end, original_sha256=clip.original_sha256)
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

    def _check_intro(self, channel: str, track: dict | None, previous_id: str | None, *, now: float) -> None:
        """Recheck inside the enqueue transaction after asynchronous synthesis."""
        if previous_id is not None and self._preceding_track(channel, now)["id"] != previous_id:
            raise ValueError("{previous_song} changed during synthesis; refresh the introduction")
        if track is not None:
            latest = self.store.get_track(track["id"])
            fields = ("source", "artist", "title", "seconds", "url", "local_path")
            if latest is None or any(track[k] != latest[k] for k in fields):
                raise ValueError("Selected recording changed during synthesis; review the introduction")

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

    def _check_turn(self, channel: str, turn: _Booth):
        if self._shutting_down or self._host_turns.get(channel) is not turn:
            raise ValueError("Channel stopped while preparing the broadcast")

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
        if duration is None:
            duration = 1.0
        latest = end - duration - requested_seconds
        if may_sign_off:
            latest = max(now, latest)

        def fits(at: float) -> bool:
            finish = at + duration
            return (at < end and finish + requested_seconds <= end
                    and (not handoff or finish + AIR_TICK_SECONDS < end))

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
            raise Refusal("no_airtime", "There is no room for this turn before handover.")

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
    ) -> dict:
        ts = float(self.clock()) if now is None else now
        cid = self._resolve_channel(channel, actor, ts).id
        async with self._host_turn(cid, track_id) as turn:
            return await self._speak_in_turn(
                turn=turn, actor=actor, text=text, consent=consent, channel=cid,
                delivery=delivery, approval=approval, excerpt_id=excerpt_id,
                self_review=self_review,
                break_note=break_note, report=report, allow_station_music=allow_station_music,
                track_id=track_id, listen_for=listen_for, ask_guest=ask_guest, no_reply=no_reply,
                question=question, thread_id=thread_id, panel_reply_id=panel_reply_id, request_id=request_id,
                queue_revision=queue_revision, now=now, mark_effect=mark_effect,
            )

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
                raise ValueError("No renderer available for the configured speaker models")
            return renderer
        if dialogue and (not isinstance(renderer, DialogueVoices) or renderer.default is not None):
            return renderer
        return None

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
                    raise ValueError("Speaker configuration changed during speech synthesis")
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
            and ((clean_guest and not track) or (no_reply and track))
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
            if approval is None and opener and report is None:
                raise ValueError("This programme opens a panel with a checked report. Check radio_newsroom leads. "
                                 "Supply panel_report with publisher, published_on (YYYY-MM-DD), url and fact.")
            if report is not None and not opener:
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
            report = panel_report(report, datetime.fromtimestamp(ts, st.tz()).date())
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
                **({"allow_station_music": allow_station_music}
                   if track and not request_id and allow_station_music is not None else {}),
                **({"break_note": plain(break_note, 600)} if break_note is not None else {}),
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

        def check_inputs(current: ChannelConfig, at: float, *, duration: float | None = None):
            self.check_queue(actor, ch.id, at, queue_revision)
            if panel_reply_id is not None:
                self.check_panel_choice(current, actor, thread_id, clean_guest, panel_reply_id, at, delivery=delivery)
            if track:
                self._check_music_turn(current, issued, at)
            self._check_intro(ch.id, track, previous_id, now=at)
            if req_row:
                self.store.check_listener_request(req_row["id"], ch.id, track_id)
            if approval is not None:
                self.scripts.check_approval(approval, at)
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
                approved=approval is not None, reclaim=turn.fill_id,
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
                raise ValueError("Programme changed during speech synthesis")
            if thread_id is not None and not self.thread_current(effective_thread_id, channel, at):
                raise ValueError("Panel exchange changed during speech synthesis")
            check_panel_turn(station, channel, at)
            if clean_guest and not station.panel_allowed(channel, at, clean_guest):
                raise ValueError("The guest is no longer on the panel roster")
            if clean_guest is not None and clean_guest in self.busy_hosts(station, at, channel.id):
                raise ValueError(f"'{clean_guest}' is now hosting another channel")
            return station, channel

        def eligible():
            at = float(self.clock()) if now is None else now
            _, current = check_presenter(at)
            check_inputs(current, at)
            # The host may prepare an introduction while the channel is paused.
            return self.store.mode() != PlaybackMode.REHEARSAL

        if approval is None and delivery == Delivery.AD_LIB:
            turn.ad_lib_programme = issued
        audio_file, dur = await self.render_speech(
            renderer or self.voice, speaker, words, key=audio_key, station=st, timing=timing, eligible=eligible,
        )
        post_ts = float(self.clock()) if now is None else now

        created_ask = None
        track_seg = None
        try:
            # Re-verify invariants after async TTS synthesis before committing DB side effects
            st_post, ch_post = check_presenter(post_ts)
            if not audio_file:
                raise ValueError("Speech synthesis unavailable. The introduction and track were not queued.")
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
                        post_ts + dur + AIR_TICK_SECONDS >= ch_post.current_show(post_ts, st_post.tz())[2]):
                    raise ValueError("Not enough airtime to ask a question before handover")
                if approval is not None:
                    self.scripts.commit(approval, voice_seg, track_seg, post_ts)
                review_reply = bool(approval and clean_guest and st_post.review_prepared_replies)
                if review_reply and not self._preparation_wired(clean_guest):
                    raise ValueError("A prepared answer requires the guest's direct panel output and --prepare-panel")
                if approval is None or (clean_guest and self._preparation_wired(clean_guest)):
                    created_ask = self._announce(voice_seg, clean_guest, clean_prompt, post_ts,
                                                 review_before_air=review_reply)
                if req_row:
                    self.store.attach_listener_request(req_row["id"], track_seg or voice_seg)
                takeover = None if review_reply else self._reclaim_fill(ch_post, turn.fill_id, post_ts)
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
            raise ValueError("The new item cannot take over the live channel")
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
                raise ValueError("Speech synthesis failed. The panel reply was not queued.")
            # Verify channel still exists and is enabled after async TTS
            st_post = self.config.station
            ch_post = st_post.channel(ch_id)
            origin = self._check_guest_duty(st_post, ch_post, ask, post_ts)
            if origin["status"] == SegmentStatus.QUEUED and (
                    not preparing or not self.question_preparing(ask, post_ts)):
                raise ValueError("The queued panel question is no longer available")
            if issued is None or self._programme_key(ch_post, post_ts) != issued:
                raise ValueError("Programme changed during panel speech synthesis")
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
        await self.panel_mix.retire(ask["ask_segment_id"])
        if stopped_local:
            await self._apply_local_action(("stop", None))
        self.notify_change(ask["channel"], "panel_withdraw")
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
            if not audio_file:
                raise ValueError("No audio for standby introduction")
            latest = self.store.get_standby_offer(oid)
            if not latest or not self.standby_current(latest, post_ts):
                raise ValueError("Standby offer is no longer open for this programme or host")
            with self.store.transaction():
                if not audio_file:
                    raise ValueError("Standby speech synthesis failed. The offer remains open.")
                check_music(ch_post, post_ts)
                self._check_intro(ch_id, track, previous_id, now=post_ts)
                _, _, end = ch_post.current_show(post_ts, st_post.tz())
                if not self._relief_fits(ch_post, self.current_air(ch_post, post_ts), post_ts, end,
                                         duration=dur, handoff=track is not None):
                    raise Refusal("no_airtime", "There is no room for this relief break before the handover.")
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
                raise ValueError("Publication is in the future")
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
            # Direct news can render alongside the host. Share the booth's
            # lifetime without taking its lock, so STOP invalidates both.
            turn = self._host_turns.setdefault(ch.id, _Booth())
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
                raise ValueError("Missing newsroom audio or programme changed during synthesis")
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
                    raise ValueError("The newsroom item or its edition changed during synthesis")
                latest = selected_article(self, latest, at, allow_stored=True, commit=duration is not None)
                if latest is None:
                    raise ValueError("The original feed was removed during synthesis")
                credit, deadline = latest.get("source"), self.store.news_deadline(latest)
                if credit and credit["published_at"] > at:
                    raise ValueError("Publication is in the future")
                if approval is None:
                    self.scripts.check_newsroom_available(item["id"])
            reclaim = turn.fill_id if approval is not None else None
            if deadline is not None or channel.shows:
                active = self.current_air(channel, at)
                # Direct bulletins share the booth with the host. Recheck the
                # actual song at admission without changing the host's turn.
                if (actor and kind == NewsroomKind.BULLETIN and active and self._is_reading_song(active)
                        and (slot := channel.current_show(at, station.tz())[0]) and slot.format is SlotFormat.HOSTED
                        and not self.store.next_queued(channel.id)):
                    reclaim = active["id"]
                    active = None
                earliest = self.music.next_handoff(active, at)
                finish = earliest + self.store.reserved_seconds(ch.id) + max(1.0, duration or 0)
                if ((deadline is not None and finish > deadline)
                        or (channel.shows and finish > channel.current_show(at, station.tz())[2])):
                    raise ValueError("Bulletin cannot finish before its deadline")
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
            personal = self.speaker_voice(speaker) if actor and kind == NewsroomKind.BULLETIN else None
            audio_file, dur = await self.render_speech(
                personal or self.voice, speaker, words, key=audio_key, station=st, eligible=eligible,
            )
        post_ts = float(self.clock()) if now is None else now

        try:
            if not audio_file:
                if approval is not None:
                    raise ValueError("The reviewed newsroom recording is unavailable")
                raise ValueError("Missing newsroom audio or programme changed during synthesis")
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

    def _ending_voice(self, ch: ChannelConfig, now: float) -> str | None:
        # The public interval can end before the playout tick closes the
        # row. Never label it finished, publish a URL, or advance the clock.
        line = self.store.current_segment(ch.id)
        if (line and line["kind"] == SegmentKind.VOICE
                and line["started_at"] is not None and line["ends_at"] is not None
                and line["started_at"] < line["ends_at"] <= now
                and self._audio_ready(line)
                and self._matches_programme(line, ch, self._programme_key(ch, now), now)):
            return line["id"]
        return None

    def public_on_air(self, channel_id: str, now: float | None = None) -> dict:
        ts = float(self.clock()) if now is None else now
        st = self.config.station
        ch = st.channel(channel_id)
        tz = st.tz()
        show, slot_start, slot_end = ch.current_show(ts, tz)
        eff_host, _, _, _ = self.effective_host(ch, ts, tz)
        mode = self.store.mode()
        cur = self.current_air(ch, ts)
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
        ending = self._ending_voice(ch, ts) if state == "waiting" else None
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
