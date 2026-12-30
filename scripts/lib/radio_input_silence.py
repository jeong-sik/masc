"""Relate the studio's zero PCM blocks to independent, decoded silence measurements."""

from __future__ import annotations

from typing import TypedDict

RATE = 48_000
# The station uses FFmpeg's native AAC encoder and fMP4 HLS. Its first
# packet starts at zero and includes the encoder's 1024 priming samples.
# This is independent of the packet offset between the two playlists.
PRIMING = 1024
STATES = frozenset({"air", "none", "unapproved", "unreadable", "ended", "slate", "cut"})


class Interval(TypedDict):
    state: str
    start_frame: int
    end_frame: int


def interval(raw: dict, frames: int) -> Interval:
    state, start, end = raw["state"], raw["start_frame"], raw["end_frame"]
    if (state not in STATES or type(start) is not int or type(end) is not int
            or not 0 <= start < end <= frames):
        raise ValueError("Invalid silent input interval")
    # Copy only the fields needed for an offline measurement.
    return Interval(state=state, start_frame=start, end_frame=end)


def validate(log: dict, frames: int) -> None:
    """A receipt can have gaps, but never overlapping or out-of-order events."""
    count, entries = log["completed"], log["intervals"]
    if type(count) is not int or not 0 <= count <= frames or not isinstance(entries, list):
        raise ValueError("Invalid input counters")
    previous = end = 0
    for row in entries:
        number = row["number"]
        item = interval(row, frames)
        if (type(number) is not int or not previous < number <= count
                or item["start_frame"] < end + number - previous - 1
                or row != {**item, "number": number}):
            raise ValueError("Inconsistent silent input intervals")
        previous, end = number, item["end_frame"]
    latest = log["ongoing"]
    if latest is not None:
        active = interval(latest, frames)
        if active != latest or active["end_frame"] != frames:
            raise ValueError("Invalid current input interval")
        frames = active["start_frame"]
    if end + count - previous > frames or set(log) != {"completed", "intervals", "ongoing"}:
        raise ValueError("Inconsistent input receipt")


class Journal:
    """Read the studio's rolling history without counting one event twice."""

    def __init__(self) -> None:
        self.completed = 0
        self.frames = 0
        self.events: list[dict] = []
        self.valid = True
        self.publisher_changed = False

    def observe(self, output: dict) -> None:
        if not self.valid:
            return
        try:
            history = output["silence_history"]
            frames, count, recent = output["frames"], history["completed"], history["recent"]
            if (type(count) is not int or type(frames) is not int or not isinstance(recent, list)
                    or frames < self.frames or not self.completed <= count <= frames
                    or len(recent) > count):
                raise ValueError("Invalid studio history")
            # The newest event has sequence number 'completed'. If the
            # recorder missed a window leave those sequence numbers absent.
            for offset in reversed(range(min(len(recent), count - self.completed))):
                self.events.append({"number": count - offset, **interval(recent[offset], frames)})
            self.completed, self.frames = count, frames
        except (KeyError, TypeError, ValueError):
            self.valid = False

    def finish(self, output: dict) -> dict | None:
        self.observe(output)
        if not self.valid:
            return None
        try:
            if "silent_input" not in output and output.get("silent_ms", 0) > 0:
                # Older stations report a silent run without its frame boundaries.
                return None
            current = output.get("silent_input")
            log = {"intervals": self.events, "completed": self.completed,
                   "ongoing": interval(current, self.frames) if current is not None else None}
            validate(log, self.frames)
        except (KeyError, TypeError, ValueError):
            return None
        return log


def intersections(log: dict, fps: int, first_sample: int, audio_start: float,
                  quiet: list[list[float]]) -> list[list[dict]]:
    """Intersect half-open input and received ranges on this file's own audio clock."""
    if fps <= 0 or RATE % fps or first_sample < 0 or first_sample % 1024:
        raise ValueError("Unrecognized station clock")
    offset = round(audio_start * RATE) + PRIMING - first_sample
    per_frame = RATE // fps
    inputs = list(log["intervals"])
    if log["ongoing"] is not None:
        inputs.append(log["ongoing"])
    result = []
    cursor = 0
    for left, right in quiet:
        begin, end = round(left * RATE), round(right * RATE)
        matches = []
        while cursor < len(inputs):
            row = inputs[cursor]
            start = row["start_frame"] * per_frame + offset
            stop = row["end_frame"] * per_frame + offset
            if start >= end:
                break
            lo, hi = max(begin, start), min(end, stop)
            if lo < hi:
                matches.append({"number": row.get("number"), "state": row["state"],
                                "from_sample": lo, "to_sample": hi})
            if stop > end:
                break
            cursor += 1
        result.append(matches)
    return result
