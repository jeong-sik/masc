"""Render the next announcement without advancing playback or opening the speaker."""

import asyncio
from contextlib import suppress
import subprocess
import tempfile

from elevenlabs_player import SynthesisError
from protocol import InvalidInput


class SpeechQueue:
    """One show, one renderer. Jobs follow cues even when a reply moves an intro."""

    def __init__(self, player, log_path):
        self.player = player
        self.log_path = log_path
        self.jobs = {}
        self.lock = asyncio.Lock()
        self.renderer = None
        self.rendering = None
        self.foreground = None
        self.stopped = False

    @property
    def failed(self):
        # A failed future announcement does not end the song that's still
        # playing. Only the renderer we are waiting to put on air matters.
        job = self.foreground
        if job is None:
            return False
        if job.done():
            return job.cancelled() or job.exception() is not None
        return self.rendering is job and self.renderer.returncode not in (None, 0)

    def prepare(self, speech):
        if not self.stopped and speech not in self.jobs:
            self.jobs[speech] = asyncio.create_task(self._render(speech))

    async def _render(self, speech):
        async with self.lock:
            if self.stopped:
                return None
            clip = tempfile.TemporaryFile()
            try:
                with tempfile.TemporaryFile() as log:
                    renderer = self.player.render(speech, log, output=clip)
                    self.renderer = renderer
                    self.rendering = asyncio.current_task()
                    try:
                        status = await asyncio.to_thread(renderer.wait)
                    finally:
                        self.rendering = None
                        self.renderer = None
                    # A late stop may race with a provider failure already
                    # observed by wait(). Only our own signal cancels an error.
                    if status and not (self.stopped and status == -renderer.stop_signal):
                        log.seek(0)
                        code = renderer.synthesis_error or f"audio_exit_{status}"
                        raise SynthesisError(code, log.read().decode("utf-8", "replace"))
                    if self.stopped:
                        clip.close()
                        return None
                clip.seek(0)
                return clip
            except BaseException:
                clip.close()
                raise

    async def start(self, speech):
        self.prepare(speech)
        if self.stopped:
            return None
        try:
            self.foreground = self.jobs.pop(speech)
            clip = await self.foreground
        except SynthesisError as failure:
            with suppress(OSError):
                self.log_path.write_text(str(failure), encoding="utf-8")
            raise
        finally:
            self.foreground = None
        if clip is None:
            return None
        with clip:
            if self.stopped:
                return None
            fd = clip.fileno()
            with self.log_path.open("wb") as log:
                return subprocess.Popen([self.player.afplay, f"/dev/fd/{fd}"], pass_fds=(fd,),
                                        stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=log)

    def stop(self):
        if self.stopped:
            return
        self.stopped = True
        if self.renderer is not None:
            self.renderer.kill()

    async def close(self):
        self.stop()
        for job in self.jobs.values():
            # An unplayed cue cannot fail the show or overwrite its diagnostic.
            with suppress(OSError, SynthesisError, InvalidInput):
                clip = await job
                if clip is not None:
                    clip.close()
        self.jobs.clear()
