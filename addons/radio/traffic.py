"""A current road bulletin for a gap in the station's live running order."""
from __future__ import annotations

import asyncio
from dataclasses import dataclass
import json
import logging
import math
from pathlib import Path
import tomllib
from zoneinfo import ZoneInfo

from fed_program import distinct_fields, read_bulletin
from models import PlaybackMode, ReportUse, read_private_file, slug
from station_breaks import Rotation, StationClip
from voice import voice_stamp

LOG = logging.getLogger("radio.traffic")
KST = ZoneInfo("Asia/Seoul")
with Path(__file__).resolve().with_name("traffic-bulletin.toml").open("rb") as _source:
    _policy = tomllib.load(_source)
TOPIS = _policy["source"]
LIFETIME = _policy["valid_seconds"]


@dataclass(frozen=True)
class Plan:
    channels: frozenset[str]
    interval: int


def read_plan(home: Path) -> Plan | None:
    try:
        obj = json.loads(read_private_file(home / "traffic.json"), object_pairs_hook=distinct_fields)
    except FileNotFoundError:
        return None
    if (not isinstance(obj, dict) or set(obj) != {"version", "source", "channels", "interval_minutes"}
            or type(obj["version"]) is not int or obj["version"] != 1 or obj["source"] != "seoul_topis"
            or not isinstance(obj["channels"], list) or type(obj["interval_minutes"]) is not int
            or not 5 <= obj["interval_minutes"] <= 1440):
        raise ValueError("Invalid traffic.json")
    channels = frozenset(slug(name, "channel") for name in obj["channels"])
    return Plan(channels, 60 * obj["interval_minutes"]) if channels else None


@dataclass(frozen=True)
class Report:
    checked: float
    expires: float
    city: int
    centre: int
    title: str
    words: str


def _report(data: dict) -> Report:
    if (set(data) != {"source", "checked", "expires", "city", "centre", "title", "words"}
            or data["source"] != TOPIS
            or not all(type(data[key]) in (int, float) and math.isfinite(data[key])
                       for key in ("checked", "expires"))
            or data["expires"] != data["checked"] + LIFETIME
            or not all(type(data[key]) is int and data[key] > 0 for key in ("city", "centre"))
            or not all(isinstance(data[key], str) and data[key] for key in ("title", "words"))):
        raise ValueError("Invalid traffic edition")
    return Report(**{key: value for key, value in data.items() if key != "source"})


def parse(body: bytes, date: str, age: str, now: float, *, program: str = "masc-addon-worker") -> Report:
    supplied = json.dumps(["observe", now, body.decode(), date, age], allow_nan=False, ensure_ascii=False)
    report = _report(read_bulletin([program, "radio-traffic"], (supplied + "\n").encode(), timeout=15))
    if report.checked != now:
        raise ValueError("Mismatched traffic receipt time")
    return report


class TrafficDesk:
    def __init__(self, *, program: str = "masc-addon-worker"):
        self.program = program
        self.home = None
        self.plan = None
        self.latest = None
        self.demand = {}
        self.next_try = 0.

    def _settings(self):
        try:
            plan = read_plan(self.home) if self.home else None
        except (ValueError, TypeError, OSError, RecursionError):
            self.plan = self.latest = None
            self.demand.clear()
            raise
        if self.plan != plan:
            self.plan, self.latest = plan, None
            self.demand.clear()
            self.next_try = 0.

    def fill(self, store, channel: str, now: float, remaining: float | None, *,
             use: ReportUse = ReportUse.PLAYOUT):
        if not self.plan or channel not in self.plan.channels:
            return None
        try:
            if use is ReportUse.OBSERVE:
                if self.home is None or read_plan(self.home) != self.plan:
                    return None
            else:
                self._settings()
        except (ValueError, TypeError, OSError, RecursionError):
            return None
        if (not self.plan or channel not in self.plan.channels
                or store.traffic_since(channel, now - self.plan.interval)):
            return None
        clip = self.latest
        if (clip and clip.rotation.start <= now and now + clip.duration <= clip.rotation.end
                and voice_stamp(store.audio_dir, clip.filename)):
            return clip if remaining is None or clip.duration <= remaining else None
        # No HTTP or synthesis on the playout path. A closed gap never reserves a place.
        if use is ReportUse.PLAYOUT:
            window = _policy["demand_seconds"]
            self.demand[channel] = now + (window if remaining is None else min(window, remaining))
        return None

    async def refresh(self, air, home: Path, *, fetch=None):
        self.home = home
        self._settings()
        plan = self.plan
        now = air.clock()
        if not plan or now < self.next_try:
            return

        def needed():
            self._settings()
            if (self.plan != plan or not air.breaks or air.breaks.suspended
                    or air.store.mode() != PlaybackMode.LIVE):
                return False
            at = air.clock()
            return any(c.enabled and c.id in plan.channels and at < self.demand.get(c.id, 0)
                       and not air.store.traffic_since(c.id, at - plan.interval)
                       and air.report_gap(c, at)
                       for c in air.config.station.channels)

        if not needed():
            return
        self.next_try = now + _policy["retry_seconds"]
        if fetch is None:
            data = await asyncio.to_thread(read_bulletin, [self.program, "radio-traffic", "--fetch"], b"", timeout=30)
            report = _report(data)
        else:
            report = await fetch(air.clock)
        expires = report.expires

        def eligible():
            return report.checked <= air.clock() < expires and needed()

        if not eligible():
            return
        words = report.words
        name, duration = await air.station_voice().synthesize(
            "station", words, language="ko", key=f"traffic-topis-{int(report.checked)}", eligible=eligible,
        )
        if (not name or not eligible() or not duration or not 0 < duration <= expires - air.clock()
                or not voice_stamp(air.store.audio_dir, name)):
            return
        self.latest = StationClip(
            report.title, words, name, duration, None,
            Rotation(kind="traffic", start=report.checked, end=expires),
        )
        self.demand.clear()
        for channel in plan.channels:
            air.report_ready(channel, "traffic")


async def traffic_loop(air, home):
    if not home:
        return
    while True:
        try:
            await air.traffic.refresh(air, home)
        except Exception as exc:
            LOG.warning("Traffic update unavailable (%s)", type(exc).__name__)
        await asyncio.sleep(2 if air.traffic.plan else 15)
