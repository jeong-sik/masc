#!/usr/bin/env python3
"""Read private programme records without opening the microphone or contacting MASC."""

import argparse
from contextlib import closing
from datetime import datetime
import json
from pathlib import Path
import sqlite3
import sys
import time

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "addons/radio-live"))
from journal import episode, has_table
from radio_plan import KST, SLOT, number, slot


def read(home, mode, start, pending=False):
    if mode not in ("live", "rehearsal"):
        raise ValueError("Select live or rehearsal")
    path = home.absolute() / "records" / mode / "programmes.db"
    if not path.is_file() or path.is_symlink():
        raise ValueError("This station has no such archive")
    with closing(sqlite3.connect(path.as_uri() + "?mode=ro", uri=True)) as db:
        db.row_factory = sqlite3.Row
        db.execute("BEGIN")
        if pending:
            if not has_table(db, "requests_to_verify"):
                return {"mode": mode, "pending": []}
            return {"mode": mode, "pending": [dict(r) for r in db.execute("""
                    SELECT start,provider,artist,title,link,count(*) AS requests
                    FROM requests_to_verify WHERE matched IS NULL
                    GROUP BY start,provider,artist,title,link ORDER BY start,requests DESC,artist,title""")]}
        number(start)
        return {"mode": mode, "from_kst": datetime.fromtimestamp(start, KST).isoformat(),
                "until_kst": datetime.fromtimestamp(start + SLOT, KST).isoformat(), **episode(db, start)}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--home", required=True, type=Path)
    parser.add_argument("--mode", choices=("live", "rehearsal"), default="live")
    group = parser.add_mutually_exclusive_group()
    group.add_argument("--start", type=int, default=slot(time.time()),
                       help="Two-hour KST slot start from grid, in Unix seconds. Defaults to this programme.")
    group.add_argument("--pending", action="store_true", help="Unverified song requests across all shows")
    args = parser.parse_args()
    try:
        print(json.dumps(read(args.home, args.mode, args.start, args.pending), ensure_ascii=False, indent=2))
    except (ValueError, OSError, sqlite3.Error) as exc:
        parser.error(str(exc))
