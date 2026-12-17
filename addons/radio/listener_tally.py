"""Operator-only listener counts.

A receiver tab reports its own listening state on the period the station sets.
The tab key stays in memory only while that tab keeps reporting. Once a period
the station samples how many tabs listen on each channel and in all. The store
keeps hourly listening time and the hourly low, high and total of those
samples, never a key, an address or a name.
"""

from __future__ import annotations

from collections import Counter, OrderedDict
from collections.abc import Callable, Iterable, Iterator, Mapping
from contextlib import AbstractContextManager
from dataclasses import dataclass
from enum import Enum, StrEnum, auto
import re
import sqlite3

from models import LISTENER_REPORT_SECONDS_MIN, ListenerLimits

SECONDS_PER_HOUR = 3600
# Chrome may run a hidden, silent tab's repeating timer only once a minute, so
# a report on a one-minute period can arrive a minute late. A tab leaves the
# count after three periods without a report.
PERIODS_BEFORE_GONE = 3
# The period is at least a minute, so a tab sends at most one timed report a
# minute. The second allows for Tune In, Stop, visibility and channel changes.
REPORTS_PER_TAB_PER_MINUTE = 2
RECEIVER_KEY_RE = re.compile(r"[A-Za-z0-9_-]{22}")
REPORT_KEYS = frozenset({"receiver", "channel", "listening", "hidden", "apple", "source"})


class ReceiverSource(StrEnum):
    """What a tab plays now. Catalog sources keep their TrackSource names."""

    IDLE = "idle"
    VOICE = "voice"
    STATION = "station"
    YOUTUBE = "youtube"
    LOCAL = "local"
    SPOTIFY = "spotify"
    APPLE_MUSIC = "apple_music"
    SOUNDCLOUD = "soundcloud"
    VAULT = "vault"


class Admission(Enum):
    COUNTED = auto()
    # A new tab arrived while listener_tab_limit tabs were listening. Nothing changed.
    FULL = auto()


@dataclass(frozen=True, slots=True)
class Listening:
    channel: str
    hidden: bool
    apple: bool
    source: ReceiverSource


@dataclass(frozen=True, slots=True)
class ListenerReport:
    receiver: str
    # None: the tab stopped listening.
    state: Listening | None


@dataclass(frozen=True, slots=True)
class ListenerCounts:
    listening: int
    hidden: int
    apple: int
    station: int


@dataclass(frozen=True, slots=True)
class HourRange:
    """Samples of the listening count taken within one hour."""

    hour_start: int
    samples: int
    low: int
    high: int
    total: int

    @property
    def average(self) -> float:
        return self.total / self.samples


@dataclass(frozen=True, slots=True)
class ListenerHours:
    station: tuple[HourRange, ...]
    channels: Mapping[str, tuple[HourRange, ...]]


@dataclass(frozen=True, slots=True)
class _Heard:
    state: Listening
    at: float


def hour_start(at: float) -> int:
    return int(at // SECONDS_PER_HOUR) * SECONDS_PER_HOUR


def hour_spans(start: float, end: float) -> Iterator[tuple[int, float]]:
    """Split [start, end) at hour boundaries. A clock that moved back yields nothing."""
    while start < end:
        hour = hour_start(start)
        stop = min(end, hour + SECONDS_PER_HOUR)
        yield hour, stop - start
        start = stop


def reports_per_address_minute(limits: ListenerLimits) -> int:
    # Every listening tab may share one address behind a proxy or NAT.
    return limits.tabs * REPORTS_PER_TAB_PER_MINUTE


def _flag(body: Mapping[str, object], key: str) -> bool:
    value = body.get(key)
    if type(value) is not bool:
        raise ValueError(f"{key} must be a boolean")
    return value


def parse_report(body: Mapping[str, object], channel: Callable[[str], str]) -> ListenerReport:
    """Read one tab report. `channel` resolves an enabled channel or raises ValueError.

    A stop report names no state, so its channel is not resolved: a channel
    disabled since the last report must not keep the tab counted.
    """
    if set(body) != REPORT_KEYS:
        raise ValueError("A listener report needs exactly: " + ", ".join(sorted(REPORT_KEYS)))
    receiver = body["receiver"]
    if not isinstance(receiver, str) or not RECEIVER_KEY_RE.fullmatch(receiver):
        raise ValueError("receiver must be 22 URL-safe characters")
    raw_channel = body["channel"]
    if not isinstance(raw_channel, str) or not raw_channel:
        raise ValueError("channel must be a non-empty string")
    raw_source = body["source"]
    if not isinstance(raw_source, str):
        raise ValueError("source must be a string")
    source = ReceiverSource(raw_source)
    hidden, apple = _flag(body, "hidden"), _flag(body, "apple")
    if not _flag(body, "listening"):
        return ListenerReport(receiver, None)
    return ListenerReport(receiver, Listening(channel(raw_channel), hidden, apple, source))


class ListenerTally:
    def __init__(self, db: sqlite3.Connection, transaction: Callable[[], AbstractContextManager[None]]):
        self._db = db
        self._transaction = transaction
        # Oldest report first, so silent tabs leave from the front.
        self._tabs: OrderedDict[str, _Heard] = OrderedDict()
        self._states: Counter[Listening] = Counter()

    def _drop(self, key: str) -> None:
        heard = self._tabs.pop(key)
        self._states[heard.state] -= 1
        if not self._states[heard.state]:
            del self._states[heard.state]

    def _forget_silent(self, now: float, period: int) -> None:
        # A tab that stopped reporting left at an unknown time. Its last
        # stretch is not added; the total is short by at most that stretch.
        oldest = now - period * PERIODS_BEFORE_GONE
        while self._tabs:
            key, heard = next(iter(self._tabs.items()))
            if heard.at >= oldest:
                break
            self._drop(key)

    def report(self, report: ListenerReport, *, now: float, limits: ListenerLimits) -> Admission:
        """Add the time since this tab's previous report to the state it reported then."""
        self._forget_silent(now, limits.period)
        prior = self._tabs.get(report.receiver)
        state = report.state
        if prior is None and state is not None and len(self._tabs) >= limits.tabs:
            return Admission.FULL
        # Write before keeping the new state, so a failed write leaves the
        # previous report in place and the next report counts the whole stretch.
        with self._transaction():
            if prior is not None:
                for hour, seconds in hour_spans(prior.at, now):
                    self._add_seconds(prior.state, hour, seconds)
        if prior is not None:
            self._drop(report.receiver)
        if state is not None:
            self._tabs[report.receiver] = _Heard(state, now)
            self._states[state] += 1
        return Admission.COUNTED

    def counts(self, *, now: float, period: int) -> ListenerCounts:
        self._forget_silent(now, period)
        states = self._states.items()
        return ListenerCounts(
            listening=sum(n for _, n in states),
            hidden=sum(n for s, n in states if s.hidden),
            apple=sum(n for s, n in states if s.apple),
            station=sum(n for s, n in states if s.source is ReceiverSource.STATION),
        )

    def _add_seconds(self, state: Listening, hour: int, seconds: float) -> None:
        self._db.execute(
            """
            INSERT INTO listener_hours(channel, hour_start, hidden, apple, source, seconds)
            VALUES(?, ?, ?, ?, ?, ?)
            ON CONFLICT(channel, hour_start, hidden, apple, source)
            DO UPDATE SET seconds = seconds + excluded.seconds
            """,
            (state.channel, hour, int(state.hidden), int(state.apple), state.source.value, seconds),
        )

    def sample(self, *, now: float, period: int, channels: Iterable[str]) -> None:
        """Add the count listening now to this hour, for every channel named and in all."""
        self._forget_silent(now, period)
        per_channel: Counter[str] = Counter({channel: 0 for channel in channels})
        for state, n in self._states.items():
            per_channel[state.channel] += n
        hour = hour_start(now)
        with self._transaction():
            self._db.execute(
                """
                INSERT INTO listener_station_samples(hour_start, samples, low, high, total) VALUES(?, 1, ?, ?, ?)
                ON CONFLICT(hour_start) DO UPDATE SET samples = samples + 1, low = min(low, excluded.low),
                    high = max(high, excluded.high), total = total + excluded.total
                """,
                (hour, len(self._tabs), len(self._tabs), len(self._tabs)),
            )
            self._db.executemany(
                """
                INSERT INTO listener_channel_samples(channel, hour_start, samples, low, high, total)
                VALUES(?, ?, 1, ?, ?, ?)
                ON CONFLICT(channel, hour_start) DO UPDATE SET samples = samples + 1, low = min(low, excluded.low),
                    high = max(high, excluded.high), total = total + excluded.total
                """,
                [(channel, hour, n, n, n) for channel, n in per_channel.items()],
            )

    def hours(self, *, first: int, last: int) -> ListenerHours:
        """Hourly ranges with hour_start from `first` to `last`. An hour without samples has no range."""
        station = tuple(HourRange(*row) for row in self._db.execute(
            "SELECT hour_start, samples, low, high, total FROM listener_station_samples "
            "WHERE hour_start BETWEEN ? AND ? ORDER BY hour_start", (first, last)))
        channels: dict[str, list[HourRange]] = {}
        for channel, *row in self._db.execute(
                "SELECT channel, hour_start, samples, low, high, total FROM listener_channel_samples "
                "WHERE hour_start BETWEEN ? AND ? ORDER BY channel, hour_start", (first, last)):
            channels.setdefault(channel, []).append(HourRange(*row))
        return ListenerHours(station, {channel: tuple(rows) for channel, rows in channels.items()})


class ListenerSampler:
    """Samples once a period, after every listening tab has had time to report."""

    def __init__(self) -> None:
        self._ready_at: float | None = None

    def tick(self, tally: ListenerTally, limits: ListenerLimits | None, channels: Iterable[str],
             now: float) -> int:
        """Sample if due and return the seconds until the next tick."""
        if limits is None:
            self._ready_at = None
            return LISTENER_REPORT_SECONDS_MIN
        if self._ready_at is None:
            # After a restart, or when counting turns on, tabs arrive one report
            # at a time. A sample before each had its chance would read low.
            self._ready_at = now + limits.period * PERIODS_BEFORE_GONE
        if now >= self._ready_at:
            tally.sample(now=now, period=limits.period, channels=channels)
        return limits.period
