"""Ready station announcements and explicitly cleared musical interludes.

The library contains station material only. Presenter and guest lines still
come from their live calls. Nothing here searches the ordinary song catalog.
"""

from __future__ import annotations

from dataclasses import dataclass
import hashlib
import json
import math
from pathlib import Path
import re
import secrets
import stat

from models import plain, read_private_file, spoken
from voice import MAX_MP3_BYTES, _atomic_write_mp3


@dataclass(frozen=True)
class StationClip:
    title: str
    notice: str
    filename: str
    duration: float
    music_after: float | None


class StationBreaks:
    def __init__(self, root: Path, clips: list[StationClip]):
        self.root = root
        self.short = [c for c in clips if c.music_after is None]
        self.music = [c for c in clips if c.music_after is not None]
        if not self.short or not self.music:
            raise ValueError("Provide both station notices and announced music")
        self.recent: dict[tuple[str, bool], list[str]] = {}

    @property
    def library(self) -> set[str]:
        return {c.filename for c in self.short + self.music}

    def select(self, channel: str, *, music: bool, remaining: float | None) -> StationClip | None:
        history = self.recent.setdefault((channel, music), [])
        clips = self.music if music else self.short
        valid = []
        for clip in clips:
            try:
                info = (self.root / clip.filename).lstat()
            except OSError:
                continue
            if stat.S_ISREG(info.st_mode) and info.st_size:
                valid.append(clip)
        if remaining is not None:
            # Never announce an original without time to reach its first bar.
            if music:
                valid = [c for c in valid if c.duration <= remaining]
            else:
                fitting = [c for c in valid if c.duration <= remaining]
                valid = fitting or sorted(valid, key=lambda c: c.duration)[:1]
        if not valid:
            return None
        window = min(8, len(valid) - 1)
        recent = history[-window:] if window else []
        return secrets.choice([c for c in valid if c.filename not in recent] or valid)

    def started(self, channel: str, clip: StationClip):
        history = self.recent.setdefault((channel, clip.music_after is not None), [])
        history.append(clip.filename)
        del history[:-8]


def load_breaks(data_dir: Path | None, audio_dir: Path) -> StationBreaks | None:
    if data_dir is None:
        return None
    index = data_dir / "station-breaks.json"
    if not index.exists():
        return None
    doc = json.loads(read_private_file(index))
    if not isinstance(doc, dict) or doc.get("version") != 1 or not isinstance(doc.get("clips"), list):
        raise ValueError("Invalid station-breaks.json")
    clips: list[StationClip] = []
    seen = set()
    for row in doc["clips"]:
        if not isinstance(row, dict):
            raise ValueError("Invalid station break entry")
        digest = row.get("sha256")
        if not isinstance(digest, str) or not re.fullmatch(r"[a-f0-9]{64}", digest) or digest in seen:
            raise ValueError("Invalid or repeated station break digest")
        seen.add(digest)
        duration = row.get("seconds")
        offset = row.get("music_after")
        if type(duration) not in (int, float) or not math.isfinite(duration) or duration <= 0:
            raise ValueError("Missing station break duration")
        if offset is not None and (type(offset) not in (int, float) or not 0 < offset < duration):
            raise ValueError("Station music needs a spoken introduction")
        clip = StationClip(plain(row.get("title"), 120), spoken(row.get("notice"), 480),
                           f"station-{digest}.mp3", duration, offset)
        audio = read_private_file(data_dir / "station-breaks" / f"{digest}.mp3", max_bytes=MAX_MP3_BYTES)
        if not audio or hashlib.sha256(audio).hexdigest() != digest:
            raise ValueError("Station recording differs from its prepared audio")
        target = audio_dir / clip.filename
        if not target.exists() or read_private_file(target, max_bytes=MAX_MP3_BYTES) != audio:
            _atomic_write_mp3(target, audio)
        clips.append(clip)
    return StationBreaks(audio_dir, clips)
