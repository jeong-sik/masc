"""Aircheck fixture for radio_studio_browser.py --aircheck. Only this process changes playout."""

from __future__ import annotations

import asyncio
import fcntl
import hashlib
import json
import math
import os
import runpy
import shutil
import subprocess
import sys
import time
from array import array
from itertools import pairwise
from pathlib import Path
from tempfile import TemporaryDirectory

from aiohttp import web
from aiohttp.test_utils import TestServer, unused_port
from hub import BroadcastHub
from models import SegmentKind, SegmentStatus, TrackSource
from public_receiver import SCHEDULE_CHECKED, build_receiver
from radio_link_receivers import ANALYSIS, compare, exercise
from test_radio_web import MultiChannelWebReceiverTests
from web import build_app

FORMATS = {"studio": ((960, 540), 12), "hd": ((1280, 720), 24), "full-hd": ((1920, 1080), 30)}


def calibration(target: Path, frequency: int, *, left_only: bool = False) -> None:
    subprocess.run([
        "ffmpeg", "-nostdin", "-loglevel", "error", "-f", "lavfi",
        "-i", f"sine=frequency={frequency}:sample_rate=48000:duration=60",
        "-af", "volume=-2dB" + (",pan=stereo|c0=c0|c1=0*c0" if left_only else ""),
        "-c:a", "libmp3lame", "-b:a", "128k", str(target),
    ], check=True)


def pcm(file: Path) -> array:
    samples = array("h")
    samples.frombytes(subprocess.check_output([
        *ANALYSIS, "ffmpeg", "-nostdin", "-loglevel", "error", "-xerror", "-threads", "1", "-filter_threads", "1",
        "-i", str(file),
        "-map", "0:a", "-ar", "48000", "-f", "s16le", "pipe:1",
    ]))
    if sys.byteorder != "little":
        samples.byteswap()
    return samples


def inspect_capture(folder: Path, profile: str, channels: int) -> dict:
    """Measure actual content cuts independently of stream timestamps and the studio counter."""
    tv = folder / "tv.mp4"
    audio = pcm(tv)
    radio = pcm(folder / "radio.m4a")
    report = json.loads((folder / "measurement.json").read_text())
    assert report["audio_match"] is True
    counters = report["while_recording"]
    assert counters["frames"] > 0 and counters["slate_frames"] == 0, counters
    picture = next(row for row in report["tv"]["streams"] if row["codec_type"] == "video")
    size, fps = FORMATS[profile]
    assert (picture["width"], picture["height"]) == size
    assert picture["avg_frame_rate"] == f"{fps}/1"
    for output in ("tv", "radio"):
        sound = next(row for row in report[output]["streams"] if row["codec_type"] == "audio")
        assert (int(sound["sample_rate"]), sound["channels"]) == (48000, channels)
        samples = audio if output == "tv" else radio
        assert int(sound["nb_read_frames"]) * 1024 * channels == len(samples)
        assert report[output]["pcm_s16le_sha256"] == pcm_hash(samples)
    assert audio == radio, "Different decoded audio in the two outputs"
    # The two colour references come from *received* frames. Crop out all
    # text so a caption-only update cannot masquerade as a scene transition.
    raw = subprocess.check_output([
        *ANALYSIS, "ffmpeg", "-nostdin", "-loglevel", "error", "-xerror", "-threads", "1", "-filter_threads", "1",
        "-i", str(tv),
        "-an", "-vf", "crop=iw:ih*0.3:0:ih*0.16,scale=16:5,format=rgb24",
        "-threads", "1", "-fps_mode", "passthrough", "-f", "rawvideo", "pipe:1",
    ])
    width = 16 * 5 * 3
    frames = [raw[i:i + width] for i in range(0, len(raw), width)]
    assert len(frames) == int(picture["nb_read_frames"]) == 24 * fps
    assert report["measurement_seconds"] > 0
    assert len(set(frames)) > 1, "The picture never changed"
    # Record the actual presentation times, including any edit list offset.
    stamps = json.loads(subprocess.check_output([
        *ANALYSIS, "ffprobe", "-v", "error", "-threads", "1", "-select_streams", "v", "-show_frames",
        "-show_entries", "frame=best_effort_timestamp_time", "-of", "json", str(tv),
    ]))["frames"]
    times = [float(row["best_effort_timestamp_time"]) for row in stamps]
    assert len(times) == len(frames)
    gaps = [b - a for a, b in pairwise(times)]
    assert min(gaps) > 0 and max(gaps) < 2 / fps, "Missing or reordered pictures"

    # A received -23 dBFS calibration signal is bracketed by a deliberately
    # denied 2 kHz recording and another approved 1 kHz signal. Search for
    # digital silence in 10 ms blocks, allowing for AAC overlap at each cut.
    span = 480 * channels
    levels = [max(map(abs, audio[i:i + span])) for i in range(0, len(audio), span)]
    quiet = [i for i, peak in enumerate(levels) if peak == 0]
    assert quiet, "The unapproved recording was audible"
    # Isolated slate frames during other cuts need not be silent for a full block.
    runs: list[list[int]] = []
    for index in quiet:
        if not runs or runs[-1][-1] + 1 != index:
            runs.append([])
        runs[-1].append(index)
    denied, replaced = [run for run in runs if len(run) >= 150][:2]
    start, end = denied[0] / 100, (denied[-1] + 1) / 100
    changed = [replaced[0] / 100, (replaced[-1] + 1) / 100]
    for stream in ("tv", "radio"):
        silences = report[stream]["intervals_s"]["silence"]
        intersections = report["input_overlaps"][stream]
        assert len(silences) == len(intersections)
        for target, state in (((start, end), "unapproved"), (changed, "unreadable")):
            which, = [i for i, window in enumerate(silences)
                      if max(abs(a - b) for a, b in zip(target, window)) < .1]
            entry, = [row for row in intersections[which] if row["state"] == state]
            assert abs(entry["from_sample"] / 48000 - target[0]) < .1
            assert abs(entry["to_sample"] / 48000 - target[1]) < .1
            number = entry["number"]
            event, = [row for row in report["input_silence"]["intervals"] if row["number"] == number]
            assert event["state"] == state and event["end_frame"] > event["start_frame"]
    assert 3.5 < end - start < 5 and start > 1
    assert 2.5 < changed[0] - end < 3.5 and changed[1] - changed[0] >= 1.5
    peaks = []
    for at in (start - 1, end + 1):
        offset = round(at * 48000) * channels
        sample = audio[offset:offset + 4800 * channels]
        sides = [sample[i::channels] for i in range(channels)]
        peaks.append([max(map(abs, side)) for side in sides])
        cycles = sum(a <= 0 < b for a, b in pairwise(sides[0]))
        assert abs(cycles - 100) <= 1, "Approved tone lost or replaced"
    if channels == 2:
        # Centred speech must reach both outputs. A test panned hard
        # left in the track must stay there through both AAC encoders.
        assert min(peaks[0]) > max(peaks[0]) * .9, peaks
        assert peaks[1][1] < peaks[1][0] * .01, peaks
    assert max(levels[replaced[-1] + 1:]) > 0, "The station announcement never arrived"
    def closest(at: float) -> int:
        return min(range(len(times)), key=lambda i: abs(times[i] - at))

    middle = closest((start + end) / 2)
    on = frames[closest(start - 1)]
    muted = frames[middle]
    returned = frames[closest(end + 1)]
    assert len({on, muted, returned}) == 3

    def distance(a: bytes, b: bytes) -> int:
        return sum(abs(x - y) for x, y in zip(a, b))

    is_spot = [distance(frame, muted) < min(distance(frame, on), distance(frame, returned)) for frame in frames]
    first = max(i for i in range(middle) if not is_spot[i]) + 1
    last = next(i for i in range(middle, len(frames)) if not is_spot[i])
    deltas = [round((times[i] - sec) * 1000, 2) for i, sec in ((first, start), (last, end))]
    # The camera is quantised to frames and AAC to 1024-sample packets.
    measurement = {
        "profile": profile, "channel_peaks_before_after": peaks,
        "identical_pcm_samples": len(audio), "frames": len(frames), "unique_frame_crops": len(set(frames)),
        "max_frame_interval_ms": round(max(gaps) * 1000, 2),
        "denied_silence_s": [start, end], "replaced_master_silence_s": changed,
        "decoded_picture_edges_s": [times[first], times[last]],
        "video_minus_silence_ms": deltas,
        "peak_dbfs": round(20 * math.log10(max(levels) / 32768), 2),
    }
    (folder / "decoded.json").write_text(json.dumps(measurement, indent=2) + "\n")
    assert max(map(abs, deltas)) <= 1000 * (2 / fps + 1024 / 48000 + .01), deltas
    return measurement


def reject_short_capture(script: Path, folder: Path, profile: str, channels: int) -> None:
    # This file is playable, both tracks are present, and its metadata
    # describes the four seconds it contains. It cannot fulfil a 16 s request.
    (width, height), fps = FORMATS[profile]
    source = {"width": width, "height": height, "fps": fps, "channels": channels}
    measure = runpy.run_path(str(script))["measure"]
    try:
        measure(folder / "interrupted.mp4", 16, source, video=True)
    except ValueError as exc:
        if "incomplete video" not in str(exc):
            raise
        (folder / "short-capture.log").write_text(str(exc) + "\n")
    else:
        raise AssertionError("Accepted a partial recording")


def pcm_hash(samples: array) -> str:
    if sys.byteorder != "little":
        samples = samples[:]
        samples.byteswap()
    return hashlib.sha256(samples.tobytes()).hexdigest()


async def check_offline(script: Path, directory: Path, capture: dict) -> dict:
    """Reopen a transferred recording without the station or any HLS URLs."""
    manifest = directory / "capture.json"
    receipt = json.loads(manifest.read_bytes())
    assert capture["status"] == "captured" and capture["analyzed"] is False
    assert capture["publisher_check"] == "confirmed"
    assert capture["source_clock"]["tv_minus_radio_samples"] == 1024
    assert capture["capture_sha256"] == receipt["sha256"]
    assert set(receipt["recording"]["files"]) == {"tv", "radio"}
    for key, name in (("tv", "tv.mp4"), ("radio", "radio.m4a")):
        data = (directory / name).read_bytes()
        assert hashlib.sha256(data).hexdigest() == receipt["recording"]["files"][key]["sha256"]
    assert not (directory / "index.html").exists() and not (directory / "measurement.json").exists()

    async def analyze(folder: Path, code: int, *, decoder: bool = True) -> bytes:
        job = await asyncio.create_subprocess_exec(
            sys.executable, "-B", script, "--analyze", folder,
            stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE,
            env=None if decoder else {**os.environ, "PATH": str(folder / "missing")},
        )
        data, errors = await job.communicate()
        assert job.returncode == code and b"Traceback" not in errors, errors
        return data

    with TemporaryDirectory() as temp:
        target = Path(temp)
        for name in ("tv.mp4", "radio.m4a", "capture.json"):
            shutil.copyfile(directory / name, target / name)
        # Another analyst owns this copy. No result may be published.
        lock = os.open(target, os.O_RDONLY | os.O_DIRECTORY)
        try:
            fcntl.flock(lock, fcntl.LOCK_EX)
            assert not await analyze(target, 1)
            assert not (target / "index.html").exists() and not (target / "measurement.json").exists()
        finally:
            os.close(lock)
        # Simulate an unavailable decoder. A retry can still use the same receipt.
        assert not await analyze(target, 1, decoder=False)
        assert not (target / "index.html").exists() and not (target / "measurement.json").exists()
        changed = target / "radio.m4a"
        original = changed.read_bytes()
        changed.write_bytes(original[:-1] + bytes([original[-1] ^ 1]))
        assert not await analyze(target, 1)
        assert not (target / "measurement.json").exists()
        changed.write_bytes(original)
        receipt["recording"]["observed"]["channel"] = "other"
        (target / "capture.json").write_text(json.dumps(receipt))
        assert not await analyze(target, 1)
        assert not (target / "index.html").exists() and not (target / "measurement.json").exists()
        shutil.copyfile(manifest, target / "capture.json")
        report = json.loads(await analyze(target, 0))
        assert report["capture_sha256"] == capture["capture_sha256"] and report["offline_analysis"] is True
        assert report["capture_verified"] and report["publisher_check"] == "confirmed"
        assert report["audio_comparison"]["start_samples"] == capture["source_clock"]["start_samples"]
        saved = {name: (target / name).read_bytes() for name in ("measurement.json", "index.html")}
        assert report == json.loads(saved["measurement.json"])
        assert not await analyze(target, 1)
        for name, payload in saved.items():
            assert (target / name).read_bytes() == payload
            (directory / name).write_bytes(payload)
        return report


def check_black_at_eof(script: Path) -> None:
    """Measure an exact-limit tail and a tail that exceeds it by one frame."""
    measure = runpy.run_path(str(script))["measure"]
    api = runpy.run_path(str(script.parent / "lib" / "radio_programme_limits.py"))
    limits = api["Limits"](None, None, {"black": 1.})
    with TemporaryDirectory() as work:
        for black_frames in (30, 31):
            file = Path(work) / f"tail-{black_frames}.mp4"
            first_black = 60 - black_frames
            subprocess.run([
                *ANALYSIS, "ffmpeg", "-nostdin", "-v", "error",
                "-f", "lavfi", "-i", "color=white:s=64x64:r=30",
                "-f", "lavfi", "-i", "anullsrc=r=48000:cl=mono",
                "-vf", f"drawbox=c=black:t=fill:enable='gte(n,{first_black})'",
                "-c:v", "libx264", "-threads:v", "1", "-c:a", "aac", "-t", "2", str(file),
            ], check=True, timeout=20)
            # The HLS picture often starts after the audio. Rounding its
            # timestamps can hide an interval exactly on the boundary.
            shifted = Path(work) / f"offset-{black_frames}.mp4"
            subprocess.run([
                *ANALYSIS, "ffmpeg", "-nostdin", "-v", "error", "-itsoffset", "0.021",
                "-i", str(file), "-i", str(file), "-map", "0:v", "-map", "1:a", "-c", "copy", str(shifted),
            ], check=True, timeout=20)
            tv = measure(shifted, 2, {"width": 64, "height": 64, "fps": 30, "channels": 1}, video=True)
            start = float(tv["streams"][0]["start_time"])
            assert start > 0
            black = tv["intervals_s"]["black"]
            assert len(black) == 1 and abs(black[0][1] - start - 2.) < 1e-6, (black_frames, black)
            verdict = api["check"](limits, {"tv": tv, "radio": {}})
            assert verdict["within_limits"] == (black_frames == 30), (black_frames, verdict)
    print("Aircheck: 30 black frames pass the one-second limit, 31 exceed it", flush=True)


async def check_programme_limits(script: Path, recording: Path, limits: Path) -> None:
    """Use the same capture in both analyses. Neither file may be changed."""
    limits.mkdir()
    for name in ("capture.json", "tv.mp4", "radio.m4a"):
        shutil.copyfile(recording / name, limits / name)

    async def analyze(*options: str) -> dict:
        job = await asyncio.create_subprocess_exec(
            sys.executable, "-B", script, "--analyze", limits, *options,
            stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE,
        )
        data, errors = await job.communicate()
        assert job.returncode == 1 and b"Traceback" not in errors, errors
        return json.loads(data)

    original = json.loads((recording / "measurement.json").read_bytes())
    assert original["programme_check"]["within_limits"] and original["capture_verified"]
    report = await analyze("--max-silence-seconds", "1", "--max-channel-silence-seconds", "5",
                           "--max-mono-loss-db", "6")
    assert report == json.loads((limits / "measurement.json").read_bytes())
    assert report["capture_verified"] and not report["programme_check"]["within_limits"]
    assert report["capture_sha256"] == original["capture_sha256"]
    measures = report["programme_check"]["measurements"]
    rows = [r for r in measures if r["metric"] == "silence"]
    assert len(rows) == 2 and {row["stream"] for row in rows} == {"tv", "radio"}
    for row in rows:
        stream = row["stream"]
        assert report[stream]["sha256"] == original[stream]["sha256"]
        assert row["metric"] == "silence" and row["outcome"] == "outside"
        assert row["interval_s"] == report[stream]["intervals_s"]["silence"][0]
        assert row["value"] > 3.5
        assert report[stream]["pcm_s16le_sha256"] == original[stream]["pcm_s16le_sha256"]
        channel = {r["metric"]: r for r in measures if r["stream"] == stream}
        if len(report[stream]["channel_levels"]["quiet_frames"]) == 2:
            # The declared local master has only a left channel. Its
            # neighbours are silent, so the right side stays quiet longer.
            assert channel["left_silence"]["outcome"] == "within", channel
            assert channel["right_silence"]["outcome"] == "outside", channel
            assert channel["mono_loss_db"]["outcome"] == "within", channel
        else:
            assert channel["mono_silence"]["outcome"] == "within", channel
            assert channel["mono_loss_db"]["reason"] == "mono", channel


async def check_rolling(script: Path, port: int, folder: Path) -> None:
    """Start again after the live playlists have evicted their opening segments."""
    target = folder / "rolling"
    recorder = await asyncio.create_subprocess_exec(
        sys.executable, "-B", script, "--port", str(port), "--channel", "main",
        "--seconds", "8", "--capture-only", target, stdout=asyncio.subprocess.PIPE,
    )
    result, _ = await recorder.communicate()
    assert recorder.returncode == 0, result
    report = await check_offline(script, target, json.loads(result))
    check = report["audio_comparison"]
    assert report["audio_match"] and check["method"] == "aac_overlap", check
    assert check["start_samples"]["radio"] >= 96000 and check["tv_minus_radio_samples"] == 1024
    assert check["radio_prefix_packets"] == 1 and check["tv_tail_packets"] in (0, 1)
    assert not check["pcm_equal"] and report["tv"]["integrated_lufs"] is not None
    # Read individual packet payloads independently of the recorder's comparison.
    packets = []
    for name in ("tv.mp4", "radio.m4a"):
        data = await asyncio.to_thread(subprocess.check_output, [
            *ANALYSIS, "ffprobe", "-v", "error", "-select_streams", "a:0", "-show_entries", "packet=data_hash",
            "-show_data_hash", "sha256", "-of", "json", str(target / name),
        ])
        packets.append([p["data_hash"] for p in json.loads(data)["packets"]])
    tv, radio = packets
    common = check["common_packets"]
    assert common == len(radio) - 1 == len(tv) - check["tv_tail_packets"]
    assert tv[:common] == radio[1:] and tv != radio


async def reject_different_audio(script: Path, folder: Path) -> None:
    """Exercise the real recorder against a wrong feed of the right duration and format."""
    media = folder / "mixed-input"
    media.mkdir()
    await asyncio.to_thread(subprocess.run, [
        *ANALYSIS, "ffmpeg", "-nostdin", "-loglevel", "error", "-xerror",
        "-f", "lavfi", "-i", "color=blue:s=960x540:r=12:d=6",
        "-f", "lavfi", "-i", "aevalsrc='if(between(n,120000,167999),0,0.1*sin(2*PI*500*t))':s=48000:d=6",
        "-f", "lavfi", "-i", "sine=frequency=1500:sample_rate=48000:duration=6",
        "-map", "0:v", "-map", "1:a", "-map", "2:a", "-map", "1:a", "-c:v", "libx264", "-threads:v", "1",
        "-preset", "ultrafast", "-g", "24", "-c:a", "aac", "-f", "hls", "-hls_time", "2",
        "-hls_segment_type", "fmp4", "-hls_fmp4_init_filename", "init_%v.mp4",
        "-var_stream_map", "v:0,a:0,name:tv a:1,name:radio a:2,name:same", "%v.m3u8",
    ], cwd=media, check=True)
    base = "/studio/output/main/" + "a" * 32 + "/"
    replies: list[str] = []

    async def status(_request: web.Request) -> web.Response:
        state = replies.pop(0) if replies else "confirmed"
        if state == "unavailable":
            raise web.HTTPServiceUnavailable()
        owner = base if state == "confirmed" else base.replace("a" * 32, "b" * 32)
        output = {
            "playlists": {k: owner + k + ".m3u8" for k in ("tv", "radio")},
            "state": "live", "width": 960, "height": 540, "fps": 12, "channels": 1,
            "frames": 72, "held_frames": 0, "slate_frames": 0, "silent_blocks": 12,
            "silence_history": {"completed": 2, "recent": [
                {"state": "ended", "start_frame": 36, "end_frame": 42},
                {"state": "air", "start_frame": 30, "end_frame": 36},
            ]},
        }
        return web.json_response({"simulcast": "available", "transmission": {"output": output},
                                  "programme": {"channel": "main"}})

    app = web.Application()
    app.router.add_get("/studio/status", status)
    app.router.add_static(base, media)

    async def failed(*args: str | Path) -> tuple[dict, bytes]:
        recorder = await asyncio.create_subprocess_exec(
            sys.executable, "-B", script, *args, stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE,
        )
        result, errors = await recorder.communicate()
        assert recorder.returncode == 1 and b"Traceback" not in errors, errors
        return json.loads(result), errors

    # A rolling playlist can already have advanced when its peer is read.
    # Supply the same real fragments, varying only the first sequence number.
    # Keep the original sealed renditions for the mismatch tests below.
    requested: dict[str, list[int]] = {}
    starts: dict[str, int] = {}

    async def rolling(_request: web.Request) -> web.Response:
        item = _request.match_info["name"]
        if item.endswith(".m3u8"):
            name = item.split(".")[0]
            start = starts[name]
            header = (f'#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-TARGETDURATION:2\n#EXT-X-MEDIA-SEQUENCE:{start}\n'
                      f'#EXT-X-MAP:URI="init_{name}.mp4"\n')
            lines = "".join(f"#EXTINF:2,\n{name}-{i:09d}.m4s\n" for i in range(start, 3))
            return web.Response(text=header + lines, content_type="application/vnd.apple.mpegurl")
        track = "radio" if "radio" in item else "tv"
        key = "same" if track == "radio" else "tv"
        if item == f"init_{track}.mp4":
            file = media / f"init_{key}.mp4"
        else:
            number = int(item.removesuffix(".m4s").split("-")[-1])
            requested[track].append(number)
            file = media / f"{key}{number}.m4s"
        return web.Response(body=file.read_bytes(), content_type="video/mp4")

    live = web.Application()
    live.router.add_get("/studio/status", status)
    live.router.add_get(base + "{name}", rolling)
    async with TestServer(live) as server:
        assert server.port
        for advance in ("tv", "radio"):
            requested = {"tv": [], "radio": []}
            starts = {k: int(k == advance) for k in requested}
            output = folder / ("earlier-" + advance)
            job = await asyncio.create_subprocess_exec(
                sys.executable, "-B", script, "--port", str(server.port), "--channel", "main",
                "--seconds", "2", "--out", output, stdout=asyncio.subprocess.PIPE,
            )
            content, _ = await job.communicate()
            assert job.returncode == 0, content
            paired = json.loads(content)
            assert paired["capture_verified"] and paired["first_segment"] == 1
            assert paired["audio_comparison"]["start_samples"] == {"tv": 97280, "radio": 96256}
            assert requested["tv"][0] == requested["radio"][0] == 1
            (output / "fetched.json").write_text(json.dumps(requested))

    async def reject(port: int, target: Path, method: str, owner: str = "confirmed") -> None:
        replies.extend(("confirmed", owner))
        deferred = method == "unverified" or owner != "confirmed"
        result, errors = await failed("--port", str(port), "--channel", "main", "--seconds", "2",
                                      "--capture-only" if deferred else "--out", target)
        assert not replies and result["publisher_check"] == owner
        if deferred:
            assert not result["analyzed"] and not (target / "measurement.json").exists()
            assert ("error" in result["source_clock"]) == (method == "unverified")
            starts = result["source_clock"]["start_samples"]
            (target / "before-analysis.json").write_text(json.dumps(result))
            result, errors = await failed("--analyze", target)
            assert result["offline_analysis"]
            assert result["audio_comparison"]["start_samples"] == starts
        (target / "recorder-error.log").write_bytes(errors)
        report = json.loads((target / "measurement.json").read_text())
        assert result == report and not report["capture_verified"]
        assert report["publisher_check"] == owner
        assert "input_overlaps" not in report
        assert ("input_silence" in report) == (owner == "confirmed")
        assert report["audio_comparison"]["method"] == method
        assert (target / "index.html").is_file()
        tv, radio = pcm(target / "tv.mp4"), pcm(target / "radio.m4a")
        if owner != "confirmed":
            assert report["audio_match"] and tv == radio
            assert report["output_frames"] == [72, None] and report["while_recording"] is None
        else:
            assert not report["audio_match"] and len(tv) == len(radio) and tv != radio
        assert report["tv"]["pcm_s16le_sha256"] == pcm_hash(tv)
        assert report["radio"]["pcm_s16le_sha256"] == pcm_hash(radio)

    async with TestServer(app) as server:
        assert server.port
        await reject(server.port, folder / "mixed-output", "pcm")
        # Identical audio alone cannot prove continuity of the sender.
        original = (media / "radio.m3u8").read_bytes()
        shutil.copyfile(media / "same.m3u8", media / "radio.m3u8")
        for owner in ("unavailable", "changed"):
            await reject(server.port, folder / ("publisher-" + owner), "pcm", owner)
        (media / "radio.m3u8").write_bytes(original)
        for key, method in (("tv", "unverified"), ("radio", "aac_overlap")):
            # Advance one playlist first and then the other. Even the
            # expected one-block offset cannot excuse different content.
            playlist = media / (key + ".m3u8")
            head, _, items = playlist.read_text().partition("#EXTINF:")
            playlist.write_text(head.replace("MEDIA-SEQUENCE:0", "MEDIA-SEQUENCE:1")
                                + "#EXTINF:" + items.split("#EXTINF:", 1)[1])
            await reject(server.port, folder / ("mixed-after-" + key), method)

        # Same late join, now with the matching AAC. The synthetic tone
        # is silent across a known change in input state at second three.
        head, _, items = (media / "same.m3u8").read_text().partition("#EXTINF:")
        (media / "radio.m3u8").write_text(head.replace("MEDIA-SEQUENCE:0", "MEDIA-SEQUENCE:1")
                                          + "#EXTINF:" + items.split("#EXTINF:", 1)[1])
        folder = folder / "matched-late"
        recorder = await asyncio.create_subprocess_exec(
            sys.executable, "-B", script, "--port", str(server.port), "--channel", "main",
            "--seconds", "2", "--capture-only", folder, stdout=asyncio.subprocess.PIPE,
        )
        data, _ = await recorder.communicate()
        assert recorder.returncode == 0 and json.loads(data)["publisher_check"] == "confirmed"
    # The server no longer exists when the measurement is produced.
    result = await asyncio.create_subprocess_exec(
        sys.executable, "-B", script, "--analyze", folder, stdout=asyncio.subprocess.PIPE,
    )
    data, _ = await result.communicate()
    assert result.returncode == 0
    saved = json.loads(data)
    check = saved["audio_comparison"]
    assert check["match"] and check["method"] == "aac_overlap"
    edges = {}
    for key in ("tv", "radio"):
        (leading, trailing), = saved["input_overlaps"][key]
        assert leading["state"] == "air" and trailing["state"] == "ended"
        audio_track = next(row for row in saved[key]["streams"] if row["codec_type"] == "audio")
        at = 3 * 48000 + 1024 - check["start_samples"][key] + round(48000 * float(audio_track["start_time"]))
        assert leading["to_sample"] == trailing["from_sample"] == at
        # Read the decoded samples independently. The source switches to
        # zero exactly 24,000 samples on either side of the state change.
        samples = pcm(folder / ("tv.mp4" if key == "tv" else "radio.m4a"))
        index = trailing["from_sample"] - round(48000 * float(audio_track["start_time"]))
        before = max(i for i in range(index) if abs(samples[i]) >= 1000) + 1
        after = next(i for i in range(index, len(samples)) if abs(samples[i]) >= 1000)
        edges[key] = {"change": index, "last_tone_end": before, "next_tone_start": after,
                      "start_error_samples": before - (index - 24000), "end_error_samples": after - (index + 24000)}
        (folder / "input-edges.json").write_text(json.dumps(edges, indent=2))
        # A single 500 Hz cycle (2 ms). An extra or missing AAC packet
        # moves both edges by 1024 samples and cannot pass.
        assert abs(before - (index - 24000)) < 96 and abs(after - (index + 24000)) < 96, edges


class OutputExercise:
    def __init__(
        self, station: MultiChannelWebReceiverTests, folder: Path, speech: Path, profile: str, *,
        links: bool, stereo: bool,
    ):
        self.station = station
        self.folder = folder
        self.speech = speech
        self.format = profile
        self.links = links
        self.channels = 2 if stereo else 1
        self.receivers: asyncio.Task[list[dict]] | None = None
        self.profile = station.data_dir / "studio-output.toml"
        self.home = station.store.audio_dir
        self.hub = BroadcastHub(station.root / "media", clock=lambda: station.air.clock())
        self.upstream = self.relay = None
        self.recorder: asyncio.subprocess.Process | None = None
        self.changes: list[dict] = []
        self.base = time.monotonic()

    async def start(self) -> str:
        station = self.station
        await asyncio.to_thread(calibration, self.home / "test_approved.mp3", 1000)
        await asyncio.to_thread(calibration, self.home / "test_refused.mp3", 2000)
        (self.home / "test_announcer.mp3").write_bytes(self.speech.read_bytes())
        pins = [hashlib.sha256((self.home / name).read_bytes()).hexdigest()
                for name in ("test_approved.mp3", "test_announcer.mp3")]
        # A provider reference has no audio of its own here. Only the declared
        # station master may supply the calibration signal after the break.
        library = station.root / "masters"
        library.mkdir(mode=0o700)
        station.search.music_dir = library
        self.master = library / "reference.mp3"
        if self.channels == 2:
            await asyncio.to_thread(calibration, self.master, 1000, left_only=True)
            master_pin = hashlib.sha256(self.master.read_bytes()).hexdigest()
            pins.append(master_pin)
        else:
            self.master.write_bytes((self.home / "test_approved.mp3").read_bytes())
            master_pin = pins[0]
        layout = 'audio = "stereo"\n' if self.channels == 2 else ""
        self.profile.write_text(f'[channels.main]\nprofile = "{self.format}"\n{layout}approved_sha256 = {json.dumps(pins)}\n')
        self.grant = self.profile.read_text()
        self.profile.chmod(0o600)
        local = "local:" + hashlib.sha256(b"studio test path").hexdigest()
        self.track = "calibrate01"
        for tid, provider, path in ((local, TrackSource.LOCAL, str(self.master)),
                                    (self.track, TrackSource.YOUTUBE, None)):
            station.store.upsert_track(track_id=tid, source=provider, local_path=path, artist="기술팀",
                                       title="송출 기준음 · 1 kHz", seconds=60)
        cfg = station.data_dir / "station.toml"
        station_text = (cfg.read_text().replace("Receiver Test FM", "MASC Radio")
                        .replace("Multi-channel receiver tests", "기술팀 · 동시 송출 시험 방송")
                        .replace("Main Stream", "라디오").replace("Main All Day", "오늘의 스튜디오"))
        cfg.write_text(station_text.replace("[station]", f'[station]\nunavailable_youtube_embeds = ["{self.track}"]')
                       + f'\n[[recordings]]\ntracks = ["{self.track}", "{local}"]\n'
                       + f'local_sha256 = {{ "{local}" = "{master_pin}" }}\n')
        station.config.reload_strict()
        self.base = time.monotonic()
        station.air.clock = lambda: station.now + time.monotonic() - self.base
        self.cut("approved")
        port = unused_port()
        origin = f"http://127.0.0.1:{port}"
        self.upstream = TestServer(build_app(station.store, station.config, station.search, station.air,
                                             allowed_origin=origin, local_only=False, hub=self.hub))
        await self.upstream.start_server()
        assert isinstance(self.upstream.port, int)
        self.relay = TestServer(build_receiver(origin=origin, port=self.upstream.port, data=station.data_dir,
                                               serve_site=True, clock=station.air.clock), port=port)
        await self.relay.start_server()
        await asyncio.wait_for(self.relay.app[SCHEDULE_CHECKED].wait(), 5)
        return origin

    def change_grant(self, restore: bool) -> None:
        if restore:
            self.profile.write_text(self.grant)
        else:
            keep = hashlib.sha256((self.home / "test_announcer.mp3").read_bytes()).hexdigest()
            self.profile.write_text(self.grant.partition("approved_sha256")[0] + f'approved_sha256 = ["{keep}"]\n')

    async def stage(self, action: str) -> None:
        show = action != "clear"
        if show:
            path = self.station.root / f"{action}.png"
            size = "320x180" if action == "stage" else "640x360"
            await asyncio.to_thread(subprocess.run, [
                "ffmpeg", "-nostdin", "-v", "error", "-f", "lavfi", "-i", f"testsrc2=size={size}",
                "-frames:v", "1", "-threads", "1", str(path),
            ], check=True)
            picture = await self.hub.vault.register_existing_async("operator", {
                "title": "Picture check", "file_path": str(path),
            }, allow_any_path=True)
            self.hub.stage.cue("operator", {
                "channel": "cinema", "mode": "image_audio", "title": "정지 화면 점검",
                "visual_asset": picture["asset_id"], "duration": 60,
            }, vault=self.hub.vault)
        else:
            self.hub.stage.clear_channel("cinema", now=self.station.air.clock())
        self.station.air.notify_change("cinema", "stage_cue" if show else "stage_clear")

    def cut(self, name: str) -> None:
        station = self.station
        at = station.air.clock()
        current = station.store.current_segment("main")
        assert current and not station.store.queued_segments("main")
        station.store.finish_segment(current["id"], status=SegmentStatus.SKIPPED, now=at)
        if name == "master":
            row = station.store.enqueue_segment(
                kind=SegmentKind.TRACK, track_id=self.track, speaker="host-a", duration=60, now=at,
            )
        else:
            title = {"approved": "송출 기준음 · 1 kHz", "refused": "개별 청취 전용 · 동시 송출 무음",
                     "announcer": "지금은 보이는 라디오"}[name]
            row = station.store.enqueue_segment(
                kind=SegmentKind.SPOT if name == "refused" else SegmentKind.VOICE,
                duration=60, audio_file=f"test_{name}.mp3", speaker="host-a", speaker_name="기술팀",
                title=title, text="방송국의 영상과 음성 동시 송출을 확인하고 있습니다.", now=at,
            )
        assert station.store.start_segment(row["id"], at)
        self.changes.append({"source": name, "at": at})
        self.current = row["id"]
        station.air.notify_change("main", "playback")

    async def capture(self) -> dict:
        station = self.station
        path = Path(__file__).resolve().parents[2] / "scripts" / "radio-aircheck.py"
        await asyncio.to_thread(check_black_at_eof, path)
        recording = self.folder / "recording"
        self.recorder = await asyncio.create_subprocess_exec(
            sys.executable, "-B", path, "--port", str(station.port), "--channel", "main",
            "--seconds", "24", "--out", recording, "--integrated-lufs", "-40", "-10",
            "--max-true-peak-dbtp", "0", "--max-silence-seconds", "5",
            "--max-black-seconds", "1", "--max-freeze-seconds", "2", stdout=asyncio.subprocess.PIPE,
        )
        # Durations of the calibration programme, independent of browser timers.
        for duration, name in ((3, "refused"), (4, "master"), (3, "replace"), (2, "announcer")):
            await asyncio.sleep(duration)
            if self.links and name == "refused":
                # Start after the HLS recorder so relay clients join a later segment.
                self.receivers = asyncio.create_task(exercise(path, station.port, self.folder))
            if name == "replace":
                self.master.write_bytes((self.home / "test_refused.mp3").read_bytes())
                self.changes.append({"source": name, "at": station.air.clock()})
            else:
                self.cut(name)
        (self.folder / "cuts.json").write_text(json.dumps(self.changes, indent=2))
        stdout, _ = await self.recorder.communicate()
        assert self.recorder.returncode == 0, "The aircheck recorder failed"
        print(stdout.decode(), flush=True)
        await check_rolling(path, station.port, self.folder)
        await check_programme_limits(path, recording, self.folder / "limits")
        if self.links:
            # Point this recorder alone at an empty executable search path.
            # Both rendition jobs fail. Neither may publish a success report.
            failed = self.folder / "failed-capture"
            recorder = await asyncio.create_subprocess_exec(
                sys.executable, "-B", path, "--port", str(station.port), "--channel", "main",
                "--seconds", "1", "--out", failed, env={**os.environ, "PATH": str(station.root / "empty")},
                stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE,
            )
            result, errors = await recorder.communicate()
            (self.folder / "recorder-error.log").write_bytes(errors)
            assert recorder.returncode == 1 and not result and failed.is_dir() and not any(failed.iterdir())
            assert b"ffmpeg" in errors and b"Traceback" not in errors
        try:
            return await asyncio.to_thread(inspect_capture, recording, self.format, self.channels)
        finally:
            if self.receivers:
                receipts = await self.receivers
                await asyncio.to_thread(compare, self.folder, FORMATS[self.format][1], receipts)
                assert any(row["source_aac_index"] > 0 for row in receipts), "No late receiver"
                await asyncio.to_thread(reject_short_capture, path, self.folder, self.format, self.channels)
                await reject_different_audio(path, self.folder)

    async def close(self) -> None:
        if self.receivers:
            self.receivers.cancel()
            await asyncio.gather(self.receivers, return_exceptions=True)
        if self.recorder is not None and self.recorder.returncode is None:
            self.recorder.terminate()
            await self.recorder.wait()
        for server in (self.relay, self.upstream):
            if server is not None:
                await server.close()
        self.hub.close()
