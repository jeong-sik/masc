"""Optional programme limits applied to a measured radio aircheck."""

from __future__ import annotations

import argparse
import math
from dataclasses import dataclass
from decimal import Decimal
from fractions import Fraction


@dataclass(frozen=True, slots=True)
class Limits:
    integrated: tuple[float, float] | None
    peak: float | None
    durations: dict[str, float]


def add_options(parser: argparse.ArgumentParser, windows: dict[str, float]) -> None:
    group = parser.add_argument_group("Programme limits for --out and --analyze")
    group.add_argument("--integrated-lufs", type=float, nargs=2, metavar=("MIN", "MAX"),
                       help="Accept this inclusive interval on each received audio track")
    group.add_argument("--max-true-peak-dbtp", type=float, metavar="MAX",
                       help="Maximum true peak on each received audio track")
    for kind, minimum in windows.items():
        group.add_argument(f"--max-{kind}-seconds", type=float, metavar="SECONDS",
                           help=f"Longest acceptable detected {kind} interval (meter minimum {minimum} s)")


def requested(args: argparse.Namespace, windows: dict[str, float]) -> Limits | None:
    pair = args.integrated_lufs
    peak = args.max_true_peak_dbtp
    durations = {kind: value for kind in windows
                 if (value := getattr(args, f"max_{kind}_seconds")) is not None}
    if pair is None and peak is None and not durations:
        return None
    if not (args.out or args.analyze):
        raise ValueError("Programme limits require --out or --analyze")
    if pair is not None and (not all(map(math.isfinite, pair)) or pair[0] > pair[1]):
        raise ValueError("Specify finite, ordered --integrated-lufs MIN MAX")
    if peak is not None and not math.isfinite(peak):
        raise ValueError("Specify a finite --max-true-peak-dbtp")
    for kind, seconds in durations.items():
        if not math.isfinite(seconds) or seconds < windows[kind]:
            raise ValueError(f"--max-{kind}-seconds requires a finite limit of at least {windows[kind]} seconds")
    return Limits((pair[0], pair[1]) if pair is not None else None, peak, durations)


def length(pair: list[float]) -> Decimal:
    # Compare the decimal timestamps as reported, including equality
    # at the requested limit.
    return Decimal(str(pair[1])) - Decimal(str(pair[0]))


def check(limits: Limits, report: dict) -> dict:
    """Keep the content verdict separate from the evidence of transport."""
    rows = []

    def record(stream: str, metric: str, value: float | None, maximum: float,
               minimum: float | None = None, interval: list[float] | None = None) -> None:
        if value is None or not math.isfinite(value):
            value = None
            outcome = "unavailable"
        elif value > maximum or (minimum is not None and value < minimum):
            outcome = "outside"
        else:
            outcome = "within"
        rows.append({"stream": stream, "metric": metric, "value": value,
                     "minimum": minimum, "maximum": maximum, "outcome": outcome, "interval_s": interval})

    for key in ("tv", "radio"):
        media = report[key]
        if limits.integrated is not None:
            low, high = limits.integrated
            record(key, "integrated_lufs", media["integrated_lufs"], high, low)
        if limits.peak is not None:
            record(key, "true_peak_dbtp", media["true_peak_dbtp"], limits.peak)
        for kind, limit in limits.durations.items():
            if key == "radio" and kind != "silence":
                continue
            longest = max(media["intervals_s"][kind], key=length, default=None)
            duration = float(length(longest)) if longest is not None else 0.0
            if longest is not None and kind != "silence":
                # The two displayed endpoints can round differently even
                # for an exact number of seconds. Compare whole frames.
                picture = next(s for s in media["streams"] if s["codec_type"] == "video")
                rate = Fraction(picture["avg_frame_rate"])
                duration = float(round(duration * rate) / rate)
            record(key, kind, duration, limit, interval=longest)
    return {"within_limits": all(row["outcome"] == "within" for row in rows), "measurements": rows}
