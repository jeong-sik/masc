"""Typed domain models, validation, projections, and external multi-channel station loader.

MASC is a generic broadcast engine, not a specific radio station. Station names,
multi-channel schedules, host shifts, panelists, voices, and spots live in an
external operator data directory and hot-reload safely (fail-closed) when edited.
"""

from __future__ import annotations

import asyncio
from contextlib import asynccontextmanager
from dataclasses import asdict, dataclass, field, replace
from bisect import bisect_right
from datetime import date, datetime, time, timedelta
from functools import lru_cache
from enum import Enum, StrEnum, auto
import hashlib
import json
import logging
import math
import os
from pathlib import Path
import re
import shutil
import sqlite3
import stat
import subprocess
from time import monotonic as monotonic_time
import tomllib
from typing import Literal, NamedTuple, TypeGuard
import unicodedata
from urllib.parse import parse_qs, urlsplit
from zoneinfo import ZoneInfo

from fed_program import distinct_fields, run_fed
from spot_mix import DEFAULT_KIND, SpotFieldError, spot_profile, spot_settings

LOG = logging.getLogger("radio.models")

HANDLE_RE = re.compile(r"[A-Za-z0-9][A-Za-z0-9_.-]{0,62}")
SLUG_RE = re.compile(r"[a-z0-9]+(?:-[a-z0-9]+)*")
BINDING_SAFE_RE = re.compile(r"[a-z0-9][a-z0-9_-]{0,62}")
KEY_RE = re.compile(r"[0-9a-f]{64}")
VIDEO_RE = re.compile(r"[A-Za-z0-9_-]{11}")
ISRC_RE = re.compile(r"[A-Z0-9]{12}")
SPOTIFY_URI_RE = re.compile(r"spotify:track:([A-Za-z0-9]{22})")
SPOTIFY_URL_RE = re.compile(r"(?:/intl-[a-z]{2,3}(?:-[A-Za-z0-9]{2,8})*)?/track/([A-Za-z0-9]{22})")
PRIVATE_RE = re.compile(r"(?i)(?:https?://|www\.|://|/Users/|/home/|(?:\d[ -]?){9}|[A-Za-z0-9_-]{44})")
BRACKET_RE = re.compile(r"[\[\]<>]")

MAX_CONFIG_BYTES = 512 * 1024


def _reader_times() -> tuple[float, float]:
    with Path(__file__).with_name("station-reader.toml").open("rb") as file:
        times = tomllib.load(file)
    if (times.keys() != {"timeout_seconds", "retry_seconds"}
            or any(type(n) not in (int, float) or not math.isfinite(n) or n <= 0 for n in times.values())):
        raise ValueError("Expected positive reader timeout and retry intervals in station-reader.toml")
    return times["timeout_seconds"], times["retry_seconds"]


READER_TIMEOUT, READER_RETRY = _reader_times()
STANDALONE_ROSTER = Path(__file__).resolve().with_name("standalone-station.toml")
UNCONFIGURED_ROSTER = Path(__file__).resolve().with_name("unconfigured-station.toml")
MAX_LOCAL_VOICE_TIMEOUT = 900
# Supertonic resolves --style NAME as voice_styles/NAME.json. Reserve the
# suffix within a 255-byte filesystem component. Presets are ASCII below.
MAX_SUPERTONIC_PRESET = 255 - len(".json")
AIR_TICK_SECONDS = 0.2
VOICE_LOOKAHEAD_SECONDS = 20
# Defaults of handover and voice synthesis timeout knobs in [station].
HANDOVER_SECONDS = 4 * 60
TTS_HTTP_TIMEOUT_SECONDS = 25
DIALOGUE_FIRST_AUDIO_TIMEOUT_SECONDS = 5
FFMPEG_ENCODE_TIMEOUT_SECONDS = 20
LOCAL_TTS_TIMEOUT_SECONDS = 45
# First pause before an approved script is recorded again. Every failure adds as much.
SPEECH_RETRY_SECONDS = 30
# Defaults of `timed_window_seconds` and `timed_rest_seconds` in [station].
TIMED_WINDOW_SECONDS = 8 * 60
TIMED_REST_SECONDS = 4 * 3600
# A presenter's song that a booked minute would cut shorter than this airs whole, after the minute's clip
# (RFC #60381 §3.6).
SONG_LEAST_SECONDS = 60
# Defaults of `request_hold_seconds` and `panel_pickup_hold_seconds` in [station].
REQUEST_HOLD_SECONDS = 180
PANEL_PICKUP_HOLD_SECONDS = 30
# The station controller and decider both negotiate local IPC before exchanging work.
# A process greeting has a separate deadline from a question during an audio tick.
STATION_HANDSHAKE_TIMEOUT = 5.0
# A non-responsive local pipe blocks every controller call. This watchdog
# covers one exchange only. Source reads and judgments run off the pipe.
HOST_PIPE_TIMEOUT_SECONDS = 30.0
# Default and longest wait for masc-radio-decide, one clock tick (RFC #60381 §6.2).
DECIDE_TIMEOUT_SECONDS = AIR_TICK_SECONDS
# A daily schedule repeats within 25 hours, the length of the day clocks fall back.
SCHEDULE_REPEAT_HOURS = 25
# Quiet time after which a presenter's programme reads (RFC #59600 §3.2).
READING_AFTER_SILENCE_SECONDS = 300
# Default `same_recording_seconds` in [station]. Apple rounds
# milliseconds and YouTube reports whole seconds, so one master can differ by one.
SAME_RECORDING_SECONDS = 1


class TrackSource(StrEnum):
    YOUTUBE = "youtube"
    LOCAL = "local"
    SPOTIFY = "spotify"
    APPLE_MUSIC = "apple_music"
    SOUNDCLOUD = "soundcloud"
    VAULT = "vault"


class PresenterReview(StrEnum):
    INVITATION = "script_review"
    PATCH = "script_verdict"


class Delivery(StrEnum):
    SCRIPTED = "scripted"
    AD_LIB = "ad_lib"


class BreakState(StrEnum):
    OFF_DUTY = "off_duty"
    AWAITING_PANEL = "awaiting_panel"
    LISTENER_REQUEST = "listener_request"
    HANDOVER = "handover"
    AT_MIC = "at_mic"
    UNCOVERED = "uncovered"
    READY = "ready"


class SegmentKind(StrEnum):
    VOICE = "voice"
    TRACK = "track"
    SPOT = "spot"


class QueueRemoval(Enum):
    """Dropping a recording need not close the question attached to it."""
    KEEP_INVITATION = auto()
    WITHDRAW_INVITATION = auto()


@dataclass(frozen=True, slots=True)
class PanelQueue:
    """The queue prefix already discarded by the clock and its media read policy."""
    skipped: tuple[str, ...] = ()
    withdrawn: frozenset[str] = frozenset()
    observe: bool = False


LIVE_QUEUE = PanelQueue()


class ReportUse(Enum):
    """Only playout requests new reporting. Observation leaves desk state unchanged."""
    PLAYOUT = auto()
    HINT = auto()
    OBSERVE = auto()


class FillSource(StrEnum):
    STATION = "station"
    STANDBY = "standby"


class PlayPurpose(StrEnum):
    """Why the station aired a clip. Song repeat rules count only transitions."""
    TRANSITION = "transition"
    READING_BREAK = "reading_break"
    FALLBACK = "fallback"


class SegmentStatus(StrEnum):
    QUEUED = "queued"
    PLAYING = "playing"
    FINISHED = "finished"
    SKIPPED = "skipped"
    FAILED = "failed"
    CANCELLED = "cancelled"


class AskState(StrEnum):
    OPEN = "open"
    ANSWERED = "answered"
    DECLINED = "declined"
    WITHDRAWN = "withdrawn"
    EXPIRED = "expired"


class RequestStatus(StrEnum):
    PENDING = "pending"
    PLAYED = "played"
    REPLIED = "replied"
    DISMISSED = "dismissed"


class PlaybackMode(StrEnum):
    LIVE = "live"
    REHEARSAL = "rehearsal"
    OFF = "off"


class ControlCommand(StrEnum):
    PAUSE = "pause"
    RESUME = "resume"
    SKIP = "skip"
    STOP = "stop"


class DialogueModel(StrEnum):
    RUNTIME = "runtime"
    FLASH = "eleven_flash_v2_5"
    TURBO = "eleven_v4_turbo"
    SUPERTONIC = "supertonic"


class ReplyDecision(StrEnum):
    ACCEPT = "accept"
    DECLINE = "decline"


class ShiftStatus(StrEnum):
    INVITED = "invited"
    COMMITTED = "committed"
    ON_AIR = "on_air"
    COMPLETED = "completed"
    DECLINED = "declined"
    RELEASED = "released"
    SUPERSEDED = "superseded"


class StandbyState(StrEnum):
    OPEN = "open"
    ACCEPTED = "accepted"
    DECLINED = "declined"
    EXPIRED = "expired"
    CANCELLED = "cancelled"


class NewsroomKind(StrEnum):
    BULLETIN = "bulletin"
    SPOT = "spot"
    PITCH = "pitch"
    SCHEDULE_NOTE = "schedule_note"


class NewsroomStatus(StrEnum):
    PENDING = "pending"
    APPROVED = "approved"
    QUEUED = "queued"
    EXPIRED = "expired"
    AIRED = "aired"
    DISMISSED = "dismissed"


class ReactionKind(StrEnum):
    ENJOY = "enjoy"
    MUSIC = "music"
    TALK = "talk"


class SignalKind(StrEnum):
    SCRIPT_REVIEW = "radio_script_review"
    SCRIPT_CHANGES = "radio_script_changes"
    SCRIPT_QUEUED = "radio_script_queued"
    BREAK_DUE = "radio_break_due"
    BREAK_REMINDER = "radio_break_reminder"
    SHIFT_PREPARE = "radio_shift_prepare"
    SHIFT_START = "radio_shift_start"
    SHIFT_CLOSING = "radio_shift_closing"
    SHIFT_INVITE = "radio_shift_invite"
    STANDBY_OFFER = "radio_standby_offer"
    PANEL_ASK = "radio_panel_ask"
    PANEL_REPLY = "radio_panel_reply"
    NEWSROOM_BRIEF = "radio_newsroom_brief"
    LISTENER_REQUEST = "radio_listener_request"


# Every listener request goes out here too, whoever is on air. The station
# does not choose who hears it. That is up to the cables.
REQUEST_RECEIVED = "request_received"


# Goes out when the report of a programme can be read. The station does not
# choose who hears it or what they make of it. That is up to the cables.
PROGRAMME_ENDED = "programme_ended"


def canonical(value) -> bytes:
    return json.dumps(
        value, ensure_ascii=False, separators=(",", ":"), sort_keys=True, allow_nan=False
    ).encode("utf-8")


def identity(*values) -> str:
    return hashlib.sha256(canonical(values)).hexdigest()


def programme_identity(channel: str, title: str | None, start: int, end: int,
                       host: str | None, booking: str | None) -> str:
    """A timed booking has its own key. Unscheduled audio can span hourly clock rows."""
    occurrence = (title, start, end) if title is not None else None
    return identity("programme-v1", channel, occurrence, host, booking)


def slug(value: str, label: str = "slug") -> str:
    if not isinstance(value, str) or not SLUG_RE.fullmatch(value) or len(value) > 64:
        raise ValueError(f"Invalid {label}: use lowercase letters, digits, and hyphens")
    return value


def handle(value: str) -> str:
    if not isinstance(value, str) or not HANDLE_RE.fullmatch(value) or ".." in value:
        raise ValueError("Invalid participant handle")
    return value


def binding_id(prefix: str, participant: str) -> str:
    """Map (prefix, handle) to a collision-free MASC-safe output/webhook identifier.

    MASC Patchbay forbids dots, uppercase, or lengths > 63 in addon output IDs.
    """
    clean_prefix = slug(prefix, "binding prefix")
    clean_handle = handle(participant)
    direct = f"{clean_prefix}-{clean_handle}"
    if BINDING_SAFE_RE.fullmatch(direct):
        return direct
    folded = re.sub(r"[^a-z0-9_-]+", "-", clean_handle.lower()).strip("-_") or "p"
    suffix = identity("radio-binding-v1", clean_prefix, clean_handle)[:10]
    head_max = 63 - len(clean_prefix) - 1 - 1 - len(suffix)
    return f"{clean_prefix}-{folded[:max(1, head_max)]}-{suffix}"


def token(value: str) -> str:
    if not isinstance(value, str) or not KEY_RE.fullmatch(value):
        raise ValueError("Invalid identifier token")
    return value


# Private review notes (script feedback, break notes, self reviews) are never
# spoken. One worker reply must fit lane.toml's max_reply_bytes, and a script
# read can carry about seventeen of them: at 2,000 Korean characters each that
# is 204 KB of the 512 KB, since a reply holds its text twice. A longer note
# could be stored and then make its own script unreadable.
PRIVATE_NOTE_MAX = 2000


def plain(value: str, maximum: int = 240) -> str:
    if (not isinstance(value, str) or not value.strip() or len(value) > maximum
            or any(unicodedata.category(c).startswith("C") for c in value)):
        raise ValueError("Expected one short line of plain text")
    return unicodedata.normalize("NFC", value.strip())


def programme_label(value: str, maximum: int) -> str:
    """Keep the exact label approved and normalized by the programme desk.

    The reader may have an older Unicode database. Its Cn (unassigned)
    category cannot revoke a character accepted by the writer. Still reject
    malformed rows and known controls, format, surrogate and private codes.
    """
    if (not isinstance(value, str) or not value.strip() or len(value) > maximum
            or any(unicodedata.category(c) in {"Cc", "Cf", "Cs", "Co"} for c in value)):
        raise ValueError("Invalid stored programme label")
    return value


def spoken(value: str, maximum: int = 600) -> str:
    if isinstance(value, str):
        value = re.sub(r"[\r\n ]+", " ", value).strip()
    if isinstance(value, str) and len(value) > maximum:
        raise ValueError(f"Shorten spoken text from {len(value)} to at most {maximum} characters")
    phrase = plain(value, maximum)
    if PRIVATE_RE.search(phrase) or any(marker in phrase for marker in ("**", "<", ">", "[", "]")):
        raise ValueError("Use natural spoken words without URLs, file paths, or markup")
    return phrase


def speech_label(value: str, maximum: int = 120) -> str:
    """Clean catalog titles (which may carry [MV] or [Official Audio]) for spoken insertion."""
    cleaned = BRACKET_RE.sub(" ", value)
    cleaned = re.sub(r"\s+", " ", cleaned).strip()
    return plain(cleaned, maximum)


def https_url(value: str, *, allow_empty: bool = False) -> str:
    if allow_empty and value == "":
        return ""
    if not isinstance(value, str) or len(value) > 2048:
        raise ValueError("Invalid URL")
    parsed = urlsplit(value.strip())
    if parsed.scheme != "https" or not parsed.netloc or parsed.username is not None:
        raise ValueError("URL must use https://")
    return value.strip()


def normalize_text(value: str) -> str:
    return "".join(c for c in value.casefold() if c.isalnum())


def video_id(value: str) -> str | None:
    if not isinstance(value, str) or len(value) > 2048:
        return None
    value = value.strip()
    if VIDEO_RE.fullmatch(value):
        return value
    try:
        url = urlsplit(value)
    except ValueError:
        return None
    if url.scheme != "https":
        return None
    host = url.netloc.lower()
    if host == "youtu.be":
        vid = url.path.lstrip("/").split("/", 1)[0]
    elif host in ("www.youtube.com", "music.youtube.com", "youtube.com", "m.youtube.com") and url.path == "/watch":
        values = parse_qs(url.query, keep_blank_values=True).get("v", [])
        if len(values) != 1:
            return None
        vid = values[0]
    else:
        return None
    return vid if VIDEO_RE.fullmatch(vid) else None


APPLE_SONG_RE = re.compile(r"[1-9][0-9]{0,19}")


def apple_song_id(value: str) -> str | None:
    """Extract only a numeric Apple Music song ID from an official music.apple.com link."""
    if not isinstance(value, str) or len(value) > 2048:
        return None
    try:
        parsed = urlsplit(value.strip())
    except ValueError:
        return None
    if parsed.scheme != "https" or parsed.netloc.lower() != "music.apple.com":
        return None
    params = parse_qs(parsed.query, keep_blank_values=True).get("i", [])
    if len(params) == 1 and APPLE_SONG_RE.fullmatch(params[0]):
        return params[0]
    if len(params) > 1:
        return None
    parts = [part for part in parsed.path.split("/") if part]
    if len(parts) >= 2 and "song" in parts[:-1] and APPLE_SONG_RE.fullmatch(parts[-1]):
        return parts[-1]
    return None


SOUNDCLOUD_SEG_RE = re.compile(r"[A-Za-z0-9][A-Za-z0-9_-]{0,99}")
SOUNDCLOUD_RESERVED = {
    "discover", "stream", "search", "upload", "you", "settings", "charts",
    "pages", "terms-of-use", "imprint", "jobs", "pro", "go", "stations",
    "popular", "tags", "people", "messages", "notifications",
}


def soundcloud_track_url(value: str) -> str | None:
    """Validate and canonicalize an official https://soundcloud.com/<user>/<track> URL."""
    if not isinstance(value, str) or len(value) > 2048:
        return None
    try:
        parsed = urlsplit(value.strip())
    except ValueError:
        return None
    if parsed.scheme != "https" or parsed.netloc.lower() not in ("soundcloud.com", "www.soundcloud.com", "m.soundcloud.com"):
        return None
    if parsed.username is not None or parsed.password is not None:
        return None
    parts = [part for part in parsed.path.split("/") if part]
    if len(parts) != 2:
        return None
    user, track = parts
    user_l, track_l = user.lower(), track.lower()
    if user_l in SOUNDCLOUD_RESERVED or track_l in (
        "sets", "likes", "tracks", "albums", "reposts",
        "popular-tracks", "following", "followers", "comments",
    ):
        return None
    if not (SOUNDCLOUD_SEG_RE.fullmatch(user_l) and SOUNDCLOUD_SEG_RE.fullmatch(track_l)):
        return None
    return f"https://soundcloud.com/{user_l}/{track_l}"


def spotify_track_uri(value: str) -> str | None:
    if not isinstance(value, str) or len(value) > 2048:
        return None
    value = value.strip()
    if m := SPOTIFY_URI_RE.fullmatch(value):
        return f"spotify:track:{m.group(1)}"
    try:
        url = urlsplit(value)
    except ValueError:
        return None
    if url.scheme == "https" and url.netloc.lower() == "open.spotify.com":
        if m := SPOTIFY_URL_RE.fullmatch(url.path):
            return f"spotify:track:{m.group(1)}"
    return None


def directory(root: Path | str) -> Path:
    path = Path(root)
    path.mkdir(parents=True, exist_ok=True, mode=0o700)
    info = path.lstat()
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.geteuid() or info.st_mode & 0o077:
        raise ValueError("Directory must be owner-controlled (chmod 700)")
    return path


def workspace_root(base: Path | str) -> Path:
    """Validate <base>/.masc, allowing a single owner-controlled root redirect."""
    raw = Path(base) / ".masc"
    raw_info = raw.lstat()
    if stat.S_ISLNK(raw_info.st_mode):
        if raw_info.st_uid != os.geteuid():
            raise ValueError("The .masc symlink must be owned by this user")
    root = raw.resolve(strict=True)
    info = root.lstat()
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.geteuid() or info.st_mode & 0o022:
        raise ValueError("The MASC workspace must be an owner-controlled directory")
    return root


def read_private_file(path: Path, *, max_bytes: int = MAX_CONFIG_BYTES, secret: bool = False) -> bytes:
    """Read a regular, non-symlink, owner-controlled file without TOCTOU."""
    parent = path.parent
    dir_fd = os.open(parent, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        pinfo = os.fstat(dir_fd)
        if pinfo.st_uid != os.geteuid() or pinfo.st_mode & 0o022:
            raise ValueError(f"Parent directory of {path.name} must be owner-controlled")
        fd = os.open(path.name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=dir_fd)
    finally:
        os.close(dir_fd)
    with os.fdopen(fd, "rb") as stream:
        info = os.fstat(fd)
        mode_mask = 0o077 if secret else 0o022
        if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.geteuid()
                or info.st_mode & mode_mask or info.st_size > max_bytes):
            raise ValueError(f"{path.name} must be a private owner-controlled regular file")
        if secret and (info.st_nlink != 1 or info.st_size == 0):
            raise ValueError(f"{path.name} must be a non-empty unshared secret file")
        data = stream.read(max_bytes + 1)
    if len(data) > max_bytes:
        raise ValueError(f"{path.name} exceeds {max_bytes} bytes")
    return data


# ---- Explicit Safe Projections (never leak host paths or internal handles) ----

def playing_at(segment: dict | None, now: float) -> TypeGuard[dict]:
    """Listeners only see the airing interval. The clock still owns unfinished rows."""
    return (segment is not None and segment.get("started_at") is not None
            and segment.get("ends_at") is not None and segment["started_at"] <= now < segment["ends_at"])


def normalize_isrc(value: object) -> str | None:
    if not isinstance(value, str):
        return None
    cleaned = value.strip().replace("-", "").upper()
    return cleaned if ISRC_RE.fullmatch(cleaned) else None


def public_track(track: dict | None) -> dict | None:
    if track is None:
        return None
    out = {
        "id": track["id"],
        "video": track["id"] if track.get("source") == TrackSource.YOUTUBE else track.get("video"),
        "source": track.get("source"),
        "artist": track.get("artist"),
        "title": track.get("title"),
        "seconds": track.get("seconds"),
        "channel": track.get("channel"),
        "url": track.get("url", ""),
    }
    if track.get("source") == TrackSource.APPLE_MUSIC and isinstance(track.get("id"), str):
        raw_id = track["id"].removeprefix("apple:")
        if APPLE_SONG_RE.fullmatch(raw_id):
            out["apple_song"] = raw_id
    elif track.get("apple_song"):
        out["apple_song"] = track["apple_song"]
    if track.get("source") == TrackSource.SPOTIFY and isinstance(track.get("id"), str):
        if suri := spotify_track_uri(track["id"]):
            out["spotify_uri"] = suri
            out["spotify_id"] = suri.split(":")[-1]
    if track.get("source") == TrackSource.SOUNDCLOUD and isinstance(track.get("url"), str):
        if sc_url := soundcloud_track_url(track["url"]):
            out["soundcloud_url"] = sc_url
    if track.get("source") == TrackSource.LOCAL and isinstance(track.get("id"), str) and track["id"].startswith("local:"):
        out["audio_url"] = f"/track/{track['id']}"
    if track.get("source") == TrackSource.VAULT and isinstance(track.get("id"), str) and track["id"].startswith("vault:"):
        asset_id = track["id"].removeprefix("vault:")
        if KEY_RE.fullmatch(asset_id):
            out["audio_url"] = f"/media/{asset_id}"
            out["vault_asset"] = asset_id
    for extra in ("provider", "store", "ref"):
        if extra in track and track[extra] is not None:
            out[extra] = track[extra]
    if isrc := normalize_isrc(track.get("isrc")):
        out["isrc"] = isrc
    if isinstance(track.get("album"), str) and track["album"]:
        out["album"] = track["album"]
    if type(track.get("release_year")) is int and 1900 <= track["release_year"] <= 2100:
        out["release_year"] = track["release_year"]
    return out


def keeper_track(track: dict | None) -> dict | None:
    if track is None:
        return None
    out = public_track(track)
    out["tags"] = list(track.get("tags", []))
    if "recently_played" in track:
        out["recently_played"] = bool(track["recently_played"])
    return out


def keeper_segment(seg: dict, *, private_turn: bool = False) -> dict:
    out = {
        "id": seg["id"],
        "channel": seg["channel"],
        "kind": seg["kind"],
        "status": seg["status"],
        "speaker": seg["speaker"],
        "credit": seg["speaker_name"],
        "is_panel": bool(seg["is_panel"]),
        "text": seg["text"],
        "title": seg["title"],
        "thread_id": seg["thread_id"],
        "duration": seg["duration"],
        "started_at": seg["started_at"],
        "ends_at": seg["ends_at"],
    }
    if seg.get("track"):
        out["track"] = keeper_track(seg["track"])
    if private_turn and seg["thread_id"] and seg["started_at"] is None:
        # Preserve queue order and pagination. The guest reads their own
        # question through the addressed inbox, never through the public queue.
        out["thread_id"] = None
        if seg["kind"] == SegmentKind.VOICE:
            out.update(text=None, title=None, speaker=None, credit=None)
    return out


# ---- Station & Multi-Channel Configuration ----

def _strict_int(value, name: str, *, minimum: int, maximum: int) -> int:
    if type(value) is not int or not (minimum <= value <= maximum):
        raise ValueError(f"{name} must be an integer between {minimum} and {maximum}")
    return value


def _strict_keys(table: dict, allowed: set[str], section: str):
    unknown = set(table) - allowed
    if unknown:
        raise ValueError(f"Unknown keys in {section}: {', '.join(sorted(unknown))}")


@lru_cache
def scheduled_times(day: date, minute: int, tz: ZoneInfo) -> tuple[int, ...]:
    """Real occurrences of a local minute. A fold can supply two, a gap none."""
    instants = set()
    for hour in range(24):
        wall = datetime.combine(day, time(hour, minute), tz)
        for at in {wall.timestamp(), wall.replace(fold=1).timestamp()}:
            if datetime.fromtimestamp(at, tz) == wall:
                instants.add(int(at))
    return tuple(sorted(instants))


def scheduled_minute(minute: int, second: int, day: date, tz: ZoneInfo, *, following: bool) -> int:
    """An opening at this second belongs to the current window, never the next."""
    while True:
        slots = scheduled_times(day, minute, tz)
        index = bisect_right(slots, second)
        if following:
            if index < len(slots):
                return slots[index]
            day += timedelta(days=1)
        else:
            if index > 0:
                return slots[index - 1]
            day -= timedelta(days=1)


def _hour_boundary(wall: datetime) -> int:
    """Use the first occurrence of a repeated hour or the first instant after a gap."""
    first = int(wall.timestamp())
    other = int(wall.replace(fold=1).timestamp())
    if first <= other:
        return first
    # In a gap the two offsets bracket the jump in reverse order. Rounding
    # forward by the gap length would lose part of e.g. Chatham's 03:00 show.
    lo, hi = other, first
    while hi - lo > 1:
        mid = (lo + hi) // 2
        if datetime.fromtimestamp(mid, wall.tzinfo) < wall:
            lo = mid
        else:
            hi = mid
    return hi


def programme_window(midnight: datetime, start_hour: int, end_hour: int) -> tuple[int, int]:
    """One station-local occurrence. Equal boundaries mean the slot did not exist."""
    return (_hour_boundary(midnight + timedelta(hours=start_hour)),
            _hour_boundary(midnight + timedelta(hours=end_hour)))


# The longest text of each key of a programme: in station.toml, in a timetable
# that radio_configure sets, and on the operator's page.
SHOW_TEXT_LIMITS = {
    "title": 120, "credit": 40, "concept": 160, "topic": 240, "audience": 160, "aim": 240, "direction": 400,
    "sound": 120, "lens": 160,
}


class SlotFormat(StrEnum):
    """Who fills a programme: a Keeper host, or the station reading a book (RFC #59600)."""

    HOSTED = "hosted"
    READING = "reading"


@dataclass(frozen=True)
class ShowSlot:
    index: int
    start_hour: int
    end_hour: int
    title: str
    host: str | None = None
    credit: str | None = None
    concept: str = ""
    topic: str = ""
    audience: str = ""
    aim: str = ""
    direction: str = ""
    sound: str = ""
    lens: str = ""
    panelists: tuple[str, ...] = ()
    review_music_breaks: bool = False
    format: SlotFormat = SlotFormat.HOSTED
    music_editor: str | None = None
    review_panel_sources: bool = False

    def __post_init__(self):
        if self.format is SlotFormat.READING and self.music_editor:
            raise ValueError("Reading programmes cannot assign a music editor")
        if self.format is SlotFormat.READING and self.review_panel_sources:
            raise ValueError("A reading programme has no panel sources to review")
        if self.format is SlotFormat.READING and (self.host or self.panelists or self.review_music_breaks):
            raise ValueError("A reading programme has no host, panelists or music-break review")

    def to_public(self, start_ts: int, end_ts: int, credits: dict[str, str]) -> dict:
        credit = self.credit or (credits.get(self.host, self.host) if self.host else None)
        # A hosted programme leaves `format` out. The script desk hashes this
        # projection into its programme identity, so a new key would cancel
        # every draft written before the upgrade.
        shape = {"format": self.format.value} if self.format is SlotFormat.READING else {}
        return {
            "index": self.index,
            "start": start_ts,
            "end": end_ts,
            "start_hour": self.start_hour,
            "end_hour": self.end_hour,
            "title": self.title,
            "credit": credit,
            "concept": self.concept,
            "topic": self.topic,
            "aim": self.aim,
            "sound": self.sound,
            "panelist_credits": [credits.get(p, p) for p in self.panelists],
            **shape,
        }

    def to_keeper(self, start_ts: int, end_ts: int, credits: dict[str, str]) -> dict:
        return {
            **self.to_public(start_ts, end_ts, credits),
            "host": self.host,
            "audience": self.audience,
            "direction": self.direction,
            "lens": self.lens,
            "panelists": list(self.panelists),
            **({"review_music_breaks": True} if self.review_music_breaks else {}),
            **({"review_panel_sources": True} if self.review_panel_sources else {}),
        }


@dataclass(frozen=True)
class ChannelConfig:
    id: str
    name: str
    frequency: str = ""
    description: str = ""
    default_host: str | None = None
    enabled: bool = True
    dynamic: bool = False
    shows: tuple[ShowSlot, ...] = ()
    brief_editor: str | None = None

    def schedule_mode(self) -> str:
        if self.shows:
            return "scheduled"
        if self.default_host:
            return "continuous"
        return "on_demand"

    def current_show(self, now: float, tz: ZoneInfo) -> tuple[ShowSlot | None, int, int]:
        if not math.isfinite(now):
            raise ValueError("Invalid clock timestamp")
        local = datetime.fromtimestamp(now, tz)
        day = local.replace(hour=0, minute=0, second=0, microsecond=0)
        hour = local.hour
        # A rollback can cross an hour boundary partway through a show.
        # Do not reopen a slot that has already handed over.
        while local.fold and _hour_boundary(day + timedelta(hours=hour + 1)) <= now:
            hour += 1
            if hour == 24:
                day += timedelta(days=1)
                hour = 0
        for show in self.shows:
            if show.start_hour <= hour < show.end_hour:
                st_ts, en_ts = programme_window(day, show.start_hour, show.end_hour)
                return show, st_ts, en_ts
        st_ts, en_ts = programme_window(day, hour, hour + 1)
        return None, st_ts, en_ts

    def previous_show(self, before: float, tz: ZoneInfo) -> tuple[ShowSlot, int] | None:
        """The scheduled slot that ended last by `before`, and its start. Empty hours are passed over."""
        at = before - 1
        for _ in range(SCHEDULE_REPEAT_HOURS):
            show, start, _ = self.current_show(at, tz)
            if show is not None:
                return show, start
            at = start - 1
        return None

    def next_show(self, now: float, tz: ZoneInfo, credits: dict[str, str], *, for_keeper: bool = False) -> dict | None:
        if not self.enabled:
            return None
        rows = self.day_schedule(now, tz, credits, for_keeper=for_keeper, future_only=True)
        return rows[0] if rows else None

    def active_host(self, now: float, tz: ZoneInfo) -> str | None:
        if not self.enabled:
            return None
        show, _, _ = self.current_show(now, tz)
        if show and show.format is SlotFormat.READING:
            return None
        if show and show.host:
            return show.host
        return self.default_host

    def day_schedule(
        self,
        now: float,
        tz: ZoneInfo,
        credits: dict[str, str],
        *,
        for_keeper: bool = False,
        shift_hosts: dict[int, str] | None = None,
        future_only: bool = False,
    ) -> list[dict]:
        if not self.shows:
            return []
        local = datetime.fromtimestamp(now, tz)
        day_start = local.replace(hour=0, minute=0, second=0, microsecond=0)
        rows = []
        for show in self.shows:
            if show.end_hour <= show.start_hour:
                raise ValueError("Invalid programme hours")
            # Walk local dates. A spring clock change can erase an entire slot.
            day = day_start
            while True:
                st_ts, en_ts = programme_window(day, show.start_hour, show.end_hour)
                if st_ts < en_ts and (st_ts if future_only else en_ts) > now:
                    break
                day += timedelta(days=1)
            row = show.to_keeper(st_ts, en_ts, credits) if for_keeper else show.to_public(st_ts, en_ts, credits)
            if shift_hosts and st_ts in shift_hosts and shift_hosts[st_ts] != show.host:
                override_host = shift_hosts[st_ts]
                row["credit"] = credits.get(override_host, override_host)
                if for_keeper:
                    row["host"] = override_host
            row["is_current"] = bool(st_ts <= now < en_ts)
            rows.append(row)
        rows.sort(key=lambda r: r["start"])
        return rows


@dataclass(frozen=True)
class Spot:
    id: str
    title: str
    words: str
    kind: str = DEFAULT_KIND
    mood: str = spot_settings(DEFAULT_KIND)[1]
    voice: str = "station"


@dataclass(frozen=True)
class Recording:
    tracks: tuple[str, ...]
    local_sha256: dict[str, str]


# A browser may run a hidden tab's timer once a minute, so a shorter period
# would not be kept.
LISTENER_REPORT_SECONDS_MIN = 60


@dataclass(frozen=True, slots=True)
class ListenerLimits:
    """Operator-only listener counting: a report period and the most tabs counted at once."""
    period: int
    tabs: int


@dataclass(frozen=True)
class RecordingAccess:
    alternatives: tuple[Recording, ...]
    local_pins: dict[str, str]
    unavailable_youtube_embeds: frozenset[str]
    # None withdraws a host's same_recording declarations with the alternatives.
    same_recording_seconds: int | None


@dataclass(frozen=True)
class LocalVoiceEngine:
    """A station's allowlist for one local model. No executable, URL or host path."""

    label: str
    voices: dict[str, str]
    version: str
    timeout_seconds: int

    @classmethod
    def parse(cls, name: str, item: dict) -> "LocalVoiceEngine":
        slug(name, "local model name")
        if name in set(DialogueModel) or not isinstance(item, dict):
            raise ValueError("Provide a distinct local model table")
        _strict_keys(item, {"label", "voices", "version", "timeout_seconds"}, "local_voices")
        voices = item.get("voices")
        if not isinstance(voices, dict) or not voices:
            raise ValueError("Each local model requires named voices and their display labels")
        return cls(
            spoken(item.get("label", name), 80),
            {handle(k): spoken(v, 80) for k, v in voices.items()},
            handle(item.get("version", "v1")),
            _strict_int(item.get("timeout_seconds", 30), "timeout_seconds", minimum=1, maximum=MAX_LOCAL_VOICE_TIMEOUT),
        )


@dataclass(frozen=True)
class VoiceRoute:
    model: str
    voice: str | None = None
    version: str | None = None
    timeout_seconds: int | None = None

    @classmethod
    def parse(cls, choice, engines: dict[str, LocalVoiceEngine]) -> "VoiceRoute":
        if isinstance(choice, str):
            choice = {"model": choice}
        if not isinstance(choice, dict) or not isinstance(choice.get("model"), str):
            raise ValueError("Provide a model name or a model and voice table")
        _strict_keys(choice, {"model", "voice"}, "speech model")
        model, voice = choice["model"], choice.get("voice")
        if "voice" in choice and not isinstance(voice, str):
            raise ValueError("Provide a named voice")
        if model in engines:
            engine = engines[model]
            if voice not in engine.voices:
                raise ValueError("Select a registered voice for this local model")
            return cls(model, voice, engine.version, engine.timeout_seconds)
        provider = DialogueModel(model)
        if voice is not None:
            if provider == DialogueModel.SUPERTONIC:
                if (len(voice) > MAX_SUPERTONIC_PRESET
                        or not re.fullmatch(r"[A-Za-z0-9_][A-Za-z0-9_-]*", voice)):
                    raise ValueError("Supertonic requires a preset name without a leading dash")
            elif provider == DialogueModel.RUNTIME:
                raise ValueError("Runtime uses the speaker's own voice settings")
            else:
                handle(voice)  # voices.json alias, never an arbitrary endpoint
        return cls(provider, voice)

    def document(self) -> dict:
        return {"model": self.model, **({"voice": self.voice} if self.voice else {})}


@dataclass(frozen=True)
class SpeechProfile:
    """Private presenter direction and explicit provider order for each kind of turn."""

    dialect: str | None = None
    direction: str | None = None
    models: tuple[VoiceRoute, ...] = ()
    backchannel_models: tuple[VoiceRoute, ...] = ()

    @classmethod
    def parse(cls, item: dict, engines: dict[str, LocalVoiceEngine] | None = None) -> "SpeechProfile":
        if not isinstance(item, dict):
            raise ValueError("Each participants.speech entry must be a table")
        _strict_keys(item, {"dialect", "direction", "models", "backchannel_models", "supertonic_voice"},
                     "participants.speech")

        def routes(key: str) -> tuple[VoiceRoute, ...]:
            if key not in item:
                return ()
            choices = item[key]
            if not isinstance(choices, list) or not choices:
                raise ValueError("Provide a nonempty list of speech models in preferred order")
            plan = tuple(VoiceRoute.parse(choice, engines or {}) for choice in choices)
            if len({route.model for route in plan}) != len(plan):
                raise ValueError("A speech model can only be tried once per turn")
            return plan

        models = routes("models")
        if "supertonic_voice" in item:
            if VoiceRoute(DialogueModel.SUPERTONIC) not in models:
                raise ValueError("supertonic_voice requires supertonic without an inline voice in models")
            preset = VoiceRoute.parse({"model": "supertonic", "voice": item["supertonic_voice"]}, {})
            models = tuple(preset if r.model == DialogueModel.SUPERTONIC else r for r in models)
        backchannels = routes("backchannel_models")
        if backchannels and not models:
            raise ValueError("Set a main speech plan before overriding backchannels")
        return cls(
            spoken(item["dialect"], 80) if "dialect" in item else None,
            spoken(item["direction"], 480) if "direction" in item else None,
            models, backchannels,
        )

    @property
    def supertonic_voice(self) -> str | None:
        return next((r.voice for r in self.models if r.model == DialogueModel.SUPERTONIC), None)

    def directions(self) -> dict:
        return {k: v for k, v in (("dialect", self.dialect), ("direction", self.direction)) if v}

    def document(self) -> dict:
        result = self.directions()
        for key, routes in (("models", self.models), ("backchannel_models", self.backchannel_models)):
            if routes:
                result[key] = [r.document() for r in routes]
        return result


@dataclass(frozen=True)
class StationConfig:
    name: str = "MASC Radio"
    motto: str = ""
    timezone: str = "UTC"
    outlet: str = ""
    language: str = "ko"
    country: str = "US"
    device_name: str = "MASC Radio"
    script_delivery: Delivery = Delivery.AD_LIB
    review_repeated_questions: bool = False
    recover_unread_reviews: bool = False
    explicit_panel_turns: bool = False
    review_prepared_replies: bool = False
    station_music: bool | Literal["on_failure"] = True
    listener_promos: tuple[str, ...] = ()
    listener_promos_for_originals: bool = False
    prefer_auto_sources: bool = False
    # None: receiver tabs do not report, and no listener count is kept.
    listener_counts: ListenerLimits | None = None
    unavailable_youtube_embeds: tuple[str, ...] = ()
    one_play_per_day: bool = False
    song_cooldown_hours: int = 0
    fallback_excerpt_cooldown_hours: int | None = None
    repeat_break_music: bool = True
    recordings: tuple[Recording, ...] = ()
    same_recording_seconds: int = SAME_RECORDING_SECONDS
    pre_break_seconds: int = 180
    max_pre_break_seconds: int = 240
    break_reminder_seconds: int = 75
    standby_failover_seconds: int = 90
    standby_offer_timeout_seconds: int = 120
    idle_spot_delay_seconds: int = 12
    notice_repeat_seconds: int = 0
    # Local minutes of the hour that open a window for one station notice. Outside them
    # notices rest and songs cover a quiet presenter. Empty keeps notices as ordinary fill.
    timed_minutes: tuple[int, ...] = ()
    # Seconds after a timed minute in which its notice, campaign or ad may still start.
    timed_window_seconds: int = TIMED_WINDOW_SECONDS
    # Seconds a campaign or ad rests on a channel after it airs.
    timed_rest_seconds: int = TIMED_REST_SECONDS
    # Seconds the clock waits for masc-radio-decide before it records no answer.
    decide_timeout_seconds: float = DECIDE_TIMEOUT_SECONDS
    request_hold_seconds: int = REQUEST_HOLD_SECONDS
    # Seconds a finished guest reply keeps automatic songs and station originals off the air
    # while the presenter is away.
    panel_pickup_hold_seconds: int = PANEL_PICKUP_HOLD_SECONDS
    reading_after_silence_seconds: int = READING_AFTER_SILENCE_SECONDS
    handover_seconds: int = HANDOVER_SECONDS
    voice_lookahead_seconds: int = VOICE_LOOKAHEAD_SECONDS
    tts_http_timeout_seconds: int = TTS_HTTP_TIMEOUT_SECONDS
    dialogue_first_audio_timeout_seconds: int = DIALOGUE_FIRST_AUDIO_TIMEOUT_SECONDS
    ffmpeg_encode_timeout_seconds: int = FFMPEG_ENCODE_TIMEOUT_SECONDS
    local_tts_timeout_seconds: int = LOCAL_TTS_TIMEOUT_SECONDS
    speech_retry_seconds: int = SPEECH_RETRY_SECONDS
    panel_ask_timeout_seconds: int = 120
    panel_buffer_seconds: int = 0
    buffer_panel_after_song: bool = False
    panel_idle_seconds: int = 0
    panel_start_seconds: int = 0
    panel_followup_seconds: int = 0
    panel_review_seconds: int = 0
    max_consecutive_spots: int = 3
    auto_dj_enabled: bool = True
    one_song_ahead: bool = False
    trust_cf_headers: bool = False
    allow_open_hosting: bool = False
    default_host: str | None = None
    credits: dict[str, str] = field(default_factory=dict)
    speech: dict[str, SpeechProfile] = field(default_factory=dict)
    local_voices: dict[str, LocalVoiceEngine] = field(default_factory=dict)
    hosts: tuple[str, ...] = ()
    panelists: tuple[str, ...] = ()
    standby_hosts: tuple[str, ...] = ()
    newsroom: tuple[str, ...] = ()
    channels: tuple[ChannelConfig, ...] = (ChannelConfig(id="main", name="Main", frequency="CH 1"),)
    revision: str = ""
    calendar_editor: str | None = None
    news_editor: str | None = None
    require_station_music_choice: bool = False

    @property
    def station_music_choice_required(self) -> bool:
        return self.station_music == "on_failure" and self.require_station_music_choice

    @property
    def rests_notices(self) -> bool:
        """A quiet channel can have every notice resting on purpose."""
        return bool(self.notice_repeat_seconds or self.timed_minutes)

    def tz(self) -> ZoneInfo:
        return ZoneInfo(self.timezone)

    def broadcast_day(self, now: float) -> tuple[int, int]:
        midnight = datetime.fromtimestamp(now, self.tz()).replace(hour=0, minute=0, second=0, microsecond=0)
        return programme_window(midnight, 0, 24)

    @property
    def limits_song_repeats(self) -> bool:
        return self.one_play_per_day or self.song_cooldown_hours > 0

    def song_history_window(self, now: float, *, include_today: bool = False) -> tuple[float, float]:
        """Keep programme dates independent from each channel's elapsed-time rule."""
        midnight, end = self.broadcast_day(now)
        if not self.song_cooldown_hours:
            return midnight, end
        # History queries have an inclusive lower bound. At exactly the
        # requested interval the recording is eligible again.
        since = math.nextafter(now - self.song_cooldown_hours * 3600, math.inf)
        if self.one_play_per_day or include_today:
            since = min(midnight, since)
        # A clock correction can move the station back across midnight.
        # Already-started rows stay in the history until the clock catches up.
        return since, math.inf

    def participant_credit(self, name: str | None) -> str:
        if not name:
            return self.name
        return self.credits.get(name, name)

    def channel(self, channel_id: str | None) -> ChannelConfig:
        if not self.channels:
            raise ValueError("No channels configured")
        if channel_id is None:
            return self.channels[0]
        cid = slug(channel_id, "channel")
        for ch in self.channels:
            if ch.id == cid:
                return ch
        raise ValueError(f"Unknown channel: {cid}")

    def busy_hosts(self, now: float, *, exclude_channel: str | None = None) -> set[str]:
        tz = self.tz()
        busy: set[str] = set()
        for ch in self.channels:
            if not ch.enabled or ch.id == exclude_channel:
                continue
            h = ch.active_host(now, tz)
            if h:
                busy.add(h)
        return busy

    def panel_roster(self, ch: ChannelConfig, now: float) -> tuple[str, ...]:
        """An empty show roster is intentional. Only a continuous channel uses the global panel."""
        show, _, _ = ch.current_show(now, self.tz())
        if not ch.enabled or (ch.shows and not show):
            return ()
        return show.panelists if show else self.panelists

    def panel_allowed(self, ch: ChannelConfig, now: float, guest: str) -> bool:
        return self.allow_open_hosting or guest in self.panel_roster(ch, now)

    def active_panelists(
        self,
        channel_id: str,
        now: float,
        *,
        exclude: str | None = None,
        busy: set[str] | None = None,
        extra_busy: set[str] | None = None,
    ) -> list[dict]:
        ch = self.channel(channel_id)
        names = self.panel_roster(ch, now)
        # Never pull a Keeper who is actively hosting another channel at this hour
        busy_elsewhere = self.busy_hosts(now, exclude_channel=ch.id) | set(extra_busy or set()) if busy is None else busy
        result = []
        seen: set[str] = set()
        for name in names:
            if name == exclude or name in busy_elsewhere or name in seen:
                continue
            seen.add(name)
            result.append({"handle": name, "credit": self.participant_credit(name)})
        return result

    def all_participants(self) -> tuple[list[str], list[str]]:
        host_list: list[str] = []
        panel_list: list[str] = []
        for h in [*self.hosts, *([self.default_host] if self.default_host else [])]:
            if h and h not in host_list:
                host_list.append(h)
        for p in self.panelists:
            if p and p not in panel_list:
                panel_list.append(p)
        for ch in self.channels:
            if ch.default_host and ch.default_host not in host_list:
                host_list.append(ch.default_host)
            for s in ch.shows:
                if s.host and s.host not in host_list:
                    host_list.append(s.host)
                for p in s.panelists:
                    if p and p not in panel_list:
                        panel_list.append(p)
        return host_list, panel_list

    def all_standby_hosts(self) -> list[str]:
        out: list[str] = []
        for s in self.standby_hosts:
            if s and s not in out:
                out.append(s)
        return out

    def all_newsroom(self) -> list[str]:
        out: list[str] = []
        for n in self.newsroom:
            if n and n not in out:
                out.append(n)
        return out

    def standby_candidates(
        self,
        channel_id: str,
        now: float,
        *,
        exclude: set[str] | None = None,
        busy: set[str] | None = None,
    ) -> list[str]:
        busy_elsewhere = self.busy_hosts(now, exclude_channel=channel_id) if busy is None else busy
        excluded = set(exclude or ()) | busy_elsewhere
        hosts, panels = self.all_participants()
        ordered: list[str] = []
        for name in (*self.standby_hosts, *hosts, *panels):
            if name and name not in excluded and name not in ordered:
                ordered.append(name)
        return ordered

    def can_host_shift(self, actor: str | None) -> bool:
        """A named standby can cover a specific accepted booking."""
        return self.is_host(actor) or actor in self.standby_hosts

    def is_host(self, actor: str | None) -> bool:
        if actor is None:
            return True
        if self.allow_open_hosting:
            return True
        hosts, _ = self.all_participants()
        return actor in hosts

    def is_panelist(self, actor: str | None) -> bool:
        if actor is None:
            return False
        _, panels = self.all_participants()
        return actor in panels

    def is_standby_host(self, actor: str | None) -> bool:
        if actor is None:
            return True
        return actor in self.standby_hosts or self.is_host(actor) or self.is_panelist(actor)

    def is_newsroom(self, actor: str | None) -> bool:
        if actor is None:
            return True
        return actor in self.newsroom

    def is_participant(self, actor: str | None) -> bool:
        return self.is_host(actor) or self.is_panelist(actor) or actor in self.standby_hosts or actor in self.newsroom

    @staticmethod
    def parse_show_slots(shows_raw, default_host: str | None = None) -> tuple[ShowSlot, ...]:
        """Single SSOT parser/validator for show slots in station.toml and runtime channel_slots."""
        return StationConfig._parse_shows(shows_raw, default_host)

    @staticmethod
    def _parse_shows(shows_raw, default_host: str | None, *, label=plain) -> tuple[ShowSlot, ...]:
        if not isinstance(shows_raw, list):
            raise ValueError("shows must be an array of tables")
        allowed_show_keys = {
            *SHOW_TEXT_LIMITS, "index", "start_hour", "end_hour", "host", "panelists", "review_music_breaks",
            "format", "music_editor", "review_panel_sources",
        }
        shows: list[ShowSlot] = []
        occupied: set[int] = set()
        seen_indices: set[int] = set()
        for idx, entry in enumerate(shows_raw):
            if not isinstance(entry, dict):
                raise ValueError("Each show entry must be a table")
            _strict_keys(entry, allowed_show_keys, f"shows[{idx}]")
            for key in ("start_hour", "end_hour", "title"):
                if key not in entry:
                    raise ValueError(f"Show {idx}: missing {key}")
            sh = _strict_int(entry["start_hour"], "start_hour", minimum=0, maximum=23)
            eh = _strict_int(entry["end_hour"], "end_hour", minimum=1, maximum=24)
            if sh >= eh:
                raise ValueError(f"Show {idx}: start_hour must be < end_hour")
            span = set(range(sh, eh))
            if occupied & span:
                raise ValueError(f"Show {idx}: overlapping hours inside channel")
            occupied |= span
            slot_idx = _strict_int(entry.get("index", idx), "index", minimum=0, maximum=999)
            if slot_idx in seen_indices:
                raise ValueError(f"Show {idx}: duplicate slot index {slot_idx} inside channel")
            seen_indices.add(slot_idx)
            try:
                slot_format = SlotFormat(entry.get("format", SlotFormat.HOSTED.value))
            except ValueError:
                raise ValueError(f"Show {idx}: format must be 'hosted' or 'reading'") from None
            if slot_format is SlotFormat.READING:
                # The channel's default host does not cover a reading programme.
                if entry.get("host") or entry.get("panelists"):
                    raise ValueError(f"Show {idx}: a reading programme takes no host or panelists")
                host = None
            else:
                host = handle(entry["host"]) if entry.get("host") else default_host
            # A programme needs its title. An empty text counts as one left out.
            texts = {key: label(entry[key], most) for key, most in SHOW_TEXT_LIMITS.items()
                     if key == "title" or entry.get(key)}
            raw_panels = entry.get("panelists", [])
            if not isinstance(raw_panels, list):
                raise ValueError(f"Show {idx}: panelists must be a list")
            show_panels = tuple(handle(p) for p in raw_panels)
            review_breaks = entry.get("review_music_breaks", False)
            review_sources = entry.get("review_panel_sources", False)
            if type(review_sources) is not bool:
                raise ValueError(f"Show {idx}: review_panel_sources must be a boolean")
            if type(review_breaks) is not bool:
                raise ValueError(f"Show {idx}: review_music_breaks must be a boolean")
            if slot_format is SlotFormat.READING and review_breaks:
                raise ValueError(f"Show {idx}: a reading programme has no presenter whose music breaks need review")
            shows.append(ShowSlot(
                index=slot_idx,
                start_hour=sh,
                end_hour=eh,
                host=host,
                **texts,
                panelists=show_panels,
                review_music_breaks=review_breaks,
                review_panel_sources=review_sources,
                format=slot_format,
                music_editor=handle(entry["music_editor"]) if "music_editor" in entry else None,
            ))
        shows.sort(key=lambda s: s.start_hour)
        return tuple(shows)

    @staticmethod
    def _validate_cross_channel_hosts(channels: tuple[ChannelConfig, ...]):
        # Reject scheduling the exact same Keeper as simultaneous main host on two channels at the same hour
        hour_host: dict[tuple[int, str], str] = {}
        for ch in channels:
            if not ch.enabled:
                continue
            for hour in range(24):
                slot = next((s for s in ch.shows if s.start_hour <= hour < s.end_hour), None)
                if slot is not None and slot.format is SlotFormat.READING:
                    continue
                active = (slot.host if slot else None) or ch.default_host
                if active:
                    key = (hour, active)
                    if key in hour_host:
                        raise ValueError(
                            f"Host '{active}' is scheduled simultaneously at {hour:02d}:00 "
                            f"on channels '{hour_host[key]}' and '{ch.id}'"
                        )
                    hour_host[key] = ch.id

    def with_dynamic_channels(self, dynamic_rows: list[dict]) -> "StationConfig":
        if not dynamic_rows:
            return self
        static_ids = {ch.id for ch in self.channels if not ch.dynamic}
        by_id = {ch.id: ch for ch in self.channels}
        merged = list(self.channels)
        for row in dynamic_rows:
            cid = slug(row["id"], "channel")
            if cid in static_ids:
                raise ValueError(f"Dynamic channel '{cid}' conflicts with static channel in station.toml")
            ch_name = programme_label(row["name"], 80)
            dhost = handle(row["host"]) if row.get("host") else None
            sh = _strict_int(row.get("start_hour", 0), "start_hour", minimum=0, maximum=23)
            eh = _strict_int(row.get("end_hour", 24), "end_hour", minimum=1, maximum=24)
            if sh >= eh:
                raise ValueError(f"Dynamic channel '{cid}': start_hour must be < end_hour")
            panels = tuple(handle(p) for p in row.get("panelists", []))
            has_show_fields = bool(
                row.get("title") or row.get("concept") or row.get("topic") or row.get("sound")
                or panels or sh != 0 or eh != 24
            )
            show = None
            if has_show_fields:
                show = (ShowSlot(
                    index=0, start_hour=sh, end_hour=eh,
                    title=programme_label(row["title"], 120) if row.get("title") else ch_name,
                    host=dhost,
                    concept=programme_label(row["concept"], 160) if row.get("concept") else "",
                    topic=programme_label(row["topic"], 240) if row.get("topic") else "",
                    sound=programme_label(row["sound"], 120) if row.get("sound") else "",
                    panelists=panels,
                ),)
            ch = ChannelConfig(
                id=cid,
                name=ch_name,
                frequency=programme_label(row.get("frequency") or cid.upper(), 24),
                description=programme_label(row["description"], 180) if row.get("description") else "",
                default_host=dhost if not show else None,
                enabled=bool(row.get("enabled", True)),
                dynamic=True,
                shows=show or (),
            )
            if cid in by_id:
                merged = [ch if c.id == cid else c for c in merged]
            else:
                merged.append(ch)
        new_channels = tuple(merged)
        self._validate_cross_channel_hosts(new_channels)
        updated = replace(self, channels=new_channels, revision="")
        return replace(updated, revision=identity("station-config-v2", updated._revision_fields()))

    def with_channel_slots(
        self,
        slots_by_channel: dict[str, list[dict]],
        *,
        strict_unknown: bool = True,
    ) -> "StationConfig":
        if not slots_by_channel:
            return self
        known_ids = {ch.id for ch in self.channels}
        updated_channels: list[ChannelConfig] = []
        changed = False
        for ch in self.channels:
            raw_slots = slots_by_channel.get(ch.id)
            if raw_slots:
                parsed_shows = self._parse_shows(raw_slots, ch.default_host, label=programme_label)
                updated_channels.append(replace(ch, shows=parsed_shows))
                changed = True
            else:
                updated_channels.append(ch)
        for cid, rows in slots_by_channel.items():
            if cid not in known_ids and rows:
                if strict_unknown:
                    raise ValueError(f"Channel schedule references unknown channel '{cid}'")
                LOG.debug("Ignoring orphaned channel_slots for removed channel '%s'", cid)
        if not changed:
            return self
        new_channels = tuple(updated_channels)
        self._validate_cross_channel_hosts(new_channels)
        updated = replace(self, channels=new_channels, revision="")
        return replace(updated, revision=identity("station-config-v2", updated._revision_fields()))

    def _revision_fields(self):
        # Preserve the existing identity of stations without a day desk,
        # including the dynamic-channel and schedule overlay paths.
        snapshot = asdict(self)
        for channel in snapshot["channels"]:
            if channel["brief_editor"] is None:
                channel.pop("brief_editor")
        for key, default in (
            ("handover_seconds", HANDOVER_SECONDS),
            ("voice_lookahead_seconds", VOICE_LOOKAHEAD_SECONDS),
            ("tts_http_timeout_seconds", TTS_HTTP_TIMEOUT_SECONDS),
            ("dialogue_first_audio_timeout_seconds", DIALOGUE_FIRST_AUDIO_TIMEOUT_SECONDS),
            ("ffmpeg_encode_timeout_seconds", FFMPEG_ENCODE_TIMEOUT_SECONDS),
            ("local_tts_timeout_seconds", LOCAL_TTS_TIMEOUT_SECONDS),
            ("speech_retry_seconds", SPEECH_RETRY_SECONDS),
        ):
            if snapshot[key] == default:
                snapshot.pop(key)
        return snapshot

    @classmethod
    def load(cls, path: Path | None, *, program: str = "masc-addon-worker") -> "StationConfig":
        return cls.read(path, program=program).station

    @classmethod
    def read(cls, path: Path | None, *, program: str) -> "StationFile":
        raw = read_private_file(path or STANDALONE_ROSTER, max_bytes=MAX_CONFIG_BYTES, secret=False)
        station = cls.from_toml(raw, program=program)
        if path is None:
            # Standalone installations historically include the default keys
            # in their revision. A file-backed station uses the native revision.
            base = replace(station, revision="")
            station = replace(base, revision=identity("station-config-v2", base._revision_fields()))
        return StationFile(station, raw)

    @classmethod
    def from_toml(cls, source: bytes, *, program: str = "masc-addon-worker") -> "StationConfig":
        """Read the same station the publisher and the desks validate."""
        if len(source) > MAX_CONFIG_BYTES:
            raise ValueError("station.toml is too large")
        binary = shutil.which(program)
        if not binary:
            raise StationReaderError("Station settings reader unavailable")
        binary = os.path.abspath(binary)
        file = os.stat(binary)
        version = (file.st_dev, file.st_ino, file.st_size, file.st_mtime_ns, file.st_ctime_ns)
        raw = _station_reply(binary, version, source)
        try:
            frame = json.loads(raw.decode("utf-8"), object_pairs_hook=distinct_fields)
        except (ValueError, RecursionError) as exc:
            _station_reply.cache_clear()
            raise ValueError("Malformed station reader response") from exc
        if isinstance(frame, dict) and frame.keys() == {"refused"} and isinstance(frame["refused"], str):
            raise ValueError(frame["refused"])
        try:
            if not isinstance(frame, dict) or frame.keys() != {"revision", "settings"}:
                raise ValueError
            settings = frame["settings"]
            if (not isinstance(settings, dict) or settings["revision"] != ""
                    or frame["revision"] != identity("station-config-v2", settings)):
                raise ValueError
            return cls._from_settings(settings, frame["revision"])
        except (KeyError, TypeError, ValueError, OverflowError, RecursionError) as exc:
            # Only the reader's explicit refusal is about the document.
            # Retry a broken exchange even if no station file changed.
            _station_reply.cache_clear()
            raise ValueError("Invalid or incompatible station settings response") from exc

    @classmethod
    def _from_settings(cls, values: dict, revision: str) -> "StationConfig":
        # Document.to_json carries the canonical station revision input.
        # Rebuild the immutable collections and domain types used on air.
        def sequence(rows):
            if not isinstance(rows, list):
                raise ValueError
            return tuple(rows)

        def show(item):
            return ShowSlot(**{**item, "format": SlotFormat(item["format"]), "panelists": sequence(item["panelists"])})

        def channel(item):
            return ChannelConfig(**{**item, "shows": tuple(map(show, sequence(item["shows"])))})

        if (type(values["allow_open_hosting"]) is not bool
                or not all(isinstance(values.get(name, {}), dict) for name in ("local_voices", "speech"))):
            raise ValueError
        ZoneInfo(values["timezone"])
        values["revision"] = revision
        values["script_delivery"] = Delivery(values["script_delivery"])
        for key in ("hosts", "panelists", "standby_hosts", "newsroom"):
            values[key] = sequence(values[key])
        for key in ("timed_minutes", "unavailable_youtube_embeds", "listener_promos"):
            if key in values:
                values[key] = sequence(values[key])
        if values["listener_counts"] is not None:
            values["listener_counts"] = ListenerLimits(**values["listener_counts"])
        values["channels"] = tuple(map(channel, sequence(values["channels"])))
        if not values["channels"]:
            raise ValueError
        values["recordings"] = tuple(Recording(**{**row, "tracks": sequence(row["tracks"])})
                                     for row in sequence(values["recordings"]))
        local = {name: LocalVoiceEngine(**entry) for name, entry in values.get("local_voices", {}).items()}
        values["local_voices"] = local

        def route(row):
            name = row["model"]
            return VoiceRoute(**{**row, "model": name if name in local else DialogueModel(name)})

        def profile(entry):
            for key in ("models", "backchannel_models"):
                entry[key] = tuple(map(route, sequence(entry[key])))
            return SpeechProfile(**entry)

        values["speech"] = {name: profile(entry) for name, entry in values.get("speech", {}).items()}
        return cls(**values)


class StationReaderError(OSError):
    """A safe process diagnostic with no input, filenames or child stderr."""


@lru_cache(maxsize=1)
def _station_reply(binary: str, version: tuple[int, ...], source: bytes) -> bytes:
    """Reuse only the last immutable result for the same reader and TOML bytes.

    A broken edit can be observed on every clock tick. Cache its refusal until
    the bytes or the executable change. Never cache an execution failure or a
    mutable StationConfig, and never skip the private file check.
    """
    try:
        done = run_fed([binary, "radio-settings", "--read"], source, timeout=READER_TIMEOUT)
    except subprocess.TimeoutExpired as exc:
        raise StationReaderError("Station settings reader timed out") from exc
    except (OSError, subprocess.SubprocessError) as exc:
        raise StationReaderError("Station settings reader unavailable") from exc
    if done.returncode:
        raise StationReaderError(f"Station settings reader exited with status {done.returncode}")
    return done.stdout


def load_spotify_toml(path: Path) -> tuple[str, str]:
    """Load and strictly validate a private chmod 600 spotify.toml file."""
    raw_bytes = read_private_file(path, max_bytes=8192, secret=True)
    try:
        raw = tomllib.loads(raw_bytes.decode("utf-8"))
    except (UnicodeDecodeError, tomllib.TOMLDecodeError):
        raise ValueError("Invalid spotify.toml: expected valid UTF-8 TOML") from None
    if set(raw) != {"spotify"}:
        raise ValueError("spotify.toml must contain only a [spotify] table")
    sp = raw.get("spotify")
    if not isinstance(sp, dict):
        raise ValueError("[spotify] must be a table in spotify.toml")
    if set(sp) != {"client_id", "client_secret"}:
        raise ValueError("[spotify] must contain only client_id and client_secret")
    cid = sp.get("client_id")
    sec = sp.get("client_secret")
    if not isinstance(cid, str) or not isinstance(sec, str):
        raise ValueError("spotify.client_id and spotify.client_secret must be strings")
    if (
        not cid
        or not sec
        or len(cid) > 256
        or len(sec) > 256
        or ":" in cid
        or any(c.isspace() or unicodedata.category(c).startswith("C") for c in cid + sec)
    ):
        raise ValueError("spotify.client_id and spotify.client_secret must be non-empty single tokens")
    return cid, sec


def load_spots(path: Path | None) -> list[Spot]:
    if path is None or not path.exists():
        return []
    raw = json.loads(read_private_file(path, max_bytes=MAX_CONFIG_BYTES, secret=False))
    if not isinstance(raw, list):
        raise ValueError("spots.json must be a JSON array")
    result: list[Spot] = []
    using_default = []
    seen: set[str] = set()
    for row in raw:
        if not isinstance(row, dict):
            continue
        sid = plain(row["id"], 64)
        if sid in seen:
            continue
        seen.add(sid)
        kind, mood = spot_profile(row, origin=f"spots.json id={sid!r}")
        if "kind" not in row:
            using_default.append(sid)
        raw_voice = row.get("voice") if isinstance(row.get("voice"), str) else None
        voice = plain(raw_voice, 40) if raw_voice and raw_voice.strip() else "station"
        result.append(Spot(
            id=sid, title=plain(row["title"], 80), words=spoken(row["words"], 480),
            kind=kind, mood=mood, voice=voice,
        ))
    for sid in using_default:
        LOG.warning("spots.json id=%r omits kind. Using the packaged default %r.", sid, DEFAULT_KIND)
    return result


@dataclass(frozen=True)
class StationFile:
    """Publish the file and its accepted interpretation as one value."""

    station: StationConfig
    document: bytes = field(repr=False)


@dataclass(frozen=True)
class RejectedStation:
    reason: str


class StationView(NamedTuple):
    station: StationConfig
    awaiting_validation: bool


class LiveConfig:
    """Fail-closed hot-reloading wrapper around external operator station files."""

    def __init__(self, data_dir: Path | None, *, dynamic_provider=None, schedule_provider=None,
                 program: str = "masc-addon-worker", monotonic=monotonic_time):
        self.data_dir = Path(data_dir) if data_dir else None
        self._settings_reader = program
        self._monotonic = monotonic
        self._failed_stamp: tuple[int, ...] | None = None
        self._retry_at = 0.0
        self._read_lock = asyncio.Lock()
        self._wake_reader = None
        self._dynamic_provider = dynamic_provider
        self._schedule_provider = schedule_provider
        self._station_mtime = self._stamp(self.station_path)
        self._has_station_file = self._station_mtime is not None
        self._file_error: str | None = None
        self._dynamic_error: str | None = None
        self._validation_error: str | None = None
        self._warned_orphan_channels: set[str] = set()
        if self.data_dir is None or self._has_station_file:
            self._active = StationConfig.read(self.station_path, program=self._settings_reader)
        else:
            # Give the writer the same closed roster as playout, even before
            # the first station file arrives. Never use the open standalone roster.
            self._active = StationConfig.read(UNCONFIGURED_ROSTER, program=self._settings_reader)
            closed = self._active.station
            if closed.allow_open_hosting or any(closed.all_participants()) or closed.standby_hosts or closed.newsroom:
                raise ValueError("An unconfigured station cannot grant presenter access")
            self._file_error = "station.toml missing in configured data directory"
        self._spots: list[Spot] = load_spots(self.spots_path)
        self._spots_mtime = self._stamp(self.spots_path)
        self._invalid_spots_stamp = None

    @property
    def last_error(self) -> str | None:
        return self._file_error or self._dynamic_error or self._validation_error

    @last_error.setter
    def last_error(self, value: str | None) -> None:
        self._file_error = value
        if value is None:
            self._dynamic_error = None
            self._validation_error = None

    @property
    def settings_rejected(self) -> bool:
        """An edit or an applied overlay was rejected. A busy reader cannot revoke a playing song."""
        return self._file_error is not None or self._dynamic_error is not None

    @property
    def station_path(self) -> Path | None:
        return (self.data_dir / "station.toml") if self.data_dir else None

    @property
    def spots_path(self) -> Path | None:
        return (self.data_dir / "spots.json") if self.data_dir else None

    @property
    def voices_path(self) -> Path | None:
        return (self.data_dir / "voices.json") if self.data_dir else None

    @property
    def seed_library_path(self) -> Path | None:
        return (self.data_dir / "library.json") if self.data_dir else None

    @property
    def spotify_path(self) -> Path | None:
        return (self.data_dir / "spotify.toml") if self.data_dir else None

    @staticmethod
    def _stamp(path: Path | None) -> tuple[int, ...] | None:
        if path is None:
            return None
        try:
            st = path.lstat()
            # An atomic replacement may preserve both size and mtime.
            return (st.st_dev, st.st_ino, st.st_ctime_ns, st.st_mtime_ns, st.st_size)
        except OSError:
            return None

    def _apply_dynamic(self, base: StationConfig) -> StationConfig:
        merged = base
        dyn_err: str | None = None
        if self._dynamic_provider is not None:
            try:
                merged = merged.with_dynamic_channels(self._dynamic_provider())
            except ValueError as exc:
                dyn_err = f"dynamic channels ignored: {exc}"
                LOG.warning("Dynamic channel merge skipped: %s", exc)
        if self._schedule_provider is not None:
            try:
                slots = self._schedule_provider()
                if slots:
                    known_ids = {ch.id for ch in merged.channels}
                    orphans = {cid for cid, rows in slots.items() if cid not in known_ids and rows}
                    for cid in sorted(orphans - self._warned_orphan_channels):
                        LOG.warning("Ignoring orphaned channel_slots for removed channel '%s'", cid)
                    self._warned_orphan_channels = orphans
                    merged = merged.with_channel_slots(slots, strict_unknown=False)
                else:
                    self._warned_orphan_channels.clear()
            except ValueError as exc:
                dyn_err = f"channel schedules ignored: {exc}"
                LOG.warning("Channel schedule merge skipped: %s", exc)
        self._dynamic_error = dyn_err
        return merged

    def for_broadcast(self, base: StationConfig) -> StationConfig:
        """Apply the live overlays strictly, without installing the candidate or changing last_error."""
        dynamic = self._dynamic_provider() if self._dynamic_provider is not None else []
        merged = base.with_dynamic_channels(dynamic) if dynamic else base
        slots = self._schedule_provider() if self._schedule_provider is not None else {}
        return merged.with_channel_slots(slots, strict_unknown=False) if slots else merged

    def _pending(self) -> tuple[int, ...] | None:
        stamp = self._stamp(self.station_path)
        if stamp == self._station_mtime:
            return None
        if stamp is None:
            if self._has_station_file:
                self._warn("station.toml missing; retaining last valid configuration")
            return None
        if stamp == self._failed_stamp and self._monotonic() < self._retry_at:
            return None
        return stamp

    def _warn(self, message: str) -> None:
        if self._file_error != message:
            LOG.warning("%s", message)
        self._file_error = message

    def _read_candidate(self) -> StationFile | RejectedStation:
        # No database access here. The on-air reader runs this off the loop.
        try:
            return StationConfig.read(self.station_path, program=self._settings_reader)
        except OSError as exc:
            reason = str(exc) if isinstance(exc, StationReaderError) else (exc.strerror or type(exc).__name__)
            return RejectedStation(reason)
        except (ValueError, KeyError) as exc:
            return RejectedStation(str(exc))

    def _accept(self, stamp: tuple[int, ...], candidate: StationFile | RejectedStation) -> None:
        # A result describes exactly one version of the file. Do not publish
        # it, or defer a newer edit, if replacement won the race.
        if self._stamp(self.station_path) != stamp:
            return
        if isinstance(candidate, RejectedStation):
            self._warn(f"station.toml reload failed: {candidate.reason}")
            self._failed_stamp = stamp
            self._retry_at = self._monotonic() + READER_RETRY
            return
        try:
            self.for_broadcast(candidate.station)
        except sqlite3.Error as exc:
            # The reader succeeded, but a temporary database failure kept
            # us from checking the live lineup. Leave the broadcast running.
            self._validation_error = f"station.toml lineup unavailable: {type(exc).__name__}"
            LOG.warning("%s", self._validation_error)
            self._failed_stamp = stamp
            self._retry_at = self._monotonic() + READER_RETRY
            return
        except (ValueError, KeyError) as exc:
            self._warn(f"station.toml reload failed: {exc}")
            return
        self._active = candidate
        self._has_station_file = True
        self._station_mtime = stamp
        self._failed_stamp = None
        self.last_error = None

    async def refresh(self) -> None:
        """Read a changed file once. Recheck live overlays on their owning loop."""
        async with self._read_lock:
            if (stamp := self._pending()) is not None:
                candidate = await asyncio.to_thread(self._read_candidate)
                self._accept(stamp, candidate)

    @asynccontextmanager
    async def on_air(self):
        """While broadcasting, a settings read never waits for a subprocess."""
        if self._wake_reader is not None:
            raise RuntimeError("Station reader already running")
        loop = asyncio.get_running_loop()
        requested = asyncio.Event()

        async def follow():
            while True:
                await requested.wait()
                requested.clear()
                try:
                    await self.refresh()
                except Exception as exc:
                    # Contain failures at the background task boundary. A
                    # later file observation can request validation again.
                    # Cancellation still exits the task group normally.
                    self._validation_error = f"Station reader unavailable: {type(exc).__name__}"
                    LOG.error("%s", self._validation_error)

        async with asyncio.TaskGroup() as group:
            reader = group.create_task(follow())
            self._wake_reader = lambda: loop.call_soon_threadsafe(requested.set)
            try:
                yield
            finally:
                self._wake_reader = None
                reader.cancel()

    def _view(self) -> StationView:
        pending = False
        if (stamp := self._pending()) is not None:
            if self._wake_reader is None:
                self._accept(stamp, self._read_candidate())
            else:
                pending = True
                self._wake_reader()
        return StationView(self._apply_dynamic(self._active.station), awaiting_validation=pending)

    @property
    def active_document(self) -> bytes:
        """The accepted file alone. The receiver reads live overlays under its write lock."""
        return self._active.document

    @property
    def station(self) -> StationConfig:
        return self._view().station

    @property
    def recording_access(self) -> RecordingAccess:
        """Keep file pins and exclusions while an edit is pending or has failed."""
        view = self._view()
        station = view.station
        withhold = view.awaiting_validation or self.last_error is not None
        pins = {tid: pin for group in station.recordings for tid, pin in group.local_sha256.items()}
        return RecordingAccess(() if withhold else station.recordings, pins,
                               frozenset(station.unavailable_youtube_embeds),
                               None if withhold else station.same_recording_seconds)

    @property
    def spots(self) -> list[Spot]:
        stamp = self._stamp(self.spots_path)
        if stamp != self._spots_mtime and (stamp is None or stamp != self._invalid_spots_stamp):
            try:
                self._spots = load_spots(self.spots_path) if stamp is not None else []
                self._spots_mtime = stamp
                self._invalid_spots_stamp = None
            except SpotFieldError as exc:
                self._invalid_spots_stamp = stamp
                LOG.warning("Keeping the previous spots. %s", exc)
            except (OSError, ValueError, KeyError) as exc:
                LOG.warning("spots.json reload failed: %s", type(exc).__name__)
        return self._spots

    def _read_reload(self):
        stamp = self._stamp(self.station_path)
        if self.data_dir is not None and stamp is None:
            raise ValueError("station.toml is missing")
        loaded = StationConfig.read(self.station_path, program=self._settings_reader)
        return stamp, loaded

    async def reload(self) -> dict:
        """An explicit operator reload may retry immediately."""
        async with self._read_lock:
            stamp, loaded = await asyncio.to_thread(self._read_reload)
            return self._install_reload(stamp, loaded)

    def reload_strict(self) -> dict:
        return self._install_reload(*self._read_reload())

    def _install_reload(self, stamp, loaded: StationFile) -> dict:
        if self._stamp(self.station_path) != stamp:
            raise ValueError("station.toml changed during reload")
        # Validate dynamic channels & schedules strictly BEFORE committing reload so conflicts fail closed
        merged = self.for_broadcast(loaded.station)
        try:
            spots = load_spots(self.spots_path) if (self.spots_path and self.spots_path.exists()) else []
        except (KeyError, json.JSONDecodeError) as exc:
            raise ValueError(f"Invalid spots.json: {exc}") from exc
        self._active = loaded
        self._spots = spots
        self._has_station_file = stamp is not None
        self._station_mtime = stamp
        self._failed_stamp = None
        self._spots_mtime = self._stamp(self.spots_path)
        self._invalid_spots_stamp = None
        self.last_error = None
        return {
            "station_name": merged.name,
            "revision": merged.revision,
            "channels": [ch.id for ch in merged.channels],
            "shows": sum(len(ch.shows) for ch in merged.channels),
            "spots": len(spots),
        }
