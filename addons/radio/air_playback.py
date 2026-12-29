"""Local playback monitor and shared internal state types for AirEngine."""

from __future__ import annotations

import asyncio
import inspect
import logging
import os
import shutil
import subprocess
import threading
from dataclasses import dataclass, field
from enum import Enum, auto
from pathlib import Path

from models import SegmentStatus, TrackSource

LOG = logging.getLogger("radio.air")


# At most this many aired turns of one panel conversation, the newest kept.
# A guest reads them as thread_history and a host as panel_thread.
THREAD_HISTORY_TURNS = 10
# A chapter's song comes from what presenters played on the channel this week (RFC #59600 §2.3).
def _safe_unlink(path: Path):
    try:
        path.unlink(missing_ok=True)
    except OSError:
        pass


class LocalPlayback:
    """Optional synchronized local speaker & host Spotify output for one monitored channel."""

    def __init__(
        self,
        *,
        enabled: bool = False,
        music_dir: Path | None = None,
        vault_root: Path | None = None,
        vault_file_fn=None,
        spotify_sync=None,
    ):
        self.enabled = enabled
        self.music_dir = music_dir.resolve() if music_dir and music_dir.exists() else None
        self.vault_root = vault_root.resolve() if vault_root and vault_root.exists() else None
        self.vault_file_fn = vault_file_fn
        self.spotify_sync = spotify_sync
        self.afplay = shutil.which("afplay", path=os.defpath)
        self._state_lock = threading.Lock()
        self._op_lock = threading.Lock()
        self._gen: int = 0
        self._proc: subprocess.Popen | None = None
        self._playing_channel: str | None = None

    @property
    def playing_channel(self) -> str | None:
        with self._state_lock:
            return self._playing_channel

    def _bump_gen(self, channel: str | None) -> int:
        with self._state_lock:
            self._gen += 1
            self._playing_channel = channel
            return self._gen

    def _current_gen(self) -> int:
        with self._state_lock:
            return self._gen

    def _stop_proc_locked(self):
        proc = self._proc
        self._proc = None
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

    def _stop_sync(self, gen: int):
        with self._op_lock:
            if gen != self._current_gen():
                return
            self._stop_proc_locked()
            if self.spotify_sync is not None and gen == self._current_gen():
                try:
                    self.spotify_sync.stop()
                except Exception as exc:
                    LOG.warning("Spotify Soloist stop failed: %s", exc)

    async def stop_async(self):
        with self._state_lock:
            had_state = self._playing_channel is not None or self._proc is not None
        if not self.enabled and self.spotify_sync is None and not had_state:
            return
        gen = self._bump_gen(None)
        await asyncio.to_thread(self._stop_sync, gen)

    def _start_file_sync(self, gen: int, target: Path, allowed_root: Path, *, may_start=None):
        with self._op_lock:
            if gen != self._current_gen():
                return
            if self.spotify_sync is not None:
                try:
                    self.spotify_sync.stop()
                except Exception as exc:
                    LOG.warning("Spotify Soloist stop failed: %s", exc)
            self._stop_proc_locked()
            if gen != self._current_gen() or not self.enabled or not self.afplay:
                return
            try:
                resolved = target.resolve(strict=True)
                root = allowed_root.resolve(strict=True)
                if not resolved.is_file() or not resolved.is_relative_to(root):
                    LOG.warning("Refusing to play audio outside allowed root: %s", target.name)
                    return
                path_str = str(resolved)
                if (not path_str.startswith("/") or gen != self._current_gen()
                        or (may_start is not None and not may_start())):
                    return
                self._proc = subprocess.Popen(
                    [self.afplay, path_str],
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                )
            except OSError as exc:
                LOG.warning("Local audio playback failed: %s", exc)
                self._proc = None
                with self._state_lock:
                    if self._gen == gen:
                        self._playing_channel = None

    def _start_spotify_sync(self, gen: int, sync_key: str, uri: str):
        with self._op_lock:
            if gen != self._current_gen():
                return
            self._stop_proc_locked()
            if self.spotify_sync is None or gen != self._current_gen():
                return
            try:
                self.spotify_sync.sync(sync_key, uri)
            except Exception as exc:
                LOG.warning("Spotify Soloist sync failed: %s", exc)
                try:
                    # A lost reply could still have started the device. The
                    # controller decides whether the request still needs a stop.
                    self.spotify_sync.stop(only_unconfirmed=True)
                except Exception as stop_error:
                    LOG.warning("Spotify Soloist cleanup failed: %s", stop_error)
                with self._state_lock:
                    if self._gen == gen:
                        self._playing_channel = None
                return
            # If stop_async() or another segment superseded us while soloist ran, stop immediately
            if gen != self._current_gen():
                try:
                    self.spotify_sync.stop()
                except Exception as exc:
                    LOG.warning("Spotify Soloist stop failed: %s", exc)

    async def play_segment_async(self, seg: dict, audio_dir: Path, *, may_start=None):
        if not self.enabled and self.spotify_sync is None:
            return
        ch_id = seg.get("channel")
        if seg.get("audio_file"):
            gen = self._bump_gen(ch_id)
            options = {"may_start": may_start} if may_start is not None else {}
            await asyncio.to_thread(self._start_file_sync, gen, audio_dir / seg["audio_file"], audio_dir, **options)
            return
        tr = seg.get("track")
        if tr and tr.get("source") == TrackSource.SPOTIFY and self.spotify_sync is not None:
            gen = self._bump_gen(ch_id)
            await asyncio.to_thread(self._start_spotify_sync, gen, f"seg:{seg['id']}", tr["id"])
            return
        if tr and tr.get("source") == TrackSource.LOCAL and tr.get("local_path") and self.music_dir:
            gen = self._bump_gen(ch_id)
            await asyncio.to_thread(self._start_file_sync, gen, Path(tr["local_path"]), self.music_dir)
            return
        if tr and tr.get("source") == TrackSource.VAULT and self.vault_root and self.vault_file_fn:
            asset_id = str(tr["id"]).removeprefix("vault:")
            gen = self._bump_gen(ch_id)
            try:
                res = self.vault_file_fn(asset_id)
                vpath = await res if inspect.isawaitable(res) else res
            except BaseException:
                with self._state_lock:
                    if self._gen == gen:
                        self._playing_channel = None
                raise
            if gen != self._current_gen():
                return
            if vpath is not None:
                await asyncio.to_thread(self._start_file_sync, gen, vpath, self.vault_root)
                return
            with self._state_lock:
                if self._gen == gen:
                    self._playing_channel = None
            await asyncio.to_thread(self._stop_sync, gen)
            return
        await self.stop_async()


@dataclass
class _Booth:
    lock: asyncio.Lock = field(default_factory=asyncio.Lock)
    # STOP ends the session. Work that began in it can no longer reach the queue.
    session: object = field(default_factory=object)
    preparing_track: str | None = None
    preparing_request: tuple[str, str] | None = None
    ad_lib_programme: str | None = None
    fill_id: str | None = None


class HeadCut(Enum):
    """Why the clock takes a queued item off the queue instead of starting it."""
    PROGRAMME = auto()  # stale, late or another programme's, or its question never aired
    NEWS = auto()  # the bulletin no longer fits its deadline
    RECORDING = auto()  # no playable recording
    TRACK = auto()  # the song lost its introduction or its reserve place
    REPLY = auto()  # a prepared question whose answer is not ready

    @property
    def status(self) -> SegmentStatus:
        return SegmentStatus.FAILED if self is HeadCut.RECORDING else SegmentStatus.CANCELLED


@dataclass(frozen=True, slots=True)
class _PanelWindow:
    """A ready exchange yields only to a timed booking that fits the original window."""
    seconds: float = 0
    ready: bool = False

    @property
    def wait(self) -> float:
        return 0 if self.ready else self.seconds
