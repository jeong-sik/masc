"""One optional observation desk per station. No listener-driven source requests."""
from __future__ import annotations

import asyncio
from dataclasses import dataclass
import hashlib
import json
import logging
from pathlib import Path

from models import PlaybackMode, read_private_file, slug
from voice import voice_stamp
from weather_audio import ObservationAudio, prepare
from weather_kma import URL, Report, fetch_observations, parse_observations

LOG = logging.getLogger("radio.weather")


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
            "readings": [dict(r.public(), audio=str(r.station) in self.alternatives)
                         for r in self.report.readings.values()],
        }

    def on_air(self) -> dict:
        return {
            "observed_at": self.report.observed, "expires_at": self.report.expires,
            "source": URL, "intro": self.audio.intro,
            "endings": {code: {"audio_url": url, "text": self.audio.endings[code][0]}
                        for code, url in self.alternatives.items()},
        }


class WeatherDesk:
    def __init__(self):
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

    def _reconcile(self):
        if self.home is not None:
            try:
                self.configure(enabled_channels(self.home))
            except (ValueError, OSError, TypeError):
                self.configure(frozenset())
                raise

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

    def fill(self, store, channel: str, now: float, remaining: float | None):
        if not self.channels:
            return None
        # A station may withdraw an edition while the voice batch for the
        # next hour is still rendering. Recheck before a new playout.
        try:
            self._reconcile()
        except (ValueError, OSError, TypeError):
            return None
        edition = self.latest
        if channel not in self.channels or not edition or not edition.current(now):
            return None
        clip = edition.audio.clip
        if (now + clip.duration > edition.report.expires
                or (remaining is not None and clip.duration > remaining)
                or store.weather_aired(channel, edition.report.expires)
                or not voice_stamp(store.audio_dir, clip.filename)):
            return None
        return clip

    async def refresh(self, air, home: Path, *, fetch=fetch_observations, render=None):
        self.home = home
        now = air.clock()
        self._reconcile()
        if now < self.next_check or not self.channels or air.store.mode() != PlaybackMode.LIVE:
            return
        if not air.breaks or air.breaks.suspended:
            return
        if not any(c.enabled and c.id in self.channels for c in air.config.station.channels):
            return
        self.next_check = now + 120
        requested = self.channels
        raw = await fetch()
        report = parse_observations(raw, air.clock())
        if self.latest and report.observed <= self.latest.report.observed:
            return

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
            return
        if render is None:
            audio = await prepare(air.voice, report, eligible, publish=publish)
        else:
            audio = await render(air.voice, report, eligible)
        publish(audio)


async def weather_loop(air, home):
    if not home:
        return
    while True:
        try:
            await air.weather.refresh(air, home)
        except Exception as exc:
            LOG.warning("Weather update unavailable (%s)", type(exc).__name__)
        await asyncio.sleep(15)
