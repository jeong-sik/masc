"""Choose and follow a common start for the studio's rolling fMP4 recordings."""

from __future__ import annotations

import asyncio
import re
from decimal import Decimal
from http.client import HTTPConnection, HTTPException
from typing import NamedTuple
from urllib.parse import urlsplit


class Window(NamedTuple):
    first: int
    files: tuple[str, ...]
    durations: tuple[Decimal, ...]

    @property
    def end(self) -> int:
        return self.first + len(self.files)


def playlist(body: bytes, name: str) -> Window | None:
    lines = re.split(r"\r?\n", body.decode("utf-8"))
    if not lines or lines[0] != "#EXTM3U":
        raise ValueError("Missing studio playlist header")
    # Finished renditions have fixed start positions. Do not slide one
    # against the other to conceal a disagreement in an existing recording.
    if "#EXT-X-ENDLIST" in lines:
        if lines.count("#EXT-X-ENDLIST") != 1 or any(lines[lines.index("#EXT-X-ENDLIST") + 1:]):
            raise ValueError("Invalid studio playlist ending")
        return None
    if name not in ("tv", "radio"):
        raise ValueError("Unknown studio output")
    # Same rolling fMP4 format as studio_fragments.mjs.
    first: int | None = None
    target: int | None = None
    mapped = False
    pending: Decimal | None = None
    files: list[str] = []
    durations: list[Decimal] = []
    for line in lines[1:]:
        if not line or (line.startswith("#") and not line.startswith("#EXT")):
            continue
        if line == "#EXT-X-INDEPENDENT-SEGMENTS" or line.startswith(("#EXT-X-VERSION:", "#EXT-X-PROGRAM-DATE-TIME:")):
            continue
        if first is None and (match := re.fullmatch(r"#EXT-X-MEDIA-SEQUENCE:([0-9]+)", line)):
            first = int(match[1])
        elif target is None and (match := re.fullmatch(r"#EXT-X-TARGETDURATION:([0-9]+)", line)):
            target = int(match[1])
        elif not mapped and line == f'#EXT-X-MAP:URI="init_{name}.mp4"':
            mapped = True
        elif pending is None and (match := re.fullmatch(r"#EXTINF:([0-9]+(?:\.[0-9]{1,6})?),", line)):
            pending = Decimal(match[1])
            if (first is None or target is None or not 1 <= target <= 6 or not mapped
                    or not 0 < pending < target + Decimal(".5")):
                raise ValueError("Invalid studio header or duration")
        else:
            item = re.fullmatch(rf"{name}-([0-9]+)\.m4s", line)
            if pending is None or first is None or not item or int(item[1]) != first + len(files):
                raise ValueError("Unsupported or discontinuous studio playlist")
            files.append(line)
            durations.append(pending)
            pending = None
    # The browser must be able to resume at the same exact sequence.
    if pending is not None or first is None or not files or first + len(files) >= 2**53:
        raise ValueError("Invalid studio media window")
    return Window(first, tuple(files), tuple(durations))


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
        # Feed through the cut using the publisher's actual EXTINF times.
        # If the cut is exactly on a boundary include the following fragment
        # so FFmpeg can inspect the AAC packet spanning that boundary.
        elapsed = Decimal(0)
        number = self.start
        while elapsed <= seconds:
            while number >= available.end:
                await asyncio.sleep(.5)
                current = await window(base, name)
                if current is None:
                    raise RuntimeError(f"The live {name} playlist ended")
                available = current
            if number < available.first:
                raise RuntimeError(f"The {name} playlist lost segment {number}")
            index = number - available.first
            await write(available.files[index])
            elapsed += available.durations[index]
            number += 1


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
