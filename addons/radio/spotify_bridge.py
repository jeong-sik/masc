"""Local macOS Spotify Soloist helper for loopback radio playback.

Supports both:
- Native Soloist 2.0 pairing directories (`<dir>/soloist` + `<dir>/data/`), playing
  full-length Spotify Premium tracks via `--single-track <uri>` as a managed child process.
- Wrapper CLI directories (`<dir>/bin/soloist`) accepting `play <uri>` / `pause`.
"""

from __future__ import annotations

import json
import os
from pathlib import Path
import secrets
import stat
import subprocess
import threading

from inputs import Refusal
from models import spotify_track_uri


def _check_owner_file(path: Path, label: str) -> None:
    if not path.is_file() or path.is_symlink() or not os.access(path, os.X_OK):
        raise Refusal("invalid_soloist", f"Spotify Soloist executable not found in {label}")
    cinfo = path.lstat()
    if not stat.S_ISREG(cinfo.st_mode) or cinfo.st_uid != os.geteuid() or cinfo.st_mode & 0o022:
        raise Refusal("invalid_soloist", f"Spotify Soloist executable {label} must be an owner-controlled regular file")


def _check_owner_dir(path: Path, label: str) -> None:
    if not path.is_dir() or path.is_symlink():
        raise Refusal("invalid_soloist", f"Spotify Soloist {label} directory must exist and not be a symlink")
    dinfo = path.lstat()
    if dinfo.st_uid != os.geteuid() or dinfo.st_mode & 0o022:
        raise Refusal("invalid_soloist", f"Spotify Soloist {label} directory must be owner-controlled")


class Soloist:
    """Validated local Spotify Soloist pairing directory (loopback host only)."""

    def __init__(self, directory: Path, *, device_name: str = "MASC Radio"):
        self.dir = Path(directory)
        if not self.dir.is_dir() or self.dir.is_symlink():
            raise Refusal("invalid_soloist", "Spotify Soloist directory does not exist")
        info = self.dir.lstat()
        if info.st_uid != os.geteuid() or info.st_mode & 0o077:
            raise Refusal("invalid_soloist", "Spotify Soloist directory must be private (chmod 700)")
        self.device_name = device_name.strip() or "MASC Radio"

        native_bin = self.dir / "soloist"
        native_data = self.dir / "data"
        bin_dir = self.dir / "bin"
        if native_bin.is_symlink() or native_data.is_symlink():
            raise Refusal("invalid_soloist", "Spotify Soloist entries must not be symlinks")
        if native_bin.exists() and native_data.exists():
            _check_owner_file(native_bin, "soloist")
            _check_owner_dir(native_data, "data")
            self.mode = "native"
            self.cli = native_bin
            self.data_dir = native_data
            self.cache_dir = self.dir / "cache"
            if self.cache_dir.is_symlink() or self.cache_dir.exists():
                _check_owner_dir(self.cache_dir, "cache")
        else:
            _check_owner_dir(bin_dir, "bin")
            self.cli = bin_dir / "soloist"
            _check_owner_file(self.cli, "bin/soloist")
            self.mode = "wrapper"
            self.data_dir = None
            self.cache_dir = None

    def start_native_track(self, uri: str) -> subprocess.Popen:
        clean_uri = spotify_track_uri(uri)
        if not clean_uri or self.mode != "native" or self.data_dir is None:
            raise Refusal("spotify_failed", "Invalid Spotify track URI or non-native Soloist layout")
        cmd = [
            str(self.cli),
            "--device-name", self.device_name,
            "--data-dir", str(self.data_dir),
        ]
        if self.cache_dir is not None:
            cmd.extend(["--cache-dir", str(self.cache_dir)])
        cmd.extend(["--single-track", clean_uri])
        try:
            return subprocess.Popen(
                cmd,
                cwd=str(self.dir),
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
        except OSError as exc:
            raise Refusal("spotify_failed", "Spotify Soloist playback failed to start") from exc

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
        self._proc: subprocess.Popen | None = None
        self._attempt: str | None = None
        # A wrapper refused the last pause or did not answer it, so its player may still be playing.
        self._pause_failed = False

    def ended_native_attempt(self) -> str | None:
        """Never wait for a start or stop while answering a live station poll."""
        if self.soloist.mode != "native" or not self._lock.acquire(blocking=False):
            return None
        try:
            if self._proc is not None and self._proc.poll() is not None:
                return self._attempt
            return None
        finally:
            self._lock.release()

    def _terminate_proc_locked(self) -> None:
        proc = self._proc
        if proc is None:
            return
        if proc.poll() is None:
            try:
                proc.terminate()
                proc.wait(timeout=3.0)
            except subprocess.TimeoutExpired:
                try:
                    proc.kill()
                    proc.wait(timeout=2.0)
                except (OSError, subprocess.SubprocessError):
                    pass
            except OSError:
                pass

    def sync(self, key: str, uri: str, *, force: bool = False) -> dict:
        pair = (key, uri)
        with self._lock:
            if not force and self._current_key == pair:
                if self.soloist.mode != "native":
                    return {"synced": True, "uri": uri, "unchanged": True}
                if self._proc is not None and self._proc.poll() is None:
                    return {"synced": True, "uri": uri, "mode": "native", "unchanged": True,
                            "attempt_id": self._attempt}
            if self.soloist.mode == "native":
                # Retain the old child and its identity for poll() if the
                # replacement cannot start. Only a successful start supersedes it.
                self._terminate_proc_locked()
                self._proc = self.soloist.start_native_track(uri)
                self._attempt = secrets.token_hex(16)
                self._current_key = pair
                return {"synced": True, "uri": uri, "mode": "native", "pid": self._proc.pid,
                        "attempt_id": self._attempt}
            result = self.soloist.run("play", uri)
            self._current_key = pair
            return {"synced": True, "uri": uri, "result": result}

    def stop(self, *, again: bool = False) -> dict:
        """Raises Refusal if a pause fails. `again` repeats a pause that failed.

        The station clock waits for its own stops. It never repeats one, because a player
        that does not answer would then hold up every clip.
        """
        with self._lock:
            if self._current_key is None and self._proc is None and not (again and self._pause_failed):
                return {"stopped": not self._pause_failed, "unchanged": True}
            self._current_key = None
            if self.soloist.mode == "native":
                self._terminate_proc_locked()
                self._proc = None
                self._attempt = None
                return {"stopped": True, "mode": "native"}
            self._pause_failed = True
            self.soloist.run("pause")
            self._pause_failed = False
            return {"stopped": True}
