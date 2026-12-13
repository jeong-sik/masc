"""Local macOS Spotify Soloist helper for loopback radio playback."""

from __future__ import annotations

import json
import os
from pathlib import Path
import stat
import subprocess
import threading

from inputs import Refusal


class Soloist:
    """Validated local Spotify Soloist pairing directory (loopback host only)."""

    def __init__(self, directory: Path):
        self.dir = Path(directory)
        if not self.dir.is_dir() or self.dir.is_symlink():
            raise Refusal("invalid_soloist", "Spotify Soloist directory does not exist")
        info = self.dir.lstat()
        if info.st_uid != os.geteuid() or info.st_mode & 0o077:
            raise Refusal("invalid_soloist", "Spotify Soloist directory must be private (chmod 700)")
        bin_dir = self.dir / "bin"
        if not bin_dir.is_dir() or bin_dir.is_symlink():
            raise Refusal("invalid_soloist", "Spotify Soloist bin directory must exist and not be a symlink")
        binfo = bin_dir.lstat()
        if binfo.st_uid != os.geteuid() or binfo.st_mode & 0o022:
            raise Refusal("invalid_soloist", "Spotify Soloist bin directory must be owner-controlled")
        self.cli = bin_dir / "soloist"
        if not self.cli.is_file() or self.cli.is_symlink() or not os.access(self.cli, os.X_OK):
            raise Refusal("invalid_soloist", "Spotify Soloist executable not found in bin/soloist")
        cinfo = self.cli.lstat()
        if not stat.S_ISREG(cinfo.st_mode) or cinfo.st_uid != os.geteuid() or cinfo.st_mode & 0o022:
            raise Refusal("invalid_soloist", "Spotify Soloist executable must be an owner-controlled regular file")

    def run(self, *args: str) -> dict:
        try:
            proc = subprocess.run(
                [str(self.cli), *args],
                cwd=str(self.dir),
                stdin=subprocess.DEVNULL,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                timeout=15,
                check=False,
            )
        except (OSError, subprocess.SubprocessError) as exc:
            raise Refusal("spotify_failed", "Spotify Soloist command failed") from exc
        if proc.returncode != 0:
            raise Refusal("spotify_failed", "Spotify Soloist command failed")
        text = proc.stdout.decode("utf-8", errors="replace").strip()
        try:
            return json.loads(text) if text else {"ok": True}
        except json.JSONDecodeError:
            return {"ok": True, "detail": text[:200]}


class SpotifySync:
    """Thread-safe loopback controller syncing the host Spotify client to on-air tracks."""

    def __init__(self, soloist: Soloist):
        self.soloist = soloist
        self._lock = threading.Lock()
        self._current_key: tuple[str, str] | None = None

    def sync(self, key: str, uri: str, *, force: bool = False) -> dict:
        pair = (key, uri)
        with self._lock:
            if not force and self._current_key == pair:
                return {"synced": True, "uri": uri, "unchanged": True}
            result = self.soloist.run("play", uri)
            self._current_key = pair
            return {"synced": True, "uri": uri, "result": result}

    def stop(self) -> dict:
        with self._lock:
            if self._current_key is None:
                return {"stopped": True, "unchanged": True}
            self._current_key = None
            try:
                self.soloist.run("pause")
            except Refusal:
                pass
            return {"stopped": True}
