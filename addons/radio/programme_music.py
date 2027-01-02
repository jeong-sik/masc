"""Operator-published instrumental recordings and their musical handoff points."""
from __future__ import annotations

import asyncio
from dataclasses import dataclass
from enum import StrEnum
import hashlib
import logging
import math
from pathlib import Path
import sqlite3
import tomllib
import unicodedata

from audio_files import AudioStamp, MAX_VOICE_BYTES
from models import (FillSource, LiveConfig, PlayPurpose, SegmentKind, identity, plain,
                    programme_label, read_private_file, slug, token)
from voice import _atomic_write_mp3, _mp3_frame_duration, voice_stamp

LOG = logging.getLogger("radio.programme_music")


class MusicKind(StrEnum):
    OPENING = "opening"
    SIGNAL = "signal"
    GAP = "gap"


@dataclass(frozen=True)
class Opening:
    hour: int
    programme: str
    talk_at: float


@dataclass(frozen=True)
class Signal:
    beat: float


@dataclass(frozen=True)
class GapSong:
    """A separate station grant for the credited recording and its underlying master."""
    beat: float
    after_seconds: int
    music_after: float
    original_sha256: str


@dataclass(frozen=True)
class Cue:
    channel: str
    title: str
    filename: str
    stamp: AudioStamp
    seconds: float
    timing: Opening | Signal | GapSong
    sha256: str

    @property
    def kind(self) -> MusicKind:
        if isinstance(self.timing, GapSong):
            return MusicKind.GAP
        return MusicKind.OPENING if isinstance(self.timing, Opening) else MusicKind.SIGNAL

    def handoff(self, started: float, now: float) -> float:
        if isinstance(self.timing, Opening):
            return max(now, started + self.timing.talk_at)
        beat = self.timing.beat
        if isinstance(self.timing, GapSong):
            # Keep the spoken credit with the first beat. A ready turn can
            # leave the rest of the recording unused.
            started += self.timing.music_after
            return max(now, started + max(1, math.ceil((now - started) / beat)) * beat)
        return max(now, started + math.ceil(max(0, now - started) / beat) * beat)


def _positive(value):
    if type(value) not in (int, float) or not math.isfinite(value) or value <= 0:
        raise ValueError("Expected a positive, finite musical cue")
    return float(value)


def _recording(row, kind, directory, cache):
    keys = {"channel", "title", "sha256"}
    extra = {"start_hour", "programme", "talk_at"} if kind is MusicKind.OPENING else {"bpm"}
    if kind is MusicKind.GAP:
        extra.update(("after_seconds", "music_after", "original_sha256"))
    if not isinstance(row, dict) or set(row) != keys | extra:
        raise ValueError("Invalid programme music entry")
    channel, title = slug(row["channel"], "channel"), plain(row["title"], 160)
    digest = token(row["sha256"])
    audio = read_private_file(directory / (digest + ".mp3"), max_bytes=MAX_VOICE_BYTES)
    if hashlib.sha256(audio).hexdigest() != digest:
        raise ValueError("Programme recording does not match the approved master")
    seconds = _mp3_frame_duration(audio, fixed=False)
    if kind is MusicKind.OPENING:
        hour = row["start_hour"]
        mark = _positive(row["talk_at"])
        if type(hour) is not int or not 0 <= hour < 24 or mark >= seconds:
            raise ValueError("Opening needs a broadcast hour and a point within the recording")
        # This is a reference to a title approved by the programme desk.
        # Only an exact match on channel, hour and title can play it.
        programme = programme_label(row["programme"], 160)
        timing = Opening(hour, unicodedata.normalize("NFC", programme.strip()), mark)
    else:
        beat = _positive(60 / _positive(row["bpm"]))
        if beat > seconds or not math.isfinite(seconds / beat):
            raise ValueError("The signal must include a complete beat")
        if kind is MusicKind.GAP:
            delay, lead, master = row["after_seconds"], _positive(row["music_after"]), token(row["original_sha256"])
            if type(delay) is not int or delay <= 0 or lead + beat >= seconds or master == digest:
                raise ValueError("Gap music requires an announcement window, a credit and a separate original")
            timing = GapSong(beat, delay, lead, master)
        else:
            timing = Signal(beat)
    filename = "theme-" + identity(kind, row) + ".mp3"
    dest = cache / filename
    if not voice_stamp(cache, filename) or read_private_file(dest, max_bytes=MAX_VOICE_BYTES) != audio:
        _atomic_write_mp3(dest, audio)
    stamp = voice_stamp(cache, filename)
    if not stamp:
        raise ValueError("Cannot serve the programme recording")
    return Cue(channel, title, filename, stamp, seconds, timing, digest)


def _load(path: Path, cache: Path) -> dict[str, Cue]:
    doc = tomllib.loads(read_private_file(path).decode("utf-8"))
    if set(doc) - {"station_owned", *MusicKind} or doc.get("station_owned") is not True:
        raise ValueError("Only confirmed station-owned music may be published")
    keys = set()
    assigned = set()
    library = {}
    for kind in MusicKind:
        rows = doc.get(kind, [])
        if not isinstance(rows, list):
            raise ValueError("Programme music entries must be arrays")
        for row in rows:
            cue = _recording(row, kind, path.parent / "programme-music", cache)
            opening = cue.timing if isinstance(cue.timing, Opening) else None
            key = (cue.channel, kind, opening.hour if opening else cue.sha256)
            # Entries are loaded in MusicKind order, openings and signals first.
            if isinstance(cue.timing, GapSong):
                if (cue.channel, cue.sha256) in assigned:
                    raise ValueError("A credited gap recording must have one assignment per channel")
                key = (cue.channel, kind, cue.timing.original_sha256)
            assigned.add((cue.channel, cue.sha256))
            if key in keys:
                raise ValueError("Ambiguous programme music assignment")
            keys.add(key)
            library[cue.filename] = cue
    return library


class ProgrammeMusic:
    """A candidate file is never a publication. Swap only a fully verified manifest."""

    def __init__(self, config, store):
        self.path = config.data_dir / "programme-music.toml" if config.data_dir else None
        self.store = store
        self.cache = store.audio_dir
        self.revision = None
        self.library: dict[str, Cue] = {}
        self.error = False

    async def refresh(self):
        if not self.path:
            return
        revision = LiveConfig._stamp(self.path)
        if revision == self.revision and not self.error:
            return
        try:
            library = await asyncio.to_thread(_load, self.path, self.cache) if revision else {}
            if LiveConfig._stamp(self.path) != revision:
                return
            self.store.credit_signal_masters({
                cue.filename: cue.sha256 for cue in library.values() if cue.kind is MusicKind.SIGNAL
            })
        except (OSError, ValueError, TypeError, OverflowError, RecursionError, sqlite3.Error) as exc:
            if not self.error:
                LOG.warning("Programme music unavailable (%s)", type(exc).__name__)
            self.error, self.library = True, {}
            return
        self.revision, self.library, self.error = revision, library, False

    def lookup(self, channel, *, show=None, excluded=frozenset()):
        if not self.library or LiveConfig._stamp(self.path) != self.revision:
            return None
        for cue in self.library.values():
            if cue.channel != channel or isinstance(cue.timing, GapSong):
                continue
            if isinstance(cue.timing, Opening):
                if not show or (cue.timing.hour, cue.timing.programme) != (show.start_hour, show.title):
                    continue
            elif show or cue.sha256 in excluded or cue.filename in excluded:
                continue
            if self.available(cue.filename):
                return cue
        return None

    def has_gap_songs(self, channel: str) -> bool:
        return any(cue.channel == channel and isinstance(cue.timing, GapSong) for cue in self.library.values())

    def gap_masters(self) -> set[str]:
        return {cue.timing.original_sha256 for cue in self.library.values() if isinstance(cue.timing, GapSong)}

    def gap_songs(self, channel: str, announcement_seconds: float):
        if self.error or not self.library or LiveConfig._stamp(self.path) != self.revision:
            return
        for cue in self.library.values():
            if (cue.channel == channel and isinstance(cue.timing, GapSong)
                    and announcement_seconds >= cue.timing.after_seconds and self.available(cue.filename)):
                yield cue

    def available(self, filename):
        cue = self.library.get(filename)
        return bool(cue and voice_stamp(self.cache, filename) == cue.stamp)

    @staticmethod
    def signal_info(cue: Cue) -> dict:
        return {"title": cue.title, "beat_seconds": cue.timing.beat, "seconds": cue.seconds}

    def status(self, channel, show):
        result = {"error": self.error}
        if show and (cue := self.lookup(channel, show=show)):
            result["opening"] = {"title": cue.title, "talk_at": cue.timing.talk_at, "seconds": cue.seconds}
        if cue := self.lookup(channel):
            result["signal"] = self.signal_info(cue)
        return result

    def next_handoff(self, segment: dict | None, now: float) -> float:
        """Time a newly authorized line would use, including a musical exit."""
        if not segment or segment["ends_at"] is None:
            return now
        end = max(now, segment["ends_at"])
        if cue := self.library.get(segment.get("audio_file")):
            # The scheduled exit and the actual cut must agree even when
            # the clock returns to beat zero after sound already went out.
            if cue.kind is not MusicKind.OPENING and (heard := self.store.heard_song(segment["id"])) is not None:
                now = max(now, heard)
            return min(end, cue.handoff(segment["started_at"], now))
        return end

    def opening(self, ch, show, start, end, now, previous_tick):
        cue = self.lookup(ch.id, show=show)
        if not cue:
            return None
        # Only an observed transition or the end of its booked announcements
        # can offer the slot. Reconnection, a roster edit and STOP are not starts.
        if not self.store.opening_available(ch.id, start, end, now, previous_tick, cue.seconds):
            return None
        return cue

    def start(self, cue, *, now, until, programme, station, opening_at=None,
              segment_id=None, purpose=PlayPurpose.TRANSITION):
        if until <= now or not self.available(cue.filename):
            return None
        store = self.store
        with store.transaction():
            if store.current_segment(cue.channel):
                return None
            if isinstance(cue.timing, GapSong) and (
                    now + cue.seconds > until or store.next_queued(cue.channel)
                    or LiveConfig._stamp(self.path) != self.revision):
                return None
            # The real slot owns the opening, regardless of host substitution,
            # connection, catalogue edits, clock corrections or worker restart.
            sid = identity("programme-opening", cue.channel, opening_at) if opening_at is not None else segment_id
            if sid and store.get_segment(sid):
                return None
            item = store.enqueue_segment(
                channel=cue.channel, kind=SegmentKind.SPOT, programme_key=programme, seg_id=sid,
                duration=cue.seconds, speaker="station", speaker_name=station,
                title=cue.title, audio_file=cue.filename, now=now,
            )
            segment = store.start_segment(item["id"], now, until=min(now + cue.seconds, until),
                                          fill=FillSource.STATION)
            if not segment:
                raise RuntimeError("The station could not start its instrumental recording")
            if isinstance(cue.timing, GapSong):
                store.record_station_play(segment, cue.kind.value, None, until,
                                          original_sha256=cue.timing.original_sha256, broadcast_sha256=cue.sha256,
                                          purpose=purpose)
                store.record_interlude(item["id"], now + cue.timing.music_after)
            else:
                store.record_station_play(segment, cue.kind.value, None, until,
                                          original_sha256=cue.sha256 if cue.kind is MusicKind.SIGNAL else None,
                                          purpose=purpose)
            return segment
