"""Unified multimedia & governance hub for the MASC Radio Broadcast Station.

Bundles the station's MediaVault, StageDirector, HumanBridge, and ExternalIntake
over a dedicated private SQLite WAL database (`<state_dir>/broadcast.sqlite3`)
so all multimedia assets, video/visual stage cues, human approval tickets, and
external agent submissions share one durable, crash-safe store.
"""

from __future__ import annotations

import os
from pathlib import Path
import sqlite3
import time

from external_intake import ExternalIntake
from human_bridge import HumanBridge
from media_vault import MediaVault
from models import directory
from stage import StageDirector


class BroadcastHub:
    """Container owning MediaVault, StageDirector, HumanBridge, and ExternalIntake."""

    def __init__(
        self,
        state_dir: Path,
        *,
        clock=time.time,
        ffmpeg: str | None = None,
        image_gen: str | Path | None = None,
        video_gen: str | Path | None = None,
        music_gen: str | Path | None = None,
        allowed_roots: tuple[Path, ...] = (),
    ):
        self.state_dir = directory(state_dir)
        self.db_path = self.state_dir / "broadcast.sqlite3"
        self.db = sqlite3.connect(str(self.db_path), timeout=10.0)
        self.db.row_factory = sqlite3.Row
        try:
            os.chmod(self.db_path, 0o600)
        except OSError:
            pass
        self.db.execute("PRAGMA journal_mode = WAL")
        self.db.execute("PRAGMA synchronous = NORMAL")
        self.db.execute("PRAGMA busy_timeout = 5000")
        self.vault = MediaVault(
            self.db,
            self.state_dir / "vault",
            ffmpeg=ffmpeg,
            image_gen=Path(image_gen) if image_gen else None,
            video_gen=Path(video_gen) if video_gen else None,
            music_gen=Path(music_gen) if music_gen else None,
            allowed_roots=allowed_roots,
            clock=clock,
        )
        self.stage = StageDirector(self.db, clock=clock, lookup_file_meta=self.vault.lookup_file_meta)
        self.human = HumanBridge(self.db, clock=clock)
        self.external = ExternalIntake(self.db, clock=clock)
        self._closed = False

    def close(self) -> None:
        if not self._closed:
            self._closed = True
            self.db.close()

    def __enter__(self) -> "BroadcastHub":
        return self

    def __exit__(self, *_exc) -> None:
        self.close()
