"""Typed domain models, validation, projections, and external multi-channel station loader.

MASC is a generic broadcast engine, not a specific radio station. Station names,
multi-channel schedules, host shifts, panelists, voices, and spots live in an
external operator data directory and hot-reload safely (fail-closed) when edited.
"""

from __future__ import annotations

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
import stat
import tomllib
from typing import Literal, TypeGuard
import unicodedata
from urllib.parse import parse_qs, urlsplit
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

from spot_mix import infer_spot_kind, normalize_spot_mood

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
# Defaults of `request_hold_seconds` and `panel_pickup_hold_seconds` in [station].
REQUEST_HOLD_SECONDS = 180
PANEL_PICKUP_HOLD_SECONDS = 30
# The station controller and decider both negotiate local IPC before exchanging work.
# A process greeting has a separate deadline from a question during an audio tick.
STATION_HANDSHAKE_TIMEOUT = 5.0
# Default and longest wait for masc-radio-decide, one clock tick (RFC #60381 §6.2).
DECIDE_TIMEOUT_SECONDS = AIR_TICK_SECONDS
# A daily schedule repeats within 25 hours, the length of the day clocks fall back.
SCHEDULE_REPEAT_HOURS = 25
# Quiet time after which a presenter's programme reads (RFC #59600 §3.2).
READING_AFTER_SILENCE_SECONDS = 300
# Default and largest `same_recording_seconds` in [station]. Apple rounds
# milliseconds and YouTube reports whole seconds, so one master can differ by one.
SAME_RECORDING_SECONDS = 1
SAME_RECORDING_SECONDS_MAX = 10


class TrackSource(StrEnum):
    YOUTUBE = "youtube"
    LOCAL = "local"
    SPOTIFY = "spotify"
    APPLE_MUSIC = "apple_music"
    SOUNDCLOUD = "soundcloud"
    VAULT = "vault"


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
    """Only playout requests new reporting. The shadow observes without reconciling desk state."""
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
    STUDIO_CUE = "radio_studio_cue"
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
    HUMAN_REQUEST = "radio_human_request"
    HUMAN_REPLY = "radio_human_reply"
    EXTERNAL_AGENT_REQUEST = "radio_external_agent_request"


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


def _timed_minutes(value, window: int) -> tuple[int, ...]:
    if not isinstance(value, list):
        raise ValueError("timed_minutes must list minutes of the hour")
    minutes = sorted(_strict_int(minute, "timed_minutes", minimum=0, maximum=59) for minute in value)
    gaps = [(after - before) * 60 for before, after in zip(minutes, minutes[1:] + [minutes[0] + 60])] if minutes else []
    if any(gap <= window for gap in gaps):
        raise ValueError("timed_minutes must leave more than timed_window_seconds between windows")
    return tuple(minutes)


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
    kind: str = "bumper"
    mood: str = "soul"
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


def _recordings(groups: list) -> tuple[Recording, ...]:
    """Only an explicit station declaration can equate catalog recordings."""
    if not isinstance(groups, list):
        raise ValueError("Expected [[recordings]] with a tracks list")
    used = set()
    result = []
    for entry in groups:
        if not isinstance(entry, dict) or "tracks" not in entry or set(entry) - {"tracks", "local_sha256"}:
            raise ValueError("Each recording requires a tracks list")
        ids = entry["tracks"]
        if not isinstance(ids, list) or len(ids) < 2:
            raise ValueError("Provide at least two catalog IDs for the same recording")
        for value in ids:
            if not isinstance(value, str) or not (
                VIDEO_RE.fullmatch(value) or SPOTIFY_URI_RE.fullmatch(value)
                or (value.startswith("apple:") and APPLE_SONG_RE.fullmatch(value[6:]))
                or re.fullmatch(r"(?:local|vault):[0-9a-f]{64}|sc:[0-9a-f]{32}", value)
            ):
                raise ValueError("Use a canonical track ID from the station catalog")
            if value in used:
                raise ValueError("A track ID can appear only once in [[recordings]]")
            used.add(value)
        pins = entry.get("local_sha256", {})
        local = {value for value in ids if value.startswith("local:")}
        if not isinstance(pins, dict) or set(pins) != local:
            raise ValueError("Provide a local_sha256 table pinning each local recording to its file contents")
        result.append(Recording(tuple(ids), {k: token(v) for k, v in pins.items()}))
    return tuple(result)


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
class StudioPort:
    """A private work description. Only Patchbay knows the person receiving it."""
    binding: str
    label: str
    direction: str | None

    @classmethod
    def parse_all(cls, table: dict) -> dict[str, "StudioPort"]:
        if not isinstance(table, dict):
            raise ValueError("[studio] must contain named role tables")
        result = {}
        bindings = set()
        for role, entry in table.items():
            binding = binding_id("studio", slug(role, "studio role"))
            if binding in bindings:
                raise ValueError(f"Duplicate studio output: {binding}")
            if not isinstance(entry, dict) or "label" not in entry:
                raise ValueError(f"studio.{role} needs a label")
            _strict_keys(entry, {"label", "direction"}, f"studio.{role}")
            result[role] = cls(binding, plain(entry["label"], 80),
                               spoken(entry["direction"], 480) if "direction" in entry else None)
            bindings.add(binding)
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
    studio: dict[str, StudioPort] = field(default_factory=dict)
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

    def default_channel_for(self, actor: str | None, now: float) -> ChannelConfig:
        if actor is not None:
            tz = self.tz()
            for ch in self.channels:
                if ch.enabled and ch.active_host(now, tz) == actor:
                    return ch
        return self.channels[0]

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
    def _parse_shows(shows_raw, default_host: str | None) -> tuple[ShowSlot, ...]:
        if not isinstance(shows_raw, list):
            raise ValueError("shows must be an array of tables")
        allowed_show_keys = {
            "index", "start_hour", "end_hour", "title", "host", "credit",
            "concept", "topic", "audience", "aim", "direction", "sound", "lens", "panelists", "review_music_breaks",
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
            credit = plain(entry["credit"], 40) if entry.get("credit") else None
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
                title=plain(entry["title"], 120),
                host=host,
                credit=credit,
                concept=plain(entry["concept"], 160) if entry.get("concept") else "",
                topic=plain(entry["topic"], 240) if entry.get("topic") else "",
                audience=plain(entry["audience"], 160) if entry.get("audience") else "",
                aim=plain(entry["aim"], 240) if entry.get("aim") else "",
                direction=plain(entry["direction"], 400) if entry.get("direction") else "",
                sound=plain(entry["sound"], 120) if entry.get("sound") else "",
                lens=plain(entry["lens"], 160) if entry.get("lens") else "",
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
            ch_name = plain(row["name"], 80)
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
                    title=plain(row["title"], 120) if row.get("title") else ch_name,
                    host=dhost,
                    concept=plain(row["concept"], 160) if row.get("concept") else "",
                    topic=plain(row["topic"], 240) if row.get("topic") else "",
                    sound=plain(row["sound"], 120) if row.get("sound") else "",
                    panelists=panels,
                ),)
            ch = ChannelConfig(
                id=cid,
                name=ch_name,
                frequency=plain(row.get("frequency") or cid.upper(), 24),
                description=plain(row["description"], 180) if row.get("description") else "",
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
                parsed_shows = self._parse_shows(raw_slots, ch.default_host)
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
    def load(cls, path: Path | None) -> "StationConfig":
        if path is None:
            base = cls(allow_open_hosting=True)
            return replace(base, revision=identity("station-config-v2", base._revision_fields()))
        try:
            raw_bytes = read_private_file(path, max_bytes=MAX_CONFIG_BYTES, secret=False)
            raw = tomllib.loads(raw_bytes.decode("utf-8"))
        except UnicodeDecodeError as exc:
            raise ValueError(f"station.toml is not valid UTF-8: {exc}") from exc
        try:
            return cls._parse_station_doc(raw)
        except (KeyError, ZoneInfoNotFoundError) as exc:
            raise ValueError(f"Invalid station.toml: {exc}") from exc

    @classmethod
    def _parse_station_doc(cls, raw: dict) -> "StationConfig":
        _strict_keys(raw, {"station", "participants", "channels", "shows", "recordings", "local_voices", "studio"}, "station.toml")

        st = raw.get("station", {})
        if not isinstance(st, dict):
            raise ValueError("[station] must be a table")
        _strict_keys(st, {
            "name", "motto", "timezone", "outlet", "language", "country", "device_name",
            "pre_break_seconds", "max_pre_break_seconds", "break_reminder_seconds",
            "standby_failover_seconds", "standby_offer_timeout_seconds",
            "idle_spot_delay_seconds", "notice_repeat_seconds", "timed_minutes", "timed_window_seconds",
            "timed_rest_seconds", "decide_timeout_seconds", "request_hold_seconds",
            "reading_after_silence_seconds",
            "handover_seconds", "voice_lookahead_seconds",
            "tts_http_timeout_seconds", "dialogue_first_audio_timeout_seconds",
            "ffmpeg_encode_timeout_seconds", "local_tts_timeout_seconds", "speech_retry_seconds",
            "panel_ask_timeout_seconds", "panel_buffer_seconds", "panel_idle_seconds", "panel_start_seconds",
            "panel_followup_seconds", "panel_review_seconds", "buffer_panel_after_song",
            "panel_pickup_hold_seconds", "review_repeated_questions", "recover_unread_reviews",
            "explicit_panel_turns", "review_prepared_replies", "require_station_music_choice",
            "max_consecutive_spots", "auto_dj_enabled", "one_song_ahead", "trust_cf_headers",
            "allow_open_hosting", "default_host", "script_delivery", "station_music", "one_play_per_day",
            "repeat_break_music", "prefer_auto_sources", "unavailable_youtube_embeds", "song_cooldown_hours",
            "fallback_excerpt_cooldown_hours", "listener_promos", "listener_promos_for_originals",
            "listener_report_seconds", "listener_tab_limit", "same_recording_seconds",
        }, "[station]")

        name = plain(st.get("name", "MASC Radio"), 80)
        motto = plain(st["motto"], 180) if st.get("motto") else ""
        tz_name = plain(st.get("timezone", "UTC"), 64)
        ZoneInfo(tz_name)
        outlet = https_url(st["outlet"], allow_empty=True) if "outlet" in st else ""
        language = plain(st.get("language", "ko"), 12)
        country = plain(st.get("country", "US"), 8).upper()
        if not (len(country) == 2 and country.isascii() and country.isalpha()):
            raise ValueError("station.country must be a 2-letter ISO country code (e.g. US, KR, JP)")
        device_name = plain(st.get("device_name", name), 64)
        pre_break = _strict_int(st.get("pre_break_seconds", 180), "pre_break_seconds", minimum=15, maximum=600)
        default_max_pre = max(pre_break, 240)
        max_pre_break = _strict_int(
            st.get("max_pre_break_seconds", default_max_pre),
            "max_pre_break_seconds",
            minimum=pre_break,
            maximum=600,
        )
        break_reminder = _strict_int(
            st.get("break_reminder_seconds", 75),
            "break_reminder_seconds",
            minimum=0,
            maximum=300,
        )
        standby_failover = _strict_int(
            st.get("standby_failover_seconds", 90),
            "standby_failover_seconds",
            minimum=0,
            maximum=600,
        )
        standby_timeout = _strict_int(
            st.get("standby_offer_timeout_seconds", 120),
            "standby_offer_timeout_seconds",
            minimum=30,
            maximum=600,
        )
        idle_delay = _strict_int(st.get("idle_spot_delay_seconds", 12), "idle_spot_delay_seconds", minimum=2, maximum=120)
        panel_buffer = _strict_int(
            st.get("panel_buffer_seconds", 0), "panel_buffer_seconds", minimum=0, maximum=900,
        )
        panel_idle = _strict_int(
            st.get("panel_idle_seconds", 0), "panel_idle_seconds", minimum=0, maximum=900,
        )
        panel_start = _strict_int(
            st.get("panel_start_seconds", 0), "panel_start_seconds", minimum=0, maximum=900,
        )
        if panel_start and not panel_buffer:
            raise ValueError("panel_start_seconds requires panel_buffer_seconds")
        panel_followup = _strict_int(
            st.get("panel_followup_seconds", 0), "panel_followup_seconds", minimum=0, maximum=900,
        )
        panel_review = _strict_int(
            st.get("panel_review_seconds", 0), "panel_review_seconds", minimum=0, maximum=900,
        )
        notice_repeat = _strict_int(st.get("notice_repeat_seconds", 0), "notice_repeat_seconds",
                                    minimum=0, maximum=3600)
        timed_window = _strict_int(st.get("timed_window_seconds", TIMED_WINDOW_SECONDS), "timed_window_seconds",
                                   minimum=60, maximum=1800)
        timed_rest = _strict_int(st.get("timed_rest_seconds", TIMED_REST_SECONDS), "timed_rest_seconds",
                                 minimum=0, maximum=86400)
        timed_minutes = _timed_minutes(st.get("timed_minutes", []), timed_window)
        decide_timeout = st.get("decide_timeout_seconds", DECIDE_TIMEOUT_SECONDS)
        if type(decide_timeout) not in (int, float) or not 0 < decide_timeout <= DECIDE_TIMEOUT_SECONDS:
            raise ValueError(f"decide_timeout_seconds must be a number above 0 and at most {DECIDE_TIMEOUT_SECONDS}")
        request_hold = _strict_int(
            st.get("request_hold_seconds", REQUEST_HOLD_SECONDS), "request_hold_seconds", minimum=1, maximum=3600,
        )
        reading_after_silence = _strict_int(st.get("reading_after_silence_seconds", READING_AFTER_SILENCE_SECONDS),
                                            "reading_after_silence_seconds", minimum=60, maximum=3600)
        handover = _strict_int(
            st.get("handover_seconds", HANDOVER_SECONDS), "handover_seconds", minimum=30, maximum=900,
        )
        voice_lookahead = _strict_int(
            st.get("voice_lookahead_seconds", VOICE_LOOKAHEAD_SECONDS), "voice_lookahead_seconds",
            minimum=5, maximum=120,
        )
        tts_http_timeout = _strict_int(
            st.get("tts_http_timeout_seconds", TTS_HTTP_TIMEOUT_SECONDS), "tts_http_timeout_seconds",
            minimum=5, maximum=120,
        )
        dialogue_first_audio_timeout = _strict_int(
            st.get("dialogue_first_audio_timeout_seconds", DIALOGUE_FIRST_AUDIO_TIMEOUT_SECONDS),
            "dialogue_first_audio_timeout_seconds", minimum=1, maximum=60,
        )
        ffmpeg_encode_timeout = _strict_int(
            st.get("ffmpeg_encode_timeout_seconds", FFMPEG_ENCODE_TIMEOUT_SECONDS),
            "ffmpeg_encode_timeout_seconds", minimum=5, maximum=120,
        )
        local_tts_timeout = _strict_int(
            st.get("local_tts_timeout_seconds", LOCAL_TTS_TIMEOUT_SECONDS),
            "local_tts_timeout_seconds", minimum=5, maximum=900,
        )
        speech_retry = _strict_int(
            st.get("speech_retry_seconds", SPEECH_RETRY_SECONDS), "speech_retry_seconds", minimum=5, maximum=600,
        )
        panel_timeout = _strict_int(
            st.get("panel_ask_timeout_seconds", 120), "panel_ask_timeout_seconds", minimum=30, maximum=900,
        )
        pickup_hold = _strict_int(
            st.get("panel_pickup_hold_seconds", PANEL_PICKUP_HOLD_SECONDS), "panel_pickup_hold_seconds",
            minimum=1, maximum=3600,
        )
        max_spots = _strict_int(st.get("max_consecutive_spots", 3), "max_consecutive_spots", minimum=0, maximum=20)
        auto_dj = st.get("auto_dj_enabled", True)
        if type(auto_dj) is not bool:
            raise ValueError("auto_dj_enabled must be a boolean")
        one_song_ahead = st.get("one_song_ahead", False)
        if type(one_song_ahead) is not bool:
            raise ValueError("one_song_ahead must be a boolean")
        trust_cf = st.get("trust_cf_headers", False)
        if type(trust_cf) is not bool:
            raise ValueError("trust_cf_headers must be a boolean")
        allow_open = st.get("allow_open_hosting", False)
        if type(allow_open) is not bool:
            raise ValueError("allow_open_hosting must be a boolean")
        script_delivery = Delivery(st.get("script_delivery", Delivery.AD_LIB.value))
        review_repeats = st.get("review_repeated_questions", False)
        recover_reviews = st.get("recover_unread_reviews", False)
        if type(recover_reviews) is not bool:
            raise ValueError("recover_unread_reviews must be a boolean")
        if type(review_repeats) is not bool:
            raise ValueError("review_repeated_questions must be a boolean")
        explicit_panel_turns = st.get("explicit_panel_turns", False)
        if type(explicit_panel_turns) is not bool:
            raise ValueError("explicit_panel_turns must be a boolean")
        review_replies = st.get("review_prepared_replies", False)
        if type(review_replies) is not bool:
            raise ValueError("review_prepared_replies must be a boolean")
        buffer_returns = st.get("buffer_panel_after_song", False)
        if type(buffer_returns) is not bool:
            raise ValueError("buffer_panel_after_song must be a boolean")
        station_music = st.get("station_music", True)
        if type(station_music) is not bool and station_music != "on_failure":
            raise ValueError('station_music must be a boolean or "on_failure"')
        promos = st.get("listener_promos", [])
        if not isinstance(promos, list) or not all(
            isinstance(digest, str) and re.fullmatch(r"[0-9a-f]{64}", digest) for digest in promos
        ):
            raise ValueError("listener_promos must list station promo SHA-256 digests")
        promos_for_originals = st.get("listener_promos_for_originals", False)
        if type(promos_for_originals) is not bool:
            raise ValueError("listener_promos_for_originals must be a boolean")
        require_choice = st.get("require_station_music_choice", False)
        if type(require_choice) is not bool:
            raise ValueError("require_station_music_choice must be a boolean")
        prefer_auto_sources = st.get("prefer_auto_sources", False)
        if type(prefer_auto_sources) is not bool:
            raise ValueError("prefer_auto_sources must be a boolean")
        one_play_per_day = st.get("one_play_per_day", False)
        if type(one_play_per_day) is not bool:
            raise ValueError("one_play_per_day must be a boolean")
        cooldown = _strict_int(st.get("song_cooldown_hours", 0), "song_cooldown_hours",
                               minimum=0, maximum=2**63 - 1)
        same_recording_seconds = _strict_int(st.get("same_recording_seconds", SAME_RECORDING_SECONDS),
                                             "same_recording_seconds", minimum=0, maximum=SAME_RECORDING_SECONDS_MAX)
        excerpt_hours = None
        if "fallback_excerpt_cooldown_hours" in st:
            excerpt_hours = _strict_int(st["fallback_excerpt_cooldown_hours"], "fallback_excerpt_cooldown_hours",
                                        minimum=0, maximum=2**63 - 1)
        listener_counts = None
        if "listener_report_seconds" in st or "listener_tab_limit" in st:
            if not ("listener_report_seconds" in st and "listener_tab_limit" in st):
                raise ValueError("listener_report_seconds and listener_tab_limit go together")
            # Ten minutes still takes a closed tab out of the live count within half an hour.
            listener_counts = ListenerLimits(
                period=_strict_int(st["listener_report_seconds"], "listener_report_seconds",
                                   minimum=LISTENER_REPORT_SECONDS_MIN, maximum=600),
                tabs=_strict_int(st["listener_tab_limit"], "listener_tab_limit", minimum=1, maximum=10000),
            )
        repeat_break_music = st.get("repeat_break_music", True)
        if type(repeat_break_music) is not bool:
            raise ValueError("repeat_break_music must be a boolean")
        unavailable = st.get("unavailable_youtube_embeds", [])
        if not isinstance(unavailable, list) or not all(
            isinstance(video, str) and VIDEO_RE.fullmatch(video) for video in unavailable
        ):
            raise ValueError("unavailable_youtube_embeds must be a list of YouTube video IDs")
        recordings = _recordings(raw.get("recordings", []))
        default_host = handle(st["default_host"]) if st.get("default_host") else None

        part = raw.get("participants", {})
        if not isinstance(part, dict):
            raise ValueError("[participants] must be a table")
        _strict_keys(part, {"hosts", "panelists", "standby_hosts", "newsroom", "credits", "speech",
                            "calendar_editor", "news_editor"}, "[participants]")
        raw_hosts = part.get("hosts", [])
        raw_panels = part.get("panelists", [])
        raw_standby = part.get("standby_hosts", [])
        raw_newsroom = part.get("newsroom", [])
        if (not isinstance(raw_hosts, list) or not isinstance(raw_panels, list)
                or not isinstance(raw_standby, list) or not isinstance(raw_newsroom, list)):
            raise ValueError("participants.hosts, panelists, standby_hosts, and newsroom must be lists")
        hosts = tuple(handle(h) for h in raw_hosts)
        panelists = tuple(handle(p) for p in raw_panels)
        standby_hosts = tuple(handle(s) for s in raw_standby)
        newsroom = tuple(handle(n) for n in raw_newsroom)

        def editor(role: str) -> str | None:
            if role not in part:
                return None
            name = handle(part[role])
            if name not in newsroom:
                raise ValueError(f"participants.{role} must be a member of participants.newsroom")
            return name

        credits_raw = part.get("credits", {})
        if not isinstance(credits_raw, dict):
            raise ValueError("[participants.credits] must be a table")
        credits = {handle(k): plain(v, 40) for k, v in credits_raw.items()}
        speech_raw = part.get("speech", {})
        if not isinstance(speech_raw, dict):
            raise ValueError("[participants.speech] must be a table")
        engines = raw.get("local_voices", {})
        if not isinstance(engines, dict):
            raise ValueError("[local_voices] must contain local model tables")
        local_voices = {k: LocalVoiceEngine.parse(k, v) for k, v in engines.items()}
        speech = {handle(k): SpeechProfile.parse(v, local_voices) for k, v in speech_raw.items()}

        if "channels" in raw and "shows" in raw:
            raise ValueError("Use either [[channels]] or top-level [[shows]], not both")

        channels: list[ChannelConfig] = []
        if "channels" in raw:
            ch_list = raw["channels"]
            if not isinstance(ch_list, list) or not ch_list:
                raise ValueError("[[channels]] must be a non-empty array")
            seen_ids: set[str] = set()
            allowed_ch_keys = {"id", "name", "frequency", "description", "default_host", "enabled", "shows",
                               "brief_editor"}
            for i, entry in enumerate(ch_list):
                if not isinstance(entry, dict):
                    raise ValueError(f"channels[{i}] must be a table")
                _strict_keys(entry, allowed_ch_keys, f"channels[{i}]")
                cid = slug(entry["id"], f"channels[{i}].id")
                if cid in seen_ids:
                    raise ValueError(f"Duplicate channel id: {cid}")
                seen_ids.add(cid)
                ch_default_host = handle(entry["default_host"]) if entry.get("default_host") else None
                enabled = entry.get("enabled", True)
                if type(enabled) is not bool:
                    raise ValueError(f"channels[{i}].enabled must be a boolean")
                shows = cls._parse_shows(entry.get("shows", []), ch_default_host)
                brief_editor = handle(entry["brief_editor"]) if "brief_editor" in entry else None
                if brief_editor and brief_editor not in newsroom:
                    raise ValueError(f"channels[{i}].brief_editor must be a member of participants.newsroom")
                channels.append(ChannelConfig(
                    id=cid,
                    name=plain(entry["name"], 80),
                    frequency=plain(entry["frequency"], 24) if entry.get("frequency") else f"CH {i + 1}",
                    description=plain(entry["description"], 180) if entry.get("description") else "",
                    default_host=ch_default_host,
                    enabled=enabled,
                    shows=shows,
                    brief_editor=brief_editor,
                ))
        else:
            shows = cls._parse_shows(raw.get("shows", []), default_host)
            channels.append(ChannelConfig(
                id="main", name=name, frequency="CH 1", default_host=default_host, shows=shows,
            ))

        ch_tuple = tuple(channels)
        cls._validate_cross_channel_hosts(ch_tuple)
        if any(s.music_editor and s.music_editor not in newsroom for ch in ch_tuple for s in ch.shows):
            raise ValueError("Each music_editor must be a member of participants.newsroom")
        cfg = cls(
            name=name, motto=motto, timezone=tz_name, outlet=outlet,
            language=language, country=country, device_name=device_name, script_delivery=script_delivery,
            review_repeated_questions=review_repeats,
            recover_unread_reviews=recover_reviews,
            explicit_panel_turns=explicit_panel_turns, review_prepared_replies=review_replies,
            require_station_music_choice=require_choice,
            station_music=station_music, prefer_auto_sources=prefer_auto_sources, one_play_per_day=one_play_per_day,
            listener_counts=listener_counts,
            song_cooldown_hours=cooldown, fallback_excerpt_cooldown_hours=excerpt_hours,
            repeat_break_music=repeat_break_music, recordings=recordings,
            same_recording_seconds=same_recording_seconds,
            unavailable_youtube_embeds=tuple(sorted(set(unavailable))),
            listener_promos=tuple(sorted(set(promos))),
            listener_promos_for_originals=promos_for_originals,
            pre_break_seconds=pre_break, max_pre_break_seconds=max_pre_break,
            break_reminder_seconds=break_reminder, standby_failover_seconds=standby_failover,
            standby_offer_timeout_seconds=standby_timeout, idle_spot_delay_seconds=idle_delay,
            panel_ask_timeout_seconds=panel_timeout, panel_buffer_seconds=panel_buffer,
            buffer_panel_after_song=buffer_returns,
            panel_start_seconds=panel_start,
            panel_idle_seconds=panel_idle, panel_followup_seconds=panel_followup, panel_review_seconds=panel_review,
            panel_pickup_hold_seconds=pickup_hold,
            notice_repeat_seconds=notice_repeat, timed_minutes=timed_minutes,
            timed_window_seconds=timed_window, timed_rest_seconds=timed_rest,
            decide_timeout_seconds=float(decide_timeout), request_hold_seconds=request_hold,
            reading_after_silence_seconds=reading_after_silence,
            handover_seconds=handover,
            voice_lookahead_seconds=voice_lookahead,
            tts_http_timeout_seconds=tts_http_timeout,
            dialogue_first_audio_timeout_seconds=dialogue_first_audio_timeout,
            ffmpeg_encode_timeout_seconds=ffmpeg_encode_timeout,
            local_tts_timeout_seconds=local_tts_timeout,
            speech_retry_seconds=speech_retry,
            max_consecutive_spots=max_spots, auto_dj_enabled=auto_dj, one_song_ahead=one_song_ahead,
            trust_cf_headers=trust_cf,
            allow_open_hosting=allow_open, default_host=default_host,
            studio=StudioPort.parse_all(raw.get("studio", {})),
            credits=credits, speech=speech, local_voices=local_voices, hosts=hosts, panelists=panelists,
            standby_hosts=standby_hosts, newsroom=newsroom, channels=ch_tuple,
            calendar_editor=editor("calendar_editor"), news_editor=editor("news_editor"),
        )
        snapshot = cfg._revision_fields()
        for channel in snapshot["channels"]:
            for slot in channel["shows"]:
                if slot["music_editor"] is None:
                    slot.pop("music_editor")
        if not buffer_returns:
            snapshot.pop("buffer_panel_after_song")
        if not panel_start:
            snapshot.pop("panel_start_seconds")
        if not promos:
            snapshot.pop("listener_promos")
        if not promos_for_originals:
            snapshot.pop("listener_promos_for_originals")
        if not require_choice:
            snapshot.pop("require_station_music_choice")
        if not cooldown:
            snapshot.pop("song_cooldown_hours")
        if same_recording_seconds == SAME_RECORDING_SECONDS:
            snapshot.pop("same_recording_seconds")
        if pickup_hold == PANEL_PICKUP_HOLD_SECONDS:
            snapshot.pop("panel_pickup_hold_seconds")
        if not timed_minutes:
            snapshot.pop("timed_minutes")
        if timed_window == TIMED_WINDOW_SECONDS:
            snapshot.pop("timed_window_seconds")
        if timed_rest == TIMED_REST_SECONDS:
            snapshot.pop("timed_rest_seconds")
        if decide_timeout == DECIDE_TIMEOUT_SECONDS:
            snapshot.pop("decide_timeout_seconds")
        if excerpt_hours is None:
            snapshot.pop("fallback_excerpt_cooldown_hours")
        if not cfg.studio:
            snapshot.pop("studio")
        if not unavailable:
            snapshot.pop("unavailable_youtube_embeds")
        if not local_voices:
            snapshot.pop("local_voices")
        if not speech:
            snapshot.pop("speech")
        return replace(cfg, revision=identity("station-config-v2", snapshot))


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
    seen: set[str] = set()
    for row in raw:
        if not isinstance(row, dict):
            continue
        sid = plain(row["id"], 64)
        if sid in seen:
            continue
        seen.add(sid)
        raw_kind = row.get("kind") if isinstance(row.get("kind"), str) else None
        kind = infer_spot_kind(sid, raw_kind)
        raw_mood = row.get("mood") if isinstance(row.get("mood"), str) else None
        mood = normalize_spot_mood(raw_mood, kind)
        raw_voice = row.get("voice") if isinstance(row.get("voice"), str) else None
        voice = plain(raw_voice, 40) if raw_voice and raw_voice.strip() else "station"
        result.append(Spot(
            id=sid, title=plain(row["title"], 80), words=spoken(row["words"], 480),
            kind=kind, mood=mood, voice=voice,
        ))
    return result


class LiveConfig:
    """Fail-closed hot-reloading wrapper around external operator station files."""

    def __init__(self, data_dir: Path | None, *, dynamic_provider=None, schedule_provider=None):
        self.data_dir = Path(data_dir) if data_dir else None
        self._dynamic_provider = dynamic_provider
        self._schedule_provider = schedule_provider
        self._station_mtime: tuple[int, ...] | None = None
        self._spots_mtime: tuple[int, ...] | None = None
        self._has_station_file = bool(self.station_path and self.station_path.exists())
        self._file_error: str | None = None
        self._dynamic_error: str | None = None
        self._warned_orphan_channels: set[str] = set()
        if self.data_dir is None:
            self._station: StationConfig = StationConfig.load(None)
        elif self._has_station_file:
            self._station = StationConfig.load(self.station_path)
        else:
            # Fail-closed when an operator data-dir was explicitly configured without station.toml
            base = StationConfig(allow_open_hosting=False)
            self._station = replace(base, revision=identity("station-config-v2", base._revision_fields()))
            self._file_error = "station.toml missing in configured data directory"
        self._spots: list[Spot] = load_spots(self.spots_path)
        self._record_mtimes()

    @property
    def last_error(self) -> str | None:
        return self._file_error or self._dynamic_error

    @last_error.setter
    def last_error(self, value: str | None) -> None:
        self._file_error = value
        if value is None:
            self._dynamic_error = None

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

    def _record_mtimes(self):
        self._station_mtime = self._stamp(self.station_path)
        self._spots_mtime = self._stamp(self.spots_path)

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

    @property
    def station(self) -> StationConfig:
        stamp = self._stamp(self.station_path)
        if stamp != self._station_mtime:
            if stamp is None and self._has_station_file:
                # Fail-closed: never fall back to open hosting if station.toml disappears
                msg = "station.toml missing; retaining last valid configuration"
                if self._file_error != msg:
                    LOG.warning(msg)
                self._file_error = msg
            elif stamp is not None:
                try:
                    loaded = StationConfig.load(self.station_path)
                    dyn_rows = self._dynamic_provider() if self._dynamic_provider is not None else []
                    merged = loaded.with_dynamic_channels(dyn_rows) if dyn_rows else loaded
                    sched_map = self._schedule_provider() if self._schedule_provider is not None else {}
                    if sched_map:
                        merged = merged.with_channel_slots(sched_map, strict_unknown=False)
                    self._station = loaded
                    self._has_station_file = True
                    self._station_mtime = stamp
                    self._file_error = None
                    self._dynamic_error = None
                    return merged
                except OSError as exc:
                    msg = f"station.toml reload failed: {exc.strerror or type(exc).__name__}"
                    if self._file_error != msg:
                        LOG.warning(msg)
                    self._file_error = msg
                except (ValueError, KeyError) as exc:
                    msg = f"station.toml reload failed: {exc}"
                    if self._file_error != msg:
                        LOG.warning(msg)
                    self._file_error = msg
        return self._apply_dynamic(self._station)

    @property
    def recording_access(self) -> RecordingAccess:
        """A failed reload keeps file pins and exclusions while withdrawing alternatives."""
        station = self.station
        pins = {tid: pin for group in station.recordings for tid, pin in group.local_sha256.items()}
        return RecordingAccess(() if self.last_error else station.recordings, pins,
                               frozenset(station.unavailable_youtube_embeds),
                               None if self.last_error else station.same_recording_seconds)

    @property
    def spots(self) -> list[Spot]:
        stamp = self._stamp(self.spots_path)
        if stamp != self._spots_mtime:
            try:
                self._spots = load_spots(self.spots_path) if stamp is not None else []
                self._spots_mtime = stamp
            except (OSError, ValueError, KeyError) as exc:
                LOG.warning("spots.json reload failed: %s", type(exc).__name__)
        return self._spots

    def reload_strict(self) -> dict:
        if self.data_dir is not None and (self.station_path is None or not self.station_path.exists()):
            raise ValueError("station.toml is missing")
        loaded = StationConfig.load(self.station_path if self.data_dir is not None else None)
        # Validate dynamic channels & schedules strictly BEFORE committing reload so conflicts fail closed
        dyn_rows = self._dynamic_provider() if self._dynamic_provider is not None else []
        merged = loaded.with_dynamic_channels(dyn_rows) if dyn_rows else loaded
        sched_map = self._schedule_provider() if self._schedule_provider is not None else {}
        if sched_map:
            merged = merged.with_channel_slots(sched_map, strict_unknown=False)
        try:
            spots = load_spots(self.spots_path) if (self.spots_path and self.spots_path.exists()) else []
        except (KeyError, json.JSONDecodeError) as exc:
            raise ValueError(f"Invalid spots.json: {exc}") from exc
        self._station = loaded
        self._spots = spots
        self._has_station_file = bool(self.station_path and self.station_path.exists())
        self._record_mtimes()
        self.last_error = None
        return {
            "station_name": merged.name,
            "revision": merged.revision,
            "channels": [ch.id for ch in merged.channels],
            "shows": sum(len(ch.shows) for ch in merged.channels),
            "spots": len(spots),
        }
