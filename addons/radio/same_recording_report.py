"""How hosts used same_recording, and what Apple Music listeners heard (RFC #60543 §5).

Each host pick has one pick_recordings row, named or not (same_recording.py),
so the share below counts host picks only. Songs the station chose by itself
have no row. The share counts copies the station accepted when the host
picked. A copy can still drop out on air when its catalog row is gone or
remeasured, or station.toml fails to load, so what listeners heard is the
listening line. listener_hours is per hour and per source, so it cannot tell a
named Apple copy from an Apple song a host picked directly. The direct Apple
picks are counted beside it.

    python3 same_recording_report.py <state>/radio.sqlite3 [--hours 72]
"""

from __future__ import annotations

import argparse
from collections import Counter
from contextlib import closing
from dataclasses import dataclass
import json
from pathlib import Path
import sqlite3
import sys
import time

from same_recording import Refused

DEFAULT_HOURS = 72
HOUR = 3600


@dataclass(frozen=True, slots=True)
class Report:
    hours: int
    picks: int
    switchable: int  # YouTube and Spotify picks: the songs an Apple copy can replace
    with_apple: int
    named: int
    refused: Counter[str]
    length_gaps: Counter[int]
    apple_picks: int
    apple_heard: float
    apple_listening: float


def report(db: sqlite3.Connection, since: float, hours: int) -> Report:
    picks = db.execute(
        """SELECT pick.source, p.refused_json,
                  p.accepted_json != '[]' OR p.refused_json != '[]',
                  EXISTS(SELECT 1 FROM json_each(p.accepted_json) a JOIN tracks t ON t.id=a.value
                         WHERE t.source='apple_music'),
                  pick.seconds
             FROM pick_recordings p JOIN segments s ON s.id=p.segment_id
             JOIN tracks pick ON pick.id=p.track_id
            WHERE s.started_at >= ?""", (since,),
    ).fetchall()
    refused: Counter[str] = Counter()
    gaps: Counter[int] = Counter()
    for _, refused_json, _, _, seconds in picks:
        for item in json.loads(refused_json):
            refused[item["reason"]] += 1
            if item["reason"] == Refused.LENGTH:
                row = db.execute("SELECT seconds FROM tracks WHERE id=?", (item["id"],)).fetchone()
                if row:
                    gaps[abs(int(row[0]) - int(seconds))] += 1
    switchable = [p for p in picks if p[0] in ("youtube", "spotify")]
    heard = dict(db.execute(
        """SELECT source = 'apple_music', SUM(seconds) FROM listener_hours
            WHERE apple = 1 AND hour_start >= ? GROUP BY source = 'apple_music'""", (int(since // HOUR * HOUR),),
    ).fetchall())
    return Report(
        hours=hours, picks=len(picks), switchable=len(switchable),
        with_apple=sum(1 for p in switchable if p[3]), named=sum(1 for p in picks if p[2]),
        refused=refused, length_gaps=gaps, apple_picks=sum(1 for p in picks if p[0] == "apple_music"),
        apple_heard=float(heard.get(1) or 0.0), apple_listening=float((heard.get(1) or 0.0) + (heard.get(0) or 0.0)),
    )


def render(r: Report) -> str:
    def share(part: float, whole: float) -> str:
        return f"{part / whole:.0%}" if whole else "-"
    lines = [
        f"Last {r.hours} hours: {r.picks} host picks aired, {r.named} named another service.",
        f"YouTube and Spotify picks with an Apple Music copy accepted at pick time: {r.with_apple} of {r.switchable} "
        f"({share(r.with_apple, r.switchable)}).",
        "Refused: " + (", ".join(f"{reason} {n}" for reason, n in r.refused.most_common()) or "none") + ".",
    ]
    if r.length_gaps:
        lines.append("Refused for length, by seconds apart: "
                     + ", ".join(f"{gap}s {n}" for gap, n in sorted(r.length_gaps.items())) + ".")
    lines.append(f"Apple-connected listening on Apple Music: {r.apple_heard / HOUR:.2f} of "
                 f"{r.apple_listening / HOUR:.2f} hours ({share(r.apple_heard, r.apple_listening)}). "
                 f"Apple songs picked directly: {r.apple_picks}.")
    return "\n".join(lines)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Report same_recording use for RFC #60543 §5.")
    parser.add_argument("db", type=Path, help="radio.sqlite3 from the station's state folder")
    parser.add_argument("--hours", type=int, default=DEFAULT_HOURS)
    args = parser.parse_args(argv)
    with closing(sqlite3.connect(args.db.absolute().as_uri() + "?mode=ro", uri=True)) as db:
        # The worker creates the table on its first start after this change.
        if not db.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name='pick_recordings'").fetchone():
            print("No host picks recorded yet: this database predates same_recording.")
            return 1
        print(render(report(db, time.time() - args.hours * HOUR, args.hours)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
