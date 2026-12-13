#!/usr/bin/env python3
"""Install the standalone receiver by content. This does not start a broadcast or install a service."""

import argparse
import hashlib
import os
from pathlib import Path
import stat
import tempfile

SOURCE = Path(__file__).resolve().parents[1] / "addons/radio-live"
BUNDLE = (
    "air_link.py", "catalogue.py", "retention.py", "handover.py", "panel_link.py", "panel.py", "intervals.py", "station.py", "listener.py", "radio_plan.py", "exchange.py", "journal.py", "selection.py",
    "microphone.py", "formats.toml", "library.json", "site/index.html", "site/dial.css",
    "site/tune.js", "site/player.js", "site/mark.svg", "studio.py", "stage.py", "speech_service.py", "voice_output.py", "say_live.py",
)


def owned(folder):
    folder.mkdir(parents=True, exist_ok=True, mode=0o700)
    entry = folder.lstat()
    if not stat.S_ISDIR(entry.st_mode) or entry.st_uid != os.getuid() or entry.st_mode & 0o077:
        raise ValueError("Choose a private station directory owned by this operator")
    return folder


def stage(home):
    releases = owned(owned(home) / "live-releases")
    data = {name: (SOURCE / name).read_bytes() for name in BUNDLE}
    digest = hashlib.sha256()
    for name in sorted(data):
        digest.update(name.encode() + b"\0" + hashlib.sha256(data[name]).digest())
    release = releases / digest.hexdigest()
    if not release.exists():
        with tempfile.TemporaryDirectory(dir=releases) as scratch:
            package = owned(Path(scratch) / "app")
            for name, raw in data.items():
                file = package / name
                owned(file.parent)
                file.write_bytes(raw)
            package.rename(release)
    if (release.is_symlink() or any(f.is_symlink() for f in release.rglob("*"))
            or {f.relative_to(release).as_posix() for f in release.rglob("*") if f.is_file()} != set(BUNDLE)
            or any((release / name).read_bytes() != raw for name, raw in data.items())):
        raise ValueError("An installed release was changed")
    return release / "station.py"


if __name__ == "__main__":
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--home", type=Path, required=True)
    print(stage(parser.parse_args().home.absolute()))
