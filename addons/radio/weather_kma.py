"""Transport for the station companion's KMA bulletin."""
from __future__ import annotations

from dataclasses import dataclass
from datetime import datetime
import json
import math
from pathlib import Path
import subprocess
import tomllib
from zoneinfo import ZoneInfo

from fed_program import run_fed

# The publisher compares this exact file with the native companion.
with Path(__file__).resolve().with_name("weather-bulletin.toml").open("rb") as _source:
    _bulletin = tomllib.load(_source)
URL = _bulletin["source"]
VALID_FOR = _bulletin["valid_seconds"]
KST = ZoneInfo("Asia/Seoul")

# Only the traffic desk still uses these helpers.
_DIGITS = "영일이삼사오육칠팔구"
_HOURS = ("열두", "한", "두", "세", "네", "다섯", "여섯", "일곱", "여덟", "아홉", "열", "열한")


def number(n: int) -> str:
    if n < 10:
        return _DIGITS[n]
    if n == 100:
        return "백"
    tens, units = divmod(n, 10)
    return (number(tens) if tens > 1 else "") + "십" + (number(units) if units else "")


def clock_word(stamp: int) -> str:
    hour = datetime.fromtimestamp(stamp, KST).hour
    if hour in (0, 12):
        return "자정" if not hour else "정오"
    return ("오전 " if hour < 12 else "오후 ") + _HOURS[hour % 12] + " 시"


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


def _unique(pairs):
    fields = dict(pairs)
    if len(fields) != len(pairs):
        raise ValueError("Duplicate weather field")
    return fields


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
    try:
        result = run_fed([program, "radio-weather"], (request + "\n").encode(), timeout=15)
    except subprocess.TimeoutExpired as exc:
        raise ValueError("Weather reader timed out") from exc
    if result.returncode:
        raise ValueError("Weather reader unavailable")
    try:
        frame = json.loads(result.stdout.decode(), object_pairs_hook=_unique)
    except (ValueError, RecursionError) as exc:
        raise ValueError("Invalid weather reply") from exc
    if not isinstance(frame, dict) or set(frame) != {"ok"} or not isinstance(frame["ok"], dict):
        raise ValueError("Weather observations unavailable")
    return _report(frame["ok"], now)


async def fetch_observations() -> bytes:
    import aiohttp

    async with aiohttp.ClientSession(timeout=aiohttp.ClientTimeout(total=15), trust_env=False) as client:
        async with client.get(URL, allow_redirects=False) as response:
            if response.status != 200:
                raise ValueError("Observation source unavailable")
            body = bytearray()
            async for chunk in response.content.iter_chunked(16384):
                body.extend(chunk)
                if len(body) > _bulletin["max_page_kib"] * 1024:
                    raise ValueError("Observation source response is too large")
            return bytes(body)
