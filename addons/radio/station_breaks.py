"""Ready station announcements and explicitly cleared musical interludes.

The library contains station material only. Presenter and guest lines still
come from their live calls. Nothing here searches the ordinary song catalog.
"""

from __future__ import annotations

from collections import Counter
from collections.abc import Callable, Collection, Iterable, Iterator, Sequence
from dataclasses import dataclass, field, replace
from datetime import datetime
from functools import cached_property
import hashlib
import json
import math
from pathlib import Path
import re
import secrets
import shutil
from typing import TYPE_CHECKING

from models import AIR_TICK_SECONDS, plain, read_private_file, scheduled_minute, slug, spoken
from spot_mix import probe_audio_duration
from voice import HandoverTone, MAX_MP3_BYTES, _atomic_write_mp3, voice_stamp


if TYPE_CHECKING:
    from models import ChannelConfig, StationConfig
    from script_desk import ScriptDesk
    from store import RadioStore


def timed_slot(minutes: tuple[int, ...], now: float, tz, window: int) -> int | None:
    """When the current station window began."""
    second = math.floor(now)
    day = datetime.fromtimestamp(second, tz).date()
    slot = max((scheduled_minute(m, second, day, tz, following=False) for m in minutes), default=None)
    return slot if slot is not None and second - slot < window else None


@dataclass(frozen=True, slots=True)
class StationRoom:
    """A whole campaign or report must also leave airtime for unrecorded copy."""
    material: float | None
    notice: float | None


class StationTiming:
    """Both the break selector and music handoff use the engine's script and queue reservations."""
    store: RadioStore
    scripts: ScriptDesk

    def _booking_room(self, ch: ChannelConfig, now: float, slot_end: int, *, queued: bool,
                      skipped: Sequence[str] = (), panel_lead: float | None = None) -> StationRoom:
        """Reserve queued airtime once before applying the independent panel limit.

        The panel lead already accounts for its queue and handover. A short ID
        can cover the recording wait. A booking or report must leave the
        approved copy enough time to follow the queue.
        """
        end = slot_end if ch.shows else math.inf
        approved = min(end, self.scripts.fill_deadline(ch.id, now))
        reserved = self.store.reserved_seconds(ch.id, excluding=skipped) if queued and approved < math.inf else 0
        room = approved - now - reserved
        if panel_lead is not None:
            return StationRoom(min(room, panel_lead), panel_lead)
        return StationRoom(None if room == math.inf else room,
                           None if end == math.inf else end - now - reserved)


class StationService:
    """Read each piece of station history at most once per selection.

    The shadow, a preview and the actual start each make their own selection.
    A start must see any play recorded since the preview.
    """

    def __init__(self, store: RadioStore, channel: str, station: StationConfig, now: float):
        self._store = store
        self._channel = channel
        self._station = station
        self._now = now

    @cached_property
    def slot(self) -> int | None:
        st = self._station
        if not st.timed_minutes:
            return None
        return timed_slot(st.timed_minutes, self._now, st.tz(), st.timed_window_seconds)

    @cached_property
    def following(self) -> int | None:
        st = self._station
        if not st.timed_minutes:
            return None
        return next_timed_minute(st.timed_minutes, self._now, st.tz())

    @cached_property
    def served(self) -> float | None:
        window = None
        if self.slot is not None:
            st = self._station
            end = self.slot + st.timed_window_seconds
            # Real minutes can be closer than the wall schedule at a DST jump.
            following = self.following
            window = (self.slot, min(end, following) if following is not None else end)
        return self._store.last_station_slot(self._channel, window=window)

    @cached_property
    def recent(self) -> dict[str, float]:
        return self._store.recent_timed_starts(self._channel, self._now - self._station.timed_rest_seconds)

    def bookings(self, reel: StationBreaks) -> Iterator[Booking]:
        st = self._station
        return reel.bookings(self._channel, self._now, st.tz(), st.timed_window_seconds)

    def playable(self, reel: StationBreaks, remaining: float | None, *, observe: bool = False) -> Iterator[Booking]:
        return reel.playable_bookings(self.bookings(reel), station_slot=self.slot, remaining=remaining,
                                      last_slot=self.served, recent=self.recent, observe=observe)

    @property
    def open(self) -> bool:
        return self.slot is not None and (self.served is None or self.served < self.slot)


def next_timed_minute(minutes: tuple[int, ...], now: float, tz) -> int | None:
    """The next station minute, whether or not a campaign is available."""
    second = math.floor(now)
    day = datetime.fromtimestamp(second, tz).date()
    return min((scheduled_minute(m, second, day, tz, following=True) for m in minutes), default=None)


def _instant(value: str) -> float:
    if not isinstance(value, str):
        raise ValueError("Use an ISO 8601 date and time with an offset")
    at = datetime.fromisoformat(value)
    if at.tzinfo is None:
        raise ValueError("A start or end timestamp needs a UTC offset")
    return at.timestamp()


@dataclass(frozen=True)
class Rotation:
    """Calendar eligibility uses station-local months and absolute campaign limits."""
    kind: str = "bumper"
    months: tuple[int, ...] = ()
    channels: tuple[str, ...] = ()
    start: float | None = None
    end: float | None = None
    minute: int | None = None
    # The supplied offsets can express instants outside the station's
    # representable years. They are display metadata, never playout rules.
    start_label: str | None = field(default=None, compare=False, repr=False)
    end_label: str | None = field(default=None, compare=False, repr=False)

    @classmethod
    def parse(cls, row: dict, *, rendered: bool = False):
        common = {"kind", "title", "notice", "channels", "months", "starts_at", "ends_at", "minute"}
        fields = {"sha256", "seconds", "music_after", "original_sha256"} if rendered else {
            "mood", "original_sha256", "station_owned", "excerpt_seconds",
        }
        if set(row) - common - fields:
            raise ValueError("Unknown station calendar field")
        kind = row.get("kind")
        if kind not in ("bumper", "promo", "original", "ad", "campaign"):
            raise ValueError("Unsupported station material")
        months, channels = row.get("months", []), row.get("channels", [])
        if (not isinstance(months, list) or any(type(m) is not int or not 1 <= m <= 12 for m in months)
                or ("months" in row and not months)):
            raise ValueError("Specify the months from 1 to 12")
        if not isinstance(channels, list) or ("channels" in row and not channels):
            raise ValueError("An explicit channel list must not be empty")
        targets = tuple(slug(name, "channel") for name in channels)
        start = _instant(row["starts_at"]) if "starts_at" in row else None
        end = _instant(row["ends_at"]) if "ends_at" in row else None
        if "minute" in row and row["minute"] is None:
            raise ValueError("Use a minute number")
        if start is not None and end is not None and start >= end:
            raise ValueError("An end time must be later than the start")
        minute = row.get("minute")
        if kind in ("ad", "campaign"):
            if type(minute) is not int or not 0 <= minute < 60:
                raise ValueError("A campaign or ad needs an hourly minute")
            if start is None or end is None:
                raise ValueError("A campaign or ad needs explicit start and end timestamps")
        elif minute is not None:
            raise ValueError("Only campaign and ad spots have an hourly minute")
        return cls(kind, tuple(months), targets, start, end, minute,
                   start_label=row.get("starts_at"), end_label=row.get("ends_at"))

    @property
    def evergreen_notice(self) -> bool:
        return (self.kind in ("bumper", "promo") and self.start is None and self.end is None
                and not self.months and not self.channels)

    def eligible(self, channel: str, now: float, tz, seconds: float) -> bool:
        if self.channels and channel not in self.channels:
            return False
        if self.start is not None and now < self.start:
            return False
        end = now + seconds
        if self.end is not None and (now >= self.end or end > self.end):
            return False
        if not self.months:
            return True

        # Calendar changes in ZoneInfo occur at whole seconds. The occupied
        # seconds of [now, end) are floor(now) through ceil(end) - 1.
        # Feeding a fractional timestamp to datetime could round into tomorrow.
        first = datetime.fromtimestamp(math.floor(now), tz)
        if first.month not in self.months:
            return False
        last = datetime.fromtimestamp(math.ceil(end) - 1, tz)
        if last.month not in self.months:
            return False
        # A full year covers every possible month, including on long replays.
        span = (last.year - first.year) * 12 + last.month - first.month
        for offset in range(1, min(span, 12)):
            if (first.month - 1 + offset) % 12 + 1 not in self.months:
                return False
        return True

    def due_at(self, now: float, tz, window: int) -> int | None:
        """The slot this rule's minute opened, while its window of `window` seconds is open."""
        if self.minute is None:
            return None
        # Use the same whole second for the local minute and the slot key.
        second = math.floor(now)
        day = datetime.fromtimestamp(second, tz).date()
        slot = scheduled_minute(self.minute, second, day, tz, following=False)
        if second - slot >= window:
            return None
        # A late handoff cannot backdate an ad into the previous campaign.
        if self.start is not None and slot < self.start:
            return None
        scheduled = datetime.fromtimestamp(slot, tz)
        if scheduled.minute != self.minute or (self.months and scheduled.month not in self.months):
            return None
        return slot


@dataclass(frozen=True)
class StationClip:
    title: str
    notice: str
    filename: str
    duration: float
    music_after: float | None
    rotation: Rotation = Rotation()
    original_sha256: str | None = None


@dataclass(frozen=True, slots=True)
class Booking:
    slot: int
    clip: StationClip

    def due(self, *, remaining: float | None, last_slot: float | None, recent: Collection[str]) -> bool:
        return ((last_slot is None or self.slot > last_slot)
                and (remaining is None or self.clip.duration <= remaining)
                and self.clip.filename not in recent)


@dataclass(frozen=True)
class TimedOpening:
    earliest: float
    slot: float
    spot: StationClip
    programme_end: float
    window: int

    def reachable(self, channel: str, at: float, tz) -> bool:
        return at < self.earliest or (
            self.spot.rotation.due_at(at, tz, self.window) == self.slot
            and at + self.spot.duration <= self.programme_end
            and self.spot.rotation.eligible(channel, at, tz, self.spot.duration)
        )


@dataclass(frozen=True)
class PreparedBreak:
    after: str
    boundary: float
    programme: str
    clip: StationClip
    timezone: str
    pending_request: bool
    repeat_break_music: bool
    notice_repeat_seconds: int = 0
    segment_id: str = field(default_factory=lambda: secrets.token_hex(32))
    reading: bool = False
    station_revision: str = ""


class StationBreaks:
    def __init__(self, root: Path, clips: list[StationClip], *, masters: Path | None = None):
        self.root = root
        self.masters = masters
        self.by_filename = {c.filename: c for c in clips}
        self.verified = {c.filename: voice_stamp(root, c.filename) for c in clips}

        self.short = [c for c in clips if c.music_after is None]
        self.music = [c for c in clips if c.music_after is not None]
        self._hourly = tuple(c for c in self.short if c.rotation.minute is not None)
        if not self.short or not self.music:
            raise ValueError("Provide both station notices and announced music")
        self.recent: dict[tuple[str, bool], list[str]] = {}
        # One entry per ordinary notice, oldest start first. Timed slots
        # and music retain their own selection rules.
        self.notice_order: dict[str, dict[str, None]] = {}
        self.restore_notices: Callable[[str], tuple[dict[str, None], bool]] | None = None
        self._retry_notices: set[str] = set()
        # A reel replacement also withdraws all its unplayed hints.
        self.upcoming: dict[str, PreparedBreak] = {}
        self.suspended = False

    @property
    def library(self) -> set[str]:
        return {c.filename for c in self.short + self.music}

    def cached(self, filename: str) -> bool:
        """Check the verified playout file without reading a master or repairing the cache."""
        stamp = voice_stamp(self.root, filename)
        return bool(stamp and stamp == self.verified.get(filename))

    def _master(self, filename: str) -> bytes | None:
        if self.masters is None:
            return None
        digest = filename.removeprefix("station-").removesuffix(".mp3")
        try:
            audio = read_private_file(self.masters / f"{digest}.mp3", max_bytes=MAX_MP3_BYTES)
            return audio if audio and hashlib.sha256(audio).hexdigest() == digest else None
        except (OSError, ValueError):
            return None

    def can_supply(self, filename: str) -> bool:
        """The off-air forecast can check recoverability but cannot write the playback cache."""
        return filename in self.verified and (self.cached(filename) or self._master(filename) is not None)

    def available(self, filename: str) -> bool:
        if filename.startswith(HandoverTone.PREFIX):
            return HandoverTone.available(self.root, filename)
        if filename not in self.verified:
            return False
        if self.cached(filename):
            return True
        audio = self._master(filename)
        if audio is None:
            return False
        try:
            _atomic_write_mp3(self.root / filename, audio)
            self.verified[filename] = voice_stamp(self.root, filename)
            return self.verified[filename] is not None
        except (OSError, ValueError):
            return False

    def ready(self) -> bool:
        return all(any(self.available(c.filename) for c in group) for group in (self.short, self.music))

    def permits_playing(self, segment: dict, tz) -> bool:
        clip = self.by_filename.get(segment["audio_file"])
        if not clip or (self.suspended and not clip.rotation.evergreen_notice):
            return False
        return clip.rotation.eligible(segment["channel"], segment["started_at"], tz,
                                      segment["ends_at"] - segment["started_at"])

    def scheduled(self, channel: str, now: float, tz, *, music: bool) -> Iterator[StationClip]:
        """Calendar and suspension checks only. The caller decides whether a cache repair is allowed."""
        for clip in self.music if music else self.short:
            if self.suspended and (music or not clip.rotation.evergreen_notice):
                continue
            if clip.rotation.eligible(channel, now, tz, clip.duration):
                yield clip

    def eligible(self, channel: str, now: float, tz) -> Iterator[StationClip]:
        for music in (False, True):
            for clip in self.scheduled(channel, now, tz, music=music):
                if self.available(clip.filename):
                    yield clip

    def bookings(self, channel: str, now: float, tz, window: int) -> Iterator[Booking]:
        """Open campaigns in reel order, including stations with only per-clip minutes."""
        if not self.suspended:
            for clip in self._hourly:
                slot = clip.rotation.due_at(now, tz, window)
                if slot is not None and clip.rotation.eligible(channel, now, tz, clip.duration):
                    yield Booking(slot, clip)

    def playable_bookings(self, bookings: Iterable[Booking], *, station_slot: int | None,
                          remaining: float | None, last_slot: float | None, recent: Collection[str],
                          observe: bool = False) -> Iterator[Booking]:
        """Rotate within the first playable minute, keeping reel order on ties.

        Playing a later individual booking first would fence out all earlier
        minutes. In a station window every start serves that single window,
        even when a clock change has left two physical minutes open.
        """
        supply = self.can_supply if observe else self.available
        due = (b for b in bookings if b.due(remaining=remaining, last_slot=last_slot, recent=recent))
        ordered = sorted(due, key=lambda b: b.slot) if station_slot is None else due
        first = None
        for booking in ordered:
            if first is not None and booking.slot != first:
                return
            if supply(booking.clip.filename):
                if station_slot is None:
                    first = booking.slot
                yield booking

    def choose_spot(self, channel: str, spots: Iterable[Booking],
                    preferred: StationClip | None = None) -> StationClip | None:
        valid = [booking.clip for booking in spots]
        return self._rotate(channel, False, valid, preferred) if valid else None

    def notices(self, channel: str, now: float, tz, *, remaining: float | None = None,
                recent: Collection[str] | None = None, opening: TimedOpening | None = None,
                allow_cut: bool = False, observe: bool = False) -> Iterator[StationClip]:
        """Whole notices first. Only at a programme cut may the shortest evergreen ID be shortened."""
        supply = self.can_supply if observe else self.available
        shortest = None
        found = False
        for clip in self.scheduled(channel, now, tz, music=False):
            if clip.rotation.minute is not None or (recent and clip.filename in recent):
                continue
            if opening and not opening.reachable(channel, now + clip.duration, tz):
                continue
            if remaining is None or clip.duration <= remaining:
                if supply(clip.filename):
                    found = True
                    yield clip
            elif (allow_cut and not found and clip.rotation.evergreen_notice
                  and (shortest is None or clip.duration < shortest.duration) and supply(clip.filename)):
                shortest = clip
        if not found and shortest is not None:
            yield shortest

    def next_timed_at(self, channel: str, after: float, tz, window: int, *,
                      until: float | None = None) -> int | None:
        """Find the next opening. A bounded forecast also covers a calendar change before its deadline."""
        if self.suspended or not self._hourly:
            return None
        second = math.floor(after)
        day = datetime.fromtimestamp(second, tz).date()
        earliest = None
        for clip in self._hourly:
            rule = clip.rotation
            if rule.minute is None or (rule.channels and channel not in rule.channels):
                continue
            slot = scheduled_minute(rule.minute, second, day, tz, following=True)
            if rule.start is not None and slot < rule.start:
                if until is None or rule.start >= until:
                    continue
                # Start is inclusive, including an exact whole-minute boundary.
                prior = math.ceil(rule.start) - 1
                slot = scheduled_minute(rule.minute, prior, datetime.fromtimestamp(prior, tz).date(), tz,
                                        following=True)
            while (until is None or slot < until) and (earliest is None or slot < earliest):
                if rule.end is not None and slot + clip.duration > rule.end:
                    break
                if rule.due_at(slot, tz, window) == slot and rule.eligible(channel, slot, tz, clip.duration):
                    earliest = slot
                    break
                if until is None:
                    break
                slot = scheduled_minute(rule.minute, slot, datetime.fromtimestamp(slot, tz).date(), tz,
                                        following=True)
        return earliest

    def status(self, channel: str, now: float, tz) -> dict:
        local = datetime.fromtimestamp(now, tz)
        clips = list(self.eligible(channel, now, tz))
        counts = Counter(c.rotation.kind for c in clips)
        return {
            "month": local.strftime("%Y-%m"),
            "eligible": dict(counts),
            "ready": (not self.suspended and any(c.music_after is not None for c in clips)
                      and any(c.rotation.minute is None and c.music_after is None for c in clips)),
            "update_error": self.suspended,
            "expires_at": min((c.rotation.end for c in clips if c.rotation.end is not None), default=None),
        }

    def _notices(self, channel: str, *, retry: bool = False) -> dict[str, None]:
        # Pop-up channels may first appear long after a reel was loaded.
        # Retry at the actual selection and start, never on each preview.
        if self.restore_notices and (channel not in self.notice_order or (retry and channel in self._retry_notices)):
            order, restored = self.restore_notices(channel)
            if restored:
                self._retry_notices.discard(channel)
                self.notice_order[channel] = order
            else:
                self._retry_notices.add(channel)
                self.notice_order.setdefault(channel, order)
        return self.notice_order.setdefault(channel, {})

    def choose_notice(self, channel: str, valid: list[StationClip], preferred: StationClip | None = None,
                      *, for_start: bool = False) -> StationClip | None:
        if not valid:
            return None
        order = self._notices(channel, retry=for_start)
        choices = [c for c in valid if c.filename not in order]
        if not choices:
            # Keep variety after the first pass without immediately
            # repeating either member of a two-clip reel.
            by_name = {c.filename: c for c in valid}
            oldest = [by_name[name] for name in order if name in by_name]
            choices = oldest[:2] if len(oldest) > 2 else oldest[:1]
        return preferred if preferred in choices else secrets.choice(choices)

    def select(self, channel: str, *, music: bool, remaining: float | None,
               now: float, tz, preferred: StationClip | None = None,
               recent_notices: set[str] | None = None,
               played_at: Callable[[float], frozenset[str]] | None = None, held: frozenset[str] | None = None,
               opening: TimedOpening | None = None, for_start: bool = False) -> StationClip | None:
        if not music:
            valid = list(self.notices(channel, now, tz, remaining=remaining, recent=recent_notices,
                                      opening=opening, allow_cut=True))
            return self.choose_notice(channel, valid, preferred, for_start=for_start)
        valid = []
        for clip in self.scheduled(channel, now, tz, music=True):
            if clip.rotation.minute is not None or (remaining is not None and clip.duration > remaining):
                continue
            if opening and not opening.reachable(channel, now + clip.duration, tz):
                continue
            if held and clip.original_sha256 in held:
                continue
            if not self.available(clip.filename):
                continue
            if played_at:
                # The first note can cross midnight or the end of a cooldown.
                played = played_at(now + clip.music_after)
                if clip.filename in played or clip.original_sha256 in played:
                    continue
            valid.append(clip)
        return self._rotate(channel, True, valid, preferred) if valid else None

    def _rotate(self, channel: str, music: bool, valid: list[StationClip],
                preferred: StationClip | None) -> StationClip:
        history = self.recent.get((channel, music), [])
        # Leaving a single candidate turns every small monthly selection
        # into the same repeating sequence. Keep two choices when possible.
        window = min(8, max(1, len(valid) - 2))
        pool = {c.filename for c in valid}
        recent = [name for name in history if name in pool][-window:]
        choices = [c for c in valid if c.filename not in recent] or valid
        return preferred if preferred in choices else secrets.choice(choices)

    def chapter_ad(self, channel: str, now: float, tz, *, fits: Callable[[StationClip], bool],
                   order: Callable[[str, list[str]], dict[str, None]]) -> StationClip | None:
        """The ad that has waited longest here, whatever its minute (RFC #60115 §3.1).

        One that never aired comes first, in reel order. `order` lists the files
        that aired, longest ago first, on the hour or between chapters alike.
        """
        ads = [c for c in self.eligible(channel, now, tz) if c.rotation.kind == "ad" and fits(c)]
        if not ads:
            return None
        aired = {name: turn for turn, name in enumerate(order(channel, [c.filename for c in ads]))}
        return min(ads, key=lambda c: aired.get(c.filename, -1))

    def missed_opening(self, report: StationClip, *, channel: str, now: float, tz, window: int, rest: int,
                       remaining: float | None, last_slot: float | None,
                       recent_timed: dict[str, float]) -> TimedOpening | None:
        """Return the next opening a report would miss. The normal rotation still picks each clip."""
        after = now + report.duration + AIR_TICK_SECONDS
        end = now + remaining if remaining is not None else math.inf
        # Inspect each spot once per crossed minute, not once per potential
        # bridge. A rest can also end inside an already open slot.
        edges = [now, *range((math.floor(now / 60) + 1) * 60, math.floor(after) + 1, 60)]
        target = None
        for spot in self.short:
            rule = spot.rotation
            if rule.minute is None:
                continue
            rested = recent_timed.get(spot.filename, -math.inf) + rest
            for edge in edges:
                first = max(edge, rested)
                if first > after:
                    break
                slot = rule.due_at(first, tz, window)
                if (slot is None or (last_slot is not None and slot <= last_slot)
                        or first + spot.duration > end or not rule.eligible(channel, first, tz, spot.duration)):
                    continue
                opening = TimedOpening(first, slot, spot, end, window)
                if opening.reachable(channel, after, tz):
                    break
                if (target is None or first < target.earliest) and self.can_supply(spot.filename):
                    target = opening
                break
        return target

    def fit_handover(self, clip: StationClip | None, tone: HandoverTone, channel: str, station: str,
                     now: float, end: int, tz) -> StationClip | None:
        """Replace only an ID that would be cut. Keep whole notices and deliberate rests."""
        remaining = end - now
        if remaining <= 0:
            return clip
        if clip is None:
            # The repeat limit can hide every ID. Do not fill a deliberate
            # rest when a complete notice would have fitted here.
            if not any(c.rotation.evergreen_notice for c in self.short):
                return None
            candidate = self.select(channel, music=False, remaining=remaining, now=now, tz=tz)
        else:
            candidate = clip
        if (not candidate or candidate.duration <= remaining or candidate.music_after is not None
                or not candidate.rotation.evergreen_notice):
            return clip
        cue = tone.excerpt(remaining)
        filename = tone.publish(self.root, cue.audio)
        if not filename:
            # Leave the slot open for a retry. Reverting to speech here
            # would present the very first words and cut the sentence.
            return None
        return StationClip(station, "", filename, cue.duration, None, Rotation("handover", end=end))

    def started(self, channel: str, clip: StationClip):
        if clip.music_after is None and clip.rotation.minute is None and clip.filename in self.by_filename:
            order = self._notices(channel, retry=True)
            order.pop(clip.filename, None)
            order[clip.filename] = None
        history = self.recent.setdefault((channel, clip.music_after is not None), [])
        history.append(clip.filename)
        del history[:-8]


def check_timed_minute(rule: Rotation, timed_minutes: tuple[int, ...]) -> None:
    """With booked windows, a campaign or ad must air at one of them. Empty books none."""
    if timed_minutes and rule.minute is not None and rule.minute not in timed_minutes:
        raise ValueError("A campaign or ad must air at one of the station's timed_minutes")


def load_breaks(data_dir: Path | None, audio_dir: Path, *, timed_minutes: tuple[int, ...],
                measurements: dict[str, float] | None = None,
                ffmpeg: str | None = None) -> StationBreaks | None:
    if data_dir is None:
        return None
    index = data_dir / "station-breaks.json"
    try:
        raw = read_private_file(index)
    except FileNotFoundError:
        return None
    return load_breaks_document(
        json.loads(raw), data_dir, audio_dir, timed_minutes=timed_minutes, measurements=measurements, ffmpeg=ffmpeg,
    )


def load_breaks_document(doc: dict, data_dir: Path, audio_dir: Path, *, timed_minutes: tuple[int, ...],
                         measurements: dict[str, float] | None = None,
                         ffmpeg: str | None = None) -> StationBreaks:
    """Validate and materialize a single snapshot for the worker or offline editor.

    With `timed_minutes`, every campaign and ad must air at one of them. Empty
    means the station books no windows, and each clip keeps its own minute.
    """
    if (not isinstance(doc, dict) or type(doc.get("version")) is not int
            or doc["version"] not in (1, 2) or not isinstance(doc.get("clips"), list)):
        raise ValueError("Invalid station-breaks.json")
    clips: list[StationClip] = []
    seen = set()
    for row in doc["clips"]:
        if not isinstance(row, dict):
            raise ValueError("Invalid station break entry")
        if doc["version"] == 1 and set(row) - {"title", "notice", "seconds", "music_after", "sha256"}:
            raise ValueError("A dated or targeted station clip requires calendar version 2")
        digest = row.get("sha256")
        if not isinstance(digest, str) or not re.fullmatch(r"[a-f0-9]{64}", digest) or digest in seen:
            raise ValueError("Invalid or repeated station break digest")
        seen.add(digest)
        duration = row.get("seconds")
        offset = row.get("music_after")
        if type(duration) not in (int, float) or not math.isfinite(duration) or duration <= 0:
            raise ValueError("Missing station break duration")
        if offset is not None and (type(offset) not in (int, float) or not 0 < offset < duration):
            raise ValueError("Station music needs a spoken introduction")
        policy = (Rotation.parse(row, rendered=True) if doc["version"] == 2
                  else Rotation("original" if offset is not None else "bumper"))
        if (policy.kind == "original") != (offset is not None):
            raise ValueError("Only an introduced original may contain music")
        check_timed_minute(policy, timed_minutes)
        source = row.get("original_sha256")
        if "original_sha256" in row and (
            offset is None or not isinstance(source, str) or not re.fullmatch(r"[a-f0-9]{64}", source)
        ):
            raise ValueError("Expected an original recording digest for introduced music")
        clip = StationClip(plain(row.get("title"), 120), spoken(row.get("notice"), 480),
                           f"station-{digest}.mp3", duration, offset, policy, source)
        audio = read_private_file(data_dir / "station-breaks" / f"{digest}.mp3", max_bytes=MAX_MP3_BYTES)
        if not audio or hashlib.sha256(audio).hexdigest() != digest:
            raise ValueError("Station recording differs from its prepared audio")
        target = audio_dir / clip.filename
        if voice_stamp(audio_dir, clip.filename) is None or read_private_file(target, max_bytes=MAX_MP3_BYTES) != audio:
            _atomic_write_mp3(target, audio)
        # Only a previously measured, content-addressed file can skip the external
        # probe. Check the master and playback copy on every load, including restart.
        length = (measurements or {}).get(clip.filename)
        if (type(length) not in (int, float) or not 0 < length <= duration + 0.05
                or abs(duration - length) > 0.05 or (offset is not None and offset >= length)):
            length = probe_audio_duration(ffmpeg or shutil.which("ffmpeg") or "ffmpeg", target)
        if (length is None or not math.isfinite(length) or length <= 0
                or abs(duration - length) > 0.05 or (offset is not None and offset >= length)):
            raise ValueError("Station break duration differs from the audio")
        clips.append(replace(clip, duration=length))
    if not any(c.rotation.evergreen_notice for c in clips):
        raise ValueError("Provide at least one evergreen station notice for every channel")
    return StationBreaks(audio_dir, clips, masters=data_dir / "station-breaks")
