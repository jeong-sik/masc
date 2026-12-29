"""Record and measure both active local HLS renditions without controlling the station."""

from __future__ import annotations

import argparse
import asyncio
from datetime import datetime, timezone
from fractions import Fraction
import hashlib
from http.client import HTTPConnection
import json
import math
import os
from pathlib import Path
import re
import subprocess
import time


def current(port: int, channel: str) -> tuple[str, dict]:
    if not 0 < port < 65536 or not re.fullmatch("[a-z0-9-]+", channel):
        raise ValueError("Supply a local port and channel ID")
    connection = HTTPConnection("127.0.0.1", port, timeout=5)
    try:
        connection.request("GET", f"/studio/status?ch={channel}")
        response = connection.getresponse()
        if response.status != 200:
            raise ValueError(f"Studio status returned HTTP {response.status}")
        data = json.load(response)
    finally:
        connection.close()
    transmission = data.get("transmission") or {}
    output = transmission.get("output") or {}
    links = output.get("playlists")
    if not links or output["state"] != "live" or data["programme"]["channel"] != channel:
        raise ValueError("This channel has no active HLS output")
    match = re.fullmatch(rf"(/studio/output/{re.escape(channel)}/[0-9a-f]{{32}}/)tv\.m3u8", links["tv"])
    if not match or links["radio"] != match[1] + "radio.m3u8":
        raise ValueError("Unexpected studio playlist address")
    return f"http://127.0.0.1:{port}" + match[1], output


async def record(base: str, name: str, file: Path, seconds: int) -> float:
    started = time.monotonic()
    process = await asyncio.create_subprocess_exec(
        "ffmpeg", "-nostdin", "-loglevel", "error", "-xerror", "-n",
        "-protocol_whitelist", "http,tcp", "-f", "hls", "-live_start_index", "0",
        "-i", base + name + ".m3u8", "-t", str(seconds), "-map", "0", "-c", "copy",
        "-bsf:a", "aac_adtstoasc", "-movflags", "+faststart", str(file),
    )
    try:
        # A missing segment must not leave a recorder blocked indefinitely.
        async with asyncio.timeout(seconds + 30):
            if await process.wait():
                raise RuntimeError(f"Could not record {name}")
    finally:
        if process.returncode is None:
            try:
                process.kill()
            except ProcessLookupError:
                pass
            await process.wait()
    return round(time.monotonic() - started, 3)


def measure(file: Path, seconds: int, *, video: bool) -> dict:
    streams = json.loads(subprocess.check_output([
        "ffprobe", "-loglevel", "error", "-count_frames", "-show_entries",
        "stream=codec_type,codec_name,width,height,sample_rate,channels,start_time,duration,avg_frame_rate,nb_read_frames",
        "-of", "json", str(file),
    ]))["streams"]
    expected = {"audio": "aac", **({"video": "h264"} if video else {})}
    tracks = {row["codec_type"]: row for row in streams}
    if len(streams) != len(expected) or {k: row["codec_name"] for k, row in tracks.items()} != expected:
        raise ValueError(f"Unexpected tracks in {file.name}")
    for name, track in tracks.items():
        period = (1024 / int(track["sample_rate"]) if name == "audio"
                  else 1 / float(Fraction(track["avg_frame_rate"])))
        if not int(track["nb_read_frames"]) or float(track["duration"]) < seconds - period:
            raise ValueError(f"Incomplete {name} in {file.name}")
    # Read the unmodified AAC through the R128 meter. The filter's output
    # is discarded. No gain changes are written to either recording.
    meter = subprocess.run([
        "ffmpeg", "-nostdin", "-nostats", "-xerror", "-threads", "1", "-i", str(file),
        "-vn", "-af", "loudnorm=print_format=json", "-f", "null", "-",
    ], check=True, capture_output=True, text=True)
    stats, _ = json.JSONDecoder().raw_decode(meter.stderr[meter.stderr.rindex("{"):])
    result = {"bytes": file.stat().st_size, "streams": streams}
    with file.open("rb") as source:
        result["sha256"] = hashlib.file_digest(source, "sha256").hexdigest()
    for field, unit in (("input_i", "integrated_lufs"), ("input_tp", "true_peak_dbtp")):
        value = float(stats[field])
        result[unit] = value if math.isfinite(value) else None
    if video:
        picture = tracks["video"]
        audio = tracks["audio"]
        start = float(picture["start_time"]) - float(audio["start_time"])
        result["video_minus_audio_ms"] = {
            "start": round(start * 1000, 3),
            "end": round((start + float(picture["duration"]) - float(audio["duration"])) * 1000, 3),
        }
    return result


async def capture(port: int, channel: str, seconds: int, directory: Path) -> None:
    if seconds < 1:
        raise ValueError("Choose a positive recording duration")
    base, before = current(port, channel)
    directory.mkdir(mode=0o700, parents=True, exist_ok=False)
    paths = {"tv": directory / "tv.mp4", "radio": directory / "radio.m4a"}
    start = datetime.now(timezone.utc)
    async with asyncio.TaskGroup() as group:
        jobs = {k: group.create_task(record(base, k, path, seconds)) for k, path in paths.items()}
    session, after = current(port, channel)
    if session != base:
        raise RuntimeError("The studio changed publishers during capture")
    report = {
        "started": start.isoformat(), "channel": channel, "seconds_requested": seconds,
        "output_frames": [before["frames"], after["frames"]],
        "capture_seconds": {name: job.result() for name, job in jobs.items()},
        **{name: measure(path, seconds, video=name == "tv") for name, path in paths.items()},
    }
    summary = json.dumps(report, indent=2, allow_nan=False)
    (directory / "measurement.json").write_text(summary + "\n")
    print(summary)


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--port", required=True, type=int, help="The station's private loopback port")
    cli.add_argument("--channel", required=True)
    cli.add_argument("--seconds", required=True, type=int, help="Duration from the first available segment")
    cli.add_argument("--out", required=True, type=Path, help="A new private directory for the two recordings")
    args = cli.parse_args()
    os.umask(0o077)
    asyncio.run(capture(args.port, args.channel, args.seconds, args.out))
