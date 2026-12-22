"""The channel state the broadcast clock decides on, read from the station without writing.

Stage 1 of the radio core RFC (#60381 §3.5). Scheduled occurrences are
independent of Python's before_panel setting (§6.1). The queue head reflects
the presenter's current private wait and the items _next_air would discard.
"""
from __future__ import annotations

from collections.abc import Mapping
from dataclasses import dataclass
from functools import cache
import math
from pathlib import Path
import tomllib
from types import MappingProxyType
from typing import TYPE_CHECKING, NamedTuple

import panel_fill
from clock_model import Action, Air, Deadline, Head, Occurrence, Panel, Regime, Slot, World, action_of
from models import PanelQueue, PlaybackMode, PlayPurpose, QueueRemoval, ReportUse, SegmentKind, SlotFormat, SegmentStatus
from song_rotation import used_in_rotation
from station_breaks import next_timed_minute, timed_slot
from voice import voice_stamp

if TYPE_CHECKING:
    from air import AirEngine
    from models import ChannelConfig, StationConfig, ShowSlot
    from station_breaks import Booking, StationBreaks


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
    # Shipped with the worker. Load only if the shadow actually observes a
    # station segment. A malformed category is a recorded observation fault.
    with Path(__file__).with_name("clock-material.toml").open("rb") as source:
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
        if tag is not None and (tag, air) not in (("id", Air.TIMED), ("interlude", Air.SONG)):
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
    if seg["kind"] == SegmentKind.SPOT and seg["speaker"] == "station" and seg["audio_file"] != f"{seg['id']}.mp3":
        # A standby spot from spots.json: the old idle fill. A question's chime is named after its own segment.
        return Air.TIMED
    return Air.QUEUE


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
        # A station window is identified by the same minute as "served",
        # even when an offset change lets a prior campaign finish late.
        # With only per-clip minutes report the oldest open booking. The
        # actual rotation choice is recorded only when playout starts.
        openings = self.bookings if self.slot is not None else sorted(self.bookings, key=lambda entry: entry.slot)
        for entry in openings:
            if (entry.due(remaining=self.remaining, last_slot=self.last, recent=self.recent)
                    and reel.can_supply(entry.clip.filename)):
                return Occurrence(entry.slot if self.slot is None else self.slot, True)
        if self.slot is None:
            return None
        notices = reel.notices(ch.id, now, st.tz(), remaining=self.notice_remaining, observe=True)
        return Occurrence(self.slot, False) if any(notices) else None


def _booking(air: AirEngine, ch: ChannelConfig, st: StationConfig, now: float, slot_end: int, *,
             slot: int | None, bookings: tuple[Booking, ...], queued: bool, skipped: list[str],
             panel_lead: float | None) -> tuple[int, _Booking | None]:
    """Read the booking, queue reservation and starts at the same cut (§3.5)."""
    store = air.store
    last = store.last_station_slot(ch.id)
    served = int(last) if last is not None else 0
    reel = air.breaks
    if (slot is None and not bookings) or reel is None or reel.suspended:
        return served, None
    # A start at the first instant counts as service. A rest ends at its exact endpoint.
    cutoff = now - st.timed_rest_seconds
    before = math.nextafter(slot, -math.inf) if slot is not None else cutoff
    starts = store.recent_timed_starts(ch.id, min(before, cutoff))
    if slot is not None and (any(at >= slot for at in starts.values()) or store.recent_notices(ch.id, before)):
        served = max(served, slot)
    recent = frozenset(name for name, at in starts.items() if at > cutoff)
    # A panel lead already reserves the queued conversation and handover.
    room = notice_room = panel_lead
    if panel_lead is None:
        room = air._booking_room(ch, now, slot_end, queued=queued, skipped=skipped)
        notice_room = air._booking_room(ch, now, slot_end, queued=queued, skipped=skipped, notice=True)
    return served, _Booking(reel, slot, bookings, last, recent, room, notice_room)


def _song(air: AirEngine, ch: ChannelConfig, st: StationConfig, now: float, room: float) -> int | None:
    """A song the station can play now: its prepared reserve pick, else an original not aired today (RFC §4)."""
    pick = air.reserve.prepared.get(ch.id)
    if pick is not None and air.reserve.hint(air, ch.id, now) == pick.clip:
        return math.ceil(pick.clip.duration + pick.recording.seconds)
    reel = air.breaks
    if reel is None or reel.suspended:
        return None
    used = used_in_rotation(air.store, st, reel, ch.id, now, include_today=True,
                            reserved=air.pending_music(ch.id, now)).originals
    lengths = (clip.duration for clip in reel.scheduled(ch.id, now, st.tz(), music=True)
               if clip.rotation.kind == "original" and clip.original_sha256 not in used and clip.filename not in used
               and reel.can_supply(clip.filename))
    shortest = min((length for length in lengths if length <= room), default=None)
    return math.ceil(shortest) if shortest is not None else None


def _part(air: AirEngine, ch: ChannelConfig, st: StationConfig, show: ShowSlot | None, slot_start: int,
          key: str | None, now: float) -> int | None:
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
    return math.ceil(cue.unit_seconds)


def _opening(air: AirEngine, ch: ChannelConfig, show: ShowSlot, host: str, slot_start: int, slot_end: int,
             now: float, head: dict | None) -> int | None:
    """The programme's opening music on its own first line, even if a prior programme still has items."""
    if head is not None and (head["speaker"] != host or head["is_panel"] or not air._voice_ready(head, observe=True)):
        return None
    cue = air.music.opening(ch, show, slot_start, slot_end, now, air._programme_tick_at.get(ch.id))
    return math.ceil(cue.seconds) if cue else None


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
    # Preserve all IDs to classify the actual start, but the lines _next_air
    # would discard before its first playable item reserve no airtime.
    slot = timed_slot(st.timed_minutes, now, tz, st.timed_window_seconds) if st.timed_minutes else None
    bookings = (tuple(air.breaks.bookings(ch.id, now, tz, st.timed_window_seconds))
                if air.breaks and (slot is not None or not st.timed_minutes) else ())
    skipped = []
    withdrawn = set()
    with air.store.observe_queue(ch.id) as (queued, segments):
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
            if candidate is not None and (not offer or first is not None):
                break
        head, panel, window, asked_ahead = candidate or (Head.NONE, Panel.NONE, None, False)
        listener = pending and _listener(air, ch, st, slot_start, now, skipped)
        turn_held = (pending and not listener
                     and air.listener_has_priority(ch, now, for_fill=True, view=PanelQueue(tuple(skipped), observe=True)))
        served, booking = _booking(air, ch, st, now, slot_end, slot=slot, bookings=bookings,
                                   queued=candidate is not None, skipped=skipped, panel_lead=window)
    occurrence = booking.occurrence(ch, st, now) if booking is not None else None
    opening = _opening(air, ch, *offer, slot_start, slot_end, now, first) if offer and not listener else None
    if head is Head.NONE and _chime_follows(air, ch, ended, host, slot_start, slot_end, now):
        head = Head.CONTINUES
    if panel is Panel.NONE:
        if air._has_live_question(ch.id, now) and air._panel_blocks_programming(ch.id):
            panel = Panel.WAITING
        elif key is not None and air.pickup_holds_floor(ch.id, key, now):
            panel = Panel.PICKUP
    deadlines: list[tuple[float, Deadline]] = [(st.broadcast_day(now)[1], Deadline.DAY_END)]
    if ch.shows:
        deadlines.append((slot_end, Deadline.SLOT_END))
    timed = next_timed_minute(st.timed_minutes, now, tz) if st.timed_minutes else None
    if not st.timed_minutes and air.breaks:
        timed = air.breaks.next_timed_at(ch.id, now, tz, st.timed_window_seconds,
                                         until=min(at for at, _ in deadlines))
    if timed is not None:
        deadlines.append((timed, Deadline.TIMED_MINUTE))
    if window is not None:
        deadlines.append((now + window, Deadline.ANSWER_WINDOW))
    deadline, bound = min(deadlines, key=lambda end: end[0])
    left = max(0, math.floor(deadline - now))
    # As in playout, a song or a report leaves an approved script without audio its airtime.
    room = air.scripts.fill_deadline(ch.id, now) - now
    report = air._report(ch, now, min(left, room), use=ReportUse.OBSERVE)
    return Reading(served, World(
        regime=_regime(air, ch, st, show, now),
        occurrence=occurrence,
        slot=(Slot.READING if show is not None and show.format is SlotFormat.READING
              else Slot.HOSTED if host is not None else Slot.HOSTLESS),
        head=head,
        turn=(turn := air._host_turns.get(ch.id)) is not None and turn.lock.locked(),
        panel=panel,
        air=on_air,
        left=left,
        opening=opening,
        song=_song(air, ch, st, now, room),
        # The station has no edited news to fill with yet (RFC §6.1, last row).
        news=None,
        report=math.ceil(report.duration) if report and report.duration <= room else None,
        part=_part(air, ch, st, show, slot_start, key, now),
        # No [[ambience]] recordings yet (RFC §4). A later stage adds them.
        ambience=False,
        listener=listener,
    ), asked_ahead, turn_held, bound, queued, cur or kept)
