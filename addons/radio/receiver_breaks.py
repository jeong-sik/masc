"""The public receiver's short station breaks. No Lane state or voice archive."""
from __future__ import annotations

from dataclasses import dataclass
import hashlib
import json
import logging
from pathlib import Path
import tempfile
from zoneinfo import ZoneInfo

from models import identity, read_private_file
from station_breaks import MAX_MP3_BYTES, StationClip, load_breaks_document

LOG = logging.getLogger("radio.receiver")


def _air_content(data):
    # Only compare public content. The listener's elapsed time and reaction
    # counters can change even between simultaneous requests for the same cue.
    def cue(value):
        return {k: v for k, v in (value or {}).items() if k not in ("elapsed", "remaining")}

    return identity({k: v for k, v in data.items() if k not in ("now", "playing", "stage", "reactions")},
                    cue(data.get("playing")), cue(data.get("stage")))


@dataclass(frozen=True)
class Reserve:
    """A verified set of master references. The original approvals still govern each read."""
    home: Path
    approval: bytes
    clips: tuple[StationClip, ...]

    @classmethod
    def load(cls, home: Path) -> Reserve:
        approval = read_private_file(home / "station-breaks.json")
        # Use the producer's parser and audio measurements without touching its playback cache.
        with tempfile.TemporaryDirectory() as scratch:
            reel = load_breaks_document(json.loads(approval), home, Path(scratch))
            if not reel or read_private_file(home / "station-breaks.json") != approval:
                raise ValueError("The break library changed while checking it")
            required = [c for c in reel.short if c.rotation.evergreen_notice]
            return cls(home, approval, tuple(reel.music + required))

    def current(self) -> bool:
        try:
            return self.approval == read_private_file(self.home / "station-breaks.json")
        except (ValueError, OSError):
            return False

    def audio(self, clip: StationClip) -> bytes | None:
        name = clip.filename.removeprefix("station-")
        try:
            data = read_private_file(self.home / "station-breaks" / name, max_bytes=MAX_MP3_BYTES)
            if name == hashlib.sha256(data).hexdigest() + ".mp3" and self.current():
                return data
        except (ValueError, OSError):
            pass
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
        self.retired_at = {}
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

    def _retire(self, cid, seq):
        # Keep a watermark across removal and re-addition.
        self.schedule_at[cid] = seq
        self.retired_at[cid] = seq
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

    def observe_station(self, data, seq, *, requested_at=None):
        # Never retain a queued script, a credential or a request as backup content.
        station = data["station"]
        channels = {ch["id"]: ch for ch in data["channels"]}
        cid = data["selected_channel"]
        if cid not in channels or not isinstance(data["schedule"], list):
            raise ValueError("Incomplete receiver schedule")
        tz = ZoneInfo(station["timezone"])
        self._station_mode(station["mode"], seq)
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
                    if ended or (song and not self._matches_item(channel, song)):
                        self._forget(key)
                        self.sampled_at.pop(key, None)
                        self.air_at[key] = seq
            self.channels = channels
        # Each response carries all channel names, but only ONE schedule.
        if cid not in self.channels:
            return False
        windows = data["schedule"]
        if seq < self.schedule_at.get(cid, -1):
            return (station == self.station and channels == self.channels
                    and windows == self.schedule.get(cid))
        self.schedule_at[cid] = seq
        if windows != self.schedule.get(cid):
            self.schedule[cid] = windows
            self.playing.pop(cid, None)
            if seq >= self.air_at.get(cid, -1):
                self.air_at[cid] = seq
                self.sampled_at.pop(cid, None)
                self.last_content.pop(cid, None)
                self.tracks.pop(cid, None)
        return self.station["mode"] == station["mode"]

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
        if seq <= max(self.retired_at.get(cid, -1), self.station_epoch):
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
            return False
        digest = _air_content(data)
        last = self.air_at.get(cid, -1)
        previous = self.sampled_at.get(cid)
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
            self._retire(cid, seq)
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
        return raw or next(iter(self.channels), None)

    def station_view(self, cid, now):
        channels = []
        for key, ch in self.channels.items():
            window = self.window(key, now)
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
                bridge = self._next(cid, now, window["end"], unavailable)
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
