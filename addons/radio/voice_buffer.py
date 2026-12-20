"""A single encrypted lookahead per tuned receiver. Keys follow actual playout."""

from __future__ import annotations

import asyncio
from collections import OrderedDict
from dataclasses import dataclass
from pathlib import Path
import secrets

from audio_files import AudioStamp, read_voice_safe, stat_voice_safe
from models import PlaybackMode, SegmentKind, playing_at

try:
    from cryptography.hazmat.primitives.ciphers.aead import AESGCM
except ImportError:
    AESGCM = None

# Limit speculative transfers. Larger audio still uses the normal live route.
MAX_BUFFER_BYTES = 2 * 1024 * 1024
CACHE_SLOTS = 8


@dataclass(frozen=True)
class SealedVoice:
    filename: str
    stamp: AudioStamp
    wire: bytes
    key: bytes


def _seal(directory: Path, channel: str, segment: str, filename: str) -> SealedVoice | None:
    loaded = read_voice_safe(directory, filename, max_bytes=MAX_BUFFER_BYTES)
    if loaded is None:
        return None
    stamp, audio = loaded
    key = AESGCM.generate_key(bit_length=256)
    nonce = secrets.token_bytes(12)
    ciphertext = AESGCM(key).encrypt(nonce, audio, f"{channel}/{segment}".encode())
    return SealedVoice(filename, stamp, nonce + ciphertext, key)


class VoiceBuffer:
    def __init__(self, air):
        self.air = air
        self.store = air.store
        self.cache: OrderedDict[tuple[str, str], SealedVoice] = OrderedDict()
        self.lock = asyncio.Lock()

    @property
    def available(self) -> bool:
        return AESGCM is not None

    def _next(self, channel: str) -> tuple[str, str] | None:
        if not self.available or self.store.mode() != PlaybackMode.LIVE:
            return None
        st = self.air.config.station
        ch = st.channel(channel)
        current = self.store.current_segment(channel)
        now = float(self.air.clock())
        if not ch.enabled or not playing_at(current, now):
            return None
        if not 0 < current["ends_at"] - now <= st.voice_lookahead_seconds:
            return None
        queued = self.store.next_queued(channel)
        if queued:
            if queued["kind"] in (SegmentKind.VOICE, SegmentKind.SPOT) and queued.get("audio_file"):
                return queued["id"], queued["audio_file"]
            return None
        return self.air.next_station_voice(ch, st, now, current)

    def describe(self, channel: str, payload: dict):
        """Only a currently airing segment can release the key to its own bytes."""
        current = payload.get("playing")
        if not self.available or payload["state"] != "live" or not current:
            return
        entry = self.cache.get((channel, current["id"]))
        if (entry and current["audio_url"] == f"/voice/{entry.filename}"
                and stat_voice_safe(self.store.audio_dir, entry.filename) == entry.stamp):
            live = self.store.current_segment(channel)
            if (self.store.mode() == PlaybackMode.LIVE and self.air.config.station.channel(channel).enabled
                    and playing_at(live, float(self.air.clock())) and live["id"] == current["id"]
                    and live["audio_file"] == entry.filename):
                current["buffer_key"] = entry.key.hex()
        if current["remaining"] <= self.air.config.station.voice_lookahead_seconds:
            candidate = self._next(channel)
            if candidate:
                payload["next_voice_id"] = candidate[0]

    async def read(self, channel: str, segment: str) -> bytes | None:
        candidate = self._next(channel)
        if not candidate or candidate[0] != segment:
            return None
        key = channel, segment
        filename = candidate[1]
        async with self.lock:
            if self._next(channel) != candidate:
                return None
            cached = self.cache.get(key)
            if (cached and cached.filename == filename
                    and stat_voice_safe(self.store.audio_dir, filename) == cached.stamp):
                self.cache.move_to_end(key)
                return cached.wire
            entry = await asyncio.to_thread(_seal, self.store.audio_dir, channel, segment, filename)
            if (entry is None or self._next(channel) != candidate
                    or stat_voice_safe(self.store.audio_dir, filename) != entry.stamp):
                return None
            self.cache[key] = entry
            self.cache.move_to_end(key)
            while len(self.cache) > CACHE_SLOTS:
                self.cache.popitem(last=False)
            return entry.wire
