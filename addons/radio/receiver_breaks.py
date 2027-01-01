"""The public receiver's short station breaks. No Lane state or voice archive."""
from __future__ import annotations

from collections import OrderedDict
from dataclasses import dataclass, field
import hashlib
import json
import logging
import math
import os
from pathlib import Path
import stat
import tempfile
import threading
from zoneinfo import ZoneInfo

from models import MAX_CONFIG_BYTES, identity, read_private_file
from station_breaks import MAX_MP3_BYTES, StationClip, load_breaks_document

LOG = logging.getLogger("radio.receiver")
RESERVE_CACHE_MAX = 16
# A receiver can take over while the producer is restarting. Carry just the
# current public clock across exec, never a library, song or future programme.
HANDOVER_SECONDS = 120
HANDOVER_BYTES = 16384
VOLATILE_CHANNEL_FIELDS = frozenset({
    "playing_id", "playing_kind", "playing_title", "state",
    "show_title", "show_hours", "next_show", "credit",
})


def _private_stamp(path: Path, *, max_bytes: int) -> tuple[int, ...] | None:
    try:
        dir_fd = os.open(path.parent, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    except OSError:
        return None
    try:
        pinfo = os.fstat(dir_fd)
        if pinfo.st_uid != os.geteuid() or pinfo.st_mode & 0o022:
            return None
        info = os.lstat(path.name, dir_fd=dir_fd)
    except OSError:
        return None
    finally:
        os.close(dir_fd)
    if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.geteuid()
            or info.st_mode & 0o022 or info.st_size > max_bytes):
        return None
    return (
        pinfo.st_dev, pinfo.st_ino, pinfo.st_mode, pinfo.st_uid,
        info.st_dev, info.st_ino, info.st_mtime_ns, info.st_ctime_ns,
        info.st_size, info.st_mode, info.st_uid, info.st_nlink,
    )


def _air_content(data):
    # Only compare public content. The listener's elapsed time and reaction
    # counters can change even between simultaneous requests for the same cue.
    def cue(value):
        fields = {k: v for k, v in (value or {}).items() if k not in ("elapsed", "remaining")}
        # A cue check can include the same active recording inline. Keep its
        # URL, timing and caption in the comparison so withdrawal still wins.
        part = fields.get("backchannel")
        if isinstance(part, dict) and part.get("audio_url") and "audio_base64" in part:
            fields["backchannel"] = {k: v for k, v in part.items() if k != "audio_base64"}
        return fields

    return identity({k: v for k, v in data.items() if k not in ("now", "playing", "stage", "reactions")},
                    cue(data.get("playing")), cue(data.get("stage")))


@dataclass(frozen=True)
class Reserve:
    """A verified set of master references. The original approvals still govern each read."""
    home: Path
    approval: bytes
    clips: tuple[StationClip, ...]
    approval_stamp: tuple[int, ...] | None = field(default=None, compare=False, repr=False)
    _cache: OrderedDict[str, tuple[tuple[int, ...], tuple[int, ...], bytes]] = field(
        default_factory=OrderedDict, compare=False, repr=False,
    )
    _lock: threading.Lock = field(default_factory=threading.Lock, compare=False, repr=False)

    @classmethod
    def load(cls, home: Path, *, ffmpeg: str | None = None) -> Reserve:
        approval_path = home / "station-breaks.json"
        approval_stamp = _private_stamp(approval_path, max_bytes=MAX_CONFIG_BYTES)
        approval = read_private_file(approval_path)
        # Use the producer's parser and audio measurements without touching its playback cache.
        # The receiver plays no timed spot. The worker checks their minutes against timed_minutes.
        with tempfile.TemporaryDirectory() as scratch:
            reel = load_breaks_document(json.loads(approval), home, Path(scratch), timed_minutes=(), ffmpeg=ffmpeg)
            if (not reel or read_private_file(approval_path) != approval
                    or _private_stamp(approval_path, max_bytes=MAX_CONFIG_BYTES) != approval_stamp):
                raise ValueError("The break library changed while checking it")
            required = [c for c in reel.short if c.rotation.evergreen_notice]
            return cls(home, approval, tuple(reel.music + required), approval_stamp=approval_stamp)

    def current(self) -> bool:
        try:
            return self.approval == read_private_file(self.home / "station-breaks.json")
        except (ValueError, OSError):
            return False

    def audio(self, clip: StationClip) -> bytes | None:
        name = clip.filename.removeprefix("station-")
        audio_path = self.home / "station-breaks" / name
        approval_path = self.home / "station-breaks.json"
        audio_stamp = _private_stamp(audio_path, max_bytes=MAX_MP3_BYTES)
        approval_stamp = _private_stamp(approval_path, max_bytes=MAX_CONFIG_BYTES)
        if audio_stamp is None or approval_stamp is None:
            with self._lock:
                self._cache.pop(name, None)
            return None
        if self.approval_stamp is None or approval_stamp != self.approval_stamp:
            if not self.current():
                with self._lock:
                    self._cache.clear()
                return None
        with self._lock:
            cached = self._cache.get(name)
            if cached is not None and cached[0] == audio_stamp and cached[1] == approval_stamp:
                self._cache.move_to_end(name)
                return cached[2]
        try:
            data = read_private_file(audio_path, max_bytes=MAX_MP3_BYTES)
            if name == hashlib.sha256(data).hexdigest() + ".mp3" and self.current():
                if (_private_stamp(audio_path, max_bytes=MAX_MP3_BYTES) == audio_stamp
                        and _private_stamp(approval_path, max_bytes=MAX_CONFIG_BYTES) == approval_stamp):
                    with self._lock:
                        self._cache[name] = (audio_stamp, approval_stamp, data)
                        self._cache.move_to_end(name)
                        while len(self._cache) > RESERVE_CACHE_MAX:
                            self._cache.popitem(last=False)
                return data
        except (ValueError, OSError):
            pass
        with self._lock:
            self._cache.pop(name, None)
        return None


@dataclass(frozen=True)
class Playing:
    channel: str
    clip: StationClip
    start: float
    end: float

    @property
    def id(self):
        return identity("radio-receiver", self.channel, self.clip.filename, self.start)

    @property
    def path(self):
        return f"/voice/bridge-{self.id}.mp3"

    def view(self, now, name, label):
        return {
            "id": self.id, "channel": self.channel, "kind": "spot", "speaker": name,
            "title": f"{label} · {self.clip.title}", "text": self.clip.notice,
            "started_at": self.start, "ends_at": self.end, "duration": self.end - self.start,
            "elapsed": round(now - self.start, 2), "remaining": round(self.end - now, 2),
            "audio_url": self.path, "music_after": self.clip.music_after,
            "track": None, "is_panel": False, "is_newsroom": False, "is_standby": False, "source": None,
        }


class Continuity:
    """One clock per channel, shared by all listeners during a loss of the origin."""

    def __init__(self):
        self.reserve = None
        # Requests from the probe and listeners can finish out of order.
        self.mode_at = self.roster_at = self.revoked_at = self.station_epoch = -1
        self.schedule_at = {}
        self.retired_at: dict[str, tuple[int, float | None]] = {}
        self.air_at = {}
        self.last_content = {}
        self.sampled_at = {}
        self.stopped_at = float("-inf")
        self.station = {}
        self.channels = {}
        self.schedule = {}
        self.playing: dict[str, Playing] = {}
        self.last_play = {}
        self.tracks = {}
        self.handover_until: float | None = None
        self.handover_default: str | None = None

    def handover(self, now: float, recipient: str) -> str | None:
        """Last active windows after the old receiver drained all its requests."""
        if not self.live or self.handover_until is not None or not self.channels:
            LOG.info("No confirmed live station schedule to hand over")
            return None
        try:
            station = (self.station["name"], self.station["timezone"], self.station.get("language", "ko"))
            if not all(isinstance(v, str) for v in station):
                raise ValueError
            channels = []
            for cid, ch in self.channels.items():
                fields = (cid, ch["name"], ch.get("frequency", ""), ch["schedule_mode"])
                if not all(isinstance(v, str) for v in fields):
                    raise ValueError
                active = self.window(cid, now)
                if not active or ch.get("on_schedule") is False:
                    continue
                span = [active["start"], active["end"]] if ch["schedule_mode"] == "scheduled" else []
                channels.append([*fields, span])
            if not channels:
                LOG.info("No active channel to hand over")
                return None
            payload = json.dumps([recipient, now, *station, self.channel_id(None), channels], allow_nan=False)
            if len(payload) > HANDOVER_BYTES:
                LOG.warning("Current station schedule exceeds %d bytes, skipping handover data", HANDOVER_BYTES)
                return None
            LOG.info("Passing active hours for %d channels to the next receiver", len(channels))
            return payload
        except (KeyError, TypeError, ValueError, OverflowError, RecursionError):
            LOG.warning("Cannot pass invalid station hours to the next receiver")
            return None

    @classmethod
    def resume(cls, payload: str | None, now: float, recipient: str) -> Continuity | None:
        """Build an isolated, short-lived schedule for the first outage only."""
        if not payload:
            return None
        try:
            if len(payload) > HANDOVER_BYTES:
                raise ValueError
            target, at, name, zone, language, default, channels = json.loads(payload)
            if target != recipient or not 0 <= now - at < HANDOVER_SECONDS:
                LOG.warning("Discarding station hours for a different receiver or time")
                return None
            if not default or not all(isinstance(v, str) for v in (name, zone, language, default)):
                raise ValueError
            carry = cls()
            carry.handover_until = at + HANDOVER_SECONDS
            carry.handover_default = default
            carry.tz = ZoneInfo(zone)
            carry.label = "방송 연결 중" if language == "ko" else "Station break"
            carry.station = {"name": name, "timezone": zone, "mode": "live", "language": language}
            for cid, title, frequency, mode, span in channels:
                if (not cid or cid in carry.channels or mode not in ("scheduled", "continuous")
                        or not all(isinstance(v, str) for v in (cid, title, frequency)) or not isinstance(span, list)):
                    raise ValueError
                carry.channels[cid] = {"id": cid, "name": title, "frequency": frequency, "schedule_mode": mode}
                if mode == "scheduled":
                    start, end = span
                    if not (math.isfinite(start) and math.isfinite(end) and start <= at < end):
                        raise ValueError
                    carry.schedule[cid] = [{"start": start, "end": end, "title": carry.label}]
                elif span:
                    raise ValueError
            if not carry.channels:
                raise ValueError
            LOG.info("Received active hours for %d channels", len(carry.channels))
            return carry
        except (KeyError, TypeError, ValueError, OverflowError, RecursionError, OSError):
            LOG.warning("Discarding invalid receiver handover data")
            return None

    def during_restart(self, carry: Continuity | None, now: float) -> Continuity:
        # Even a signoff or an on-air sample that arrives before the first
        # schedule permanently supersedes the old receiver's observations.
        if (carry is None or carry.handover_until is None or max(self.mode_at, self.roster_at, self.revoked_at) >= 0
                or not 0 < carry.handover_until - now <= HANDOVER_SECONDS):
            return self
        if carry.reserve is not self.reserve:
            carry.replace(self.reserve)
        return carry

    def replace(self, reserve):
        self.reserve = reserve
        self.playing.clear()
        self.last_play.clear()

    def _forget(self, cid):
        self.playing.pop(cid, None)
        self.tracks.pop(cid, None)
        self.last_content.pop(cid, None)

    def _revoke(self, seq):
        if seq > self.revoked_at:
            # An earlier stop still invalidates pre-stop music on OTHER channels,
            # even when a subsequent live observation was delivered first.
            self.revoked_at = seq
            for cid in set(self.playing) | set(self.tracks) | set(self.last_content):
                if self.air_at.get(cid, -1) <= seq:
                    self._forget(cid)

    def _mode(self, mode, seq):
        if mode != "live":
            self._revoke(seq)
        if seq >= self.mode_at:
            self.mode_at = seq
            self.station["mode"] = mode

    def _retire(self, cid, seq, *, sampled=None):
        # Keep a watermark across removal and re-addition.
        self.schedule_at[cid] = seq
        self.retired_at[cid] = (seq, sampled)
        self.schedule.pop(cid, None)
        self._forget(cid)
        self.air_at[cid] = max(seq, self.air_at.get(cid, -1))
        self.sampled_at.pop(cid, None)

    def _station_mode(self, mode, seq):
        # A change in /station carries no producer clock. A timestamp from
        # before this change cannot date events in the new broadcast.
        if seq < self.roster_at:
            if mode != "live":
                self._revoke(seq)
            return
        if mode == "live" and self.live:
            # A poll confirming the same mode is not a new start.
            return
        if seq > self.mode_at and (mode != "live" or self.station.get("mode") not in (None, mode)):
            self.station_epoch = seq
            self.sampled_at.clear()
            self.stopped_at = float("-inf")
        self._mode(mode, seq)

    def withdraw(self, seq):
        self._station_mode("off", seq)
        if seq > self.roster_at:
            self.roster_at = seq
            for cid in list(self.channels):
                if self.air_at.get(cid, -1) <= seq:
                    self._retire(cid, seq)
                    del self.channels[cid]

    @staticmethod
    def _matches_item(channel, item):
        # Older origins identify a song by its visible metadata only.
        return (channel.get("state") == "live"
                and channel.get("playing_id", item.get("id")) == item.get("id")
                and channel.get("playing_kind", item.get("kind")) == item.get("kind")
                and channel.get("playing_title", item.get("title")) == item.get("title"))

    @staticmethod
    def _channel_structure(channels):
        return {
            key: {k: v for k, v in ch.items() if k not in VOLATILE_CHANNEL_FIELDS}
            for key, ch in channels.items()
        }

    @staticmethod
    def _window_spans(windows):
        return tuple((s["start"], s["end"]) for s in (windows or ()))

    @staticmethod
    def _window_at(windows, at):
        return next(((s["start"], s["end"]) for s in (windows or ()) if s["start"] <= at < s["end"]), None)

    @staticmethod
    def _current_window_span(windows):
        return next(((s["start"], s["end"]) for s in (windows or ()) if s.get("is_current")), None)

    @classmethod
    def _active_window_changed(cls, previous, current, at):
        if previous is None:
            return True
        if at is not None:
            return cls._window_at(previous, at) != cls._window_at(current, at)
        has_current = lambda ws: not ws or any("is_current" in s for s in ws)
        if (previous or current) and has_current(previous) and has_current(current):
            return cls._current_window_span(previous) != cls._current_window_span(current)
        return cls._window_spans(previous) != cls._window_spans(current)

    @classmethod
    def _track_in_active_window(cls, track, windows, at):
        if not track or not windows:
            return False
        start, end = track.get("started_at"), track.get("ends_at")
        if start is None or end is None:
            return False
        if at is not None:
            # A poll started just before the hour can already report the
            # next song. Use the programme containing that confirmed start.
            active = cls._window_at(windows, max(at, start))
            return bool(active and active[0] <= start <= end <= active[1])
        if any("is_current" in s for s in windows):
            active = cls._current_window_span(windows)
            return bool(active and active[0] <= start <= end <= active[1])
        return any(s["start"] <= start <= end <= s["end"] for s in windows)

    @classmethod
    def _after_reported_show(cls, windows, at):
        current = cls._current_window_span(windows)
        return bool(current and at is not None and current[1] <= at)

    @classmethod
    def _song_after_reported_show(cls, song, windows, sampled):
        # /station and /on-air can sample in the opposite order from their
        # requests. A show marked current proves this station snapshot was
        # taken before its end. Only trust a confirmed song in a later slot.
        if not song or sampled is None:
            return False
        start, end = song.get("started_at"), song.get("ends_at")
        return bool(cls._after_reported_show(windows, start) and end is not None
                    and start <= sampled < end
                    and cls._track_in_active_window(song, windows, sampled))

    def _spoken_only(self):
        # The detached receiver cannot verify the station's live play log.
        return (self.handover_until is not None
                or bool(self.station.get("one_play_per_day") or self.station.get("song_cooldown_hours")))

    def observe_station(self, data, seq, *, requested_at=None, received_at=None):
        # Never retain a queued script, a credential or a request as backup content.
        station = data["station"]
        raw_channels = data["channels"]
        if (not isinstance(station, dict) or not isinstance(raw_channels, list)
                or not isinstance(data["schedule"], list)):
            raise ValueError("Incomplete receiver schedule")
        mode = station["mode"]
        if not isinstance(mode, str):
            raise ValueError("Invalid station mode")
        channels = {ch["id"]: ch for ch in raw_channels}
        cid = data["selected_channel"]
        if cid not in channels or any("schedule_mode" not in ch for ch in channels.values()):
            raise ValueError("Incomplete receiver schedule")
        tz = ZoneInfo(station["timezone"])
        if mode == "live":
            # A poll of the previous show cannot resume a paused station
            # or reinstate a channel window already closed by /on-air.
            if not self.live and self._after_reported_show(data["schedule"], self.stopped_at):
                return False
            # A disabled channel no longer has a live sample.
            if cid not in self.channels:
                _, closed_at = self.retired_at.get(cid, (-1, None))
            elif self.schedule_at.get(cid) == self.air_at.get(cid):
                closed_at = self.sampled_at.get(cid)
            else:
                closed_at = None
            if self._after_reported_show(data["schedule"], closed_at):
                return False
        self._station_mode(mode, seq)
        if seq < self.revoked_at:
            return False
        if (cid in self.channels and channels[cid]["schedule_mode"] != self.channels[cid]["schedule_mode"]
                and seq < max(self.air_at.get(cid, -1), self.schedule_at.get(cid, -1))):
            # The windows belong to the rejected channel mode too.
            return False
        if seq > self.roster_at:
            self.roster_at = seq
            self.tz = tz
            self.station = {**station, "mode": self.station["mode"]}
            if self._spoken_only():
                # A schedule poll can return while /on-air is still down. Drop
                # a pending theme without interrupting music already heard.
                at = received_at if received_at is not None else requested_at
                for key, bridge in tuple(self.playing.items()):
                    offset = bridge.clip.music_after
                    if offset is not None and (at is None or at < bridge.start + offset):
                        self.playing.pop(key)
            self.label = "방송 연결 중" if station.get("language", "ko") == "ko" else "Station break"
            for key in set(self.channels) - set(channels):
                self._retire(key, seq)
            for key, channel in channels.items():
                if key not in self.channels:
                    continue
                previous = self.channels[key]["schedule_mode"]
                if max(self.schedule_at.get(key, -1), self.air_at.get(key, -1)) > seq:
                    channels[key] = {**channel, "schedule_mode": previous}
                elif previous != channel["schedule_mode"]:
                    # A continuous and an on-demand channel both have an
                    # empty schedule, but can't inherit each other's music.
                    self._retire(key, seq)
                elif seq > max(self.schedule_at.get(key, -1), self.air_at.get(key, -1)):
                    # A signoff is visible even while tuned elsewhere. Keep
                    # later programmes, whose windows are absent from this poll.
                    at = requested_at if requested_at is not None else self.sampled_at.get(key)
                    ended = (key != cid and at is not None and channel.get("on_schedule") is False
                             and self.window(key, at) is not None)
                    if ended:
                        self.schedule[key] = [s for s in self.schedule.get(key, ()) if s["start"] > at]
                        self.schedule_at[key] = seq
                    song = self.tracks.get(key)
                    later_song = key == cid and self._song_after_reported_show(
                        song, data["schedule"], self.sampled_at.get(key))
                    if ended or (song and not later_song and not self._matches_item(channel, song)):
                        self._forget(key)
                        self.sampled_at.pop(key, None)
                        self.air_at[key] = seq
            self.channels = channels
        # Each response carries all channel names, but only ONE schedule.
        if cid not in self.channels:
            return False
        windows = data["schedule"]
        at = requested_at if requested_at is not None else self.sampled_at.get(cid)
        if seq < self.schedule_at.get(cid, -1):
            return (station == self.station
                    and self._channel_structure(channels) == self._channel_structure(self.channels)
                    and not self._active_window_changed(self.schedule.get(cid), windows, at))
        previous_windows = self.schedule.get(cid)
        self.schedule_at[cid] = seq
        self.schedule[cid] = windows
        if self._active_window_changed(previous_windows, windows, at):
            self.playing.pop(cid, None)
            # The first schedule for this channel can predate a confirmed stop.
            later_stop = cid not in self.tracks and self._after_reported_show(windows, self.sampled_at.get(cid))
            if (not later_stop and not self._track_in_active_window(self.tracks.get(cid), windows, at)
                    and seq >= self.air_at.get(cid, -1)):
                self.air_at[cid] = seq
                self.sampled_at.pop(cid, None)
                self.last_content.pop(cid, None)
                self.tracks.pop(cid, None)
        return self.station["mode"] == mode

    @property
    def live(self):
        return self.station.get("mode") == "live"

    def _stop(self, mode, seq, sampled):
        # A slower origin request can sample AFTER a later request. Only
        # compare producer clocks where both replies supply one.
        latest = max(self.sampled_at.values(), default=None)
        if sampled is not None:
            self.stopped_at = max(self.stopped_at, sampled)
            for key in self.channels:
                if self.sampled_at.get(key, float("-inf")) < sampled:
                    self._forget(key)
            if latest is not None and sampled < latest:
                return False
            if latest is not None and sampled > latest:
                seq = max(seq, self.mode_at)
        self._mode(mode, seq)
        return self.station.get("mode") == mode and seq >= self.revoked_at

    def observe_air(self, data, seq):
        cid = data["channel"]["id"]
        mode = data["mode"]
        sampled = data.get("now")
        retired_seq, _ = self.retired_at.get(cid, (-1, None))
        if seq <= max(retired_seq, self.station_epoch):
            return False
        if mode != "live":
            return self._stop(mode, seq, sampled)
        if sampled is not None and sampled < self.stopped_at:
            return False
        if seq <= self.revoked_at:
            if sampled is None or self.stopped_at == float("-inf") or sampled <= self.stopped_at:
                return False
            seq = max(seq, self.mode_at)
        # Two listeners can finish identical requests in either order.
        item = data.get("playing") or {}
        if (seq < self.roster_at and item.get("kind") == "track" and cid in self.channels
                and not self._matches_item(self.channels[cid], item)):
            # Only a selected channel carries the schedule for this roster.
            if (self.schedule_at.get(cid) != self.roster_at
                    or not self._song_after_reported_show(item, self.schedule.get(cid), sampled)):
                return False
        digest = _air_content(data)
        last = self.air_at.get(cid, -1)
        previous = self.sampled_at.get(cid)
        if (seq < last and previous is None and last == self.roster_at == self.schedule_at.get(cid)
                and self._after_reported_show(self.schedule.get(cid), sampled)):
            # Retiring the old song cannot order later air samples. Keep
            # their own request sequence to break ties on the producer clock.
            last = -1
        newer = seq > last or (seq == last and sampled is not None and sampled > self.stopped_at
                               and self.stopped_at != float("-inf"))
        if sampled is not None and previous is not None and sampled != previous:
            newer = sampled > previous
        if not newer:
            return (self.live and cid in self.channels and cid not in self.playing
                    and self.last_content.get(cid) == digest)
        self._mode(mode, seq)
        if not self.live:
            return False
        if cid not in self.channels:
            # A live origin can add a channel before the next schedule refresh.
            return seq > self.roster_at
        if sampled is not None:
            self.sampled_at[cid] = sampled
        seq = max(seq, last)
        self.air_at[cid] = seq
        self.last_content[cid] = digest
        self.playing.pop(cid, None)
        self.tracks.pop(cid, None)
        channel = data["channel"]
        if channel.get("enabled") is False:
            self._retire(cid, seq, sampled=sampled)
            del self.channels[cid]
            return True
        # /on-air can observe an early signoff before the next schedule
        # refresh. Invalidate the cancelled window, not tomorrow's programmes.
        current_mode = self.channels[cid]["schedule_mode"]
        incoming = channel.get("schedule_mode", current_mode)
        ended = channel.get("on_schedule") is False or data.get("state") in ("off_schedule", "off")
        # A schedule *change* already advanced air_at and retired its old
        # sample. A routine read of the same schedule cannot undo this signoff.
        if incoming != current_mode or ended:
            self.schedule_at[cid] = max(seq, self.schedule_at.get(cid, -1))
            if ended and incoming == "continuous":
                incoming = "on_demand"
            self.channels[cid] = {**self.channels[cid], "schedule_mode": incoming}
            self.schedule[cid] = [s for s in self.schedule.get(cid, ())
                                  if incoming == "scheduled" and sampled is not None and s["start"] > sampled]
        if ended or incoming == "on_demand":
            return True
        # A connected provider can finish the current song on its own clock.
        # Never cache or replay speech, a listener request, or an upcoming cue.
        track = item.get("track") or {}
        if (data.get("state") == "live" and item.get("kind") == "track" and not item.get("audio_url")
                and track.get("source") in ("youtube", "apple_music", "spotify", "soundcloud")
                and not track.get("audio_url") and not item.get("is_newsroom")):
            self.tracks[cid] = {k: item.get(k) for k in (
                "id", "channel", "kind", "speaker", "title", "started_at", "ends_at", "duration", "track",
            )}
        return True

    def window(self, cid, now):
        if not self.live or cid not in self.channels:
            return None
        mode = self.channels[cid]["schedule_mode"]
        if mode == "continuous":
            return {"start": float("-inf"), "end": float("inf")}
        if mode == "scheduled":
            return next((s for s in self.schedule.get(cid, ()) if s["start"] <= now < s["end"]), None)
        return None

    def channel_id(self, raw):
        return raw or self.handover_default or next(iter(self.channels), None)

    def station_view(self, cid, now):
        channels = []
        for key, ch in self.channels.items():
            window = self.window(key, now)
            if self.handover_until is not None and not window:
                continue
            state = ("live" if window else "off_schedule") if self.live else "off"
            channels.append({
                **ch, "state": state, "on_schedule": bool(window), "show_title": self.label if window else None,
                "show_hours": None, "next_show": None, "credit": None,
                "playing_id": None, "playing_kind": None, "playing_title": None,
            })
        return {
            "station": self.station, "selected_channel": cid, "channels": channels,
            "capabilities": {"sse": False, "stage": False, "apple_music": False, "spotify_soloist": False,
                             "local_channel": None, "voice_buffer": False},
            "schedule": [{**s, "is_current": s["start"] <= now < s["end"]}
                         for s in self.schedule.get(cid, ()) if s["end"] > now],
            "continuity": True,
        }

    def _valid(self, item, now):
        live = self.window(item.channel, now)
        return bool(live and self.reserve and live["start"] <= item.start <= now < item.end <= live["end"]
                    and item.clip in self.reserve.clips
                    and item.clip.rotation.eligible(item.channel, item.start, self.tz, item.end - item.start))

    def _next(self, cid, now, end, unavailable):
        if not self.reserve:
            return None
        previous = self.playing.get(cid)
        if previous and self._valid(previous, now) and previous.clip.filename not in unavailable:
            return previous
        self.playing.pop(cid, None)
        candidates = [
            c for c in self.reserve.clips if c.filename not in unavailable
            and (c.music_after is None or not self._spoken_only())
            and c.rotation.eligible(cid, now, self.tz, c.duration)
            and (now + c.duration <= end or c.rotation.evergreen_notice)
        ]
        if not candidates:
            return None
        # Music always includes the approval notice. Only a plain ID can be shortened at signoff.
        clip = min(candidates, key=lambda c: (c.music_after is None, self.last_play.get((cid, c.filename), 0)))
        item = Playing(cid, clip, now, min(end, now + clip.duration))
        self.last_play[cid, clip.filename] = now
        self.playing[cid] = item
        LOG.info("station break channel=%s recording=%s start=%.3f end=%.3f", cid, clip.filename, now, item.end)
        return item

    def air_view(self, cid, now, unavailable=frozenset()):
        ch = self.channels[cid]
        window = self.window(cid, now)
        item = None
        if window:
            track = self.tracks.get(cid)
            if track and window["start"] <= track["started_at"] <= now < track["ends_at"] <= window["end"]:
                item = {**track, "elapsed": now - track["started_at"], "remaining": track["ends_at"] - now}
            else:
                self.tracks.pop(cid, None)
                end = window["end"]
                if self.handover_until is not None:
                    end = min(end, self.handover_until)
                bridge = self._next(cid, now, end, unavailable)
                if bridge:
                    item = bridge.view(now, self.station["name"], self.label)
        else:
            self.playing.pop(cid, None)
            self.tracks.pop(cid, None)
        state = ("live" if item else "waiting") if window else ("off_schedule" if self.live else "off")
        return {
            "channel": {**{k: ch.get(k) for k in ("id", "name", "frequency", "description", "dynamic", "schedule_mode")},
                        "enabled": True, "on_schedule": bool(window)},
            "state": state, "mode": self.station["mode"], "now": now,
            "show": {"title": self.label, "credit": self.station["name"]} if window else None,
            "next_show": None, "playing": item, "up_next": [], "stage": None, "reactions": {},
            "continuity": True,
        }

    def audio_for(self, path, now):
        return next((item for item in self.playing.values() if item.path == path and self._valid(item, now)), None)
