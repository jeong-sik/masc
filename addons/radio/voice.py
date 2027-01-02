"""Voice synthesis pipeline for the unified Radio Lane Add-on.

Fallback chain:
1. ElevenLabs REST or dialogue WebSocket (when voice ID + key are available and not cooling down)
2. MASC Runtime TTS (`masc voice-render` — OpenAI/MLX/ElevenLabs configured in runtime.toml)
3. Local Supertonic ONNX (`say_live.py` with configured venv + model)
4. macOS `say` via stdin (`-f -`, never argv) + `ffmpeg` to MP3

When FFmpeg is available, rendered speech is mastered with brief lead-in and
tail silence padding for handoffs between songs and speech.
"""

from __future__ import annotations

import asyncio
import base64
from collections.abc import Callable, Iterator
from dataclasses import dataclass
from enum import StrEnum
from functools import lru_cache
import hashlib
import http.client
import json
import logging
import os
from pathlib import Path
import re
import secrets
import shutil
import subprocess
import tempfile
import threading
import time
import urllib.error
import urllib.request

from audio_files import AudioStamp, read_voice_safe, stat_voice_safe
from fed_program import run_fed
from models import (
    DIALOGUE_FIRST_AUDIO_TIMEOUT_SECONDS,
    FFMPEG_ENCODE_TIMEOUT_SECONDS,
    LOCAL_TTS_TIMEOUT_SECONDS,
    TTS_HTTP_TIMEOUT_SECONDS,
    DialogueModel,
    LiveConfig,
    SpeechProfile,
    StationConfig,
    VoiceRoute,
    canonical,
    identity,
    read_private_file,
)
from voice_health import Engine, Reason, VoiceHealth, refusal, runtime_refusal
from spot_mix import (DEFAULT_KIND, FALLBACK_GENRES, WARM_MOODS, elevenlabs_spot_voice_settings,
                      fallback_voice, handover_expression, mix_spot_sync, spot_settings, station_chime_expression)

LOG = logging.getLogger("radio.voice")

VOICE_ID_RE = re.compile(r"[A-Za-z0-9]{10,48}")
MAX_MP3_BYTES = 16 * 1024 * 1024
ELEVENLABS_BASE = "https://api.elevenlabs.io/v1/text-to-speech"
DEFAULT_ELEVENLABS_MODEL = "eleven_multilingual_v2"
DIALOGUE_FIRST_AUDIO_TIMEOUT = float(DIALOGUE_FIRST_AUDIO_TIMEOUT_SECONDS)
TTS_HTTP_TIMEOUT = float(TTS_HTTP_TIMEOUT_SECONDS)
# A live line must be ready while the segment before it still plays.
SUPERTONIC_LIVE_TIMEOUT_SECONDS = float(LOCAL_TTS_TIMEOUT_SECONDS)
SUPERTONIC_LIVE_ENCODE_TIMEOUT_SECONDS = float(FFMPEG_ENCODE_TIMEOUT_SECONDS)


@dataclass(frozen=True)
class VoiceTimeouts:
    """Per-call timeout snapshot copied on the event loop from StationConfig."""

    tts_http_timeout_seconds: float | None = None
    dialogue_first_audio_timeout_seconds: float | None = None
    ffmpeg_encode_timeout_seconds: float | None = None
    local_tts_timeout_seconds: float | None = None

    @classmethod
    def from_station(cls, station: StationConfig) -> VoiceTimeouts:
        return cls(
            tts_http_timeout_seconds=float(station.tts_http_timeout_seconds),
            dialogue_first_audio_timeout_seconds=float(station.dialogue_first_audio_timeout_seconds),
            ffmpeg_encode_timeout_seconds=float(station.ffmpeg_encode_timeout_seconds),
            local_tts_timeout_seconds=float(station.local_tts_timeout_seconds),
        )
SUPERTONIC_STYLES = ("F1", "M1", "F2", "M2")
STDERR_TAIL_CHARS = 500


def _stderr_tail(stderr: bytes | None) -> str:
    """The end of what a failed subprocess wrote, enough to name the cause."""
    return (stderr or b"").decode("utf-8", "replace").strip()[-STDERR_TAIL_CHARS:] or "(no output)"


def voice_stamp(audio_dir: Path, name: str) -> AudioStamp | None:
    """Share the receiver's file identity check with playout and the station reel."""
    return stat_voice_safe(audio_dir, name)


class SpeechTiming(StrEnum):
    """Keep the provider's entire recording, with routing-specific padding and gain."""

    NORMAL = "adelay=1000:all=1,apad=pad_dur=0.9"
    QUESTION = "adelay=1000:all=1,apad=pad_dur=0.12"
    REPLY = "adelay=300:all=1,apad=pad_dur=0.9"
    BACKCHANNEL = "volume=0.45"
    PICKUP = "adelay=80:all=1,apad=pad_dur=0.16"
    CLOSING = "adelay=80:all=1,apad=pad_dur=0.9"


def _layer3_frame(audio: bytes, pos: int, *, fixed: bool) -> tuple[int, float]:
    """Read an MPEG 1, 2 or 2.5 Layer III frame header, including VBR runtime audio."""
    if pos + 4 > len(audio) or audio[pos] != 0xFF or audio[pos + 1] & 0xE6 != 0xE2:
        raise ValueError("Invalid dialogue frame")
    version = (audio[pos + 1] >> 3) & 3
    rate = audio[pos + 2] >> 4
    sample = (audio[pos + 2] >> 2) & 3
    padding = (audio[pos + 2] >> 1) & 1
    if version == 1 or rate in (0, 15) or sample == 3:
        raise ValueError("Invalid MPEG version, bitrate or sampling rate")
    if fixed and (version, rate, sample) != (3, 9, 0):
        raise ValueError("Expected mp3_44100_128")
    hz = (44100, 48000, 32000)[sample]
    if version == 3:
        kbps = (32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320)[rate - 1]
        return 144000 * kbps // hz + padding, 1152 / hz
    kbps = (8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160)[rate - 1]
    hz //= 2 if version == 2 else 4
    return 72000 * kbps // hz + padding, 576 / hz


def _mp3_frame_duration(audio: bytes, *, fixed: bool = True) -> float:
    """Sum the complete audio frames, rejecting truncated encodings before mastering."""
    start = 0
    if audio.startswith(b"ID3"):
        if len(audio) < 10 or any(b & 0x80 for b in audio[6:10]):
            raise ValueError("Invalid ID3 size")
        for b in audio[6:10]:
            start = (start << 7) | b
        start += 10
        if audio[3] == 4 and audio[5] & 0x10:
            start += 10  # Optional ID3v2.4 footer
    size, seconds = _layer3_frame(audio, start, fixed=fixed)
    pos = start + size
    # Some encoders declare the full stream size before the first audio frame.
    mono = audio[start + 3] >> 6 == 3
    mpeg1 = audio[start + 1] & 0x18 == 0x18
    side_info = (17 if mono else 32) if mpeg1 else (9 if mono else 17)
    info = start + 4 + side_info
    # CRC-protected files can place the tag two bytes later. Some encoders
    # still write it at the unprotected offset.
    if not audio[start + 1] & 1 and audio[info + 2:info + 6] in (b"Info", b"Xing"):
        info += 2
    declared_bytes = declared_frames = 0
    frames = 1
    if audio[info:info + 4] in (b"Info", b"Xing"):
        frames = 0
        seconds = 0.0
        if info + 8 > pos:
            raise ValueError("Invalid dialogue metadata")
        flags = int.from_bytes(audio[info + 4:info + 8], "big")
        offset = info + 8
        if flags & 1:
            if offset + 4 > pos:
                raise ValueError("Invalid dialogue metadata")
            declared_frames = int.from_bytes(audio[offset:offset + 4], "big")
            offset += 4
        if flags & 2:
            if offset + 4 > pos:
                raise ValueError("Invalid dialogue metadata")
            declared_bytes = int.from_bytes(audio[offset:offset + 4], "big")
    while pos < len(audio):
        # ID3v1 is exactly 128 bytes and must start at a frame boundary.
        if len(audio) - pos == 128 and audio.startswith(b"TAG", pos):
            break
        size, duration = _layer3_frame(audio, pos, fixed=fixed)
        pos += size
        seconds += duration
        frames += 1
    if pos > len(audio):
        raise ValueError("Truncated dialogue frame")
    if not frames or (declared_frames and declared_frames != frames) or (
        declared_bytes and declared_bytes != pos - start
    ):
        raise ValueError("Incomplete dialogue stream")
    return seconds


class DialogueIssue(StrEnum):
    CLIENT_UNAVAILABLE = "client_unavailable"
    CLIENT_ERROR = "client_error"
    HANDSHAKE = "websocket_handshake"
    CONNECTION = "connection"
    FIRST_AUDIO_TIMEOUT = "first_audio_timeout"
    TIMEOUT = "timeout"
    INVALID_EVENT = "invalid_event"
    PROVIDER_ERROR = "provider_error"
    INVALID_CHUNK = "invalid_chunk"
    AUDIO_LIMIT = "audio_too_large"
    MISSING_FINAL = "missing_final"
    EMPTY_AUDIO = "empty_audio"
    INVALID_MP3 = "invalid_mp3"


@dataclass(frozen=True)
class DialogueFailure:
    """Only local categories and numeric protocol codes reach the station log."""

    reason: DialogueIssue
    http_status: int | None = None
    ws_close_code: int | None = None

    @classmethod
    def from_socket(cls, reason: DialogueIssue, code: int | None) -> DialogueFailure:
        # aiohttp also reports local closures such as 1006. Never log a close
        # reason, which can contain provider responses or the speaker's text.
        value = int(code) if isinstance(code, int) and 1000 <= code < 5000 else None
        return cls(reason, ws_close_code=value)


async def _turbo_dialogue(
    api_key: str,
    voice_id: str,
    words: str,
    *,
    http_timeout: float | None = None,
    first_audio_timeout: float | None = None,
) -> bytes | DialogueFailure:
    """One consented utterance per connection, with its own voice and end marker."""
    try:
        import aiohttp
    except ImportError:
        return DialogueFailure(DialogueIssue.CLIENT_UNAVAILABLE)

    overall_timeout = TTS_HTTP_TIMEOUT if http_timeout is None else http_timeout
    first_timeout = DIALOGUE_FIRST_AUDIO_TIMEOUT if first_audio_timeout is None else first_audio_timeout
    url = ("wss://api.elevenlabs.io/v1/text-to-dialogue/stream-input"
           f"?model_id={DialogueModel.TURBO}&output_format=mp3_44100_128")
    audio = bytearray()
    first_audio = asyncio.timeout(first_timeout)
    try:
        async with (
            asyncio.timeout(overall_timeout),
            first_audio,
            aiohttp.ClientSession() as client,
        ):
            async with client.ws_connect(url, headers={"xi-api-key": api_key}) as ws:
                await ws.send_json({"voices": [voice_id]})
                await ws.send_json({"inputs": [{"voice_id": voice_id, "text": words, "new_turn": False}]})
                await ws.send_json({"close_socket": True})
                async for message in ws:
                    if message.type == aiohttp.WSMsgType.ERROR:
                        return DialogueFailure.from_socket(DialogueIssue.CONNECTION, ws.close_code)
                    if message.type == aiohttp.WSMsgType.BINARY:
                        return DialogueFailure(DialogueIssue.INVALID_EVENT)
                    if message.type != aiohttp.WSMsgType.TEXT:
                        break
                    try:
                        frame = message.json()
                    except ValueError:
                        return DialogueFailure(DialogueIssue.INVALID_EVENT)
                    if not isinstance(frame, dict):
                        return DialogueFailure(DialogueIssue.INVALID_EVENT)
                    if frame.get("error"):
                        return DialogueFailure(DialogueIssue.PROVIDER_ERROR)
                    chunk = frame.get("audio")
                    if chunk is not None:
                        if not isinstance(chunk, str):
                            return DialogueFailure(DialogueIssue.INVALID_CHUNK)
                        try:
                            data = base64.b64decode(chunk, validate=True)
                        except ValueError:
                            return DialogueFailure(DialogueIssue.INVALID_CHUNK)
                        if data and not audio:
                            first_audio.reschedule(None)
                        audio.extend(data)
                        if len(audio) > MAX_MP3_BYTES:
                            return DialogueFailure(DialogueIssue.AUDIO_LIMIT)
                    if frame.get("is_final") is True:
                        if not audio:
                            return DialogueFailure(DialogueIssue.EMPTY_AUDIO)
                        result = bytes(audio)
                        try:
                            _mp3_frame_duration(result)
                        except ValueError:
                            return DialogueFailure(DialogueIssue.INVALID_MP3)
                        return result
                # The iterator consumes CLOSE. Read the code before __aexit__
                # closes the client side of the connection.
                return DialogueFailure.from_socket(DialogueIssue.MISSING_FINAL, ws.close_code)
    except aiohttp.WSServerHandshakeError as exc:
        status = exc.status if isinstance(exc.status, int) and 100 <= exc.status < 600 else None
        return DialogueFailure(DialogueIssue.HANDSHAKE, status)
    except TimeoutError:
        return DialogueFailure(DialogueIssue.FIRST_AUDIO_TIMEOUT if first_audio.expired() else DialogueIssue.TIMEOUT)
    except (aiohttp.ClientError, OSError):
        return DialogueFailure(DialogueIssue.CONNECTION)


def _say_voice(listing: str, language: str) -> str | None:
    """Match the installed locale, retaining spaces and localized qualifiers in voice names."""
    locale = language.lower().replace("-", "_")
    primary = locale.split("_", 1)[0]
    alternative = None
    for line in listing.splitlines():
        parts = line.partition("#")[0].rsplit(None, 1)
        if len(parts) != 2:
            continue
        name, code = parts[0].strip(), parts[1].lower()
        if code == locale:
            return name
        if alternative is None and code.split("_", 1)[0] == primary:
            alternative = name
    return alternative


def _probe_mp3_duration(ffprobe: str | None, path: Path) -> float:
    if ffprobe:
        try:
            proc = subprocess.run(
                [
                    ffprobe, "-v", "error", "-show_entries", "format=duration",
                    "-of", "default=noprint_wrappers=1:nokey=1", "--", str(path),
                ],
                capture_output=True, text=True, timeout=6, check=False,
            )
            if proc.returncode == 0 and proc.stdout.strip():
                dur = float(proc.stdout.strip())
                if 0.5 <= dur <= 600.0:
                    return dur
        except (OSError, subprocess.SubprocessError, ValueError):
            pass
    try:
        # A presenter and a panelist share the same playout clock. Count
        # their frames even if the recording used the default voice route.
        if recorded := read_voice_safe(path.parent, path.name, max_bytes=MAX_MP3_BYTES):
            try:
                return _mp3_frame_duration(recorded[1], fixed=False)
            except ValueError:
                pass
        # Last resort for an unrecognized stream, assuming about 96 kbps.
        return max(2.0, min(180.0, path.stat().st_size / 12000.0))
    except OSError:
        return 6.0


def _atomic_write_mp3(dest: Path, data: bytes):
    dest.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    fd, tmp_name = tempfile.mkstemp(prefix=".voice-", suffix=".mp3", dir=dest.parent)
    tmp_path = Path(tmp_name)
    try:
        os.chmod(tmp_path, 0o600)
        with os.fdopen(fd, "wb") as out:
            out.write(data)
        os.replace(tmp_path, dest)
    except BaseException:
        try:
            tmp_path.unlink(missing_ok=True)
        except OSError:
            pass
        raise


@dataclass(frozen=True)
class DialogueChime:
    """A short local station ID rendered once, outside the playout clock."""

    audio: bytes
    duration: float

    @classmethod
    def prepare(cls, ffmpeg: str | None) -> DialogueChime | None:
        if not ffmpeg:
            LOG.warning("Dialogue chime unavailable without FFmpeg")
            return None
        notes = station_chime_expression(stretch=2)
        try:
            result = subprocess.run(
                [ffmpeg, "-nostdin", "-v", "error", "-f", "lavfi", "-i",
                 f"aevalsrc='{notes}':s=44100:d=3", "-af", "afade=t=out:st=2.7:d=0.3",
                 "-c:a", "libmp3lame", "-b:a", "128k", "-f", "mp3", "pipe:1"],
                capture_output=True, check=True, timeout=5,
            )
            return cls(result.stdout, _mp3_frame_duration(result.stdout))
        except (OSError, ValueError, subprocess.SubprocessError) as exc:
            LOG.warning("Dialogue chime unavailable (%s)", type(exc).__name__)
            return None

    @staticmethod
    def segment_id(question_id: str) -> str:
        return identity("radio-dialogue-chime-v1", question_id)

    @classmethod
    def filename(cls, question_id: str) -> str:
        return f"{cls.segment_id(question_id)}.mp3"

    def publish(self, directory: Path, question_id: str) -> Path:
        path = directory / self.filename(question_id)
        _atomic_write_mp3(path, self.audio)
        return path


@dataclass(frozen=True)
class HandoverTone:
    """A locally mastered station cue. The clock only slices whole MPEG frames."""

    audio: bytes
    PREFIX = "handover-"

    @staticmethod
    @lru_cache(maxsize=32)
    def _verified(directory: Path, name: str, stamp: AudioStamp) -> bool:
        data = read_voice_safe(directory, name)
        return bool(data and data[0] == stamp and HandoverTone.filename(data[1]) == name)

    @classmethod
    def filename(cls, audio: bytes) -> str:
        return f"{cls.PREFIX}{hashlib.sha256(audio).hexdigest()}.mp3"

    @classmethod
    def available(cls, directory: Path, name: str) -> bool:
        # The active cue can survive a reel swap or a process restart.
        stamp = voice_stamp(directory, name)
        return bool(stamp and cls._verified(directory, name, stamp))

    @classmethod
    def publish(cls, directory: Path, audio: bytes) -> str | None:
        name = cls.filename(audio)
        if not cls.available(directory, name):
            try:
                _atomic_write_mp3(directory / name, audio)
            except OSError as exc:
                LOG.warning("Handover write failed (%s)", type(exc).__name__)
                return None
        return name if cls.available(directory, name) else None

    @classmethod
    def prepare(cls, ffmpeg: str | None) -> HandoverTone | None:
        if not ffmpeg:
            return None
        try:
            result = subprocess.run(
                [ffmpeg, "-nostdin", "-v", "error", "-f", "lavfi", "-i",
                 f"aevalsrc='{handover_expression()}':s=44100:d=12", "-filter_threads", "1",
                 "-af", "afade=t=out:st=11:d=1",
                 "-c:a", "libmp3lame", "-b:a", "128k", "-id3v2_version", "0", "-write_xing", "0",
                 "-f", "mp3", "pipe:1"], capture_output=True, check=True, timeout=30,
            )
            _mp3_frame_duration(result.stdout)
            _layer3_frame(result.stdout, 0, fixed=True)
            return cls(result.stdout)
        except (OSError, ValueError, subprocess.SubprocessError) as exc:
            LOG.warning("Handover cue unavailable (%s)", type(exc).__name__)
            return None

    def excerpt(self, remaining: float) -> DialogueChime:
        end, duration = 0, 0.0
        # A one-frame stream cannot be probed reliably by MP3 demuxers.
        while end < len(self.audio) and duration < max(remaining, 2 * 1152 / 44100):
            size, seconds = _layer3_frame(self.audio, end, fixed=True)
            end += size
            duration += seconds
        return DialogueChime(self.audio[:end], duration)


def _parse_retry_after(headers) -> float:
    if not headers:
        return 120.0
    val = headers.get("Retry-After")
    if not val:
        return 120.0
    try:
        secs = float(val.strip())
        return max(10.0, min(600.0, secs))
    except ValueError:
        return 120.0


class VoiceSynthesizer:
    def __init__(
        self,
        audio_dir: Path,
        *,
        voices_path: Path | None = None,
        elevenlabs_key_file: Path | None = None,
        elevenlabs_model: str = DEFAULT_ELEVENLABS_MODEL,
        dialogue_model: DialogueModel | str | VoiceRoute | None = None,
        voice_snapshot: dict[str, str] | None = None,
        exclusive: bool = False,
        supertonic_voice: str | None = None,
        voice_python: str | None = None,
        voice_model_dir: Path | None = None,
        runtime_tts: bool | str | None = False,
        base_path: Path | None = None,
        masc_port: int | None = None,
        ffmpeg: str | None = None,
        ffprobe: str | None = None,
        bgm_dirs: tuple[Path, ...] = (),
        config: LiveConfig | None = None,
        timeouts: VoiceTimeouts | None = None,
        health: VoiceHealth | None = None,
    ):
        self.audio_dir = Path(audio_dir)
        self.voices_path = Path(voices_path) if voices_path else None
        self.elevenlabs_key_file = Path(elevenlabs_key_file) if elevenlabs_key_file else None
        self.elevenlabs_model = elevenlabs_model
        self.route = dialogue_model if isinstance(dialogue_model, VoiceRoute) else None
        self._voice_snapshot = dict(voice_snapshot) if voice_snapshot is not None else None
        if self.route:
            self.dialogue_model = self.route.model
            if self.dialogue_model == DialogueModel.SUPERTONIC:
                supertonic_voice = self.route.voice
            exclusive = True
        else:
            self.dialogue_model = DialogueModel(dialogue_model) if dialogue_model is not None else None
        if exclusive and self.dialogue_model is None:
            raise ValueError("An exclusive renderer requires a dialogue model")
        self.exclusive = exclusive or self.dialogue_model == DialogueModel.SUPERTONIC
        self.supertonic_voice = supertonic_voice
        self.voice_python = voice_python
        self.voice_model_dir = Path(voice_model_dir) if voice_model_dir else None
        self.runtime_tts = runtime_tts or self.dialogue_model == DialogueModel.RUNTIME
        self.base_path = Path(base_path) if base_path else None
        self.masc_port = masc_port
        self.ffmpeg = ffmpeg or shutil.which("ffmpeg")
        self.ffprobe = ffprobe or shutil.which("ffprobe")
        self.bgm_dirs: tuple[Path, ...] = tuple(Path(d) for d in bgm_dirs if d)
        self.config = config
        self.timeouts = timeouts
        self.say_live_script = Path(__file__).resolve().parent / "say_live.py"
        self.health = health or VoiceHealth()
        self._cooldown_lock = threading.Lock()
        self._cooldown_generation: int | None = None
        self._cooldown_until: float = 0.0
        self._runtime_cooldown_until: float = 0.0
        self._voices_lock = threading.Lock()
        self._voices_mtime: tuple[int, ...] | None = None
        self._voices_map: dict[str, str] = {}

    @property
    def engine(self) -> Engine:
        if self.route and self.route.version:
            return Engine.LOCAL
        return {
            None: Engine.RECORDED,
            DialogueModel.FLASH: Engine.FLASH,
            DialogueModel.TURBO: Engine.TURBO,
            DialogueModel.RUNTIME: Engine.RUNTIME,
            DialogueModel.SUPERTONIC: Engine.PRESET,
        }[self.dialogue_model]

    def _pick_bgm(self, mood: str) -> Path | None:
        """Select a safe regular non-symlink local instrumental bed matching mood if available."""
        for raw_dir in self.bgm_dirs:
            try:
                if not raw_dir.exists() or raw_dir.is_symlink() or not raw_dir.is_dir():
                    continue
                resolved_dir = raw_dir.resolve()
                catalog = resolved_dir / "catalog.json"
                if catalog.is_file() and not catalog.is_symlink():
                    rows = json.loads(catalog.read_bytes())
                    if isinstance(rows, list):
                        matching: list[Path] = []
                        fallback: list[Path] = []
                        for row in rows:
                            if not isinstance(row, dict):
                                continue
                            digest = row.get("digest")
                            if not isinstance(digest, str) or not re.fullmatch(r"[0-9a-f]{64}", digest):
                                continue
                            cand = resolved_dir / f"{digest}.mp3"
                            if not cand.is_file() or cand.is_symlink():
                                continue
                            genre = str(row.get("genre") or "").strip().lower()
                            if genre == mood:
                                matching.append(cand)
                            elif genre in FALLBACK_GENRES:
                                fallback.append(cand)
                        pool = matching or fallback
                        if pool:
                            return secrets.choice(pool)
                audio_files = [
                    p for p in resolved_dir.iterdir()
                    if p.is_file() and not p.is_symlink() and p.suffix.lower() in (".mp3", ".wav", ".m4a")
                ]
                if audio_files:
                    return secrets.choice(audio_files)
            except (OSError, ValueError, json.JSONDecodeError):
                continue
        return None

    def _master_audio_bytes(
        self,
        raw: bytes,
        suffix: str,
        *,
        timing: SpeechTiming = SpeechTiming.NORMAL,
        spot_kind: str | None = None,
        spot_mood: str | None = None,
        encode_timeout_seconds: float | None = None,
    ) -> bytes:
        """Pad speech for the transition, or master a full jingle and ducked BGM for spots."""
        strict = self.dialogue_model is not None and not spot_kind
        if strict and len(raw) < 64:
            raise ValueError("Empty dialogue input")
        if timing == SpeechTiming.BACKCHANNEL and not self.ffmpeg:
            raise ValueError("Overlapping speech requires gain control")
        if not self.ffmpeg or len(raw) < 64:
            return raw
        self.audio_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
        if spot_kind:
            resolved_kind, resolved_mood = spot_settings(spot_kind, spot_mood)
            try:
                return mix_spot_sync(
                    self.ffmpeg,
                    raw,
                    input_suffix=suffix,
                    kind=resolved_kind,
                    mood=resolved_mood,
                    bgm_path=self._pick_bgm(resolved_mood),
                    cbr_live=False,
                    work_dir=self.audio_dir,
                    ffprobe=self.ffprobe,
                )
            except (OSError, ValueError, subprocess.SubprocessError) as exc:
                LOG.warning("CM spot mix skipped; falling back to plain mastering (%s): %s", type(exc).__name__, exc)
        try:
            with tempfile.TemporaryDirectory(prefix="radio-pad-", dir=self.audio_dir) as tmpdir:
                src = (Path(tmpdir) / f"in{suffix}").resolve()
                out = (Path(tmpdir) / "out.mp3").resolve()
                src.write_bytes(raw)
                enc = subprocess.run(
                    [
                        self.ffmpeg, "-y", "-v", "error", "-nostdin",
                        *(["-xerror"] if strict else []), "-i", str(src),
                        "-af", timing.value,
                        "-ar", "44100", "-codec:a", "libmp3lame", "-b:a", "128k", str(out),
                    ],
                    capture_output=True,
                    timeout=(SUPERTONIC_LIVE_ENCODE_TIMEOUT_SECONDS
                             if encode_timeout_seconds is None else encode_timeout_seconds),
                    check=False,
                )
                if enc.returncode == 0 and out.is_file() and out.stat().st_size > 128:
                    return out.read_bytes()
        except (OSError, subprocess.SubprocessError) as exc:
            LOG.warning("FFmpeg audio mastering skipped (%s): %s", type(exc).__name__, exc)
            if strict:
                raise
        if strict:
            raise ValueError("Cannot decode dialogue audio")
        return raw

    def _load_voices(self) -> dict[str, str]:
        with self._voices_lock:
            if self.voices_path is None or not self.voices_path.exists():
                self._voices_map = {}
                self._voices_mtime = None
                return {}
            try:
                st = self.voices_path.lstat()
                pst = self.voices_path.parent.lstat()
                stamp = (
                    st.st_ino,
                    st.st_mtime_ns,
                    st.st_ctime_ns,
                    st.st_size,
                    st.st_mode,
                    st.st_uid,
                    st.st_nlink,
                    pst.st_ino,
                    pst.st_mode,
                    pst.st_uid,
                )
                if stamp == self._voices_mtime:
                    return dict(self._voices_map)
                raw = json.loads(read_private_file(self.voices_path, secret=False).decode("utf-8"))
                if isinstance(raw, dict):
                    cleaned: dict[str, str] = {}
                    for k, v in raw.items():
                        if isinstance(k, str) and isinstance(v, str) and VOICE_ID_RE.fullmatch(v.strip()):
                            cleaned[k.strip()] = v.strip()
                    self._voices_map = cleaned
                    self._voices_mtime = stamp
                else:
                    self._voices_map = {}
                    self._voices_mtime = None
            except (OSError, ValueError, json.JSONDecodeError) as exc:
                self._voices_map = {}
                self._voices_mtime = None
                LOG.warning("Could not load voices.json safely: %s", exc)
            return dict(self._voices_map)

    def _elevenlabs_key(self) -> str | None:
        if self.elevenlabs_key_file is not None:
            try:
                val = read_private_file(self.elevenlabs_key_file, max_bytes=4096, secret=True).decode("utf-8").strip()
                if val:
                    return val
            except (OSError, ValueError) as exc:
                LOG.warning("Could not read ElevenLabs key file: %s", exc)
                return None
        env_key = os.environ.get("ELEVENLABS_API_KEY", "").strip()
        return env_key or None

    def _voice_id_for(self, speaker: str, *, spot_kind: str | None = None) -> str | None:
        voices = self._voice_snapshot if self._voice_snapshot is not None else self._load_voices()
        if self.route and self.route.voice and not spot_kind:
            return voices.get(self.route.voice)
        if speaker and speaker in voices:
            return voices[speaker]
        if self.exclusive and not spot_kind:
            return None
        if spot_kind:
            return fallback_voice(spot_kind, voices)
        return voices.get("default") or voices.get("station")

    def _synth_local_sync(
        self,
        words: str,
        dest: Path,
        language: str,
        timing: SpeechTiming,
        *,
        encode_timeout_seconds: float | None = None,
    ) -> bool:
        if not (self.ffmpeg and self.config and self.config.data_dir and self.route
                and self.route.voice and self.route.version and self.route.timeout_seconds):
            return False
        try:
            request = canonical({"route": self.route.document(), "version": self.route.version,
                                 "text": words, "language": language})
            reply = run_fed([self.config.program, "radio-local-voice", "--data-dir", str(self.config.data_dir)],
                            request, timeout=self.route.timeout_seconds)
            if reply.returncode:
                # Never replay arbitrary child output in the station log.
                if reply.stderr in (
                    b"clock_unavailable\n", b"invalid_request\n", b"invalid_station\n", b"unregistered_route\n",
                    b"unsafe_endpoint\n", b"endpoint_changed\n", b"endpoint_unavailable\n",
                    b"timeout\n", b"invalid_pcm\n", b"incomplete_pcm\n", b"trailing_data\n",
                ):
                    reason = reply.stderr[:-1].decode("ascii")
                else:
                    reason = f"exit {reply.returncode}"
                LOG.warning("Local speech model %s unavailable (%s)", self.route.model, reason)
                return False
            mp3 = self._master_audio_bytes(reply.stdout, ".wav", timing=timing,
                                           encode_timeout_seconds=encode_timeout_seconds)
            _mp3_frame_duration(mp3)
            _atomic_write_mp3(dest, mp3)
            return True
        except (OSError, ValueError, subprocess.SubprocessError) as exc:
            LOG.warning("Local speech model %s unavailable (%s)", self.route.model, type(exc).__name__)
            return False

    def _cooling(self, tag: int) -> bool:
        with self._cooldown_lock:
            if tag != self._cooldown_generation:
                self._cooldown_generation = tag
                self._cooldown_until = 0.0
            return time.time() < self._cooldown_until

    def _rest(self, tag: int, seconds: float):
        # A request started with an earlier key can finish after rotation.
        with self._cooldown_lock:
            if tag == self._cooldown_generation:
                self._cooldown_until = time.time() + seconds

    def _synth_elevenlabs_sync(
        self,
        speaker: str,
        words: str,
        dest: Path,
        language: str,
        *,
        timing: SpeechTiming = SpeechTiming.NORMAL,
        spot_kind: str | None = None,
        spot_mood: str | None = None,
        selected_id: str | None = None,
        timeouts: VoiceTimeouts | None = None,
    ) -> bool:
        dialogue = None if spot_kind else self.dialogue_model
        if dialogue is not None and dialogue not in (DialogueModel.FLASH, DialogueModel.TURBO):
            return False
        engine = Engine.RECORDED if spot_kind else self.engine
        api_key = self._elevenlabs_key()
        vid = selected_id if self.exclusive or spot_kind else self._voice_id_for(speaker)
        if not api_key or not vid:
            self.health.failed(engine, Reason.NO_VOICE if api_key else Reason.UNAVAILABLE)
            return False
        tag = self.health.begin(api_key)
        if tag is None or self._cooling(tag):
            return False
        http_timeout = (timeouts.tts_http_timeout_seconds
                        if timeouts and timeouts.tts_http_timeout_seconds is not None else TTS_HTTP_TIMEOUT)
        first_audio_timeout = (timeouts.dialogue_first_audio_timeout_seconds
                               if timeouts and timeouts.dialogue_first_audio_timeout_seconds is not None
                               else DIALOGUE_FIRST_AUDIO_TIMEOUT)
        encode_timeout = timeouts.ffmpeg_encode_timeout_seconds if timeouts else None
        if dialogue == DialogueModel.TURBO:
            try:
                # The synchronous provider chain runs in a worker thread.
                data = asyncio.run(_turbo_dialogue(
                    api_key, vid, words,
                    http_timeout=http_timeout,
                    first_audio_timeout=first_audio_timeout,
                ))
            except (ImportError, OSError, ValueError):
                data = DialogueFailure(DialogueIssue.CLIENT_ERROR)
            if isinstance(data, DialogueFailure):
                reason = (Reason.TIMEOUT if data.reason in (DialogueIssue.FIRST_AUDIO_TIMEOUT, DialogueIssue.TIMEOUT)
                          else Reason.WEBSOCKET)
                self.health.failed(engine, reason, tag=tag, status=data.http_status, close_code=data.ws_close_code)
                delay = _parse_retry_after(None)
                self._rest(tag, delay)
                status = f" http_status={data.http_status}" if data.http_status is not None else ""
                if data.ws_close_code is not None:
                    status += f" ws_close_code={data.ws_close_code}"
                LOG.warning(
                    "Dialogue synthesis unavailable reason=%s%s cooldown_seconds=%.0f",
                    data.reason.value, status, delay,
                    extra={"dialogue_issue": data.reason, "http_status": data.http_status,
                           "ws_close_code": data.ws_close_code},
                )
                return False
            self.health.accepted(tag)
            try:
                mastered = self._master_audio_bytes(
                    data, ".mp3", timing=timing, encode_timeout_seconds=encode_timeout,
                )
                _atomic_write_mp3(dest, mastered)
                return True
            except (OSError, subprocess.SubprocessError, ValueError) as exc:
                self.health.failed(engine, Reason.PROCESSING, tag=tag)
                LOG.warning("Dialogue local mastering/write failed (%s): %s", type(exc).__name__, exc)
                return False
        flash = dialogue == DialogueModel.FLASH
        suffix = "/stream" if flash else ""
        url = f"{ELEVENLABS_BASE}/{vid}{suffix}?output_format=mp3_44100_128"
        if spot_kind:
            model_id = self.elevenlabs_model
            voice_settings = elevenlabs_spot_voice_settings(spot_kind)
        else:
            model_id = dialogue or self.elevenlabs_model
            voice_settings = {
                "stability": 0.48,
                "similarity_boost": 0.78,
                "style": 0.2,
                "use_speaker_boost": True,
            }
        body = {
            "text": words,
            "model_id": model_id,
        }
        if not flash:
            body["voice_settings"] = voice_settings
        primary = language.replace("_", "-").split("-", 1)[0].lower()
        if len(primary) == 2 and primary.isascii() and primary.isalpha():
            body["language_code"] = primary
        req = urllib.request.Request(
            url,
            data=json.dumps(body, ensure_ascii=False).encode("utf-8"),
            headers={
                "xi-api-key": api_key,
                "Content-Type": "application/json",
                "Accept": "audio/mpeg",
            },
            method="POST",
        )
        try:
            with urllib.request.urlopen(req, timeout=first_audio_timeout if flash else http_timeout) as resp:
                if getattr(resp, "status", 200) != 200:
                    self.health.failed(engine, Reason.HTTP, tag=tag, status=resp.status)
                    return False
                data = resp.read(MAX_MP3_BYTES + 1)
                if not data or len(data) > MAX_MP3_BYTES:
                    if flash:
                        raise ValueError("Empty or oversized dialogue audio")
                    self.health.failed(engine, Reason.AUDIO, tag=tag)
                    LOG.warning("ElevenLabs returned empty or oversized audio (%d bytes)", len(data))
                    return False
                if flash:
                    declared = resp.headers.get("Content-Length")
                    if declared is not None and int(declared) != len(data):
                        raise ValueError("Incomplete dialogue audio")
                    _mp3_frame_duration(data)
        except urllib.error.HTTPError as exc:
            with exc:
                reason = refusal(exc)
            self.health.failed(engine, reason, tag=tag, status=exc.code)
            if reason == Reason.INVALID_KEY:
                LOG.warning("ElevenLabs HTTP 401 invalid_api_key; waiting for a different key")
            elif exc.code in (401, 402, 403, 429) or exc.code >= 500:
                delay = _parse_retry_after(exc.headers)
                self._rest(tag, delay)
                LOG.warning("ElevenLabs HTTP %s; cooling down %.0fs", exc.code, delay)
            return False
        except (OSError, http.client.HTTPException, ValueError) as exc:
            if flash:
                self._rest(tag, _parse_retry_after(None))
            cause = exc.reason if isinstance(exc, urllib.error.URLError) else exc
            reason = (Reason.AUDIO if isinstance(exc, (ValueError, http.client.IncompleteRead))
                      else Reason.TIMEOUT if isinstance(cause, TimeoutError) else Reason.CONNECTION)
            self.health.failed(engine, reason, tag=tag)
            LOG.warning("ElevenLabs request error (%s)", type(exc).__name__)
            return False
        self.health.accepted(tag)
        try:
            mastered = self._master_audio_bytes(
                data, ".mp3", timing=timing, spot_kind=spot_kind, spot_mood=spot_mood,
                encode_timeout_seconds=encode_timeout,
            )
            _atomic_write_mp3(dest, mastered)
            return True
        except (OSError, subprocess.SubprocessError, ValueError) as exc:
            self.health.failed(engine, Reason.PROCESSING, tag=tag)
            LOG.warning("ElevenLabs local mastering/write failed (%s): %s", type(exc).__name__, exc)
            return False

    def _resolve_runtime_tts_bin(self) -> str | None:
        if self.runtime_tts is True:
            return shutil.which("masc")
        if isinstance(self.runtime_tts, str) and self.runtime_tts.strip():
            candidate = Path(self.runtime_tts)
            if candidate.is_file() and os.access(candidate, os.X_OK):
                return str(candidate)
            return shutil.which(self.runtime_tts)
        return None

    def _synth_runtime_tts_sync(
        self,
        speaker: str,
        words: str,
        dest: Path,
        *,
        timing: SpeechTiming = SpeechTiming.NORMAL,
        spot_kind: str | None = None,
        spot_mood: str | None = None,
        encode_timeout_seconds: float | None = None,
    ) -> bool:
        if not (self.runtime_tts and self.base_path):
            self.health.failed(Engine.RUNTIME, Reason.UNAVAILABLE)
            return False
        if time.time() < self._runtime_cooldown_until:
            return False
        masc_bin = self._resolve_runtime_tts_bin()
        if not masc_bin:
            self.health.failed(Engine.RUNTIME, Reason.UNAVAILABLE)
            self._runtime_cooldown_until = time.time() + 60.0
            return False
        try:
            # Keep the typed result off both the audio stream and stderr.
            with tempfile.TemporaryFile() as outcome:
                fd = outcome.fileno()
                cmd = [masc_bin, "voice-render", "--status-fd", str(fd),
                       "--base-path", str(self.base_path), "--agent", speaker]
                if self.masc_port:
                    cmd.extend(["--port", str(self.masc_port)])
                proc = run_fed(cmd, words.encode("utf-8"), timeout=30, pass_fds=(fd,))
                outcome.seek(0)
                code = outcome.read(64) if proc.returncode == 1 else b""
            if proc.returncode != 0 or not proc.stdout or len(proc.stdout) > MAX_MP3_BYTES:
                reason, status, hint = (runtime_refusal(code) if proc.returncode else
                                        (Reason.AUDIO, None, "empty_audio" if not proc.stdout else "oversized_audio"))
                self.health.failed(Engine.RUNTIME, reason, status=status)
                LOG.warning("MASC runtime TTS exited %d with %d bytes: %s", proc.returncode, len(proc.stdout), hint)
                self._runtime_cooldown_until = time.time() + 60.0
                return False
            if self.dialogue_model is not None and not spot_kind:
                _mp3_frame_duration(proc.stdout, fixed=False)
        except (OSError, subprocess.SubprocessError, ValueError) as exc:
            reason = (Reason.TIMEOUT if isinstance(exc, subprocess.TimeoutExpired)
                      else Reason.AUDIO if isinstance(exc, ValueError) else Reason.UNAVAILABLE)
            self.health.failed(Engine.RUNTIME, reason)
            LOG.warning("MASC runtime TTS failed (%s): %s", type(exc).__name__, exc)
            self._runtime_cooldown_until = time.time() + 60.0
            return False
        try:
            mastered = self._master_audio_bytes(
                proc.stdout, ".mp3", timing=timing, spot_kind=spot_kind, spot_mood=spot_mood,
                encode_timeout_seconds=encode_timeout_seconds,
            )
            _atomic_write_mp3(dest, mastered)
            return True
        except (OSError, subprocess.SubprocessError, ValueError) as exc:
            self.health.failed(Engine.RUNTIME, Reason.PROCESSING)
            LOG.warning("MASC runtime TTS local mastering/write failed (%s): %s", type(exc).__name__, exc)
            return False

    def _synth_supertonic_sync(
        self,
        speaker: str,
        words: str,
        dest: Path,
        language: str,
        *,
        timing: SpeechTiming = SpeechTiming.NORMAL,
        spot_kind: str | None = None,
        spot_mood: str | None = None,
        timeout_seconds: float | None = None,
        encode_timeout_seconds: float | None = None,
    ) -> bool:
        if not (self.voice_python and self.voice_model_dir and self.voice_model_dir.exists() and self.ffmpeg):
            return False
        if not self.say_live_script.is_file():
            return False
        local_timeout = SUPERTONIC_LIVE_TIMEOUT_SECONDS if timeout_seconds is None else timeout_seconds
        encode_timeout = (SUPERTONIC_LIVE_ENCODE_TIMEOUT_SECONDS
                          if encode_timeout_seconds is None else encode_timeout_seconds)
        lang = language[:2].lower() if language else "ko"
        if self.supertonic_voice and not spot_kind:
            style = self.supertonic_voice
        elif speaker in ("station", "default"):
            style = "F1"
        else:
            idx = int(identity("supertonic-style", speaker)[:8], 16) % len(SUPERTONIC_STYLES)
            style = SUPERTONIC_STYLES[idx]
        cmd = [
            self.voice_python, str(self.say_live_script),
            "--model", str(self.voice_model_dir),
            "--style", style,
            "--lang", lang,
        ]
        if self.dialogue_model == DialogueModel.SUPERTONIC and not spot_kind:
            cmd.extend(["--threads", "2"])
        try:
            proc = run_fed(cmd, words.encode("utf-8"), timeout=local_timeout)
            if proc.returncode != 0 or not proc.stdout:
                LOG.warning("Supertonic %s exited %d: %s", style, proc.returncode, _stderr_tail(proc.stderr))
                return False
            if spot_kind:
                try:
                    resolved_kind, resolved_mood = spot_settings(spot_kind, spot_mood)
                    mixed = mix_spot_sync(
                        self.ffmpeg,
                        proc.stdout,
                        input_suffix=".wav",
                        kind=resolved_kind,
                        mood=resolved_mood,
                        bgm_path=self._pick_bgm(resolved_mood),
                        cbr_live=False,
                        work_dir=self.audio_dir,
                        ffprobe=self.ffprobe,
                    )
                    _atomic_write_mp3(dest, mixed)
                    return True
                except (OSError, ValueError, subprocess.SubprocessError) as exc:
                    LOG.warning("Supertonic CM spot mix skipped (%s): %s", type(exc).__name__, exc)
            with tempfile.TemporaryDirectory(prefix="radio-st-", dir=self.audio_dir) as tmpdir:
                wav_path = (Path(tmpdir) / "out.wav").resolve()
                mp3_tmp = (Path(tmpdir) / "out.mp3").resolve()
                wav_path.write_bytes(proc.stdout)
                enc = subprocess.run(
                    [
                        self.ffmpeg, "-y", "-v", "error", "-nostdin", "-i", str(wav_path),
                        "-af", timing.value,
                        "-ar", "44100", "-codec:a", "libmp3lame", "-b:a", "128k", str(mp3_tmp),
                    ],
                    capture_output=True, timeout=encode_timeout, check=False,
                )
                if enc.returncode != 0 or not mp3_tmp.is_file():
                    LOG.warning("Supertonic encode exited %d: %s", enc.returncode, _stderr_tail(enc.stderr))
                    return False
                _atomic_write_mp3(dest, mp3_tmp.read_bytes())
                return True
        except (OSError, subprocess.SubprocessError) as exc:
            LOG.warning("Supertonic synthesis failed: %s", exc)
            return False

    def _synth_macos_say_sync(
        self,
        words: str,
        dest: Path,
        *,
        timing: SpeechTiming = SpeechTiming.NORMAL,
        language: str | None = None,
        spot_kind: str | None = None,
        spot_mood: str | None = None,
        encode_timeout_seconds: float | None = None,
    ) -> bool:
        say_bin = shutil.which("say", path=os.defpath)
        if not (say_bin and self.ffmpeg):
            return False
        encode_timeout = (SUPERTONIC_LIVE_ENCODE_TIMEOUT_SECONDS
                          if encode_timeout_seconds is None else encode_timeout_seconds)
        with tempfile.TemporaryDirectory(prefix="radio-say-", dir=self.audio_dir) as tmpdir:
            aiff_path = (Path(tmpdir) / "out.aiff").resolve()
            try:
                voice_args = []
                if language:
                    listed = subprocess.run(
                        [say_bin, "-v", "?"], text=True, encoding="utf-8", errors="replace",
                        capture_output=True, timeout=10, check=True,
                    )
                    name = _say_voice(listed.stdout, language)
                    if not name:
                        LOG.warning("No macOS voice installed for station language %s", language)
                        return False
                    voice_args = ["-v", name]
                # Security: ALWAYS feed words via stdin (`-f -`), never as positional argv.
                proc = run_fed([say_bin, *voice_args, "-o", str(aiff_path), "-f", "-"], words.encode("utf-8"), timeout=30)
                if proc.returncode != 0 or not aiff_path.is_file():
                    return False
                if spot_kind:
                    try:
                        resolved_kind, resolved_mood = spot_settings(spot_kind, spot_mood)
                        mixed = mix_spot_sync(
                            self.ffmpeg,
                            aiff_path.read_bytes(),
                            input_suffix=".aiff",
                            kind=resolved_kind,
                            mood=resolved_mood,
                            bgm_path=self._pick_bgm(resolved_mood),
                            cbr_live=False,
                            work_dir=self.audio_dir,
                            ffprobe=self.ffprobe,
                        )
                        _atomic_write_mp3(dest, mixed)
                        return True
                    except (OSError, ValueError, subprocess.SubprocessError) as exc:
                        LOG.warning("macOS say CM spot mix skipped (%s): %s", type(exc).__name__, exc)
                mp3_tmp = (Path(tmpdir) / "out.mp3").resolve()
                enc = subprocess.run(
                    [
                        self.ffmpeg, "-y", "-v", "error", "-nostdin", "-i", str(aiff_path),
                        "-af", timing.value,
                        "-ar", "44100", "-codec:a", "libmp3lame", "-b:a", "128k", str(mp3_tmp),
                    ],
                    capture_output=True, timeout=encode_timeout, check=False,
                )
                if enc.returncode != 0 or not mp3_tmp.is_file():
                    return False
                _atomic_write_mp3(dest, mp3_tmp.read_bytes())
                return True
            except (OSError, subprocess.SubprocessError) as exc:
                LOG.warning("macOS say synthesis failed: %s", exc)
                return False

    def _attempts(
        self,
        speaker: str,
        words: str,
        key: str,
        language: str,
        *,
        timing: SpeechTiming = SpeechTiming.NORMAL,
        spot_kind: str | None = None,
        spot_mood: str | None = None,
        timeouts: VoiceTimeouts | None = None,
    ) -> Iterator[tuple[str | None, float] | None]:
        """Yield control between providers so the owner can revalidate a spoken turn."""
        selected_id = None
        if spot_kind is not None:
            resolved_kind, resolved_mood = spot_settings(spot_kind, spot_mood)
            # The voice lookup and the request must refer to the same mapping.
            selected_id = self._voice_id_for(speaker, spot_kind=resolved_kind)
            yield None
            tuning = elevenlabs_spot_voice_settings(resolved_kind)
            digest = identity("radio-spot-v3", speaker, key, language, words, resolved_kind, resolved_mood,
                              resolved_mood in WARM_MOODS, tuning, self.elevenlabs_model, selected_id)
            filename = f"{digest}.mp3"
        elif self.dialogue_model is not None:
            resolved_kind = None
            resolved_mood = None
            if self.exclusive:
                alias = self.route.voice if self.route else None
                if self.dialogue_model in (DialogueModel.FLASH, DialogueModel.TURBO):
                    # Pin both synthesis and the cache key to a single voices.json snapshot.
                    selected_id = self._voice_id_for(speaker)
                    # Recheck the turn after resolving the mapping on this worker.
                    # An operator edit can land between admission and this lookup.
                    yield None
                    alias = (alias, selected_id)
                key = identity("radio-speaker-plan", self.supertonic_voice, alias,
                               self.route.version if self.route else None, key)
            filename = f"{identity('radio-dialogue-v1', self.dialogue_model, timing, speaker, key, words, language)}.mp3"
        else:
            timing = SpeechTiming.NORMAL
            resolved_kind = None
            resolved_mood = None
            filename = f"{identity('radio-voice-v3', speaker, key, language, words)}.mp3"
        dest = self.audio_dir / filename
        if not dest.is_symlink() and dest.is_file():
            try:
                os.utime(dest, None)
            except OSError:
                pass
            yield filename, _probe_mp3_duration(self.ffprobe, dest)
            return
        options = dict(timing=timing, spot_kind=resolved_kind, spot_mood=resolved_mood)
        effective_timeouts = self.timeouts if timeouts is None else timeouts
        encode_timeout = effective_timeouts.ffmpeg_encode_timeout_seconds if effective_timeouts else None
        local_timeout = effective_timeouts.local_tts_timeout_seconds if effective_timeouts else None

        def elevenlabs():
            return self._synth_elevenlabs_sync(
                speaker, words, dest, language, selected_id=selected_id, timeouts=effective_timeouts, **options,
            )

        def runtime():
            return self._synth_runtime_tts_sync(
                speaker, words, dest, encode_timeout_seconds=encode_timeout, **options,
            )

        def supertonic():
            return self._synth_supertonic_sync(
                speaker, words, dest, language,
                timeout_seconds=local_timeout, encode_timeout_seconds=encode_timeout, **options,
            )

        def system():
            return self._synth_macos_say_sync(
                words, dest, language=language, encode_timeout_seconds=encode_timeout, **options,
            )

        def local():
            return self._synth_local_sync(words, dest, language, timing, encode_timeout_seconds=encode_timeout)

        primary = Engine.RECORDED if spot_kind else self.engine
        readers = {
            Engine.RECORDED: elevenlabs, Engine.FLASH: elevenlabs, Engine.TURBO: elevenlabs,
            Engine.LOCAL: local, Engine.RUNTIME: runtime, Engine.PRESET: supertonic, Engine.SYSTEM: system,
        }
        if self.exclusive and not spot_kind:
            backends = (primary,)
        elif primary == Engine.RUNTIME:
            backends = (Engine.RUNTIME, Engine.PRESET, Engine.SYSTEM)
        else:
            backends = (primary, Engine.RUNTIME, Engine.PRESET, Engine.SYSTEM)
        for engine in backends:
            if readers[engine]():
                self.health.rendered(primary, engine)
                yield filename, _probe_mp3_duration(self.ffprobe, dest)
                return
            # HTTP, socket and MASC readers report their own failure.
            # A cooling renderer has made no new attempt.
            if engine not in (Engine.RECORDED, Engine.FLASH, Engine.TURBO, Engine.RUNTIME):
                self.health.failed(engine, Reason.UNAVAILABLE)
            yield None
        yield None, max(3.0, min(60.0, len(words) / 8.5))

    def _synthesize_sync(self, *args, **options) -> tuple[str | None, float]:
        return next(result for result in self._attempts(*args, **options) if result is not None)

    async def _render(
        self,
        *args,
        eligible: Callable[[], bool] | None,
        timeouts: VoiceTimeouts | None = None,
        **options,
    ) -> tuple[str | None, float]:
        loop = asyncio.get_running_loop()
        if timeouts is None:
            timeouts = (VoiceTimeouts.from_station(self.config.station)
                        if self.config is not None else self.timeouts)
        cancelled = threading.Event()
        attempts = self._attempts(*args, timeouts=timeouts, **options)

        async def current():
            # SQLite and live configuration belong to the event loop.
            return not cancelled.is_set() and (eligible is None or eligible())

        def advance():
            # A queued executor job can outlive its booth or invitation.
            # Ask for approval only once the worker is available.
            if cancelled.is_set():
                return None, 0.0
            if eligible is not None and not asyncio.run_coroutine_threadsafe(current(), loop).result():
                return None, 0.0
            if cancelled.is_set():
                return None, 0.0
            return next(attempts, (None, 0.0))

        try:
            while True:
                result = await asyncio.to_thread(advance)
                if result is not None:
                    return result
        finally:
            # Cancelling to_thread cannot interrupt a job that already started.
            # A standby spot also yields between providers even without a gate.
            cancelled.set()

    async def synthesize(
        self,
        speaker: str,
        words: str,
        *,
        key: str = "",
        language: str = "ko",
        timing: SpeechTiming = SpeechTiming.NORMAL,
        eligible: Callable[[], bool] | None = None,
    ) -> tuple[str | None, float]:
        return await self._render(speaker, words, key, language, timing=timing, eligible=eligible)

    async def synthesize_spot(
        self,
        speaker: str,
        words: str,
        *,
        key: str = "",
        language: str = "ko",
        kind: str = DEFAULT_KIND,
        mood: str | None = None,
        eligible: Callable[[], bool] | None = None,
    ) -> tuple[str | None, float]:
        if type(self).synthesize is not VoiceSynthesizer.synthesize:
            if eligible is not None and not eligible():
                return None, 0.0
            return await self.synthesize(speaker, words, key=key, language=language)
        return await self._render(
            speaker, words, key, language, spot_kind=kind, spot_mood=mood, eligible=eligible,
        )


class DialogueVoices:
    """Choose one Keeper's configured renderers without mutating another concurrent turn."""

    def __init__(self, config: LiveConfig, default: DialogueModel | str | None, *,
                 health: VoiceHealth | None = None, **options):
        self.config = config
        self.health = health or VoiceHealth()
        self.options = options
        self.default = DialogueModel(default) if default else None
        self.ffmpeg = options.get("ffmpeg") or shutil.which("ffmpeg")
        self.clients: dict[tuple[str, VoiceRoute, bool], VoiceSynthesizer] = {}
        self.last_unvoiced_at: float | None = None

    def _routes(self, speaker: str, profile: SpeechProfile | None,
                timing: SpeechTiming) -> tuple[VoiceSynthesizer, ...]:
        explicit = bool(profile and profile.models)
        if explicit:
            models = profile.models
            if timing == SpeechTiming.BACKCHANNEL and profile.backchannel_models:
                models = profile.backchannel_models
        else:
            models = (VoiceRoute(self.default),) if self.default else ()
        routes = []
        for route in models:
            key = speaker, route, explicit
            if key not in self.clients:
                self.clients[key] = VoiceSynthesizer(
                    dialogue_model=route if explicit else route.model,
                    config=self.config, health=self.health, **self.options,
                )
            routes.append(self.clients[key])
        return tuple(routes)

    def mapped_voices(self, speaker: str, profile: SpeechProfile | None,
                      timing: SpeechTiming) -> tuple[str | None, ...]:
        """Resolve only the mappings used by this turn's explicit provider chain."""
        if not profile or not profile.models:
            return ()
        return tuple(client._voice_id_for(speaker) for client in self._routes(speaker, profile, timing)
                     if client.dialogue_model in (DialogueModel.FLASH, DialogueModel.TURBO))

    async def synthesize(self, speaker: str, words: str, *, key: str = "", language: str = "ko",
                         timing: SpeechTiming = SpeechTiming.NORMAL,
                         eligible: Callable[[], bool] | None = None) -> tuple[str | None, float]:
        original = self.config.station.speech.get(speaker)

        def current():
            return (self.config.station.speech.get(speaker) == original and not self.config.last_error
                    and (eligible is None or eligible()))

        routes = self._routes(speaker, original, timing)
        for index, renderer in enumerate(routes):
            # The preceding provider may have waited across the withdrawal,
            # expiry or close of this turn. Query SQLite on the event loop.
            if not current():
                break
            with self.health.route(routes[0].engine if index else None):
                name, seconds = await renderer.synthesize(speaker, words, key=key, language=language,
                                                          timing=timing, eligible=current)
            if name:
                return name, seconds
        else:
            # A withdrawn line needs no voice. One still wanted here got none.
            if routes and current():
                self.last_unvoiced_at = time.time()
                LOG.error("No voice could read a line for %s", speaker)
        return None, 0.0
