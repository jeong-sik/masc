"""One channel's uncommitted station audio. Only the broadcast clock takes it."""

from __future__ import annotations

import asyncio
from dataclasses import dataclass
import logging
import math
import secrets
import subprocess

from models import LiveConfig, PlaybackMode, SegmentKind, Spot, StationConfig, TrackSource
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
    def __init__(self, channel: str, store: RadioStore, config: LiveConfig, voice: VoiceSynthesizer):
        self.channel = channel
        self.store = store
        self.config = config
        self.voice = voice
        self.spot: PreparedSpot | None = None
        self.pending: asyncio.Task[PreparedSpot | None] | None = None
        self.track_id: str | None = None
        self.source_index = 0
        self.recent_tracks: list[str] = []
        self.recent_spots: list[str] = []
        self.spot_streak = 0
        self.at_boundary = False
        self._retry_at = 0.0
        self._planned_for: str | None = None

    def clear(self):
        self.spot = None
        self.track_id = None
        self.at_boundary = False
        self._planned_for = None
        if self.pending and not self.pending.done():
            self.pending.cancel()
        elif self.pending:
            self.pending = None

    def on_start(self, segment: dict):
        self.at_boundary = False
        self._planned_for = None
        self.track_id = None
        self.spot_streak = self.spot_streak + 1 if segment["kind"] == SegmentKind.SPOT else 0

    def _pick_track(self, avoid: str | None) -> str | None:
        tracks = self.store.list_tracks(limit=200)
        pools: dict[str, list[str]] = {}
        for track in tracks:
            if track["seconds"] > 0:
                pools.setdefault(track["source"], []).append(track["id"])
        for source in ROTATION[self.source_index:] + ROTATION[:self.source_index]:
            candidates = [t for t in pools.get(source, []) if t != avoid]
            if candidates:
                fresh = [t for t in candidates if t not in self.recent_tracks]
                ready = fresh or candidates
                if source in (TrackSource.APPLE_MUSIC, TrackSource.SPOTIFY):
                    prepared = {t["id"] for t in tracks if t.get("fallback_video")}
                    ready = [tid for tid in ready if tid in prepared] or ready
                return secrets.choice(ready)
        return avoid if avoid and any(avoid in pool for pool in pools.values()) else None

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

    def prepare(self, current: dict | None, st: StationConfig, now: float, *, automatic: bool):
        """Render off air. A prepared item never occupies a DJ's queue slot."""
        spots = tuple(self.config.spots)
        if self.pending and self.pending.done():
            done, self.pending = self.pending, None
            if not done.cancelled() and not done.cancelling():
                self.spot = done.result()
                if self.spot is None:
                    self._retry_at = now + 60.0
        ready = self.spot
        if ready and (ready.spot not in spots or ready.language != st.language
                      or not (self.store.audio_dir / ready.audio_file).is_file()):
            self.spot = None
        segment_id = current["id"] if current else None
        if automatic and self._planned_for != segment_id and current:
            self.track_id = self._pick_track(current.get("track_id"))
            self._planned_for = segment_id
        if (spots and self.spot is None and self.pending is None
                and self.spot_streak < st.max_consecutive_spots and now >= self._retry_at):
            choices = [s for s in spots if s.id not in self.recent_spots] or spots
            self.pending = asyncio.create_task(self._render(secrets.choice(choices), st.language))

    def take(self, st: StationConfig, now: float, *, automatic: bool, until: float | None) -> dict | None:
        """Publish only after the host queue, panel and stage have had priority."""
        spot = self.spot if self.spot_streak < st.max_consecutive_spots else None
        if until is not None and spot and now + spot.duration > until:
            spot = None
        track = None
        if automatic and (not spot or self.spot_streak):
            track = self.store.get_track(self.track_id) if self.track_id else None
            if not track and self.store.count_tracks():
                track_id = self._pick_track(None)
                track = self.store.get_track(track_id) if track_id else None
        if not spot and not track:
            return None
        with self.store.transaction():
            if (self.store.mode() != PlaybackMode.LIVE or self.store.current_segment(self.channel)
                    or self.store.next_queued(self.channel) or self.store.count_open_panel_asks(self.channel)):
                return None
            if track:
                duration = float(track["seconds"])
                if until is not None:
                    duration = min(duration, until - now)
                if duration < 1.0:
                    return None
                seg = self.store.enqueue_segment(
                    channel=self.channel, kind=SegmentKind.TRACK, duration=duration, speaker="station",
                    speaker_name=f"{st.name} Auto-DJ", title=f"{track['artist']} - {track['title']}",
                    track_id=track["id"], now=now,
                )
            else:
                assert spot is not None
                seg = self.store.enqueue_segment(
                    channel=self.channel, kind=SegmentKind.SPOT, duration=spot.duration, speaker="station",
                    speaker_name=st.name, text=spot.spot.words, title=spot.spot.title,
                    audio_file=spot.audio_file, seg_id=spot.segment_id, now=now,
                )
            started = self.store.start_segment(seg["id"], now)
            if started is None:
                raise RuntimeError("Station segment did not acquire the channel")
        self.on_start(started)
        if track:
            self.source_index = (ROTATION.index(track["source"]) + 1) % len(ROTATION)
            self.recent_tracks = (self.recent_tracks + [track["id"]])[-16:]
        else:
            self.spot = None
            self.recent_spots = (self.recent_spots + [spot.spot.id])[-10:]
        return started
