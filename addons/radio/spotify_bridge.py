"""Local macOS Spotify Soloist helper for loopback radio playback.

Supports both:
- Native Soloist 2.0 pairing directories (`<dir>/soloist` + `<dir>/data/`), playing
  full-length Spotify Premium tracks via `--single-track <uri>` as a managed child process.
- Wrapper CLI directories (`<dir>/bin/soloist`) accepting `play <uri>` / `pause`.
"""

from __future__ import annotations

from enum import Enum, auto
import json
import os
from pathlib import Path
import secrets
import stat
import subprocess
import threading

from protocol import validate_json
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


class _Declined(Refusal):
    """The wrapper explicitly rejected this command."""


def _unique(pairs: list[tuple[str, object]]) -> dict[str, object]:
    fields = dict(pairs)
    if len(fields) != len(pairs):
        raise ValueError("duplicate reply field")
    return fields


def _check_reply(stdout: bytes, args: tuple[str, ...]) -> dict[str, bool]:
    # Never echo wrapper output (which can include device/account details) to HTTP.
    try:
        reply = json.loads(stdout.decode("utf-8"), object_pairs_hook=_unique)
        validate_json(reply)
    except (ValueError, RecursionError):
        raise Refusal("spotify_failed", "Spotify Soloist did not acknowledge the command") from None
    if not isinstance(reply, dict) or not isinstance(reply.get("ok"), bool):
        raise Refusal("spotify_failed", "Spotify Soloist response requires a boolean ok")
    if "command" in reply and reply["command"] != args[0]:
        raise Refusal("spotify_failed", "Spotify Soloist answered a different command")
    if args[0] == "play" and "uri" in reply and reply["uri"] != args[1]:
        raise Refusal("spotify_failed", "Spotify Soloist answered a different track")
    if reply["ok"] is False:
        raise _Declined("spotify_failed", "Spotify Soloist declined the command")
    if reply.get("error") is not None:
        raise Refusal("spotify_failed", "Spotify Soloist returned conflicting results")
    return {"ok": reply["ok"]}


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

    def run(self, *args: str) -> dict[str, bool]:
        """Accept a wrapper command only on a zero exit and an affirmative reply."""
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
        return _check_reply(proc.stdout, args)


class _Pause(Enum):
    CLEAR = auto()
    DUE = auto()
    UNCONFIRMED = auto()


class SpotifySync:
    """Thread-safe loopback controller syncing the host Spotify client to on-air tracks."""

    def __init__(self, soloist: Soloist):
        self.soloist = soloist
        self._lock = threading.Lock()
        self._current_key: tuple[str, str] | None = None
        self._proc: subprocess.Popen | None = None
        self._attempt: str | None = None
        # A wrapper may owe us a stop even when a failed replacement left
        # no deduplication key. A refused pause needs an explicit retry.
        self._pause = _Pause.CLEAR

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
                except (OSError, subprocess.SubprocessError) as exc:
                    if proc.poll() is None:
                        raise Refusal("spotify_failed", "Soloist exit was not confirmed") from exc
            except OSError as exc:
                if proc.poll() is None:
                    raise Refusal("spotify_failed", "Soloist exit was not confirmed") from exc

    def sync(self, key: str, uri: str, *, force: bool = False) -> dict:
        pair = (key, uri)
        with self._lock:
            if not force and self._current_key == pair:
                if self.soloist.mode != "native":
                    return {"synced": True, "uri": uri, "unchanged": True, "receipt": "wrapper_acknowledged"}
                if self._proc is not None and self._proc.poll() is None:
                    return {"synced": True, "uri": uri, "mode": "native", "unchanged": True,
                            "receipt": "child_running",
                            "attempt_id": self._attempt}
            if self.soloist.mode == "native":
                # Retain the old child and its identity for poll() if the
                # replacement cannot start. Only a successful start supersedes it.
                self._current_key = None
                self._terminate_proc_locked()
                self._proc = self.soloist.start_native_track(uri)
                self._attempt = secrets.token_hex(16)
                self._current_key = pair
                return {"synced": True, "uri": uri, "mode": "native", "pid": self._proc.pid,
                        "attempt_id": self._attempt, "receipt": "child_started"}
            # A forced retry of the same key can fail too. The old
            # acknowledgement no longer describes this request.
            self._current_key = None
            try:
                result = self.soloist.run("play", uri)
            except _Declined:
                # No new stop is due. Keep any previous obligation.
                raise
            except Refusal:
                # An unanswered command might have started the device.
                self._pause = _Pause.DUE
                raise
            self._current_key = pair
            self._pause = _Pause.DUE
            return {"synced": True, "uri": uri, "receipt": "wrapper_acknowledged", "result": result}

    def stop(self, *, again: bool = False, only_unconfirmed: bool = False) -> dict:
        """Raises Refusal if a pause fails. `again` repeats a pause that failed.

        A failed automatic start may clean up its uncertain effect. Under
        the lock, leave a newer confirmed request on the same device alone.
        The station clock waits for its own stops. It never repeats one, because a player
        that does not answer would then hold up every clip.
        """
        with self._lock:
            if only_unconfirmed and self._current_key is not None:
                return {"stopped": False, "reason": "newer_request"}
            self._current_key = None
            if self.soloist.mode == "native":
                if self._proc is None:
                    return {"stopped": True, "unchanged": True}
                self._attempt = None
                self._terminate_proc_locked()
                self._proc = None
                return {"stopped": True, "mode": "native"}
            if self._pause == _Pause.CLEAR:
                return {"stopped": True, "unchanged": True}
            if self._pause == _Pause.UNCONFIRMED and not again:
                return {"stopped": False, "unchanged": True}
            self._pause = _Pause.UNCONFIRMED
            self.soloist.run("pause")
            self._pause = _Pause.CLEAR
            return {"stopped": True}
