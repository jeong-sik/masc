#!/usr/bin/env python3
"""Transfer a closed producer's identified recordings into seven-day storage.

The operator supplies an inventory of individual files in one directory per
run. There is no recursive file search and the station never reads the old
producer's private directory. Originals and programme databases stay in place.
"""

import argparse
from contextlib import closing
import json
import os
from pathlib import Path
import sqlite3
import sys
import time

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "addons/radio-live"))
from exchange import directory, sync_folder, token
from radio_plan import exact, identity, plain, slot
from retention import LEGACY_TYPES, previous, verified


def ingest(home, source, inventory, *, move=False, now=None):
    now = time.time() if now is None else now
    slot(now)
    folder = directory(directory(directory(home) / "records") / "live")
    storage = directory(folder / "earlier-audio")
    db_path = folder / "programmes.db"
    if (not db_path.is_file() or db_path.is_symlink() or source.is_symlink()
            or not source.is_dir() or source.stat().st_uid != os.geteuid()
            or source.stat().st_dev != storage.stat().st_dev
            or source.resolve() in (storage.resolve(), (folder / "speech").resolve(), (home / "intervals").resolve())):
        raise ValueError("Choose a closed station directory on the same filesystem")
    exact(inventory, ("archive", "files"))
    label = plain(inventory["archive"], 100)
    records = {}
    for raw in inventory["files"]:
        exact(raw, ("name", "sha256", "size", "ended"))
        name, digest, size, end = raw["name"], token(raw["sha256"]), raw["size"], raw["ended"]
        extension = Path(name).suffix
        if (Path(name).name != name or extension not in LEGACY_TYPES or name in records
                or type(end) not in (float, int) or not 0 < end <= now):
            raise ValueError("Check the recording inventory")
        if len(Path(name).stem) == 64 and Path(name).stem != digest:
            raise ValueError("The content name does not match its recording")
        key = identity("closed-station", label, name, digest)
        path, dest = source / name, storage / (key + extension)
        if dest.is_symlink() or path.is_symlink() or (path.exists() and dest.exists()):
            raise ValueError("Conflicting recording locations")
        verified(path if path.exists() else dest, digest, size)
        records[name] = (path, dest, (key, extension, digest, size, end))
    if move:
        with closing(sqlite3.connect(db_path.as_uri() + "?mode=rw", uri=True)) as db:
            previous(db)
            for src, dest, row in records.values():
                with db:
                    db.execute("BEGIN IMMEDIATE")
                    entry = db.execute("SELECT * FROM earlier_audio WHERE ticket=?", (row[0],)).fetchone()
                    if entry and entry != (*row, None):
                        raise ValueError("An existing receipt disagrees with this inventory")
                    if not dest.exists():
                        if entry:
                            raise ValueError("An earlier receipt is already missing its file")
                        verified(src, row[2], row[3])
                        src.rename(dest)
                        sync_folder(storage)
                        sync_folder(source)
                    # A retained inventory can recover an interrupted move before DB commit.
                    verified(dest, row[2], row[3])
                    db.execute("INSERT OR IGNORE INTO earlier_audio VALUES(?,?,?,?,?,NULL)", row)
    return {"archive": label, "files": len(records), "bytes": sum(row[3] for _, _, row in records.values()),
            "mode": "moved" if move else "verified"}


if __name__ == "__main__":
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--home", type=Path, required=True)
    parser.add_argument("--source", type=Path, required=True)
    parser.add_argument("--inventory", type=Path, required=True)
    parser.add_argument("--move", action="store_true", help="Transfer files from the closed producer after verification")
    args = parser.parse_args()
    print(json.dumps(ingest(args.home.absolute(), args.source, json.loads(args.inventory.read_bytes()), move=args.move)))
