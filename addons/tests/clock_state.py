"""Independent reference for archive decisions and isolated broadcast tests.

Stage 1 of the radio core RFC (#60381 §3.5). Scheduled occurrences are
independent of Python's before_panel setting (§6.1). The queue head reflects
the presenter's current private wait and the items _next_air would discard.
"""
from __future__ import annotations

from collections.abc import Iterator, Mapping
from contextlib import contextmanager
from dataclasses import dataclass, fields
from enum import StrEnum
from functools import cache
import math
from pathlib import Path
import tomllib
from types import MappingProxyType
from typing import TYPE_CHECKING, NamedTuple

import panel_fill
from models import PanelQueue, PlaybackMode, PlayPurpose, QueueRemoval, ReportUse, SegmentKind, SlotFormat, SegmentStatus
from song_rotation import original_history
from station_breaks import StationService
from voice import voice_stamp

if TYPE_CHECKING:
    from air import AirEngine
    from models import ChannelConfig, StationConfig, ShowSlot
    from station_breaks import Booking, StationBreaks, StationRoom
    from store import RadioStore


class Regime(StrEnum):
    LIVE = "live"
    HELD = "held"
    OFF = "off"


class Slot(StrEnum):
    HOSTED = "hosted"
    READING = "reading"
    HOSTLESS = "hostless"


class Head(StrEnum):
    NONE = "none"
    READY = "ready"
    CONTINUES = "continues"


class Panel(StrEnum):
    NONE = "none"
    WAITING = "waiting"
    ANSWER_READY = "answer_ready"
    PICKUP = "pickup"


class Air(StrEnum):
    NOTHING = "nothing"
    AMBIENCE = "ambience"
    OPENING = "opening"
    QUEUE = "queue"
    PANEL = "panel"
    SONG = "song"
    TIMED = "timed"
    NEWS = "news"
    READING = "reading"
    REPORT = "report"


class Action(StrEnum):
    CONTINUE = "continue"
    STOP = "stop"
    SILENCE = "silence"
    AMBIENCE = "ambience"
    OPENING = "opening"
    TIMED = "timed"
    QUEUE = "queue"
    PANEL = "panel"
    REPORT = "report"
    SONG = "song"
    NEWS = "news"
    READ = "read"


def _seconds(value: int | None, name: str) -> None:
    if value is not None and value < 0:
        raise ValueError(f"{name} is negative")


@dataclass(frozen=True, slots=True)
class Occurrence:
    """A timed window that is open now and has a clip due."""

    slot: int
    paid: bool

    def __post_init__(self) -> None:
        _seconds(self.slot, "occurrence.slot")


@dataclass(frozen=True, slots=True)
class World:
    """One channel at the moment the clock chooses. Lengths and `left` are whole seconds."""

    regime: Regime
    occurrence: Occurrence | None
    slot: Slot
    head: Head
    turn: bool
    panel: Panel
    air: Air
    left: int
    opening: int | None
    song: int | None
    news: int | None
    report: int | None
    part: int | None
    ambience: bool
    listener: bool

    def __post_init__(self) -> None:
        for name, value in (("left", self.left), ("opening", self.opening), ("song", self.song),
                            ("news", self.news), ("report", self.report), ("part", self.part)):
            _seconds(value, f"world.{name}")


@dataclass(frozen=True, slots=True)
class Request:
    served: int
    world: World

    def __post_init__(self) -> None:
        _seconds(self.served, "served")


def channel_names() -> dict[str, list[str]]:
    """Archived decision fields and values for the original interface."""
    return {
        "request": [f.name for f in fields(Request)],
        "world": [f.name for f in fields(World)],
        "occurrence": [f.name for f in fields(Occurrence)],
        "regime": [m.value for m in Regime],
        "slot": [m.value for m in Slot],
        "head": [m.value for m in Head],
        "panel": [m.value for m in Panel],
        "air": [m.value for m in Air],
        "action": [m.value for m in Action],
    }


@contextmanager
def observe_queue(store: RadioStore, channel: str) -> Iterator[tuple[frozenset[str], Iterator[dict]]]:
    """Read the reference queue and membership from one cut, before the real tick."""
    with store.transaction(snapshot=True):
        ids = frozenset(row["id"] for row in store.queued_ownership(channel))
        with store.playout_queue(channel) as segments:
            yield ids, segments


def whole(length: float, until: float) -> int:
    """A length in the model's whole seconds. It ends by the deadline there exactly when it does on air."""
    return min(math.ceil(length), math.floor(until)) if length <= until else math.ceil(length)


def elapsed(seg: dict, now: float) -> bool:
    """A segment whose end has passed is off the air, even before the tick finishes it."""
    return seg["ends_at"] is None or now >= seg["ends_at"]


@dataclass(frozen=True, slots=True)
class Material:
    kind: SegmentKind
    air: Air
    reading: str | None


@dataclass(frozen=True, slots=True)
class Classification:
    station: Mapping[str, Material]
    unlabelled: Mapping[SegmentKind, frozenset[Air]]


@cache
def _station_material() -> Classification:
    # Compare the same material table that the native reader embeds.
    with (Path(__file__).resolve().parents[1] / "radio" / "clock-material.toml").open("rb") as source:
        entries = tomllib.load(source)
    if entries.keys() != {"station", "unlabelled"}:
        raise ValueError("invalid clock material tables")
    result: dict[str, Material] = {}
    for name, row in entries["station"].items():
        if not isinstance(row, dict) or row.keys() - {"kind", "air", "reading", "material"}:
            raise ValueError(f"invalid clock material {name}")
        air = Air(row["air"])
        reading = row.get("reading")
        if reading is not None and (reading, air) not in (("unslotted", Air.TIMED), ("chapter", Air.SONG)):
            raise ValueError(f"invalid reading rule for {name}")
        tag = row.get("material")
        if ((air is Air.TIMED and tag not in ("id", "booking"))
                or (air is not Air.TIMED and tag is not None and (tag, air) != ("interlude", Air.SONG))):
            raise ValueError(f"invalid material for {name}")
        result[name] = Material(SegmentKind(row["kind"]), air, reading)
    unlabelled = {SegmentKind(k): frozenset(Air(a) for a in values)
                  for k, values in entries["unlabelled"].items()}
    return Classification(MappingProxyType(result), MappingProxyType(unlabelled))


def station_air(kind: SegmentKind, category: str, slot: float | None, purpose: PlayPurpose) -> Air:
    material = _station_material().station[category]
    if kind != material.kind:
        raise ValueError(f"unexpected segment kind for {category}")
    reading = material.reading
    if purpose is PlayPurpose.READING_BREAK:
        if reading != "chapter":
            raise ValueError(f"unexpected reading break {category}")
        return Air.READING
    return Air.READING if slot is None and reading == "unslotted" else material.air


class Playback(NamedTuple):
    air: Air
    station: str | None


def playing(air: AirEngine, seg: dict) -> Playback:
    """Keep the category that actually determined the recorded material."""
    play = air.store.station_play(seg["id"])
    result = _playing(air, seg, play)
    if play is None and result not in _station_material().unlabelled[seg["kind"]]:
        raise ValueError("segment kind disagrees with unlabelled material")
    return Playback(result, play[0] if play else None)


def _playing(air: AirEngine, seg: dict, play: tuple[str, float | None, PlayPurpose] | None) -> Air:
    store = air.store
    channel = seg["channel"]
    reading_intro = (store.get_meta(f"reading_song:{channel}") or "").split(":", 1)[0]
    if store.reading_play(seg["id"]) is not None or air._is_reading_song(seg) or seg["id"] == reading_intro:
        return Air.READING
    if play is not None:
        return station_air(seg["kind"], *play)
    if store.segment_news(seg["id"]) is not None or store.segment_roles([seg["id"]]).get(seg["id"]) == "newsroom":
        return Air.NEWS
    if seg["is_panel"]:
        return Air.PANEL
    if seg["kind"] == SegmentKind.TRACK:
        return Air.SONG
    if seg["kind"] == SegmentKind.SPOT and seg["is_fill"]:
        # After readings and station plays, a fill spot is a standby ID.
        # start_segment records the source when the segment acquires the channel.
        return Air.TIMED
    return Air.QUEUE


def action_of(started: Air) -> Action:
    match started:
        case Air.NOTHING:
            return Action.SILENCE
        case Air.AMBIENCE:
            return Action.AMBIENCE
        case Air.OPENING:
            return Action.OPENING
        case Air.QUEUE:
            return Action.QUEUE
        case Air.PANEL:
            return Action.PANEL
        case Air.SONG:
            return Action.SONG
        case Air.TIMED:
            return Action.TIMED
        case Air.NEWS:
            return Action.NEWS
        case Air.READING:
            return Action.READ
        case Air.REPORT:
            return Action.REPORT


class Choice(NamedTuple):
    action: Action
    started: Playback | None


def taken(air: AirEngine, before: dict | None, after: dict | None, now: float, queued: frozenset[str]) -> Choice:
    """What the Python clock did on this tick, from the segment at its decision point and after it.

    An item taken from the queue is the model's `queue`, or `panel` for a guest's reply,
    whatever it holds. Only what the station started itself is named by its content.
    """
    live = before is not None and not elapsed(before, now)
    if after is None:
        return Choice(Action.STOP if live else Action.SILENCE, None)
    if live and before is not None and after["id"] == before["id"]:
        return Choice(Action.CONTINUE, None)
    started = playing(air, after)
    if after["id"] in queued:
        return Choice(Action.PANEL if after["is_panel"] else Action.QUEUE, started)
    return Choice(action_of(started.air), started)


def _regime(air: AirEngine, ch: ChannelConfig, st: StationConfig, show: ShowSlot | None, now: float) -> Regime:
    if air.store.mode() != PlaybackMode.LIVE:
        return Regime.OFF
    if (air._stop_grace(air.store.stopped_at(ch.id), st, now)
            or (air.stage_active_fn is not None and air.stage_active_fn(ch.id, now))
            or (ch.shows and show is None)):
        return Regime.HELD
    return Regime.LIVE


def _listener(air: AirEngine, ch: ChannelConfig, st: StationConfig, slot_start: int,
              now: float, skipped: list[str]) -> bool:
    """The model gives earlier scripts only the hold measured from their original submission."""
    if air._rendering_request(ch, now):
        return True
    since = air._request_start(slot_start if ch.shows else 0, now, st.request_hold_seconds)
    return (air.store.has_pending_listener_request(ch.id, since=since, excluding=skipped)
            or air.scripts.has_reserved_request(ch.id, now, include_queued=True, submitted_since=since, for_fill=True,
                                               view=PanelQueue(tuple(skipped), observe=True)))


def _continues(air: AirEngine, seg: dict, now: float) -> bool:
    """The item follows what just aired: a song after its introduction, or an introduction after its song."""
    last = air.store.last_aired(seg["channel"], now)
    if last is None or last["status"] != SegmentStatus.FINISHED:
        return False
    if seg["kind"] == SegmentKind.TRACK:
        return air.store.intro_of(seg["id"]) == last["id"]
    return air.scripts.needs_previous_song(seg["id"])


def _chime_follows(air: AirEngine, ch: ChannelConfig, ended: dict | None, host: str | None,
                   slot_start: int, slot_end: int, now: float) -> bool:
    """`_start_reply_chime` would mark the end of a live question now."""
    cue = air.dialogue_chime
    return (cue is not None and ended is not None and host is not None
            and ended["kind"] == SegmentKind.VOICE and not ended["is_panel"] and ended["thread_id"]
            and ended["speaker"] == host and ended["started_at"] is not None
            and not (ch.shows and (ended["started_at"] < slot_start or now + cue.duration > slot_end))
            and air.store.pending_reply_for(ch.id, ended["id"], host)
            and air.store.get_segment(cue.segment_id(ended["id"])) is None)


def _candidate(air: AirEngine, ch: ChannelConfig, st: StationConfig, key: str | None, host: str | None,
               slot_start: int, slot_end: int, now: float, seg: dict, *,
               skipped: list[str], withdrawn: set[str]) -> tuple[Head, Panel, float | None, bool] | QueueRemoval:
    """Whether this item blocks or starts playout, or how it leaves the queue.

    A presenter's question asked of the panel in advance is not on air yet, so the
    panel stays `none` and the window is a deadline: the station fills what fits in
    it (RFC #60381 §3.5, §6.1). `waiting` is a question already on air.
    """
    window = None
    if host and key and seg["thread_id"] and not seg["is_panel"]:
        view = PanelQueue(tuple(skipped), frozenset(withdrawn), observe=True)
        panel = air._panel_window(ch, st, seg, host, key, now, slot_end, view=view)
        window = panel.seconds or None
        # Only an available fill or a deliberate wait for a resting
        # notice can keep the question private. With neither, the clock
        # starts the line or withdraws it and inspects the next item.
        if panel.wait and (panel_fill.can_cover(air, ch, st, now, key, slot_end, seg, panel.wait, view)
                           or air._review_waits_for_notice(ch, st, seg, now, panel.wait, observe=True)):
            return Head.NONE, Panel.NONE, window, True
    if removal := air.removal_at_cut(seg, ch, key, now, slot_end, slot_start):
        return removal
    head = Head.CONTINUES if _continues(air, seg, now) else Head.READY
    return head, Panel.ANSWER_READY if seg["is_panel"] else Panel.NONE, window, False


@dataclass(frozen=True, slots=True)
class _Booking:
    reel: StationBreaks
    slot: int | None
    bookings: tuple[Booking, ...]
    last: float | None
    recent: frozenset[str]
    remaining: float | None
    notice_remaining: float | None

    def occurrence(self, ch: ChannelConfig, st: StationConfig, now: float) -> Occurrence | None:
        """Check the files after releasing the queue snapshot. An ID cut to a handover is not a whole notice."""
        reel = self.reel
        candidates = reel.playable_bookings(self.bookings, station_slot=self.slot, remaining=self.remaining,
                                            last_slot=self.last, recent=self.recent, observe=True)
        first = next(candidates, None)
        if first is not None:
            return Occurrence(first.slot if self.slot is None else self.slot, True)
        if self.slot is None:
            return None
        notices = reel.notices(ch.id, now, st.tz(), remaining=self.notice_remaining, observe=True)
        return Occurrence(self.slot, False) if any(notices) else None


def _booking(air: AirEngine, *, service: StationService, bookings: tuple[Booking, ...],
             room: StationRoom) -> tuple[int, _Booking | None]:
    """Read the booking and the starts at the same cut (§3.5)."""
    slot, last = service.slot, service.served
    served = int(last) if last is not None else 0
    reel = air.breaks
    if (slot is None and not bookings) or reel is None or reel.suspended:
        return served, None
    return served, _Booking(reel, slot, bookings, last, frozenset(service.recent), room.material, room.notice)


def _song(air: AirEngine, ch: ChannelConfig, st: StationConfig, now: float, room: float) -> float | None:
    """A song the station can play now: its prepared reserve pick, else an original not aired today (RFC §4)."""
    pick = air.reserve.prepared.get(ch.id)
    if pick is not None and air.reserve.hint(air, ch.id, now) == pick.clip:
        return pick.clip.duration + pick.recording.seconds
    reel = air.breaks
    if reel is None or reel.suspended:
        return None
    # As in playout, a song has to be free at its first note. That can be a few seconds after its introduction starts.
    played_at = original_history(air.store, st, reel, ch.id, now, include_today=True,
                                 reserved=air.pending_music(ch.id, now))
    return min((clip.duration for clip in reel.scheduled(ch.id, now, st.tz(), music=True)
                if clip.music_after is not None and clip.duration <= room and reel.can_supply(clip.filename)
                and played_at(now + clip.music_after).isdisjoint((clip.filename, clip.original_sha256))), default=None)


def _part(air: AirEngine, ch: ChannelConfig, st: StationConfig, show: ShowSlot | None, slot_start: int,
          key: str | None, now: float) -> float | None:
    """The next reading unit with a playback copy: in a reading slot, or after the presenter's silence."""
    readings = air.readings
    if show is None or key is None or readings is None:
        return None
    if show.format is not SlotFormat.READING:
        last = air.store.last_presenter_output(ch.id, slot_start)
        if now - (slot_start if last is None else last) < st.reading_after_silence_seconds:
            return None
    cue = air._reading_cue(ch, readings.books, key, now)
    if cue is None or any(voice_stamp(air.store.audio_dir, piece.filename) is None for piece in cue.unit):
        return None
    return cue.unit_seconds


def _opening(air: AirEngine, ch: ChannelConfig, show: ShowSlot, host: str, slot_start: int, slot_end: int,
             now: float, head: dict | None) -> float | None:
    """The programme's opening music on its own first line, even if a prior programme still has items."""
    if head is not None and (head["speaker"] != host or head["is_panel"] or not air._voice_ready(head, observe=True)):
        return None
    cue = air.music.opening(ch, show, slot_start, slot_end, now, air._programme_tick_at.get(ch.id))
    return cue.seconds if cue else None


class Deadline(StrEnum):
    """Which end set `left` (RFC #60381 §3.1), for archive comparisons."""

    DAY_END = "day_end"
    SLOT_END = "slot_end"
    TIMED_MINUTE = "timed_minute"
    ANSWER_WINDOW = "answer_window"


@dataclass(frozen=True, slots=True)
class Reading:
    """The state the model is asked about, with what the analysis needs to name a difference."""

    served: int
    world: World
    # A presenter's question waits for the panel's answer before it airs (RFC §6.1, the report row).
    asked_ahead: bool
    # The station keeps the turn for a listener request past the model's hold (RFC §6.1).
    turn_held: bool
    # The end that set `world.left`.
    bound: Deadline
    queued: frozenset[str]
    before: dict | None


def world(air: AirEngine, ch: ChannelConfig, st: StationConfig, now: float,
          ended: dict | None, kept: dict | None) -> Reading:
    """`served` and the channel state at the clock's decision point.

    The tick has finished what had to end (`ended` is the segment that ended in
    this tick) and has not started anything new (RFC #60381 §3.5). `kept` is
    a `[[gap]]` song the clock ended at a beat to hand over to a line
    (`AirEngine._music_exit`). The model plays a station song to its end (RFC
    §6.1, B6), so for the model it is still on air. The opening and the signal
    keep their beat exits (§3.5), so they are never kept.
    """
    tz = st.tz()
    show, slot_start, slot_end = ch.current_show(now, tz)
    host = air.effective_host(ch, now, tz)[0]
    key = air._programme_key(ch, now)
    cur = air.store.current_segment(ch.id)
    on_air = (playing(air, cur).air if cur is not None and not elapsed(cur, now)
              else playing(air, kept).air if kept is not None else Air.NOTHING)
    # The programme's first item can differ from the next playable one.
    # Capture both from one cursor, retaining at most one item for each.
    offer = ((show, host) if show is not None and show.format is SlotFormat.HOSTED
             and host is not None and key is not None else None)
    first = None
    candidate = None
    head_line = None
    # Preserve all IDs to classify the actual start, but the lines _next_air
    # would discard before its first playable item reserve no airtime.
    skipped = []
    withdrawn = set()
    with observe_queue(air.store, ch.id) as (queued, segments):
        service = StationService(air.store, ch.id, st, now)
        slot = service.slot
        bookings = (tuple(service.bookings(air.breaks))
                    if air.breaks and (slot is not None or not st.timed_minutes) else ())
        pending = ((show is None or show.format is not SlotFormat.READING)
                   and air.store.has_pending_listener_request(ch.id))
        keep_prefix = pending or air.prepare_panel or ((slot is not None or bool(bookings)) and bool(ch.shows))
        for seg in segments:
            if offer and first is None and air._belongs_to_programme(seg, ch, key, now):
                first = seg
            if candidate is None:
                result = _candidate(air, ch, st, key, host, slot_start, slot_end, now, seg,
                                    skipped=skipped, withdrawn=withdrawn)
                if isinstance(result, QueueRemoval):
                    if keep_prefix:
                        skipped.append(seg["id"])
                        if result is QueueRemoval.WITHDRAW_INVITATION and seg["thread_id"]:
                            withdrawn.add(seg["id"])
                else:
                    candidate = result
                    head_line = seg
            if candidate is not None and (not offer or first is not None):
                break
        head, panel, window, asked_ahead = candidate or (Head.NONE, Panel.NONE, None, False)
        listener = pending and _listener(air, ch, st, slot_start, now, skipped)
        turn_held = (pending and not listener
                     and air.listener_has_priority(ch, now, for_fill=True, view=PanelQueue(tuple(skipped), observe=True)))
        # As in playout, the queue and an approved script without audio keep their airtime.
        capacity = air._booking_room(ch, now, slot_end, queued=candidate is not None, skipped=skipped, panel_lead=window)
        served, booking = _booking(air, service=service, bookings=bookings, room=capacity)
    occurrence = booking.occurrence(ch, st, now) if booking is not None else None
    if occurrence is None and on_air is Air.NOTHING and head is Head.READY and head_line is not None and key is not None:
        # A clip that goes before its minute serves that minute (§3.6).
        ahead = air.clip_before_song(ch, st, head_line, key, now, slot_end)
        if ahead is not None:
            occurrence = Occurrence(ahead.slot, True)
    opening = _opening(air, ch, *offer, slot_start, slot_end, now, first) if offer and not listener else None
    if head is Head.NONE and _chime_follows(air, ch, ended, host, slot_start, slot_end, now):
        head = Head.CONTINUES
    if panel is Panel.NONE:
        # The conversation stays open until the answer or its timeout, also once the question's chime has ended.
        if air._has_live_question(ch.id, now):
            panel = Panel.WAITING
        elif key is not None and air.pickup_holds_floor(ch.id, key, now):
            panel = Panel.PICKUP
    deadlines: list[tuple[float, Deadline]] = [(st.broadcast_day(now)[1], Deadline.DAY_END)]
    if ch.shows:
        deadlines.append((slot_end, Deadline.SLOT_END))
    timed = service.following
    if not st.timed_minutes and air.breaks:
        timed = air.breaks.next_timed_at(ch.id, now, tz, st.timed_window_seconds,
                                         until=min(at for at, _ in deadlines))
    if timed is not None:
        deadlines.append((timed, Deadline.TIMED_MINUTE))
    if window is not None:
        deadlines.append((now + window, Deadline.ANSWER_WINDOW))
    deadline, bound = min(deadlines, key=lambda end: end[0])
    until = deadline - now
    song = _song(air, ch, st, now, math.inf if capacity.material is None else capacity.material)
    report = air._report(ch, now, capacity.material, use=ReportUse.OBSERVE)
    part = _part(air, ch, st, show, slot_start, key, now)
    return Reading(served, World(
        regime=_regime(air, ch, st, show, now),
        occurrence=occurrence,
        slot=(Slot.READING if show is not None and show.format is SlotFormat.READING
              else Slot.HOSTED if host is not None else Slot.HOSTLESS),
        head=head,
        turn=(turn := air._host_turns.get(ch.id)) is not None and turn.lock.locked(),
        panel=panel,
        air=on_air,
        left=max(0, math.floor(until)),
        opening=whole(opening, until) if opening is not None else None,
        song=whole(song, until) if song is not None else None,
        # The station has no edited news to fill with yet (RFC §6.1, last row).
        news=None,
        report=whole(report.duration, until) if report else None,
        part=whole(part, until) if part is not None else None,
        # No [[ambience]] recordings yet (RFC §4). A later stage adds them.
        ambience=False,
        listener=listener,
    ), asked_ahead, turn_held, bound, queued, cur or kept)
