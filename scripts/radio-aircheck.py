"""Record the two local HLS outputs or feed one local SRT or RTMP receiver."""

from __future__ import annotations

import argparse
import asyncio
import hashlib
import json
import math
import os
import re
import shutil
import subprocess
import time
from datetime import UTC, datetime
from fractions import Fraction
from http.client import HTTPConnection, HTTPException
from pathlib import Path


def current(port: int, channel: str) -> tuple[str, dict]:
    if not 0 < port < 65536 or len(channel) > 64 or not re.fullmatch("[a-z0-9]+(?:-[a-z0-9]+)*", channel):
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
    if (data.get("simulcast") != "available" or not links or output["state"] != "live"
            or data["programme"]["channel"] != channel):
        raise ValueError("This channel has no active HLS output")
    match = re.fullmatch(rf"(/studio/output/{re.escape(channel)}/[0-9a-f]{{32}}/)tv\.m3u8", links["tv"])
    if not match or links["radio"] != match[1] + "radio.m3u8":
        raise ValueError("Unexpected studio playlist address")
    return f"http://127.0.0.1:{port}" + match[1], output


async def stop(process: asyncio.subprocess.Process) -> None:
    if process.returncode is None:
        try:
            process.kill()
        except ProcessLookupError:
            pass
        await process.wait()


async def relay(port: int, channel: str, seconds: int | None, protocol: str, target: int) -> None:
    """One local downstream per process so a stopped destination cannot block its peers."""
    if not 0 < target < 65536 or port == target:
        raise ValueError("Choose a separate receiver port between 1 and 65535")
    base, source = current(port, channel)
    match protocol:
        case "srt":
            # Live SRT normally drops any queued tail at close. Flush
            # packets as they arrive and allow an orderly bounded stop.
            url = f"srt://127.0.0.1:{target}?mode=caller&transtype=live&pkt_size=1316&latency=200000&linger=1"
            mux = ("-f", "mpegts", "-muxdelay", "0", "-flush_packets", "1", url)
        case "rtmp":
            url = f"rtmp://127.0.0.1:{target}/live/{channel}"
            mux = ("-f", "flv", "-flvflags", "no_duration_filesize", url)
        case _:
            raise ValueError("Unknown relay")
    # Never accept arbitrary URLs or keys. Copy existing H.264 and AAC with
    # input pacing. Start at the newest complete segment, not the archive.
    started = time.monotonic()
    process = await asyncio.create_subprocess_exec(
        "ffmpeg", "-nostdin", "-nostats", "-progress", "pipe:1", "-loglevel", "error", "-xerror",
        "-protocol_whitelist", "http,tcp", "-readrate", "1", "-f", "hls", "-live_start_index", "-1",
        "-i", base + "tv.m3u8", *(["-t", str(seconds)] if seconds else []),
        "-map", "0:v:0", "-map", "0:a:0", "-c", "copy", *mux, stdout=asyncio.subprocess.PIPE,
    )
    last = started
    out_us = 0
    try:
        assert process.stdout is not None
        while True:
            # Stream copy has no encoded-frame counter on some FFmpeg
            # builds. Require advancing mux timestamps, not the arrival
            # of another progress message. Also check the owning session
            # when the demuxer already buffered several HLS segments.
            try:
                async with asyncio.timeout(1):
                    line = await process.stdout.readline()
            except TimeoutError:
                line = None
            if line == b"":
                break
            if line is not None and line.startswith(b"out_time_us="):
                value = line.partition(b"=")[2].strip()
                if value.isdigit() and int(value) > out_us:
                    last = time.monotonic()
                    out_us = int(value)
            if line is None or (line and line.startswith(b"progress=")):
                if time.monotonic() - last > 12:
                    raise TimeoutError("The relay has stopped advancing")
                session, _ = await asyncio.to_thread(current, port, channel)
                if session != base:
                    raise RuntimeError("The studio changed publishers")
        async with asyncio.timeout(5):
            code = await process.wait()
        if code or not seconds or out_us / 1e6 < seconds - 1 / source["fps"]:
            raise RuntimeError(f"{protocol.upper()} ended at output timestamp {out_us / 1e6:.3f} s")
    finally:
        await stop(process)
    # Sender timestamps say nothing about decoding at the far end.
    print(json.dumps({"protocol": protocol, "out_time_us": out_us, "elapsed": round(time.monotonic() - started, 3)}))


async def record(base: str, name: str, file: Path, seconds: int) -> float:
    started = time.monotonic()
    process = await asyncio.create_subprocess_exec(
        "ffmpeg", "-nostdin", "-loglevel", "error", "-xerror", "-n",
        "-protocol_whitelist", "http,tcp", "-f", "hls", "-live_start_index", "0",
        "-i", base + name + ".m3u8", "-t", str(seconds), "-map", "0", "-c", "copy",
        "-movflags", "+faststart", str(file),
    )
    try:
        # A missing segment must not leave a recorder blocked indefinitely.
        async with asyncio.timeout(seconds + 30):
            if await process.wait():
                raise RuntimeError(f"Could not record {name}")
    except TimeoutError as exc:
        raise TimeoutError(f"Timed out recording {name}") from exc
    finally:
        await stop(process)
    return round(time.monotonic() - started, 3)


def intervals(log: str, tracks: dict) -> dict[str, list[list[float]]]:
    # FFmpeg emits the end of an ongoing silence at EOF. An ongoing freeze
    # may only have a start. In that case use the last presentation time.
    names = {"silence": "audio", "black": "video", "freeze": "video"}
    windows: dict[str, list[list[float]]] = {k: [] for k, v in names.items() if v in tracks}
    markers = re.finditer(r"\b(silence|black|freeze)_(start|end):\s*([-+.0-9eE]+)", log)
    open_at: dict[str, float] = {}
    for marker in markers:
        kind, edge, value = marker.groups()
        timestamp = max(0.0, float(value))
        if edge == "start":
            open_at[kind] = timestamp
        elif kind in open_at:
            windows[kind].append([open_at.pop(kind), timestamp])
    for kind, start in open_at.items():
        track = tracks[names[kind]]
        windows[kind].append([start, float(track["duration"]) + float(track["start_time"])])
    return windows


# Measurements can overlap live HLS production on the same host.
# Keep remux and relay time-sensitive, give offline decoders lower priority.
_ANALYSIS = ("nice", "-n", "10") if shutil.which("nice") else ()


def measure(file: Path, seconds: int, *, video: bool) -> dict:
    streams = json.loads(subprocess.check_output([
        *_ANALYSIS, "ffprobe", "-loglevel", "error", "-threads", "1", "-count_frames", "-show_entries",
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
    visual = ["-map", "0:v:0", "-vf", "blackdetect=d=1:pic_th=0.98:pix_th=0.1,freezedetect=n=-60dB:d=2"]
    meter = subprocess.run([
        *_ANALYSIS, "ffmpeg", "-nostdin", "-nostats", "-xerror", "-threads", "1", "-filter_threads", "1", "-i", str(file),
        "-map", "0:a:0", "-af", "silencedetect=n=-60dB:d=0.5,loudnorm=print_format=json",
        *(visual if video else []), "-f", "null", "-",
    ], check=True, capture_output=True, text=True)
    stats, _ = json.JSONDecoder().raw_decode(meter.stderr[meter.stderr.rindex("{"):])
    result = {"bytes": file.stat().st_size, "streams": streams, "intervals_s": intervals(meter.stderr, tracks)}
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
    start = datetime.now(UTC)
    try:
        async with asyncio.TaskGroup() as group:
            jobs = {k: group.create_task(record(base, k, path, seconds)) for k, path in paths.items()}
    except* (RuntimeError, OSError) as failures:
        # Report failed renditions together. A cancelled peer is not
        # another failed capture and partial files are never measured.
        raise RuntimeError(". ".join(dict.fromkeys(map(str, failures.exceptions)))) from None
    session, after = current(port, channel)
    if session != base:
        raise RuntimeError("The studio changed publishers during capture")
    report = {
        "started": start.isoformat(), "channel": channel, "seconds_requested": seconds,
        "output_frames": [before["frames"], after["frames"]],
        # The recorder starts inside the live window. These observations
        # cover the wall interval, not the PTS range in the saved files.
        "while_recording": {
            key: after[key] - before[key] for key in ("frames", "held_frames", "slate_frames", "silent_blocks")
        },
        "capture_seconds": {name: job.result() for name, job in jobs.items()},
        **{name: measure(path, seconds, video=name == "tv") for name, path in paths.items()},
    }
    summary = json.dumps(report, indent=2, allow_nan=False)
    (directory / "measurement.json").write_text(summary + "\n")
    page = Path(__file__).with_suffix(".html").read_text(encoding="utf-8")
    page = page.replace("/*MEASUREMENT*/", summary.replace("<", "\\u003c"))
    (directory / "index.html").write_text(page, encoding="utf-8")
    print(summary)


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--port", required=True, type=int, help="The station's private loopback port")
    cli.add_argument("--channel", required=True)
    cli.add_argument("--seconds", type=int, help="Recording duration or optional relay duration")
    mode = cli.add_mutually_exclusive_group(required=True)
    mode.add_argument("--out", type=Path, help="A new private directory for the two recordings")
    mode.add_argument("--srt-port", type=int, help="Local SRT listener for MPEG-TS video and audio")
    mode.add_argument("--rtmp-port", type=int, help="Local RTMP server accepting /live/<channel>")
    args = cli.parse_args()
    if args.seconds is not None and args.seconds <= 0:
        cli.error("--seconds must be positive")
    os.umask(0o077)
    try:
        if args.out:
            if args.seconds is None:
                cli.error("--out requires --seconds")
            asyncio.run(capture(args.port, args.channel, args.seconds, args.out))
        else:
            kind, receiver = ("srt", args.srt_port) if args.srt_port is not None else ("rtmp", args.rtmp_port)
            asyncio.run(relay(args.port, args.channel, args.seconds, kind, receiver))
    except (OSError, ValueError, RuntimeError, HTTPException, subprocess.SubprocessError) as exc:
        cli.exit(1, f"Radio output stopped. {exc}\n")
