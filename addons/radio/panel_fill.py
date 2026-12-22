"""Material which can occupy a private panel wait, in playout order."""
from __future__ import annotations

from collections.abc import Iterator
from typing import TYPE_CHECKING

from models import LIVE_QUEUE, ChannelConfig, PanelQueue, ReportUse, StationConfig
from reserve_music import PanelProbe
from station_breaks import StationClip

if TYPE_CHECKING:
    from air import AirEngine


def offers(air: AirEngine, ch: ChannelConfig, st: StationConfig, now: float, key: str,
           question: dict | None, remaining: float, *, slot_end: int,
           timed_only: bool = False, reading: bool = False,
           view: PanelQueue = LIVE_QUEUE) -> Iterator[StationClip]:
    """Stop at the first usable option. A failed reserve take may fall through to a notice."""
    reel = air.breaks
    if not reel:
        return
    probe = None
    if view.observe:
        if question is None:
            return
        probe = PanelProbe(question, remaining, view)
    room = air._booking_room(ch, now, slot_end, queued=question is not None,
                             skipped=view.skipped, panel_lead=remaining)
    if (question and not reading and not reel.suspended
            and not air.listener_has_priority(ch, now, for_fill=True, view=view)):
        if booked := air.reserve.panel_booking(air, ch, now, room, probe=probe):
            yield booked
            return
        if not timed_only and air._late_panel_report(ch, key, now, preparing=question):
            report = air._report(ch, now, room.material, use=ReportUse.OBSERVE if view.observe else ReportUse.PLAYOUT)
            if report and (room.material is None or report.duration <= room.material):
                yield report
                return
    if timed_only:
        return

    recent = air._recent_notices(ch, st, now, observe=view.observe, room=room)

    def notice() -> StationClip | None:
        whole = reel.notices(ch.id, now, st.tz(), remaining=remaining, recent=recent, observe=view.observe)
        return next(whole, None) if view.observe else reel.choose_notice(ch.id, list(whole), for_start=True)

    due = bool(st.timed_minutes) and recent is None
    if due and (spot := notice()):
        yield spot
        return
    if not reading and (pick := air.reserve.panel_song(air, ch, key, now, probe=probe)):
        yield pick
    if not due and (spot := notice()):
        yield spot


def can_cover(air: AirEngine, ch: ChannelConfig, st: StationConfig, now: float, key: str,
              end: int, question: dict, remaining: float, view: PanelQueue) -> bool:
    """Observe the same offers without drawing, repairing, reserving or starting a clip."""
    if not view.observe:
        raise ValueError("A panel forecast requires an observed queue")
    return (next(offers(air, ch, st, now, key, question, remaining, slot_end=end, view=view), None) is not None
            or bool(air.music.library and air._signal_plan(ch, st, now, end, key, remaining)))
