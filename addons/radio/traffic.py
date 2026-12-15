"""A current road bulletin for a gap in the station's live running order."""
from __future__ import annotations

import asyncio
from dataclasses import dataclass
from datetime import datetime
from email.utils import parsedate_to_datetime
import json
import logging
import math
from pathlib import Path
import re

from models import PlaybackMode, read_private_file, slug
from station_breaks import Rotation, StationClip
from voice import voice_stamp
from weather_kma import KST, clock_word, number

LOG = logging.getLogger("radio.traffic")
TOPIS = "https://topis.seoul.go.kr/main/selectSpdStat.do"
CONDITIONS = {"1": "원활", "2": "서행", "3": "정체"}
LIFETIME = 300


@dataclass(frozen=True)
class Plan:
    channels: frozenset[str]
    interval: int


def _unique(pairs):
    if len(dict(pairs)) != len(pairs):
        raise ValueError("Duplicate traffic field")
    return dict(pairs)


def read_plan(home: Path) -> Plan | None:
    try:
        obj = json.loads(read_private_file(home / "traffic.json"), object_pairs_hook=_unique)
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
class Speed:
    tenths: int
    condition: str

    def spoken(self) -> str:
        whole, decimal = divmod(self.tenths, 10)
        value = number(whole) + (" 점 " + number(decimal) if decimal else "")
        return f"시속 {value} 킬로미터"


@dataclass(frozen=True)
class Report:
    checked: float
    city: Speed
    centre: Speed

    def words(self):
        # The response has no measurement timestamp. State the time of our check.
        t = datetime.fromtimestamp(self.checked, KST)
        checked = clock_word(self.checked)
        if t.minute:
            if t.hour in (0, 12):
                checked = "밤 열두 시" if t.hour == 0 else "낮 열두 시"
            checked += f" {number(t.minute)} 분"
        intro = f"{checked}에 서울시 교통정보센터에서 확인한 평균 통행 속도입니다."
        if self.city.condition == self.centre.condition:
            times = f"서울 전체는 {self.city.spoken()}, 도심은 {self.centre.spoken()}입니다."
            return f"{intro} {times} 두 곳 모두 {self.city.condition}입니다."
        return (f"{intro} 서울 전체는 {self.city.spoken()}로 {self.city.condition}입니다. "
                f"도심 구간은 {self.centre.spoken()}로 {self.centre.condition}입니다.")


def parse(body: bytes, date: str, age: str, now: float) -> Report:
    stamp = parsedate_to_datetime(date)
    if (stamp.tzinfo is None or not math.isfinite(now) or not -10 <= now - stamp.timestamp() <= 60
            or not re.fullmatch("[0-9]{1,3}", age) or int(age) > 60):
        raise ValueError("Stale traffic response")

    data = json.loads(body.decode("utf-8"), object_pairs_hook=_unique)
    rows = data.get("rows") if isinstance(data, dict) else None
    if not isinstance(rows, list) or len(rows) != 1 or not isinstance(rows[0], dict):
        raise ValueError("Expected one traffic summary")

    def speed(index):
        raw = rows[0].get(f"val{index}")
        code = rows[0].get(f"trfClsCd{index}")
        if (not isinstance(raw, str) or not re.fullmatch(r"[0-9]{1,2}(?:\.[0-9])?", raw)
                or not isinstance(code, str) or code not in CONDITIONS):
            raise ValueError("Invalid road speed or traffic condition")
        whole, _, fraction = raw.partition(".")
        value = int(whole) * 10 + int(fraction or 0)
        if not value:
            raise ValueError("Missing road speed")
        return Speed(value, CONDITIONS[code])

    return Report(now, speed(1), speed(2))


async def fetch_topis(clock) -> Report:
    import aiohttp

    async with aiohttp.ClientSession(timeout=aiohttp.ClientTimeout(total=10), trust_env=False) as client:
        async with client.get(TOPIS, allow_redirects=False, headers={"Cache-Control": "no-cache"}) as res:
            if res.status != 200 or res.content_type != "application/json":
                raise ValueError("Traffic source unavailable")
            raw = bytearray()
            async for part in res.content.iter_chunked(4096):
                raw.extend(part)
                if len(raw) > 16384:
                    raise ValueError("Unexpected traffic response size")
            return parse(bytes(raw), res.headers.get("Date", ""), res.headers.get("Age", "0"), clock())


class TrafficDesk:
    def __init__(self):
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

    def fill(self, store, channel: str, now: float, remaining: float | None, *, request: bool = True):
        if not self.plan or channel not in self.plan.channels:
            return None
        try:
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
        if request:
            self.demand[channel] = now + min(60, remaining if remaining is not None else 60)
        return None

    async def refresh(self, air, home: Path, *, fetch=fetch_topis):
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
                       and not air.store.next_queued(c.id)
                       and not air.store.has_pending_listener_request(c.id)
                       and not air.store.count_open_panel_asks(c.id)
                       and not (air.stage_active_fn and air.stage_active_fn(c.id, at))
                       and (key := air._programme_key(c, at)) is not None
                       and not air.store.panel_pickup_pending(c.id, key)
                       for c in air.config.station.channels)

        if not needed():
            return
        self.next_try = now + 60
        report = await fetch(air.clock)
        expires = report.checked + LIFETIME

        def eligible():
            return report.checked <= air.clock() < expires and needed()

        if not eligible():
            return
        words = report.words()
        name, duration = await air.voice.synthesize(
            "station", words, language="ko", key=f"traffic-topis-{int(report.checked)}", eligible=eligible,
        )
        if (not name or not eligible() or not duration or not 0 < duration <= expires - air.clock()
                or not voice_stamp(air.store.audio_dir, name)):
            return
        checked = datetime.fromtimestamp(report.checked, KST).strftime("%H:%M")
        self.latest = StationClip(
            f"서울 교통 · 서울시 교통정보센터 {checked} 확인", words, name, duration, None,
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
