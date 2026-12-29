"""Compare decoded pictures, compressed AAC and their clocks after a timed radio relay."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import shutil
import subprocess
import tempfile
from array import array
from dataclasses import dataclass, field
from datetime import datetime
from fractions import Fraction
from pathlib import Path

NICE = ("nice", "-n", "10") if shutil.which("nice") else ()
# The input MP4 edit list and FLV timestamp quantization use milliseconds.
SLOP_US = 1100
PROFILES = {(960, 540): 12, (1280, 720): 24, (1920, 1080): 30}


def identity(file: Path) -> tuple[int, ...]:
    if file.is_symlink() or not file.is_file():
        raise ValueError(f"Expected a regular file for {file.name}")
    info = file.stat()
    return info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns, info.st_ctime_ns


def checksum(file: Path) -> str:
    with file.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def read_receipt(folder: Path) -> dict:
    file = folder / "sent.json"
    if file.is_symlink() or not file.is_file():
        raise ValueError("Missing sent.json from a completed relay")
    try:
        receipt = json.loads(file.read_text(encoding="utf-8"))
        sent = receipt["sent"]
        data = json.dumps(sent, sort_keys=True, separators=(",", ":"), allow_nan=False)
        if hashlib.sha256(data.encode()).hexdigest() != receipt["sha256"]:
            raise ValueError("Changed receipt")
        if type(sent["version"]) is not int or sent["version"] != 1 or sent["protocol"] not in ("srt", "rtmp"):
            raise ValueError("Unknown relay")
        if type(sent["seconds"]) is not int or sent["seconds"] <= 0:
            raise ValueError("Unexpected duration")
        datetime.fromisoformat(sent["started"])
        if len(sent["channel"]) > 64 or not re.fullmatch("[a-z0-9]+(?:-[a-z0-9]+)*", sent["channel"]):
            raise ValueError("Unknown channel")
        if not re.fullmatch("[0-9a-f]{64}", sent["sha256"]):
            raise ValueError("Missing file digest")
    except (KeyError, ValueError, TypeError, OverflowError, RecursionError) as exc:
        raise ValueError("Invalid or changed sent.json") from exc
    if checksum(folder / "reference.mp4") != sent["sha256"]:
        raise ValueError("Reference recording has changed")
    return sent


@dataclass
class Track:
    # Compact storage for multi-hour recordings. The textual framehash
    # stream is read one line at a time from a private temporary file.
    pts: array = field(default_factory=lambda: array("q"))
    hashes: bytearray = field(default_factory=bytearray)

    def append(self, pts: int, digest: bytes) -> None:
        if len(digest) != 32:
            raise ValueError("Invalid packet fingerprint")
        self.pts.append(pts)
        self.hashes.extend(digest)


@dataclass
class Media:
    width: int
    height: int
    channels: int
    video: Track = field(default_factory=Track)
    audio: Track = field(default_factory=Track)

    def summary(self) -> dict:
        return {
            "width": self.width, "height": self.height, "channels": self.channels,
            "video_frames": len(self.video.pts), "aac_packets": len(self.audio.pts),
            "video_minus_audio_us": self.video.pts[0] - self.audio.pts[0],
        }


def decode(file: Path, seconds: int, *, receiver: bool = False) -> Media:
    # Restrict both readers to the same local MOV/MP4 demuxer. Force no
    # resampling, resizing or rate conversion to disguise missing pictures.
    source = ["-threads", "1", "-protocol_whitelist", "file", "-f", "mov", "-i", str(file.absolute())]
    probe = subprocess.run([
        *NICE, "ffprobe", "-loglevel", "error", *source, "-show_entries",
        "stream=codec_type,codec_name,width,height,channels,sample_rate,pix_fmt:format_tags=comment", "-of", "json",
    ], capture_output=True, timeout=30, check=False)
    if probe.returncode or probe.stderr:
        raise ValueError("Could not read the MP4 tracks")
    info = json.loads(probe.stdout)
    # A remux of the local reference can change the file digest while
    # retaining the sender's file-only tag. Neither is a reception record.
    if receiver and info.get("format", {}).get("tags", {}).get("comment") == "MASC Radio sender reference":
        raise ValueError("This MP4 is labelled as a sender reference")
    streams = info.get("streams", [])
    tracks = {s.get("codec_type"): s for s in streams}
    video, audio = tracks.get("video", {}), tracks.get("audio", {})
    if (len(streams) != 2 or video.get("codec_name") != "h264" or video.get("pix_fmt") != "yuv420p"
            or (video.get("width"), video.get("height")) not in PROFILES
            or audio.get("codec_name") != "aac" or audio.get("sample_rate") != "48000"
            or audio.get("channels") not in (1, 2)):
        raise ValueError("Expected one station H.264 picture track and one 48 kHz AAC track")
    media = Media(video["width"], video["height"], audio["channels"])
    with tempfile.TemporaryFile(mode="w+t", encoding="ascii") as rows:
        result = subprocess.run([
            *NICE, "ffmpeg", "-nostdin", "-loglevel", "error", "-xerror", "-copyts", "-filter_threads", "1",
            *source, "-map", "0:v:0", "-map", "0:a:0", "-c:v", "rawvideo", "-threads:v", "1",
            "-fps_mode:v", "passthrough", "-enc_time_base:v", "1:90000", "-c:a", "copy",
            "-f", "framehash", "-hash", "sha256", "pipe:1",
        ], stdout=rows, stderr=subprocess.PIPE, timeout=max(60, 3 * seconds), check=False)
        if result.returncode or result.stderr:
            raise ValueError("Decoder reported an error or an invalid timeline")
        rows.seek(0)
        bases = {}
        for row in rows:
            if row.startswith("#tb "):
                name, _, tb = row[4:].partition(":")
                bases[name.strip()] = Fraction(tb.strip()) * 1_000_000
            elif not row.startswith("#") and row.strip():
                stream, _, pts, _, _, digest, *_ = row.split(",")
                key = stream.strip()
                if key not in ("0", "1") or key not in bases:
                    raise ValueError("Unknown frame clock")
                track = media.video if key == "0" else media.audio
                track.append(round(int(pts) * bases[key]), bytes.fromhex(digest.strip()))
    if not media.video.pts or not media.audio.pts:
        raise ValueError("Both recorded tracks must contain media")
    return media


def check_reference(media: Media, seconds: int) -> None:
    fps = PROFILES[media.width, media.height]
    audio, rest = divmod(48000 * seconds, 1024)
    if len(media.video.pts) != fps * seconds or len(media.audio.pts) not in (audio, audio + bool(rest)):
        raise ValueError("Incomplete relay reference")
    for track, step in ((media.video, 1_000_000 / fps), (media.audio, 1_024_000_000 / 48000)):
        if any(abs(t - track.pts[0] - i * step) > SLOP_US for i, t in enumerate(track.pts)):
            raise ValueError("Discontinuous relay reference")


def compare(sent: Track, received: Track, shift: int) -> dict:
    # Use one origin for both tracks so a constant audio-only shift fails.
    # No search for a matching subsequence or realignment after a loss.
    count = min(len(sent.pts), len(received.pts))
    matched = max_error = 0
    mismatch = late = None
    for i in range(count):
        if sent.hashes[32 * i:32 * (i + 1)] == received.hashes[32 * i:32 * (i + 1)]:
            matched += 1
        elif mismatch is None:
            mismatch = i
        error = abs(received.pts[i] - sent.pts[i] - shift)
        max_error = max(max_error, error)
        if error > SLOP_US and late is None:
            late = i
    complete = len(sent.pts) == len(received.pts)
    return {
        "expected": len(sent.pts), "received": len(received.pts), "matched_in_order": matched,
        "first_different_index": mismatch if complete or mismatch is not None else count,
        "max_time_error_us": max_error, "first_timing_error_index": late,
        "verified": complete and matched == count and late is None,
    }


def inspect_receiver(file: Path, sent: dict, source: Media) -> dict:
    row = {"file": file.name, "verified": False}
    try:
        original = identity(file)
        row["sha256"] = checksum(file)
        if row["sha256"] == sent["sha256"]:
            raise ValueError("The sender file or a byte copy cannot prove independent reception")
        media = decode(file, sent["seconds"], receiver=True)
        if original != identity(file):
            raise ValueError("The receiver file changed during analysis")
        row.update(media.summary())
        if (source.width, source.height, source.channels) != (media.width, media.height, media.channels):
            raise ValueError("The receiver profile has changed")
        shift = media.video.pts[0] - source.video.pts[0]
        row["video"] = compare(source.video, media.video, shift)
        row["audio"] = compare(source.audio, media.audio, shift)
        row["verified"] = row["audio"]["verified"] and row["video"]["verified"]
    except (OSError, ValueError, subprocess.SubprocessError) as exc:
        row["error"] = str(exc)
    return row


def verify(folder: Path, files: list[Path]) -> dict:
    reference = folder / "reference.mp4"
    original = identity(reference)
    sent = read_receipt(folder)
    source = decode(reference, sent["seconds"])
    check_reference(source, sent["seconds"])
    if original != identity(reference):
        raise ValueError("The reference changed during analysis")
    results = [inspect_receiver(file, sent, source) for file in files]
    return {
        "reference": {**sent, **source.summary()}, "tolerance_us": SLOP_US, "receivers": results,
        "verified": all(r["verified"] for r in results),
    }


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--reference", required=True, type=Path, help="Folder created by --save-reference")
    cli.add_argument("--received", required=True, type=Path, nargs="+", help="Independent receiver MP4 files")
    args = cli.parse_args()
    os.umask(0o077)
    try:
        report = verify(args.reference, args.received)
    except (OSError, ValueError, subprocess.SubprocessError) as exc:
        report = {"verified": False, "error": str(exc)}
    print(json.dumps(report, indent=2, allow_nan=False))
    if not report["verified"]:
        cli.exit(1)
