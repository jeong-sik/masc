"""Operator-only listener counts.

A receiver tab reports its own listening state on the period the station sets.
The tab key stays in memory only while that tab keeps reporting. The store
keeps hourly listening time and the hourly peak, never a key, an address or a
name.
"""

from __future__ import annotations

from collections.abc import Callable, Mapping
from contextlib import AbstractContextManager
from dataclasses import dataclass
from enum import StrEnum
import re
import sqlite3

SECONDS_PER_HOUR = 3600
# Browsers may run a hidden tab's timer late. One late report keeps the tab in
# the count; a second missed report takes it out.
REPORTS_MISSED_BEFORE_GONE = 2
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
class _Heard:
    state: Listening
    at: float


def hour_start(at: float) -> int:
    return int(at // SECONDS_PER_HOUR) * SECONDS_PER_HOUR


def _flag(body: Mapping[str, object], key: str) -> bool:
    value = body.get(key)
    if type(value) is not bool:
        raise ValueError(f"{key} must be a boolean")
    return value


def parse_report(body: Mapping[str, object], channel: Callable[[str], str]) -> ListenerReport:
    """Read one tab report. `channel` resolves an enabled channel or raises ValueError."""
    if set(body) != REPORT_KEYS:
        raise ValueError("A listener report needs exactly: " + ", ".join(sorted(REPORT_KEYS)))
    receiver = body["receiver"]
    if not isinstance(receiver, str) or not RECEIVER_KEY_RE.fullmatch(receiver):
        raise ValueError("receiver must be 22 URL-safe characters")
    raw_channel = body["channel"]
    if not isinstance(raw_channel, str):
        raise ValueError("channel must be a string")
    raw_source = body["source"]
    if not isinstance(raw_source, str):
        raise ValueError("source must be a string")
    state = Listening(
        channel=channel(raw_channel),
        hidden=_flag(body, "hidden"),
        apple=_flag(body, "apple"),
        source=ReceiverSource(raw_source),
    )
    return ListenerReport(receiver, state if _flag(body, "listening") else None)


class ListenerTally:
    def __init__(self, db: sqlite3.Connection, transaction: Callable[[], AbstractContextManager[None]]):
        self._db = db
        self._transaction = transaction
        self._tabs: dict[str, _Heard] = {}

    def _audible(self, now: float, period: int) -> dict[str, _Heard]:
        # A tab that stopped reporting left at an unknown time. Its last
        # stretch is not added; the count is short by at most that stretch.
        oldest = now - period * REPORTS_MISSED_BEFORE_GONE
        return {key: heard for key, heard in self._tabs.items() if heard.at >= oldest}

    def report(self, report: ListenerReport, *, now: float, period: int) -> None:
        """Add the time since this tab's previous report to the state it reported then."""
        tabs = self._audible(now, period)
        prior = tabs.pop(report.receiver, None)
        if report.state is not None:
            tabs[report.receiver] = _Heard(report.state, now)
        hour = hour_start(now)
        # Write before keeping the new state, so a failed write leaves the
        # previous report in place and the next report counts the whole stretch.
        with self._transaction():
            # A wall clock that moved back has no stretch to add.
            if prior is not None and now > prior.at:
                self._add_seconds(prior.state, hour, now - prior.at)
            if report.state is not None:
                same = sum(1 for heard in tabs.values() if heard.state.channel == report.state.channel)
                self._raise_peak(report.state.channel, hour, same)
        self._tabs = tabs

    def counts(self, *, now: float, period: int) -> ListenerCounts:
        self._tabs = self._audible(now, period)
        states = [heard.state for heard in self._tabs.values()]
        return ListenerCounts(
            listening=len(states),
            hidden=sum(1 for s in states if s.hidden),
            apple=sum(1 for s in states if s.apple),
            station=sum(1 for s in states if s.source is ReceiverSource.STATION),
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

    def _raise_peak(self, channel: str, hour: int, listening: int) -> None:
        self._db.execute(
            """
            INSERT INTO listener_peaks(channel, hour_start, listening) VALUES(?, ?, ?)
            ON CONFLICT(channel, hour_start) DO UPDATE SET listening = max(listening, excluded.listening)
            """,
            (channel, hour, listening),
        )
