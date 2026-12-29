"""Aircheck fixture for radio_studio_browser.py --aircheck. Only this process changes playout."""

from __future__ import annotations

import asyncio
import hashlib
import json
import math
from pathlib import Path
import subprocess
import sys
import time
from array import array

from aiohttp.test_utils import TestServer, unused_port

from models import SegmentKind, SegmentStatus
from public_receiver import SCHEDULE_CHECKED, build_receiver
from test_radio_web import MultiChannelWebReceiverTests
from web import build_app


def calibration(target: Path, frequency: int) -> None:
    subprocess.run([
        "ffmpeg", "-nostdin", "-loglevel", "error", "-f", "lavfi",
        "-i", f"sine=frequency={frequency}:sample_rate=48000:duration=60",
        "-af", "volume=-2dB", "-c:a", "libmp3lame", "-b:a", "128k", str(target),
    ], check=True)


def pcm(file: Path) -> array:
    samples = array("h")
    samples.frombytes(subprocess.check_output([
        "ffmpeg", "-nostdin", "-loglevel", "error", "-xerror", "-threads", "1", "-i", str(file),
        "-map", "0:a", "-ac", "1", "-ar", "48000", "-f", "s16le", "pipe:1",
    ]))
    if sys.byteorder != "little":
        samples.byteswap()
    return samples


def inspect_capture(folder: Path) -> dict:
    """Measure actual content cuts independently of stream timestamps and the studio counter."""
    tv = folder / "tv.mp4"
    audio = pcm(tv)
    radio = pcm(folder / "radio.m4a")
    report = json.loads((folder / "measurement.json").read_text())
    picture = next(row for row in report["tv"]["streams"] if row["codec_type"] == "video")
    assert (picture["width"], picture["height"]) == (960, 540)
    # Compare both decoders sample by sample up to the last complete AAC
    # block in common. This also catches a silent audio-only output.
    common = min(len(audio), len(radio))
    assert audio[:common] == radio[:common], "Different decoded audio in the two outputs"
    # The two colour references come from *received* frames. Crop out all
    # text so a caption-only update cannot masquerade as a scene transition.
    raw = subprocess.check_output([
        "ffmpeg", "-nostdin", "-loglevel", "error", "-xerror", "-threads", "1", "-i", str(tv),
        "-an", "-vf", "crop=960:160:0:86,scale=16:5,format=rgb24",
        "-fps_mode", "passthrough", "-f", "rawvideo", "pipe:1",
    ])
    width = 16 * 5 * 3
    frames = [raw[i:i + width] for i in range(0, len(raw), width)]
    assert len(frames) == int(picture["nb_read_frames"])
    assert len(set(frames)) > 1, "The picture never changed"
    # Record the actual presentation times, including any edit list offset.
    stamps = json.loads(subprocess.check_output([
        "ffprobe", "-v", "error", "-select_streams", "v", "-show_frames",
        "-show_entries", "frame=best_effort_timestamp_time", "-of", "json", str(tv),
    ]))["frames"]
    times = [float(row["best_effort_timestamp_time"]) for row in stamps]
    assert len(times) == len(frames)
    gaps = [b - a for a, b in zip(times, times[1:])]
    assert min(gaps) > 0 and max(gaps) < 2 / 12, "Missing or reordered pictures"

    # A received -23 dBFS calibration signal is bracketed by a deliberately
    # denied 2 kHz recording and another approved 1 kHz signal. Search for
    # digital silence in 10 ms blocks, allowing for AAC overlap at each cut.
    levels = [max(map(abs, audio[i:i + 480])) for i in range(0, len(audio), 480)]
    quiet = [i for i, peak in enumerate(levels[:1300]) if peak == 0]
    assert quiet, "The unapproved recording was audible"
    # Isolated slate frames during other cuts need not be silent for a full block.
    runs: list[list[int]] = []
    for index in quiet:
        if not runs or runs[-1][-1] + 1 != index:
            runs.append([])
        runs[-1].append(index)
    longest = max(runs, key=len)
    start, end = longest[0] / 100, (longest[-1] + 1) / 100
    assert 3.5 < end - start < 5 and start > 1
    for at in (start - 1, end + 1):
        chunk = audio[round(at * 48000):round(at * 48000) + 4800]
        cycles = sum(a <= 0 < b for a, b in zip(chunk, chunk[1:]))
        assert abs(cycles - 100) <= 1, "Approved tone lost or replaced"
    assert max(levels[1550:]) > 0, "The station announcement never arrived"
    on = frames[12]
    muted = frames[round((start + end) * 6)]
    assert on != muted

    def distance(a: bytes, b: bytes) -> int:
        return sum(abs(x - y) for x, y in zip(a, b))

    is_spot = [distance(frame, muted) < distance(frame, on) for frame in frames]
    middle = round((start + end) * 6)
    first = max(i for i in range(middle) if not is_spot[i]) + 1
    last = next(i for i in range(middle, len(frames)) if not is_spot[i])
    deltas = [round((times[i] - sec) * 1000, 2) for i, sec in ((first, start), (last, end))]
    # The camera is quantised to frames and AAC to 1024-sample packets.
    assert max(map(abs, deltas)) <= 1000 * (2 / 12 + 1024 / 48000 + .01), deltas
    measurement = {
        "identical_pcm_samples": common, "frames": len(frames), "unique_frame_crops": len(set(frames)),
        "max_frame_interval_ms": round(max(gaps) * 1000, 2),
        "silence_window_s": [start, end], "decoded_picture_edges_s": [times[first], times[last]],
        "video_minus_silence_ms": deltas,
        "peak_dbfs": round(20 * math.log10(max(levels) / 32768), 2),
    }
    (folder / "decoded.json").write_text(json.dumps(measurement, indent=2) + "\n")
    return measurement


class OutputExercise:
    def __init__(self, station: MultiChannelWebReceiverTests, folder: Path, speech: Path):
        self.station = station
        self.folder = folder
        self.speech = speech
        self.profile = station.data_dir / "studio-output.toml"
        self.home = station.store.audio_dir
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
        self.profile.write_text("[channels.main]\napproved_sha256 = " + json.dumps(pins) + "\n")
        self.profile.chmod(0o600)
        self.base = time.monotonic()
        station.air.clock = lambda: station.now + time.monotonic() - self.base
        self.cut("approved")
        port = unused_port()
        origin = f"http://127.0.0.1:{port}"
        self.upstream = TestServer(build_app(station.store, station.config, station.search, station.air,
                                             allowed_origin=origin, local_only=False))
        await self.upstream.start_server()
        self.relay = TestServer(build_receiver(origin=origin, port=self.upstream.port, data=station.data_dir,
                                               serve_site=True, clock=station.air.clock), port=port)
        await self.relay.start_server()
        await asyncio.wait_for(self.relay.app[SCHEDULE_CHECKED].wait(), 5)
        return origin

    def cut(self, name: str) -> None:
        station = self.station
        at = station.air.clock()
        current = station.store.current_segment("main")
        assert current and not station.store.queued_segments("main")
        station.store.finish_segment(current["id"], status=SegmentStatus.SKIPPED, now=at)
        title = {"approved": "송출 기준음 · 1 kHz", "refused": "개별 청취 전용 · 동시 송출 무음",
                 "announcer": "지금은 보이는 라디오"}[name]
        row = station.store.enqueue_segment(
            kind=SegmentKind.SPOT if name == "refused" else SegmentKind.VOICE,
            duration=60, audio_file=f"test_{name}.mp3", speaker="host-a", speaker_name="기술팀",
            title=title, text="Fixture speech only", now=at,
        )
        assert station.store.start_segment(row["id"], at)
        self.changes.append({"source": name, "at": at})
        self.current = row["id"]
        station.air.notify_change("main", "playback")

    async def capture(self) -> dict:
        station = self.station
        path = Path(__file__).resolve().parents[2] / "scripts" / "radio-aircheck.py"
        recording = self.folder / "recording"
        self.recorder = await asyncio.create_subprocess_exec(
            sys.executable, "-B", path, "--port", str(station.port), "--channel", "main",
            "--seconds", "24", "--out", recording, stdout=asyncio.subprocess.PIPE,
        )
        # Durations of the calibration programme, independent of browser timers.
        for duration, name in ((3, "refused"), (4, "approved"), (3, "announcer")):
            await asyncio.sleep(duration)
            self.cut(name)
        stdout, _ = await self.recorder.communicate()
        assert self.recorder.returncode == 0, "The aircheck recorder failed"
        print(stdout.decode(), flush=True)
        (self.folder / "cuts.json").write_text(json.dumps(self.changes, indent=2))
        return await asyncio.to_thread(inspect_capture, recording)

    async def close(self) -> None:
        if self.recorder is not None and self.recorder.returncode is None:
            self.recorder.terminate()
            await self.recorder.wait()
        for server in (self.relay, self.upstream):
            if server is not None:
                await server.close()
