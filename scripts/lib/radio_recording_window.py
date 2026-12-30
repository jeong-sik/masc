"""Choose and follow a common start for the studio's rolling fMP4 recordings."""

from __future__ import annotations

import asyncio
import re
from http.client import HTTPConnection, HTTPException
from typing import NamedTuple
from urllib.parse import urlsplit


class Window(NamedTuple):
    first: int
    files: tuple[str, ...]

    @property
    def end(self) -> int:
        return self.first + len(self.files)


def playlist(body: bytes, name: str) -> Window | None:
    lines = body.decode("utf-8").splitlines()
    if not lines or lines[0] != "#EXTM3U":
        raise ValueError("Missing studio playlist header")
    # Finished renditions have fixed start positions. Do not slide one
    # against the other to conceal a disagreement in an existing recording.
    if "#EXT-X-ENDLIST" in lines:
        return None
    first, = (int(line.partition(":")[2]) for line in lines if line.startswith("#EXT-X-MEDIA-SEQUENCE:"))
    files = tuple(line for line in lines if line and not line.startswith("#"))
    maps = [s for s in lines if s.startswith("#EXT-X-MAP:")]
    if any(s.startswith(("#EXT-X-DISCONTINUITY", "#EXT-X-KEY:", "#EXT-X-BYTERANGE:")) for s in lines):
        raise ValueError("Unsupported change in the studio playlist")
    if first < 0 or not files or maps != [f'#EXT-X-MAP:URI="init_{name}.mp4"']:
        raise ValueError("Missing studio media sequence or initialization")
    for number, item in enumerate(files, first):
        match = re.fullmatch(rf"{name}-([0-9]+)\.m4s", item)
        if not match or int(match[1]) != number:
            raise ValueError("Discontinuous or invalid studio media sequence")
    return Window(first, files)


def read(base: str, file: str) -> bytes:
    # base has already been bound to one local publisher by current().
    # Do not follow redirects, remote segment URLs or a new publisher.
    parts = urlsplit(base)
    connection = HTTPConnection("127.0.0.1", parts.port, timeout=5)
    limit = 65536 if file.endswith(".m3u8") else 16 * 1024 * 1024
    try:
        connection.request("GET", parts.path + file)
        response = connection.getresponse()
        if response.status != 200:
            raise RuntimeError(f"Studio returned HTTP {response.status} reading {file}")
        body = response.read(limit + 1)
        if not body or len(body) > limit or response.length:
            raise RuntimeError(f"Invalid size reading {file}")
        return body
    except (HTTPException, OSError) as exc:
        raise RuntimeError(f"Studio failed while reading {file}") from exc
    finally:
        connection.close()


async def window(base: str, name: str) -> Window | None:
    raw = await asyncio.to_thread(read, base, name + ".m3u8")
    try:
        return playlist(raw, name)
    except ValueError as exc:
        raise RuntimeError(f"Invalid {name} playlist") from exc


class Input(NamedTuple):
    start: int
    initial: Window

    async def send(self, base: str, name: str, sink: asyncio.StreamWriter, seconds: int) -> None:
        """Feed init and consecutive fragments to FFmpeg's streaming MOV demuxer."""
        async def write(file: str) -> None:
            data = await asyncio.to_thread(read, base, file)
            sink.write(data)
            await sink.drain()

        await write(f"init_{name}.mp4")
        available = self.initial
        # The studio uses two-second segments. For an even duration let
        # FFmpeg see the AAC packet straddling the cut in the next segment.
        for number in range(self.start, self.start + seconds // 2 + 1):
            while number >= available.end:
                await asyncio.sleep(.5)
                current = await window(base, name)
                if current is None:
                    raise RuntimeError(f"The live {name} playlist ended")
                available = current
            if number < available.first:
                raise RuntimeError(f"The {name} playlist lost segment {number}")
            await write(available.files[number - available.first])


async def pair(base: str) -> dict[str, Input | None]:
    tv, radio = await asyncio.gather(window(base, "tv"), window(base, "radio"))
    if tv is None and radio is None:
        return {"tv": None, "radio": None}
    if tv is None or radio is None:
        raise RuntimeError("Only one live studio playlist is available")
    # The studio numbers both renditions from zero on one encoder clock.
    # Sequence selects the fragments. The AAC timestamps and hashes still
    # decide whether the two recordings actually match.
    first = max(tv.first, radio.first)
    if first >= min(tv.end, radio.end):
        raise RuntimeError("No common starting segment in the live studio playlists")
    return {"tv": Input(first, tv), "radio": Input(first, radio)}
