"""One channel's uncommitted station audio. Only the broadcast clock takes it."""

from __future__ import annotations

import asyncio
from collections.abc import Callable
from dataclasses import dataclass
import logging
import math
from pathlib import Path
import secrets
import subprocess

from audio_files import LOCAL_TRACK_ID_RE, read_local_track_slice_safe, stat_voice_safe
from media_vault import MediaVault
from models import FillSource, LiveConfig, PlayPurpose, PlaybackMode, SegmentKind, Spot, StationConfig, TrackSource
from station_breaks import StationService
from store import RadioStore
from voice import VoiceSynthesizer

LOG = logging.getLogger("radio.standby")

ROTATION = (TrackSource.YOUTUBE, TrackSource.LOCAL, TrackSource.SPOTIFY,
            TrackSource.APPLE_MUSIC, TrackSource.VAULT, TrackSource.SOUNDCLOUD)


@dataclass(frozen=True)
class PreparedSpot:
    spot: Spot
    language: str
    audio_file: str
    duration: float
    segment_id: str


class Standby:
    def __init__(
        self, channel: str, store: RadioStore, config: LiveConfig, voice: VoiceSynthesizer,
        *, music_dir: Path | None, vault: MediaVault | None,
        reserved_tracks: Callable[[str, float], set[str]],
        recording_ids: Callable[[set[str]], set[str]],
    ):
        self.channel = channel
        self._reserved_tracks = reserved_tracks
        self._recording_ids = recording_ids
        self._reserved: set[str] = set()
        self.store = store
        self.config = config
        self.voice = voice
        self.spot: PreparedSpot | None = None
        self.pending: asyncio.Task[PreparedSpot | None] | None = None
        self.music_dir = music_dir
        self.vault = vault
        self.track_task: asyncio.Task[dict | None] | None = None
        self.track: dict | None = None
        self.alternate: dict | None = None
        self._track_retry_at = 0.0
        self.source_index = 0
        self.recent_tracks: list[str] = []
        self.recent_spots: list[str] = []
        self.spot_streak = 0
        for previous in store.recent_segments(channel, limit=20):
            # Only standby spots consume the emergency ID allowance.
            # Curated reel clips, reports, themes, handover tones, chimes,
            # newsroom spots and fallback station IDs do not.
            if previous["kind"] != SegmentKind.SPOT or not previous["standby_fill"]:
                break
            self.spot_streak += 1
        self.at_boundary = False
        self._retry_at = 0.0
        self._planned_for: str | None = None

    def clear(self):
        self.spot = None
        self._reset_track()
        self.at_boundary = False
        if self.pending and not self.pending.done():
            self.pending.cancel()
        elif self.pending:
            self.pending = None

    def on_start(self, segment: dict, *, idle_notice: bool):
        self.at_boundary = False
        self._reset_track()
        if idle_notice:
            self.spot_streak += 1
        elif segment["kind"] != SegmentKind.SPOT or not segment.get("standby_fill"):
            self.spot_streak = 0

    def _reset_track(self):
        self.track = self.alternate = None
        self._planned_for = None
        self._track_retry_at = 0.0
        if self.track_task:
            if not self.track_task.done():
                self.track_task.cancel()
            else:
                task, self.track_task = self.track_task, None
                if not task.cancelled() and task.exception():
                    LOG.warning("Discarding failed file check for %s", self.channel)

    def _candidates(self, avoid: str | None, now: float):
        recent = self._recording_ids(self.store.recently_played_track_ids(self.channel, now=now))
        if not avoid:
            last = self.store.playlist(self.channel, limit=1)
            avoid = last[0]["track_id"] if last else None
        previous = self._recording_ids({avoid}) if avoid else set()
        played, repeats = [], []
        for source in ROTATION[self.source_index:] + ROTATION[:self.source_index]:
            if source == TrackSource.LOCAL and not self.music_dir:
                continue
            if source == TrackSource.VAULT and not self.vault:
                continue
            rows = self.store.list_tracks(source=source, limit=200, exclude=self._reserved)
            secrets.SystemRandom().shuffle(rows)
            for track in sorted(rows, key=lambda t: t["id"] in self.recent_tracks):
                if track["seconds"] <= 0:
                    continue
                if track["id"] in previous:
                    repeats.append(track)
                elif track["id"] in recent:
                    played.append(track)
                else:
                    yield track
        yield from played
        yield from repeats

    def _file_ready(self, track: dict) -> bool:
        if track["source"] == TrackSource.LOCAL:
            return bool(self.music_dir and track["local_path"] and LOCAL_TRACK_ID_RE.fullmatch(track["id"])
                        and read_local_track_slice_safe(self.music_dir, track["local_path"]))
        if track["source"] == TrackSource.VAULT:
            return bool(self.vault and self.vault.audio_ready(track["id"].removeprefix("vault:")))
        return True

    async def _verify_files(self, files: list[dict]) -> dict | None:
        for track in files:
            try:
                if track["source"] == TrackSource.VAULT and self.vault:
                    asset_id = track["id"].removeprefix("vault:")
                    if await self.vault.file_path_async(asset_id) and self.vault.audio_ready(asset_id):
                        return track
                elif await asyncio.to_thread(self._file_ready, track):
                    return track
            except (OSError, ValueError):
                continue
        return None

    def _plan_track(self, current: dict | None, now: float):
        # The catalog can change while a host prepares an introduction.
        # At the cut, replan in time to play a different eligible track.
        reserved = self._reserved_tracks(self.channel, now) if current is None else None
        if reserved is not None and reserved != self._reserved:
            self._reset_track()
        if self.track_task and self.track_task.done():
            task, self.track_task = self.track_task, None
            if not task.cancelled() and not task.cancelling():
                self.track = task.result()
                if not self.track and not self.alternate:
                    self._track_retry_at = now + 1.0
        if self.track_task:
            return
        segment_id = current["id"] if current else None
        if (self.track or self.alternate) and (not current or self._planned_for == segment_id):
            return
        if now < self._track_retry_at:
            return
        self._planned_for = segment_id
        self.track = self.alternate = None
        self._reserved = reserved if reserved is not None else self._reserved_tracks(self.channel, now)
        files = []
        for track in self._candidates(current.get("track_id") if current else None, now):
            if track["source"] in (TrackSource.LOCAL, TrackSource.VAULT):
                files.append(track)
            else:
                self.alternate = track
                break
        if files:
            self.track_task = asyncio.create_task(self._verify_files(files))
        elif not self.alternate:
            self._track_retry_at = now + 1.0

    def _ready_track(self) -> dict | None:
        for planned in (self.track, self.alternate):
            if planned:
                current = self.store.get_track(planned["id"])
                if (current and current["source"] == planned["source"] and current["seconds"] > 0
                        and current.get("local_path") == planned.get("local_path") and self._file_ready(current)):
                    return current
        if self.track or self.alternate:
            self._reset_track()
        return None

    async def _render(self, spot: Spot, language: str) -> PreparedSpot | None:
        try:
            filename, duration = await self.voice.synthesize_spot(
                spot.voice, spot.words, key=f"spot:{spot.id}:{language}",
                language=language, kind=spot.kind, mood=spot.mood,
            )
            if filename and math.isfinite(duration) and duration > 0:
                return PreparedSpot(spot, language, filename, max(1.0, duration), secrets.token_hex(32))
        except (ValueError, OSError, RuntimeError, subprocess.SubprocessError) as exc:
            LOG.warning("Station audio unavailable on %s (%s)", self.channel, type(exc).__name__)
        return None

    def prepare(
        self, current: dict | None, st: StationConfig, now: float, *,
        automatic: bool, station_id_only: bool = False,
    ):
        """Render off air. A prepared item never occupies a DJ's queue slot."""
        spots = ((Spot("station-id", st.name, st.name),) if station_id_only else tuple(self.config.spots))
        if self.pending and self.pending.done():
            done, self.pending = self.pending, None
            if not done.cancelled() and not done.cancelling():
                self.spot = done.result()
                if self.spot is None:
                    self._retry_at = now + 60.0
        ready = self.spot
        if ready and (ready.spot not in spots or ready.language != st.language
                      or not stat_voice_safe(self.store.audio_dir, ready.audio_file)):
            self.spot = None
        if automatic:
            self._plan_track(current, now)
        elif self._planned_for or self.track_task or self.alternate or self.track:
            self._reset_track()
        if (spots and self.spot is None and self.pending is None
                and self.spot_streak < st.max_consecutive_spots and now >= self._retry_at):
            choices = [s for s in spots if s.id not in self.recent_spots] or spots
            self.pending = asyncio.create_task(self._render(secrets.choice(choices), st.language))

    def station_id(
        self, st: StationConfig, now: float, *, until: float | None, programme_key: str,
        panel_blocks: Callable[[str], bool],
    ) -> dict | None:
        """A missing reel never authorizes an old commercial or an unannounced song."""
        # The fallback keeps its own cadence outside station windows.
        # Inside one it shares the same service record as the normal reel.
        if st.timed_minutes:
            service = StationService(self.store, self.channel, st, now)
            if service.slot is not None and not service.open:
                return None
        self.prepare(None, st, now, automatic=False, station_id_only=True)
        started = self.take(st, now, automatic=False, until=until, programme_key=programme_key,
                            panel_blocks=panel_blocks, station_id_only=True)
        if started:
            self._retry_at = started["ends_at"] + 60.0
        return started

    def take(
        self, st: StationConfig, now: float, *, automatic: bool, until: float | None,
        panel_blocks: Callable[[str], bool], programme_key: str | None = None,
        station_id_only: bool = False,
    ) -> dict | None:
        """Publish only after the host queue, panel and stage have had priority."""
        spot = self.spot if self.spot_streak < st.max_consecutive_spots else None
        if until is not None and spot and now + spot.duration > until:
            spot = None
        track = None
        if automatic and (not spot or self.spot_streak):
            track = self._ready_track()
        if not spot and not track:
            return None
        with self.store.transaction():
            if (self.store.mode() != PlaybackMode.LIVE or self.store.current_segment(self.channel)
                    or self.store.next_queued(self.channel) or panel_blocks(self.channel)):
                return None
            if track:
                # The presenter may have reserved this song during preparation.
                if track["id"] in self._reserved_tracks(self.channel, now):
                    self._reset_track()
                    return None
                duration = float(track["seconds"])
                if until is not None:
                    duration = min(duration, until - now)
                if duration < 1.0:
                    return None
                seg = self.store.enqueue_segment(
                    channel=self.channel, kind=SegmentKind.TRACK, duration=duration, speaker="station",
                    programme_key=programme_key,
                    speaker_name=f"{st.name} Auto-DJ", title=f"{track['artist']} - {track['title']}",
                    track_id=track["id"], now=now,
                )
            else:
                assert spot is not None
                seg = self.store.enqueue_segment(
                    channel=self.channel, kind=SegmentKind.SPOT, duration=spot.duration, speaker="station",
                    programme_key=programme_key,
                    speaker_name=st.name, text=spot.spot.words, title=spot.spot.title,
                    audio_file=spot.audio_file, seg_id=spot.segment_id, now=now,
                )
            started = self.store.start_segment(seg["id"], now,
                                               fill=FillSource.STATION if station_id_only else FillSource.STANDBY)
            if started is None:
                raise RuntimeError("Station segment did not acquire the channel")
            if station_id_only and track is None:
                self.store.record_station_play(started, "bumper", None, None, purpose=PlayPurpose.FALLBACK)
        self.on_start(started, idle_notice=bool(started["standby_fill"]) and track is None)
        if track:
            self.source_index = (ROTATION.index(track["source"]) + 1) % len(ROTATION)
            self.recent_tracks = (self.recent_tracks + [track["id"]])[-16:]
        else:
            self.spot = None
            self.recent_spots = (self.recent_spots + [spot.spot.id])[-10:]
        return started
