"""Receive actual SRT and RTMP on loopback alongside the HLS aircheck."""

from __future__ import annotations

import asyncio
import json
import shutil
import socket
import subprocess
import sys
from difflib import SequenceMatcher
from itertools import pairwise
from pathlib import Path

ANALYSIS = ("nice", "-n", "10") if shutil.which("nice") else ()
INTERRUPTED = ("interrupted", "srt-interrupted")


def fingerprints(path: Path) -> tuple[list[str], list[str]]:
    # Hash the decoded pictures and PCM packets. A remux changes container
    # timestamps, possibly also the first AAC packet's decoder history.
    raw = subprocess.check_output([
        *ANALYSIS, "ffmpeg", "-nostdin", "-loglevel", "error", "-xerror", "-threads", "1", "-filter_threads", "1",
        "-i", str(path), "-map", "0:v:0", "-map", "0:a:0", "-threads", "1",
        "-fps_mode:v", "passthrough", "-f", "framehash", "-hash", "sha256", "pipe:1",
    ], text=True)
    media: tuple[list[str], list[str]] = ([], [])
    for line in raw.splitlines():
        if line and not line.startswith("#"):
            stream, _, _, _, _, digest = line.split(",")
            media[int(stream)].append(digest.strip())
    return media


def compare(folder: Path, fps: int, receipts: list[dict]) -> None:
    reference = fingerprints(folder / "recording" / "tv.mp4")
    for receipt in receipts:
        path = folder / (receipt["name"] + ".mp4")
        received = fingerprints(path)
        receipt["bytes"] = path.stat().st_size
        packets = json.loads(subprocess.check_output([
            *ANALYSIS, "ffprobe", "-v", "error", "-show_packets", "-show_entries",
            "packet=codec_type,pts_time", "-of", "json", str(path),
        ]))["packets"]
        for i, (kind, rate) in enumerate((("video", fps), ("audio", 48000 / 1024))):
            sample = received[i]
            match = SequenceMatcher(None, reference[i], sample, autojunk=False).find_longest_match()
            times = [float(p["pts_time"]) for p in packets if p["codec_type"] == kind]
            gaps = [b - a for a, b in pairwise(times)]
            receipt[kind] = {
                "first_pts_s": times[0], "last_pts_s": times[-1],
                "min_gap_ms": round(min(gaps) * 1000, 3), "max_gap_ms": round(max(gaps) * 1000, 3),
                "received": len(sample), "contiguous_matches": match.size,
                "first_match_s": round(match.a / rate, 3), "matched_s": round(match.size / rate, 3),
            }
    (folder / "links.json").write_text(json.dumps(receipts, indent=2) + "\n")
    print(receipts, flush=True)
    for receipt in receipts:
        interrupted = receipt["name"] in INTERRUPTED
        assert receipt["receiver_exit"] == 0 and (receipt["sender_exit"] != 0) == interrupted, receipt
        # At a clean bounded stop the receiver must keep the last
        # picture as well as the last complete AAC packet.
        seconds = 4 if interrupted else 16
        if receipt["name"] in ("rtmp", "rtmp-slow"):
            assert receipt["sender"]["reply_drain_s"] is not None, receipt
            assert receipt["sender"]["forwarded_bytes"] > 0, receipt
        for kind, rate in (("audio", 48000 / 1024), ("video", fps)):
            assert receipt[kind]["received"] == round(seconds * rate), receipt
            assert receipt[kind]["contiguous_matches"] == receipt[kind]["received"], receipt
            assert 0 < receipt[kind]["min_gap_ms"] <= receipt[kind]["max_gap_ms"] < 2000 / rate, receipt
    check_receiver_files(folder, fps)


def check_receiver_files(folder: Path, fps: int) -> None:
    """An orderly sender close by itself is never proof of the receiver's file."""
    script = Path(__file__).resolve().parents[2] / "scripts" / "radio-check-receiver.py"
    for name in INTERRUPTED:
        assert not (folder / ("reference-" + name) / "sent.json").exists()
    for protocol in ("srt", "rtmp"):
        source = folder / ("reference-" + protocol)
        command = [sys.executable, "-B", script, "--reference", source, "--received", folder / (protocol + ".mp4")]
        if protocol == "rtmp":
            # Mix the good receiver with an actual interrupted connection
            # and a mistaken attempt to verify the reference against itself.
            command.extend([folder / "interrupted.mp4", source / "reference.mp4"])
        checked = subprocess.run(command, capture_output=True, timeout=120, check=False)
        (folder / (protocol + "-receipt.json")).write_bytes(checked.stdout)
        assert checked.returncode == int(protocol == "rtmp"), checked.stderr
        result = json.loads(checked.stdout)
        assert result["verified"] == (protocol == "srt"), result
        first, *rejected = result["receivers"]
        assert first["verified"] and first["video"]["matched_in_order"] == fps * 16, first
        assert first["audio"]["matched_in_order"] == 750, first
        if protocol == "rtmp":
            partial, same_file = rejected
            assert not partial["verified"] and partial["video"]["received"] == fps * 4, partial
            assert not same_file["verified"] and same_file["error"], same_file


async def receive(script: Path, radio: int, folder: Path, name: str) -> dict:
    srt = name in ("srt", "srt-interrupted")
    with socket.socket(type=socket.SOCK_DGRAM if srt else socket.SOCK_STREAM) as sock:
        sock.bind(("127.0.0.1", 0))
        port = sock.getsockname()[1]
    if srt:
        source = ["-i", f"srt://127.0.0.1:{port}?mode=listener&latency=200000&listen_timeout=12000000"]
    else:
        pace = ["-readrate", "0.87"] if name == "rtmp-slow" else []
        source = ["-listen", "1", "-timeout", "12", *pace, "-i", f"rtmp://127.0.0.1:{port}/live/main"]
    # Close one receiver of each protocol after four seconds. Request
    # more than the fixture lifetime so a sender that keeps recording
    # to disk after receiver loss cannot pass by reaching its time limit.
    stop = ["-t", "4"] if name in INTERRUPTED else []
    seconds = "60" if name in INTERRUPTED else "16"
    save = [] if name == "rtmp-slow" else ["--save-reference", folder / ("reference-" + name)]
    processes = []
    try:
        listener = await asyncio.create_subprocess_exec(
            "ffmpeg", "-nostdin", "-loglevel", "error", "-n", *source,
            "-map", "0:v:0", "-map", "0:a:0", "-c", "copy", *stop, "-movflags", "+faststart",
            folder / (name + ".mp4"), stderr=asyncio.subprocess.PIPE,
        )
        processes.append(listener)
        sender = await asyncio.create_subprocess_exec(
            sys.executable, "-B", script, "--port", str(radio), "--channel", "main", "--seconds", seconds,
            "--srt-port" if srt else "--rtmp-port", str(port), *save,
            stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE,
        )
        processes.append(sender)
        async with asyncio.timeout(35):
            (_, incoming), (stats, outgoing) = await asyncio.gather(listener.communicate(), sender.communicate())
        (folder / (name + ".log")).write_bytes(incoming + outgoing + stats)
        return {
            "name": name, "receiver_exit": listener.returncode, "sender_exit": sender.returncode,
            "sender": json.loads(stats) if stats else None,
        }
    finally:
        for child in processes:
            if child.returncode is None:
                try:
                    child.kill()
                except ProcessLookupError:
                    pass
                await child.wait()


async def exercise(script: Path, port: int, folder: Path) -> list[dict]:
    async with asyncio.TaskGroup() as group:
        names = ("srt", "rtmp", "rtmp-slow", *INTERRUPTED)
        jobs = [group.create_task(receive(script, port, folder, name)) for name in names]
    # The other channel has no live studio. The operator must still be
    # able to reuse the requested path after correcting the channel.
    absent = folder / "inactive-channel"
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        receiver = sock.getsockname()[1]
        failed = await asyncio.create_subprocess_exec(
            sys.executable, "-B", script, "--port", str(port), "--channel", "cinema", "--seconds", "1",
            "--rtmp-port", str(receiver), "--save-reference", absent,
            stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE,
        )
        output, error = await failed.communicate()
        assert failed.returncode == 1 and not output and error and not absent.exists(), error
    return [job.result() for job in jobs]
