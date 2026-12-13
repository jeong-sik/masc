"""Single-use, local text-to-speech production. Music never enters the encoder."""

import asyncio
from dataclasses import dataclass
import hashlib
import os
from pathlib import Path
import tempfile

from exchange import token


async def pipe(command, data):
    child = await asyncio.create_subprocess_exec(*command, stdin=asyncio.subprocess.PIPE,
                                                 stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.DEVNULL)
    try:
        out, _ = await child.communicate(data)
        if child.returncode != 0 or not out:
            raise ValueError("Local voice unavailable")
        return out
    finally:
        if child.returncode is None:
            try:
                child.kill()
            except ProcessLookupError:
                pass
            await child.wait()


@dataclass(frozen=True)
class Recording:
    body: bytes
    seconds: float

    @property
    def digest(self):
        return hashlib.sha256(self.body).hexdigest()

    def save(self, folder, key):
        # The host's single approved live ticket is the recording identity.
        # It never becomes an address for replay.
        target = folder / (token(key) + ".mp3")
        with tempfile.TemporaryDirectory(dir=folder) as tmp:
            part = Path(tmp) / "one.mp3"
            with part.open("xb") as stream:
                os.fchmod(stream.fileno(), 0o600)
                stream.write(self.body)
            part.replace(target)


class Voice:
    def __init__(self, python, model, ffmpeg, style):
        self.speak = (python, "-I", "-B", Path(__file__).with_name("say_live.py"),
                      "--model", model, "--style", style)
        self.encode = (ffmpeg, "-v", "error", "-nostdin", "-f", "wav", "-i", "pipe:0", "-vn", "-ar", "24000",
                       "-af", "loudnorm=I=-17:TP=-2:LRA=9", "-ac", "1", "-c:a", "libmp3lame", "-b:a", "64k", "-id3v2_version", "0",
                       "-write_xing", "0", "-f", "mp3", "pipe:1")

    async def produce(self, words):
        async with asyncio.timeout(45):
            wav = await pipe(self.speak, words.encode())
            audio = await pipe(self.encode, wav)
        return self.check(audio)

    @staticmethod
    def check(audio):
        # 64 kbit/s CBR at 24 kHz. MPEG-2 Layer III frames span 24 ms.
        if (not audio or len(audio) % 192
                or any(audio[i:i+2] != b"\xff\xf3" or audio[i+2] & 0xfe != 0x84
                       or audio[i+3] & 0xc0 != 0xc0 for i in range(0, len(audio), 192))):
            raise ValueError("Incomplete voice audio")
        return Recording(audio, len(audio) / 8000)
