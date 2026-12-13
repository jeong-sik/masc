"""A 24-hour Korean station format. Neither songs nor speech live in it."""

from dataclasses import asdict, dataclass
from datetime import datetime
import hashlib
import json
import math
from pathlib import Path
import re
import tomllib
import unicodedata
from zoneinfo import ZoneInfo

SLOT = 7200
DAY = 86400
COUNT = DAY // SLOT
KST = ZoneInfo("Asia/Seoul")
EPOCH = int(datetime(2000, 1, 1, tzinfo=KST).timestamp())
HANDLE = re.compile(r"[a-z0-9][a-z0-9_-]{0,62}")
KEY = re.compile(r"[0-9a-f]{64}")


def canonical(value):
    return json.dumps(value, ensure_ascii=False, separators=(",", ":"), sort_keys=True, allow_nan=False).encode()


def identity(*values):
    return hashlib.sha256(canonical(values)).hexdigest()


def plain(value, maximum=180):
    if (not isinstance(value, str) or not value.strip() or len(value) > maximum
            or any(unicodedata.category(c).startswith("C") for c in value)):
        raise ValueError("Expected one short line of text")
    return unicodedata.normalize("NFC", value.strip())


def exact(value, keys):
    if not isinstance(value, dict) or set(value) != set(keys):
        raise ValueError("Unexpected or missing fields")
    return value


def slot(now):
    if type(now) not in (float, int) or not math.isfinite(now) or not 0 <= now < 253402214400:
        raise ValueError("Expected a Unix time in seconds")
    return EPOCH + int((now - EPOCH) // SLOT) * SLOT


def number(start):
    if type(start) is not int or slot(start) != start:
        raise ValueError("Use a two-hour KST slot start")
    return ((start - EPOCH) // SLOT) % COUNT


@dataclass(frozen=True)
class Show:
    title: str
    audience: str
    aim: str
    concept: str
    topic: str
    direction: str
    sound: str
    lens: str


@dataclass(frozen=True)
class Plan:
    name: str
    motto: str
    timezone: str
    shows: tuple[Show, ...]

    @classmethod
    def load(cls, source=None):
        path = source or Path(__file__).with_name("formats.toml")
        with path.open("rb") as stream:
            config = exact(tomllib.load(stream), ("name", "motto", "timezone", "shows"))
        rows = config["shows"]
        if config["timezone"] != KST.key or not isinstance(rows, list) or len(rows) != COUNT:
            raise ValueError("Expected a full day of two-hour KST slots")
        shows = tuple(Show(**{k: plain(v) for k, v in exact(row, Show.__annotations__).items()})
                      for row in rows)
        for field in ("title", "aim", "concept", "topic"):
            if len({getattr(show, field) for show in shows}) != COUNT:
                raise ValueError(f"Give each show a distinct {field}")
        return cls(plain(config["name"]), plain(config["motto"]), KST.key, shows)

    @property
    def revision(self):
        return identity("live-format-v1", asdict(self))

    def brief(self, start):
        index = number(start)
        return {"start": start, "end": start + SLOT, "index": index, **asdict(self.shows[index])}

    def day(self, now):
        first = slot(now)
        return [self.brief(first + i * SLOT) for i in range(COUNT)]
