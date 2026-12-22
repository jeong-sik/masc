"""Exercise the station encoder without a database, audio files or a broadcaster."""
from dataclasses import replace
import sys

sys.path.insert(0, "../addons/radio")
from clock_model import (Action, Air, Deadline, Head, Observation, Occurrence, Panel, Regime, Request,
                         Slot, Start, Unanswered, World, log_line)

song = Start("song", "track", None, Air.SONG, None)
notice = Start("notice", "spot", "시보", Air.TIMED, "handover")
world = World(regime=Regime.LIVE, occurrence=Occurrence(5, False), slot=Slot.HOSTED, head=Head.NONE,
              turn=False, panel=Panel.NONE, air=Air.NOTHING, left=300, opening=None, song=200,
              news=None, report=None, part=None, ambience=False, listener=False)


def emit(request: Request, observed: Observation, model: Action | Unanswered) -> None:
    packet = observed.record(request, model, at=1_800_000_000., channel="main")
    sys.stdout.buffer.write(log_line(packet))


play = Observation(Action.SONG, Deadline.TIMED_MINUTE, song, None, False, False)
emit(Request(4, world), Observation(Action.TIMED, Deadline.SLOT_END, notice, None, False, False), Action.TIMED)
emit(Request(5, world), play, Action.SONG)
for left in (199, 200):
    emit(Request(5, replace(world, left=left, report=30)), play, Action.REPORT)
emit(Request(5, world), play, Unanswered.LATE)
