"""One optional observation desk per station. No listener-driven source requests."""
from __future__ import annotations

import asyncio
from dataclasses import dataclass
import errno
import hashlib
import json
import logging
import math
from pathlib import Path
import re
import tomllib
from zoneinfo import ZoneInfo

from fed_program import read_bulletin
from models import PlaybackMode, ReportUse, read_private_file, slug
from voice import voice_stamp
from weather_audio import ObservationAudio, prepare

LOG = logging.getLogger("radio.weather")

# The publisher compares this exact file with the native companion.
with Path(__file__).resolve().with_name("weather-bulletin.toml").open("rb") as _source:
    _bulletin = tomllib.load(_source)
URL = _bulletin["source"]
VALID_FOR = _bulletin["valid_seconds"]
KST = ZoneInfo("Asia/Seoul")


@dataclass(frozen=True)
class Report:
    observed: int
    expires: int
    hour: str
    national: str
    closing: str
    readings: dict[int, dict]
    local: dict[int, str]
    batch_size: int


def _report(data: dict, now: float) -> Report:
    # Only decode the wire. The companion chooses every word, station and
    # recording slot. Never synthesize a partial or misdirected reply.
    if (set(data) != {"source", "observed", "expires", "hour", "national", "closing",
                      "readings", "local", "batch_size"} or data["source"] != URL
            or not all(type(data[key]) is int for key in ("observed", "expires", "batch_size"))
            or data["expires"] != data["observed"] + VALID_FOR or not data["observed"] <= now < data["expires"]
            or not all(isinstance(data[key], str) and data[key] for key in ("hour", "national", "closing"))
            or not isinstance(data["readings"], list) or not isinstance(data["local"], list)
            or not len(_bulletin["areas"]) == data["batch_size"] <= len(data["readings"])):
        raise ValueError("Invalid weather edition")
    readings = {}
    for row in data["readings"]:
        if (not isinstance(row, dict) or set(row) != {"id", "name", "lat", "lon", "celsius", "humidity", "sky"}
                or type(row["id"]) is not int or row["id"] <= 0 or row["id"] in readings
                or not isinstance(row["name"], str) or not isinstance(row["sky"], str)
                or type(row["celsius"]) not in (int, float) or not math.isfinite(row["celsius"])
                or (row["humidity"] is not None and type(row["humidity"]) is not int)
                or (row["lat"] is None) != (row["lon"] is None)
                or any(n is not None and (type(n) not in (int, float) or not math.isfinite(n))
                       for n in (row["lat"], row["lon"]))):
            raise ValueError("Invalid public weather reading")
        readings[row["id"]] = row
    local = {}
    for item in data["local"]:
        if (not isinstance(item, list) or len(item) != 2 or type(item[0]) is not int
                or item[0] not in readings or item[0] in local or not isinstance(item[1], str) or not item[1]):
            raise ValueError("Invalid regional weather script")
        local[item[0]] = item[1]
    if readings.keys() != local.keys():
        raise ValueError("Incomplete regional weather script")
    return Report(observed=data["observed"], expires=data["expires"], hour=data["hour"],
                  national=data["national"], closing=data["closing"], readings=readings,
                  local=local, batch_size=data["batch_size"])


def parse_observations(raw: bytes, now: float, *, program: str = "masc-addon-worker") -> Report:
    request = json.dumps(["observe", now, raw.decode("utf-8-sig")], ensure_ascii=False, allow_nan=False)
    return _report(read_bulletin([program, "radio-weather"], (request + "\n").encode(), timeout=15), now)


def enabled_channels(home: Path | None) -> frozenset[str]:
    if home is None:
        return frozenset()
    try:
        raw = read_private_file(home / "weather.json")
    except FileNotFoundError:
        return frozenset()
    doc = json.loads(raw)
    if (not isinstance(doc, dict) or set(doc) != {"version", "channels"}
            or type(doc["version"]) is not int or doc["version"] != 1
            or not isinstance(doc["channels"], list)):
        raise ValueError("Invalid weather.json")
    return frozenset(slug(ch, "channel") for ch in doc["channels"])


@dataclass(frozen=True)
class Edition:
    report: Report
    audio: ObservationAudio
    alternatives: dict[str, str]
    variants: dict[str, bytes]

    @classmethod
    def build(cls, report: Report, audio: ObservationAudio):
        # Only opaque content addresses travel in player requests. No API
        # takes a listener's coordinates or invokes a synthesizer on demand.
        urls = {}
        variants = {}
        prefix = hashlib.sha256(audio.prefix)
        for city, (_, suffix) in audio.endings.items():
            voice = prefix.copy()
            voice.update(suffix)
            name = f"weather-{voice.hexdigest()}.mp3"
            urls[city] = "/voice/" + name
            variants[name] = suffix
        return cls(report, audio, urls, variants)

    def current(self, now: float) -> bool:
        return self.report.observed <= now < self.report.expires

    def catalog(self) -> dict:
        return {
            "observed_at": self.report.observed, "expires_at": self.report.expires,
            "source": URL,
            "readings": [dict(row, audio=str(code) in self.alternatives)
                         for code, row in self.report.readings.items()],
        }

    def on_air(self) -> dict:
        return {
            "observed_at": self.report.observed, "expires_at": self.report.expires,
            "source": URL, "intro": self.audio.intro,
            "endings": {code: {"audio_url": url, "text": self.audio.endings[code][0]}
                        for code, url in self.alternatives.items()},
        }


class WeatherDesk:
    def __init__(self, *, program: str = "masc-addon-worker"):
        self.program = program
        self.home: Path | None = None
        self.channels = frozenset()
        self.latest: Edition | None = None
        # Adjacent observation hours overlap. A national-only cut can
        # already be playing on another channel when the closing arrives.
        self.cuts: dict[str, Edition] = {}
        self.next_check = 0.0

    def configure(self, channels: frozenset[str]):
        if channels != self.channels:
            self.channels = channels
            self.next_check = 0.0
            if not channels:
                self.latest = None
                self.cuts.clear()

    def _reconcile(self, use: ReportUse = ReportUse.PLAYOUT) -> frozenset[str]:
        if self.home is None:
            return self.channels
        if use is ReportUse.OBSERVE:
            return enabled_channels(self.home)
        try:
            self.configure(enabled_channels(self.home))
        except (ValueError, OSError, TypeError):
            self.configure(frozenset())
            raise
        return self.channels

    def catalog(self, channel: str, now: float):
        if channel not in self.channels:
            return None
        if not self.latest or not self.latest.current(now):
            return {"source": URL, "readings": []}
        return self.latest.catalog()

    def playing(self, segment: dict, now: float) -> Edition | None:
        if segment["channel"] not in self.channels:
            return None
        edition = self.cuts.get(segment.get("audio_file"))
        if edition and edition.current(now):
            return edition
        return None

    def fill(self, store, channel: str, now: float, remaining: float | None, *,
             use: ReportUse = ReportUse.PLAYOUT):
        if not self.channels:
            return None
        # A station may withdraw an edition while the voice batch for the
        # next hour is still rendering. Recheck before a new playout.
        try:
            channels = self._reconcile(use)
        except (ValueError, OSError, TypeError):
            return None
        edition = self.latest
        if channel not in channels or not edition or not edition.current(now):
            return None
        clip = edition.audio.clip
        if (now + clip.duration > edition.report.expires
                or (remaining is not None and clip.duration > remaining)
                or store.weather_aired(channel, edition.report.expires)
                or not voice_stamp(store.audio_dir, clip.filename)):
            return None
        return clip

    async def refresh(self, air, home: Path, *, fetch=None, render=None) -> bool:
        self.home = home
        now = air.clock()
        self._reconcile()
        if now < self.next_check or not self.channels or air.store.mode() != PlaybackMode.LIVE:
            return False
        if not air.breaks or air.breaks.suspended:
            return False
        if not any(c.enabled and c.id in self.channels for c in air.config.station.channels):
            return False
        requested = self.channels
        if fetch is None:
            data = await asyncio.to_thread(read_bulletin, [self.program, "radio-weather", "--fetch"], b"", timeout=30)
            report = _report(data, air.clock())
        else:
            raw = await fetch()
            report = await asyncio.to_thread(parse_observations, raw, air.clock(), program=self.program)
        self.next_check = now + 120
        if self.latest and report.observed <= self.latest.report.observed:
            return True

        def eligible():
            self._reconcile()
            return (report.observed <= air.clock() < report.expires and air.store.mode() == PlaybackMode.LIVE
                    and not self.channels.isdisjoint(requested) and air.breaks and not air.breaks.suspended
                    and (self.latest is None or self.latest.report.observed <= report.observed))

        def publish(audio):
            if not audio or not eligible():
                return
            # More endings never advance the station clock or displace the
            # previous hour's still-playing voice. Keep each published set
            # immutable for receivers which already started the segment.
            same = (self.latest and self.latest.report.observed == report.observed
                    and self.latest.audio.clip.filename == audio.clip.filename)
            if same and self.latest.audio.endings.keys() >= audio.endings.keys():
                return
            # Retire cuts by the new observation, independent of wall-clock
            # jumps between fetches. A 75-minute validity period spans at most
            # two hourly editions. Reads still check the actual time.
            self.cuts = {name: cut for name, cut in self.cuts.items()
                         if report.observed < cut.report.expires}
            self.latest = Edition.build(report, audio)
            self.cuts[audio.clip.filename] = self.latest
            self.next_check = report.observed + 3600
            for channel in self.channels:
                if same:
                    air.notify_change(channel, "weather")
                else:
                    air.report_ready(channel, "weather")

        if not eligible():
            return True
        if render is None:
            audio = await prepare(air.voice, report, eligible, reader=air.station_voice(), publish=publish)
        else:
            audio = await render(air.voice, report, eligible)
        publish(audio)
        return True


def next_weather_retry_delay_s(
    consecutive_failures: int,
    *,
    base_s: float = 15.0,
    max_s: float = 300.0,
) -> float:
    """Return exponential retry delay: 0->15, 1->30, 2->60, 3->120, 4->240, 5+->300."""
    if consecutive_failures <= 0 or base_s <= 0:
        return base_s
    if base_s >= max_s:
        return max_s
    delay = base_s
    for _ in range(consecutive_failures):
        delay *= 2
        if delay >= max_s:
            return max_s
    return delay


_PATH_TOKEN_RE = re.compile(
    r"(?<![A-Za-z0-9_.-])"
    r"(?:[A-Za-z]:[\\/]|~[\\/]|\\|/)[^\s'\"()\[\]{}<>,;:]+"
)


def _sanitize_error_detail(exc: Exception, *, limit: int = 160) -> str:
    if isinstance(exc, OSError):
        code = errno.errorcode.get(exc.errno) if exc.errno is not None else None
        return (code or "io_error")[: max(0, limit)]
    cleaned = "".join(
        " " if ord(ch) < 0x20 or ord(ch) == 0x7F else ch for ch in str(exc)
    )
    collapsed = _PATH_TOKEN_RE.sub("<path>", " ".join(cleaned.split()))
    if len(collapsed) <= limit:
        return collapsed
    return collapsed[: max(0, limit)]


async def weather_loop(air, home):
    if not home:
        return
    consecutive_failures = 0
    while True:
        try:
            did_fetch = await air.weather.refresh(air, home)
        except asyncio.CancelledError:
            raise
        except Exception as exc:
            consecutive_failures += 1
            delay = next_weather_retry_delay_s(consecutive_failures)
            detail = _sanitize_error_detail(exc)
            if detail:
                LOG.warning(
                    "Weather update unavailable (%s: %s); retrying in %.0fs",
                    type(exc).__name__,
                    detail,
                    delay,
                )
            else:
                LOG.warning(
                    "Weather update unavailable (%s); retrying in %.0fs",
                    type(exc).__name__,
                    delay,
                )
        else:
            if did_fetch:
                consecutive_failures = 0
            delay = next_weather_retry_delay_s(0)
        await asyncio.sleep(delay)
