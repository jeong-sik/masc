"""Sample-addressed two-hour programmes. Long music beds are virtual, not copied."""

from array import array
from dataclasses import asdict, dataclass
import hashlib
import json
import os
from pathlib import Path
import re
import sys

from editorial import Step
from lineup import ROUNDS, SLOT_SECONDS
from protocol import InvalidInput

RATE = 44100
CHANNELS = 2
FRAME_BYTES = CHANNELS * 2  # signed 16-bit little-endian stereo
SLOT_FRAMES = SLOT_SECONDS * RATE
ROUND_FRAMES = SLOT_FRAMES // ROUNDS
# Half a second of gain ramp where a song is cut at a clock boundary.
FADE_FRAMES = RATE // 2


class AudioError(Exception):
    """Only fixed error codes travel to Keeper records."""


def asset_path(root, digest, suffix):
    if not isinstance(digest, str) or not re.fullmatch(r"[0-9a-f]{64}", digest):
        raise AudioError("invalid_asset")
    return root / (digest + suffix)


def digest_file(path):
    with path.open("rb") as source:
        return hashlib.file_digest(source, "sha256").hexdigest()


@dataclass(frozen=True)
class Clip:
    digest: str
    frames: int
    title: str
    speaker: str | None = None
    step: Step | None = None

    def __post_init__(self):
        if type(self.frames) is not int or self.frames <= 0 or (self.speaker is None) != (self.step is None):
            raise AudioError("invalid_clip")


@dataclass(frozen=True)
class Cue:
    duration: int
    clips: tuple[Clip, ...]

    def __post_init__(self):
        if not self.clips or type(self.duration) is not int or self.duration <= 0:
            raise AudioError("invalid_cue")
        if any(c.speaker for c in self.clips) and (len(self.clips) != 1 or self.duration != self.clips[0].frames):
            raise AudioError("incomplete_speech")

    def locate(self, offset):
        position = offset % sum(c.frames for c in self.clips)
        for clip in self.clips:
            if position < clip.frames:
                return clip, position
            position -= clip.frames
        raise AudioError("invalid_cue")


def fade(pcm, remaining):
    """Apply only the part of the fade that intersects this read."""
    frames = len(pcm) // FRAME_BYTES
    if remaining - frames >= FADE_FRAMES:
        return pcm
    samples = array("h", pcm)
    if sys.byteorder != "little":
        samples.byteswap()
    for i in range(max(0, remaining - FADE_FRAMES), frames):
        gain = (remaining - i - 1) / FADE_FRAMES
        for j in (i * CHANNELS, i * CHANNELS + 1):
            samples[j] = round(samples[j] * gain)
    if sys.byteorder != "little":
        samples.byteswap()
    return samples.tobytes()


@dataclass(frozen=True)
class Reel:
    cues: tuple[Cue, ...]

    def __post_init__(self):
        if sum(c.duration for c in self.cues) != SLOT_FRAMES:
            raise AudioError("incomplete_reel")

    @classmethod
    def reserve(cls, songs):
        return cls((Cue(SLOT_FRAMES, tuple(songs)),))

    @classmethod
    def episode(cls, rounds, songs):
        # Each half-hour has three music breaks: after the introduction, the
        # opening arguments and the replies. Always leave room for the close.
        cues = []
        offset = 0
        for speeches in rounds:
            music = ROUND_FRAMES - sum(clip.frames for clip in speeches)
            breaks = (Step.OPEN, Step.POSITION_B, Step.REPLY_B)
            if music < len(breaks) or not songs:
                raise AudioError("round_overrun")
            share, extra = divmod(music, len(breaks))
            for clip in speeches:
                cues.append(Cue(clip.frames, (clip,)))
                if clip.step in breaks:
                    duration = share + (breaks.index(clip.step) < extra)
                    playlist = tuple(songs[offset:] + songs[:offset])
                    cues.append(Cue(duration, playlist))
                    # Start at the song after the last one heard, even on a cut.
                    elapsed = (duration - 1) % sum(c.frames for c in playlist)
                    for item in playlist:
                        offset = (offset + 1) % len(songs)
                        if elapsed < item.frames:
                            break
                        elapsed -= item.frames
        return cls(tuple(cues))

    def locate(self, frame):
        if not 0 <= frame < SLOT_FRAMES:
            raise InvalidInput("Outside this transmission")
        for cue in self.cues:
            if frame < cue.duration:
                clip, position = cue.locate(frame)
                return clip, position, cue.duration - frame
            frame -= cue.duration
        raise AudioError("incomplete_reel")

    def read(self, bank, frame, count):
        if frame < 0 or count < 0 or frame + count > SLOT_FRAMES:
            raise InvalidInput("Outside this transmission")
        pcm = bytearray()
        while count:
            clip, position, left = self.locate(frame)
            size = min(count, left, clip.frames - position)
            part = bank.read(clip, position, size)
            if clip.speaker is None and clip.frames - position > left:
                part = fade(part, left)
            pcm.extend(part)
            frame += size
            count -= size
        return bytes(pcm)

    def save(self, root):
        payload = json.dumps([asdict(cue) for cue in self.cues], ensure_ascii=False,
                             separators=(",", ":")).encode()
        digest = hashlib.sha256(payload).hexdigest()
        path = asset_path(root, digest, ".json")
        temporary = path.with_suffix(".partial")
        temporary.write_bytes(payload)
        temporary.replace(path)
        return digest

    @classmethod
    def load(cls, root, digest):
        try:
            payload = asset_path(root, digest, ".json").read_bytes()
            if hashlib.sha256(payload).hexdigest() != digest:
                raise AudioError("reel_changed")
            return cls(tuple(Cue(c["duration"], tuple(Clip(**item) for item in c["clips"]))
                             for c in json.loads(payload)))
        except (OSError, ValueError, KeyError, TypeError) as error:
            raise AudioError("reel_unavailable") from error


class Bank:
    def __init__(self, music: Path, speech: Path):
        self.music = music
        self.speech = speech
        self.verified = {}

    def path(self, clip):
        return asset_path(self.music if clip.speaker is None else self.speech, clip.digest, ".pcm")

    def verify(self, clip):
        """Hash full files off the clock. A live read only accepts this exact file."""
        path = self.path(clip)
        try:
            with path.open("rb") as stream:
                info = stream_stat(stream)
                if info[1] != clip.frames * FRAME_BYTES:
                    raise AudioError("clip_truncated")
                if self.verified.get(path) != info:
                    if hashlib.file_digest(stream, "sha256").hexdigest() != clip.digest or stream_stat(stream) != info:
                        raise AudioError("clip_changed")
                    self.verified[path] = info
        except OSError as error:
            raise AudioError("clip_unavailable") from error

    def read(self, clip, position, size):
        path = self.path(clip)
        try:
            with path.open("rb") as stream:
                info = stream_stat(stream)
                if info[1] != clip.frames * FRAME_BYTES:
                    raise AudioError("clip_truncated")
                if self.verified.get(path) != info:
                    raise AudioError("clip_not_verified")
                stream.seek(position * FRAME_BYTES)
                data = stream.read(size * FRAME_BYTES)
                if len(data) != size * FRAME_BYTES or stream_stat(stream) != info:
                    raise AudioError("clip_changed")
                return data
        except OSError as error:
            raise AudioError("clip_unavailable") from error


def stream_stat(stream):
    info = os.fstat(stream.fileno())
    return info.st_ino, info.st_size, info.st_mtime_ns, info.st_ctime_ns
