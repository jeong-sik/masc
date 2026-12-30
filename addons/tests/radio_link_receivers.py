"""Receive actual SRT and RTMP on loopback alongside the HLS aircheck."""

from __future__ import annotations

import asyncio
import json
import shutil
import socket
import subprocess
import sys
from contextlib import ExitStack
from difflib import SequenceMatcher
from itertools import pairwise
from pathlib import Path
from tempfile import TemporaryDirectory

ANALYSIS = ("nice", "-n", "10") if shutil.which("nice") else ()
INTERRUPTED = ("interrupted", "srt-interrupted")
SRT = ("srt", "srt-interrupted")


def fingerprints(path: Path, *, audio_only: bool = False) -> tuple[list[str], list[str]]:
    video = [] if audio_only else ["-map", "0:v:0", "-fps_mode:v", "passthrough"]
    raw = subprocess.check_output([
        *ANALYSIS, "ffmpeg", "-nostdin", "-loglevel", "error", "-xerror", "-threads", "1", "-filter_threads", "1",
        "-i", str(path), *video, "-map", "0:a:0", "-c:a", "pcm_s16le", "-threads", "1",
        "-f", "framehash", "-hash", "sha256", "pipe:1",
    ], text=True)
    media: tuple[list[str], list[str]] = ([], [])
    for line in raw.splitlines():
        if line and not line.startswith("#"):
            stream, _, _, _, _, digest = line.split(",")
            media[1 if audio_only else int(stream)].append(digest.strip())
    return media


def packets(path: Path) -> dict[str, list[dict]]:
    rows = json.loads(subprocess.check_output([
        *ANALYSIS, "ffprobe", "-v", "error", "-show_packets", "-show_data_hash", "sha256",
        "-show_entries", "packet=codec_type,pts,pts_time,data_hash:stream=codec_type,time_base", "-of", "json", str(path),
    ]))
    assert [t["time_base"] for t in rows["streams"] if t["codec_type"] == "audio"] == ["1/48000"]
    return {
        kind: [p for p in rows["packets"] if p["codec_type"] == kind]
        for kind in ("video", "audio")
    }


def check_audio(
    master: Path, source: dict[str, list[dict]], observed: dict[str, list[dict]],
    picture: int, original: list[str], received: list[str],
) -> tuple[int, int]:
    # Anchor the join to the matching picture. Do not search for the
    # longest audio match, especially during silence and steady tones.
    audio = source["audio"]
    delta = float(observed["audio"][0]["pts_time"]) - float(observed["video"][0]["pts_time"])
    position = float(source["video"][picture]["pts_time"]) + delta - float(audio[0]["pts_time"])
    index = round(position * 48000 / 1024)
    count = len(observed["audio"])
    # A 4 s receiver stops by timestamp, so dropping audio at its head
    # also shortens the expected count. Never accept a lost first block.
    first_sample = observed["audio"][0]["pts"]
    assert 0 <= first_sample < 1024 and (picture > 0 or index == 0), ("first AAC sample", first_sample, index, count)
    assert index >= 0 and index + count <= len(audio), (index, count, len(audio))
    expected = [p["data_hash"] for p in audio[index:index + count]]
    assert [p["data_hash"] for p in observed["audio"]] == expected, ("AAC payload", index, count)
    pcm = original[:count]
    if index:
        # A new AAC decoder has no state from earlier access units. Cut the
        # *source* without re-encoding and verify every packet again before
        # comparing PCM, including the very first and last received blocks.
        with TemporaryDirectory(dir=master.parent) as tmp:
            window = Path(tmp) / "window.m4a"
            start = float(audio[index]["pts_time"]) - 512 / 48000
            subprocess.run([
                *ANALYSIS, "ffmpeg", "-nostdin", "-loglevel", "error", "-xerror", "-threads", "1",
                "-i", master, "-map", "0:a:0", "-ss", str(start), "-c:a", "copy",
                "-frames:a", str(count), "-avoid_negative_ts", "make_zero", window,
            ], check=True)
            assert [p["data_hash"] for p in packets(window)["audio"]] == expected, (index, count)
            pcm = fingerprints(window, audio_only=True)[1]
    assert len(received) == count and received == pcm, ("decoded PCM", index, count)
    return index, len(pcm)


def inspect_link(
    path: Path, master: Path, source: dict[str, list[dict]], reference: tuple[list[str], list[str]],
    fps: int, receipt: dict,
) -> None:
    receipt["bytes"] = path.stat().st_size
    observed = packets(path)
    for kind in ("video", "audio"):
        times = [float(p["pts_time"]) for p in observed[kind]]
        receipt[kind] = {"received": len(times)}
        assert len(times) >= 2, (kind, len(times))
        gaps = [b - a for a, b in pairwise(times)]
        receipt[kind].update(
            first_pts_s=times[0], last_pts_s=times[-1],
            min_gap_ms=round(min(gaps) * 1000, 3), max_gap_ms=round(max(gaps) * 1000, 3),
        )
    received = fingerprints(path)
    video = SequenceMatcher(None, reference[0], received[0], autojunk=False).find_longest_match()
    receipt["video"].update(
        contiguous_matches=video.size, first_match_s=round(video.a / fps, 3),
        matched_s=round(video.size / fps, 3), source_frames=len(reference[0]),
    )
    assert video.size == len(received[0]) == len(observed["video"]), video
    audio, blocks = check_audio(master, source, observed, video.a, reference[1], received[1])
    receipt["source_aac_index"] = audio
    receipt["audio"]["first_sample"] = observed["audio"][0]["pts"]
    receipt["audio"].update(
        contiguous_matches=blocks, first_match_s=round(audio * 1024 / 48000, 3),
        matched_s=round(blocks * 1024 / 48000, 3),
    )


def audio_packets(seconds: int, start: int) -> int:
    # An AAC access unit exactly at the receiver's stop is excluded.
    return (seconds * 48000 - start + 1023) // 1024


def compare(folder: Path, fps: int, receipts: list[dict]) -> None:
    master = folder / "recording" / "tv.mp4"
    reference = fingerprints(master)
    source = packets(master)
    failures = {}
    for receipt in receipts:
        name = receipt["name"]
        try:
            inspect_link(folder / (name + ".mp4"), master, source, reference, fps, receipt)
        except (AssertionError, IndexError, KeyError, OSError, ValueError, subprocess.SubprocessError) as exc:
            # Keep each receiver's observed clocks and counts on disk even
            # if another path is broken or the reference ends too early.
            failures[name] = receipt["failure"] = f"{type(exc).__name__}: {exc}"
    (folder / "links.json").write_text(json.dumps(receipts, indent=2) + "\n")
    print(receipts, flush=True)
    assert not failures, failures
    for receipt in receipts:
        interrupted = receipt["name"] in INTERRUPTED
        assert receipt["receiver_exit"] == 0 and (receipt["sender_exit"] != 0) == interrupted, receipt
        # At a clean bounded stop the receiver must keep the last
        # picture as well as the last complete AAC packet.
        seconds = 4 if interrupted else 16
        if receipt["name"] in ("rtmp", "rtmp-slow"):
            assert receipt["sender"]["reply_drain_s"] is not None, receipt
            assert receipt["sender"]["forwarded_bytes"] > 0, receipt
        start = receipt["audio"]["first_sample"] if interrupted else 0
        assert receipt["audio"]["received"] == audio_packets(seconds, start), receipt
        assert receipt["video"]["received"] == seconds * fps, receipt
        for kind, rate in (("audio", 48000 / 1024), ("video", fps)):
            assert 0 < receipt[kind]["min_gap_ms"] <= receipt[kind]["max_gap_ms"] < 2000 / rate, receipt
    check_receiver_files(folder, fps)
    if fps == 30:
        check_half_block_cut(folder)


def check_receiver_files(folder: Path, fps: int) -> None:
    """An orderly sender close by itself is never proof of the receiver's file."""
    script = Path(__file__).resolve().parents[2] / "scripts" / "radio-check-receiver.py"
    for name in INTERRUPTED:
        assert not (folder / ("reference-" + name) / "sent.json").exists()
    for protocol in ("srt", "rtmp"):
        source = folder / ("reference-" + protocol)
        command = [sys.executable, "-B", script, "--reference", source, "--received", folder / (protocol + ".mp4")]
        if protocol == "rtmp":
            # Try both a byte copy and a remux of the sender's local file.
            # Moving the MP4 index changes the digest but retains the label.
            original = source / "reference.mp4"
            duplicate = folder / "duplicate.mp4"
            shutil.copyfile(original, duplicate)
            remux = folder / "remux.mp4"
            subprocess.run([
                *ANALYSIS, "ffmpeg", "-nostdin", "-loglevel", "error", "-xerror", "-n",
                "-i", original, "-map", "0", "-c", "copy", "-movflags", "+faststart", remux,
            ], check=True)
            before, after = packets(original), packets(remux)
            for kind in ("video", "audio"):
                assert [p["data_hash"] for p in before[kind]] == [p["data_hash"] for p in after[kind]]
            command.extend([folder / "interrupted.mp4", original, duplicate, remux])
        checked = subprocess.run(command, capture_output=True, timeout=120, check=False)
        (folder / (protocol + "-receipt.json")).write_bytes(checked.stdout)
        assert checked.returncode == int(protocol == "rtmp"), checked.stderr
        result = json.loads(checked.stdout)
        assert result["verified"] == (protocol == "srt"), result
        first, *rejected = result["receivers"]
        assert first["verified"] and first["video"]["matched_in_order"] == fps * 16, first
        assert first["audio"]["matched_in_order"] == 750, first
        if protocol == "rtmp":
            partial, same_file, copied, repacked = rejected
            assert not partial["verified"] and partial["video"]["received"] == fps * 4, partial
            for row in (same_file, copied):
                assert not row["verified"] and row["sha256"] == result["reference"]["sha256"], row
            assert repacked["sha256"] != result["reference"]["sha256"] and not repacked["verified"], repacked
            assert "error" in repacked and "video" not in repacked, repacked


def listener_ports(radio: int, names: tuple[str, ...]) -> dict[str, int]:
    # UDP can pick the station's TCP port. The relay rejects that number
    # for both transports. Hold every selection until the whole group has
    # a port, including the rejected socket while asking for another one.
    with ExitStack() as sockets:
        def bind(kind: socket.SocketKind) -> int:
            sock = sockets.enter_context(socket.socket(type=kind))
            sock.bind(("127.0.0.1", 0))
            return sock.getsockname()[1]

        ports = {}
        for name in names:
            kind = socket.SOCK_DGRAM if name in SRT else socket.SOCK_STREAM
            port = bind(kind)
            ports[name] = bind(kind) if port == radio else port
        return ports


def receiver_command(source: list[str], output: Path, *, interrupted: bool) -> list[str]:
    # A millisecond MP4 edit list truncates a 512-sample delay to 480.
    # Keep every 48 kHz tick, including when FFmpeg closes at four seconds.
    # A normal receiver still runs the command from the operator guide.
    stop = ["-t", "4", "-movie_timescale", "48000"] if interrupted else []
    return [
        "ffmpeg", "-nostdin", "-loglevel", "error", "-n", *source,
        "-map", "0:v:0", "-map", "0:a:0", "-c", "copy", *stop,
        str(output),
    ]


def check_half_block_cut(folder: Path) -> None:
    # A late join with a half-block lead-in ends exactly on the next
    # packet at 4 s. Shift one byte-identical AAC stream either side of it.
    with TemporaryDirectory(dir=folder) as tmp:
        audio = Path(tmp) / "tone.aac"
        subprocess.run([
            "ffmpeg", "-nostdin", "-loglevel", "error", "-f", "lavfi",
            "-i", "sine=frequency=650:sample_rate=48000:duration=4.2", "-c:a", "aac", audio,
        ], check=True)
        for start, count in ((504, 188), (512, 187), (520, 187)):
            ts, mp4 = Path(tmp) / f"{start}.ts", Path(tmp) / f"{start}.mp4"
            subprocess.run([
                "ffmpeg", "-nostdin", "-loglevel", "error", "-f", "lavfi",
                "-i", "color=size=64x36:rate=30:duration=4.2", "-itsoffset", f"{start / 48000:.8f}", "-i", audio,
                "-c:v", "libx264", "-threads", "1", "-bf", "0", "-c:a", "copy", "-muxdelay", "0", ts,
            ], check=True)
            subprocess.run(receiver_command(["-i", str(ts)], mp4, interrupted=True), check=True)
            observed = packets(mp4)
            assert len(observed["video"]) == 120
            assert observed["audio"][0]["pts"] == start
            assert len(observed["audio"]) == count == audio_packets(4, start)


async def receive(script: Path, radio: int, folder: Path, name: str, port: int) -> dict:
    srt = name in SRT
    if srt:
        source = ["-i", f"srt://127.0.0.1:{port}?mode=listener&latency=200000&listen_timeout=12000000"]
    else:
        pace = ["-readrate", "0.87"] if name == "rtmp-slow" else []
        source = ["-listen", "1", "-timeout", "12", *pace, "-i", f"rtmp://127.0.0.1:{port}/live/main"]
    # Close one receiver of each protocol after four seconds. Request
    # more than the fixture lifetime so a sender that keeps recording
    # to disk after receiver loss cannot pass by reaching its time limit.
    seconds = "60" if name in INTERRUPTED else "16"
    save = [] if name == "rtmp-slow" else ["--save-reference", folder / ("reference-" + name)]
    processes = []
    try:
        listener = await asyncio.create_subprocess_exec(
            *receiver_command(source, folder / (name + ".mp4"), interrupted=name in INTERRUPTED),
            stderr=asyncio.subprocess.PIPE,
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
        targets = listener_ports(port, names)
        jobs = [group.create_task(receive(script, port, folder, name, targets[name])) for name in names]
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
